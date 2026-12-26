//
//  EditPresetSessionTests.swift
//  LightTableTests
//
//  Presets slice: applying a preset through an edit session (a fake CLI answers), one undo step per gesture,
//  an Amount drag that replaces rather than stacks, and saving only through SidecarWriter.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class EditPresetSessionTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private let preset = EditPreset(id: "warm", name: "Warm", group: "Presets", file: URL(fileURLWithPath: "/presets/warm.lcpreset"))

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// A fake CLI for a preset that sets exposure 0.5 and contrast 20 at 100 percent, scaled by the amount, over any edits.
    private func session(asks: Asks = Asks()) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG_0001.xmp"))
        let bridge = FakeEditBridge()
        var environment = bridge.environment
        environment.preset = { _, edits, _, id, amount in
            let overrides = edits.overrides
            asks.record(id: id, amount: amount, overrides: overrides)
            while asks.isHeld { try? await Task.sleep(for: .milliseconds(5)) }
            var values = overrides
            if id == "relative" { values["light.exposure"] = (overrides["light.exposure"] ?? 0) + 0.1 * Double(amount) / 100; return .init(controls: values) }
            values["light.exposure"] = 0.5 * Double(amount) / 100
            values["light.contrast"] = 20 * Double(amount) / 100
            return .init(controls: values)
        }
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    final class Asks: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(id: String, amount: Int, overrides: [String: Double])] = []
        private var held = false
        var isHeld: Bool { lock.withLock { held } }
        func hold(_ on: Bool) { lock.withLock { held = on } }
        func record(id: String, amount: Int, overrides: [String: Double]) { lock.withLock { list.append((id, amount, overrides)) } }
        var all: [(id: String, amount: Int, overrides: [String: Double])] { lock.withLock { list } }
    }

    func testApplyingAPresetIsOneUndoStep() async throws {
        let session = try await session()
        let changed = try await session.applyPreset(preset, amount: 100)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.edits.overrides, ["light.exposure": 0.5, "light.contrast": 20])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, [:], "one undo takes the whole preset off")
        XCTAssertFalse(session.canUndo)
    }

    func testDraggingTheAmountReplacesTheStepAndStartsFromTheEditsBeforeThePreset() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        session.edit { _ = $0.set(catalogue["light.exposure"]!, to: 1) }
        session.endGesture()
        for amount in [30, 60, 100] { try await session.applyPreset(preset, amount: amount) }
        XCTAssertEqual(asks.all.map(\.amount), [30, 60, 100])
        XCTAssertTrue(asks.all.allSatisfy { $0.overrides == ["light.exposure": 1] }, "each ask starts from the edits before the preset, never stacking")
        XCTAssertEqual(session.edits.overrides["light.contrast"], 20)
        session.endGesture()
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, ["light.exposure": 1], "the whole drag was one step")
    }

    func testASecondDragOfTheSamePresetDoesNotStackOnTheFirst() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        try await session.applyPreset(preset, amount: 60)
        session.endGesture()
        try await session.applyPreset(preset, amount: 100)
        XCTAssertTrue(asks.all.allSatisfy { $0.overrides.isEmpty }, "both ask from the edits before the preset")
        XCTAssertEqual(session.edits.overrides, ["light.exposure": 0.5, "light.contrast": 20])
        // Another edit ends the trying: the next Amount move starts from the edits as they are.
        session.edit { _ = $0.set(catalogue["light.contrast"]!, to: -10) }
        session.endGesture()
        try await session.applyPreset(preset, amount: 50)
        XCTAssertEqual(asks.all.last?.overrides["light.contrast"], -10)
        // Apply starts over from the edits as they are now.
        session.startPresetOver()
        try await session.applyPreset(preset, amount: 100)
        XCTAssertEqual(asks.all.last?.overrides["light.exposure"], 0.25, "includes the earlier preset's result")
    }

    func testAnAnswerThatComesBackAfterAnotherEditIsDropped() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        asks.hold(true)
        let late = Task { try await session.applyPreset(preset, amount: 100) }
        for _ in 0..<200 where asks.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        session.edit { _ = $0.set(catalogue["light.contrast"]!, to: -10) }
        asks.hold(false)
        let changed = try await late.value
        XCTAssertFalse(changed)
        XCTAssertEqual(session.edits.overrides, ["light.contrast": -10], "the edit made meanwhile is kept, the preset answer is not laid over it")
    }

    func testAnotherPresetIsTriedFromTheSameEditsAndApplyKeepsWhatIsThere() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        let other = EditPreset(id: "cool", name: "Cool", group: "Presets", file: preset.file)
        XCTAssertFalse(session.isTrying(preset))
        try await session.applyPreset(preset, amount: 80)
        XCTAssertTrue(session.isTrying(preset))
        XCTAssertFalse(session.isTrying(other))
        session.endGesture()
        try await session.applyPreset(other, amount: 50)
        XCTAssertTrue(asks.all.allSatisfy { $0.overrides.isEmpty }, "the second preset replaces the first, it does not stack on it")
        session.startPresetOver()
        XCTAssertFalse(session.isTrying(other), "kept")
    }

    func testAfterAClickHoveringAnotherPresetPreviewsWhatClickingItProduces() async throws {
        let session = try await session()
        let other = EditPreset(id: "relative", name: "Relative", group: "Presets", file: preset.file)
        try await session.applyPreset(preset, amount: 100)
        session.endGesture()
        let previewed = try await session.presetPreviewArguments(other, amount: 100)
        session.startPresetOver()
        try await session.applyPreset(other, amount: 100)
        XCTAssertEqual(previewed, session.edits.cliArguments(in: catalogue), "the preview is over the first preset, as the click is")
        XCTAssertEqual(session.edits.overrides["light.exposure"], 0.6)
    }

    func testAnAmountAsHugeAsAnyNumberCannotCrashTheClamp() {
        XCTAssertEqual(EditPresetPanel.clamp(1e30), 200)
        XCTAssertEqual(EditPresetPanel.clamp(-1e30), 0)
        XCTAssertEqual(EditPresetPanel.clamp(99_999_999_999_999_999_999), 200)
        XCTAssertEqual(EditPresetPanel.clamp(.infinity), EditPresetPanel.defaultAmount)
    }

    func testAnAmountOfZeroLeavesTheEditsAsTheyWere() async throws {
        let session = try await session()
        let changed = try await session.applyPreset(preset, amount: 0)
        XCTAssertFalse(changed)
        XCTAssertTrue(session.edits.isEmpty)
        XCTAssertFalse(session.canUndo)
    }

    func testTheAppliedPresetSavesThroughTheSidecarWriter() async throws {
        let session = try await session()
        try await session.applyPreset(preset, amount: 100)
        XCTAssertTrue(session.hasUnsavedEdits)
        _ = await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(SidecarReader.read(folder.appending(path: "IMG_0001.xmp"))?.lcSettings,
                       FakeEditBridge.json(["light.contrast": 20, "light.exposure": 0.5]))
    }

    func testAFailedPresetChangesNothingAndSaysWhy() async throws {
        let raw = folder.appending(path: "IMG_0002.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let bridge = FakeEditBridge()
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: bridge.environment) { true }
        let session = try XCTUnwrap(opened)
        do {
            try await session.applyPreset(preset, amount: 100)
            XCTFail("no preset answer")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .other("Presets are not available here."))
        }
        XCTAssertTrue(session.edits.isEmpty)
    }

    func testAnUndoBetweenAsksMakesTheNextStartFromTheNewState() async throws {
        let asks = Asks()
        let session = try await session(asks: asks)
        try await session.applyPreset(preset, amount: 50)
        session.undo()
        session.edit { _ = $0.set(catalogue["light.contrast"]!, to: -10) }
        try await session.applyPreset(preset, amount: 50)
        XCTAssertEqual(asks.all.last?.overrides, ["light.contrast": -10])
    }

    /// The real CLI on a copy of the approved CR2 with the 0.21.1 sidecar (exposure -0.3, contrast 22): skipped where either
    /// is missing. The preset sets exposure 0.5 and contrast 20; the CLI imports it for the one run only and writes nothing.
    func testTheRealCLIAppliesAPresetAtAnAmountAndWritesNothing() async throws {
        let cli = try RealSample.cli()
        let sample = try RealSample.cr2()
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG.xmp"))
        let file = folder.appending(path: "warm.lcpreset")
        try Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"warm-test","name":"Warm test","group":"Presets","settings":{"light":{"exposure":0.5,"contrast":20}}}]}"#.utf8).write(to: file)
        let before = try Data(contentsOf: folder.appending(path: "IMG.xmp"))
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)

        let full = try await bridge.presetValues(of: raw, overrides: [:], file: file, id: "warm-test", amount: 100, catalogue: catalogue)
        XCTAssertEqual(full.controls["light.exposure"], 0.5)
        XCTAssertEqual(full.controls["light.contrast"], 20)
        let none = try await bridge.presetValues(of: raw, overrides: [:], file: file, id: "warm-test", amount: 0, catalogue: catalogue)
        XCTAssertEqual(none.controls["light.exposure"], -0.3, "at 0 percent the photo is as it was")
        let over = try await bridge.presetValues(of: raw, overrides: ["light.exposure": 2], file: file, id: "warm-test", amount: 100, catalogue: catalogue)
        XCTAssertEqual(over.controls["light.exposure"], 0.5, "the edits in progress are the starting point")
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "IMG.xmp")), before, "the CLI wrote no sidecar")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["IMG.CR2", "IMG.xmp", "warm.lcpreset"])
    }
}

@MainActor
final class EditPresetFolderTests: XCTestCase {
    private let fm = FileManager.default

    func testAMissingFolderIsSeededOnceAndNeverTouchedAgain() throws {
        let root = fm.testTemporaryDirectory.appending(path: "LightTablePresetSeed/\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = root.appending(path: "bundled", directoryHint: .isDirectory)
        let folder = root.appending(path: "Recipes", directoryHint: .isDirectory)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"id":"a","name":"A","settings":{}}"#.utf8).write(to: source.appending(path: "a.lcpreset"))
        try Data("ignore me".utf8).write(to: source.appending(path: "readme.txt"))

        XCTAssertEqual(EditPresetFolder.list(in: folder, seeding: source).presets.map(\.id), ["a"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["a.lcpreset"], "only preset files are copied")
        // The person removes it and adds their own: nothing is put back or changed.
        try fm.removeItem(at: folder.appending(path: "a.lcpreset"))
        try Data(#"{"id":"mine","name":"Mine","settings":{}}"#.utf8).write(to: folder.appending(path: "mine.lcpreset"))
        XCTAssertFalse(EditPresetFolder.seedIfMissing(folder, from: source))
        XCTAssertEqual(EditPresetFolder.list(in: folder, seeding: source).presets.map(\.id), ["mine"])
    }

    func testTheBundledExamplesAreValidPresets() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Presets")
        let listing = EditPresetLibrary.read(folder: source)
        XCTAssertEqual(listing.presets.map(\.id), ["lt.example-brighter", "lt.example-moody"])
        XCTAssertEqual(listing.problems, [])
    }
}
