//
//  NeuralStrokeSessionTests.swift
//  LightTableTests
//
//  Neural slice 3a, from the caller: a neural stroke is part of the edit state, so it is one step of the one undo
//  stack, every path that makes a fresh state carries it, and the save writes it beside `lc:settings` in the same
//  write. A newer format or text that can't be read is shown (as far as it can be) and never written over. The engine is
//  a fake; every file is in this run's own temporary folder (a copy of the real-format fixture). Nothing is deleted.
//

import LightTableKit
import XCTest

/// A stand-in engine: the photo's settings are `{"crop":{"angle":A},"light":{"exposure":E}}`.
private final class NeuralFakeEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _onDisk = NeuralFakeEngine.text(angle: 0, exposure: -0.3)
    private var _saves = 0

    var onDisk: String { get { lock.withLock { _onDisk } } set { lock.withLock { _onDisk = newValue } } }
    var saves: Int { lock.withLock { _saves } }

    static func text(angle: Double, exposure: Double) -> String {
        EditState.canonical(["crop": ["angle": angle], "light": ["exposure": exposure], "profile": ["id": "lc.color"]])!
    }

    static func values(_ text: String) -> (angle: Double, exposure: Double) {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary
        return ((object?.value(forKeyPath: "crop.angle") as? Double) ?? 0, (object?.value(forKeyPath: "light.exposure") as? Double) ?? 0)
    }

    private func developed(_ edits: EditSession.EngineEdits) -> (angle: Double, exposure: Double) {
        var start = Self.values(edits.document ?? onDisk)
        if let exposure = edits.overrides["light.exposure"] { start.exposure = exposure }
        return start
    }

    var environment: EditSession.Environment {
        var environment = EditSession.Environment(settings: { [self] _, edits in
            lock.withLock { _saves += 1 }
            let result = developed(edits)
            return Self.text(angle: result.angle, exposure: result.exposure)
        }, base: { [self] _ in
            let exposure = Self.values(onDisk).exposure
            return exposure == 0 ? [:] : ["light.exposure": exposure]
        }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
        document: { [self] _ in onDisk },
        develop: { [self] _, edits, command in
            var result = developed(edits)
            if let command, command.id == "crop.straighten",
               let object = try? JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any],
               let angle = (object["angle"] as? NSNumber)?.doubleValue { result.angle = angle }
            return .init(document: Self.text(angle: result.angle, exposure: result.exposure),
                         controls: ["light.exposure": result.exposure, "crop.angle": result.angle])
        })
        environment.preset = { _, _, _, _, _ in
            EditSession.EditPresetAnswer(document: NeuralFakeEngine.text(angle: 0, exposure: 1.5), controls: ["light.exposure": 1.5])
        }
        return environment
    }
}

@MainActor
final class NeuralStrokeSessionTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "crop", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableNeural3aTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var raw: URL { folder.appending(path: "IMG_0001.CR3") }
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private func neuralOnDisk() -> String? { SidecarReader.read(sidecar)?.ltNeural }

    private func stroke(_ id: String) -> NeuralStroke {
        NeuralStroke(id: id, points: [[0.1, 0.2], [0.3, 0.4]], size: 40, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                     basis: .init(w: 600, h: 400), rect: [10, 20, 100, 80], settingsHash: "abc", created: "2026-11-28T10:00:00Z")
    }

    /// The real-format fixture, with their label and their `lt:neuralStrokes` text when given.
    private func fixture(neural: String? = nil, label: Bool = false) -> String {
        var extra = label ? "\n   <xmp:Label>Red</xmp:Label>" : ""
        if let neural { extra += "\n   <lt:neuralStrokes xmlns:lt=\"\(SidecarReader.lt)\">\(neural)</lt:neuralStrokes>" }
        return LightCraftSidecarFixture.edited.replacingOccurrences(of: "<lc:flag>none</lc:flag>", with: "<lc:flag>none</lc:flag>" + extra)
    }

    private func open(_ engine: NeuralFakeEngine, neural: String? = nil) async throws -> EditSession {
        try Data("fake raw".utf8).write(to: raw)
        try Data(fixture(neural: neural).utf8).write(to: sidecar)
        return try await reopen(engine)
    }

    private func reopen(_ engine: NeuralFakeEngine) async throws -> EditSession {
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func changeElsewhere(neural: [NeuralStroke]?) throws {
        try Data(fixture(neural: neural.map(NeuralStrokesFile.encode), label: true).utf8).write(to: sidecar)
    }

    // MARK: Slice 3f: Remove all takes the strokes in its own step

    func testFiles3fClearingInsideACommandGestureIsThatGesturesOneStep() async throws {
        let session = try await open(NeuralFakeEngine())
        session.addNeuralStroke(stroke("a"))
        session.addNeuralStroke(stroke("b"))
        let gesture = session.beginCommandGesture()
        XCTAssertTrue(session.clearNeuralStrokes(in: gesture))
        session.endCommandGesture(gesture)
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.clearNeuralStrokes(in: gesture), "not the open gesture")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, [stroke("a"), stroke("b")], "one undo brings both back")
    }

    func testFiles3fCancellingTheGestureBringsTheStrokesBack() async throws {
        let session = try await open(NeuralFakeEngine())
        session.addNeuralStroke(stroke("a"))
        let gesture = session.beginCommandGesture()
        XCTAssertTrue(session.clearNeuralStrokes(in: gesture))
        XCTAssertTrue(session.cancelCommandGesture(gesture))
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
    }

    func testFiles3fRemoveAllWithOnlyStrokesIsOneUndoStep() async throws {
        let session = try await open(NeuralFakeEngine())
        session.addNeuralStroke(stroke("a"))
        session.addNeuralStroke(stroke("b"))
        let model = HealToolModel()
        let removed = await model.removeAll(in: session)
        XCTAssertTrue(removed)
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, [stroke("a"), stroke("b")])
    }

    func testFiles3fRemoveAllNeverClearsANewerFormatsStrokes() async throws {
        let known = try strokeJSON(stroke("a"))
        let newer = #"{"v":2,"strokes":["# + known + #"]}"#
        let session = try await open(NeuralFakeEngine(), neural: newer)
        XCTAssertNotNil(session.neuralWriteRefusal)
        let before = try Data(contentsOf: sidecar)
        let model = HealToolModel()
        let removed = await model.removeAll(in: session)
        XCTAssertFalse(removed)
        XCTAssertEqual(model.notice, EditWords.brushNeuralLocked)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
        XCTAssertFalse(session.canUndo)
        await session.save()
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
    }

    // MARK: S2: a selected neural stroke is deleted by Delete or the right-click menu

    /// A stroke along `points` (normalised), 0.02 of the long edge: 16 points on the 800 x 600 frame below.
    private func s2Stroke(_ id: String, _ points: [[Double]]) -> NeuralStroke {
        NeuralStroke(id: id, points: points, size: 0.02, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                     basis: .init(w: 600, h: 400), rect: [10, 20, 100, 80], settingsHash: "abc", created: "2026-11-28T10:00:00Z")
    }

    /// The 400 x 300 photo drawn at 800 x 600 from the top left: spot (x, y) is at (800x, 600y) on screen.
    private func s2Frame() throws -> HealFrame {
        let document = #"{"orientation":"Normal","crop":{"flip_h":false,"flip_v":false,"geometry":{"angle":0,"rect":{"x0":0,"y0":0,"x1":1,"y1":1}}}}"#
        return try XCTUnwrap(HealFrame(document: document, picture: CGSize(width: 400, height: 300), in: CGRect(x: 0, y: 0, width: 800, height: 600)))
    }

    private func s2ThreeStrokes(_ session: EditSession) -> [NeuralStroke] {
        let strokes = [s2Stroke("a", [[0.1, 0.2], [0.9, 0.2]]), s2Stroke("b", [[0.1, 0.5], [0.9, 0.5]]), s2Stroke("c", [[0.1, 0.8], [0.9, 0.8]])]
        for s in strokes { XCTAssertTrue(session.addNeuralStroke(s)) }
        return strokes
    }

    func testS2DeleteTakesOffOnlyTheSelectedStrokeAndOneUndoBringsItBackInPlace() async throws {
        let session = try await open(NeuralFakeEngine())
        let strokes = s2ThreeStrokes(session)
        let model = HealToolModel()
        model.selectStroke("b", in: session)
        XCTAssertEqual(model.strokeSelection(in: session), "b")
        let deleted = await model.deleteSelected(in: session)
        XCTAssertTrue(deleted)
        XCTAssertEqual(session.neuralStrokes, [strokes[0], strokes[2]], "the middle one went, not another, and it is gone")
        XCTAssertNil(model.strokeSelection(in: session))
        XCTAssertFalse(model.isDragging)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, strokes, "one undo brings it back where it was")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.neuralStrokes, [strokes[0], strokes[2]])
    }

    func testS2AClickOnAStrokeSelectsItAddsNoSpotAndDeleteTakesItOff() async throws {
        let session = try await open(NeuralFakeEngine())
        let strokes = s2ThreeStrokes(session)
        let frame = try s2Frame()
        let model = HealToolModel()
        // On stroke c's path (y = 0.8 is 480 on screen), a few points off it: inside its 16-point radius.
        model.pointerDown(at: CGPoint(x: 400, y: 486), frame: frame, in: session)
        XCTAssertNil(model.pointerUp(frame: frame, in: session), "a click on a stroke adds no spot")
        XCTAssertEqual(model.strokeSelection(in: session), "c")
        XCTAssertNil(model.selection(in: session))
        let deleted = await model.deleteSelected(in: session)
        XCTAssertTrue(deleted)
        XCTAssertEqual(session.neuralStrokes, [strokes[0], strokes[1]])
    }

    func testS2TheRightClickTargetIsWhatIsUnderThePointerAndDeleteUsesTheSamePath() async throws {
        let session = try await open(NeuralFakeEngine())
        let strokes = s2ThreeStrokes(session)
        let frame = try s2Frame()
        let model = HealToolModel()
        XCTAssertEqual(model.target(at: CGPoint(x: 200, y: 300), frame: frame, in: session), .stroke("b"))
        XCTAssertEqual(model.target(at: CGPoint(x: 200, y: 310), frame: frame, in: session), .stroke("b"))
        XCTAssertNil(model.target(at: CGPoint(x: 200, y: 400), frame: frame, in: session), "between strokes: nothing")
        let missing = await model.delete(.stroke("zzz"), in: session)
        XCTAssertFalse(missing)
        XCTAssertEqual(session.neuralStrokes, strokes)
        let deleted = await model.delete(.stroke("a"), in: session)
        XCTAssertTrue(deleted)
        XCTAssertEqual(session.neuralStrokes, [strokes[1], strokes[2]])
    }

    func testS2SelectingASpotDropsTheStrokeSelection() async throws {
        let session = try await open(NeuralFakeEngine())
        _ = s2ThreeStrokes(session)
        let model = HealToolModel()
        model.selectStroke("a", in: session)
        model.select(nil, in: session)
        XCTAssertNil(model.strokeSelection(in: session))
        model.selectStroke("nope", in: session)
        XCTAssertNil(model.strokeSelection(in: session), "a stroke that is not there is never selected")
        let deleted = await model.deleteSelected(in: session)
        XCTAssertFalse(deleted)
        XCTAssertEqual(session.neuralStrokes.count, 3)
    }

    func testS2ANewerBuildsStrokesAreNeverDeleted() async throws {
        let known = try strokeJSON(stroke("a"))
        let newer = #"{"v":2,"strokes":["# + known + #"]}"#
        let session = try await open(NeuralFakeEngine(), neural: newer)
        XCTAssertNotNil(session.neuralWriteRefusal)
        let before = try Data(contentsOf: sidecar)
        XCTAssertFalse(session.deleteNeuralStroke("a"))
        let model = HealToolModel()
        model.selectStroke("a", in: session)
        let deleted = await model.deleteSelected(in: session)
        XCTAssertFalse(deleted)
        let viaMenu = await model.delete(.stroke("a"), in: session)
        XCTAssertFalse(viaMenu)
        XCTAssertEqual(model.notice, EditWords.brushNeuralLocked)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
        XCTAssertFalse(session.canUndo)
        await session.save()
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
    }

    func testS2ADeletedStrokeIsSavedAndKeepMineKeepsItDeleted() async throws {
        let session = try await open(NeuralFakeEngine())
        let strokes = s2ThreeStrokes(session)
        await session.save()
        XCTAssertTrue(session.deleteNeuralStroke("b"))
        await session.save()
        XCTAssertEqual(NeuralStrokesFile.read(neuralOnDisk()), .strokes([strokes[0], strokes[2]]))
        // Keep mine after someone else added d: theirs without the one I deleted, nothing else lost.
        let d = s2Stroke("d", [[0.5, 0.1], [0.5, 0.9]])
        XCTAssertEqual(EditSession.mergedNeural(mine: [strokes[0], strokes[2]], opened: strokes, theirs: strokes + [d]),
                       [strokes[0], strokes[2], d])
    }

    func testS2RemoveAllHealingLooksQuietNeverTheAccent() {
        XCTAssertEqual(HealRemoveAllLook.of(enabled: true), .quiet)
        XCTAssertEqual(HealRemoveAllLook.of(enabled: false), .unavailable)
        for look in [HealRemoveAllLook.quiet, .unavailable] { XCTAssertFalse(look.usesAccent) }
        XCTAssertGreaterThan(HealRemoveAllLook.quiet.textOpacity, HealRemoveAllLook.unavailable.textOpacity, "light text when it can be pressed")
        XCTAssertGreaterThan(HealRemoveAllLook.quiet.fillOpacity, HealRemoveAllLook.unavailable.fillOpacity, "told apart from a disabled button")
        XCTAssertEqual(EditWords.healRemoveAll, "Remove All Healing")
        XCTAssertEqual(EditWords.healRemoveAllButton, "Remove All Healing")
        XCTAssertEqual(EditWords.healRemoveAllTitle, "Remove all healing?")
    }

    // MARK: Undo shape

    func testOneStrokeIsOneStepAndUndoThenRedoRestoresIt() async throws {
        let session = try await open(NeuralFakeEngine())
        XCTAssertTrue(session.addNeuralStroke(stroke("a")))
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.canUndo, "one stroke, one step")
        XCTAssertFalse(session.hasUnsavedEdits, "back to the saved state")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
    }

    func testASliderMovedAfterTheStrokeIsUndoneAlone() async throws {
        let session = try await open(NeuralFakeEngine())
        session.addNeuralStroke(stroke("a"))
        session.edit { $0.set(exposure, to: 1) }
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, [:])
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
    }

    func testASliderMovedDuringTheFillIsNotUndoneWithTheStroke() async throws {
        let session = try await open(NeuralFakeEngine())
        session.edit(gesture: "light.exposure") { $0.set(exposure, to: 1) }
        session.addNeuralStroke(stroke("a"))
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertEqual(session.edits.overrides, ["light.exposure": 1], "the slider stays")
    }

    func testClearingIsOneStep() async throws {
        let session = try await open(NeuralFakeEngine())
        XCTAssertFalse(session.clearNeuralStrokes(), "nothing to clear")
        session.addNeuralStroke(stroke("a"))
        session.addNeuralStroke(stroke("b"))
        XCTAssertTrue(session.clearNeuralStrokes())
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.neuralStrokes, [stroke("a"), stroke("b")])
    }

    // MARK: Carried across every fresh state

    func testACommandKeepsTheStroke() async throws {
        let session = try await open(NeuralFakeEngine())
        let opened = session.document
        session.addNeuralStroke(stroke("a"))
        let changed = try await session.perform("crop.straighten", params: #"{"angle":3}"#)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")], "undoing the command leaves the stroke")
    }

    func testAPresetKeepsTheStroke() async throws {
        let session = try await open(NeuralFakeEngine())
        session.addNeuralStroke(stroke("a"))
        let preset = EditPreset(id: "a", name: "a", group: "Test", file: URL(fileURLWithPath: "/presets/a.lcpreset"))
        let changed = try await session.applyPreset(preset, amount: 100)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.edits.value(exposure), 1.5)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
    }

    func testEscOnACommandGestureKeepsAStrokeAddedBeforeIt() async throws {
        let session = try await open(NeuralFakeEngine())
        let opened = session.document
        session.addNeuralStroke(stroke("a"))
        let gesture = session.beginCommandGesture()
        _ = try await session.perform("crop.straighten", params: #"{"angle":5}"#, in: gesture)
        XCTAssertTrue(session.cancelCommandGesture(gesture))
        XCTAssertEqual(session.document, opened)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")])
    }

    // MARK: Saving

    func testStrokesAndSettingsLandInOneWriteAndOpenReadsThemBack() async throws {
        let engine = NeuralFakeEngine()
        let session = try await open(engine)
        session.addNeuralStroke(stroke("a"))
        session.edit { $0.set(exposure, to: 1) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(engine.saves, 1, "one save")
        let written = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(NeuralStrokesFile.read(written.ltNeural), .strokes([stroke("a")]))
        XCTAssertEqual(NeuralFakeEngine.values(try XCTUnwrap(written.lcSettings)).exposure, 1, "the settings in the same file")
        XCTAssertEqual(try Data(contentsOf: SidecarWriter.backupURL(sidecar)), Data(fixture().utf8), "the .bak is the sidecar as found")
        XCTAssertFalse(session.hasUnsavedEdits)
        _ = await session.close()

        engine.onDisk = try XCTUnwrap(written.lcSettings)
        let reopened = try await reopen(engine)
        XCTAssertEqual(reopened.neuralStrokes, [stroke("a")])
        XCTAssertNil(reopened.neuralWriteRefusal)
        XCTAssertFalse(reopened.hasUnsavedEdits)
        XCTAssertFalse(reopened.canUndo)
    }

    func testAConflictingUpdateLeavesTheSidecarByteForByteUnchanged() async throws {
        let session = try await open(NeuralFakeEngine())
        session.addNeuralStroke(stroke("a"))
        try changeElsewhere(neural: nil)
        let theirs = try Data(contentsOf: sidecar)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        XCTAssertEqual(try Data(contentsOf: sidecar), theirs)
    }

    func testAnOlderStyleSaveOfTheSettingsOnlyKeepsTheStrokes() throws {
        let text = NeuralStrokesFile.encode([stroke("a")])
        try Data(fixture(neural: text).utf8).write(to: sidecar)
        let stamp = try XCTUnwrap(Cleanup.stamp(sidecar))
        try SidecarWriter.update(sidecar: sidecar, expected: stamp) {
            SidecarWriter.setSettings(NeuralFakeEngine.text(angle: 0, exposure: 2), in: $0)
        }
        XCTAssertEqual(neuralOnDisk(), text)
        XCTAssertEqual(SidecarReader.read(sidecar)?.lcSettings, NeuralFakeEngine.text(angle: 0, exposure: 2))
    }

    // MARK: Conflicts

    func testKeepMineMergesByID() async throws {
        let engine = NeuralFakeEngine()
        let session = try await open(engine, neural: NeuralStrokesFile.encode([stroke("a"), stroke("b")]))
        XCTAssertEqual(session.neuralStrokes, [stroke("a"), stroke("b")])
        session.clearNeuralStrokes()
        session.addNeuralStroke(stroke("c"))
        try changeElsewhere(neural: [stroke("a"), stroke("b"), stroke("d")])
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(session.neuralStrokes, [stroke("d"), stroke("c")], "theirs, minus mine removed, plus mine added")
        XCTAssertEqual(NeuralStrokesFile.read(neuralOnDisk()), .strokes([stroke("d"), stroke("c")]))
    }

    func testLoadTheirsTakesTheirStrokes() async throws {
        let session = try await open(NeuralFakeEngine(), neural: NeuralStrokesFile.encode([stroke("a")]))
        session.addNeuralStroke(stroke("c"))
        try changeElsewhere(neural: [stroke("a"), stroke("d")])
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        await session.loadTheirs()
        XCTAssertEqual(session.neuralStrokes, [stroke("a"), stroke("d")])
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertFalse(session.canUndo)
    }

    // MARK: Formats this build must not write

    private func strokeJSON(_ s: NeuralStroke) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(s), as: UTF8.self)
    }

    func testANewerFormatIsShownAndNeverWrittenOver() async throws {
        let known = try strokeJSON(stroke("a"))
        let newer = #"{"v":2,"strokes":["# + known + #",{"shape":"lasso"}],"extra":true}"#
        let session = try await open(NeuralFakeEngine(), neural: newer)
        XCTAssertEqual(session.neuralStrokes, [stroke("a")], "the strokes this build can read are shown")
        XCTAssertNotNil(session.neuralWriteRefusal)
        let before = try Data(contentsOf: sidecar)
        XCTAssertFalse(session.addNeuralStroke(stroke("b")))
        XCTAssertFalse(session.clearNeuralStrokes())
        await session.save()
        XCTAssertEqual(try Data(contentsOf: sidecar), before, "nothing to write")

        session.edit { $0.set(exposure, to: 1) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(neuralOnDisk(), newer, "a settings save leaves their strokes exactly as they were")
    }

    func testCorruptJSONIsNoStrokesAndRefusesWriting() async throws {
        let corrupt = #"{"v":1,"strokes":["#
        let session = try await open(NeuralFakeEngine(), neural: corrupt)
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertNotNil(session.neuralWriteRefusal)
        XCTAssertFalse(session.addNeuralStroke(stroke("a")))
        session.edit { $0.set(exposure, to: 1) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(neuralOnDisk(), corrupt)
    }
}
