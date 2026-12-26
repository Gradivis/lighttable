//
//  LocalWorkbenchTests.swift
//  LightTableTests
//
//  LOCAL-WB: a photoshoot checked out from the master RAW Workbench to the Local RAW Workbench card, locked while the
//  master is plugged in, synced back newest-wins with every replaced master file kept, and the card's copy removed only
//  when asked, after the sync. Fake folders under a unique temporary folder for both drives, a stand-in Trash and a
//  stand-in for "the master is plugged in"; no real drive or photo. Nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class LocalWorkbenchTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private var library: Library!
    private var plugged = true
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableLocalWB/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/Fixture Studio", "Bench/Fixture Studio/Juniper Fixture/2026-07-10", "Card", "Trash stand-in", "Shoots/Juniper Fixture"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
        plugged = true
    }

    override func tearDown() {
        // The lock's frozen folders are process-wide: let them go, so no other test sees them.
        for path in library?.checkoutFrozen ?? [] { SidecarWriter.thaw(URL(fileURLWithPath: path)) }
        library?.checkoutFrozen = []
    }

    // MARK: Set-up

    private var bench: URL { root.appending(path: "Bench", directoryHint: .isDirectory) }
    private var master: URL { bench.appending(path: "Fixture Studio/Juniper Fixture", directoryHint: .isDirectory) }
    private var card: URL { root.appending(path: "Card", directoryHint: .isDirectory) }
    private var local: URL { card.appending(path: "Fixture Studio/Juniper Fixture", directoryHint: .isDirectory) }

    private func makeLibrary(free: Int64? = nil) throws -> (Library, Photoshoot) {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench)
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.artemisWorkbenchPlace = { _ in nil }
        library.localWorkbenchRoot = card
        library.masterPresent = { [unowned self] _ in plugged }
        library.localWorkbenchCapacity = { _ in 100_000_000 }
        let trash = root.appending(path: "Trash stand-in")
        library.localWorkbenchTrash = { try FileManager.default.moveItem(at: $0, to: trash.appending(path: UUID().uuidString)) }
        self.library = library

        for n in 1...3 {
            try Data((0..<(30_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ n) }).write(to: master.appending(path: "2026-07-10/IMG_000\(n).CR2"))
        }
        try Data("<x:xmpmeta>first</x:xmpmeta>".utf8).write(to: master.appending(path: "2026-07-10/IMG_0001.xmp"))
        try Data("denoised".utf8).write(to: master.appending(path: "2026-07-10/IMG_0002.superdenoise.json"))
        try Data("hidden".utf8).write(to: master.appending(path: ".DS_Store"))
        try setMtime(master.appending(path: "2026-07-10/IMG_0001.xmp"), -3600)

        let folder = root.appending(path: "Shoots/Juniper Fixture", directoryHint: .isDirectory)
        var plan = ExistingPhotoshootPlan.make(folder: folder, name: "Juniper Fixture", kind: .portfolio, persona: try XCTUnwrap(library.personas.persona("fx-studio")),
                                               client: nil, originals: master, finals: nil, addGallery: false)
        plan.copiesOriginals = false
        let record = try library.addExistingPhotoshoot(plan).0
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        return (library, shoot)
    }

    private func seams(free: Int64? = nil) -> BackupSeams {
        var s = BackupSeams()
        if let free { s.copy.freeSpace = { _ in free } }
        return s
    }

    private func setMtime(_ url: URL, _ offset: TimeInterval) throws {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: offset)], ofItemAtPath: url.path)
    }

    private func message(_ error: Error) -> String { (error as? ToolError)?.message ?? error.localizedDescription }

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

    private func checkedOut() async throws -> (Library, Photoshoot) {
        let (library, shoot) = try makeLibrary()
        _ = try await library.checkOutToLocal(shoot, dryRun: false, seams: seams())
        return (library, try XCTUnwrap(library.photoshoot(shoot.id)))
    }

    // MARK: Checkout

    func testTheDryRunReportsTheSizeAgainstTheCardAndWritesNothing() async throws {
        let (library, shoot) = try makeLibrary()
        let masterBefore = try snapshot(master), shootBefore = try snapshot(shoot.folder)
        let plan = try await library.checkOutToLocal(shoot, dryRun: true, seams: seams(free: 50_000_000_000))
        XCTAssertEqual(plan.total, 5, "the hidden file is left out")
        XCTAssertEqual(plan.files.count, 5)
        XCTAssertGreaterThan(plan.bytes, 90_000)
        XCTAssertEqual(plan.freeSpace, 50_000_000_000)
        XCTAssertEqual(plan.local.path, local.standardizedFileURL.path)
        XCTAssertFalse(plan.done)
        XCTAssertEqual(try snapshot(master), masterBefore)
        XCTAssertEqual(try snapshot(shoot.folder), shootBefore)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: card.path).isEmpty)
    }

    func testRefusedWhenItWillNotFitAndWarnedWhenTheCardWillBeNearlyFull() async throws {
        let (library, shoot) = try makeLibrary()
        do { _ = try await library.checkOutToLocal(shoot, dryRun: false, seams: seams(free: 1 << 30)); XCTFail("copied") } catch {
            XCTAssertTrue(message(error).contains("will not fit"), message(error))
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: card.path).isEmpty)
        XCTAssertNil(library.checkouts[shoot.id])
        library.localWorkbenchCapacity = { _ in 20 * (1 << 30) }
        let near = try await library.checkOutToLocal(shoot, dryRun: true, seams: seams(free: (1 << 30) + 1_000_000))
        XCTAssertNotNil(near.warning)
        library.localWorkbenchCapacity = { _ in 2 * (1 << 30) }
        let roomy = try await library.checkOutToLocal(shoot, dryRun: true, seams: seams(free: (1 << 30) + 1_000_000))
        XCTAssertNil(roomy.warning)
    }

    func testRefusedForAPhotoshootWithNoWorkbenchFolderOrOneOffTheWorkbenchOrWithoutTheCard() async throws {
        let (library, shoot) = try makeLibrary()
        try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { var o = $0; o["photoDumpPath"] = ""; return o }
        library.reloadPhotoshoots()
        do { _ = try await library.checkoutPlan(try XCTUnwrap(library.photoshoot(shoot.id))); XCTFail("planned") } catch {
            XCTAssertEqual(message(error), LocalWorkbenchWords.noWorkbench)
        }
        let vault = root.appending(path: "Vault/Morning Beach", directoryHint: .isDirectory)
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { var o = $0; o["photoDumpPath"] = vault.path; return o }
        library.reloadPhotoshoots()
        do { _ = try await library.checkoutPlan(try XCTUnwrap(library.photoshoot(shoot.id))); XCTFail("planned") } catch {
            XCTAssertEqual(message(error), LocalWorkbenchWords.notOnWorkbench)
        }
        try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { var o = $0; o["photoDumpPath"] = self.master.path; return o }
        library.reloadPhotoshoots()
        library.localWorkbenchRoot = root.appending(path: "No Card")
        do { _ = try await library.checkoutPlan(try XCTUnwrap(library.photoshoot(shoot.id))); XCTFail("planned") } catch {
            XCTAssertEqual(message(error), LocalWorkbenchWords.noCard)
        }
    }

    func testCheckoutCopiesEverythingAndTheCardsCopyBecomesTheWorkingCopy() async throws {
        let (library, shoot) = try makeLibrary()
        let masterBefore = try snapshot(master)
        let plan = try await library.checkOutToLocal(shoot, dryRun: false, seams: seams())
        XCTAssertTrue(plan.done)
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(URL(fileURLWithPath: after.record.photoDumpPath).standardizedFileURL.path, local.standardizedFileURL.path)
        XCTAssertEqual(try snapshot(local), masterBefore.filter { $0.key != ".DS_Store" }, "same bytes and modification times, the hidden file left out")
        XCTAssertEqual(try snapshot(master), masterBefore, "the master is never changed")
        let c = try XCTUnwrap(ShootCheckout.read(in: shoot.folder))
        XCTAssertEqual(c.state, .out)
        XCTAssertEqual(c.master.path, master.standardizedFileURL.path)
        XCTAssertTrue(library.isCheckedOut(after))
        XCTAssertTrue(library.originalsOnCard(after))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.hasPrefix("photoshoot.json.before-checkout-") })
        do { _ = try await library.checkoutPlan(after); XCTFail("checked out twice") } catch { XCTAssertEqual(message(error), LocalWorkbenchWords.already) }
    }

    // MARK: The lock

    func testWithTheMasterPluggedInTheShootIsLockedUntilSyncedBack() async throws {
        let (library, shoot) = try await checkedOut()
        let card1 = root.appending(path: "Other Card", directoryHint: .isDirectory)
        try fm.createDirectory(at: card1, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: card1.appending(path: "IMG_0009.CR2"))
        let xmp = local.appending(path: "2026-07-10/IMG_0001.xmp")

        XCTAssertEqual(library.checkoutLock(shoot), LocalWorkbenchWords.locked("Juniper Fixture"))
        XCTAssertTrue(SidecarWriter.isFrozen(xmp), "no edit is saved on the card while it is locked")
        XCTAssertThrowsError(try SidecarWriter.update(sidecar: xmp, expected: PathStamp.of(xmp)) { _ in }) {
            XCTAssertEqual($0 as? SidecarWriter.Refusal, .cannotWrite)
        }
        XCTAssertTrue(SidecarWriter.isFrozen(master.appending(path: "2026-07-10/IMG_0001.xmp")), "nor on the master while checked out")
        XCTAssertTrue(library.lockedByCheckout([local.appending(path: "2026-07-10/IMG_0001.CR2")]))
        XCTAssertTrue(library.photoshootBusy(shoot.folder))
        XCTAssertNil(library.startIngest([card1.appending(path: "IMG_0009.CR2")], from: card1, into: shoot))
        XCTAssertEqual(library.ingestRefusal, LocalWorkbenchWords.checkedOut("Juniper Fixture"))
        XCTAssertEqual(library.relink(shoot, with: RelinkReport(folder: card1)), RelinkWords.busy)
        let cleanup = await library.startCleanup(shoot)
        XCTAssertEqual(cleanup, CleanupWords.busy)
        XCTAssertEqual(library.startBackup(shoot), LocalWorkbenchWords.checkedOut("Juniper Fixture"))

        // In bed: the master unplugged, the card's copy is edited.
        plugged = false
        library.refreshCheckouts()
        XCTAssertNil(library.checkoutLock(shoot))
        XCTAssertFalse(SidecarWriter.isFrozen(xmp))
        XCTAssertFalse(library.lockedByCheckout([local.appending(path: "2026-07-10/IMG_0001.CR2")]))
        XCTAssertNil(library.startIngest([card1.appending(path: "IMG_0009.CR2")], from: card1, into: shoot), "still no ingest: it is checked out")

        plugged = true
        library.refreshCheckouts()
        XCTAssertNotNil(library.checkoutLock(shoot))
        _ = try await library.syncBack(shoot, seams: seams())
        XCTAssertNil(library.checkoutLock(try XCTUnwrap(library.photoshoot(shoot.id))))
        XCTAssertFalse(SidecarWriter.isFrozen(xmp))
        XCTAssertFalse(SidecarWriter.isFrozen(master.appending(path: "2026-07-10/IMG_0001.xmp")))
        XCTAssertFalse(library.photoshootBusy(shoot.folder))
    }

    // MARK: LOCAL-WB-UI: the way back on screen

    func testTheScreenShowsTheLockStateAndSyncBackOnlyWithBothDrives() async throws {
        let (fresh, notOut) = try makeLibrary()
        XCTAssertNil(fresh.checkoutShown(notOut))
        XCTAssertEqual(fresh.syncBackBlocked(notOut), LocalWorkbenchWords.notOut)
        XCTAssertTrue(fresh.syncBackWaiting.isEmpty)

        let (library, shoot) = try await checkedOut()
        XCTAssertEqual(library.checkoutShown(shoot), .locked)
        XCTAssertEqual(CheckoutShown.locked.badge, LocalWorkbenchWords.lockedBadge)
        XCTAssertNil(library.syncBackBlocked(shoot), "both drives in: Sync Back is offered")
        XCTAssertEqual(library.syncBackWaiting.map(\.id), [shoot.id], "Photoshoots shows its banner")

        plugged = false
        library.refreshCheckouts()
        XCTAssertEqual(library.checkoutShown(shoot), .onCard)
        XCTAssertEqual(CheckoutShown.onCard.badge, LocalWorkbenchWords.checkedOutBadge)
        XCTAssertEqual(library.syncBackBlocked(shoot), LocalWorkbenchWords.needsMaster)
        XCTAssertTrue(library.syncBackWaiting.isEmpty, "no banner while the master is away")

        library.localWorkbenchRoot = root.appending(path: "No Card")
        XCTAssertEqual(library.checkoutShown(shoot), .cardAway)
        XCTAssertEqual(library.syncBackBlocked(shoot), LocalWorkbenchWords.needsMaster)

        plugged = true
        library.refreshCheckouts()
        XCTAssertEqual(library.checkoutShown(shoot), .locked)
        XCTAssertEqual(library.syncBackBlocked(shoot), LocalWorkbenchWords.needsCard, "locked, but the card is out")
        XCTAssertEqual(library.syncBackWaiting.map(\.id), [shoot.id])

        library.localWorkbenchRoot = card
        library.migrating.insert(shoot.id)
        XCTAssertEqual(library.syncBackBlocked(shoot), RegistrationWords.busy("Juniper Fixture"))
        library.migrating.remove(shoot.id)

        _ = try await library.syncBack(shoot, seams: seams())
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertNil(library.checkoutShown(after), "synced back: the banner goes")
        XCTAssertTrue(library.syncBackWaiting.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: local.appending(path: "2026-07-10/IMG_0001.CR2").path), "removing the copy on the Local RAW Workbench stays a separate step")
    }

    func testTheWordsNameThePhotoshoot() {
        XCTAssertTrue(LocalWorkbenchWords.syncBackWaiting("Juniper Fixture").hasPrefix("Sync back \u{201C}Juniper Fixture\u{201D}"))
        XCTAssertTrue(LocalWorkbenchWords.syncBackAsk("Juniper Fixture").hasSuffix(LocalWorkbenchWords.syncBackHelp))
        for line in [LocalWorkbenchWords.syncBackWaiting("x"), LocalWorkbenchWords.onCard, LocalWorkbenchWords.needsMaster, LocalWorkbenchWords.needsCard] {
            XCTAssertFalse(line.contains("\u{2014}"), "no em dashes: \(line)")
        }
    }

    // MARK: Sync back

    func testSyncBackNewestWinsKeepsEveryReplacedFileAndHandsTheMasterBack() async throws {
        let (library, shoot) = try await checkedOut()
        let masterBefore = try snapshot(master)
        let oldXMP = try Data(contentsOf: master.appending(path: "2026-07-10/IMG_0001.xmp"))
        try Data("<x:xmpmeta>edited in bed</x:xmpmeta>".utf8).write(to: local.appending(path: "2026-07-10/IMG_0001.xmp"))
        try Data("<x:xmpmeta>new</x:xmpmeta>".utf8).write(to: local.appending(path: "2026-07-10/IMG_0003.xmp"))
        // A master file newer than the card's: kept.
        try Data("newer on master".utf8).write(to: master.appending(path: "2026-07-10/IMG_0002.superdenoise.json"))
        try setMtime(local.appending(path: "2026-07-10/IMG_0002.superdenoise.json"), -7200)

        let preview = try library.syncBackPlan(shoot)
        XCTAssertEqual(preview.new, ["2026-07-10/IMG_0003.xmp"])
        XCTAssertEqual(preview.newer, ["2026-07-10/IMG_0001.xmp"])
        XCTAssertEqual(preview.masterNewer, ["2026-07-10/IMG_0002.superdenoise.json"])

        let result = try await library.syncBack(shoot, seams: seams())
        XCTAssertTrue(result.done, result.lines.joined(separator: " "))
        XCTAssertEqual(result.outcome.copied, ["2026-07-10/IMG_0003.xmp"])
        XCTAssertEqual(result.outcome.replaced, ["2026-07-10/IMG_0001.xmp"])
        XCTAssertEqual(result.outcome.targetNewer, ["2026-07-10/IMG_0002.superdenoise.json"])
        XCTAssertEqual(try String(contentsOf: master.appending(path: "2026-07-10/IMG_0001.xmp"), encoding: .utf8), "<x:xmpmeta>edited in bed</x:xmpmeta>")
        XCTAssertEqual(try String(contentsOf: master.appending(path: "2026-07-10/IMG_0002.superdenoise.json"), encoding: .utf8), "newer on master")
        XCTAssertEqual(try Data(contentsOf: master.appending(path: result.previous + "/2026-07-10/IMG_0001.xmp")), oldXMP, "the replaced edit is kept")
        for rel in masterBefore.keys {
            XCTAssertTrue(fm.fileExists(atPath: master.appending(path: rel).path), "nothing on the master is deleted: \(rel)")
        }
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(after.record.photoDumpPath, master.standardizedFileURL.path, "the master is the working copy again")
        XCTAssertEqual(ShootCheckout.read(in: shoot.folder)?.state, .returned)
        XCTAssertTrue(fm.fileExists(atPath: local.appending(path: "2026-07-10/IMG_0001.CR2").path), "the card's copy stays")

        // A second sync later keeps its own replaced files beside the first's, never over them.
        let again = try await library.checkOutToLocal(after, dryRun: false, seams: seams())
        XCTAssertTrue(again.refresh)
        try Data("<x:xmpmeta>edited again</x:xmpmeta>".utf8).write(to: local.appending(path: "2026-07-10/IMG_0001.xmp"))
        try setMtime(local.appending(path: "2026-07-10/IMG_0001.xmp"), 60)
        let second = try await library.syncBack(try XCTUnwrap(library.photoshoot(shoot.id)), seams: seams(), now: Date(timeIntervalSinceNow: 5))
        XCTAssertTrue(second.done)
        XCTAssertNotEqual(second.previous, result.previous)
        XCTAssertEqual(try Data(contentsOf: master.appending(path: result.previous + "/2026-07-10/IMG_0001.xmp")), oldXMP)
        XCTAssertEqual(try String(contentsOf: master.appending(path: second.previous + "/2026-07-10/IMG_0001.xmp"), encoding: .utf8), "<x:xmpmeta>edited in bed</x:xmpmeta>")
    }

    func testSyncBackIsRefusedWithoutBothDrives() async throws {
        let (library, shoot) = try await checkedOut()
        plugged = false
        do { _ = try await library.syncBack(shoot, seams: seams()); XCTFail("synced") } catch { XCTAssertEqual(message(error), LocalWorkbenchWords.masterAway) }
        XCTAssertEqual(library.photoshoot(shoot.id).map { URL(fileURLWithPath: $0.record.photoDumpPath).standardizedFileURL.path }, local.standardizedFileURL.path)
    }

    // MARK: Removing the card's copy

    func testTheLocalCopyIsRemovedOnlyWhenAskedAfterTheSyncAndOnlyToTheTrash() async throws {
        let (library, shoot) = try await checkedOut()
        XCTAssertNotNil(library.removeLocalCopy(shoot), "not before the sync")
        XCTAssertTrue(fm.fileExists(atPath: local.path))
        _ = try await library.syncBack(shoot, seams: seams())
        try Data("<x:xmpmeta>late</x:xmpmeta>".utf8).write(to: local.appending(path: "2026-07-10/IMG_0002.xmp"))
        XCTAssertNotNil(library.removeLocalCopy(shoot), "not while the card has a file the master lacks")
        XCTAssertTrue(fm.fileExists(atPath: local.path))
        try Data("<x:xmpmeta>late</x:xmpmeta>".utf8).write(to: master.appending(path: "2026-07-10/IMG_0002.xmp"))
        try setMtime(master.appending(path: "2026-07-10/IMG_0002.xmp"), 60)
        let masterBefore = try snapshot(master)
        XCTAssertNil(library.removeLocalCopy(shoot))
        XCTAssertFalse(fm.fileExists(atPath: local.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appending(path: "Trash stand-in").path).count, 1)
        XCTAssertEqual(try snapshot(master), masterBefore)
        XCTAssertEqual(ShootCheckout.read(in: shoot.folder)?.state, .removed)
    }

    // MARK: Artemis

    private func registry() throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> ToolResult { try await registry.tools[name]!.run(a) }

    func testArtemisChecksOutWithADryRunFirstAndSyncBackAlwaysAsks() async throws {
        let (library, shoot) = try makeLibrary()
        let registry = try registry()
        let id = JSON.string(ArtemisTools.id(of: shoot))
        for name in ArtemisTools.localWorkbenchToolNames { XCTAssertFalse(ToolRegistry.isSensitiveName(name), name) }
        guard case let .ok(status) = try await run(registry, "get_checkout_status", ["photoshoot": id]) else { return XCTFail("status") }
        XCTAssertEqual(status["state"], "not_checked_out")
        guard case let .ok(dry) = try await run(registry, "checkout_photoshoot", ["photoshoot": id]) else { return XCTFail("dry run") }
        XCTAssertEqual(dry["dry_run"], true)
        XCTAssertEqual(dry["total_files"], 5)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: card.path).isEmpty)

        guard case .needsConfirmation = try await run(registry, "checkout_photoshoot", ["photoshoot": id, "dry_run": false]) else { return XCTFail("copied without asking") }
        XCTAssertEqual(library.artemisRequest?.safety, .copyOnly, "copy-only, green")
        let checkedOut = await library.confirmArtemisRequest()
        XCTAssertNil(checkedOut)
        guard case let .ok(out) = try await run(registry, "get_checkout_status", ["photoshoot": id]) else { return XCTFail("status") }
        XCTAssertEqual(out["state"], "out")
        XCTAssertEqual(out["locked"], true)

        values.set[ArtemisSwitches.localWorkbenchKey] = true
        guard case .needsConfirmation = try await run(registry, "sync_back", ["photoshoot": id, "dry_run": false]) else { return XCTFail("synced without asking") }
        XCTAssertEqual(library.artemisRequest?.safety, .listing, "into the master: orange, never pre-ticked")
        let synced = await library.confirmArtemisRequest()
        XCTAssertNil(synced)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, master.standardizedFileURL.path)
        XCTAssertTrue(SetupRules.assistantKeys.contains(ArtemisSwitches.localWorkbenchKey))
    }
}
