//
//  EditDocumentSessionTests.swift
//  LightTableTests
//
//  E0, from the caller: the session holds the engine's settings document, an engine
//  command is one step of the one undo stack, the save writes the engine's answer through SidecarWriter, and a
//  document changed elsewhere keeps my changes over theirs. The engine here is a fake whose document is a crop angle
//  and an exposure; every file is in this run's own temporary folder (a copy of the real-format fixture).
//

import LightTableKit
import XCTest

/// A stand-in engine: the photo's settings are `{"crop":{"angle":A},"light":{"exposure":E}}`.
private final class FakeDocumentEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _onDisk = FakeDocumentEngine.text(angle: 0, exposure: -0.3)
    private var _saves: [EditSession.EngineEdits] = []
    private var _commands: [String] = []

    var onDisk: String { get { lock.withLock { _onDisk } } set { lock.withLock { _onDisk = newValue } } }
    var saves: [EditSession.EngineEdits] { lock.withLock { _saves } }
    var commands: [String] { lock.withLock { _commands } }

    static func text(angle: Double, exposure: Double) -> String {
        // S-A: the engine's own documents always name a profile (a document with none is the unknown profile).
        EditState.canonical(["crop": ["angle": angle], "light": ["exposure": exposure], "profile": ["id": "lc.color"]])!
    }

    static func values(_ text: String) -> (angle: Double, exposure: Double) {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary
        return ((object?.value(forKeyPath: "crop.angle") as? Double) ?? 0, (object?.value(forKeyPath: "light.exposure") as? Double) ?? 0)
    }

    /// The engine's answer: the document sent (else what is on disk), the control values over it.
    private func developed(_ edits: EditSession.EngineEdits) -> (angle: Double, exposure: Double) {
        var start = Self.values(edits.document ?? onDisk)
        if let exposure = edits.overrides["light.exposure"] { start.exposure = exposure }
        return start
    }

    var environment: EditSession.Environment {
        EditSession.Environment(settings: { [self] _, edits in
            lock.withLock { _saves.append(edits) }
            let result = developed(edits)
            return Self.text(angle: result.angle, exposure: result.exposure)
        }, base: { [self] _ in
            let exposure = Self.values(onDisk).exposure
            return exposure == 0 ? [:] : ["light.exposure": exposure]
        }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
        document: { [self] _ in onDisk },
        develop: { [self] _, edits, command in
            var result = developed(edits)
            if let command {
                lock.withLock { _commands.append(command.id) }
                if command.id == "crop.drag", let object = try? JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any],
                   let to = object["to"] as? [Double], let x = to.first { result.angle = x }
                if command.id == "crop.straighten", let object = try? JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any],
                   let angle = (object["angle"] as? NSNumber)?.doubleValue { result.angle = angle }
            }
            return .init(document: Self.text(angle: result.angle, exposure: result.exposure),
                         controls: ["light.exposure": result.exposure, "crop.angle": result.angle])
        })
    }
}

/// E0b: holds a fake engine's answer until the test lets it go, so a race runs in one known order.
private final class Gate: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _armed = false
    private var arrived = false
    private var opened = false
    private var held: CheckedContinuation<Void, Never>?
    private var watcher: CheckedContinuation<Void, Never>?

    func arm() { lock.withLock { _armed = true } }

    /// Called by the fake: waits here once armed, until `open`.
    func pass() async {
        guard lock.withLock({ _armed }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let (now, waiting) = lock.withLock { () -> (Bool, CheckedContinuation<Void, Never>?) in
                arrived = true
                defer { watcher = nil }
                if opened { return (true, watcher) }
                held = continuation
                return (false, watcher)
            }
            waiting?.resume()
            if now { continuation.resume() }
        }
    }

    /// Returns once the fake is waiting at the gate.
    func reached() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if arrived { return true }
                watcher = continuation
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            opened = true
            defer { held = nil }
            return held
        }
        waiting?.resume()
    }
}

@MainActor
final class EditDocumentSessionTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "crop", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableE0Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var raw: URL { folder.appending(path: "IMG_0001.CR3") }
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private func settingsOnDisk() -> String? { SidecarReader.read(sidecar)?.lcSettings }

    private func open(_ engine: FakeDocumentEngine, environment: EditSession.Environment? = nil) async throws -> EditSession {
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment ?? engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    /// The fake engine with a gate on every command's answer and one on the document read (Keep mine's re-read).
    private func gated(_ engine: FakeDocumentEngine, command: Gate, document: Gate) -> EditSession.Environment {
        var environment = engine.environment
        let develop = environment.develop
        let read = environment.document
        environment.develop = { original, edits, named in
            if named != nil { await command.pass() }
            return try await develop(original, edits, named)
        }
        environment.document = { original in
            await document.pass()
            return try await read(original)
        }
        return environment
    }

    private func straighten(_ session: EditSession, _ angle: Double) async throws -> Bool {
        try await session.perform("crop.straighten", params: #"{"angle":\#(angle)}"#)
    }

    // MARK: Opening

    func testOpeningHoldsTheEnginesDocumentAndWritesNothing() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let before = try Data(contentsOf: sidecar)
        XCTAssertEqual(session.document, engine.onDisk)
        XCTAssertEqual(session.edits.value(exposure), -0.3)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.renderArguments, [], "the document is what is on disk: nothing extra is sent")
        await session.save()
        XCTAssertEqual(engine.saves, [], "nothing to write")
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
    }

    // MARK: A command

    func testACommandIsOneUndoStepAndItsDocumentIsSavedThroughTheWriter() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        let original = try Data(contentsOf: sidecar)
        let changed = try await straighten(session, 2.5)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 2.5, exposure: -0.3))
        XCTAssertEqual(session.edits.value(catalogue["crop.angle"]!), 2.5, "the controls are the engine's after the command")
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertEqual(session.saving, .pending)

        await session.save()
        XCTAssertEqual(engine.saves.last?.document, FakeDocumentEngine.text(angle: 2.5, exposure: -0.3), "the whole document is sent")
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 2.5, exposure: -0.3), "the engine's answer is what is written")
        XCTAssertEqual(SidecarReader.read(sidecar)?.lt["editor"], EditApp.lightCraft.rawValue, "the owner marker")
        XCTAssertEqual(try Data(contentsOf: SidecarWriter.backupURL(sidecar)), original, "the .bak is the sidecar as found")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.canUndo, "one command, one step")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 2.5, exposure: -0.3))
    }

    func testTheControlEditsAreFoldedIntoTheCommandAndComeBackWithItsUndo() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        session.edit { $0.set(exposure, to: 1) }
        let changed = try await straighten(session, 4)
        XCTAssertTrue(changed)
        XCTAssertEqual(engine.commands, ["crop.straighten"])
        XCTAssertEqual(session.edits.overrides, [:], "folded into the document")
        XCTAssertEqual(session.edits.value(exposure), 1)
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 4, exposure: 1))

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.overrides, ["light.exposure": 1], "the slider edit is back as it was")
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 0, exposure: -0.3))
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.hasUnsavedEdits)
    }

    func testTheHistoryPanelJumpsBackAndForwardThroughTheSteps() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        session.edit { $0.set(exposure, to: 1) }
        let changed = try await straighten(session, 4)
        XCTAssertTrue(changed)
        let rows = HistorySteps.rows(session.history.steps, current: session.history.currentIndex, catalogue: catalogue)
        XCTAssertEqual(rows.map(\.label), [HistoryWords.crop, "Exposure", HistoryWords.opened])

        XCTAssertTrue(session.jump(to: 0))
        XCTAssertEqual(session.document, opened)
        XCTAssertEqual(session.edits.value(exposure), -0.3)
        XCTAssertFalse(session.hasUnsavedEdits, "back to what is on disk")
        XCTAssertEqual(session.history.steps.count, 3, "nothing dropped")
        XCTAssertFalse(session.jump(to: 0), "already there")
        XCTAssertTrue(session.jump(to: 2))
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 4, exposure: 1))
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertTrue(session.undo(), "undo goes on from the jump")
        XCTAssertEqual(session.edits.overrides, ["light.exposure": 1])
        XCTAssertFalse(session.jump(to: 3))
    }

    func testTheEnginesOwnUndoIsNeverUsed() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        for id in ["edit.undo", "edit.redo", "edit.anything"] {
            do {
                _ = try await session.perform(id)
                XCTFail("\(id) must be refused")
            } catch {}
        }
        XCTAssertEqual(engine.commands, [], "never reached the engine")
        XCTAssertFalse(session.canUndo)
    }

    func testWithoutADocumentACommandIsRefusedAndNothingChanges() async throws {
        let engine = FakeDocumentEngine()
        var environment = engine.environment
        environment.document = { _ in nil }
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertNil(session.document)
        do {
            _ = try await straighten(session, 3)
            XCTFail("the CLI path holds no document")
        } catch {}
        XCTAssertEqual(engine.commands, [])
        XCTAssertFalse(session.hasUnsavedEdits)
    }

    // MARK: Undo after a save

    func testUndoingASavedCommandSendsTheDocumentUntilTheUndoIsSaved() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        _ = try await straighten(session, 3)
        await session.save()
        engine.onDisk = try XCTUnwrap(settingsOnDisk())
        XCTAssertEqual(session.renderArguments, [EditSession.documentFlag, FakeDocumentEngine.text(angle: 3, exposure: -0.3)],
                       "a document other than the one opened is always sent")

        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.hasUnsavedEdits, "the crop is on disk")
        XCTAssertEqual(session.renderArguments, [EditSession.documentFlag, opened], "the disk holds the crop: the opened document is named")
        await session.save()
        XCTAssertEqual(engine.saves.last?.document, opened)
        XCTAssertEqual(settingsOnDisk(), opened, "the undo is written")
        XCTAssertEqual(session.renderArguments, [], "the disk agrees again: nothing extra")
        XCTAssertFalse(session.hasUnsavedEdits)
    }

    // MARK: Changed elsewhere

    private func changeElsewhere(_ engine: FakeDocumentEngine, exposure: Double) throws {
        engine.onDisk = FakeDocumentEngine.text(angle: 0, exposure: exposure)
        let text = LightCraftSidecarFixture.edited.replacingOccurrences(of: "<lc:flag>none</lc:flag>",
                                                                         with: "<lc:flag>none</lc:flag>\n   <xmp:Label>Red</xmp:Label>")
        try Data(text.utf8).write(to: sidecar)
    }

    func testKeepMineKeepsMyCommandOverTheirOtherChanges() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        _ = try await straighten(session, 3)
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 3, exposure: 0.7), "my crop, their exposure")
        XCTAssertEqual(session.edits.value(exposure), 0.7)
    }

    func testKeepMineWithNoCommandWritesNothingOfMine() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        session.edit { $0.set(exposure, to: 1.2) }
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        await session.keepMine()
        XCTAssertNil(engine.saves.last?.document, "an untouched document is left to the sidecar, as before")
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 0, exposure: 1.2))
    }

    func testLoadTheirsDropsMyCommand() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        _ = try await straighten(session, 3)
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        await session.loadTheirs()
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 0, exposure: 0.7))
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertFalse(session.canUndo)
        XCTAssertEqual(session.renderArguments, [])
    }

    // MARK: Masks, one by one

    func testTheMergeKnowsTheNamesTheAppFindsItsMasksBy() {
        XCTAssertEqual(MaskMerge.brushNames, DodgeBurnMode.allCases.map(\.maskName))
        XCTAssertEqual(MaskMerge.lensBlurSubject, LensBlurSubject.maskName)
    }

    private static func mask(_ id: Int, at: Double, exposure: Double = 1) -> String {
        #"{"id":\#(id),"name":"Mask","adjust":{"exposure":\#(exposure)},"components":[{"shape":{"kind":"radial","rx":\#(at)}}]}"#
    }

    private static func masked(_ masks: [String], exposure: Double = 0) -> String {
        EditState.canonical(#"{"light":{"exposure":\#(exposure)},"masks":[\#(masks.joined(separator: ","))],"profile":{"id":"lc.color"}}"#)!
    }

    /// A session on a fake engine that keeps whole documents (`develop.merge` lays its `settings` over), opened on `opened`.
    private func maskSession(_ engine: FakeDocumentEngine, opened: [String]) async throws -> EditSession {
        engine.onDisk = Self.masked(opened)
        var environment = engine.environment
        environment.settings = { _, edits in edits.document ?? engine.onDisk }
        environment.develop = { _, edits, command in
            var document = edits.document ?? engine.onDisk
            if let command, let params = try JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any],
               let settings = (params["settings"] as? [String: Any]).flatMap(EditState.canonical) {
                document = EditState.merging(settings, over: document)!
            }
            return .init(document: document, controls: [:])
        }
        return try await open(engine, environment: environment)
    }

    private func setMasks(_ session: EditSession, _ masks: [String]) async throws {
        let changed = try await session.perform("develop.merge", params: #"{"settings":{"masks":[\#(masks.joined(separator: ","))]}}"#)
        XCTAssertTrue(changed)
    }

    private func changeMasksElsewhere(_ engine: FakeDocumentEngine, _ masks: [String], label: String = "Red") throws {
        engine.onDisk = Self.masked(masks, exposure: 0.7)
        try Data(LightCraftSidecarFixture.edited.replacingOccurrences(of: "<lc:flag>none</lc:flag>",
            with: "<lc:flag>none</lc:flag>\n   <xmp:Label>\(label)</xmp:Label>").utf8).write(to: sidecar)
    }

    private func line(_ session: EditSession) -> String { EditPanel.statusLine(phase: .editing, session: session).text }

    func testKeepMineKeepsTheirNewMaskAndSaysSoUntilTheNextChange() async throws {
        let engine = FakeDocumentEngine()
        let session = try await maskSession(engine, opened: [])
        try await setMasks(session, [Self.mask(1, at: 0.1)])
        try changeMasksElsewhere(engine, [Self.mask(1, at: 0.9)])
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        XCTAssertEqual(line(session), EditWords.notSavedConflict, "nothing is said before it is so")

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settingsOnDisk(), Self.masked([Self.mask(1, at: 0.9), Self.mask(2, at: 0.1)], exposure: 0.7))
        XCTAssertEqual(line(session), "Saved. Their new mask was kept.")

        try await setMasks(session, [Self.mask(1, at: 0.9)])
        XCTAssertEqual(line(session), "Saving")
        await session.save()
        XCTAssertEqual(line(session), "Saved")
    }

    func testKeepMineSaysWhenMyMaskReplacedTheirs() async throws {
        let engine = FakeDocumentEngine()
        let session = try await maskSession(engine, opened: [Self.mask(1, at: 0.1)])
        try await setMasks(session, [Self.mask(1, at: 0.1, exposure: 2)])
        try changeMasksElsewhere(engine, [Self.mask(1, at: 0.1, exposure: -2)])
        await session.save()
        await session.keepMine()
        XCTAssertEqual(settingsOnDisk(), Self.masked([Self.mask(1, at: 0.1, exposure: 2)], exposure: 0.7))
        XCTAssertEqual(line(session), "Saved. Your mask replaced theirs.")
    }

    func testKeepMineSaysNothingMoreWhenIChangedNoMask() async throws {
        let engine = FakeDocumentEngine()
        let session = try await maskSession(engine, opened: [Self.mask(1, at: 0.1)])
        let changed = try await session.perform("develop.merge", params: #"{"settings":{"light":{"contrast":5}}}"#)
        XCTAssertTrue(changed)
        try changeMasksElsewhere(engine, [Self.mask(1, at: 0.1, exposure: 2), Self.mask(2, at: 0.5)])
        await session.save()
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(line(session), "Saved")
    }

    func testTheMaskLineWaitsForTheSaveThatWorks() async throws {
        let engine = FakeDocumentEngine()
        let session = try await maskSession(engine, opened: [])
        try await setMasks(session, [Self.mask(1, at: 0.1)])
        try changeMasksElsewhere(engine, [Self.mask(1, at: 0.9)])
        await session.save()
        let away = folder.appending(path: "away.CR3")
        try fm.moveItem(at: raw, to: away)
        await session.keepMine()
        XCTAssertEqual(line(session), EditWords.notSavedUnreachable)
        try fm.moveItem(at: away, to: raw)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(line(session), "Saved. Their new mask was kept.")
    }

    func testAMaskISavedEarlierIsNotDoubledByKeepMine() async throws {
        let engine = FakeDocumentEngine()
        let session = try await maskSession(engine, opened: [])
        try await setMasks(session, [Self.mask(1, at: 0.1)])
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        try await setMasks(session, [Self.mask(1, at: 0.1, exposure: 2)])
        try changeMasksElsewhere(engine, [Self.mask(1, at: 0.1), Self.mask(2, at: 0.5)])
        await session.save()
        await session.keepMine()
        XCTAssertEqual(settingsOnDisk(), Self.masked([Self.mask(1, at: 0.1, exposure: 2), Self.mask(2, at: 0.5)], exposure: 0.7))
    }

    // MARK: A command during Keep mine (E0b)

    private func conflicted(_ engine: FakeDocumentEngine, command: Gate, document: Gate) async throws -> EditSession {
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        _ = try await straighten(session, 3)
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        guard case .conflict = session.saving else {
            XCTFail("refused: \(session.saving)")
            throw CancellationError()
        }
        command.arm()
        document.arm()
        return session
    }

    func testACommandWhoseAnswerLandsDuringKeepMineIsDroppedAndSaysSo() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await conflicted(engine, command: command, document: document)
        let late = Task { try await self.straighten(session, 5) }
        await command.reached()
        let keeping = Task { await session.keepMine() }
        await document.reached()
        command.open()
        let landed = try await late.value
        XCTAssertFalse(landed, "Keep mine began first: the late answer counts for nothing, never applied and then overwritten")
        document.open()
        await keeping.value
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 3, exposure: 0.7))
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 3, exposure: 0.7), "my first command, their exposure")
    }

    func testACommandMadeDuringKeepMineIsKeptAndTheConflictWaitsForAnotherTry() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await conflicted(engine, command: command, document: document)
        let keeping = Task { await session.keepMine() }
        await document.reached()
        let during = Task { try await self.straighten(session, 5) }
        await command.reached()
        command.open()
        let landed = try await during.value
        XCTAssertTrue(landed)
        document.open()
        await keeping.value
        guard case .conflict = session.saving else { return XCTFail("my newer command is not written over: \(session.saving)") }
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 5, exposure: -0.3), "the command made meanwhile is still there")

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 5, exposure: 0.7), "the newer command over their exposure")
    }

    // MARK: A document that can't be read (E0b)

    func testAFailedDocumentReadOpensWithTheControlsOnlyAndNeverWritesADocument() async throws {
        let engine = FakeDocumentEngine()
        var environment = engine.environment
        environment.document = { _ in throw RenderEngineError.other("unreadable") }
        let session = try await open(engine, environment: environment)
        XCTAssertNil(session.document, "as on the CLI path: control values only")
        XCTAssertEqual(session.edits.value(exposure), -0.3, "the photo's own values")
        XCTAssertEqual(session.renderArguments, [], "nothing extra is sent")
        do {
            _ = try await straighten(session, 3)
            XCTFail("no document, no commands")
        } catch {}
        XCTAssertEqual(engine.commands, [])

        session.edit { $0.set(exposure, to: 1) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertNil(engine.saves.last?.document, "the engine starts from the sidecar on disk, as before E0")
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 0, exposure: 1), "the sidecar's own settings with the edit")

        try changeElsewhere(engine, exposure: 0.7)
        session.edit { $0.set(exposure, to: 1.2) }
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertNil(engine.saves.last?.document)
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 0, exposure: 1.2))
    }
}

// MARK: Crop slice (a) step 2a: a command gesture (a crop drag) is one undo step

extension EditDocumentSessionTests {
    private func straighten(_ session: EditSession, _ angle: Double, in gesture: EditSession.CommandGesture) async throws -> Bool {
        try await session.perform("crop.straighten", params: #"{"angle":\#(angle)}"#, in: gesture)
    }

    private func angle(_ session: EditSession) -> Double { FakeDocumentEngine.values(session.document ?? "").angle }

    func testAFiftyMoveDragIsOneUndoStepAndUndoReturnsToBeforeItWhole() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        _ = try await straighten(session, 1)
        let drag = session.beginCommandGesture()
        for step in 1...50 {
            let landed = try await straighten(session, 1 + Double(step) / 10, in: drag)
            XCTAssertTrue(landed, "move \(step)")
        }
        session.endCommandGesture(drag)
        XCTAssertEqual(engine.commands.count, 51)
        XCTAssertEqual(angle(session), 6)

        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 1, "one undo: back to before the drag, whole")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.canUndo, "the command before it, then nothing: the drag was one step")
        XCTAssertTrue(session.redo())
        XCTAssertTrue(session.redo())
        XCTAssertEqual(angle(session), 6, "redo brings the drag's end back")
    }

    func testCancellingADragRestoresTheStateBeforeItAndLeavesHistoryAsItWas() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        _ = try await straighten(session, 2)
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.canRedo)

        let drag = session.beginCommandGesture()
        for step in 1...10 { _ = try await straighten(session, Double(step), in: drag) }
        XCTAssertEqual(angle(session), 10)
        XCTAssertTrue(session.cancelCommandGesture(drag))
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.canUndo, "no undo step is left by a cancelled drag")
        XCTAssertTrue(session.canRedo, "and the redo it found is still there")
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.saving, .saved)
        XCTAssertFalse(session.cancelCommandGesture(drag), "a second cancel does nothing")
        let after = try await straighten(session, 4, in: drag)
        XCTAssertFalse(after, "a cancelled drag sends nothing more")
        XCTAssertEqual(engine.commands.count, 11, "the command before it and the ten moves")
    }

    func testALateAnswerAfterTheDragEndedIsDropped() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        let drag = session.beginCommandGesture()
        _ = try await straighten(session, 2, in: drag)
        command.arm()
        let late = Task { try await self.straighten(session, 9, in: drag) }
        await command.reached()
        session.endCommandGesture(drag)
        command.open()
        let landed = try await late.value
        XCTAssertFalse(landed, "the drag had ended: its late answer counts for nothing")
        XCTAssertEqual(angle(session), 2)
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo, "still one step")
    }

    func testALateAnswerAfterTheDragWasCancelledIsDropped() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        let opened = session.document
        let drag = session.beginCommandGesture()
        _ = try await straighten(session, 2, in: drag)
        command.arm()
        let late = Task { try await self.straighten(session, 9, in: drag) }
        await command.reached()
        XCTAssertTrue(session.cancelCommandGesture(drag))
        command.open()
        let landed = try await late.value
        XCTAssertFalse(landed)
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.canUndo)
    }

    func testASecondDragEndsTheFirstAndEachIsOneStep() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let first = session.beginCommandGesture()
        _ = try await straighten(session, 2, in: first)
        _ = try await straighten(session, 3, in: first)
        let second = session.beginCommandGesture()
        let stale = try await straighten(session, 20, in: first)
        XCTAssertFalse(stale, "the first drag ended when the second began")
        _ = try await straighten(session, 5, in: second)
        _ = try await straighten(session, 6, in: second)
        session.endCommandGesture(second)
        XCTAssertEqual(angle(session), 6)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 3, "the first drag kept its end")
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo)
    }

    func testASliderEditOrACommandDuringADragEndsIt() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let drag = session.beginCommandGesture()
        _ = try await straighten(session, 2, in: drag)
        session.edit { $0.set(exposure, to: 1) }
        let afterSlider = try await straighten(session, 4, in: drag)
        XCTAssertFalse(afterSlider)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 2, "the slider edit was its own step")
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo, "the drag was one step")

        let again = session.beginCommandGesture()
        _ = try await straighten(session, 3, in: again)
        _ = try await straighten(session, 7)
        let afterCommand = try await straighten(session, 8, in: again)
        XCTAssertFalse(afterCommand)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 3)
    }

    func testTheIdleSaveWaitsForTheDragAndAFlushEndsItAndWrites() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let before = try Data(contentsOf: sidecar)
        let drag = session.beginCommandGesture()
        _ = try await straighten(session, 2, in: drag)
        await session.save()
        XCTAssertEqual(try Data(contentsOf: sidecar), before, "nothing half-way is written while the drag is open")
        XCTAssertEqual(session.saving, .pending)
        session.endCommandGesture(drag)
        await session.save()
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 2, exposure: -0.3))

        let next = session.beginCommandGesture()
        _ = try await straighten(session, 5, in: next)
        let stepped = await session.flush()
        XCTAssertTrue(stepped)
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 5, exposure: -0.3), "a step or quit ends the drag where it is and writes it")
        let after = try await straighten(session, 9, in: next)
        XCTAssertFalse(after, "the flush ended it")
    }

    func testKeepMineDuringADragDropsItAndWritesNothingHalfWay() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        _ = try await straighten(session, 3)
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        let drag = session.beginCommandGesture()
        _ = try await straighten(session, 8, in: drag)
        XCTAssertEqual(angle(session), 8)
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settingsOnDisk(), FakeDocumentEngine.text(angle: 3, exposure: 0.7), "the drag is dropped: my command before it, their exposure")
        let after = try await straighten(session, 9, in: drag)
        XCTAssertFalse(after)
    }

    func testLoadTheirsDuringADragDropsIt() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        _ = try await straighten(session, 3)
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        let drag = session.beginCommandGesture()
        _ = try await straighten(session, 8, in: drag)
        await session.loadTheirs()
        XCTAssertEqual(session.document, FakeDocumentEngine.text(angle: 0, exposure: 0.7))
        XCTAssertFalse(session.canUndo)
        let after = try await straighten(session, 9, in: drag)
        XCTAssertFalse(after)
    }
}

// MARK: Crop slice (a) step 2a: #2687, which sidecars refuse crop commands

extension EditDocumentSessionTests {
    private func reader(_ attributes: String, lcSettings: Bool = false) throws -> SidecarReader {
        let settings = lcSettings ? #" xmlns:lc="http://ns.lightcraft.app/lc/1.0/" lc:settings="{}""# : ""
        let text = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \#(attributes)\#(settings)/></rdf:RDF></x:xmpmeta>"#
        return try XCTUnwrap(SidecarReader.read(Data(text.utf8)))
    }

    private func document(orientation: String) -> String { EditState.canonical(["orientation": orientation])! }

    /// A document as the engine reads a `crs:` crop (the corners as the rectangle's edges, the angle as stored).
    private func document(_ rect: [Double], angle: Double, orientation: String = "Normal") -> String {
        let geometry: [String: Any] = ["rect": ["x0": rect[0], "y0": rect[1], "x1": rect[2], "y1": rect[3]], "angle": angle]
        return EditState.canonical(["orientation": orientation, "crop": ["geometry": geometry]])!
    }

    private var upright: LightroomCropReading.Photo { .init(aspect: 1.5, upright: true) }

    func testWhichSidecarsRefuseCropCommands() throws {
        let normal = document(orientation: "Normal")
        let turned = document(orientation: "Rotate90")
        let refused = EditWords.cropFromLightroom
        XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:HasCrop="True" crs:CropAngle="3""#), document: normal, photo: upright), refused,
                       "a document that is not the engine's reading of these values")
        XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:CropAngle="-0.5""#), document: normal, photo: upright), refused, "an angle with no HasCrop")
        XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:CropAngle="tilted""#), document: normal, photo: upright), refused, "one it can't read")
        XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="0""#), document: turned, photo: upright), refused,
                       "a Lightroom crop on a turned photo: its corners are not taken through the orientation")
        XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="0""#), document: normal,
                                               photo: .init(aspect: 1.5, upright: false)), refused, "nor through the file's own orientation")
        XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="0""#), document: normal, photo: nil), refused,
                       "a photo whose orientation can't be read")
        XCTAssertNil(EditSession.cropRefusal(try reader(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="0""#), document: normal, photo: upright))
        XCTAssertNil(EditSession.cropRefusal(try reader(#"crs:Exposure2012="+0.25""#), document: turned, photo: nil), "no crop at all")
        XCTAssertNil(EditSession.cropRefusal(try reader(#"crs:HasCrop="False" crs:CropAngle="0""#), document: turned, photo: nil))
        XCTAssertNil(EditSession.cropRefusal(try reader(#"crs:HasCrop="True" crs:CropAngle="3""#, lcSettings: true), document: turned, photo: nil),
                     "lc:settings wins over crs:")
        XCTAssertNil(EditSession.cropRefusal(nil, document: turned, photo: nil), "no sidecar")
    }

    /// The engine takes `crs:HasCrop` as true for "true" in any case and for "1" (crs.rs `boolean`), so this does too.
    func testHasCropIsReadAsTheEngineReadsIt() throws {
        for yes in ["True", "true", "TRUE", "1", " 1 "] {
            XCTAssertTrue(LightroomCropReading.hasCrop(yes), yes)
            XCTAssertEqual(EditSession.cropRefusal(try reader(#"crs:HasCrop="\#(yes)" crs:CropTop="0.1""#), document: document(orientation: "Rotate90"), photo: upright),
                           EditWords.cropFromLightroom, "\(yes): a crop on a turned photo")
            let read = document([0.2, 0.1, 0.8, 0.9], angle: 3)
            let lightroom = try reader(#"crs:HasCrop="\#(yes)" crs:CropTop="0.1" crs:CropLeft="0.2" crs:CropBottom="0.9" crs:CropRight="0.8" crs:CropAngle="3""#)
            guard case .corrected = LightroomCropReading.outcome(lightroom, document: read, photo: upright) else { return XCTFail("\(yes): corrected") }
        }
        for no in ["False", "false", "0", "no", "", nil] {
            XCTAssertFalse(LightroomCropReading.hasCrop(no), no ?? "absent")
        }
        XCTAssertNil(EditSession.cropRefusal(try reader(#"crs:HasCrop="0" crs:CropTop="0.1""#), document: document(orientation: "Rotate90"), photo: upright),
                     "no crop: nothing to orient")
        XCTAssertNil(EditSession.cropRefusal(try reader(#"crs:HasCrop="false" crs:CropTop="0.1" crs:CropAngle="0""#), document: document(orientation: "Rotate90"), photo: upright))
    }

    func testAStraightenedLightroomCropIsCorrectedOnlyFromTheEnginesOwnReading() throws {
        let lightroom = try reader(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropLeft="0.2" crs:CropBottom="0.9" crs:CropRight="0.8" crs:CropAngle="+3""#)
        let read = document([0.2, 0.1, 0.8, 0.9], angle: 3)
        guard case .corrected(let fixed) = LightroomCropReading.outcome(lightroom, document: read, photo: upright) else {
            return XCTFail("the engine's reading is corrected")
        }
        let want = LightroomCrop.normal(.init(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 3), aspect: 1.5)
        XCTAssertEqual(fixed, document([want.x0, want.y0, want.x1, want.y1], angle: want.angle), "only the crop changes")
        XCTAssertEqual(LightroomCropReading.outcome(lightroom, document: fixed, photo: upright), .correct)
        XCTAssertNil(EditSession.cropRefusal(lightroom, document: fixed, photo: upright), "crop commands work on the corrected crop")
        XCTAssertEqual(EditSession.cropRefusal(lightroom, document: read, photo: upright), EditWords.cropFromLightroom, "never on the wrong one")
        XCTAssertEqual(LightroomCropReading.outcome(lightroom, document: document([0.2, 0.1, 0.8, 0.9], angle: 3, orientation: "Rotate90"), photo: upright),
                       .unresolved, "a turned photo is not corrected")
        XCTAssertEqual(LightroomCropReading.outcome(lightroom, document: read, photo: .init(aspect: 1.5, upright: false)), .unresolved)
        XCTAssertEqual(LightroomCropReading.outcome(lightroom, document: read, photo: nil), .unresolved)
        XCTAssertEqual(LightroomCropReading.outcome(lightroom, document: document([0.2, 0.1, 0.8, 0.85], angle: 3), photo: upright), .unresolved,
                       "a document that is not these values read as stored")
        XCTAssertEqual(LightroomCropReading.outcome(lightroom, document: nil, photo: upright), .unresolved, "no document (the CLI path)")
        let unreadable = try reader(#"crs:HasCrop="True" crs:CropTop="high" crs:CropAngle="3""#)
        XCTAssertEqual(LightroomCropReading.outcome(unreadable, document: read, photo: upright), .unresolved, "an edge it can't read")
        XCTAssertEqual(LightroomCropReading.number(" 3/2 "), 1.5, "the engine's numbers: a fraction")
        XCTAssertEqual(LightroomCropReading.number("+0.25"), 0.25)
        XCTAssertNil(LightroomCropReading.number("1/0"))
        XCTAssertNil(LightroomCropReading.number("inf"))
    }

    /// S-A's contract, which the fake's documents used to hide: a settings document that names no profile (or an empty
    /// id) is the unknown profile, never an assumed `lc.color`; one that names a profile gives that id.
    func testADocumentWithNoProfileIdIsTheUnknownProfile() {
        XCTAssertEqual(EditState.profileID(inSettings: #"{"crop":{"angle":0}}"#), EditSettings.unknownProfile)
        XCTAssertEqual(EditState.profileID(inSettings: #"{"profile":{"id":""}}"#), EditSettings.unknownProfile)
        XCTAssertEqual(EditState.profileID(inSettings: #"{"profile":{"amount":100}}"#), EditSettings.unknownProfile)
        XCTAssertEqual(EditState.profileID(inSettings: "not json"), EditSettings.unknownProfile)
        XCTAssertEqual(EditState.profileID(inSettings: #"{"profile":{"id":"lc.mono"}}"#), "lc.mono")
        XCTAssertFalse(EditSettings(baseProfile: EditSettings.unknownProfile).baseProfileKnown)
    }

    func testARefusedCropCommandChangesNothingAndOtherCommandsStillRun() async throws {
        let engine = FakeDocumentEngine()
        try Data("fake raw".utf8).write(to: raw)
        let lightroom = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:HasCrop="True" crs:CropAngle="3"/></rdf:RDF></x:xmpmeta>"#
        try Data(lightroom.utf8).write(to: sidecar)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment.withLightroomCropGates()) { true }
        let session = try XCTUnwrap(opened)
        _ = await session.settledCropRefusal()
        XCTAssertFalse(session.cropEditsAllowed)
        do {
            _ = try await straighten(session, 5)
            XCTFail("refused")
        } catch let refused as EditSession.CropRefused {
            XCTAssertEqual(refused, EditSession.CropRefused(reason: EditWords.cropFromLightroom))
        }
        XCTAssertEqual(engine.commands, [], "never reached the engine")
        XCTAssertFalse(session.canUndo)
        let other = try await session.perform("develop.merge", params: "{}")
        XCTAssertFalse(other, "not refused (the fake changes nothing for it)")
        XCTAssertEqual(engine.commands, ["develop.merge"])
    }
}

// MARK: Crop slice (a) step 2b: the crop refusal is read off the main actor

/// Counts the fake refusal reads, says where each ran, and holds the first one at a gate when armed.
private final class RefusalProbe: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _calls = 0
    private var _onMain: [Bool] = []
    private var _answer: String?
    let gate = Gate()

    var calls: Int { lock.withLock { _calls } }
    var ranOnMainThread: Bool { lock.withLock { _onMain.contains(true) } }
    var answer: String? { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }

    var read: @Sendable (URL, URL?, String?) async -> String? {
        { [self] _, _, _ in
            let on = Thread.isMainThread
            lock.withLock { _calls += 1; _onMain.append(on) }
            await gate.pass()
            return answer
        }
    }
}

extension EditDocumentSessionTests {
    fileprivate func withProbe(_ engine: FakeDocumentEngine, _ probe: RefusalProbe) -> EditSession.Environment {
        var environment = engine.environment
        environment.cropRefusal = probe.read
        return environment
    }

    func testOpeningDoesNotWaitForTheCropRefusalAndItIsReadOffTheMainThread() async throws {
        let engine = FakeDocumentEngine()
        let probe = RefusalProbe()
        probe.gate.arm()
        let session = try await open(engine, environment: withProbe(engine, probe))
        await probe.gate.reached()
        XCTAssertFalse(session.cropRefusalKnown, "open returned while the read is still held")
        XCTAssertFalse(session.cropEditsAllowed, "not known is not allowed")
        probe.gate.open()
        let reason = await session.settledCropRefusal()
        XCTAssertNil(reason)
        XCTAssertTrue(session.cropRefusalKnown)
        XCTAssertTrue(session.cropEditsAllowed)
        XCTAssertEqual(probe.calls, 1, "read once")
        XCTAssertFalse(probe.ranOnMainThread)
    }

    func testTheDefaultCropRefusalReadRunsOffTheMainThread() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let reason = await session.settledCropRefusal()
        XCTAssertNil(reason, "a fake raw and a LightCraft sidecar: no Lightroom crop")
        // The same function the default runs, called from here, is a plain nonisolated one.
        let off = await Task.detached { EditSession.cropRefusal(of: URL(fileURLWithPath: "/nonexistent"), sidecar: nil, document: nil) }.value
        XCTAssertNil(off)
    }

    func testAPerformOfACropCommandWaitsForAnUnknownRefusalAndIsRefusedByIt() async throws {
        let engine = FakeDocumentEngine()
        let probe = RefusalProbe()
        probe.answer = EditWords.cropFromLightroom
        probe.gate.arm()
        let session = try await open(engine, environment: withProbe(engine, probe))
        await probe.gate.reached()
        let running = Task { try await straighten(session, 5) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(engine.commands, [], "waiting, not skipped and not sent")
        probe.gate.open()
        do {
            _ = try await running.value
            XCTFail("refused")
        } catch let refused as EditSession.CropRefused {
            XCTAssertEqual(refused.reason, EditWords.cropFromLightroom)
        }
        XCTAssertEqual(engine.commands, [], "never reached the engine")
        XCTAssertFalse(session.canUndo)
    }

    func testAPerformOfACropCommandWaitsForAnUnknownRefusalThenRuns() async throws {
        let engine = FakeDocumentEngine()
        let probe = RefusalProbe()
        probe.gate.arm()
        let session = try await open(engine, environment: withProbe(engine, probe))
        await probe.gate.reached()
        let running = Task { try await straighten(session, 5) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(engine.commands, [])
        probe.gate.open()
        let done = try await running.value
        XCTAssertTrue(done)
        XCTAssertEqual(engine.commands, ["crop.straighten"])
    }

    func testAnOtherCommandNeedsNoRefusal() async throws {
        let engine = FakeDocumentEngine()
        let probe = RefusalProbe()
        probe.gate.arm()
        let session = try await open(engine, environment: withProbe(engine, probe))
        _ = try await session.perform("develop.merge", params: "{}")
        XCTAssertEqual(engine.commands, ["develop.merge"], "only crop ids wait for the read")
        probe.gate.open()
    }

    func testKeepMineAndLoadTheirsReadTheRefusalAgainAndAnUnchangedSidecarIsNotReread() async throws {
        let engine = FakeDocumentEngine()
        let probe = RefusalProbe()
        let session = try await open(engine, environment: withProbe(engine, probe))
        _ = await session.settledCropRefusal()
        XCTAssertEqual(probe.calls, 1)
        _ = try await straighten(session, 3)
        XCTAssertEqual(probe.calls, 1, "commands and saves do not read again")
        try changeElsewhere(engine, exposure: 0.7)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        probe.answer = EditWords.cropFromLightroom
        await session.keepMine()
        _ = await session.settledCropRefusal()
        XCTAssertEqual(probe.calls, 2, "Keep mine reads it again")
        XCTAssertEqual(session.cropRefusal, EditWords.cropFromLightroom)
        probe.answer = nil
        try changeElsewhere(engine, exposure: 0.9)
        session.edit { $0.set(exposure, to: 1.1) }
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        await session.loadTheirs()
        _ = await session.settledCropRefusal()
        XCTAssertEqual(probe.calls, 3, "Load theirs reads it again")
        XCTAssertNil(session.cropRefusal)
        XCTAssertTrue(session.cropEditsAllowed)
    }
}

// MARK: Crop slice (a) step 2b: the crop drag driver always ends its gesture

extension EditDocumentSessionTests {
    private func driver(_ session: EditSession, idle: Duration = .seconds(600)) -> CropDragDriver {
        CropDragDriver(session: session, idle: idle, currentRect: { [0.1, 0.2, 0.9, 0.8] })
    }

    private func settle(_ driver: CropDragDriver) async { await driver.settled() }

    func testTheDragParametersCarryTheStartRectAndTheRatioOnlyWhenKept() throws {
        let text = CropDragDriver.params(("topLeft", CGPoint(x: 0.1, y: 0.2), [0.1, 0.2, 0.9, 0.8]), to: CGPoint(x: 0.3, y: 0.4), keepRatio: false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["handle"] as? String, "topLeft")
        XCTAssertEqual(object["from"] as? [Double], [0.1, 0.2])
        XCTAssertEqual(object["to"] as? [Double], [0.3, 0.4])
        XCTAssertEqual(object["start"] as? [Double], [0.1, 0.2, 0.9, 0.8])
        XCTAssertNil(object["keepRatio"])
        let kept = CropDragDriver.params(("move", .zero, [0, 0, 1, 1]), to: .zero, keepRatio: true)
        XCTAssertTrue(kept.contains(#""keepRatio":true"#))
    }

    func testMouseUpEndsTheGestureAsOneStep() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let drag = driver(session)
        drag.begin(handle: "move", at: CGPoint(x: 0.5, y: 0.5))
        XCTAssertTrue(session.commandGestureIsOpen)
        for x in stride(from: 1.0, through: 30.0, by: 1) { drag.move(to: CGPoint(x: x, y: 0.5)); await Task.yield() }
        drag.end()
        await settle(drag)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(drag.isDragging)
        XCTAssertEqual(angle(session), 30, "the newest position was sent before the end")
        XCTAssertEqual(session.saving, .pending, "the idle save is scheduled again by the end")
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo, "one drag, one step")
    }

    func testAGestureEndedWhilePerformIsInFlightWaitsForItAndSendsTheNewest() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        let drag = driver(session)
        command.arm()
        drag.begin(handle: "move", at: .zero)
        drag.move(to: CGPoint(x: 1, y: 0))
        await command.reached()
        drag.move(to: CGPoint(x: 2, y: 0))
        drag.move(to: CGPoint(x: 3, y: 0))
        drag.move(to: CGPoint(x: 4, y: 0))
        drag.end()
        XCTAssertTrue(session.commandGestureIsOpen, "not ended while the last perform sent has not returned")
        XCTAssertTrue(drag.isDragging)
        command.open()
        await settle(drag)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertEqual(engine.commands, ["crop.drag", "crop.drag"], "the first, then only the newest of the rest")
        XCTAssertEqual(angle(session), 4)
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo)
    }

    func testIdleEndsTheGestureAndASlowDragCarriesOnAsANewOne() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let drag = driver(session, idle: .milliseconds(40))
        drag.begin(handle: "right", at: .zero)
        drag.move(to: CGPoint(x: 2, y: 0))
        await drag.settled()
        XCTAssertTrue(session.commandGestureIsOpen)
        for _ in 0..<200 where drag.isDragging { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(drag.isDragging, "no event for the idle time: ended")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertEqual(angle(session), 2)
        XCTAssertEqual(session.saving, .pending, "the save is no longer blocked")

        drag.move(to: CGPoint(x: 5, y: 0))
        XCTAssertTrue(drag.isDragging, "the pointer is still down: a new gesture")
        drag.end()
        await drag.settled()
        XCTAssertEqual(angle(session), 5)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 2)
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo)
        drag.move(to: CGPoint(x: 9, y: 0))
        XCTAssertFalse(drag.isDragging, "after the mouse-up nothing carries on")
    }

    func testEscCancelsRestoresTheStateAndLeavesNoStep() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let opened = session.document
        let drag = driver(session)
        drag.begin(handle: "move", at: .zero)
        for x in 1...5 { drag.move(to: CGPoint(x: Double(x), y: 0)); await Task.yield() }
        await drag.settled()
        XCTAssertEqual(angle(session), 5)
        drag.cancel()
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.canUndo)
        XCTAssertEqual(session.saving, .saved)
        drag.move(to: CGPoint(x: 9, y: 0))
        XCTAssertFalse(drag.isDragging, "a cancelled drag sends nothing more")
    }

    func testEscWhilePerformIsInFlightDropsTheLateAnswer() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        let opened = session.document
        let drag = driver(session)
        command.arm()
        drag.begin(handle: "move", at: .zero)
        drag.move(to: CGPoint(x: 7, y: 0))
        await command.reached()
        drag.move(to: CGPoint(x: 8, y: 0))
        drag.cancel()
        command.open()
        await drag.settled()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(session.document, opened, "the answer that landed after Esc counts for nothing")
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertEqual(engine.commands, ["crop.drag"], "the newest position waiting was never sent")
    }

    func testARefusedDragEndsTheGestureInsteadOfLeavingItOpen() async throws {
        let engine = FakeDocumentEngine()
        let probe = RefusalProbe()
        probe.answer = EditWords.cropFromLightroom
        let session = try await open(engine, environment: withProbe(engine, probe))
        let drag = driver(session)
        drag.begin(handle: "move", at: .zero)
        drag.move(to: CGPoint(x: 1, y: 0))
        await drag.settled()
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(drag.isDragging)
        XCTAssertEqual(engine.commands, [])
        XCTAssertFalse(session.canUndo)
    }

    func testASecondMouseDownEndsTheFirstDrag() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        let drag = driver(session)
        drag.begin(handle: "move", at: .zero)
        drag.move(to: CGPoint(x: 3, y: 0))
        await drag.settled()
        drag.begin(handle: "left", at: .zero)
        drag.move(to: CGPoint(x: 6, y: 0))
        drag.end()
        await drag.settled()
        XCTAssertEqual(angle(session), 6)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 3, "the first kept its end as its own step")
    }
}

// MARK: Review round: a regrab while the last drag is still sending, and an unknown refusal fails closed

extension EditDocumentSessionTests {
    func testARegrabWhileTheFirstPerformIsInFlightKeepsTheFirstDragsLastPositionAndIsItsOwnStep() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        let pristine = session.document
        let drag = CropDragDriver(session: session, idle: .seconds(600), currentRect: { [0, 0, 1, 1] })
        command.arm()
        drag.begin(handle: "move", at: .zero)
        drag.move(to: CGPoint(x: 1, y: 0))
        await command.reached()
        drag.move(to: CGPoint(x: 2, y: 0))
        drag.end()
        drag.begin(handle: "left", at: .zero)
        drag.move(to: CGPoint(x: 4, y: 0))
        drag.move(to: CGPoint(x: 5, y: 0))
        drag.end()
        XCTAssertTrue(session.commandGestureIsOpen, "the first gesture is still open: it has not drained")
        command.open()
        await drag.settled()
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(drag.isDragging)
        XCTAssertEqual(engine.commands, ["crop.drag", "crop.drag", "crop.drag"], "1, the newest of the first drag (2), then the newest of the second (5)")
        XCTAssertEqual(angle(session), 5)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(angle(session), 2, "the first drag's last position, not an older one")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, pristine)
        XCTAssertFalse(session.canUndo)
    }

    func testEscWhileARegrabWaitsDropsTheWaitingDragAndTheFirstStillEnds() async throws {
        let engine = FakeDocumentEngine()
        let (command, document) = (Gate(), Gate())
        let session = try await open(engine, environment: gated(engine, command: command, document: document))
        let drag = CropDragDriver(session: session, idle: .seconds(600), currentRect: { [0, 0, 1, 1] })
        command.arm()
        drag.begin(handle: "move", at: .zero)
        drag.move(to: CGPoint(x: 1, y: 0))
        await command.reached()
        drag.move(to: CGPoint(x: 3, y: 0))
        drag.end()
        drag.begin(handle: "left", at: .zero)
        drag.move(to: CGPoint(x: 9, y: 0))
        drag.cancel()
        command.open()
        await drag.settled()
        XCTAssertFalse(drag.isDragging, "the waiting drag never started")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertEqual(angle(session), 3, "the first drag ended with its last position")
        XCTAssertEqual(engine.commands, ["crop.drag", "crop.drag"])
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo, "one step")
    }

    func testAnUnknownCropRefusalRefusesAndTheEngineIsNeverCalled() async throws {
        let engine = FakeDocumentEngine()
        let session = try await open(engine)
        _ = await session.settledCropRefusal()
        session.forgetCropRefusal()
        XCTAssertFalse(session.cropEditsAllowed)
        let reason = await session.settledCropRefusal()
        XCTAssertEqual(reason, EditWords.cropChecking, "no answer is a refusal, not an allowance")
        do {
            _ = try await straighten(session, 5)
            XCTFail("refused")
        } catch is EditSession.CropRefused {}
        XCTAssertEqual(engine.commands, [])
        XCTAssertFalse(session.canUndo)
    }
}
