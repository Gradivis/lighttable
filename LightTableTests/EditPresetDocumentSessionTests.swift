//
//  EditPresetDocumentSessionTests.swift
//  LightTableTests
//
//  Slice 4b review fixes: a preset's answer carries the engine's settings document. The session adopts it only where it
//  holds a document (never after a fail-closed open), sends the start document with every preset ask (a save landing
//  first cannot make a preset stack on itself), and keeps one undo step per preset or Amount gesture. The engine is a
//  fake whose document is an exposure and a treatment; every file is in this run's own temporary folder.
//

import LightTableKit
import XCTest

private final class FakePresetEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _disk = FakePresetEngine.text(-0.3)
    private var _asks: [EditSession.EngineEdits] = []
    private var _saves: [EditSession.EngineEdits] = []
    private var _held = false
    var documentThrows = false

    var disk: String { get { lock.withLock { _disk } } set { lock.withLock { _disk = newValue } } }
    var asks: [EditSession.EngineEdits] { lock.withLock { _asks } }
    var saves: [EditSession.EngineEdits] { lock.withLock { _saves } }
    var held: Bool { get { lock.withLock { _held } } set { lock.withLock { _held = newValue } } }

    static func text(_ exposure: Double, treatment: String? = nil) -> String {
        var object: [String: Any] = ["light": ["exposure": exposure], "profile": ["id": "lc.color"]]
        if let treatment { object["treatment"] = treatment }
        return EditState.canonical(object)!
    }

    static func exposure(_ text: String) -> Double {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary
        return (object?.value(forKeyPath: "light.exposure") as? Double) ?? 0
    }

    var environment: EditSession.Environment {
        var environment = EditSession.Environment(settings: { [self] _, edits in
            lock.withLock { _saves.append(edits) }
            return Self.text(edits.overrides["light.exposure"] ?? Self.exposure(edits.document ?? disk))
        }, base: { [self] _ in ["light.exposure": Self.exposure(disk)] }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
        document: { [self] _ in
            if documentThrows { throw RenderEngineError.other("unreadable") }
            return disk
        })
        // EditPreset "a" adds 0.5 and "b" adds 0.2 (each scaled by the Amount) to the exposure it is asked over.
        environment.preset = { [self] _, edits, _, id, amount in
            lock.withLock { _asks.append(edits) }
            while held { try? await Task.sleep(for: .milliseconds(5)) }
            let over = edits.overrides["light.exposure"] ?? Self.exposure(edits.document ?? disk)
            let result = over + (id == "b" ? 0.2 : 0.5) * Double(amount) / 100
            return .init(document: Self.text(result, treatment: "bw"), controls: ["light.exposure": result])
        }
        return environment
    }
}

@MainActor
final class EditPresetDocumentSessionTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private func preset(_ id: String) -> EditPreset { EditPreset(id: id, name: id, group: "Test", file: URL(fileURLWithPath: "/presets/\(id).lcpreset")) }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetDocTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }

    private func open(_ engine: FakePresetEngine) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func exposure(_ session: EditSession) -> Double { FakePresetEngine.exposure(session.document ?? "") }

    func testAFailClosedOpenNeverAdoptsOrWritesAPresetsDocument() async throws {
        let engine = FakePresetEngine()
        engine.documentThrows = true
        let session = try await open(engine)
        XCTAssertNil(session.document)
        let changed = try await session.applyPreset(preset("a"), amount: 100)
        XCTAssertTrue(changed, "the control values the preset moved are taken")
        XCTAssertNil(session.document, "no document where none was read")
        XCTAssertEqual(session.edits.value(catalogue["light.exposure"]!), 0.2, accuracy: 1e-9)
        session.endGesture()
        await session.save()
        XCTAssertTrue(engine.saves.allSatisfy { $0.document == nil }, "no document is ever sent")
        XCTAssertFalse(try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings).contains("treatment"), "the preset's document is not written")
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.edits.isEmpty)
        XCTAssertNil(session.document)
    }

    func testAPresetAskSendsTheStartDocumentSoASaveLandingFirstCannotStack() async throws {
        let engine = FakePresetEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        try await session.applyPreset(preset("a"), amount: 100)
        XCTAssertEqual(exposure(session), 0.2, accuracy: 1e-9)
        // The idle save lands before the next ask reads the sidecar: what is on disk already holds the preset.
        engine.disk = try XCTUnwrap(session.document)
        try await session.applyPreset(preset("a"), amount: 50)
        XCTAssertEqual(engine.asks.last?.document, opened, "the document before the preset is sent, not re-read")
        XCTAssertEqual(exposure(session), -0.05, accuracy: 1e-9, "-0.3 + 0.25: not stacked on its own saved result")
        session.endGesture()
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened, "the whole drag is one undo step")
        XCTAssertFalse(session.undo())
    }

    func testASliderEditBetweenAPresetAndTheNextAskIsTheNewStart() async throws {
        let engine = FakePresetEngine()
        let session = try await open(engine)
        try await session.applyPreset(preset("a"), amount: 100)
        session.endGesture()
        let applied = try XCTUnwrap(session.document)
        XCTAssertTrue(session.edit { $0.set(self.catalogue["light.contrast"]!, to: 10) })
        try await session.applyPreset(preset("a"), amount: 50)
        XCTAssertEqual(engine.asks.last?.document, applied, "it starts from the edits as they are now")
        XCTAssertEqual(engine.asks.last?.overrides["light.contrast"], 10, "the slider edit goes with it")
    }

    func testTwoPresetsInARowAreTwoUndoStepsAndTheSecondStartsFromTheFirstsStart() async throws {
        let engine = FakePresetEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        try await session.applyPreset(preset("a"), amount: 100)
        session.endGesture()
        let first = try XCTUnwrap(session.document)
        try await session.applyPreset(preset("b"), amount: 100)
        session.endGesture()
        XCTAssertEqual(engine.asks.last?.document, opened, "the first is replaced, not stacked on")
        XCTAssertEqual(exposure(session), -0.1, accuracy: 1e-9)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, first)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.undo())
    }

    func testALateAnswerWithADocumentIsDropped() async throws {
        let engine = FakePresetEngine()
        let session = try await open(engine)
        let opened = try XCTUnwrap(session.document)
        engine.held = true
        let late = Task { try await session.applyPreset(self.preset("a"), amount: 100) }
        while engine.asks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(session.edit { $0.set(self.catalogue["light.contrast"]!, to: 10) })
        engine.held = false
        let changed = try await late.value
        XCTAssertFalse(changed)
        XCTAssertEqual(session.document, opened, "the preset's document did not land")
        XCTAssertEqual(session.edits.value(catalogue["light.contrast"]!), 10)
    }

    func testPreviewArgumentsLeaveTheSessionUntouched() async throws {
        let engine = FakePresetEngine()
        let session = try await open(engine)
        let (document, revision, edits) = (session.document, session.revision, session.edits)
        let made = try await session.presetPreviewArguments(preset("a"), amount: 100)
        let arguments = try XCTUnwrap(made)
        XCTAssertTrue(arguments.contains(EditSession.documentFlag), "the preset's document is what the preview draws")
        XCTAssertEqual(session.document, document)
        XCTAssertEqual(session.revision, revision)
        XCTAssertEqual(session.edits, edits)
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.saving, .saved)
    }
}
