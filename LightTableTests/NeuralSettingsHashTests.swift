//
//  NeuralSettingsHashTests.swift
//  LightTableTests
//
//  Neural slice 3a: the hash a neural stroke keeps of the edits it was filled over. Crop, straighten and aspect never
//  change it; the develop edits, the profile, a heal spot, a flip, the orientation, the engine version and the strokes
//  under it do; key order does not; undoing a develop change makes the stroke fresh again.
//

import LightTableKit
import XCTest

final class NeuralSettingsHashTests: XCTestCase {
    private func document(rect: [Double] = [0, 0, 1, 1], angle: Double = 0, aspect: Any = NSNull(), flipH: Bool = false,
                          orientation: String = "Normal", exposure: Double = -0.3, spots: [Any] = []) -> String {
        let geometry: [String: Any] = ["rect": ["x0": rect[0], "y0": rect[1], "x1": rect[2], "y1": rect[3]], "angle": angle]
        let crop: [String: Any] = ["geometry": geometry, "aspect": aspect, "flip_h": flipH, "flip_v": false]
        return EditState.canonical(["crop": crop, "orientation": orientation, "light": ["exposure": exposure],
                                    "profile": ["id": "lc.color"], "spots": spots])!
    }

    private func hash(_ document: String?, controls: EditSettings = EditSettings(), engine: String = "0.21.1", under: [String] = []) -> String {
        NeuralSettingsHash.hash(of: EditState(document: document, controls: controls), engineVersion: engine, under: under)
    }

    func testItIsSHA256Hex() {
        let value = hash(document())
        XCTAssertEqual(value.count, 64)
        XCTAssertTrue(value.allSatisfy { "0123456789abcdef".contains($0) })
    }

    func testCropStraightenAndAspectLeaveItUnchanged() {
        let start = hash(document())
        XCTAssertEqual(hash(document(rect: [0.1, 0.2, 0.8, 0.9])), start, "crop")
        XCTAssertEqual(hash(document(angle: 4.5)), start, "straighten")
        XCTAssertEqual(hash(document(aspect: [16, 9])), start, "aspect")
        XCTAssertEqual(hash(document(), controls: EditSettings(overrides: ["crop.angle": 3])), start, "the straighten slider")
    }

    func testAnUncroppedDocumentWithNoCropObjectHashesTheSame() {
        let none = EditState.canonical(["orientation": "Normal", "light": ["exposure": -0.3], "profile": ["id": "lc.color"], "spots": [Any]()])!
        XCTAssertEqual(hash(none), hash(document()))
    }

    func testTheDevelopEditsChangeIt() {
        let start = hash(document())
        XCTAssertNotEqual(hash(document(exposure: 1)), start, "exposure in the document")
        XCTAssertNotEqual(hash(document(), controls: EditSettings(overrides: ["light.exposure": 1])), start, "an exposure slider")
        XCTAssertNotEqual(hash(document(), controls: EditSettings(profileEdit: "lc.mono")), start, "the profile")
        XCTAssertNotEqual(hash(document(spots: [["mode": "heal", "points": [[0.5, 0.5]]] as [String: Any]])), start, "a heal spot")
        XCTAssertNotEqual(hash(document(flipH: true)), start, "a flip")
        XCTAssertNotEqual(hash(document(orientation: "Rotate90")), start, "the orientation")
        XCTAssertNotEqual(hash(document(), engine: "0.21.2"), start, "the engine version")
        XCTAssertNotEqual(hash(document(), under: ["a"]), start, "the strokes under it")
        XCTAssertEqual(hash(document(), under: ["a", "b"]), hash(document(), under: ["b", "a"]), "under is a set")
    }

    func testKeyOrderDoesNotMatter() {
        let one = #"{"light":{"exposure":1,"contrast":5},"profile":{"id":"lc.color"},"crop":{"flip_h":true}}"#
        let two = #"{"crop":{"flip_h":true},"profile":{"id":"lc.color"},"light":{"contrast":5,"exposure":1}}"#
        XCTAssertEqual(hash(one), hash(two))
    }

    func testUndoingTheDevelopChangeMakesTheStrokeFreshAgain() {
        var history = UndoHistory(EditState(document: document()))
        let filled = NeuralSettingsHash.hash(of: history.current, engineVersion: "0.21.1")
        let stroke = NeuralStroke(points: [[0.5, 0.5]], size: 30, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                                  basis: .init(w: 600, h: 400), rect: [0, 0, 60, 40], settingsHash: filled, created: "2026-11-28T10:00:00Z")
        history.apply { $0.neural.append(stroke) }
        XCTAssertFalse(stroke.isStale(against: NeuralSettingsHash.hash(of: history.current, engineVersion: "0.21.1")), "the strokes are not in it")
        history.apply { $0.document = self.document(exposure: 1) }
        XCTAssertTrue(stroke.isStale(against: NeuralSettingsHash.hash(of: history.current, engineVersion: "0.21.1")))
        history.undo()
        XCTAssertFalse(stroke.isStale(against: NeuralSettingsHash.hash(of: history.current, engineVersion: "0.21.1")))
    }

    func testTheSidecarTextRoundTripsAndRejectsWhatItCannotWrite() {
        let stroke = NeuralStroke(id: "x", points: [[0.1, 0.2]], size: 30, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                                  basis: .init(w: 600, h: 400), rect: [0, 0, 60, 40], settingsHash: "h", under: ["w"], created: "2026-11-28T10:00:00Z")
        let text = NeuralStrokesFile.encode([stroke])
        XCTAssertTrue(text.hasSuffix(#""v":1}"#), text)
        XCTAssertEqual(NeuralStrokesFile.read(text), .strokes([stroke]))
        XCTAssertEqual(NeuralStrokesFile.read(NeuralStrokesFile.encode([])), .strokes([]))
        XCTAssertEqual(NeuralStrokesFile.read(nil), .strokes([]))
        XCTAssertEqual(NeuralStrokesFile.read("not json"), .corrupt)
        XCTAssertEqual(NeuralStrokesFile.read(#"{"v":2,"strokes":[{"odd":1}]}"#), .newer(2, []))
        XCTAssertNil(NeuralStrokesFile.Reading.strokes([]).writeRefusal)
        XCTAssertNotNil(NeuralStrokesFile.Reading.corrupt.writeRefusal)
    }
}
