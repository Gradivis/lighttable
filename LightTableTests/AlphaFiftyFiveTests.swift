//
//  AlphaFiftyFiveTests.swift
//  LightTableTests
//
//  Alpha 55: evicted iCloud records are waited for in the background and read once they
//  are down, never read as nothing and never written over. Fake photoshoots, clients and galleries in a temporary
//  folder of the test's own; a "dataless" file is the scoped stand-in (`JSONFile.datalessProbe.pretend`), and nothing
//  is ever deleted or moved to the Trash.
//

import XCTest

@MainActor
final class AlphaFiftyFiveTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var clientsFolder: URL!
    private let fm = FileManager.default
    private var probe: DatalessProbe { JSONFile.datalessProbe }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha55-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "RAW Workbench")
        clientsFolder = root.appending(path: "iCloud/Clients")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), clientsFolder!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    // MARK: Fixtures

    private var registry: PersonaRegistry!
    private var places: StoragePlaces!

    private func library(settings: URL? = nil) -> Library {
        if registry == nil {
            let folder = settings ?? root.appending(path: "Settings")
            registry = PersonaRegistry(folder: folder, keys: KeyStore.memory().store)
            var p = registry.add(name: "Fixture Studio", id: "fx-studio")
            p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
            p.photoDumpFolder = FolderRef(dump)
            p.clientsFolder = FolderRef(clientsFolder)
            registry.update(p)
            places = StoragePlaces(folder: folder)
            places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
            places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        }
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let sentence = "is still being downloaded from iCloud, so nothing was changed. Try again in a moment"

    // MARK: A. Waiting for a download, asking again, a second eviction

    /// Each refresh that finds the file still dataless asks iCloud again (one background read waits meanwhile); once it
    /// is down the path is forgotten and the record reads; evicted again, it is asked for and waited for again.
    func testEachRefreshAsksAgainWhileDatalessAndASecondEvictionIsHandled() throws {
        let folder = try folder("Asks")
        let url = folder.appending(path: PhotoshootPicks.fileName)
        try Data(#"{"version": 1, "stages": {"editing": {"files": {"A.CR3": {"selected": "2026-11-15T10:00:00Z"}}}}}"#.utf8).write(to: url)
        probe.pretend([url])
        for n in 1...3 {
            XCTAssertNil(PhotoshootPicks.readChecked(in: folder), "not ready, never no picks")
            XCTAssertEqual(probe.asks(url), n, "asked again on refresh \(n)")
        }
        XCTAssertTrue(probe.isWaiting(url), "a background read waits for it")
        probe.download(url)
        XCTAssertFalse(probe.isWaiting(url))
        XCTAssertEqual(PhotoshootPicks.readChecked(in: folder)?.names(.editing), ["A.CR3"], "read once it is down")
        XCTAssertEqual(probe.asks(url), 0, "forgotten once local")
        // Evicted a second time: handled exactly as the first.
        probe.pretend([url])
        XCTAssertNil(PhotoshootPicks.readChecked(in: folder))
        XCTAssertEqual(probe.asks(url), 1)
        XCTAssertTrue(probe.isWaiting(url), "a second eviction is waited for again")
        XCTAssertThrowsError(try JSONFile.write(url, version: 1) { _ in [:] }) { error in
            XCTAssertEqual(error.localizedDescription, "picks.json \(Self.sentence)")
        }
        probe.download(url)
        XCTAssertNotNil(PhotoshootPicks.readChecked(in: folder))
    }

    /// The stand-in reaches only the exact files a test names: the same name in another folder is an ordinary file.
    func testTheDatalessStandInReachesOnlyTheFilesItNames() throws {
        let a = try folder("Scoped A"), b = try folder("Scoped B")
        for f in [a, b] { try Data("{}".utf8).write(to: f.appending(path: "client.json")) }
        probe.pretend([a.appending(path: "client.json")])
        XCTAssertTrue(JSONFile.isEvicted(a.appending(path: "client.json")))
        XCTAssertFalse(JSONFile.isEvicted(b.appending(path: "client.json")))
        XCTAssertFalse(JSONFile.isEvicted(a.appending(path: "documents.json")))
        probe.download(a.appending(path: "client.json"))
        XCTAssertFalse(JSONFile.isEvicted(a.appending(path: "client.json")))
    }

    /// The old layout counts only while its placeholder is a regular file and the record itself is missing: a stray
    /// folder or link of that name never stops the record being made.
    func testAStrayPlaceholderThatIsNotAFileNeverStopsAMissingRecordBeingMade() throws {
        let folder = try folder("Stray")
        let url = folder.appending(path: "client.json"), placeholder = JSONFile.placeholder(of: url)
        try fm.createDirectory(at: placeholder, withIntermediateDirectories: true)
        XCTAssertFalse(JSONFile.isEvicted(url), "a folder named like a placeholder")
        try JSONFile.write(url, version: 1) { _ in ["name": "Made"] }
        XCTAssertEqual(JSONFile.read(url)?["name"] as? String, "Made")

        let other = folder.appending(path: "documents.json")
        let target = folder.appending(path: "elsewhere.txt")
        try Data("not a placeholder".utf8).write(to: target)
        try fm.createSymbolicLink(at: JSONFile.placeholder(of: other), withDestinationURL: target)
        XCTAssertFalse(JSONFile.isEvicted(other), "a link named like a placeholder")
        try JSONFile.write(other, version: 1) { _ in ["documents": []] }
        XCTAssertTrue(fm.fileExists(atPath: other.path))

        let third = folder.appending(path: "places.json")
        try Data("bplist00 placeholder".utf8).write(to: JSONFile.placeholder(of: third))
        XCTAssertTrue(JSONFile.isEvicted(third), "a real placeholder still counts")
    }

    /// A photoshoot.json that comes down from iCloud is read by itself: no relaunch, no coming to the front.
    func testARecordComingDownFromICloudIsReadWithoutARelaunch() async throws {
        let library = library()
        let shoot = try photoshoot("Down later", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        probe.pretend([url])
        await library.refreshAll(.explicit)
        XCTAssertFalse(library.photoshoots.contains { $0.id == shoot.id }, "not read while it downloads")
        let before = library.downloadRefreshes
        probe.download(url)
        await until("the refresh the download starts") { library.downloadRefreshes > before }
        XCTAssertTrue(library.photoshoots.contains { $0.id == shoot.id }, "read once down, without a relaunch")
    }

    // MARK: B. A gallery read as nothing is never published

    /// A gallery whose gallery.json couldn't be read holds defaults (no profiles, no marks, the code from the folder's
    /// name). Publishing it is refused before anything is made, and storing its credentials retires nothing.
    func testAGalleryWhoseGalleryJSONCouldNotBeReadIsNeverPublishedAndKeepsEveryPIN() async throws {
        for layout in ["unreadable", "dataless"] {
            let folder = try folder("Gallery \(layout)")
            let url = folder.appending(path: Gallery.sidecarName)
            try Data(#"{"contract_version": 1, "name": "Real", "profiles": [{"id": "anna", "name": "Anna"}]}"#.utf8).write(to: url)
            if layout == "unreadable" { try Data("{ not json".utf8).write(to: url) } else { probe.pretend([url]) }
            let gallery = Gallery(folder: folder, scan: false)
            XCTAssertTrue(gallery.sidecarUnreadable, layout)
            let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
            store.store(master: "111111", profiles: [("anna", "222222", "link-token")], for: folder)
            let before = store.secrets(for: folder)
            store.store(gallery)
            XCTAssertEqual(store.secrets(for: folder), before, "\(layout): Anna's PIN and link are not retired")
            XCTAssertThrowsError(try PublishPlan.check(gallery), layout) { error in
                XCTAssertEqual(error.localizedDescription, Gallery.unreadPublishProblem)
            }
            let server = try self.folder("Server \(layout)"), staging = try self.folder("Staging \(layout)")
            let job = PublishJob(environment: .dev)
            await job.run(gallery: gallery, target: LocalFolderTarget(root: server, environment: .dev), staging: staging, credentials: store)
            XCTAssertEqual(job.phase, .failed(Gallery.unreadPublishProblem), layout)
            XCTAssertEqual(store.secrets(for: folder), before, layout)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging.path), [], "\(layout): nothing made")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: server.path), [], "\(layout): nothing sent")
            probe.download(url)
        }
    }

    // MARK: C. Settings, clients and documents

    /// personas.json and places.json still downloading: nothing from them is shown or written (no examples, no
    /// defaults), Batch Delete and Delete are refused while the backup folders are unknown, and both are read once down,
    /// without a relaunch.
    func testSettingsStillDownloadingAreReadOnceDownWithoutARelaunchAndNeverWrittenOver() async throws {
        let settings = try folder("Settings")
        _ = library(settings: settings)
        places.addBackup(name: "Backup Drive", root: FolderRef(try folder("Backup Drive")))
        let personasURL = settings.appending(path: "personas.json"), placesURL = settings.appending(path: "places.json")
        let (personasBefore, placesBefore) = (try Data(contentsOf: personasURL), try Data(contentsOf: placesURL))
        probe.pretend([personasURL, placesURL])
        let personas = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        let places = StoragePlaces(folder: settings)
        XCTAssertTrue(personas.notReady)
        XCTAssertTrue(places.notReady)
        XCTAssertEqual(personas.personas, [], "never the examples meanwhile")
        XCTAssertEqual(places.backups, [])
        _ = personas.add(name: "Typed meanwhile", id: "meanwhile")
        places.lastPersona = ["x": "y"]
        XCTAssertEqual(try Data(contentsOf: personasURL), personasBefore, "never written over")
        XCTAssertEqual(try Data(contentsOf: placesURL), placesBefore)

        let library = Library(persist: false, showDemo: false, personas: personas, places: places)
        let shoot = Photoshoot(folder: root, record: PhotoshootRecord(json: ["id": "x", "name": "X"]))
        let item = BatchDelete.Item(shoot: shoot.id, key: "A.CR3", original: root.appending(path: "A.CR3"), sidecars: [], warnings: [], refusal: nil)
        let (kept, refused) = library.withoutCleanup([BatchDelete.Group(shoot: shoot, items: [item], missing: [])])
        XCTAssertTrue(kept.isEmpty, "Batch Delete is refused while the backup folders are unknown")
        XCTAssertEqual(refused, [.init(path: "A.CR3", reason: SettingsWords.notReadyReason)])
        let plan = await library.deletePlan(["A.CR3"], of: shoot)
        XCTAssertNil(plan)
        XCTAssertEqual(library.deleteProblem(of: shoot), SettingsWords.deleteRefused)

        probe.download(personasURL)
        probe.download(placesURL)
        await library.refreshAll(.explicit)
        XCTAssertFalse(personas.notReady)
        XCTAssertFalse(places.notReady)
        XCTAssertNotNil(personas.persona("fx-studio"), "the file is what is shown")
        XCTAssertNil(personas.persona("meanwhile"), "a change made while it downloaded was never saved; the file wins")
        XCTAssertEqual(places.backups.map(\.name), ["Backup Drive"])
        XCTAssertTrue(library.withoutCleanup([BatchDelete.Group(shoot: shoot, items: [item], missing: [])]).refused.isEmpty)
        XCTAssertEqual(try Data(contentsOf: personasURL), personasBefore, "reading it back writes nothing")
    }

    /// A client whose client.json is downloading stays listed and its galleries can't make it a second folder.
    func testAClientStillDownloadingStaysListedAndNoSecondFolderIsMade() async throws {
        let library = library()
        let anna = try library.createClient(Client(id: "anna", name: "Anna"), persona: "fx-studio", in: clientsFolder)
        let url = ClientStore.recordURL(in: try XCTUnwrap(anna.folder))
        probe.pretend([url])
        await library.refreshClients()
        XCTAssertTrue(library.records.contains { $0.id == "anna" }, "never dropped while it downloads")
        XCTAssertEqual(library.downloadingClients.map(\.lastPathComponent), ["anna"])
        XCTAssertThrowsError(try library.createFolder(for: Client(id: "anna", name: "Anna"), persona: "fx-studio", in: clientsFolder)) { error in
            XCTAssertEqual(error.localizedDescription, ClientStore.ClientDownloading().localizedDescription)
        }
        XCTAssertThrowsError(try library.createClient(Client(name: "Anna"), persona: "fx-studio", in: clientsFolder))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: clientsFolder.path).sorted(), ["anna"], "no anna-2")
        probe.download(url)
        await library.refreshClients()
        XCTAssertEqual(library.downloadingClients, [])
        XCTAssertTrue(library.records.contains { $0.id == "anna" })
    }

    /// The DEV client page is never published with no documents because documents.json couldn't be read.
    func testTheClientPageIsNotPublishedWhileItsDocumentsCanNotBeRead() async throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Page"), in: clientsFolder)
        let url = DocumentStore.registryURL(try XCTUnwrap(client.folder))
        try Data("{ not json".utf8).write(to: url)
        library.reloadClients()
        XCTAssertEqual(library.clientPageRefusal(for: client), Library.clientPageUnread)
        // Put right (downloaded, or fixed on another Mac).
        try Data(#"{"version": 1, "documents": []}"#.utf8).write(to: url)
        await library.refreshClients()
        XCTAssertNil(library.clientPageRefusal(for: client))
        probe.pretend([url])
        XCTAssertEqual(library.clientPageRefusal(for: client), Library.clientPageUnread, "evicted since")
        probe.download(url)
    }

    private func pdf(_ name: String) throws -> URL {
        let url = root.appending(path: "PDFs/\(UUID().uuidString)/\(name)")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4 fake".utf8).write(to: url)
        return url
    }

    /// The refusal comes before the file step: nothing is moved to the Trash or copied in when the change to
    /// documents.json would be refused (unread, still downloading, from a newer LightTable).
    func testAFileIsNeverTrashedOrCopiedInWhenTheListCanNotBeChanged() async throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Files"), in: clientsFolder)
        let folder = try XCTUnwrap(client.folder)
        try library.addDocuments(from: [try pdf("Contract.pdf")], for: client)
        let entry = try XCTUnwrap(library.documents(for: client).first)
        let file = try XCTUnwrap(DocumentStore.fileURL(entry, in: folder))
        let registry = DocumentStore.registryURL(folder)
        let good = try Data(contentsOf: registry)
        // A stand-in Trash folder of the test's own: nothing goes to the real Trash.
        let standIn = try self.folder("Stand-in Trash")
        let moved = Locked<[URL]>([])
        let trash: (URL) throws -> URL? = { url in
            let to = standIn.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            moved.mutate { $0.append(to) }
            return to
        }
        for layout in ["dataless", "newer"] {
            if layout == "dataless" { probe.pretend([registry]) } else { try Data(#"{"version": 99, "documents": []}"#.utf8).write(to: registry) }
            XCTAssertThrowsError(try library.trashFile(of: entry, for: client, trash: trash), layout)
            XCTAssertEqual(moved.value, [], "\(layout): refused before the move")
            XCTAssertTrue(fm.fileExists(atPath: file.path), "\(layout): the PDF was not moved to the Trash")
            let names = try fm.contentsOfDirectory(atPath: DocumentStore.filesFolder(folder).path)
            XCTAssertThrowsError(try library.addDocuments(from: [try pdf("Invoice.pdf")], for: client), layout)
            XCTAssertThrowsError(try library.attachFile(try pdf("Signed.pdf"), to: entry, for: client), layout)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: DocumentStore.filesFolder(folder).path), names, "\(layout): nothing copied in")
            probe.download(registry)
            try good.write(to: registry)
        }
        // The list changes on another Mac between the check and the change: the PDF is put back where it was.
        let racing: (URL) throws -> URL? = { url in
            let to = try trash(url)
            try Data(#"{"version": 99, "documents": []}"#.utf8).write(to: registry)
            return to
        }
        XCTAssertThrowsError(try library.trashFile(of: entry, for: client, trash: racing))
        XCTAssertTrue(fm.fileExists(atPath: file.path), "put back")
        try good.write(to: registry)
        // And when nothing stands in the way, the PDF goes and the entry stays with no file.
        try library.trashFile(of: entry, for: client, trash: trash)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertNil(DocumentStore.read(folder).first { $0.id == entry.id }?.file)
    }

    /// A change is merged field by field onto the entry on disk; an entry gone from disk is said, never re-made, and
    /// one never read here is no longer ignored silently.
    func testChangingADocumentKeepsFieldsChangedElsewhereAndSaysWhenItIsGone() async throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Merge"), in: clientsFolder)
        let folder = try XCTUnwrap(client.folder)
        let contract = ClientDocument(type: .contract, title: "Contract"), release = ClientDocument(type: .release, title: "Release")
        try DocumentStore.write([contract, release], in: folder)
        library.reloadClients()
        var elsewhere = contract
        elsewhere.status = .signed
        try DocumentStore.write([elsewhere, release], in: folder)
        var here = contract
        here.title = "Contract, 2027"
        try library.changeDocument(here, for: client)
        let merged = try XCTUnwrap(DocumentStore.read(folder).first { $0.id == contract.id })
        XCTAssertEqual(merged.title, "Contract, 2027")
        XCTAssertEqual(merged.status, .signed, "the other Mac's change is kept")

        try DocumentStore.write([elsewhere], in: folder)
        var gone = release
        gone.title = "Release, edited"
        XCTAssertThrowsError(try library.changeDocument(gone, for: client)) { error in
            XCTAssertEqual(error.localizedDescription, Library.DocumentGone().localizedDescription)
        }
        XCTAssertEqual(DocumentStore.read(folder).map(\.id), [contract.id], "never re-made")
        XCTAssertThrowsError(try library.changeDocument(ClientDocument(type: .other, title: "Never read"), for: client), "not silent")
    }

    // MARK: D. What Home and the photoshoot say meanwhile

    /// A photoshoot whose photoshoot.json is downloading stays on Home by its folder, as downloading, never as removed;
    /// it is no photoshoot meanwhile, so nothing (Delete, Clean Up) can act on it; once down it is listed as before.
    func testAPhotoshootWhoseRecordIsDownloadingStaysOnHomeAsDownloading() async throws {
        let library = library()
        let shoot = try photoshoot("Waiting", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        probe.pretend([url])
        await library.refreshAll(.explicit)
        XCTAssertEqual(library.downloadingPhotoshoots.map(\.standardizedFileURL), [shoot.folder.standardizedFileURL])
        XCTAssertNil(library.photoshoot(shoot.id), "nothing can act on it meanwhile")
        library.reloadPhotoshoots()
        XCTAssertEqual(library.downloadingPhotoshoots.count, 1, "on the main thread's reading too, without waiting")
        let before = library.downloadRefreshes
        probe.download(url)
        await until("the refresh the download starts") { library.downloadRefreshes > before }
        XCTAssertEqual(library.downloadingPhotoshoots, [])
        XCTAssertNotNil(library.photoshoot(shoot.id))
    }

    /// picks.json downloading says so, not "can't be read"; Delete waits; once down the marks appear.
    func testPicksStillDownloadingSaySoAndAppearOnceDown() async throws {
        let library = library()
        let shoot = try photoshoot("Picks", in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try Data(#"{"version": 1, "stages": {"editing": {"files": {"A.CR3": {"selected": "2026-11-15T10:00:00Z"}}}}}"#.utf8).write(to: url)
        probe.pretend([url])
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picksReadProblem(of: shoot), Library.downloadingPicksNotice)
        XCTAssertTrue(library.picksDownloading(shoot))
        let plan = await library.deletePlan(["A.CR3"], of: shoot)
        XCTAssertNil(plan, "never planned from no picks")
        probe.download(url)
        await library.reloadPicks(of: shoot)
        XCTAssertNil(library.picksReadProblem(of: shoot))
        XCTAssertFalse(library.picksDownloading(shoot))
        XCTAssertEqual(library.picks(.editing, of: shoot), ["A.CR3"])
        // Not JSON is still "can't be read".
        try Data("{ not json".utf8).write(to: url)
        await library.reloadPicks(of: shoot)
        XCTAssertEqual(library.picksReadProblem(of: shoot), Library.unreadablePicksNotice)
    }
}
