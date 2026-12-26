//
//  ArtemisBackupBatchTests.swift
//  LightTableTests
//
//  MULTI-a: back_up_now with items. One question for several photoshoots (always asked, whatever the switch), items
//  refused now listed and left out, Do It worked out again, then the backups one after another through the sequencer.
//  Fake folders under a unique temporary folder, a fixture Vault drive, an in-memory switch and persona store, no
//  Keychain; nothing real is touched and nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisBackupBatchTests: XCTestCase {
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
            .appending(path: "LightTableArtemisBackupBatch/\(UUID().uuidString)", directoryHint: .isDirectory)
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
        // Nothing is removed here.
    }

    // MARK: Set-up

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func library() throws -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        var seams = BackupSeams()
        seams.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        library.artemisBackupSeams = seams
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        return library
    }

    private func unplugVault(_ library: Library) {
        mounted[vault.path] = nil
        library.volumeProbe = probe
    }

    /// Starts a backup of the photoshoot to another destination, held at its first write until the gate opens, so a
    /// back_up_now of it is refused as the single call refuses ("already running") while the Vault stays free.
    private func runElsewhere(_ library: Library, _ shoot: Photoshoot) throws -> Gate {
        let gate = Gate()
        _ = try runElsewhere(library, shoot, gate: gate)
        return gate
    }

    /// the backup drive's id, its run of the photoshoot held by `gate`.
    @discardableResult
    private func runElsewhere(_ library: Library, _ shoot: Photoshoot, gate: Gate) throws -> String {
        let backupDrive = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        library.places.updateBackup(d)
        var seams = library.artemisBackupSeams
        seams.copy.beforeWrite = { _ in gate.wait() }
        _ = library.startBackup(shoot, only: d.id, seams: seams)
        XCTAssertEqual(library.backupJobs[d.id]?.running, true)
        return d.id
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ a: [String: JSON]) async throws -> ToolResult {
        try await registry.tools["back_up_now"]!.run(a)
    }

    private func asks(_ registry: ToolRegistry, _ a: [String: JSON]) async throws -> PendingItem? {
        guard case let .needsConfirmation(pending) = try await run(registry, a) else { return nil }
        return pending
    }

    private func refused(_ registry: ToolRegistry, _ a: [String: JSON]) async -> String? {
        do { _ = try await run(registry, a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func status(_ registry: ToolRegistry, _ shoot: Photoshoot) async throws -> [String: JSON] {
        guard case let .ok(out) = try await registry.tools["get_backup_status"]!.run(["photoshoot": id(shoot)]) else { throw ToolError("asked") }
        return try XCTUnwrap(out.objectValue)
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

    private func shootWith(_ library: Library, _ name: String, files: Int = 2, size: Int = 50_000) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card \(name)", directoryHint: .isDirectory)
        for n in 1...files {
            let url = card.appending(path: String(format: "DCIM/100TEST/\(name)_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes(size + n, seed: n).write(to: url)
        }
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot).copied.count, files)
        return shoot
    }

    private func id(_ shoot: Photoshoot) -> JSON { .string(ArtemisTools.id(of: shoot)) }
    private func items(_ ids: [JSON]) -> [String: JSON] { ["items": .array(ids.map { ["photoshoot": $0] })] }

    private func vaultVerified(_ shoot: Photoshoot) -> Int {
        BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID]?.verified ?? 0
    }

    // MARK: The tool

    func testItemsSchemaAndItemsExclusiveWithPhotoshoot() async throws {
        let library = try library()
        let registry = try registry(library)
        let shoot = try shootWith(library, "Rooftops")
        let schema = try XCTUnwrap(registry.tools["back_up_now"]?.inputSchema)
        XCTAssertEqual(schema["properties"]?["items"]?["maxItems"], 60)
        XCTAssertNil(schema["required"], "photoshoot or items, neither required on its own")
        let both = await refused(registry, ["photoshoot": id(shoot), "items": [["photoshoot": id(shoot)]]])
        XCTAssertEqual(both, "Give photoshoot or items, not both.")
        let empty = await refused(registry, ["items": []])
        XCTAssertNotNil(empty)
        let tooMany = await refused(registry, items(Array(repeating: id(shoot), count: 61)))
        XCTAssertTrue(tooMany?.contains("At most 60") == true, tooMany ?? "asked")
        let extra = await refused(registry, ["items": [["photoshoot": id(shoot), "destination": "x"]]])
        XCTAssertNotNil(extra, "an unknown key in an item is refused")
        XCTAssertNil(library.artemisRequest)
    }

    func testOneQuestionForSeveralListsTheLeftOutAndWritesNothing() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        let before = try disk()
        let pending = try await asks(registry, items([id(a), "s000000000000", id(b), id(a)]))
        let summary = try XCTUnwrap(pending?.summary)
        XCTAssertTrue(summary.contains("Back Up Now 2 photoshoots"), summary)
        XCTAssertTrue(summary.contains("Photoshoots (2)"), summary)
        XCTAssertTrue(summary.contains("- Rooftops · the whole photoshoot"), summary)
        XCTAssertTrue(summary.contains("Left out (2)"), summary)
        XCTAssertTrue(summary.contains("s000000000000: No photoshoot with that id"), summary)
        XCTAssertTrue(summary.contains("Rooftops: The same photoshoot as earlier in this batch."), summary)
        XCTAssertEqual(library.artemisWaiting.count, 1, "one request for the batch")
        guard case let .startBackups(batch) = library.artemisRequest?.action else { return XCTFail("not a batch") }
        XCTAssertEqual(batch.runs.map(\.shoot), [a.id, b.id], "in the order given")
        XCTAssertEqual(try disk(), before, "asking writes nothing")
        XCTAssertTrue(library.backupJobs.isEmpty)
    }

    func testAnItemRefusedAsTheSingleCallRefusesIsLeftOutAndTheOthersGo() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let busy = try shootWith(library, "Harbour")
        let gate = try runElsewhere(library, busy)
        let single = await refused(registry, ["photoshoot": id(busy)])
        let pending = try await asks(registry, items([id(a), id(busy)]))
        let summary = try XCTUnwrap(pending?.summary)
        XCTAssertTrue(summary.contains("Back Up Now 1 photoshoot to"), summary)
        XCTAssertTrue(summary.contains("Harbour: \(try XCTUnwrap(single))"), summary)
        XCTAssertTrue(single?.contains("already running") == true, single ?? "")
        gate.open()
        await library.backupJob(for: busy)?.finished()
        await library.endedRefresh?.value
    }

    func testAllRefusedIsRefused() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        unplugVault(library)
        let refusal = await refused(registry, items([id(a), id(b)]))
        XCTAssertTrue(refusal?.contains("None of them can be backed up now") == true, refusal ?? "asked")
        XCTAssertTrue(refusal?.contains("is not connected") == true, refusal ?? "")
        XCTAssertNil(library.artemisRequest)
    }

    func testSwitchOnOrOffItAlwaysAsks() async throws {
        for on in [false, true] {
            values.set[ArtemisSwitches.ingestKey] = on
            let library = try library()
            let registry = try registry(library)
            let a = try shootWith(library, "Rooftops \(on)")
            let pending = try await asks(registry, items([id(a)]))
            XCTAssertNotNil(pending, "asked with the switch \(on ? "on" : "off")")
            XCTAssertTrue(library.backupJobs.isEmpty)
        }
    }

    func testDoItRefusesTheWholeBatchWhenAnItemChanged() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        _ = try await asks(registry, items([id(a), id(b)]))
        let pendingID = try XCTUnwrap(library.artemisRequest?.id)
        let gate = try runElsewhere(library, b)
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("has changed since the assistant asked") == true, problem ?? "done")
        XCTAssertNil(library.backupJobs[PhotographyVault.destinationID], "nothing started on the Vault, not even the unchanged one")
        XCTAssertEqual(library.artemisOutcomes[pendingID]?.state, .failed)
        gate.open()
        await library.backupJob(for: b)?.finished()
        await library.endedRefresh?.value
        XCTAssertEqual(vaultVerified(a), 0)
    }

    func testDontStartsNothing() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        _ = try await asks(registry, items([id(a)]))
        library.declineArtemisRequest()
        XCTAssertTrue(library.backupJobs.isEmpty)
        XCTAssertNil(library.artemisBackupSequence)
    }

    func testDoItRunsThemOneAfterAnotherAndStatusFollows() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        _ = try await asks(registry, items([id(a), id(b)]))
        let pendingID = try XCTUnwrap(library.artemisRequest?.id)
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem, "Do It returns once the first has started")
        XCTAssertEqual(library.backupJobs.values.filter(\.running).map(\.shoot.id), [a.id], "only the first runs")
        let during = try await status(registry, b)
        XCTAssertEqual(during["batch"]?["total"], 2)
        XCTAssertEqual(during["batch"]?["done"], 0)
        XCTAssertEqual(during["batch"]?["running"], id(a))
        XCTAssertTrue(library.artemisOutcomes[pendingID]?.note?.contains("0 of 2 done") == true, library.artemisOutcomes[pendingID]?.note ?? "no note")
        gate.open()
        for _ in 0..<400 where library.artemisBackupSequence?.finished != true {
            XCTAssertLessThanOrEqual(library.backupJobs.values.filter(\.running).count, 1, "never two at once")
            try await Task.sleep(for: .milliseconds(25))
        }
        await library.endedRefresh?.value
        XCTAssertEqual(library.artemisBackupSequence?.done, [a.id, b.id], "in order")
        XCTAssertEqual(vaultVerified(a), 2)
        XCTAssertEqual(vaultVerified(b), 2)
        let after = try await status(registry, a)
        XCTAssertEqual(after["batch"]?["done"], 2)
        XCTAssertEqual(after["batch"]?["finished"], true)
        XCTAssertEqual(after["batch"]?["running"], .null)
        XCTAssertEqual(library.artemisOutcomes[pendingID]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes[pendingID]?.note, "All 2 backed up, one after another.")
    }

    func testAStoppedRunStopsTheRestWithReasons() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops", files: 3, size: 2_500_000)
        let b = try shootWith(library, "Harbour")
        let c = try shootWith(library, "Meadow")
        _ = try await asks(registry, items([id(a), id(b), id(c)]))
        let pendingID = try XCTUnwrap(library.artemisRequest?.id)
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let started = await library.confirmArtemisRequest()
        XCTAssertNil(started)
        XCTAssertEqual(try library.artemisStopBackup(a), 1)
        gate.open()
        for _ in 0..<400 where library.artemisBackupSequence?.finished != true { try await Task.sleep(for: .milliseconds(25)) }
        await library.endedRefresh?.value
        let sequence = try XCTUnwrap(library.artemisBackupSequence)
        XCTAssertEqual(sequence.failed.map(\.shoot), [a.id])
        XCTAssertEqual(sequence.notRun.map(\.shoot), [b.id, c.id])
        XCTAssertEqual(vaultVerified(b), 0, "nothing after the stopped one started")
        XCTAssertEqual(vaultVerified(c), 0)
        let out = try await status(registry, c)
        XCTAssertEqual(out["batch"]?["not_run"]?.arrayValue?.count, 2)
        XCTAssertEqual(out["batch"]?["failed"]?.arrayValue?.first?["photoshoot"], id(a))
        let note = try XCTUnwrap(library.artemisOutcomes[pendingID]?.note)
        XCTAssertTrue(note.hasPrefix("Stopped: \u{201C}Rooftops\u{201D} did not back up"), note)
        XCTAssertTrue(note.contains("The 2 after it were not started."), note)
        XCTAssertEqual(library.artemisOutcomes[pendingID]?.state, .failed, "the chain stopped: failed, the note keeps the detail")
    }

    func testANewBatchIsRefusedWhileOneRuns() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        _ = try await asks(registry, items([id(a)]))
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let started = await library.confirmArtemisRequest()
        XCTAssertNil(started)
        let refusal = await refused(registry, items([id(b)]))
        XCTAssertTrue(refusal?.contains("still running") == true, refusal ?? "asked")
        gate.open()
        await library.backupJob(for: a)?.finished()
        await library.endedRefresh?.value
    }

    // MARK: MULTI-a2: a finals-only photoshoot (no RAW Workbench folder, no originals)

    private func finalsOnly(_ library: Library, _ name: String = "Frame attempt") throws -> Photoshoot {
        let folder = root.appending(path: "Photography/Fixture Studio/\(name)", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try bytes(3000, seed: 4).write(to: finals.appending(path: "\(name)_0001.jpg"))
        let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = ExistingPhotoshootPlan.make(folder: folder, name: name, kind: .portfolio, persona: persona, client: nil, originals: nil,
                                               finals: finals, addGallery: false)
        XCTAssertNil(plan.problem)
        let (record, _) = try library.addExistingPhotoshoot(plan)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertTrue(shoot.record.photoDumpPath.isEmpty, "no RAW Workbench folder")
        XCTAssertTrue(Backup.noOriginals(shoot))
        return shoot
    }

    func testAFinalsOnlyPhotoshootBacksUpItsFolderToTheVaultAndIsVerified() async throws {
        let library = try library()
        let registry = try registry(library)
        let shoot = try finalsOnly(library)
        XCTAssertNil(library.vaultBackupRefusal(shoot, left: 0, total: 0), "the button is not dimmed for a finals-only photoshoot")
        let pending = try await asks(registry, ["photoshoot": id(shoot)])
        XCTAssertTrue(pending?.summary.contains(BackupWords.noOriginalsWhat) == true, pending?.summary ?? "refused")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        XCTAssertNil(job.result?.problem, job.result?.lines.joined(separator: " ") ?? "")
        XCTAssertNil(job.result?.batchFailure)
        let onVault = vault.appending(path: "Fixture Studio/Frame attempt")
        XCTAssertTrue(fm.fileExists(atPath: onVault.appending(path: "Finals/Frame attempt_0001.jpg").path), "its Finals on the Vault")
        XCTAssertFalse(fm.fileExists(atPath: onVault.appending(path: "Originals").path), "no empty Originals folder made")
        let now = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(now.record.backups.first { $0.destination == PhotographyVault.destinationID }?.state, .verified)
        let d = try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID })
        XCTAssertEqual(Backup.status(of: now, destination: d), "No originals; its folder was last backed up to \(d.name)")
        XCTAssertTrue(now.record.isBackedUp)
        XCTAssertEqual(now.record.backups.first { $0.destination == PhotographyVault.destinationID }?.path, "", "no Originals folder recorded")
        XCTAssertFalse(library.offersRelink(now), "nothing to relink to")
        // Once it gains a RAW Workbench folder (originals coming), the folder-only copy no longer counts as backed up.
        var gained = now.record
        gained.photoDumpPath = root.appending(path: "Bench/Frame attempt").path
        XCTAssertFalse(gained.isBackedUp)
        XCTAssertEqual(gained.backupFact(destinationsConfigured: true), "No backup copy yet")
        let out = try await status(registry, now)
        XCTAssertEqual(out["no_originals"], .string(BackupWords.noOriginalsWhat))
        XCTAssertEqual(out["record_verified_on"]?.arrayValue, [.string(PhotographyVault.destinationID)])
        // A second run: nothing left to copy, still verified, nothing replaced.
        XCTAssertNil(library.startBackup(now, only: PhotographyVault.destinationID, seams: library.artemisBackupSeams))
        await library.backupJob(for: now)?.finished()
        await library.endedRefresh?.value
        let again = try XCTUnwrap(library.backupJob(for: now)?.result)
        XCTAssertEqual(again.folder?.copied, [], again.lines.joined(separator: " "))
        XCTAssertEqual(again.folder?.replaced, [])
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.backups.first { $0.destination == PhotographyVault.destinationID }?.state, .verified)
    }

    func testFinalsOnlyItemsSayNoOriginalsAndStartBackupElsewhereIsRefused() async throws {
        let library = try library()
        let registry = try registry(library)
        let bare = try finalsOnly(library)
        let full = try shootWith(library, "Rooftops")
        let pending = try await asks(registry, items([id(bare), id(full)]))
        let summary = try XCTUnwrap(pending?.summary)
        XCTAssertTrue(summary.contains("- Frame attempt · \(BackupWords.noOriginalsWhat)"), summary)
        XCTAssertTrue(summary.contains("- Rooftops · the whole photoshoot"), summary)
        library.declineArtemisRequest()
        var elsewhere: String?
        do { _ = try await registry.tools["start_backup"]!.run(["photoshoot": id(bare)]) } catch let e as ToolError { elsewhere = e.message }
        XCTAssertEqual(elsewhere, BackupWords.noOriginalsHere)
    }

    func testAnEmptyWorkbenchPathWithOriginalsRecordedIsStillRefused() async throws {
        let library = try library()
        let registry = try registry(library)
        let shoot = try finalsOnly(library)
        let index = RecordStore.url(OriginalsIndex.fileName, in: shoot.folder)
        try Data(#"{"version": 1, "originals": {"IMG_0001.CR2": {"sha256": "abc", "size": 10}}}"#.utf8).write(to: index)
        XCTAssertFalse(Backup.noOriginals(shoot))
        let refusal = await refused(registry, ["photoshoot": id(shoot)])
        XCTAssertEqual(refusal, BackupWords.workingCopyGone)
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: 1, total: 1), BackupWords.workingCopyGone, "the button is dimmed")
        let result = Backup.run(shoot, to: try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID }),
                                personaFolder: "Fixture Studio", clientFolder: nil, whole: true)
        XCTAssertEqual(result.problem, BackupWords.workingCopyGone)
        XCTAssertFalse(fm.fileExists(atPath: vault.appending(path: "Fixture Studio/Frame attempt").path), "nothing written to the Vault")
    }

    func testTheButtonIsDimmedForAnEmptyWorkbenchPathWhileOriginalsJsonCantBeRead() throws {
        let library = try library()
        let shoot = try finalsOnly(library)
        try Data("{ not json".utf8).write(to: RecordStore.url(OriginalsIndex.fileName, in: shoot.folder))
        XCTAssertFalse(Backup.noOriginals(shoot))
        XCTAssertEqual(library.vaultBackupRefusal(shoot, left: nil, total: nil), OriginalsIndex.notReady("nothing can be backed up yet"))
    }

    func testASecondBatchsDoItWhileOneRunsIsRefused() async throws {
        let library = try library()
        let registry = try registry(library)
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        _ = try await asks(registry, items([id(a)]))
        let queued = try await asks(registry, items([id(b)]))
        let second = try XCTUnwrap(queued)
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let first = await library.confirmArtemisRequest()
        XCTAssertNil(first)
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("Another batch of backups") == true, problem ?? "done")
        XCTAssertEqual(library.artemisOutcomes[second.id]?.state, .failed)
        XCTAssertNil(library.backupJob(for: b), "nothing of the second batch started")
        gate.open()
        await library.backupJob(for: a)?.finished()
        await library.endedRefresh?.value
    }

    func testAQueuedRunDroppedWithoutAnyRunEndingStillLetsAWaitingBatchGoOn() async throws {
        let library = try library()
        var busy = true
        var started = 0
        let sequence = BackupSequence(request: "r", steps: steps(1), start: { _ in started += 1; return UUID() }, busy: { _ in busy })
        library.artemisBackupSequence = sequence
        sequence.advance()
        XCTAssertEqual(started, 0, "waits on the queued run")
        busy = false
        // The queued run goes without running (dropped as a clean-up's or a stop's queue drop does): no run ends.
        library.dropQueuedBackups(of: URL(fileURLWithPath: "/elsewhere"))
        XCTAssertEqual(started, 1, "the batch goes on instead of waiting for good")
    }

    func testBatchFailureCountsAnUnwrittenIndexAndFilesStillDownloading() {
        var r = BackupResult(destination: "Vault")
        XCTAssertNil(r.batchFailure)
        r.indexProblem = "disk full"
        XCTAssertNotNil(r.batchFailure)
        r = BackupResult(destination: "Vault")
        var folder = VaultMirror.Outcome()
        folder.waiting = ["Finals/a.jpg"]
        r.folder = folder
        XCTAssertEqual(r.batchFailure, "1 still downloading from iCloud, so not backed up yet.")
    }

    func testSequencerAPhotoshootForgottenMidSequenceIsReportedWithoutHanging() {
        var jobs: [UUID] = []
        let sequence = BackupSequence(request: "r", steps: steps(3), start: { step in
            if step.shoot.lastPathComponent == "1" { throw ToolError("That photoshoot is not listed any more, so it was not backed up.") }
            jobs.append(UUID())
            return jobs.last!
        }, busy: { _ in false })
        sequence.advance()
        sequence.ended(job: jobs[0], failure: nil)
        XCTAssertTrue(sequence.finished, "not hanging")
        XCTAssertEqual(sequence.failed.first?.reason, "That photoshoot is not listed any more, so it was not backed up.")
        XCTAssertEqual(sequence.notRun.count, 1)
    }

    // MULTI-a review 2: the no-originals row's folderCreated is the proof the Vault folder is this photoshoot's own.

    private func backUpToVault(_ library: Library, _ shoot: Photoshoot) async throws -> BackupResult {
        let now = library.photoshoot(shoot.id) ?? shoot
        _ = library.startBackup(now, only: PhotographyVault.destinationID, seams: library.artemisBackupSeams)
        await library.backupJob(for: now)?.finished()
        await library.endedRefresh?.value
        return try XCTUnwrap(library.backupJob(for: now)?.result)
    }

    /// Moves backups.json aside (into the test's stand-in Trash), as if its write failed or it was lost.
    private func loseBackupsJSON(_ shoot: Photoshoot) throws {
        try fm.moveItem(at: BackupIndex.url(in: shoot.folder), to: trash.appending(path: UUID().uuidString + "-backups.json"))
    }

    func testANoOriginalsVaultFolderIsStillItsOwnWithoutBackupsJSONAndOnceItGainsOriginals() async throws {
        let library = try library()
        let shoot = try finalsOnly(library)
        let first = try await backUpToVault(library, shoot)
        XCTAssertNil(first.problem, first.lines.joined(separator: " "))
        let row = try XCTUnwrap(library.photoshoot(shoot.id)?.record.backups.first { $0.destination == PhotographyVault.destinationID })
        XCTAssertTrue(row.folderCreated, "the run made the photoshoot's Vault folder")
        try loseBackupsJSON(shoot)
        let again = try await backUpToVault(library, shoot)
        XCTAssertNil(again.problem, "not refused as another's folder: \(again.lines.joined(separator: " "))")
        // It gains a RAW Workbench folder and originals: Back Up Now adopts the same Vault folder.
        let bench = root.appending(path: "Bench/Frame attempt", directoryHint: .isDirectory)
        try fm.createDirectory(at: bench, withIntermediateDirectories: true)
        let withBench = try library.artemisSetWorkbench(try XCTUnwrap(library.photoshoot(shoot.id)), bench)
        let card = root.appending(path: "Card Frame", directoryHint: .isDirectory)
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/Frame_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes(40_000 + n, seed: n).write(to: url)
        }
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: withBench).copied.count, 2)
        try loseBackupsJSON(shoot)
        let full = try await backUpToVault(library, withBench)
        XCTAssertNil(full.problem, full.lines.joined(separator: " "))
        XCTAssertEqual(vaultVerified(withBench), 2)
        let onVault = vault.appending(path: "Fixture Studio/Frame attempt/Originals").path
        let names = (fm.enumerator(atPath: onVault)?.allObjects as? [String] ?? []).map { ($0 as NSString).lastPathComponent }
        XCTAssertTrue(names.contains("Frame_0001.CR2"), "\(names)")
    }

    func testAnotherPhotoshootsFolderOfTheSameNameOnTheVaultIsStillRefused() async throws {
        let library = try library()
        let stranger = vault.appending(path: "Fixture Studio/Frame attempt", directoryHint: .isDirectory)
        try fm.createDirectory(at: stranger, withIntermediateDirectories: true)
        try bytes(10, seed: 1).write(to: stranger.appending(path: "someone else's.txt"))
        let shoot = try finalsOnly(library)
        let result = try await backUpToVault(library, shoot)
        XCTAssertTrue(result.problem?.contains("Frame attempt") == true, result.lines.joined(separator: " "))
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.isBackedUp, false)
        XCTAssertFalse(fm.fileExists(atPath: stranger.appending(path: "Finals").path), "nothing written into it")
    }

    func testAnyRunEndingLetsAWaitingBatchGoOn() async throws {
        let library = try library()
        let gate = Gate()
        let shoot = try shootWith(library, "Dunes")
        let elsewhere = try runElsewhere(library, shoot, gate: gate)
        var busy = true
        var started = 0
        let sequence = BackupSequence(request: "r", steps: steps(1), start: { _ in started += 1; return UUID() }, busy: { _ in busy })
        library.artemisBackupSequence = sequence
        sequence.advance()
        XCTAssertEqual(started, 0)
        busy = false
        gate.open()
        await library.backupJobs[elsewhere]?.finished()
        await library.endedRefresh?.value
        XCTAssertEqual(started, 1, "the run's end (drain, then the batch) tried the waiting step again")
    }

    // MARK: The sequencer, with fake jobs

    private func steps(_ n: Int) -> [BackupSequence.Step] {
        (0..<n).map { BackupSequence.Step(shoot: URL(fileURLWithPath: "/fake/\($0)"), destination: "vault", going: ["vault"]) }
    }

    func testSequencerStartsStrictlyOneAfterAnotherInOrder() {
        var started: [Int] = []
        var jobs: [UUID] = []
        let sequence = BackupSequence(request: "r", steps: steps(3), start: { step in
            started.append(Int(step.shoot.lastPathComponent)!)
            jobs.append(UUID())
            return jobs.last!
        }, busy: { _ in false })
        sequence.advance()
        sequence.advance()
        XCTAssertEqual(started, [0], "advance again while one runs starts nothing")
        sequence.ended(job: UUID(), failure: nil)
        XCTAssertEqual(started, [0], "another job's end is not this one's")
        sequence.ended(job: jobs[0], failure: nil)
        XCTAssertEqual(started, [0, 1])
        sequence.ended(job: jobs[1], failure: nil)
        sequence.ended(job: jobs[2], failure: nil)
        XCTAssertEqual(started, [0, 1, 2])
        XCTAssertTrue(sequence.finished)
        XCTAssertEqual(sequence.done.count, 3)
        XCTAssertTrue(sequence.notRun.isEmpty)
    }

    func testSequencerFailureStopsTheRestWithNotRunReasons() {
        var jobs: [UUID] = []
        let sequence = BackupSequence(request: "r", steps: steps(4), start: { _ in jobs.append(UUID()); return jobs.last! }, busy: { _ in false })
        sequence.advance()
        sequence.ended(job: jobs[0], failure: nil)
        sequence.ended(job: jobs[1], failure: "It was stopped before the end.")
        XCTAssertEqual(jobs.count, 2, "nothing after the failed one starts")
        XCTAssertTrue(sequence.finished)
        XCTAssertEqual(sequence.failed, [.init(shoot: steps(4)[1].shoot, reason: "It was stopped before the end.")])
        XCTAssertEqual(sequence.notRun.map(\.shoot), Array(steps(4)[2...].map(\.shoot)))
        XCTAssertTrue(sequence.notRun.allSatisfy { $0.reason == "Not started: the backup before it did not complete." })
    }

    func testSequencerAStepThatFailsToStartStopsTheRest() {
        var calls = 0
        let sequence = BackupSequence(request: "r", steps: steps(3), start: { _ in
            calls += 1
            throw ToolError("The Photography Vault is not connected.")
        }, busy: { _ in false })
        sequence.advance()
        XCTAssertEqual(calls, 1)
        XCTAssertNil(sequence.running)
        XCTAssertTrue(sequence.finished)
        XCTAssertEqual(sequence.failed.first?.reason, "The Photography Vault is not connected.")
        XCTAssertEqual(sequence.notRun.count, 2)
    }

    func testSequencerWaitsWhileTheDestinationIsBusy() {
        var busy = true
        var jobs: [UUID] = []
        let sequence = BackupSequence(request: "r", steps: steps(2), start: { _ in jobs.append(UUID()); return jobs.last! }, busy: { _ in busy })
        sequence.advance()
        XCTAssertTrue(jobs.isEmpty, "waits, never two at once")
        XCTAssertFalse(sequence.finished)
        busy = false
        sequence.ended(job: UUID(), failure: "someone else's run")
        XCTAssertEqual(jobs.count, 1, "another run's end frees the destination; its failure is not the batch's")
        XCTAssertTrue(sequence.failed.isEmpty)
    }

    func testSequencerCancelStartsNothingMore() {
        var jobs: [UUID] = []
        let sequence = BackupSequence(request: "r", steps: steps(3), start: { _ in jobs.append(UUID()); return jobs.last! }, busy: { _ in false })
        sequence.advance()
        sequence.cancel("LightTable quit.")
        sequence.ended(job: jobs[0], failure: nil)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(sequence.done.count, 1, "the running one carries on to its end")
        XCTAssertEqual(sequence.notRun.count, 2)
        XCTAssertTrue(sequence.finished)
    }

    // MARK: MULTI-c review: real backups through the runner

    private let vaultID = PhotographyVault.destinationID

    private func single(_ id: String, _ shoot: Photoshoot) -> ArtemisRequest {
        ArtemisRequest(id: id, summary: id, action: .startBackup(shoot: shoot.id, destination: PhotographyVault.destinationID, going: [PhotographyVault.destinationID]))
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(25)) }
    }

    /// A single Back Up Now and a batch, both through the Vault chain: the batch waits for the single's BackupJob to end
    /// (artemisSettled), then for its own BackupSequence, and both are done.
    func testTheVaultChainWaitsForEachRealBackupToEnd() async throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let batch = ArtemisRequest(id: "batch", summary: "batch", action: .startBackups(library.artemisBackupBatch([ArtemisTools.id(of: b)])))
        XCTAssertNil(library.ask(single("a", a)))
        XCTAssertNil(library.ask(batch))
        let run = Task { await library.approveArtemisRequests(["a", "batch"]) }
        try await until { library.artemisRunner?.row("a")?.state == .running && library.backupJobs[self.vaultID]?.running == true }
        XCTAssertEqual(library.artemisRunner?.row("batch")?.state, .waiting, "the Vault takes one at a time")
        XCTAssertEqual(library.backupJobs.values.filter(\.running).map(\.shoot.id), [a.id])
        gate.open()
        let problems = await run.value
        XCTAssertEqual(problems, [])
        XCTAssertEqual(vaultVerified(a), 2)
        XCTAssertEqual(vaultVerified(b), 2)
        XCTAssertEqual(library.artemisOutcomes["a"]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes["batch"]?.state, .done)
    }

    /// A real backup stopped mid-run fails its row, captured straight after Do It; the next Vault row is not started.
    func testAStoppedRealBackupFailsItsRowAndStopsTheVaultChain() async throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops", files: 3, size: 2_500_000)
        let b = try shootWith(library, "Harbour")
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        XCTAssertNil(library.ask(single("a", a)))
        XCTAssertNil(library.ask(single("b", b)))
        let run = Task { await library.approveArtemisRequests(["a", "b"]) }
        try await until { library.backupJobs[self.vaultID]?.running == true }
        XCTAssertEqual(try library.artemisStopBackup(a), 1)
        gate.open()
        let problems = await run.value
        XCTAssertEqual(problems.count, 2)
        XCTAssertEqual(problems.last, ArtemisRunner.notStarted(after: "a"))
        XCTAssertEqual(library.artemisOutcomes["a"]?.state, .failed)
        XCTAssertEqual(library.artemisOutcomes["b"]?.state, .dropped)
        XCTAssertEqual(vaultVerified(b), 0)
    }

    /// MULTI nits: [stop A, back up A]: the stop row ends only once the run it stopped has ended, so the backup after
    /// it starts instead of being refused as already running (which would mark A and the Vault chain).
    func testABackupAfterAStopOfItsPhotoshootWaitsForTheStoppedRunToEnd() async throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops")
        let gate = Gate()
        let backupDrive = try runElsewhere(library, a, gate: gate)
        let job = try XCTUnwrap(library.backupJobs[backupDrive])
        XCTAssertNil(library.ask(ArtemisRequest(id: "stop", summary: "stop", action: .stopBackup(shoot: a.id, jobs: [job.id]))))
        XCTAssertNil(library.ask(single("a", a)))
        let run = Task { await library.approveArtemisRequests(["stop", "a"]) }
        try await until { job.stopping }
        gate.open()
        let problems = await run.value
        XCTAssertEqual(problems, [])
        XCTAssertFalse(job.running)
        XCTAssertEqual(library.artemisOutcomes["a"]?.state, .done)
        XCTAssertEqual(vaultVerified(a), 2, "backed up after the stop")
    }

    /// A storage-place change after a backup is a barrier: it waits until the backup has ended, so the backup goes to
    /// the Vault it was asked for.
    func testASettingAfterABackupWaitsForItToEnd() async throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops")
        let gate = Gate()
        library.artemisBackupSeams.copy.beforeWrite = { _ in gate.wait() }
        let elsewhere = volumes.appending(path: "Other Vault", directoryHint: .isDirectory)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertNil(library.ask(single("a", a)))
        XCTAssertNil(library.ask(ArtemisRequest(id: "place", summary: "place", action: .storagePlace(.photographyVault, elsewhere))))
        let run = Task { await library.approveArtemisRequests(["a", "place"]) }
        try await until { library.backupJobs[self.vaultID]?.running == true }
        XCTAssertEqual(library.artemisRunner?.row("place")?.state, .waiting)
        XCTAssertEqual(library.places.photographyVault?.path, vault.path, "not moved under the backup")
        gate.open()
        _ = await run.value
        XCTAssertEqual(vaultVerified(a), 2, "backed up to the Vault it was asked for")
        XCTAssertNotEqual(library.artemisRunner?.row("place")?.state, .waiting)
    }

    /// Migrate's refusal now covers Back Up Now and Send Finals to Vault from the direct tools too.
    func testNoBackupOrVaultCopyWhileItsOriginalsMigrate() throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops")
        library.migrating.insert(a.id)
        XCTAssertThrowsError(try library.artemisBackupCheck(a, destination: vaultID)) {
            XCTAssertTrue(($0 as? ToolError)?.message.contains("being copied to its RAW Workbench") == true, "\($0)")
        }
        XCTAssertEqual(library.vaultCopyRefusal(a), VaultCopyWords.migrating)
        library.migrating.remove(a.id)
        XCTAssertNoThrow(try library.artemisBackupCheck(a, destination: vaultID))
    }

    // MARK: MULTI-c review: worked out again before Do It, only ever narrowed

    private func backupDrive(_ library: Library, enabled: Bool) throws -> String {
        let folder = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.backups.first { $0.name == "Backup Drive" } ?? library.places.addBackup(name: "Backup Drive", root: FolderRef(folder))
        d.enabled = enabled
        library.places.updateBackup(d)
        return d.id
    }

    func testABackupIsNarrowedNeverWidened() async throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops")
        let backupDriveID = try backupDrive(library, enabled: true)
        let both = Set(try library.artemisBackupCheck(a, destination: nil).map(\.id))
        XCTAssertEqual(both, [vaultID, backupDriveID])
        let asked = ArtemisRequest(id: "r", summary: "r", action: .startBackup(shoot: a.id, destination: nil, going: Array(both)))
        _ = try backupDrive(library, enabled: false)
        let narrowed = await library.refreshed(asked)
        XCTAssertEqual(narrowed?.action, .startBackup(shoot: a.id, destination: nil, going: [vaultID]), "a destination now off is left out")
        let small = ArtemisRequest(id: "s", summary: "s", action: .startBackup(shoot: a.id, destination: nil, going: [vaultID]))
        _ = try backupDrive(library, enabled: true)
        let kept = await library.refreshed(small)
        XCTAssertEqual(kept?.action, small.action, "never widened: Do It's own check then refuses it as changed")
    }

    func testABackupBatchIsNarrowedNeverWidened() async throws {
        let library = try library()
        let a = try shootWith(library, "Rooftops")
        let b = try shootWith(library, "Harbour")
        let asked = library.artemisBackupBatch([ArtemisTools.id(of: a), ArtemisTools.id(of: b)])
        XCTAssertEqual(asked.runs.count, 2)
        let request = ArtemisRequest(id: "r", summary: "r", action: .startBackups(asked))
        let gate = try runElsewhere(library, b)
        let narrowed = await library.refreshed(request)
        guard case let .startBackups(fresh)? = narrowed?.action else { return XCTFail("dropped") }
        XCTAssertEqual(fresh.runs.compactMap(\.shoot), [a.id], "the one now refused is left out")
        XCTAssertTrue(narrowed?.summary.contains("1 photoshoot") == true, narrowed?.summary ?? "")
        // Asked while B was refused: once B is free again it does not come back.
        let without = ArtemisRequest(id: "w", summary: "w", action: .startBackups(library.artemisBackupBatch([ArtemisTools.id(of: a), ArtemisTools.id(of: b)])))
        gate.open()
        await library.backupJob(for: b)?.finished()
        await library.endedRefresh?.value
        let kept = await library.refreshed(without)
        guard case let .startBackups(still)? = kept?.action else { return XCTFail("dropped") }
        XCTAssertEqual(still.runs.compactMap(\.shoot), [a.id])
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
