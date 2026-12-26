//
//  ArtemisBackupVerifyToolsTests.swift
//  LightTableTests
//
//  MCP slice 2 (lt-mcp2): start_backup, stop_backup and verify_photoshoot. The first two sit behind Settings › Artemis ›
//  "Allow Artemis to ingest and back up" (off until the user turns it on): off, they only ask and change nothing on disk;
//  on, they run. verify_photoshoot only reads. Fake folders under a unique temporary folder, an in-memory switch and
//  persona store, no Keychain; nothing real is touched and nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisBackupVerifyToolsTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var trash: URL!
    private var values: ArtemisSwitches.Values!
    private var mounted: [String: VolumeFacts] = [:]
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisBackupVerify/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
        values = ArtemisSwitches.Values()
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        Library.maxVerifyBytes = 2 << 30
        // Nothing is removed here.
    }

    // MARK: Set-up

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func plugInVault() throws {
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        var seams = BackupSeams()
        seams.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        library.artemisBackupSeams = seams
        return library
    }

    /// Backup Drive, a switched-on destination with its persona folder there.
    @discardableResult
    private func backupDrive(in library: Library, enabled: Bool = true) throws -> (url: URL, id: String) {
        let backupDrive = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = enabled
        library.places.updateBackup(d)
        return (backupDrive, d.id)
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> [String: JSON] {
        guard case let .ok(out) = try await registry.tools[name]!.run(a) else { throw ToolError("\(name) asked instead of running") }
        return try XCTUnwrap(out.objectValue)
    }

    private func asks(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> PendingItem? {
        guard case let .needsConfirmation(pending) = try await registry.tools[name]!.run(a) else { return nil }
        return pending
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools[name]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func disk() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for case let path as String in fm.enumerator(atPath: root.path) ?? NSEnumerator() {
            let url = root.appending(path: path)
            var dir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue { out[path] = try Data(contentsOf: url) } else { out[path] = Data() }
        }
        return out
    }

    private func bytes(_ n: Int, seed: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) }) }

    private func number(_ json: JSON?) -> Double? { if case let .number(n)? = json { return n }; return nil }

    @discardableResult
    private func card(_ name: String, _ files: [String: Data]) throws -> URL {
        let card = root.appending(path: name, directoryHint: .isDirectory)
        for (path, data) in files {
            let url = card.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        return card
    }

    private func newShoot(_ library: Library, _ name: String = "Rooftops") throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    /// Copies the card into the shoot as ingest does, without the automatic backup that follows an ingest job.
    @discardableResult
    private func ingest(_ source: URL, into shoot: Photoshoot) -> IngestResult {
        Ingest.run(Ingest.candidates(in: source), from: source, into: shoot)
    }

    private func shootWith(_ library: Library, _ name: String = "Rooftops", files: Int = 2, size: Int = 200_000) throws -> Photoshoot {
        let shoot = try newShoot(library, name)
        var cardFiles: [String: Data] = [:]
        for n in 1...files { cardFiles[String(format: "DCIM/100TEST/\(name)_%04d.CR2", n)] = bytes(size + n, seed: n) }
        XCTAssertEqual(ingest(try card("Card \(name)", cardFiles), into: shoot).copied.count, files)
        return shoot
    }

    private func id(_ shoot: Photoshoot) -> JSON { .string(ArtemisTools.id(of: shoot)) }

    private func backUp(_ library: Library, _ shoot: Photoshoot) async throws {
        XCTAssertNil(library.startBackup(shoot, seams: library.artemisBackupSeams))
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
    }

    /// Waits for every backup and ingest the library started by itself (the automatic backup after an ingest).
    private func settle(_ library: Library) async throws {
        for _ in 0..<200 where library.backupJobs.values.contains(where: \.running) || library.ingestJobs.values.contains(where: \.running) {
            try await Task.sleep(for: .milliseconds(50))
        }
        await library.endedRefresh?.value
    }

    // MARK: The catalogue and the switch

    func testTheThreeToolsAreRegisteredAndOnlyTheTwoWritesMayAsk() throws {
        let tools = try registry(library()).tools
        for name in ArtemisTools.backupToolNames { XCTAssertNotNil(tools[name], name) }
        XCTAssertEqual(tools["start_backup"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["stop_backup"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["verify_photoshoot"]?.mayNeedConfirmation, false)
        XCTAssertFalse(ArtemisSwitches(preferences: PreferencesStore(folder: nil)).ingest, "the switch that governs them is off by default")
    }

    func testSwitchOffStartAsksAndChangesNothingThenDoItBacksUp() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let shoot = try shootWith(library)
        let registry = try registry(library)
        let before = try disk()
        let pending = try await asks(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertNotNil(pending, "switch off: it asks")
        XCTAssertEqual(library.artemisRequest?.id, pending?.id)
        XCTAssertTrue(library.backupJobs.isEmpty)
        XCTAssertEqual(try disk(), before, "nothing written while it waits")

        let done = await library.confirmArtemisRequest()
        XCTAssertNil(done)
        await library.backupJob(for: shoot)?.finished()
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.verified, 2)
        XCTAssertNotEqual(try disk(), before, "positive control: the same comparison sees Do It's copies")
    }

    func testSwitchOnStartRunsAtOnceAndReturnsBeforeItEnds() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let shoot = try shootWith(library)
        let gate = Gate()
        defer { gate.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let out = try await ok(try registry(library), "start_backup", ["photoshoot": id(shoot)])
        XCTAssertNil(library.artemisRequest, "nothing asked")
        XCTAssertEqual(out["started"], true)
        XCTAssertEqual(out["destinations"], ["Backup Drive"])
        XCTAssertEqual(library.backupJob(for: shoot)?.running, true, "returned while the copy is still held")
        gate.open()
        await library.backupJob(for: shoot)?.finished()
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.verified, 2)
    }

    // MARK: start_backup refusals

    func testStartBackupRefusals() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let shoot = try shootWith(library)

        let unknown = await refused(registry, "start_backup", ["photoshoot": "snope"])
        XCTAssertTrue(unknown?.contains("No photoshoot with id") == true, unknown ?? "started")
        let none = await refused(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(none, BackupWords.noDestination)

        let backupDrive = try backupDrive(in: library, enabled: false)
        let before = try disk()
        let off = await refused(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertTrue(off?.contains("No backup destination is switched on") == true, off ?? "started")
        let named = await refused(registry, "start_backup", ["photoshoot": id(shoot), "destination": .string(backupDrive.id)])
        XCTAssertTrue(named?.contains("not among the backup destinations switched on") == true, named ?? "started")
        let nameless = await refused(registry, "start_backup", ["photoshoot": id(shoot), "destination": "no-such-destination"])
        XCTAssertTrue(nameless?.contains("No backup destination with id") == true, nameless ?? "started")
        XCTAssertTrue(library.backupJobs.isEmpty)
        XCTAssertEqual(try disk(), before, "every refusal left the disk as it was")

        // Positive control: switched on, the same call starts.
        var d = try XCTUnwrap(library.places.backups.first)
        d.enabled = true
        library.places.updateBackup(d)
        let started = try await ok(registry, "start_backup", ["photoshoot": id(shoot), "destination": .string(backupDrive.id)])
        XCTAssertEqual(started["started"], true)
        await library.backupJob(for: shoot)?.finished()
        XCTAssertNotEqual(try disk(), before)
    }

    func testStartBackupRefusesTheVaultWhileItIsNotConnectedThenStartsOnceItIs() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let shoot = try shootWith(library)
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let before = try disk()
        let refusal = await refused(registry, "start_backup", ["photoshoot": id(shoot), "destination": .string(PhotographyVault.destinationID)])
        XCTAssertTrue(refusal?.contains("is not connected") == true, refusal ?? "started")
        XCTAssertEqual(try disk(), before)
        XCTAssertTrue(library.backupJobs.isEmpty)

        try plugInVault()
        library.volumeProbe = probe
        let out = try await ok(registry, "start_backup", ["photoshoot": id(shoot), "destination": .string(PhotographyVault.destinationID)])
        XCTAssertEqual(out["started"], true, "positive control: connected, it starts")
        await library.backupJob(for: shoot)?.finished()
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID]?.verified, 2)
    }

    func testStartBackupRefusesWhileABackupOfItRunsOrAnotherPhotoshootHoldsTheDestination() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops"), b = try shootWith(library, "Dunes")
        let gate = Gate()
        defer { gate.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        _ = try await ok(registry, "start_backup", ["photoshoot": id(a)])
        let again = await refused(registry, "start_backup", ["photoshoot": id(a)])
        XCTAssertTrue(again?.contains("already running") == true, again ?? "started")
        let busy = await refused(registry, "start_backup", ["photoshoot": id(b)])
        XCTAssertTrue(busy?.contains("is backing up another photoshoot") == true, busy ?? "queued")
        XCTAssertNil(library.backupJob(for: b), "nothing was queued for the other photoshoot")
        gate.open()
        await library.backupJob(for: a)?.finished()
        await library.endedRefresh?.value
        let after = try await ok(registry, "start_backup", ["photoshoot": id(b)])
        XCTAssertEqual(after["started"], true, "positive control: free again, the other one starts")
        await library.backupJob(for: b)?.finished()
    }

    func testStartBackupRefusesWhileAnIngestRunsIntoThePhotoshoot() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library)
        let gate = Gate()
        defer { gate.open() }
        var held = IngestSeams()
        held.freeSpace = { _ in nil }
        held.beforeWrite = { _ in gate.wait() }
        let more = try card("More", ["DCIM/Rooftops_0009.CR2": bytes(200_009, seed: 9)])
        let job = try XCTUnwrap(library.startIngest(Ingest.candidates(in: more), from: more, into: shoot, seams: held))
        let refusal = await refused(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertTrue(refusal?.contains("Originals are being added") == true, refusal ?? "started")
        gate.open()
        await job.finished()
        try await settle(library) // the window's own automatic backup after a clean ingest
        let out = try await ok(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(out["started"], true, "positive control: once the ingest has ended it starts")
        await library.backupJob(for: shoot)?.finished()
    }

    func testDoItChecksTheRefusalsAgain() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library)
        let first = try await asks(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertNotNil(first)
        // Between the question and Do It the destination is switched off in Settings.
        var d = try XCTUnwrap(library.places.backups.first)
        d.enabled = false
        library.places.updateBackup(d)
        let before = try disk()
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("No backup destination is switched on") == true, problem ?? "started")
        XCTAssertEqual(try disk(), before, "nothing backed up")
        XCTAssertTrue(library.backupJobs.isEmpty)

        // And a backup that began meanwhile.
        d.enabled = true
        library.places.updateBackup(d)
        let second = try await asks(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertNotNil(second)
        let gate = Gate()
        defer { gate.open() }
        var held = BackupSeams()
        held.copy.beforeWrite = { _ in gate.wait() }
        XCTAssertNil(library.startBackup(shoot, seams: held))
        let running = await library.confirmArtemisRequest()
        XCTAssertTrue(running?.contains("already running") == true, running ?? "started")
        gate.open()
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
        // Positive control: with nothing in the way, Do It starts it.
        let third = try await asks(registry, "start_backup", ["photoshoot": id(shoot), "destination": .string(backupDrive.id)])
        XCTAssertNotNil(third)
        let doneThird = await library.confirmArtemisRequest()
        XCTAssertNil(doneThird)
        await library.backupJob(for: shoot)?.finished()
    }

    // MARK: stop_backup

    func testStopBackupRefusesWhenNoneIsRunning() async throws {
        let library = library()
        try backupDrive(in: library)
        let shoot = try shootWith(library)
        for on in [false, true] {
            values.set[ArtemisSwitches.ingestKey] = on
            let message = await refused(try registry(library), "stop_backup", ["photoshoot": id(shoot)])
            XCTAssertTrue(message?.contains("No backup is running") == true, message ?? "stopped or asked")
        }
        XCTAssertNil(library.artemisRequest, "nothing asked either")
    }

    func testStopBackupStopsAHeldBackupAndDeletesNothing() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let shoot = try shootWith(library, files: 3, size: 2_500_000)
        let registry = try registry(library)
        let gate = Gate()
        defer { gate.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        _ = try await ok(registry, "start_backup", ["photoshoot": id(shoot)])
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        XCTAssertTrue(job.running)
        let out = try await ok(registry, "stop_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(out["stopping"], true)
        XCTAssertTrue(job.stopping)
        gate.open()
        await job.finished()
        XCTAssertEqual(job.result?.stopped, true)
        XCTAssertFalse(job.running)
        let kept = BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.verified ?? 0
        XCTAssertLessThan(kept, 3, "it really stopped before the end")
        let originals = OriginalsIndex.read(in: shoot.folder)
        for entry in originals.values {
            XCTAssertTrue(fm.fileExists(atPath: URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: entry.path).path), "the originals are all still there")
        }
        // Positive control: Back Up Now carries on from there and finishes all three.
        library.artemisBackupSeams.copy.beforeWrite = nil
        await library.endedRefresh?.value
        let again = try await ok(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(again["started"], true)
        await library.backupJob(for: shoot)?.finished()
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.verified, 3)
    }

    func testSwitchOffStopAsksAndLeavesTheBackupRunningUntilDoIt() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        try backupDrive(in: library)
        let shoot = try shootWith(library, files: 3, size: 2_500_000)
        let registry = try registry(library)
        let gate = Gate()
        defer { gate.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        _ = try await ok(registry, "start_backup", ["photoshoot": id(shoot)])
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        values.set[ArtemisSwitches.ingestKey] = false
        let stopAsk = try await asks(registry, "stop_backup", ["photoshoot": id(shoot)])
        XCTAssertNotNil(stopAsk, "switch off: it asks")
        XCTAssertFalse(job.stopping, "still running, not stopping, while the question waits")
        let doneStop = await library.confirmArtemisRequest()
        XCTAssertNil(doneStop)
        XCTAssertTrue(job.stopping, "positive control: Do It stops it")
        gate.open()
        await job.finished()
        XCTAssertEqual(job.result?.stopped, true)
    }

    // MARK: verify_photoshoot

    /// 170 files on the card, two of them the same name and bytes in a second folder: 168 unique.
    private func bigCard() throws -> URL {
        var files: [String: Data] = [:]
        for n in 1...168 { files[String(format: "DCIM/100TEST/IMG_%04d.CR2", n)] = bytes(2_048 + n, seed: n) }
        files["DCIM/101TEST/IMG_0001.CR2"] = files["DCIM/100TEST/IMG_0001.CR2"]
        files["DCIM/101TEST/IMG_0002.CR2"] = files["DCIM/100TEST/IMG_0002.CR2"]
        return try card("Big Card", files)
    }

    func testVerifyPassesWith170Source168UniqueAnd2DuplicatesBackedUpEverywhere() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try newShoot(library)
        let source = try bigCard()
        ingest(source, into: shoot)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 168, "the duplicates are one original each")
        try await backUp(library, shoot)

        let out = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertEqual(out["pass"], true, "\(out)")
        XCTAssertEqual(out["summary"], "170 source, 168 unique, 2 duplicates, all verified")
        let photos = try XCTUnwrap(out["source"]?["photos"])
        XCTAssertEqual(number(photos["source"]), 170)
        XCTAssertEqual(number(photos["unique"]), 168)
        XCTAssertEqual(number(photos["duplicates"]), 2)
        XCTAssertEqual(number(out["originals"]?["total"]), 168)
        XCTAssertEqual(number(out["source"]?["failures"]?["count"]), 0)
        let destination = try XCTUnwrap(out["destinations"]?.arrayValue?.first)
        XCTAssertEqual(destination["pass"], true)
        XCTAssertEqual(number(destination["verified"]), 168)
        XCTAssertEqual(number(destination["failed"]), 0)
        XCTAssertEqual(out["backup_checked"], true)
    }

    /// HIDDEN-AUDIT: a card photo carrying the Finder hidden flag (UF_HIDDEN) is ingested, backed up and verified like
    /// any other; a dot-named one is still left out.
    func testAPhotoWithTheFinderHiddenFlagIsIngestedBackedUpAndVerified() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try newShoot(library)
        let source = try card("Flag Card", ["DCIM/100TEST/IMG_0001.CR2": bytes(3_001, seed: 1), "DCIM/100TEST/IMG_0002.CR2": bytes(3_002, seed: 2),
                                            "DCIM/100TEST/._IMG_0001.CR2": bytes(10, seed: 3)])
        var flagged = source.appending(path: "DCIM/100TEST/IMG_0002.CR2")
        var values = URLResourceValues()
        values.isHidden = true
        try flagged.setResourceValues(values)
        XCTAssertEqual(ingest(source, into: shoot).copied.count, 2)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 2)
        try await backUp(library, shoot)

        let out = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertEqual(out["pass"], true, "\(out)")
        XCTAssertEqual(out["summary"], "2 source, 2 unique, 0 duplicates, all verified")
        XCTAssertEqual(number(out["destinations"]?.arrayValue?.first?["verified"]), 2)
    }

    func testVerifyFailsOnAConflictAndOnAMissingFileWithTheirNames() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        var source: [String: Data] = [:]
        for n in 1...2 { source[String(format: "DCIM/100TEST/Rooftops_%04d.CR2", n)] = bytes(200_000 + n, seed: n) }
        let good = try card("Same Card", source)
        let pass = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(good.path)])
        XCTAssertEqual(pass["pass"], true, "positive control: the card that matches passes")

        source["DCIM/100TEST/Rooftops_0002.CR2"] = bytes(200_002, seed: 99) // same name, other bytes
        source["DCIM/100TEST/Rooftops_0003.CR2"] = bytes(200_003, seed: 3) // never ingested
        let odd = try card("Odd Card", source)
        let out = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(odd.path)])
        XCTAssertEqual(out["pass"], false)
        XCTAssertEqual(number(out["source"]?["failures"]?["count"]), 2)
        let items = try XCTUnwrap(out["source"]?["failures"]?["items"]?.arrayValue)
        XCTAssertEqual(Set(items.compactMap { $0["name"]?.stringValue }), ["Rooftops_0002.CR2", "Rooftops_0003.CR2"])
        XCTAssertEqual(items.first { $0["name"] == "Rooftops_0002.CR2" }?["kind"], "conflict")
        XCTAssertEqual(items.first { $0["name"] == "Rooftops_0003.CR2" }?["kind"], "missing")
    }

    func testVerifyFailsOnAMissingBackupRowAndPassesWithoutASource() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let clean = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(clean["pass"], true, "positive control: backed up, it passes with no source at all")
        XCTAssertEqual(clean["source"], .null)

        // One more original that has no backup row.
        ingest(try card("Later", ["DCIM/Rooftops_0007.CR2": bytes(200_007, seed: 7)]), into: shoot)
        let out = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(out["pass"], false)
        let destination = try XCTUnwrap(out["destinations"]?.arrayValue?.first)
        XCTAssertEqual(destination["id"], .string(backupDrive.id))
        XCTAssertEqual(destination["pass"], false)
        XCTAssertEqual(number(destination["verified"]), 2)
        XCTAssertEqual(number(destination["not_backed_up"]?["count"]), 1)
        XCTAssertEqual(destination["not_backed_up"]?["names"]?.arrayValue?.first?.stringValue?.hasSuffix("Rooftops_0007.CR2"), true)
    }

    func testSidecarsAreLeftOutOfTheCount() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        var files: [String: Data] = [:]
        for n in 1...2 { files[String(format: "DCIM/100TEST/Rooftops_%04d.CR2", n)] = bytes(200_000 + n, seed: n) }
        files["DCIM/100TEST/Rooftops_0001.xmp"] = Data("<x/>".utf8)
        files["DCIM/100TEST/Rooftops_0002.acr"] = Data("<a/>".utf8)
        let source = try card("Sidecar Card", files)
        let out = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertEqual(out["pass"], true, "\(out)")
        XCTAssertEqual(number(out["source"]?["photos"]?["source"]), 2, "the .xmp and .acr are not counted")
        // Positive control: a real extra photo does change the count (and, not being in the originals, the answer).
        files["DCIM/100TEST/Rooftops_0003.CR2"] = bytes(200_003, seed: 3)
        let more = try card("More Card", files)
        let counted = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(more.path)])
        XCTAssertEqual(number(counted["source"]?["photos"]?["source"]), 3)
        XCTAssertEqual(counted["pass"], false)
    }

    func testVerifyWritesNothing() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let source = try card("Check Card", ["DCIM/Rooftops_0001.CR2": bytes(200_001, seed: 1), "DCIM/Rooftops_0002.CR2": bytes(200_002, seed: 2)])
        let before = try disk()
        _ = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        _ = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(try disk(), before, "the source, the shoot and the destination are byte for byte as they were")
        XCTAssertNil(library.artemisRequest)
        // Positive control: the same comparison does see a write (one more original).
        ingest(try card("Later", ["DCIM/Rooftops_0009.CR2": bytes(200_009, seed: 9)]), into: shoot)
        XCTAssertNotEqual(try disk(), before)
    }

    func testVerifyRefusesAMissingFolderATooBigOneAndARunningIngest() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        let source = try card("Check Card", ["DCIM/Rooftops_0001.CR2": bytes(200_001, seed: 1)])
        let gone = await refused(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(root.appending(path: "Nowhere").path)])
        XCTAssertTrue(gone?.contains("There is no folder") == true, gone ?? "verified")
        Library.maxVerifyBytes = 1_000
        let big = await refused(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertTrue(big?.contains("one call verifies") == true, big ?? "verified")
        Library.maxVerifyBytes = 2 << 30
        let fine = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertNotNil(fine["pass"], "positive control: within the limit it answers")

        let gate = Gate()
        defer { gate.open() }
        var held = IngestSeams()
        held.freeSpace = { _ in nil }
        held.beforeWrite = { _ in gate.wait() }
        let more = try card("More", ["DCIM/Rooftops_0009.CR2": bytes(200_009, seed: 9)])
        let job = try XCTUnwrap(library.startIngest(Ingest.candidates(in: more), from: more, into: shoot, seams: held))
        let running = await refused(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertTrue(running?.contains("Originals are being added") == true, running ?? "verified")
        gate.open()
        await job.finished()
        try await settle(library)
    }

    // MARK: Fix round (review of 80b0bec)

    func testVerifyIsNotAPassWhenNothingWasBackedUpAnywhere() async throws {
        let library = library()
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        let source = try card("Same Card", ["DCIM/100TEST/Rooftops_0001.CR2": bytes(200_001, seed: 1), "DCIM/100TEST/Rooftops_0002.CR2": bytes(200_002, seed: 2)])
        let withSource = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertEqual(withSource["pass"], false, "no destination switched on: the working copy is the only copy")
        XCTAssertEqual(withSource["backup_checked"], false)
        XCTAssertTrue(withSource["summary"]?.stringValue?.contains("not backed up anywhere") == true, "\(withSource)")
        let without = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(without["pass"], false)
        XCTAssertTrue(without["summary"]?.stringValue?.contains("not backed up anywhere") == true, "\(without)")
        // A destination that is there but switched off is the same.
        try backupDrive(in: library, enabled: false)
        let off = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(off["pass"], false)
        // Positive control: switched on and backed up, the same call passes.
        var d = try XCTUnwrap(library.places.backups.first)
        d.enabled = true
        library.places.updateBackup(d)
        try await backUp(library, shoot)
        let on = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertEqual(on["pass"], true)
    }

    func testVerifyDoesNotCountCopiesRecordedForAnotherFolderOnTheDestination() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let before = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(before["pass"], true, "positive control")
        // The destination is pointed somewhere else (its persona folder is there, nothing was backed up there).
        let other = root.appending(path: "Another backup drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: other.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = try XCTUnwrap(library.places.backups.first { $0.id == backupDrive.id })
        d.root = FolderRef(other)
        library.places.updateBackup(d)
        let out = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(out["pass"], false)
        let destination = try XCTUnwrap(out["destinations"]?.arrayValue?.first)
        XCTAssertEqual(destination["pass"], false)
        XCTAssertEqual(number(destination["verified"]), 0)
        XCTAssertNotEqual(destination["problem"], .null)
    }

    // MARK: Second fix round

    private func verified(_ registry: ToolRegistry, _ shoot: Photoshoot, source: URL? = nil) async throws -> [String: JSON] {
        var a: [String: JSON] = ["photoshoot": id(shoot)]
        if let source { a["source_path"] = .string(source.path) }
        return try await ok(registry, "verify_photoshoot", a)
    }

    private func firstFailureKind(_ out: [String: JSON]) -> JSON? { out["source"]?["failures"]?["items"]?.arrayValue?.first?["kind"] }

    func testACardClipCountsAsInTheVideosFolderOnlyWhileItIsThereAndBackedUpEverywhere() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 3)
        let clip = bytes(5_000, seed: 42)
        let videos = VideosFolder.folder(in: shoot.folder)
        try fm.createDirectory(at: videos, withIntermediateDirectories: true)
        try clip.write(to: videos.appending(path: "Clip.MOV"))
        try await backUp(library, shoot) // registers the clip in videos.json and backs it up
        var files: [String: Data] = ["DCIM/Clip.MOV": clip]
        for n in 1...3 { files[String(format: "DCIM/100TEST/Rooftops_%04d.CR2", n)] = bytes(200_000 + n, seed: n) }
        // Batch Delete took the third original away (moved, never deleted, to the stand-in Trash).
        let gone = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).values.first { $0.name == "Rooftops_0003.CR2" })
        try fm.moveItem(at: URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: gone.path), to: trash.appending(path: "gone-0003.CR2"))
        try OriginalsIndex.markRemoved([gone.path], in: shoot.folder)

        let formatted = try card("Formatted Card", files)
        let out = try await verified(registry, shoot, source: formatted)
        XCTAssertEqual(out["pass"], true, "\(out)")
        XCTAssertEqual(number(out["source"]?["failures"]?["count"]), 0)
        XCTAssertEqual(out["source"]?["deleted_earlier"]?["names"], ["Rooftops_0003.CR2"])
        XCTAssertEqual(out["source"]?["in_videos_folder"]?["names"], ["Clip.MOV"])

        // The finished video was deleted in Finder: the card holds the only copy outside the destinations' Videos folder.
        try fm.moveItem(at: videos.appending(path: "Clip.MOV"), to: trash.appending(path: "clip-away.MOV"))
        let away = try await verified(registry, shoot, source: formatted)
        XCTAssertEqual(away["pass"], false)
        XCTAssertEqual(firstFailureKind(away), "video_not_safe")
        try fm.moveItem(at: trash.appending(path: "clip-away.MOV"), to: videos.appending(path: "Clip.MOV"))
        let back = try await verified(registry, shoot, source: formatted)
        XCTAssertEqual(back["pass"], true, "positive control: back in the folder it counts again")

        // Registered in videos.json and there, but not backed up yet.
        let clip2 = bytes(5_000, seed: 77)
        try clip2.write(to: videos.appending(path: "Clip2.MOV"))
        _ = VideosIndex.register(in: shoot.folder, photoshoot: shoot.record.id)
        files["DCIM/Clip2.MOV"] = clip2
        let unbacked = try await verified(registry, shoot, source: try card("Card Two", files))
        XCTAssertEqual(unbacked["pass"], false)
        XCTAssertEqual(number(unbacked["source"]?["failures"]?["count"]), 1, "only the clip with no backup fails")
        XCTAssertEqual(firstFailureKind(unbacked), "video_not_safe")

        // The row was marked removed.
        files["DCIM/Clip2.MOV"] = nil
        let url = VideosIndex.url(in: shoot.folder)
        var json = try XCTUnwrap(JSONFile.read(url))
        var rows = try XCTUnwrap(json["videos"] as? [String: Any])
        var row = try XCTUnwrap(rows["Clip.MOV"] as? [String: Any])
        row["removed"] = "2026-11-20T10:00:00Z"
        rows["Clip.MOV"] = row
        json["videos"] = rows
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let removed = try await verified(registry, shoot, source: try card("Card Three", files))
        XCTAssertEqual(removed["pass"], false)
        XCTAssertEqual(firstFailureKind(removed), "video_not_safe")

        // Positive control: a clip that is nowhere is still plainly missing.
        files["DCIM/Stranger.MOV"] = bytes(5_000, seed: 43)
        let stranger = try await verified(registry, shoot, source: try card("Card Four", files))
        XCTAssertTrue(stranger["source"]?["failures"]?["items"]?.arrayValue?.contains { $0["kind"] == "missing" } == true)
    }

    func testVerifyFailsWhenTheCopiesAreGoneFromTheDestination() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let originalsOnBackupDrive = URL(fileURLWithPath: try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.path))
        let ok1 = try await verified(registry, shoot)
        XCTAssertEqual(ok1["pass"], true, "positive control")

        let entry = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).values.first).path
        try fm.moveItem(at: originalsOnBackupDrive.appending(path: entry), to: trash.appending(path: "away.CR2"))
        let missing = try await verified(registry, shoot)
        XCTAssertEqual(missing["pass"], false, "the row says verified but the file is not there")
        XCTAssertEqual(number(missing["destinations"]?.arrayValue?.first?["verified"]), 1)
        try fm.moveItem(at: trash.appending(path: "away.CR2"), to: originalsOnBackupDrive.appending(path: entry))
        let back = try await verified(registry, shoot)
        XCTAssertEqual(back["pass"], true, "positive control: back, it passes")

        try fm.moveItem(at: originalsOnBackupDrive.deletingLastPathComponent(), to: trash.appending(path: "Rooftops on the backup drive"))
        let folder = try await verified(registry, shoot)
        XCTAssertEqual(folder["pass"], false, "the photoshoot's folder is gone from the destination, its recorded path unchanged")
        XCTAssertNotEqual(folder["destinations"]?.arrayValue?.first?["problem"], .null)
    }

    func testVerifyFailsForAVaultWhoseDriveIsNotTheRecordedOne() async throws {
        try plugInVault()
        let library = library()
        let registry = try registry(library)
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let before = try await verified(registry, shoot)
        XCTAssertEqual(before["pass"], true, "positive control: the recorded drive passes")
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "SOME-OTHER-DRIVE", isLocal: true)
        library.volumeProbe = probe
        let after = try await verified(registry, shoot)
        XCTAssertEqual(after["pass"], false)
        XCTAssertNotEqual(after["destinations"]?.arrayValue?.first?["problem"], .null)
    }

    func testVerifyDoesNotTrustADestinationWithAnEmptyRecordedPath() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let before = try await verified(registry, shoot)
        XCTAssertEqual(before["pass"], true, "positive control")
        let url = BackupIndex.url(in: shoot.folder)
        var json = try XCTUnwrap(JSONFile.read(url))
        var destinations = try XCTUnwrap(json["destinations"] as? [String: Any])
        var d = try XCTUnwrap(destinations[backupDrive.id] as? [String: Any])
        d["path"] = ""
        destinations[backupDrive.id] = d
        json["destinations"] = destinations
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let after = try await verified(registry, shoot)
        XCTAssertEqual(after["pass"], false)
        XCTAssertNotEqual(after["destinations"]?.arrayValue?.first?["problem"], .null)
    }

    func testOneFailingDestinationOfSeveralFailsTheWholeAnswer() async throws {
        let library = library()
        try backupDrive(in: library)
        let second = root.appending(path: "Second backup drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: second.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var extra = library.places.addBackup(name: "Second backup drive", root: FolderRef(second))
        extra.enabled = true
        library.places.updateBackup(extra)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        XCTAssertNil(library.startBackup(shoot, seams: library.artemisBackupSeams))
        try await settle(library)
        let both = try await verified(registry, shoot)
        XCTAssertEqual(both["pass"], true, "\(both)")
        XCTAssertEqual(both["destinations"]?.arrayValue?.count, 2)
        let secondOriginals = URL(fileURLWithPath: try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[extra.id]?.path))
        let entry = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).values.first).path
        try fm.moveItem(at: secondOriginals.appending(path: entry), to: trash.appending(path: "second-away.CR2"))
        let mixed = try await verified(registry, shoot)
        XCTAssertEqual(mixed["pass"], false)
        let passes = mixed["destinations"]?.arrayValue?.map { $0["pass"] } ?? []
        XCTAssertEqual(passes.filter { $0 == true }.count, 1)
        XCTAssertEqual(passes.filter { $0 == false }.count, 1)
    }

    func testAPhotoshootWithNoOriginalsAndNoSourceIsNotAPass() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try newShoot(library)
        let out = try await verified(registry, shoot)
        XCTAssertEqual(out["pass"], false)
        XCTAssertTrue(out["summary"]?.stringValue?.contains("nothing to verify") == true, "\(out)")
    }

    func testANewVerifyCancelsTheOneBeforeAndClearsItsOwnToken() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        let older = IngestCancel()
        library.artemisVerifyRuns[shoot.id] = older
        _ = try await verified(registry, shoot)
        XCTAssertTrue(older.isCancelled, "the earlier run was told to stop")
        XCTAssertNil(library.artemisVerifyRuns[shoot.id], "and the finished one left no token behind")
        XCTAssertFalse(IngestCancel().isCancelled, "positive control: a fresh token is not cancelled")
    }

    func testAStopLeavesAnotherPhotoshootsQueuedBackupToRun() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops", files: 3, size: 2_500_000)
        let b = try shootWith(library, "Dunes", files: 2)
        let gate = Gate()
        defer { gate.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        _ = try await ok(registry, "start_backup", ["photoshoot": id(a)])
        let held = try XCTUnwrap(library.backupJobs[backupDrive.id])
        XCTAssertNotNil(library.startBackup(b, seams: library.artemisBackupSeams), "b waits its turn on the same destination")
        _ = try await ok(registry, "stop_backup", ["photoshoot": id(a)])
        gate.open()
        await held.finished()
        await library.endedRefresh?.value
        try await settle(library)
        XCTAssertEqual(library.backupJobs[backupDrive.id]?.shoot.id, b.id, "b's queued backup was not dropped by a's stop")
        XCTAssertEqual(BackupIndex.read(in: b.folder).destinations[backupDrive.id]?.verified, 2)
    }

    func testVerifyRefusesASourceWithTooManyEntriesAndTheByteLimitIsTwoGiB() async throws {
        XCTAssertEqual(Library.maxVerifyBytes, 2 << 30)
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        let source = try card("Many", ["a/1.CR2": bytes(2_000, seed: 1), "a/2.CR2": bytes(2_000, seed: 2), "a/3.CR2": bytes(2_000, seed: 3)])
        library.artemisSourceLimit = 2
        let refusal = await refused(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertTrue(refusal?.contains("more than") == true, refusal ?? "verified")
        library.artemisSourceLimit = 10
        let fine = try await ok(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertNotNil(fine["pass"], "positive control: within the limit it answers")
    }

    func testAStoppedBackupTakesItsQueuedFollowUpWithIt() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let control = try shootWith(library, "Rooftops", files: 3, size: 2_500_000)
        let stopped = try shootWith(library, "Dunes", files: 3, size: 2_500_000)

        // Control: a follow-up queued behind a running backup starts when it ends.
        let first = Gate()
        defer { first.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in first.wait() }
        XCTAssertNil(library.startBackup(control, seams: library.artemisBackupSeams))
        let job = try XCTUnwrap(library.backupJobs[backupDrive.id])
        XCTAssertNotNil(library.startBackup(control, seams: library.artemisBackupSeams), "queued as a follow-up")
        first.open()
        await job.finished()
        await library.endedRefresh?.value
        try await settle(library)
        XCTAssertFalse(library.backupJobs[backupDrive.id] === job, "positive control: the follow-up ran")

        // Stop from Artemis: the follow-up goes too.
        let second = Gate()
        defer { second.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in second.wait() }
        _ = try await ok(registry, "start_backup", ["photoshoot": id(stopped)])
        let held = try XCTUnwrap(library.backupJobs[backupDrive.id])
        XCTAssertNotNil(library.startBackup(stopped, seams: library.artemisBackupSeams), "queued as a follow-up")
        _ = try await ok(registry, "stop_backup", ["photoshoot": id(stopped)])
        second.open()
        await held.finished()
        await library.endedRefresh?.value
        try await settle(library)
        XCTAssertTrue(library.backupJobs[backupDrive.id] === held, "no follow-up started after the stop")
        XCTAssertNotEqual(library.backupNotice(for: stopped), BackupWords.again("Backup Drive"), "and no stale waiting notice")
    }

    func testDoItRefusesWhenTheDestinationsOrTheJobChanged() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 3, size: 2_500_000)
        // Start: a second destination is switched on between the question and Do It.
        let asked = try await asks(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertNotNil(asked)
        let second = root.appending(path: "Second backup drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: second.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var extra = library.places.addBackup(name: "Second backup drive", root: FolderRef(second))
        extra.enabled = true
        library.places.updateBackup(extra)
        let changed = await library.confirmArtemisRequest()
        XCTAssertTrue(changed?.contains("have changed since the assistant asked") == true, changed ?? "started")
        XCTAssertTrue(library.backupJobs.isEmpty)

        // Stop: the backup it was asked about has ended and another has begun.
        library.places.removeBackup(extra.id)
        let gate = Gate()
        defer { gate.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        values.set[ArtemisSwitches.ingestKey] = true
        _ = try await ok(registry, "start_backup", ["photoshoot": id(shoot)])
        let old = try XCTUnwrap(library.backupJobs[backupDrive.id])
        values.set[ArtemisSwitches.ingestKey] = false
        let stopAsk = try await asks(registry, "stop_backup", ["photoshoot": id(shoot)])
        XCTAssertNotNil(stopAsk)
        gate.open()
        await old.finished()
        await library.endedRefresh?.value
        let again = Gate()
        defer { again.open() }
        library.artemisBackupSeams.copy.beforeWrite = { _ in again.wait() }
        XCTAssertNil(library.startBackup(shoot, seams: library.artemisBackupSeams))
        let new = try XCTUnwrap(library.backupJobs[backupDrive.id])
        XCTAssertFalse(new === old)
        let stale = await library.confirmArtemisRequest()
        XCTAssertTrue(stale?.contains("ended or changed") == true, stale ?? "stopped")
        XCTAssertFalse(new.stopping, "the new run was not stopped on the old question")
        again.open()
        await new.finished()
    }

    func testAClientPhotoshootWhoseClientIsUnknownIsRefusedBeforeAnyQuestion() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library)
        let before = try await asks(registry, "start_backup", ["photoshoot": id(shoot)]) // positive control: it asks
        XCTAssertNotNil(before)
        library.declineArtemisRequest(now: .distantPast)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["client"] = "nobody-known"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        library.reloadPhotoshoots()
        let refusal = await refused(registry, "start_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(refusal, BackupWords.clientUnknown)
        XCTAssertNil(library.artemisRequest)
        XCTAssertNil(library.backupNotice(for: shoot), "and no notice left behind")
    }

    func testAVerifyReplacedByANewerOneIsCancelledAndTheNewerFinishes() throws {
        let cancelled = IngestCancel()
        cancelled.cancel()
        let source = try card("Probe", ["a.CR2": bytes(2_000, seed: 1)])
        let stopped = PhotoshootVerify.run(index: [:], videos: [:], videosFolder: root, source: source, destinations: [], backups: BackupIndex.File(),
                                           expected: [:], refusals: [:], entryLimit: 100, byteLimit: 1 << 30, cancel: cancelled)
        XCTAssertTrue(stopped.cancelled)
        let live = PhotoshootVerify.run(index: [:], videos: [:], videosFolder: root, source: source, destinations: [], backups: BackupIndex.File(),
                                        expected: [:], refusals: [:], entryLimit: 100, byteLimit: 1 << 30, cancel: IngestCancel())
        XCTAssertFalse(live.cancelled, "positive control")
        XCTAssertEqual(live.failures.first?.kind, "missing")
    }

    // MARK: Follow-ups to the slice 2 review

    private func matchingCard(_ name: String, files: Int = 2) throws -> URL {
        var source: [String: Data] = [:]
        for n in 1...files { source[String(format: "DCIM/100TEST/Rooftops_%04d.CR2", n)] = bytes(200_000 + n, seed: n) }
        return try card(name, source)
    }

    func testVerifyFailsForABackupDriveWhoseVolumeIsAPlainFolderStandingInForIt() async throws {
        let path = volumes.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: path.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[path.path] = VolumeFacts(mountPoint: path.path, uuid: "DRIVE-1", isLocal: false)
        let library = library()
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(path))
        d.enabled = true
        library.places.updateBackup(d)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let source = try matchingCard("backup drive Card")
        let mountedOut = try await verified(registry, shoot, source: source)
        XCTAssertEqual(mountedOut["pass"], true, "positive control: the drive itself is there: \(mountedOut)")

        // The drive is unmounted and a left-over folder of the same name on the startup disk holds the copies.
        mounted[path.path] = VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)
        library.volumeProbe = probe
        let standIn = try await verified(registry, shoot, source: source)
        XCTAssertEqual(standIn["pass"], false, "\(standIn)")
        let destination = try XCTUnwrap(standIn["destinations"]?.arrayValue?.first)
        XCTAssertEqual(number(destination["verified"]), 0)
        XCTAssertTrue(destination["problem"]?.stringValue?.contains("is not the Backup Drive volume") == true, "\(destination)")
    }

    func testVerifyIsNotAPassForASourceWithNothingIngestibleInIt() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let good = try await verified(registry, shoot, source: try matchingCard("Good Card"))
        XCTAssertEqual(good["pass"], true, "positive control: \(good)")

        let empty = root.appending(path: "Empty Card", directoryHint: .isDirectory)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        let none = try await verified(registry, shoot, source: empty)
        XCTAssertEqual(none["pass"], false, "\(none)")
        XCTAssertEqual(none["summary"], "0 source, 0 unique, 0 duplicates, no photos or clips in that folder")

        let other = try card("Notes Card", ["DCIM/notes.txt": Data("hi".utf8), "DCIM/Rooftops_0001.xmp": Data("<x/>".utf8)])
        let sidecarsOnly = try await verified(registry, shoot, source: other)
        XCTAssertEqual(sidecarsOnly["pass"], false, "\(sidecarsOnly)")
        XCTAssertTrue(sidecarsOnly["summary"]?.stringValue?.contains("no photos or clips in that folder") == true)
    }

    func testVerifyRefusesASourceWithAFolderThatCanNotBeListedAndIngestListsAsBefore() async throws {
        let library = library()
        try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let source = try matchingCard("Locked Card")
        let locked = source.appending(path: "DCIM/Locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let refusal = await refused(registry, "verify_photoshoot", ["photoshoot": id(shoot), "source_path": .string(source.path)])
        XCTAssertTrue(refusal?.contains("could not be read") == true, refusal ?? "verified")
        XCTAssertTrue(refusal?.contains("Locked") == true, refusal ?? "verified")
        XCTAssertEqual(Library.candidates(in: source, limit: 100)?.count, 2, "ingest's listing is unchanged: it skips the folder as before")

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        let readable = try await verified(registry, shoot, source: source)
        XCTAssertEqual(readable["pass"], true, "positive control: readable again, it passes: \(readable)")
    }

    func testVerifyRecordsNoVaultDriveEvenWhenNoneIsRecordedYet() async throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe), "taken while its drive is not connected")
        XCTAssertNil(library.places.photographyVaultVolumeUUID)
        try plugInVault()
        library.volumeProbe = probe
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        _ = try await verified(registry, shoot)
        _ = try await verified(registry, shoot, source: try matchingCard("Vault Card"))
        XCTAssertNil(library.places.photographyVaultVolumeUUID, "verify only reads: no drive is recorded")
        // Positive control: a backup, which writes, records it.
        try await backUp(library, shoot)
        XCTAssertEqual(library.places.photographyVaultVolumeUUID, "VAULT-1")
        let after = try await verified(registry, shoot)
        XCTAssertEqual(after["pass"], true, "\(after)")
    }

    func testTheDescriptionSaysTheVideosExceptionAndThatTheAnswerIsAsOfTheStart() throws {
        let description = try XCTUnwrap(try registry(library()).tools["verify_photoshoot"]?.description)
        XCTAssertTrue(description.contains("is not checked, except that a card clip counts as in_videos_folder only while"), description)
        XCTAssertTrue(description.contains("as of the start of the call"), description)
    }

    func testAClipWhoseCopyInTheDestinationsVideosFolderIsGoneOrTruncatedIsNotSafe() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 1)
        let clip = bytes(5_000, seed: 42)
        let videos = VideosFolder.folder(in: shoot.folder)
        try fm.createDirectory(at: videos, withIntermediateDirectories: true)
        try clip.write(to: videos.appending(path: "Clip.MOV"))
        try await backUp(library, shoot)
        let source = try card("Clip Card", ["DCIM/Clip.MOV": clip, "DCIM/100TEST/Rooftops_0001.CR2": bytes(200_001, seed: 1)])
        let good = try await verified(registry, shoot, source: source)
        XCTAssertEqual(good["pass"], true, "positive control: \(good)")
        XCTAssertEqual(good["source"]?["in_videos_folder"]?["names"], ["Clip.MOV"])

        let originalsOnBackupDrive = URL(fileURLWithPath: try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.path))
        let copy = originalsOnBackupDrive.deletingLastPathComponent().appending(path: "\(VideosFolder.folderName)/Clip.MOV")
        XCTAssertTrue(fm.fileExists(atPath: copy.path), "the clip's copy is in the destination's Videos folder")
        try fm.moveItem(at: copy, to: trash.appending(path: "clip-copy.MOV"))
        let gone = try await verified(registry, shoot, source: source)
        XCTAssertEqual(gone["pass"], false, "\(gone)")
        XCTAssertEqual(firstFailureKind(gone), "video_not_safe")

        try fm.moveItem(at: trash.appending(path: "clip-copy.MOV"), to: copy)
        let back = try await verified(registry, shoot, source: source)
        XCTAssertEqual(back["pass"], true, "positive control: back, it passes")

        // Backup copies are read only, so the truncated one is put in its place and the real one set aside (nothing deleted).
        try fm.moveItem(at: copy, to: trash.appending(path: "clip-whole.MOV"))
        try clip.prefix(4_000).write(to: copy)
        let short = try await verified(registry, shoot, source: source)
        XCTAssertEqual(short["pass"], false, "\(short)")
        XCTAssertEqual(firstFailureKind(short), "video_not_safe")
        try fm.moveItem(at: copy, to: trash.appending(path: "clip-short.MOV"))
        try fm.moveItem(at: trash.appending(path: "clip-whole.MOV"), to: copy)
        let whole = try await verified(registry, shoot, source: source)
        XCTAssertEqual(whole["pass"], true, "positive control: whole again, it passes")
    }

    func testADestinationOriginalTruncatedOrReplacedByASymlinkIsNotVerified() async throws {
        let library = library()
        let backupDrive = try backupDrive(in: library)
        let registry = try registry(library)
        let shoot = try shootWith(library, files: 2)
        try await backUp(library, shoot)
        let source = try matchingCard("Same Card")
        let good = try await verified(registry, shoot, source: source)
        XCTAssertEqual(good["pass"], true, "positive control: \(good)")

        let originalsOnBackupDrive = URL(fileURLWithPath: try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.path))
        let entry = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).values.first)
        let copy = originalsOnBackupDrive.appending(path: entry.path)
        let whole = try Data(contentsOf: copy)
        let kept = trash.appending(path: "whole.CR2")
        try fm.moveItem(at: copy, to: kept)
        try whole.prefix(whole.count - 10).write(to: copy)
        let short = try await verified(registry, shoot, source: source)
        XCTAssertEqual(short["pass"], false, "\(short)")
        XCTAssertEqual(number(short["destinations"]?.arrayValue?.first?["verified"]), 1)
        try fm.moveItem(at: copy, to: trash.appending(path: "short.CR2"))
        try fm.moveItem(at: kept, to: copy)
        let restored = try await verified(registry, shoot, source: source)
        XCTAssertEqual(restored["pass"], true, "positive control: whole again, it passes")

        // The same bytes, at the same size, but through a symlink: not a regular file there.
        let aside = trash.appending(path: "aside.CR2")
        try fm.moveItem(at: copy, to: aside)
        try fm.createSymbolicLink(at: copy, withDestinationURL: aside)
        let linked = try await verified(registry, shoot, source: source)
        XCTAssertEqual(linked["pass"], false, "\(linked)")
        XCTAssertEqual(number(linked["destinations"]?.arrayValue?.first?["verified"]), 1)
        try fm.moveItem(at: copy, to: trash.appending(path: "the-link.CR2"))
        try fm.moveItem(at: aside, to: copy)
        let real = try await verified(registry, shoot, source: source)
        XCTAssertEqual(real["pass"], true, "positive control: the real file back, it passes")
    }

    // MARK: MCP-BACKUP: back_up_now, complete_to_vault and the status read-back

    /// A photoshoot with two originals and one final, and a connected Photography Vault (a fixture drive).
    private func vaultShoot(_ library: Library) throws -> Photoshoot {
        try plugInVault()
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shootWith(library)
        try bytes(1000, seed: 9).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Rooftops_0001.jpg"))
        var seams = VaultCopySeams()
        seams.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        seams.lightroomRunning = { false }
        library.artemisVaultCopySeams = seams
        return shoot
    }

    private func status(_ registry: ToolRegistry, _ shoot: Photoshoot) async throws -> [String: JSON] {
        try await ok(registry, "get_backup_status", ["photoshoot": id(shoot)])
    }

    private func vaultRow(_ out: [String: JSON]) -> JSON? {
        out["destinations"]?.arrayValue?.first { $0["id"] == .string(PhotographyVault.destinationID) }
    }

    func testBackUpNowAlwaysAsksThenDoItBacksTheWholePhotoshootUpToTheVault() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try vaultShoot(library)
        try await settle(library)
        let registry = try registry(library)
        let before = try disk()
        let pending = try await asks(registry, "back_up_now", ["photoshoot": id(shoot)])
        XCTAssertTrue(pending?.summary.contains("Back Up Now") == true, pending?.summary ?? "ran without asking, though the switch is on")
        XCTAssertEqual(try disk(), before, "asking writes nothing")
        XCTAssertTrue(library.backupJobs.isEmpty)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
        let recorded = try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID])
        XCTAssertEqual(recorded.verified, 2)
        // The whole photoshoot, not only the originals: its final is mirrored beside them on the Vault.
        let onVault = URL(fileURLWithPath: recorded.path, isDirectory: true).deletingLastPathComponent()
        XCTAssertTrue(fm.fileExists(atPath: onVault.appending(path: "Finals/Rooftops_0001.jpg").path), onVault.path)
        let out = try await status(registry, shoot)
        let row = try XCTUnwrap(vaultRow(out))
        XCTAssertEqual(row["reachable"], true)
        XCTAssertEqual(row["running"], false)
        XCTAssertEqual(row["waiting"], false)
        XCTAssertEqual(row["verified"], 2)
        XCTAssertNotNil(row["last_result"]?.arrayValue)
        XCTAssertEqual(out["vault"]?["writable"], true)
        XCTAssertEqual(out["complete"], false)
    }

    func testBackUpNowIsRefusedWhileTheVaultIsNotConnectedAndStatusSaysSo() async throws {
        let library = library()
        let registry = try registry(library)
        let shoot = try shootWith(library)
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let refusal = await refused(registry, "back_up_now", ["photoshoot": id(shoot)])
        XCTAssertTrue(refusal?.contains("is not connected") == true, refusal ?? "asked")
        let out = try await status(registry, shoot)
        XCTAssertEqual(vaultRow(out)?["reachable"], false)
        XCTAssertNotNil(vaultRow(out)?["unreachable_reason"]?.stringValue)
        XCTAssertEqual(out["vault"]?["writable"], false)
        XCTAssertNil(library.places.photographyVaultVolumeUUID, "the status only reads: no drive is recorded")
    }

    func testCompleteToVaultNeedsTheOriginalsThereThenAlwaysAsksThenDoItSendsAndMarksComplete() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try vaultShoot(library)
        try await settle(library)
        let registry = try registry(library)
        let early = await refused(registry, "complete_to_vault", ["photoshoot": id(shoot)])
        XCTAssertEqual(early, VaultCopyWords.notBackedUp)
        try await backUp(library, shoot)
        let before = try disk()
        let pending = try await asks(registry, "complete_to_vault", ["photoshoot": id(shoot)])
        XCTAssertTrue(pending?.summary.contains("Complete") == true, pending?.summary ?? "ran without asking, though the switch is on")
        XCTAssertEqual(try disk(), before, "asking writes nothing")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        await library.artemisVaultCopy?.value
        XCTAssertNotNil(library.photoshoot(shoot.id)?.record.completedAt)
        let out = try await status(registry, try XCTUnwrap(library.photoshoot(shoot.id)))
        XCTAssertEqual(out["complete"], true)
        XCTAssertEqual(out["vault_copy"]?["running"], .null)
        XCTAssertNotNil(out["vault_copy"]?["last_result"]?.stringValue)
        let again = await refused(registry, "complete_to_vault", ["photoshoot": id(shoot)])
        XCTAssertTrue(again?.contains("Complete already") == true, again ?? "asked")
    }
}

/// Holds a copy thread at its first write until the test opens it.
private final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false

    func wait() {
        condition.lock()
        while !isOpen { condition.wait() }
        condition.unlock()
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}
