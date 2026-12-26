//
//  FirstSidecarTests.swift
//  LightTableTests
//
//  First sidecar: SidecarWriter.create makes `<stem>.xmp` beside an original that has
//  none, never over anything that is there, and EditSession uses it at the first save. Each test in its own unique
//  temporary folder; nothing is deleted (a read-only folder is made writable again).
//

import Foundation
import LightTableKit
import XCTest

final class SidecarCreateTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private static let settings = #"{"version":1,"process":8,"light":{"exposure":0.7}}"#

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableFirstSidecarTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var target: URL { folder.appending(path: "IMG_0001.xmp") }
    private func names(_ at: URL? = nil) -> [String] { ((try? fm.contentsOfDirectory(atPath: (at ?? folder).path)) ?? []).sorted() }

    private func refusal(_ body: () throws -> Void) -> SidecarWriter.Refusal? {
        do { try body(); return nil } catch { return error as? SidecarWriter.Refusal }
    }

    private func create(_ url: URL? = nil, beforeRename: () -> Void = {}) throws -> Cleanup.Stamp {
        try SidecarWriter.create(sidecar: url ?? target, now: Date(timeIntervalSince1970: 1_800_000_000), beforeRename: beforeRename) {
            SidecarWriter.setSettings(Self.settings, in: $0)
        }
    }

    func testItMakesAReadableSidecarWithTheSettingsAndTheOwnerMarkerAndNothingElse() throws {
        let raw = folder.appending(path: "IMG_0001.CR2")
        try Data("fake raw".utf8).write(to: raw)
        let stamp = try create()
        XCTAssertEqual(stamp, Cleanup.stamp(target))
        XCTAssertEqual(names(), ["IMG_0001.CR2", "IMG_0001.xmp"], "no .bak, no hidden file")
        let reader = try XCTUnwrap(SidecarReader.read(target))
        XCTAssertEqual(reader.lcSettings, Self.settings)
        XCTAssertEqual(reader.lt["editor"], EditApp.lightCraft.rawValue)
        XCTAssertFalse(reader.crsAny, "nothing for Lightroom")
        XCTAssertEqual(EditOwner.owner(target), .lightCraft)
        XCTAssertNil(LightCraft.sidecarProblem(target))
        XCTAssertTrue(LightCraft.writtenByLightCraft(target))
        XCTAssertEqual(LightCraft.sidecar(of: raw), target, "found where LightCraft looks")
        // The same read-back guards as any sidecar: update takes it as it is (its shape round-trips) and keeps one Description.
        let after = try SidecarWriter.update(sidecar: target, expected: stamp) { SidecarWriter.setRating(4, in: $0) }
        XCTAssertEqual(after, Cleanup.stamp(target))
        let text = String(decoding: try Data(contentsOf: target), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "rdf:Description ").count - 1, 1, text)
        XCTAssertEqual(SidecarReader.read(target)?.lcSettings, Self.settings)
    }

    func testAnythingAlreadyThereIsRefusedAndLeftAsItIs() throws {
        let elsewhere = folder.appending(path: "elsewhere.txt")
        try Data("not a sidecar".utf8).write(to: elsewhere)
        let cases: [(String, (URL) throws -> Void)] = [
            ("IMG_0001.xmp", { try Data("theirs".utf8).write(to: $0) }),
            ("IMG_0001.XMP", { try Data("theirs".utf8).write(to: $0) }),
            ("IMG_0001.Xmp", { try Data("theirs".utf8).write(to: $0) }),
            ("IMG_0001.xmp", { try self.fm.createDirectory(at: $0, withIntermediateDirectories: false) }),
            ("IMG_0001.xmp", { try self.fm.createSymbolicLink(atPath: $0.path, withDestinationPath: "/nonexistent/IMG_0001.xmp") }),
            ("IMG_0001.xmp", { try self.fm.createSymbolicLink(at: $0, withDestinationURL: elsewhere) }),
        ]
        for (index, (name, make)) in cases.enumerated() {
            let sub = folder.appending(path: "case\(index)", directoryHint: .isDirectory)
            try fm.createDirectory(at: sub, withIntermediateDirectories: false)
            let there = sub.appending(path: name)
            try make(there)
            let before = names(sub)
            let stampBefore = Cleanup.stamp(there)
            XCTAssertEqual(refusal { _ = try create(sub.appending(path: "IMG_0001.xmp")) }, .exists, name)
            XCTAssertEqual(names(sub), before, "nothing made, no temporary left: \(index)")
            XCTAssertEqual(Cleanup.stamp(there), stampBefore, "untouched: \(index)")
        }
        XCTAssertEqual(try String(contentsOf: elsewhere, encoding: .utf8), "not a sidecar")
    }

    func testTwoCreatesRacingTheSecondIsRefusedAndTheFirstKept() throws {
        var first: Cleanup.Stamp?
        // The other create lands in the gap between the check and the rename: RENAME_EXCL refuses this one.
        XCTAssertEqual(refusal { _ = try create(beforeRename: { first = try? self.create() }) }, .exists)
        XCTAssertNotNil(first)
        XCTAssertEqual(Cleanup.stamp(target), first, "the first is as it was made")
        XCTAssertEqual(SidecarReader.read(target)?.lcSettings, Self.settings)
        XCTAssertEqual(names(), ["IMG_0001.xmp"], "no temporary left")
    }

    func testAnotherAppWritingInTheGapIsNeverReplaced() throws {
        let theirs = Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/> written by another app".utf8)
        XCTAssertEqual(refusal { _ = try create(beforeRename: { try? theirs.write(to: self.target) }) }, .exists)
        XCTAssertEqual(try Data(contentsOf: target), theirs)
        XCTAssertEqual(names(), ["IMG_0001.xmp"])
    }

    func testAFailedSerialiseOrGuardLeavesNoFileAndNoTemporary() throws {
        XCTAssertEqual(refusal {
            _ = try SidecarWriter.create(sidecar: target, serialize: { _ in Data("<x/>".utf8) }) { SidecarWriter.setSettings(Self.settings, in: $0) }
        }, .reserialiseChanged)
        XCTAssertEqual(refusal { _ = try SidecarWriter.create(sidecar: target) { _ in } }, .notXMP, "no settings, nothing made")
        struct Failed: Error {}
        XCTAssertThrowsError(try SidecarWriter.create(sidecar: target) { _ in throw Failed() })
        XCTAssertEqual(names(), [])
    }

    func testAMissingOrReadOnlyFolderIsRefusedAndNothingIsMade() throws {
        XCTAssertEqual(refusal { _ = try create(folder.appending(path: "gone/IMG_0001.xmp")) }, .folderMissing)
        let file = folder.appending(path: "a-file")
        try Data().write(to: file)
        XCTAssertEqual(refusal { _ = try create(file.appending(path: "IMG_0001.xmp")) }, .folderMissing)
        let locked = folder.appending(path: "locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        XCTAssertEqual(refusal { _ = try create(locked.appending(path: "IMG_0001.xmp")) }, .cannotWrite)
        XCTAssertEqual(names(locked), [])
    }

    /// Cleanup, the Vault copy and the finals' settings digest take a made sidecar as the photo's own, like any other.
    func testAMadeSidecarIsThePhotosOwnForCleanupTheVaultAndFinals() throws {
        let workbench = folder.appending(path: "Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: workbench, withIntermediateDirectories: false)
        try Data("fake raw".utf8).write(to: workbench.appending(path: "IMG_0001.CR2"))
        let made = workbench.appending(path: "IMG_0001.xmp")
        _ = try create(made)
        XCTAssertEqual(Cleanup.xmpNames(of: "IMG_0001.CR2", in: names(workbench)), ["IMG_0001.xmp"])
        XCTAssertEqual(Cleanup.xmpExtraNames(of: "IMG_0001.xmp", in: names(workbench)), [], "nothing of the writer's left beside it")
        XCTAssertTrue(FinalsRecord.settingsHash(sidecar: made)?.hasPrefix("lc:") == true)
        let record = PhotoshootRecord(id: "x", name: "Test", kind: .portfolio, persona: "p", client: nil, created: .now,
                                      finalsPath: "", photoDumpPath: workbench.path, backups: [], galleries: [])
        let vault = folder.appending(path: "Vault", directoryHint: .isDirectory)
        let items = VaultCopy.items(record, vaultShoot: vault, catalog: false).items
        XCTAssertEqual(items.map(\.label), ["Originals/IMG_0001.xmp"])
    }
}

@MainActor
final class FirstSidecarSessionTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableFirstSidecarSession/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private func names() -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private func settings() -> String? { SidecarReader.read(sidecar)?.lcSettings }

    private func open(_ bridge: FakeEditBridge) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR2")
        try Data("fake raw".utf8).write(to: raw)
        let session = try await EditSession.open(raw, catalogue: catalogue, environment: bridge.environment) { true }
        return try XCTUnwrap(session)
    }

    func testTheFirstSaveMakesTheSidecarAndTheLineNamesItUntilTheNextChange() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(exposure, to: 1) }
        session.edit { $0.set(exposure, to: 1.5) }
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(session.createdSidecar, sidecar)
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 1.5]), "every edit before the first save is in it")
        XCTAssertEqual(EditOwner.owner(sidecar), .lightCraft)
        XCTAssertEqual(EditPanel.line(session.saving, created: session.createdSidecar), .init(text: "Saved to IMG_0001.xmp", tone: .quiet))
        session.edit { $0.set(exposure, to: 2) }
        XCTAssertNil(session.createdSidecar)
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertNil(session.createdSidecar, "the next save goes through update")
        XCTAssertEqual(names(), ["IMG_0001.CR2", "IMG_0001.xmp", "IMG_0001.xmp.bak"], "update's .bak is the first file's bytes")
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 2]))
        XCTAssertEqual(EditPanel.line(session.saving, created: session.createdSidecar).text, "Saved")
    }

    func testTheAutosaveMakesItAfterTheSameIdleTime() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(exposure, to: 1) }
        XCTAssertEqual(session.saving, .pending)
        XCTAssertEqual(names(), ["IMG_0001.CR2"], "nothing before the idle time")
        for _ in 0..<200 where session.saving != .saved { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(bridge.settingsCalls.count, 1)
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 1]))
    }

    func testASidecarAnotherAppMakesDuringTheFirstSaveIsAConflictAndKeepMineUpdatesIt() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(exposure, to: 1) }
        bridge.hold()
        let saving = Task { await session.flush() }
        for _ in 0..<200 where bridge.settingsCalls.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        let theirs = Data(LightCraftSidecarFixture.edited.utf8)
        try theirs.write(to: sidecar)
        bridge.release()
        let stepAllowed = await saving.value
        XCTAssertFalse(stepAllowed)
        XCTAssertEqual(session.saving, .conflict(.changedElsewhere))
        XCTAssertEqual(try Data(contentsOf: sidecar), theirs, "byte for byte as the other app wrote it")
        XCTAssertEqual(names(), ["IMG_0001.CR2", "IMG_0001.xmp"])
        XCTAssertNil(session.createdSidecar)
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertNil(session.createdSidecar)
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 1]))
        XCTAssertEqual(try Data(contentsOf: SidecarWriter.backupURL(sidecar)), theirs, "through update: theirs kept as the .bak")
    }

    func testASidecarThisSessionSawThatIsGoneIsAConflictNotQuietlyMadeAgain() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        let away = folder.appending(path: "moved-away.xmp")
        try fm.moveItem(at: sidecar, to: away)
        session.edit { $0.set(exposure, to: 2) }
        await session.flush()
        XCTAssertEqual(session.saving, .conflict(.changedElsewhere))
        XCTAssertEqual(names(), ["IMG_0001.CR2", "moved-away.xmp"])
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(session.createdSidecar, sidecar)
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 2]))
    }

    func testAReadOnlyFolderKeepsTheEditsInMemoryWithAReason() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        session.edit { $0.set(exposure, to: 1) }
        let stepAllowed = await session.flush()
        XCTAssertTrue(stepAllowed, "not a conflict: the step goes on, the quit warning stands")
        XCTAssertEqual(session.saving, .notSaved(.cannotCreate(FirstSidecarWords.cannotWrite)))
        XCTAssertEqual(EditPanel.line(session.saving).text, "Not saved: the folder beside the photo can't be written to")
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertEqual(session.edits.value(exposure), 1)
        XCTAssertEqual(names(), ["IMG_0001.CR2"])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 1]))
    }

    func testAFolderNamedLikeTheSidecarIsSaidPlainlyNotShownAsAConflict() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        try fm.createDirectory(at: sidecar, withIntermediateDirectories: false)
        session.edit { $0.set(exposure, to: 1) }
        let stepAllowed = await session.flush()
        XCTAssertTrue(stepAllowed, "not a conflict: Keep mine could never resolve it")
        XCTAssertEqual(session.saving, .notSaved(.cannotCreate("something else is named IMG_0001.xmp")))
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertEqual(names(), ["IMG_0001.CR2", "IMG_0001.xmp"], "the folder is left as it is, no temporary beside it")
    }

    func testUndoToNothingAfterTheFirstSaveSavesEmptySettingsAndKeepsTheFile() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        session.undo()
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        // The undo is a revert to the photo's own value after a save: it is sent explicitly.
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 0]))
        session.redo()
        await session.flush()
        XCTAssertEqual(settings(), FakeEditBridge.json(["light.exposure": 1]))
        XCTAssertEqual(names(), ["IMG_0001.CR2", "IMG_0001.xmp", "IMG_0001.xmp.bak"])
    }

    func testTheWordsKeepTheVocabulary() {
        for text in FirstSidecarWords.all {
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "—"] {
                XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)")
            }
        }
    }
}

/// The real engine reads what create wrote: a copy of the approved CR2, one run at a time; skipped where either is missing.
final class FirstSidecarRealCLITests: XCTestCase {
    func testTheEngineReadsTheSettingsOfAMadeSidecarAndWritesNothing() async throws {
        let cli = try RealSample.cli()
        let sample = try RealSample.cr2()
        let fm = FileManager.default
        let folder = fm.testTemporaryDirectory.appending(path: "LightTableFirstSidecarReal/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        let catalogue = ControlCatalogue([
            Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        ])
        let real = EditCLIBridge(cli: cli, runner: LightCraft.runner)
        let json = try await real.settings(of: raw, overrides: ["light.exposure": 0.5], catalogue: catalogue)
        let made = folder.appending(path: "IMG.xmp")
        try SidecarWriter.create(sidecar: made) { SidecarWriter.setSettings(json, in: $0) }
        let bytes = try Data(contentsOf: made)
        let base = try await real.baseValues(of: raw, catalogue: catalogue)
        XCTAssertEqual(base["light.exposure"], 0.5, "the engine reads what LightTable wrote")
        XCTAssertEqual(try Data(contentsOf: made), bytes, "the engine wrote nothing back")
        XCTAssertEqual(((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted(), ["IMG.CR2", "IMG.xmp"])
    }
}
