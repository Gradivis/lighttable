//
//  AlphaFiftyFiveReviewThreeTests.swift
//  LightTableTests
//
//  Alpha 55 review fixes 3. Fake settings, photoshoots, galleries and clients in a
//  temporary folder of the test's own; moves to the Trash go to a stand-in folder, credentials to a store of the test's
//  own, and nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftyFiveReviewThreeTests: XCTestCase {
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
            .appending(path: "LightTableAlpha55ReviewThree/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        clientsFolder = root.appending(path: "iCloud/Clients")
        standIn = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), clientsFolder!, standIn!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDown() { FileReads.hold = nil }

    private func library() -> Library {
        let folder = root.appending(path: "Settings/\(UUID().uuidString)")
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
            try Data((0..<(40_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ n) }).write(to: url)
            return url
        }
        return Ingest.run(files, from: card, into: shoot).copied
    }

    private func toStandIn(_ url: URL) throws -> URL? {
        let to = standIn.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
        try fm.moveItem(at: url, to: to)
        return to
    }

    /// The file as it is: its bytes, modification date and file number (an atomic rewrite gives a new file number).
    private func stamp(_ url: URL) throws -> (Data, Date?, Int?) {
        let a = try fm.attributesOfItem(atPath: url.path)
        return (try Data(contentsOf: url), a[.modificationDate] as? Date, (a[.systemFileNumber] as? NSNumber)?.intValue)
    }

    // MARK: 1. Opening settings writes nothing

    /// A launch with valid, non-empty personas.json and places.json writes neither, and gives no notice.
    func testOpeningExistingSettingsWritesNothing() throws {
        let settings = try folder("Settings")
        let made = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        made.add(name: "Studio One")
        let places = StoragePlaces(folder: settings)
        places.lastPersona = ["anna": "studio-one"]
        let urls = [settings.appending(path: "personas.json"), settings.appending(path: "places.json")]
        let before = try urls.map(stamp)
        SaveNotice.shared.reset()
        let opened = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        let placesAgain = StoragePlaces(folder: settings)
        XCTAssertFalse(opened.personas.isEmpty, "non-empty, as the regression needs")
        XCTAssertEqual(placesAgain.lastPersona, ["anna": "studio-one"])
        for (url, was) in zip(urls, before) {
            let now = try stamp(url)
            XCTAssertEqual(now.0, was.0, url.lastPathComponent)
            XCTAssertEqual(now.1, was.1, "\(url.lastPathComponent): not rewritten (modification date)")
            XCTAssertEqual(now.2, was.2, "\(url.lastPathComponent): not replaced (file number)")
        }
        XCTAssertNil(SaveNotice.shared.message)
    }

    /// Alpha 47's "nothing at launch", with a non-empty personas.json from a newer LightTable.
    func testANewerNonEmptyPersonasJSONGivesNoNoticeAtLaunch() throws {
        let settings = try folder("Settings newer")
        let made = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        made.add(name: "Studio One")
        let url = settings.appending(path: "personas.json")
        var json = try XCTUnwrap(JSONFile.read(url))
        json["version"] = 9
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let before = try stamp(url)
        SaveNotice.shared.reset()
        let opened = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        XCTAssertFalse(opened.personas.isEmpty)
        XCTAssertNil(SaveNotice.shared.message, "nothing at launch")
        XCTAssertEqual(try stamp(url).0, before.0)
        SaveNotice.shared.reset()
    }

    // MARK: 2. Downloading, damaged and newer are said apart

    func testDeleteSaysWhetherOriginalsJSONIsDownloadingDamagedOrNewer() throws {
        let folder = try folder("Words")
        let url = folder.appending(path: OriginalsIndex.fileName)
        try Data(#"{"version": 1, "originals": {}}"#.utf8).write(to: url)
        XCTAssertNil(OriginalsIndex.deleteRefusal(name: "Rooftops", in: folder))
        probe.pretend([url])
        XCTAssertEqual(OriginalsIndex.deleteRefusal(name: "Rooftops", in: folder)?.notice, OriginalsIndex.notReady("nothing was deleted"))
        probe.download(url)
        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(OriginalsIndex.deleteRefusal(name: "Rooftops", in: folder)?.notice,
                       "Rooftops: originals.json can't be read (it may be damaged), so nothing was deleted. Open the photoshoot's folder to check it, or restore it from a .bak copy beside it if there is one.")
        try Data(#"{"version": 9, "originals": {}}"#.utf8).write(to: url)
        XCTAssertEqual(OriginalsIndex.deleteRefusal(name: "Rooftops", in: folder)?.notice,
                       "Rooftops: originals.json was written by a newer LightTable, so nothing was deleted.")
    }

    // MARK: 3. A change waiting to be saved when an evicted gallery.json comes down

    func testAChangeWaitingToBeSavedIsNotLostWhenGalleryJSONComesDown() async throws {
        let folder = try folder("Gallery")
        let url = folder.appending(path: Gallery.sidecarName)
        try Data(#"{"contract_version": 1, "name": "Real"}"#.utf8).write(to: url)
        let gallery = Gallery(folder: folder, scan: false)
        probe.pretend([url])
        XCTAssertTrue(gallery.sidecarNotReady)
        probe.download(url)
        gallery.setRating(5, for: ["a.jpg"])
        await gallery.refresh()
        XCTAssertEqual(gallery.mark("a.jpg").rating, 5, "the rating made before the refresh is kept")
        gallery.save(credentials: CredentialStore(keys: KeyStore.memory().store, legacyFile: nil))
        XCTAssertNil(gallery.saveProblem)
        let photos = JSONFile.read(url)?["photos"] as? [String: Any]
        XCTAssertEqual((photos?["a.jpg"] as? [String: Any])?["rating"] as? Int, 5)
        XCTAssertEqual(JSONFile.read(url)?["name"] as? String, "Real")
    }

    // MARK: 4. originals.json going away part way through a run

    func testOriginalsMovedDuringARunAreMarkedRemovedEvenIfTheIndexGoesAway() async throws {
        let library = library()
        let shoot = try photoshoot("Long run", in: library)
        let keys = try ingested(3, into: shoot)
        try await library.setFlagged(Set(keys), true, in: shoot)
        let groups = await library.batchDeletePlan()
        let index = shoot.folder.appending(path: OriginalsIndex.fileName)
        // After the first move, originals.json is evicted; the rest still move.
        var calls = 0
        let outcome = BatchDelete.run(groups, excluding: [], protected: [], trash: { url in
            calls += 1
            _ = try self.toStandIn(url)
            if calls == 1 { self.probe.pretend([index]) }
        })
        XCTAssertEqual(outcome.moved, 3)
        probe.download(index)
        let entries = try XCTUnwrap(OriginalsIndex.readChecked(in: shoot.folder))
        XCTAssertTrue(keys.allSatisfy { entries[$0]?.removed != nil }, "every original moved is marked removed")
    }

    /// An original that can't be moved after all has its mark taken off again.
    func testAnOriginalThatCanNotBeMovedIsNotLeftMarkedRemoved() async throws {
        let library = library()
        let shoot = try photoshoot("One stays", in: library)
        let keys = try ingested(2, into: shoot)
        try await library.setFlagged(Set(keys), true, in: shoot)
        let groups = await library.batchDeletePlan()
        let outcome = BatchDelete.run(groups, excluding: [], protected: [], trash: { url in
            if url.lastPathComponent == "IMG_0002.CR2" { throw CocoaError(.fileWriteNoPermission) }
            _ = try self.toStandIn(url)
        })
        XCTAssertEqual(outcome.moved, 1)
        let entries = try XCTUnwrap(OriginalsIndex.readChecked(in: shoot.folder))
        let stays = try XCTUnwrap(keys.first { $0.hasSuffix("IMG_0002.CR2") })
        XCTAssertNil(entries[stays]?.removed, "not left marked removed")
        XCTAssertNotNil(entries[keys.first { $0.hasSuffix("IMG_0001.CR2") }!]?.removed)
    }

    // MARK: 6. A new contract refused after its file was written

    func testANewContractRefusedAfterItsFileWasWrittenPutsTheFileInTheTrashOrSaysSo() throws {
        let library = library()
        let client = try ClientStore.create(Client(name: "Contract"), in: clientsFolder)
        let folder = try XCTUnwrap(client.folder)
        let registry = DocumentStore.registryURL(folder)
        try DocumentStore.write([], in: folder)
        library.reloadClients()
        let templates = try self.folder("Templates")
        let template = ContractTemplate(url: templates.appending(path: "Wedding.md"))
        try Data("# Wedding\n".utf8).write(to: template.url)
        let good = try Data(contentsOf: registry)
        for trashWorks in [true, false] {
            try good.write(to: registry)
            // The check passes; then documents.json changes on another Mac before the entry is added.
            let reads = Locked(0)
            FileReads.hold = { url in
                guard url.standardizedFileURL == registry.standardizedFileURL else { return }
                reads.mutate { $0 += 1 }
                if reads.value == 2 { try? Data(#"{"version": 99, "documents": []}"#.utf8).write(to: registry) }
            }
            let trash: (URL) throws -> URL? = trashWorks ? toStandIn : { _ in throw CocoaError(.fileWriteNoPermission) }
            XCTAssertThrowsError(try library.newContract(from: template, for: client, trash: trash)) { error in
                if trashWorks {
                    XCTAssertFalse(error.localizedDescription.contains("couldn't be moved to the Trash"))
                } else {
                    XCTAssertTrue(error.localizedDescription.contains("couldn't be moved to the Trash, so it is still in the client's documents folder"),
                                  error.localizedDescription)
                }
            }
            FileReads.hold = nil
            let left = (try? fm.contentsOfDirectory(atPath: DocumentStore.filesFolder(folder).path)) ?? []
            if trashWorks {
                XCTAssertEqual(left, [], "the contract file went to the Trash")
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: standIn.path).count, 1)
            } else {
                XCTAssertEqual(left.count, 1, "left, and said")
            }
        }
    }
}
