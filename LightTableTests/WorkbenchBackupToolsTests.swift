//
//  WorkbenchBackupToolsTests.swift
//  LightTableTests
//
//  LOCAL-WB-MCP and the backup tools, from Artemis's side of the bridge: compare_workbench
//  (the card's copy against the master, what sync_back would do), plan_backup (what back_up_now would do) and
//  verify_photoshoot's copy counts. All read only: every test checks the disk is unchanged by them, then runs the
//  existing write (sync_back, a backup) and checks it did what the report said. Fake folders under a unique temporary
//  folder stand in for the RAW Workbench, the Local RAW Workbench card, Backup Drive and the Photography Vault; no real
//  drive, photo or backup is touched and nothing is deleted.
//

import LightTableKit
import XCTest

private let fm = FileManager.default

private func uniqueRoot(_ name: String) -> URL {
    let real = realpath(fm.testTemporaryDirectory.path, nil)!
    defer { free(real) }
    return URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "\(name)/\(UUID().uuidString)", directoryHint: .isDirectory)
}

/// Every file under `folder` (folders left out): size, modification time and bytes.
private func snapshot(_ folder: URL) throws -> [String: String] {
    var out: [String: String] = [:]
    for case let url as URL in try XCTUnwrap(fm.enumerator(at: folder, includingPropertiesForKeys: nil)) {
        let a = try fm.attributesOfItem(atPath: url.path)
        guard (a[.type] as? FileAttributeType) == .typeRegular else { continue }
        out[Ingest.relative(url, in: folder)] = "\(a[.size] ?? 0) \((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \((try Data(contentsOf: url)).base64EncodedString())"
    }
    return out
}

private func setMtime(_ url: URL, _ offset: TimeInterval) throws {
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: offset)], ofItemAtPath: url.path)
}

private func message(_ error: Error) -> String { (error as? ToolError)?.message ?? error.localizedDescription }

private func number(_ json: JSON?) -> Double? { if case let .number(n)? = json { return n }; return nil }

// MARK: compare_workbench

@MainActor
final class WorkbenchCompareToolTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private var library: Library!
    private var plugged = true

    override func setUpWithError() throws {
        root = uniqueRoot("LightTableWBTools")
        for folder in ["Photography/Fixture Studio", "Bench/Fixture Studio/Juniper Fixture/2026-07-10", "Card", "Shoots/Juniper Fixture"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
        plugged = true
    }

    override func tearDown() {
        for path in library?.checkoutFrozen ?? [] { SidecarWriter.thaw(URL(fileURLWithPath: path)) }
        library?.checkoutFrozen = []
    }

    private var master: URL { root.appending(path: "Bench/Fixture Studio/Juniper Fixture", directoryHint: .isDirectory) }
    private var card: URL { root.appending(path: "Card", directoryHint: .isDirectory) }
    private var local: URL { card.appending(path: "Fixture Studio/Juniper Fixture", directoryHint: .isDirectory) }

    /// A photoshoot with three originals, an XMP and a Super Denoise file on the master, checked out to the card.
    private func checkedOut() async throws -> Photoshoot {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.artemisWorkbenchPlace = { _ in nil }
        library.localWorkbenchRoot = card
        library.masterPresent = { [unowned self] _ in plugged }
        library.localWorkbenchCapacity = { _ in 100_000_000 }
        self.library = library
        for n in 1...3 {
            try Data((0..<(30_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ n) }).write(to: master.appending(path: "2026-07-10/IMG_000\(n).CR2"))
        }
        try Data("<x:xmpmeta>first</x:xmpmeta>".utf8).write(to: master.appending(path: "2026-07-10/IMG_0001.xmp"))
        try Data("denoised".utf8).write(to: master.appending(path: "2026-07-10/IMG_0002.superdenoise.dng"))
        try setMtime(master.appending(path: "2026-07-10/IMG_0001.xmp"), -3600)
        let folder = root.appending(path: "Shoots/Juniper Fixture", directoryHint: .isDirectory)
        var plan = ExistingPhotoshootPlan.make(folder: folder, name: "Juniper Fixture", kind: .portfolio, persona: try XCTUnwrap(library.personas.persona("fx-studio")),
                                               client: nil, originals: master, finals: nil, addGallery: false)
        plan.copiesOriginals = false
        let record = try library.addExistingPhotoshoot(plan).0
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        // The originals.json rows the fixture would have from ingest, so the originals are told from the rest.
        let rows = try (1...3).map { n -> OriginalEntry in
            let rel = "2026-07-10/IMG_000\(n).CR2"
            let url = master.appending(path: rel)
            let size = Int64(try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
            return OriginalEntry(path: rel, size: size, modified: .now, sha256: try Ingest.hash(url, cancel: IngestCancel()), ingested: .now, source: "fixture")
        }
        try OriginalsIndex.add(rows, in: shoot.folder, photoshoot: shoot.record.id)
        _ = try await library.checkOutToLocal(shoot, dryRun: false, seams: BackupSeams())
        return try XCTUnwrap(library.photoshoot(shoot.id))
    }

    private func registry() throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func compare(_ shoot: Photoshoot, _ extra: [String: JSON] = [:]) async throws -> [String: JSON] {
        var a: [String: JSON] = ["photoshoot": .string(ArtemisTools.id(of: shoot))]
        a.merge(extra) { $1 }
        guard case let .ok(out) = try await registry().tools["compare_workbench"]!.run(a) else { throw ToolError("asked instead of reading") }
        return try XCTUnwrap(out.objectValue)
    }

    private func file(_ out: [String: JSON], _ path: String) -> JSON? {
        out["files"]?.arrayValue?.first { $0["path"] == .string(path) }
    }

    func testTheToolIsReadOnlyAndNamedSafely() throws {
        library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: root.appending(path: "Settings/R"), keys: KeyStore.memory().store),
                          places: StoragePlaces(folder: root.appending(path: "Settings/P")))
        let tool = try XCTUnwrap(try registry().tools["compare_workbench"])
        XCTAssertFalse(tool.mayNeedConfirmation, "a report: it never asks and never writes")
        XCTAssertFalse(ToolRegistry.isSensitiveName("compare_workbench"))
        XCTAssertTrue(ArtemisTools.localWorkbenchToolNames.contains("compare_workbench"))
    }

    func testEachFileIsComparedWithWhatSyncBackWouldDoAndNothingIsWritten() async throws {
        let shoot = try await checkedOut()
        // In bed, on the card: an edit, a new sidecar, an export; on the master, a newer Super Denoise file and a file the card lacks.
        try Data("<x:xmpmeta>edited in bed</x:xmpmeta>".utf8).write(to: local.appending(path: "2026-07-10/IMG_0001.xmp"))
        try Data("<x:xmpmeta>new</x:xmpmeta>".utf8).write(to: local.appending(path: "2026-07-10/IMG_0003.xmp"))
        try fm.createDirectory(at: local.appending(path: "Exports"), withIntermediateDirectories: true)
        try Data("jpeg".utf8).write(to: local.appending(path: "Exports/IMG_0001.jpg"))
        try Data("newer on master".utf8).write(to: master.appending(path: "2026-07-10/IMG_0002.superdenoise.dng"))
        try setMtime(local.appending(path: "2026-07-10/IMG_0002.superdenoise.dng"), -7200)
        try Data("master only".utf8).write(to: master.appending(path: "notes.txt"))
        let before = (try snapshot(master), try snapshot(local), try snapshot(shoot.folder))

        let out = try await compare(shoot)
        XCTAssertEqual(try snapshot(master), before.0, "nothing written on the master")
        XCTAssertEqual(try snapshot(local), before.1, "nor on the card")
        XCTAssertEqual(try snapshot(shoot.folder), before.2, "nor in the photoshoot's records")

        XCTAssertEqual(out["state"], "out")
        XCTAssertEqual(out["sync_back_applies"], true)
        XCTAssertEqual(file(out, "2026-07-10/IMG_0001.xmp")?["status"], "newer_on_card")
        XCTAssertEqual(file(out, "2026-07-10/IMG_0001.xmp")?["sync_back"], "replaced")
        XCTAssertEqual(file(out, "2026-07-10/IMG_0001.xmp")?["kind"], "sidecar")
        XCTAssertEqual(file(out, "2026-07-10/IMG_0003.xmp")?["status"], "only_on_card")
        XCTAssertEqual(file(out, "2026-07-10/IMG_0003.xmp")?["sync_back"], "copied")
        XCTAssertEqual(file(out, "Exports/IMG_0001.jpg")?["kind"], "other")
        XCTAssertEqual(file(out, "Exports/IMG_0001.jpg")?["sync_back"], "copied")
        XCTAssertEqual(file(out, "2026-07-10/IMG_0002.superdenoise.dng")?["status"], "newer_on_raw_workbench")
        XCTAssertEqual(file(out, "2026-07-10/IMG_0002.superdenoise.dng")?["sync_back"], "kept")
        XCTAssertEqual(file(out, "notes.txt")?["status"], "only_on_raw_workbench")
        XCTAssertEqual(file(out, "notes.txt")?["sync_back"], "unchanged")
        XCTAssertNil(file(out, "2026-07-10/IMG_0001.CR2"), "the same files are counted, not listed, by default")
        XCTAssertEqual(out["counts"]?["same"], 3)
        XCTAssertEqual(out["by_kind"]?["original"]?["same"], 3)
        XCTAssertNotNil(file(out, "2026-07-10/IMG_0001.xmp")?["card"]?["modified"]?.stringValue)

        let originals = try await compare(shoot, ["kind": "original", "include_same": true])
        XCTAssertEqual(originals["files"]?.arrayValue?.count, 3)
        XCTAssertEqual(Set(originals["files"]?.arrayValue?.compactMap { $0["kind"]?.stringValue } ?? []), ["original"])
        let one = try await compare(shoot, ["limit": 1])
        XCTAssertEqual(one["files"]?.arrayValue?.count, 1)
        XCTAssertEqual(one["truncated"], true)

        // The report is what sync_back then does.
        let result = try await library.syncBack(shoot, seams: BackupSeams())
        XCTAssertTrue(result.done, result.lines.joined(separator: " "))
        XCTAssertEqual(Set(result.outcome.copied), ["2026-07-10/IMG_0003.xmp", "Exports/IMG_0001.jpg"])
        XCTAssertEqual(result.outcome.replaced, ["2026-07-10/IMG_0001.xmp"])
        XCTAssertEqual(result.outcome.targetNewer, ["2026-07-10/IMG_0002.superdenoise.dng"])
        XCTAssertTrue(fm.fileExists(atPath: master.appending(path: "notes.txt").path), "nothing on the master is deleted")
    }

    func testAfterSyncBackItStillComparesUntilTheLocalCopyIsRemoved() async throws {
        let shoot = try await checkedOut()
        _ = try await library.syncBack(shoot, seams: BackupSeams())
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        let out = try await compare(after)
        XCTAssertEqual(out["state"], "returned")
        XCTAssertEqual(out["sync_back_applies"], false)
        XCTAssertEqual(out["files"]?.arrayValue?.count, 0, "everything the same after the sync")

        try ShootCheckout(master: master.standardizedFileURL, local: local.standardizedFileURL, state: .removed, checkedOut: .now).write(in: after.folder)
        library.refreshCheckouts()
        do { _ = try await compare(after); XCTFail("compared a removed copy") } catch {
            XCTAssertEqual(message(error), WorkbenchCompareWords.notCheckedOut)
        }
    }

    func testRefusedWhileEitherDriveIsAwayWithNothingWritten() async throws {
        let shoot = try await checkedOut()
        let before = try snapshot(local)
        plugged = false
        do { _ = try await compare(shoot); XCTFail("compared without the master") } catch {
            XCTAssertEqual(message(error), WorkbenchCompareWords.masterAway)
        }
        plugged = true
        library.localWorkbenchRoot = root.appending(path: "No Card")
        do { _ = try await compare(shoot); XCTFail("compared without the card") } catch {
            XCTAssertEqual(message(error), WorkbenchCompareWords.noCard)
        }
        XCTAssertEqual(try snapshot(local), before)
        for line in [WorkbenchCompareWords.notCheckedOut, WorkbenchCompareWords.masterAway, WorkbenchCompareWords.noCard] {
            XCTAssertFalse(line.contains("\u{2014}"), line)
            XCTAssertFalse(line.lowercased().contains("working copy"), line)
            XCTAssertFalse(line.lowercased().contains("the card's copy"), line)
        }
    }
}

// MARK: plan_backup and verify_photoshoot's copies

@MainActor
final class BackupPlanToolTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var trash: URL!
    private var values: ArtemisSwitches.Values!
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        root = uniqueRoot("LightTableBackupPlan")
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
        values = ArtemisSwitches.Values()
    }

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
        seams.lightroomRunning = { false }
        library.artemisBackupSeams = seams
        return library
    }

    private func bytes(_ n: Int, seed: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) }) }

    /// Two originals copied in as ingest does (no automatic backup), and one final.
    private func shootWith(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card Rooftops/DCIM/100TEST", directoryHint: .isDirectory)
        try fm.createDirectory(at: card, withIntermediateDirectories: true)
        for n in 1...2 { try bytes(200_000 + n, seed: n).write(to: card.appending(path: String(format: "Rooftops_%04d.CR2", n))) }
        let source = root.appending(path: "Card Rooftops", directoryHint: .isDirectory)
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: source), from: source, into: shoot).copied.count, 2)
        try bytes(1000, seed: 9).write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Rooftops_0001.jpg"))
        return shoot
    }

    private func vaultShoot(_ library: Library) throws -> Photoshoot {
        try plugInVault()
        library.volumeProbe = probe
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        return try shootWith(library)
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func ok(_ library: Library, _ name: String, _ a: [String: JSON]) async throws -> [String: JSON] {
        guard case let .ok(out) = try await registry(library).tools[name]!.run(a) else { throw ToolError("\(name) asked instead of reading") }
        return try XCTUnwrap(out.objectValue)
    }

    private func id(_ shoot: Photoshoot) -> JSON { .string(ArtemisTools.id(of: shoot)) }

    private func settle(_ library: Library) async throws {
        for _ in 0..<200 where library.backupJobs.values.contains(where: \.running) || library.ingestJobs.values.contains(where: \.running) {
            try await Task.sleep(for: .milliseconds(50))
        }
        await library.endedRefresh?.value
    }

    private func backUp(_ library: Library, _ shoot: Photoshoot) async throws {
        XCTAssertNil(library.startBackup(try XCTUnwrap(library.photoshoot(shoot.id)), only: PhotographyVault.destinationID, seams: library.artemisBackupSeams))
        try await settle(library)
    }

    private func item(_ out: [String: JSON], _ path: String) -> JSON? {
        out["folder"]?["items"]?.arrayValue?.first { $0["path"] == .string(path) }
    }

    func testTheToolIsReadOnlyAndNamedSafely() throws {
        let tool = try XCTUnwrap(try registry(library()).tools["plan_backup"])
        XCTAssertFalse(tool.mayNeedConfirmation, "a report: it never asks and never writes")
        XCTAssertFalse(ToolRegistry.isSensitiveName("plan_backup"))
        XCTAssertTrue(ArtemisTools.backupToolNames.contains("plan_backup"))
    }

    /// REEL-1: a reel with no row yet is said as waiting everywhere a video of his is.
    func testANewReelIsWaitingInThePlanAndTheBackupStatusAsAVideoOfHisIs() async throws {
        let library = library()
        let shoot = try vaultShoot(library)
        try await backUp(library, shoot)
        for name in ["Reel.mp4", "His.mp4"] { try bytes(9000, seed: name.count).write(to: VideosFolder.folder(in: shoot.folder).appending(path: name)) }
        try VideosIndex.noteMade(VideosFolder.folder(in: shoot.folder).appending(path: "Reel.mp4"), as: "Reel.mp4", in: shoot.folder, photoshoot: shoot.record.id)
        XCTAssertEqual(VideosIndex.register(in: shoot.folder, photoshoot: shoot.record.id).registered, ["His.mp4"])
        let plan = try await ok(library, "plan_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(plan["videos"]?["to_copy"], 2)
        XCTAssertNil(item(plan, "Videos/Reel.mp4"), "once, not also among the folder's files")
        let status = try await ok(library, "get_backup_status", ["photoshoot": id(shoot)])
        XCTAssertEqual(status["videos_folder"], 2)
        XCTAssertEqual(status["destinations"]?.arrayValue?.first { $0["id"] == .string(PhotographyVault.destinationID) }?["videos_folder_verified"], 0)
        try await backUp(library, shoot)
        let after = try await ok(library, "plan_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(after["videos"]?["to_copy"], 0)
        XCTAssertEqual(after["videos"]?["already_verified"], 2)
    }

    func testThePlanSaysWhatBackUpNowWouldCopyThenBackUpNowDoesIt() async throws {
        let library = library()
        let shoot = try vaultShoot(library)
        try fm.createDirectory(at: shoot.folder.appending(path: "Notes"), withIntermediateDirectories: true)
        try Data("plan".utf8).write(to: shoot.folder.appending(path: "Notes/plan.txt"))
        try await settle(library)
        let before = try snapshot(root)
        let out = try await ok(library, "plan_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(try snapshot(root), before, "a plan writes nothing anywhere")
        XCTAssertEqual(out["dry_run"], true)
        XCTAssertEqual(out["originals"]?["to_copy"], 2)
        XCTAssertEqual(out["originals"]?["already_verified"], 0)
        XCTAssertEqual(item(out, "Finals/Rooftops_0001.jpg")?["status"], "new")
        XCTAssertEqual(out["folder"]?["counts"]?["newer"], 0)
        XCTAssertNotNil(number(out["free_bytes"]))

        try await backUp(library, shoot)
        let again = try await ok(library, "plan_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(again["originals"]?["to_copy"], 0, "verified on the Vault: not copied again")
        XCTAssertEqual(again["originals"]?["already_verified"], 2)
        XCTAssertNil(item(again, "Finals/Rooftops_0001.jpg"), "the same now: counted, not listed")
        XCTAssertGreaterThan(number(again["folder"]?["counts"]?["same"]) ?? 0, 0)

        // A newer final here, and a file the Vault holds a newer copy of.
        let final = URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "Rooftops_0001.jpg")
        try bytes(1200, seed: 10).write(to: final)
        try setMtime(final, 60)
        let vaultShootFolder = URL(fileURLWithPath: try XCTUnwrap(again["vault_folder"]?.stringValue), isDirectory: true)
        let notes = vaultShootFolder.appending(path: "Notes/plan.txt")
        try Data("edited on the Vault".utf8).write(to: notes)
        try setMtime(notes, 3600)
        let changed = try await ok(library, "plan_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(item(changed, "Finals/Rooftops_0001.jpg")?["status"], "newer")
        XCTAssertEqual(item(changed, "Finals/Rooftops_0001.jpg")?["may_be_unchanged"], false)
        XCTAssertEqual(changed["folder"]?["earlier_edits_replaced"]?.arrayValue, [], "no earlier edit kept yet")
        XCTAssertEqual(item(changed, "Notes/plan.txt")?["status"], "newer_on_vault")

        try await backUp(library, shoot)
        XCTAssertEqual(try Data(contentsOf: vaultShootFolder.appending(path: "Finals/Rooftops_0001.jpg")), bytes(1200, seed: 10), "the newer final replaced the Vault's")
        XCTAssertEqual(try String(contentsOf: notes, encoding: .utf8), "edited on the Vault", "the Vault's newer copy is kept")
        XCTAssertEqual(try Data(contentsOf: vaultShootFolder.appending(path: VaultMirror.previousFolderName + "/Finals/Rooftops_0001.jpg")), bytes(1000, seed: 9), "and the earlier one is kept")

        try bytes(1300, seed: 11).write(to: final)
        try setMtime(final, 120)
        let third = try await ok(library, "plan_backup", ["photoshoot": id(shoot)])
        XCTAssertEqual(third["folder"]?["earlier_edits_replaced"]?.arrayValue, ["Finals/Rooftops_0001.jpg"], "said before the one earlier edit kept there gives way")
    }

    func testRefusedAsBackUpNowIsWhileTheVaultIsAwayAndNoDriveIsRecorded() async throws {
        let library = library()
        let shoot = try shootWith(library)
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let before = try snapshot(root)
        var planRefusal: String?
        do { _ = try await ok(library, "plan_backup", ["photoshoot": id(shoot)]); XCTFail("planned without the Vault") } catch { planRefusal = message(error) }
        XCTAssertTrue(planRefusal?.contains("is not connected") == true, planRefusal ?? "")
        XCTAssertNil(library.places.photographyVaultVolumeUUID, "a plan only reads: no drive is recorded")
        var askRefusal: String?
        do { _ = try await registry(library).tools["back_up_now"]!.run(["photoshoot": id(shoot)]) } catch { askRefusal = message(error) }
        XCTAssertEqual(planRefusal, askRefusal, "the same words as back_up_now")
        XCTAssertEqual(try snapshot(root), before)
    }

    func testVerifyCountsTheVerifiedCopiesOfEachOriginal() async throws {
        let library = library()
        let backupDrive = root.appending(path: "Backup Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: backupDrive.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        var d = library.places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        library.places.updateBackup(d)
        let shoot = try vaultShoot(library)
        try await settle(library)

        let none = try await ok(library, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(none["copies"]?["fewest"], 0)
        XCTAssertEqual(none["copies"]?["none"]?["count"], 2)
        XCTAssertEqual(none["copies"]?["copy_rule_met"], false)
        XCTAssertEqual(none["copies"]?["copy_rule"]?.stringValue, PhotoshootVerify.copyRule)

        XCTAssertNil(library.startBackup(shoot, only: d.id, seams: library.artemisBackupSeams))
        try await settle(library)
        let one = try await ok(library, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(one["copies"]?["fewest"], 1)
        XCTAssertEqual(one["copies"]?["one"]?["count"], 2)
        XCTAssertEqual(one["copies"]?["copy_rule_met"], true, "one verified copy each: today's rule")

        XCTAssertNil(library.startBackup(try XCTUnwrap(library.photoshoot(shoot.id)), only: PhotographyVault.destinationID, seams: library.artemisBackupSeams))
        try await settle(library)
        let two = try await ok(library, "verify_photoshoot", ["photoshoot": id(shoot)])
        XCTAssertEqual(two["copies"]?["fewest"], 2)
        XCTAssertEqual(two["copies"]?["two_or_more"], 2)
        XCTAssertEqual(two["copies"]?["destinations_counted"], 2)
        for line in [PhotoshootVerify.copyRule] {
            XCTAssertFalse(line.lowercased().contains("safe to format"), "Clean Up replaces that cue")
            XCTAssertFalse(line.contains("\u{2014}"))
        }
    }
}
