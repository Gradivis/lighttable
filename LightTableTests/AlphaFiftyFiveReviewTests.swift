//
//  AlphaFiftyFiveReviewTests.swift
//  LightTableTests
//
//  Alpha 55 review fixes ("Review fixes"). Fake photoshoots, galleries and clients in a
//  temporary folder of the test's own; Batch Delete's and Clean Up's moves go to a stand-in Trash folder, a file "gone"
//  is moved aside into the test's folder, and nothing is ever deleted or put in the real Trash.
//

import XCTest

@MainActor
final class AlphaFiftyFiveReviewTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var clientsFolder: URL!
    private var standIn: URL!
    private let fm = FileManager.default
    private var probe: DatalessProbe { JSONFile.datalessProbe }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha55Review/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        clientsFolder = root.appending(path: "iCloud/Clients")
        standIn = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), clientsFolder!, standIn!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func library(settings: URL? = nil) -> Library {
        let folder = settings ?? root.appending(path: "Settings/\(UUID().uuidString)")
        let registry = PersonaRegistry(folder: folder, keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
        p.clientsFolder = FolderRef(clientsFolder)
        registry.update(p)
        let places = StoragePlaces(folder: folder)
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func ingested(_ count: Int, into shoot: Photoshoot) throws -> [String] {
        let card = try folder("Card-\(UUID().uuidString.prefix(6))")
        let files = try (1...count).map { n -> URL in
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(50_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            return url
        }
        let copied = Ingest.run(files, from: card, into: shoot).copied
        XCTAssertEqual(copied.count, count)
        return copied
    }

    private var trash: (URL) throws -> Void {
        { [standIn] url in try FileManager.default.moveItem(at: url, to: standIn!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
    }

    private func moved() -> [String] { (try? fm.contentsOfDirectory(atPath: standIn.path)) ?? [] }

    /// Moves a file aside into the test's own folder (never removed), as if it were gone.
    private func aside(_ url: URL) throws {
        let to = root.appending(path: "Aside/\(UUID().uuidString)/\(url.lastPathComponent)")
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: url, to: to)
    }

    // MARK: 1. Batch Delete and Delete check originals.json first

    /// With originals.json downloading or unreadable, nothing could be marked removed, so the next ingest would copy the
    /// deleted originals back: Batch Delete (its plan, the sheet's run and the run itself) and Delete move nothing.
    func testBatchDeleteAndDeleteMoveNothingWhileTheOriginalsIndexCanNotBeRead() async throws {
        for layout in ["dataless", "unreadable"] {
            let library = library()
            let shoot = try photoshoot("Delete \(layout)", in: library)
            let keys = try ingested(2, into: shoot)
            try await library.setFlagged(Set(keys), true, in: shoot)
            let groups = await library.batchDeletePlan()
            XCTAssertEqual(groups.first?.items.count, 2, layout)
            let index = shoot.folder.appending(path: OriginalsIndex.fileName)
            if layout == "dataless" { probe.pretend([index]) } else { try Data("{ not json".utf8).write(to: index) }

            if layout == "dataless" {
                let (kept, refused) = library.withoutCleanup(groups)
                XCTAssertTrue(kept.isEmpty, "left out of the run")
                XCTAssertEqual(refused.map(\.reason), [OriginalsIndex.notReadyReason, OriginalsIndex.notReadyReason])
            }
            let words = try XCTUnwrap(OriginalsIndex.deleteRefusal(name: shoot.record.name, in: shoot.folder), layout)
            if layout == "dataless" {
                XCTAssertEqual(words.notice, OriginalsIndex.notReady("nothing was deleted"))
            } else {
                XCTAssertEqual(words.notice, "\(shoot.record.name): originals.json can't be read (it may be damaged), so nothing was deleted. Open the photoshoot's folder to check it, or restore it from a .bak copy beside it if there is one.")
                XCTAssertFalse(words.notice.contains("downloading"), "damaged is never \"try again in a moment\"")
            }
            let outcome = await library.startBatchDelete(groups, excluding: [], trash: trash)
            XCTAssertEqual(outcome.moved, 0, layout)
            XCTAssertEqual(Set(outcome.failures.map(\.reason)), [words.reason], layout)
            let direct = BatchDelete.run(groups, excluding: [], protected: [], trash: trash)
            XCTAssertEqual(direct.moved, 0, "\(layout): the run itself checks again")
            let plan = await library.deletePlan(Set(keys), of: shoot)
            XCTAssertNil(plan, layout)
            XCTAssertEqual(library.deleteProblem(of: shoot), words.notice, layout)
            XCTAssertEqual(moved(), [], "\(layout): nothing moved")
            probe.download(index)
        }
    }

    // MARK: 2. A gallery.json evicted after the gallery opened

    /// Publishing says it is downloading (and asks iCloud for it); once down, the next refresh reads it again and the
    /// gallery can be published, with no relaunch.
    func testAGalleryEvictedAfterOpeningIsAskedForAndReadAgainOnceDown() async throws {
        let folder = try folder("Gallery")
        let url = folder.appending(path: Gallery.sidecarName)
        try Data(#"{"contract_version": 1, "name": "Before"}"#.utf8).write(to: url)
        let gallery = Gallery(folder: folder, scan: false)
        XCTAssertFalse(gallery.sidecarNotReady)
        // Evicted; meanwhile another Mac renamed it.
        try Data(#"{"contract_version": 1, "name": "Renamed elsewhere"}"#.utf8).write(to: url)
        probe.pretend([url])
        XCTAssertThrowsError(try PublishPlan.check(gallery)) { error in
            XCTAssertEqual(error.localizedDescription, Gallery.unreadPublishProblem)
        }
        XCTAssertTrue(Gallery.unreadPublishProblem.hasPrefix("gallery.json is still being downloaded from iCloud"))
        XCTAssertGreaterThan(probe.asks(url), 0, "iCloud is asked for it")
        await gallery.refresh()
        XCTAssertTrue(gallery.sidecarNotReady, "still down there")
        probe.download(url)
        await gallery.refresh()
        XCTAssertFalse(gallery.sidecarNotReady)
        XCTAssertEqual(gallery.name, "Renamed elsewhere", "read again once down")
        do { try PublishPlan.check(gallery) } catch {
            XCTAssertNotEqual(error.localizedDescription, Gallery.unreadPublishProblem)
        }
    }

    // MARK: 6. A new contract with documents.json not changeable

    func testANewContractWritesNoFileWhenTheListCanNotBeChanged() throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Contract"), in: clientsFolder)
        let folder = try XCTUnwrap(client.folder)
        try Data("{ not json".utf8).write(to: DocumentStore.registryURL(folder))
        library.reloadClients()
        let templates = try self.folder("Templates")
        let template = ContractTemplate(url: templates.appending(path: "Wedding.md"))
        try Data("# Wedding\n".utf8).write(to: template.url)
        XCTAssertThrowsError(try library.newContract(from: template, for: client))
        let files = (try? fm.contentsOfDirectory(atPath: DocumentStore.filesFolder(folder).path)) ?? []
        XCTAssertEqual(files, [], "no orphan contract file")
    }

    // MARK: 7. Settings that come down gone or unreadable

    /// personas.json and places.json were downloading; once no longer evicted they are opened as at launch even when
    /// the file is then gone, so "Reading your settings" never stays for ever.
    func testSettingsNoLongerDownloadingAreOpenedEvenWhenTheFileIsGone() async throws {
        let settings = try folder("Settings")
        _ = library(settings: settings)
        let personasURL = settings.appending(path: "personas.json"), placesURL = settings.appending(path: "places.json")
        probe.pretend([personasURL, placesURL])
        let personas = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        let places = StoragePlaces(folder: settings)
        XCTAssertTrue(personas.notReady)
        XCTAssertTrue(places.notReady)
        try aside(personasURL)
        try aside(placesURL)
        probe.download(personasURL)
        probe.download(placesURL)
        await personas.readAgainIfNotReady()
        await places.readAgainIfNotReady()
        XCTAssertFalse(personas.notReady, "not stuck reading for ever")
        XCTAssertFalse(places.notReady)
    }

    // MARK: 8. The Keychain changes only with gallery.json

    func testARefusedGallerySaveLeavesTheKeychainAsItWas() throws {
        let folder = try folder("Newer gallery")
        let url = folder.appending(path: Gallery.sidecarName)
        try Data(#"{"contract_version": 1, "name": "Real"}"#.utf8).write(to: url)
        let gallery = Gallery(folder: folder, scan: false)
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        let before = store.secrets(for: folder)
        try Data(#"{"contract_version": 99, "name": "From a newer LightTable"}"#.utf8).write(to: url)
        gallery.master.pin = "246810"
        gallery.save(credentials: store)
        XCTAssertNotNil(gallery.saveProblem)
        XCTAssertEqual(store.secrets(for: folder), before, "the PIN is not stored while gallery.json was not written")
    }

    // MARK: 3. A download arriving while a refresh runs

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    /// A photoshoot.json that comes down after the running refresh has read it (still dataless) is read by one more
    /// refresh when that one ends, so Home never keeps saying "Downloading from iCloud" until the next activation.
    func testADownloadArrivingWhileARefreshRunsIsNotDropped() async throws {
        let library = library()
        let a = try photoshoot("A", in: library), b = try photoshoot("B", in: library)
        let aRecord = a.folder.appending(path: PhotoshootRecord.fileName), bRecord = b.folder.appending(path: PhotoshootRecord.fileName)
        probe.pretend([aRecord])
        await library.refreshAll(.explicit)
        XCTAssertEqual(library.downloadingPhotoshoots.count, 1)
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let armed = Locked(true)
        FileReads.hold = { url in
            guard url.standardizedFileURL == bRecord.standardizedFileURL, armed.value, !Thread.isMainThread else { return }
            armed.mutate { $0 = false }
            held.signal()
            _ = release.wait(timeout: .now() + 10)
        }
        defer { FileReads.hold = nil }
        let before = library.downloadRefreshes
        // Something else came down: a refresh starts, and is held while it reads B's record (A already read, dataless).
        NotificationCenter.default.post(name: JSONFile.downloaded, object: bRecord)
        let ok = await Task.detached { held.wait(timeout: .now() + 10) == .success }.value
        XCTAssertTrue(ok, "the refresh reached B")
        // A comes down now, during that refresh.
        probe.download(aRecord)
        try await Task.sleep(for: .milliseconds(100))
        release.signal()
        await until("A listed") { library.photoshoot(a.id) != nil && library.downloadRefresh == nil }
        XCTAssertEqual(library.downloadingPhotoshoots, [])
        XCTAssertGreaterThanOrEqual(library.downloadRefreshes - before, 2, "one more refresh ran")
    }

    // MARK: 4. Asks never wait behind stuck reads

    /// Four background reads stuck waiting for iCloud never hold up the asks for other files, at most four wait at once,
    /// and a path already being asked for is not asked for again until that ask has run. The wait's end is announced.
    func testAsksHaveTheirOwnQueueAndArePendingOnlyOnce() async throws {
        let folder = try folder("Probe")
        let urls = try (1...6).map { n -> URL in
            let url = folder.appending(path: "record-\(n).json")
            try Data("{}".utf8).write(to: url)
            return url
        }
        let gate = DispatchSemaphore(value: 0), askGate = DispatchSemaphore(value: 0)
        let waiting = Locked(0), timeouts = Locked<[TimeInterval]>([]), asked = Locked<[String]>([])
        let own = DatalessProbe(wait: { _, timeout in
            waiting.mutate { $0 += 1 }
            timeouts.mutate { $0.append(timeout) }
            _ = gate.wait(timeout: .now() + 10)
            waiting.mutate { $0 -= 1 }
        }, ask: { url in
            asked.mutate { $0.append(url.lastPathComponent) }
            if url == urls[0] { _ = askGate.wait(timeout: .now() + 10) }
        }, timeout: 7)
        let announced = Locked<Set<String>>([])
        let observer = NotificationCenter.default.addObserver(forName: JSONFile.downloaded, object: nil, queue: nil) { note in
            if let url = note.object as? URL, url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
                announced.mutate { $0.insert(url.lastPathComponent) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        for url in urls { own.ask(url) }
        own.ask(urls[0])
        own.ask(urls[0])
        await until("every file asked for while four reads are stuck") { Set(asked.value).count == 6 }
        await until("four reads waiting") { waiting.value == 4 }
        XCTAssertEqual(waiting.value, 4, "never more than four at once")
        XCTAssertEqual(asked.value.filter { $0 == "record-1.json" }.count, 1, "no second ask while the first is pending")
        XCTAssertEqual(Set(timeouts.value), [7])
        askGate.signal()
        for _ in urls { gate.signal() }
        await until("every wait announced") { announced.value.count == 6 }
        XCTAssertTrue(urls.allSatisfy { !own.isWaiting($0) })
    }

    // MARK: 5. Only the files a refresh reads, and only this library's

    func testOnlyRecordsThisLibraryReadsStartARefresh() async throws {
        let library = library(), other = self.library()
        let shoot = try photoshoot("Mine", in: library), theirs = try photoshoot("Theirs", in: other)
        let start = library.downloadRefreshes, ignored = library.downloadsIgnored
        for url in [shoot.folder.appending(path: OriginalsIndex.fileName), shoot.folder.appending(path: "backups.json"),
                    theirs.folder.appending(path: PhotoshootRecord.fileName)] {
            NotificationCenter.default.post(name: JSONFile.downloaded, object: url)
        }
        await until("the three announcements seen") { library.downloadsIgnored == ignored + 3 }
        XCTAssertNil(library.downloadRefresh, "no refresh started")
        XCTAssertEqual(library.downloadRefreshes, start, "originals.json, backups.json and another library's records start nothing")
        NotificationCenter.default.post(name: JSONFile.downloaded, object: shoot.folder.appending(path: PhotoshootPicks.fileName))
        await until("a refresh for its own picks.json") { library.downloadRefreshes > start }
    }

    // MARK: Review finding 9: Clean Up and a photoshoot still downloading

    func testCleanUpWaitsWhileAnotherPhotoshootIsDownloading() async throws {
        let library = library()
        let shoot = try photoshoot("Clean", in: library), other = try photoshoot("Other", in: library)
        let record = other.folder.appending(path: PhotoshootRecord.fileName)
        let bytes = try Data(contentsOf: record)
        probe.pretend([record])
        await library.refreshAll(.explicit)
        let refusal = await library.startCleanup(shoot)
        XCTAssertEqual(refusal, "The photoshoot.json of \u{201C}\(other.folder.lastPathComponent)\u{201D} is still being downloaded from iCloud, so LightTable can't yet tell whether it shares this RAW Workbench folder. Nothing was moved. Try again once it is down; if it never comes down, choose Remove This Photoshoot on it in Home.")
        XCTAssertEqual(try Data(contentsOf: record), bytes, "photoshoot.json untouched")
        XCTAssertTrue(refusal?.contains("\u{201C}\(other.folder.lastPathComponent)\u{201D}") == true, "the folder is named")
        // Never coming down: forgotten from Home (nothing on disk touched), and Clean Up no longer waits for it.
        library.forgetDownloading(other.folder)
        XCTAssertEqual(library.downloadingPhotoshoots, [])
        XCTAssertTrue(fm.fileExists(atPath: other.folder.path))
        let after = await library.startCleanup(shoot)
        XCTAssertNotEqual(after, Library.cleanupWaitsForDownloads([other.folder]))
        probe.download(record)
    }
}
