//
//  DodgeBurnBrushTests.swift
//  LightTableTests
//
//  DB-b: the Dodge and Burn brushes' model from the caller's side, on a fake engine that records each command and
//  applies the mask commands as upstream does (an absent id makes a new mask with the next id, exposure clamped to
//  -4...4). The photo starts with LB1's Lens Blur Subject mask, which painting must never touch. Every file is in this
//  run's own temporary folder.
//

import LightTableKit
import XCTest

final class FakeMaskEngine: @unchecked Sendable {
    // @unchecked: the log is behind the lock.
    private let lock = NSLock()
    private var _sent: [DodgeBurnBrush.Command] = []
    var sent: [DodgeBurnBrush.Command] { lock.withLock { _sent } }
    var commands: [String] { sent.map(\.id) }
    func forget() { lock.withLock { _sent = [] } }
    /// Commands this engine refuses, as the real one refuses a bad id.
    var refused: Set<String> = []

    static let subject: [String: Any] = ["id": 1, "name": LensBlurSubject.maskName, "components": [] as [Any]]
    static let opened: [String: Any] = ["masks": [subject], "lens_blur": ["focus_mask": 1]]
    /// Other masks the photo already has.
    var others: [[String: Any]] = []

    private struct Refused: Error {}

    private func apply(_ command: EditSession.EngineCommand, to document: inout [String: Any]) throws {
        var masks = document["masks"] as? [[String: Any]] ?? []
        let p = (try? JSONSerialization.jsonObject(with: Data(command.params.utf8))) as? [String: Any] ?? [:]
        guard !refused.contains(command.id), let id = (p["id"] as? NSNumber)?.intValue else { throw Refused() }
        let index = masks.firstIndex { ($0["id"] as? NSNumber)?.intValue == id }
        switch command.id {
        case "mask.brushStroke":
            var stroke = p
            stroke["id"] = nil
            if let index {
                var components = masks[index]["components"] as? [[String: Any]] ?? []
                var shape = components.first?["shape"] as? [String: Any] ?? ["kind": "brush"]
                shape["strokes"] = (shape["strokes"] as? [Any] ?? []) + [stroke]
                components = [["shape": shape]] + components.dropFirst()
                masks[index]["components"] = components
            } else {
                let next = (masks.compactMap { ($0["id"] as? NSNumber)?.intValue }.max() ?? 0) + 1
                masks.append(["id": next, "name": "Mask \(next)", "components": [["shape": ["kind": "brush", "strokes": [stroke]]]]])
            }
        case "mask.adjust":
            guard let index, let ev = ((p["values"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue else { throw Refused() }
            masks[index]["adjust"] = ["exposure": min(max(ev, -4), 4)]
        case "mask.rename":
            guard let index else { throw Refused() }
            masks[index]["name"] = p["name"]
        case "mask.visible":
            guard let index else { throw Refused() }
            masks[index]["visible"] = p["visible"]
        case "mask.delete":
            guard let index else { throw Refused() }
            masks.remove(at: index)
        default: throw Refused()
        }
        document["masks"] = masks
    }

    var environment: EditSession.Environment {
        let start = EditState.canonical(Self.opened.merging(["masks": [Self.subject] + others]) { _, new in new })!
        return EditSession.Environment(settings: { _, edits in edits.document ?? start },
                                       base: { _ in [:] }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
                                       document: { _ in start },
                                       develop: { [self] _, edits, command in
            var document = (try? JSONSerialization.jsonObject(with: Data((edits.document ?? start).utf8))) as? [String: Any] ?? [:]
            if let command {
                lock.withLock { _sent.append(.init(id: command.id, params: command.params)) }
                try apply(command, to: &document)
            }
            return .init(document: EditState.canonical(document)!, controls: [:])
        })
    }
}

@MainActor
final class DodgeBurnBrushTests: XCTestCase {
    private var folder: URL!
    private let line = [CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.4, y: 0.7)]

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableDodgeBurnTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open(_ engine: FakeMaskEngine) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func masks(_ session: EditSession) throws -> [[String: Any]] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(session.document).utf8)) as? [String: Any])
        return object["masks"] as? [[String: Any]] ?? []
    }

    private func mask(_ name: String, _ session: EditSession) throws -> [String: Any]? {
        try masks(session).first { $0["name"] as? String == name }
    }

    private func exposure(_ mask: [String: Any]?) -> Double? { ((mask?["adjust"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue }

    private func strokes(_ mask: [String: Any]?) -> Int {
        (((mask?["components"] as? [[String: Any]])?.first?["shape"] as? [String: Any])?["strokes"] as? [Any])?.count ?? 0
    }

    private func params(_ command: DodgeBurnBrush.Command) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any])
    }

    private func paint(_ mode: DodgeBurnMode, _ session: EditSession, strength: Double = DodgeBurnBrush.defaultStrength) async throws -> Bool {
        try await session.paintDodgeBurn(mode, points: line, size: DodgeBurnBrush.defaultSize, feather: DodgeBurnBrush.defaultFeather,
                                         flow: DodgeBurnBrush.defaultFlow, strength: strength)
    }

    // MARK: Strokes

    func testTheFirstDodgeStrokeMakesTheDodgeMaskByExplicitIdAsOneUndoStep() async throws {
        let engine = FakeMaskEngine()
        let session = try await open(engine)
        let before = session.document
        let painted = try await paint(.dodge, session)
        XCTAssertTrue(painted)
        XCTAssertEqual(engine.commands, ["mask.brushStroke", "mask.adjust", "mask.rename"])
        for command in engine.sent { XCTAssertEqual(try params(command)["id"] as? Int, 2, "\(command.id) names the new mask") }
        let stroke = try params(engine.sent[0])
        XCTAssertEqual(stroke["points"] as? [[Double]], [[0.4, 0.3], [0.4, 0.7]])
        XCTAssertEqual(stroke["size"] as? Double, 0.03)
        XCTAssertEqual(stroke["feather"] as? Double, 50)
        XCTAssertEqual(stroke["flow"] as? Double, 100)

        let dodge = try mask("Dodge", session)
        XCTAssertEqual(exposure(dodge), 0.5, "Dodge brightens by the Strength")
        XCTAssertEqual(strokes(dodge), 1)
        XCTAssertEqual(try mask(LensBlurSubject.maskName, session) as NSDictionary?, FakeMaskEngine.subject as NSDictionary)
        XCTAssertFalse(session.commandGestureIsOpen)

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one undo takes the stroke, its exposure and its name")
        XCTAssertFalse(session.canUndo)
    }

    func testLaterStrokesShareTheModesMaskAndBurnHasItsOwn() async throws {
        let engine = FakeMaskEngine()
        let session = try await open(engine)
        _ = try await paint(.dodge, session)
        let once = session.document
        engine.forget()

        let again = try await paint(.dodge, session)
        XCTAssertTrue(again)
        XCTAssertEqual(engine.commands, ["mask.brushStroke"], "same mask, same Strength: the stroke alone")
        XCTAssertEqual(try params(engine.sent[0])["id"] as? Int, 2)
        XCTAssertEqual(strokes(try mask("Dodge", session)), 2)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, once, "one step back: only the second stroke goes")

        engine.forget()
        let burned = try await paint(.burn, session, strength: 1.5)
        XCTAssertTrue(burned)
        XCTAssertEqual(engine.commands, ["mask.brushStroke", "mask.adjust", "mask.rename"])
        XCTAssertEqual(try params(engine.sent[0])["id"] as? Int, 3)
        XCTAssertEqual(exposure(try mask("Burn", session)), -1.5, "Burn darkens")
        XCTAssertEqual(exposure(try mask("Dodge", session)), 0.5)
        XCTAssertEqual(try masks(session).count, 3)

        engine.forget()
        _ = try await paint(.dodge, session, strength: 1)
        XCTAssertEqual(engine.commands, ["mask.brushStroke", "mask.adjust"], "a new Strength sets the mask's exposure")
        XCTAssertEqual(exposure(try mask("Dodge", session)), 1)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(exposure(try mask("Dodge", session)), 0.5, "and goes back with the stroke")
    }

    func testStrengthIsHeldToItsRange() {
        XCTAssertEqual(DodgeBurnMode.dodge.exposure(5), 2)
        XCTAssertEqual(DodgeBurnMode.burn.exposure(5), -2)
        XCTAssertEqual(DodgeBurnMode.dodge.exposure(0), DodgeBurnBrush.strengthRange.lowerBound)
        XCTAssertEqual(DodgeBurnMode.burn.exposure(0.5), -0.5)
    }

    func testNoPointsPaintsNothing() async throws {
        let engine = FakeMaskEngine()
        let session = try await open(engine)
        let painted = try await session.paintDodgeBurn(.dodge, points: [], size: 0.03, feather: 50, flow: 100, strength: 0.5)
        XCTAssertFalse(painted)
        XCTAssertTrue(engine.commands.isEmpty)
    }

    func testARefusedFollowUpRollsTheWholeStrokeBack() async throws {
        let engine = FakeMaskEngine()
        engine.refused = ["mask.rename"]
        let session = try await open(engine)
        let before = session.document
        XCTAssertEqual(DodgeBurnBrush.nextMaskID(in: before), 2, "one past the highest, as the engine's next_mask_id")
        XCTAssertNil(DodgeBurnBrush.maskID(.dodge, in: before))
        do {
            _ = try await paint(.dodge, session)
            XCTFail("the rename was refused")
        } catch {}
        XCTAssertEqual(engine.commands, ["mask.brushStroke", "mask.adjust", "mask.rename"])
        XCTAssertEqual(session.document, before, "the stroke and exposure went back with it")
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    // MARK: Whose mask it is (masks step 2C)

    /// A preset's gradient that happens to be called "Dodge" is not the brush's: never painted into, adjusted or deleted.
    func testAGradientCalledDodgeIsLeftAlone() async throws {
        let gradient: [String: Any] = ["id": 5, "name": "Dodge", "visible": false, "adjust": ["exposure": 0.25],
                                       "components": [["shape": ["kind": "linear", "start": ["x": 0.5, "y": 0.1], "end": ["x": 0.5, "y": 0.6]]]]]
        let mixed: [String: Any] = ["id": 6, "name": "Burn", "components": [["shape": ["kind": "brush"]], ["shape": ["kind": "radial"]]]]
        let engine = FakeMaskEngine()
        engine.others = [gradient, mixed]
        let session = try await open(engine)
        XCTAssertFalse(DodgeBurnBrush.hasMasks(session.document), "nothing for Reset")
        let nothing = try await session.resetDodgeBurn()
        XCTAssertFalse(nothing)
        for mode in DodgeBurnMode.allCases {
            let painted = try await paint(mode, session, strength: 1)
            XCTAssertTrue(painted)
        }
        XCTAssertEqual(try engine.sent.map { try params($0)["id"] as? Int }, [7, 7, 7, 8, 8, 8], "masks of their own")
        func unharmed() throws { XCTAssertEqual(try masks(session)[1...2].map { $0 as NSDictionary }, [gradient, mixed].map { $0 as NSDictionary }) }
        try unharmed()
        engine.forget()
        let again = try await paint(.dodge, session, strength: 1)
        XCTAssertTrue(again)
        XCTAssertEqual(try engine.sent.map { try params($0)["id"] as? Int }, [7], "and found again")
        let reset = try await session.resetDodgeBurn()
        XCTAssertTrue(reset)
        XCTAssertEqual(try masks(session).count, 3)
        try unharmed()
    }

    /// The same for Lens Blur's own mask.
    func testAGradientCalledLensBlurSubjectIsNotLensBlurs() throws {
        let gradient: [String: Any] = ["id": 5, "name": LensBlurSubject.maskName, "components": [["shape": ["kind": "radial"]]]]
        let document = try XCTUnwrap(EditState.canonical(["masks": [gradient]]))
        XCTAssertNil(LensBlurFocalRange.storedSubject(document))
        let merge = try XCTUnwrap(LensBlurSubject.mergeParams(document: document, seg: ["side": 1, "data": ""]))
        let settings = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(merge.utf8)) as? [String: Any])?["settings"] as? [String: Any])
        let masks = try XCTUnwrap(settings["masks"] as? [[String: Any]])
        XCTAssertEqual(masks.count, 2)
        XCTAssertEqual(masks[0] as NSDictionary, gradient as NSDictionary)
        XCTAssertEqual((settings["lens_blur"] as? [String: Any])?["focus_mask"] as? Int, 6)
        let auto = try XCTUnwrap(LensBlurBrush.shapeParams(.auto, document: document))
        XCTAssertTrue(auto.contains(#""focus_mask":null"#), auto)
    }

    /// A stroke on a hidden Dodge shows it, in the stroke's own undo step.
    func testAStrokeOnAHiddenMaskShowsIt() async throws {
        let engine = FakeMaskEngine()
        engine.others = [["id": 5, "name": "Dodge", "visible": false, "adjust": ["exposure": 0.5], "components": [["shape": ["kind": "brush", "strokes": []]]]]]
        let session = try await open(engine)
        let before = session.document
        let painted = try await paint(.dodge, session)
        XCTAssertTrue(painted)
        XCTAssertEqual(engine.commands, ["mask.brushStroke", "mask.visible"])
        XCTAssertEqual(try mask("Dodge", session)?["visible"] as? Bool, true)
        XCTAssertEqual(strokes(try mask("Dodge", session)), 1)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one step: hidden again, without the stroke")
        XCTAssertFalse(session.canUndo)
    }

    // MARK: Reset

    func testResetDeletesBothMasksOnlyAsOneStep() async throws {
        let engine = FakeMaskEngine()
        let session = try await open(engine)
        let nothing = try await session.resetDodgeBurn()
        XCTAssertFalse(nothing, "nothing to reset")
        _ = try await paint(.dodge, session)
        _ = try await paint(.burn, session)
        let painted = session.document
        engine.forget()

        let reset = try await session.resetDodgeBurn()
        XCTAssertTrue(reset)
        XCTAssertEqual(engine.commands, ["mask.delete", "mask.delete"])
        XCTAssertEqual(try engine.sent.map { try params($0)["id"] as? Int }, [2, 3])
        XCTAssertEqual(try masks(session).map { $0["name"] as? String }, [LensBlurSubject.maskName], "the subject mask stays")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, painted, "one step back: both masks return")
    }

    // MARK: The tool

    func testTheToolChoosesOneModeAtATimeAndEscPutsItDown() {
        let tool = DodgeBurnBrushTool()
        XCTAssertEqual([tool.size, tool.feather, tool.flow, tool.strength], [0.03, 50, 100, 0.5])
        tool.choose(.dodge)
        XCTAssertEqual(tool.mode, .dodge)
        tool.choose(.burn)
        XCTAssertEqual(tool.mode, .burn)
        tool.begin(at: CGPoint(x: 0.5, y: 0.5), picture: CGSize(width: 3, height: 2))
        XCTAssertNotNil(tool.stroke)
        XCTAssertTrue(tool.escape(), "Esc drops the stroke first")
        XCTAssertEqual(tool.mode, .burn)
        XCTAssertTrue(tool.escape(), "then puts the brush down")
        XCTAssertFalse(tool.isPainting)
        XCTAssertFalse(tool.escape())
        tool.press(.larger)
        XCTAssertEqual(tool.size, 0.03 * BrushKey.sizeFactor, accuracy: 1e-12)
        tool.press(.harder)
        XCTAssertEqual(tool.feather, 40)
    }

    func testAStrokeFromTheToolIsSentAndANoticeFollowsAFailure() async throws {
        let engine = FakeMaskEngine()
        let session = try await open(engine)
        let tool = DodgeBurnBrushTool()
        tool.choose(.burn)
        tool.begin(at: CGPoint(x: 0.2, y: 0.2), picture: CGSize(width: 3, height: 2))
        tool.extend(to: CGPoint(x: 0.6, y: 0.2))
        let painted = await tool.finish(in: session)
        XCTAssertTrue(painted)
        XCTAssertNil(tool.notice)
        XCTAssertNil(tool.stroke)
        XCTAssertEqual(exposure(try mask("Burn", session)), -0.5)

        engine.refused = ["mask.brushStroke"]
        tool.begin(at: CGPoint(x: 0.2, y: 0.4), picture: CGSize(width: 3, height: 2))
        let refused = await tool.finish(in: session)
        XCTAssertFalse(refused)
        XCTAssertEqual(tool.notice, DodgeBurnWords.couldNot)
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for words in DodgeBurnWords.all { XCTAssertFalse(words.contains("\u{2014}"), words) }
    }
}
