//
//  TemporaryWorkingFolderTests.swift
//  LightTableTests
//
//  Slice 2a (data safety): while the RAW Workbench is not connected, a temporary working folder chosen for a photoshoot
//  takes its new ingests; the choice is kept on this Mac, never in photoshoot.json. Fake drives under a unique temporary
//  folder (VaultAlternateBackupTests' set-up); nothing is deleted.
//

import XCTest

@MainActor
final class TemporaryWorkingFolderTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var bench: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableTemporaryWorking/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        bench = volumes.appending(path: "RAW Workbench", directoryHint: .isDirectory)
        for folder in [bench!, root.appending(path: "Photography/Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true),
                   bench.path: VolumeFacts(mountPoint: bench.path, uuid: "BENCH-1", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here.
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func unplug(_ library: Library) {
        mounted[bench.path] = nil
        library.volumeProbe = probe
    }

    private func plugIn(_ library: Library) {
        mounted[bench.path] = VolumeFacts(mountPoint: bench.path, uuid: "BENCH-1", isLocal: true)
        library.volumeProbe = probe
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench)
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        return library
    }

    private func shoot(_ name: String = "Rooftops", in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func card(_ name: String) throws -> (URL, [URL]) {
        let card = root.appending(path: "Card-\(name)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(50_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        return (card, files)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func listing(_ url: URL) -> [String] { (fm.subpaths(atPath: url.path) ?? []).sorted() }

    func testTheStoreRoundTripsKeepsUnknownKeysAndKeepsPhotoshootsApart() throws {
        let library = library()
        let a = try self.shoot("Rooftops", in: library)
        let b = try self.shoot("Harbour", in: library)
        let settings = try self.folder("Store")
        let url = settings.appending(path: TemporaryWorkingFolders.fileName)
        try Data("{\"version\": 1, \"future\": \"kept\", \"folders\": {}}".utf8).write(to: url)
        let temp = try self.folder("Temp")
        let store = TemporaryWorkingFolders(folder: settings)
        XCTAssertTrue(store.writable)
        try store.set(a, folder: temp)
        XCTAssertEqual(TemporaryWorkingFolders(folder: settings).folder(for: a)?.path, temp.standardizedFileURL.path)
        XCTAssertNil(TemporaryWorkingFolders(folder: settings).folder(for: b), "one photoshoot's choice is not another's")
        let json = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(json["future"] as? String, "kept")
        XCTAssertEqual((json["version"] as? NSNumber)?.intValue, 1)
        try store.clear(a)
        XCTAssertNil(TemporaryWorkingFolders(folder: settings).folder(for: a))
        XCTAssertEqual(try XCTUnwrap(JSONFile.read(url))["future"] as? String, "kept")
    }

    func testAnUnreadableOrNewerFileIsTakenAsEmptyAndNeverOverwritten() throws {
        let library = library()
        let a = try self.shoot(in: library)
        let temp = try self.folder("Temp")
        let bodies = ["{ not json", "{\"version\": 99, \"folders\": {\"\(a.record.id)\": {\"path\": \"/somewhere\"}}}"]
        for (n, body) in bodies.enumerated() {
            let settings = try self.folder("Store-\(n)")
            let url = settings.appending(path: TemporaryWorkingFolders.fileName)
            try Data(body.utf8).write(to: url)
            let store = TemporaryWorkingFolders(folder: settings)
            XCTAssertFalse(store.writable)
            XCTAssertNil(store.folder(for: a))
            XCTAssertThrowsError(try store.set(a, folder: temp))
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), body)
            unplug(library)
            library.temporaryWorkingFolders = store
            let refusal = library.chooseTemporaryWorkingFolder(a, folder: temp)
            XCTAssertTrue(refusal?.hasPrefix("The choice couldn't be recorded") == true, refusal ?? "recorded")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), body)
            plugIn(library)
        }
    }

    func testRoutingFollowsTheWorkbenchAndKeepsTheChoice() throws {
        let library = library()
        let shoot = try self.shoot(in: library)
        let other = try self.shoot("Harbour", in: library)
        let normal = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true).path
        let temp = try self.folder("Temp")
        XCTAssertEqual(library.workingFolder(for: shoot).path, normal)
        XCTAssertEqual(library.chooseTemporaryWorkingFolder(shoot, folder: temp), TemporaryWorkingFolderWords.workbenchConnected)
        XCTAssertNil(library.temporaryWorkingFolders.folder(for: shoot))
        unplug(library)
        XCTAssertEqual(library.workingFolder(for: shoot).path, normal, "none chosen: nothing to stand in")
        XCTAssertNil(library.chooseTemporaryWorkingFolder(shoot, folder: temp))
        let expected = temp.appending(path: shoot.folder.lastPathComponent).appending(path: "Originals")
        // The temp folder may be written /var/... or /private/var/...: the same folder, compared without that prefix.
        func bare(_ url: URL) -> String { let p = url.standardizedFileURL.path; return p.hasPrefix("/private/") ? String(p.dropFirst(8)) : p }
        XCTAssertEqual(bare(library.workingFolder(for: shoot)), bare(expected))
        XCTAssertEqual(library.workingFolder(for: other).path, URL(fileURLWithPath: other.record.photoDumpPath, isDirectory: true).path,
                       "another photoshoot is not routed")
        XCTAssertEqual(listing(temp), [], "nothing is made until an ingest")
        plugIn(library)
        XCTAssertEqual(library.workingFolder(for: shoot).path, normal)
        XCTAssertEqual(library.temporaryWorkingFolders.folder(for: shoot)?.path, temp.standardizedFileURL.path, "kept for the merge")
        // A recorded folder that is not there is never used.
        unplug(library)
        try library.temporaryWorkingFolders.set(shoot, folder: root.appending(path: "Missing", directoryHint: .isDirectory))
        XCTAssertEqual(library.workingFolder(for: shoot).path, normal)
    }

    func testIngestLandsInTheTemporaryCopyAndNothingUnderTheMissingDrive() async throws {
        let library = library()
        let shoot = try self.shoot(in: library)
        let (card, files) = try self.card("A")
        unplug(library)
        let before = listing(bench)
        XCTAssertNil(library.startIngest(files, from: card, into: shoot), "none chosen: refused as before")
        XCTAssertTrue(library.ingestRefusal?.contains("is not connected") == true, library.ingestRefusal ?? "no refusal")
        let temp = try self.folder("Temp")
        XCTAssertNil(library.chooseTemporaryWorkingFolder(shoot, folder: temp))
        XCTAssertFalse(library.hasTemporaryCopy(for: shoot))
        let job = try XCTUnwrap(library.startIngest(files, from: card, into: shoot), library.ingestRefusal ?? "refused")
        XCTAssertTrue(library.ingestJob(for: shoot) === job)
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        XCTAssertEqual(listing(bench), before, "nothing written under the drive that is not connected")
        let copy = temp.appending(path: shoot.folder.lastPathComponent, directoryHint: .isDirectory)
        XCTAssertEqual(OriginalsIndex.readChecked(in: copy)?.count, 2, "the copy's own index")
        XCTAssertTrue(fm.fileExists(atPath: copy.appending(path: "ingest-run.json").path))
        XCTAssertEqual(OriginalsIndex.readChecked(in: shoot.folder)?.count ?? 0, 0, "the photoshoot's own index is not touched")
        XCTAssertTrue(library.hasTemporaryCopy(for: shoot))
        XCTAssertNil(library.backupJob(for: shoot), "a temporary copy is not backed up")
        XCTAssertEqual(library.chooseTemporaryWorkingFolder(shoot, folder: try self.folder("Elsewhere")), TemporaryWorkingFolderWords.alreadyHasCopy)
        XCTAssertEqual(library.temporaryWorkingFolders.folder(for: shoot)?.path, temp.standardizedFileURL.path)
        plugIn(library)
        XCTAssertEqual(library.workingFolder(for: shoot).path, URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true).path)
        XCTAssertTrue(library.hasTemporaryCopy(for: shoot), "still there for the merge")
    }

    func testTheGridListsTheTemporaryCopyOnlyWhileTheWorkbenchIsAway() async throws {
        let library = library()
        let shoot = try self.shoot(in: library)
        XCTAssertEqual(library.listedShoot(for: shoot).id, shoot.id, "connected: the photoshoot itself")
        XCTAssertFalse(library.listsTemporaryCopy(shoot))
        unplug(library)
        XCTAssertEqual(library.listedShoot(for: shoot).id, shoot.id, "away, none chosen: the photoshoot (the offline cache)")
        let temp = try self.folder("Temp")
        XCTAssertNil(library.chooseTemporaryWorkingFolder(shoot, folder: temp))
        XCTAssertEqual(library.listedShoot(for: shoot).id, shoot.id, "away, chosen but empty: the photoshoot (the offline cache)")
        let (card, files) = try self.card("B")
        let job = try XCTUnwrap(library.startIngest(files, from: card, into: shoot), library.ingestRefusal ?? "refused")
        await job.finished()
        let before = listing(bench)
        let ownIndex = OriginalsIndex.readChecked(in: shoot.folder)?.count ?? 0
        let listed = library.listedShoot(for: shoot)
        let copy = temp.appending(path: shoot.folder.lastPathComponent, directoryHint: .isDirectory)
        XCTAssertTrue(library.listsTemporaryCopy(shoot))
        XCTAssertEqual(listed.folder.standardizedFileURL, copy.standardizedFileURL, "away, with files: the temporary copy")
        func bare(_ path: String) -> String { path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path }
        XCTAssertEqual(bare(listed.record.photoDumpPath), bare(copy.appending(path: "Originals", directoryHint: .isDirectory).path))
        XCTAssertEqual(listed.record.id, shoot.record.id)
        XCTAssertEqual(Originals.list(listed.record.photoDumpPath).files.count, 2, "the copy's originals are listed")
        XCTAssertEqual(OriginalsIndex.read(in: listed.folder).count, 2, "and its own index is the one read")
        XCTAssertEqual(listing(bench), before, "listing the copy writes nothing under the drive that is not connected")
        XCTAssertEqual(OriginalsIndex.readChecked(in: shoot.folder)?.count ?? 0, ownIndex, "nor into the photoshoot's own index")
        plugIn(library)
        XCTAssertEqual(library.listedShoot(for: shoot).id, shoot.id, "back: the photoshoot's own originals again")
        XCTAssertTrue(library.hasTemporaryCopy(for: shoot), "the copy stays recorded")
        XCTAssertEqual(library.temporaryWorkingFolders.folder(for: shoot)?.path, temp.standardizedFileURL.path)
    }

    func testAnAwayCopyWhoseFolderIsGoneFallsBackToTheOfflineCache() async throws {
        let library = library()
        let shoot = try self.shoot(in: library)
        unplug(library)
        let temp = try self.folder("TempOnStick")
        XCTAssertNil(library.chooseTemporaryWorkingFolder(shoot, folder: temp))
        let (card, files) = try self.card("C")
        let job = try XCTUnwrap(library.startIngest(files, from: card, into: shoot), library.ingestRefusal ?? "refused")
        await job.finished()
        XCTAssertTrue(library.listsTemporaryCopy(shoot))
        // The recorded folder is not there (as when its own drive is unplugged); nothing is deleted to get there.
        XCTAssertTrue(library.temporaryWorkingFolders.writable)
        try library.temporaryWorkingFolders.set(shoot, folder: root.appending(path: "Not There", directoryHint: .isDirectory))
        XCTAssertEqual(library.listedShoot(for: shoot).id, shoot.id, "copy not there: the photoshoot (the offline cache)")
    }

    func testEachRefusedChoiceSaysWhyAndChangesNothing() throws {
        let library = library()
        let shoot = try self.shoot(in: library)
        let other = try self.shoot("Harbour", in: library)
        unplug(library)
        let standIn = volumes.appending(path: "Spare", directoryHint: .isDirectory)
        try fm.createDirectory(at: standIn, withIntermediateDirectories: true)
        let readOnly = try self.folder("ReadOnly")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let cases: [(URL, String)] = [
            (shoot.folder, TemporaryWorkingFolderWords.ownFolder),
            (dump, TemporaryWorkingFolderWords.ownFolder),
            (dump.appending(path: "Inside", directoryHint: .isDirectory), TemporaryWorkingFolderWords.ownFolder),
            (bench, TemporaryWorkingFolderWords.ownFolder),
            (other.folder, TemporaryWorkingFolderWords.otherShoot),
            // Another shoot's Workbench folder is on the unmounted drive here, so the drive check answers first.
            (URL(fileURLWithPath: other.record.photoDumpPath, isDirectory: true), AlternateBackupWords.notConnected),
            (standIn, AlternateBackupWords.notConnected),
            (bench.appending(path: "Elsewhere", directoryHint: .isDirectory), AlternateBackupWords.notConnected),
            (root.appending(path: "Missing", directoryHint: .isDirectory), AlternateBackupWords.notFolder),
            (readOnly, AlternateBackupWords.notWritable),
        ]
        for (folder, sentence) in cases {
            XCTAssertEqual(library.chooseTemporaryWorkingFolder(shoot, folder: folder), sentence, folder.path)
            XCTAssertNil(library.temporaryWorkingFolders.folder(for: shoot), folder.path)
        }
        let shared = try self.folder("Temp")
        XCTAssertNil(library.chooseTemporaryWorkingFolder(other, folder: shared))
        let inside = try self.folder("Temp/\(other.folder.lastPathComponent)")
        XCTAssertEqual(library.chooseTemporaryWorkingFolder(shoot, folder: inside), TemporaryWorkingFolderWords.otherTemporary)
        XCTAssertNil(library.temporaryWorkingFolders.folder(for: shoot))
        XCTAssertNil(library.chooseTemporaryWorkingFolder(shoot, folder: shared), "two photoshoots may share one temporary working folder")
        XCTAssertEqual(library.temporaryWorkingFolders.folder(for: other)?.path, shared.standardizedFileURL.path)
    }
}
