//
//  AlphaFiftyFourCleanupTests.swift
//  LightTableTests
//
//  Alpha 54, group 3: the alpha 52 review's four follow-ups on Clean Up RAW Workbench. The
//  catalog moves whole or says plainly what moved; held backups are released when a check times out, is expired by
//  the sheet or is cancelled after timing out; a released backup starts with the records as read after the reload;
//  the "folder above the location" refusal holds for a folder that doesn't exist right now. The workbench, Backup Drive
//  and the Trash are temporary folders; nothing is ever deleted (the Trash is a stand-in folder).
//

import XCTest

@MainActor
final class AlphaFiftyFourCleanupTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var backupDrive: URL!
    private var trash: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha54Cleanup/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        backupDrive = root.appending(path: "Backup Drive")
        trash = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), trash!, backupDrive.appending(path: "Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here: the temporary folder is moved to the Trash at the end of the job.
    }

    // MARK: Fixtures (as AlphaFiftyTwoTests')

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        var d = places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        places.updateBackup(d)
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func raw(_ url: URL, bytes: Int, seed: UInt8 = 7) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    }

    @discardableResult
    private func ingest(_ count: Int = 3, bytes: Int = 300_000, into shoot: Photoshoot) throws -> [String] {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...count {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try raw(url, bytes: bytes + n, seed: UInt8(n))
            files.append(url)
        }
        let result = Ingest.run(files, from: card, into: shoot)
        XCTAssertEqual(result.copied.count, count)
        return result.copied
    }

    private var backupSeams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private var seams: CleanupSeams {
        var s = CleanupSeams()
        s.copy.discard = backupSeams.copy.discard
        s.lightroomRunning = { false }
        s.trash = { [trash] url in try FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func workbench(_ shoot: Photoshoot) -> URL { URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true) }

    private func regular(_ folder: URL) -> [String] {
        (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter {
            !$0.hasSuffix(".DS_Store") && (try? fm.attributesOfItem(atPath: folder.appending(path: $0).path)[.type] as? FileAttributeType) == .typeRegular
        }.sorted()
    }

    /// A photoshoot ingested and backed up, with a fake three-file catalog (no XMPs).
    private func readyShoot(_ name: String = "Rooftops", in given: Library? = nil) throws -> (Library, Photoshoot) {
        let library = given ?? library()
        let shoot = try photoshoot(name, in: library)
        try ingest(into: shoot)
        XCTAssertEqual(Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).copied, 3)
        let folder = workbench(shoot).appending(path: "Catalogue/Lightroom")
        try raw(folder.appending(path: "Rooftops.lrcat"), bytes: 40_000, seed: 11)
        try raw(folder.appending(path: "Rooftops.lrcat-data/settings.db"), bytes: 900, seed: 12)
        try raw(folder.appending(path: "Rooftops Previews.lrdata/A/0001.lrprev"), bytes: 5_000, seed: 13)
        library.reloadPhotoshoots()
        return (library, try XCTUnwrap(library.photoshoot(shoot.id)))
    }

    private func wait(_ semaphore: DispatchSemaphore) async -> Bool {
        await Task.detached { semaphore.wait(timeout: .now() + 20) == .success }.value
    }

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func setWorkbench(of shoot: Photoshoot, to path: String) throws {
        let record = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(record))
        json["photoDumpPath"] = path
        try JSONSerialization.data(withJSONObject: json).write(to: record)
    }

    /// A backup of `shoot` holding Backup Drive until the returned gate is signalled.
    private func holdTheBackupDrive(_ shoot: Photoshoot, in library: Library) async throws -> (BackupJob, DispatchSemaphore) {
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        var slow = backupSeams
        slow.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(shoot, seams: slow))
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        let ok = await wait(reached)
        XCTAssertTrue(ok, "the backup reached its first write")
        return (job, gate)
    }

    /// A clean-up of `shoot` waiting at its confirmation, and a twin photoshoot (same RAW Workbench folder) whose backup
    /// is queued behind another and held back by that clean-up.
    private func heldBackup(_ cleanup: CleanupSeams? = nil) async throws -> (Library, Photoshoot, Photoshoot, CleanupJob) {
        let (library, shoot) = try readyShoot()
        let other = try photoshoot("Other", in: library)
        try ingest(1, bytes: 200_000, into: other)
        let twin = try photoshoot("Twin", in: library)
        try ingest(1, bytes: 200_000, into: twin)
        let (running, gate) = try await holdTheBackupDrive(other, in: library)
        XCTAssertEqual(library.startBackup(try XCTUnwrap(library.photoshoot(twin.id)), seams: backupSeams), BackupWords.waiting("Backup Drive"))
        // The clean-up is held in its check while the twin's record comes to name the same folder (another Mac, say).
        let checking = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        let first = CallCount()
        var s = cleanup ?? seams
        s.lightroomRunning = { if first.count == 0 { first.add(); checking.signal(); held.wait() }; return false }
        let started = await library.startCleanup(shoot, seams: s)
        XCTAssertNil(started)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        let inCheck = await wait(checking)
        XCTAssertTrue(inCheck)
        try setWorkbench(of: twin, to: shoot.record.photoDumpPath)
        library.reloadPhotoshoots()
        gate.signal()
        await running.finished()
        held.signal()
        await job.finished()
        XCTAssertTrue(job.awaitingConfirmation)
        XCTAssertNil(library.backupJob(for: twin), "held while the check runs and its confirmation waits")
        return (library, shoot, try XCTUnwrap(library.photoshoot(twin.id)), job)
    }

    // MARK: (i) The catalog, whole or nothing

    private func catalogFiles(_ shoot: Photoshoot) -> [String] { regular(workbench(shoot).appending(path: "Catalogue/Lightroom")) }

    /// A Trash failure on a later catalog file: what moved is said plainly, the rest is left, the link is unchanged.
    func testATrashFailurePartWayThroughTheCatalogLeavesTheRestAndSaysWhichMoved() throws {
        let (library, shoot) = try readyShoot()
        let lrcat = workbench(shoot).appending(path: "Catalogue/Lightroom/Rooftops.lrcat").path
        XCTAssertNil(library.linkLightroomCatalog(lrcat, of: shoot))
        let linked = try XCTUnwrap(library.photoshoot(shoot.id))
        let plan = Cleanup.prepare(linked, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.catalogComplete)
        let order = Locked<[String]>([])
        var s = seams
        let move = seams.trash
        s.trash = { url in
            if url.path.contains("/Catalogue/Lightroom/") {
                order.mutate { $0.append(url.lastPathComponent) }
                if order.value.count == 2 { throw CocoaError(.fileWriteNoPermission) }
            }
            try move(url)
        }
        let result = Cleanup.clear(plan, shoot: linked, seams: s)
        XCTAssertEqual(result.catalog, 1)
        XCTAssertEqual(order.value.count, 2, "nothing after the failure is tried")
        XCTAssertEqual(catalogFiles(linked).count, 2, "the rest is left together")
        let moved = try XCTUnwrap(plan.catalog.first).key
        XCTAssertTrue(result.problems.contains(CleanupWords.catalogPartlyMoved([moved], destination: "Backup Drive")), "\(result.problems)")
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.lightroomCatalog ?? "", lrcat, "the link is not rewritten")
        XCTAssertEqual(result.raws, 3)
    }

    /// A later catalog file changed after the first one moved: the same, never a catalog spread over two places quietly.
    func testALaterCatalogFileChangingPartWayLeavesTheRestAndSaysWhichMoved() throws {
        let (library, shoot) = try readyShoot()
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertEqual(plan.catalog.count, 3)
        let later = plan.catalog[1].url
        var s = seams
        let move = seams.trash
        let first = CallCount()
        s.trash = { url in
            if url.path.contains("/Catalogue/Lightroom/"), first.count == 0 {
                first.add()
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 4_000_000)], ofItemAtPath: later.path)
            }
            try move(url)
        }
        let result = Cleanup.clear(plan, shoot: shoot, seams: s)
        XCTAssertEqual(result.catalog, 1, "\(result.problems)")
        XCTAssertEqual(catalogFiles(shoot).count, 2)
        XCTAssertTrue(result.problems.contains(CleanupWords.catalogPartlyMoved([try XCTUnwrap(plan.catalog.first).key], destination: "Backup Drive")), "\(result.problems)")
    }

    /// Stop pressed once the catalog has begun to move is not acted on until the catalog is done.
    func testStopIsIgnoredOnceTheCatalogHasStartedToMove() throws {
        let (library, shoot) = try readyShoot()
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        let cancel = IngestCancel()
        var s = seams
        let move = seams.trash
        s.trash = { url in
            try move(url)
            if url.path.contains("/Catalogue/Lightroom/") { cancel.cancel() }
        }
        let result = Cleanup.clear(plan, shoot: shoot, cancel: cancel, seams: s)
        XCTAssertEqual(result.catalog, 3, "all of the catalog moved")
        XCTAssertEqual(catalogFiles(shoot), [])
        XCTAssertEqual(result.raws, 3)
        // Stop before the catalog still stops before it.
        let (other, again) = try readyShoot("Second")
        let second = Cleanup.prepare(again, to: other.places.backups[0], seams: seams)
        let early = IngestCancel()
        var t = seams
        t.trash = { url in try move(url); early.cancel() }
        let stopped = Cleanup.clear(second, shoot: again, cancel: early, seams: t)
        XCTAssertEqual(stopped.catalog, 0)
        XCTAssertEqual(catalogFiles(again).count, 3)
    }

    // MARK: (ii) Held backups are released

    /// The check times out (10 minutes; shortened here) with nothing else happening: the held backup starts.
    func testAHeldBackupStartsWhenTheCheckTimesOut() async throws {
        var s = seams
        s.checkLifetime = 0.4
        let (library, _, twin, job) = try await heldBackup(s)
        XCTAssertNil(library.backupJob(for: twin), "held while the confirmation waits")
        await until("the held backup to start") { library.backupJob(for: twin) != nil }
        XCTAssertFalse(job.awaitingConfirmation)
        await library.backupJob(for: twin)?.finished()
    }

    /// The sheet expires the check itself (the destination changed at Confirm): the held backup starts.
    func testAHeldBackupStartsWhenTheSheetExpiresTheCheck() async throws {
        let (library, _, twin, job) = try await heldBackup()
        XCTAssertNil(library.backupJob(for: twin))
        job.expire()
        XCTAssertFalse(job.awaitingConfirmation)
        let resumed = try XCTUnwrap(library.backupJob(for: twin), "started once the check was expired")
        await resumed.finished()
    }

    /// Cancel on a check that has timed out (and nothing expired it yet) still ends it and releases the backup.
    func testCancelOnATimedOutCheckReleasesTheHeldBackup() async throws {
        var s = seams
        s.checkLifetime = 3600
        let (library, _, twin, job) = try await heldBackup(s)
        job.now = { Date().addingTimeInterval(CleanupPlan.lifetime + 60) }
        XCTAssertFalse(job.awaitingConfirmation, "timed out")
        job.cancelConfirmation()
        XCTAssertTrue(job.cancelled)
        await library.endedRefresh?.value
        let resumed = try XCTUnwrap(library.backupJob(for: twin), "released by Cancel")
        await resumed.finished()
    }

    // MARK: (iii) A released backup starts with the records read after the reload

    func testABackupReleasedByAReloadStartsWithTheRecordsReadByThatReload() async throws {
        let (library, _, twin, _) = try await heldBackup()
        let own = bench.appending(path: "Fixture Studio/Twin elsewhere").path
        try fm.createDirectory(atPath: own, withIntermediateDirectories: true)
        // Changed on disk (another Mac, say); the reload reads it and expires the waiting check.
        try setWorkbench(of: twin, to: own)
        library.reloadPhotoshoots()
        let job = try XCTUnwrap(library.backupJob(for: twin), "released by the reload")
        XCTAssertEqual(job.shoot.record.photoDumpPath, own, "started with the record as the reload read it")
        await job.finished()
    }

    // MARK: (iv) The folder-above-a-root refusal with a folder that doesn't exist right now

    func testAFolderAboveAMissingRootIsRefusedWhateverItsCase() throws {
        let workbench = bench.appending(path: "Fixture Studio/Above")
        try fm.createDirectory(at: workbench, withIntermediateDirectories: true)
        let caseless = (try? workbench.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == false
        // The location, inside the workbench folder, written in another case and not there right now.
        let missing = workbench.deletingLastPathComponent().path + "/ABOVE/Location Not Made Yet"
        let paths = CleanupPaths.work(workbench.path, others: [], roots: [missing], destinations: [], resolving: nil)
        if caseless {
            XCTAssertTrue(paths.isRoot, "the test volume ignores case, so this is the same folder")
        }
        // On any volume: a missing path takes its nearest existing folder's case rule, never "case sensitive" by default.
        XCTAssertEqual(Library.workingCopyKey(missing).hasPrefix(Library.workingCopyKey(workbench.path) + "/"), caseless)
        XCTAssertTrue(CleanupPaths.work(workbench.path, others: [], roots: [workbench.path + "/Not Made Yet"], destinations: [], resolving: nil).isRoot)
    }

    // MARK: - 4. A backup or a clean-up ending reads the records off the main thread

    private func rename(_ shoot: Photoshoot, to name: String) throws {
        try JSONFile.write(shoot.folder.appending(path: PhotoshootRecord.fileName), version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["name"] = name
            return out
        }
    }

    /// A backup ends: the records are read again (another Mac's rename shows) without a read on the main thread.
    func testABackupEndingReadsThePhotoshootRecordsOffTheMainThread() async throws {
        let library = library()
        var shoots: [Photoshoot] = []
        for i in 0..<12 { shoots.append(try photoshoot(String(format: "Shoot %02d", i), in: library)) }
        try ingest(1, bytes: 200_000, into: shoots[0])
        let (job, gate) = try await holdTheBackupDrive(shoots[0], in: library)
        try rename(shoots[5], to: "Renamed on the other Mac")
        _ = FileReads.takeMainThreadReads(under: root)
        gate.signal()
        await job.finished()
        await library.endedRefresh?.value
        XCTAssertEqual(FileReads.takeMainThreadReads(under: root).filter { $0.hasSuffix(PhotoshootRecord.fileName) }, [],
                       "no photoshoot.json read on the main thread when a backup ends")
        XCTAssertEqual(library.photoshoot(shoots[5].id)?.record.name, "Renamed on the other Mac", "the records were read again")
    }

    /// A clean-up ends (here: Cancel at its confirmation): the same, and the backup it held back then starts.
    func testACleanUpEndingReadsThePhotoshootRecordsOffTheMainThreadThenReleasesItsBackups() async throws {
        let (library, shoot, twin, job) = try await heldBackup()
        try rename(shoot, to: "Renamed on the other Mac")
        _ = FileReads.takeMainThreadReads(under: root)
        job.cancelConfirmation()
        await library.endedRefresh?.value
        XCTAssertEqual(FileReads.takeMainThreadReads(under: root).filter { $0.hasSuffix(PhotoshootRecord.fileName) }, [],
                       "no photoshoot.json read on the main thread when a clean-up ends")
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.name, "Renamed on the other Mac")
        let resumed = try XCTUnwrap(library.backupJob(for: twin), "the held backup starts after the records are read")
        await resumed.finished()
    }

    /// A Clients folder chosen in Settings or on the Clients page: its clients are read off the main thread.
    func testChoosingAClientsFolderReadsItsClientsOffTheMainThread() async throws {
        let library = library()
        let folder = root.appending(path: "iCloud/Chosen Clients", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<5 { _ = try ClientStore.create(Client(name: "Client \(i)"), in: folder) }
        var p = try XCTUnwrap(library.personas.persona("fx-studio"))
        p.clientsFolder = FolderRef(folder)
        library.personas.update(p)
        _ = FileReads.takeMainThreadReads(under: root)
        await library.clientsFolderChanged()
        XCTAssertEqual(FileReads.takeMainThreadReads(under: root), [], "no client.json read on the main thread")
        XCTAssertEqual(library.records.count, 5)
    }
}
