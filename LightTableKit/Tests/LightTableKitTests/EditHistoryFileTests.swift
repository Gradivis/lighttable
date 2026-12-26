//
//  EditHistoryFileTests.swift
//  LightTableKitTests
//
//  HIST2a, from the caller: a saved history reads back as it was written, keeps every key a
//  newer LightTable added at every level, is never written over when it is newer or unreadable, keeps the Original and
//  the current step when capped, and stays small for a heavy edit (LZMA). Every file is in this run's own folder.
//

import Foundation
@testable import LightTableKit
import XCTest

private struct NotRead: Error {}

final class EditHistoryFileTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "EditHistoryFile/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var url: URL { folder.appending(path: "abc~main.lthistory") }

    private func stroke(_ id: String, points: Int = 3) -> NeuralStroke {
        NeuralStroke(id: id, points: (0..<points).map { [Double($0) / 1000, 0.5] }, size: 0.02, feather: 0.5,
                     model: .init(id: "lama", version: "1", adapter: "coreml"), basis: .init(w: 6000, h: 4000),
                     rect: [10, 20, 30, 40], settingsHash: "abc", under: [], created: "2026-12-03T10:00:00Z")
    }

    private func file(steps: Int = 3) -> EditHistoryFile {
        var list = [EditHistoryFile.Step(id: "s0", kind: .original, label: "Original", at: "2026-12-03T10:00:00Z",
                                         state: EditState(document: #"{"profile":{"id":"lc.color"}}"#,
                                                          controls: EditSettings(base: ["light.contrast": 22], baseProfile: "lc.color")))]
        for index in 1..<steps {
            list.append(EditHistoryFile.Step(id: "s\(index)", kind: .edit, label: "Exposure", at: "2026-12-03T10:0\(index):00Z",
                                             state: EditState(document: #"{"profile":{"id":"lc.color"}}"#,
                                                              controls: EditSettings(base: ["light.contrast": 22], overrides: ["light.exposure": Double(index) / 10],
                                                                                     baseProfile: "lc.color", profileEdit: "lc.vivid"),
                                                              neural: [stroke("n\(index)")], superDenoise: SuperDenoiseSettings(on: true, amount: 40))))
        }
        return EditHistoryFile(image: .init(key: "abc", paths: ["2026-11-21/5DM03933.CR2"]),
                               sidecar: .init(sha256: "whole", lightTable: "own"), current: steps - 1, steps: list)
    }

    private func history(_ reading: EditHistoryFile.Reading, file: StaticString = #filePath, line: UInt = #line) throws -> EditHistoryFile {
        guard case let .history(read) = reading else { XCTFail("not read: \(reading)", file: file, line: line); throw NotRead() }
        return read
    }

    // MARK: Round trip

    func testWrittenThenReadGivesTheSameSteps() throws {
        let written = file()
        try EditHistoryFile.write(written, to: url)
        let read = try history(EditHistoryFile.read(at: url))
        XCTAssertEqual(read.steps, written.steps)
        XCTAssertEqual(read.current, 2)
        XCTAssertEqual(read.image, written.image)
        XCTAssertEqual(read.sidecar, written.sidecar)
        XCTAssertEqual(read.versionID, "main")
        XCTAssertNotEqual(try Data(contentsOf: url).first, UInt8(ascii: "{"), "compressed on disk, not plain JSON")
    }

    func testUnknownKeysAreKeptAtEveryLevel() throws {
        // A newer LightTable's file: a key of its own at the top, in image, sidecar, a step, its controls, its Neural
        // Denoise, a neural stroke and the stroke's model and basis.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: file().json()) as? [String: Any])
        object["zzTop"] = 1
        object["image"] = (object["image"] as! [String: Any]).merging(["zzImage": "i"]) { $1 }
        object["sidecar"] = (object["sidecar"] as! [String: Any]).merging(["zzSidecar": true]) { $1 }
        var steps = object["steps"] as! [[String: Any]]
        steps[1]["zzStep"] = ["deep": 1]
        steps[1]["controls"] = (steps[1]["controls"] as! [String: Any]).merging(["zzControls": 2]) { $1 }
        steps[1]["superDenoise"] = (steps[1]["superDenoise"] as! [String: Any]).merging(["zzDenoise": 3]) { $1 }
        var strokes = steps[1]["neural"] as! [[String: Any]]
        strokes[0]["zzStroke"] = "s"
        strokes[0]["model"] = (strokes[0]["model"] as! [String: Any]).merging(["zzModel": 4]) { $1 }
        strokes[0]["basis"] = (strokes[0]["basis"] as! [String: Any]).merging(["zzBasis": 5]) { $1 }
        steps[1]["neural"] = strokes
        object["steps"] = steps
        try JSONSerialization.data(withJSONObject: object).write(to: url)

        // This build reads it, adds a step and drops none of its keys.
        var read = try history(EditHistoryFile.read(at: url))
        read.steps.append(EditHistoryFile.Step(id: "s3", kind: .reset, label: "Reset to Original", at: "2026-12-03T11:00:00Z", state: read.steps[0].state))
        read.current = 3
        read.sidecar = .init(sha256: nil, lightTable: "new")
        try EditHistoryFile.write(read, to: url)

        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: (try Data(contentsOf: url) as NSData).decompressed(using: .lzma) as Data) as? [String: Any])
        XCTAssertEqual(back["zzTop"] as? Int, 1)
        XCTAssertEqual((back["image"] as? [String: Any])?["zzImage"] as? String, "i")
        XCTAssertEqual((back["sidecar"] as? [String: Any])?["zzSidecar"] as? Bool, true)
        XCTAssertEqual((back["sidecar"] as? [String: Any])?["lightTable"] as? String, "new")
        let step = try XCTUnwrap((back["steps"] as? [[String: Any]])?.first { $0["id"] as? String == "s1" })
        XCTAssertEqual((step["zzStep"] as? [String: Any])?["deep"] as? Int, 1)
        XCTAssertEqual((step["controls"] as? [String: Any])?["zzControls"] as? Int, 2)
        XCTAssertEqual((step["superDenoise"] as? [String: Any])?["zzDenoise"] as? Int, 3)
        let stroke = try XCTUnwrap((step["neural"] as? [[String: Any]])?.first)
        XCTAssertEqual(stroke["zzStroke"] as? String, "s")
        XCTAssertEqual((stroke["model"] as? [String: Any])?["zzModel"] as? Int, 4)
        XCTAssertEqual((stroke["basis"] as? [String: Any])?["zzBasis"] as? Int, 5)
        XCTAssertEqual((back["steps"] as? [[String: Any]])?.count, 4)
        XCTAssertEqual(try history(EditHistoryFile.read(at: url)).steps.last?.kind, "reset")
    }

    func testAKnownKeyNowNilIsNotCarriedFromTheOldFile() throws {
        try EditHistoryFile.write(file(), to: url)
        var read = try history(EditHistoryFile.read(at: url))
        read.steps[1].state.controls = EditSettings(base: ["light.contrast": 22], baseProfile: "lc.color")
        try EditHistoryFile.write(read, to: url)
        XCTAssertNil(try history(EditHistoryFile.read(at: url)).steps[1].state.controls.profileEdit, "the pick taken off stays off")
    }

    // MARK: Newer, unreadable, empty

    func testANewerOrUnknownVersionIsReadAsNewerAndNeverWrittenOver() throws {
        for version in ["2", "1.5", "\"one\"", "true"] {
            let text = #"{"version":\#(version),"image":{"key":"abc","paths":[]},"sidecar":{"lightTable":"x"},"current":0,"steps":[]}"#
            try Data(text.utf8).write(to: url)
            XCTAssertEqual(EditHistoryFile.read(at: url), .newer, version)
            XCTAssertThrowsError(try EditHistoryFile.write(file(), to: url), version) { XCTAssertEqual($0 as? EditHistoryFile.Refusal, .newer) }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text, "\(version): left as it is")
        }
    }

    func testAnUnreadableFileIsNeverWrittenOver() throws {
        for text in ["not json at all", "[1,2,3]", #"{"version":1,"steps":"nope"}"#, #"{"version":0}"#] {
            try Data(text.utf8).write(to: url)
            XCTAssertEqual(EditHistoryFile.read(at: url), .unreadable, text)
            XCTAssertThrowsError(try EditHistoryFile.write(file(), to: url), text) { XCTAssertEqual($0 as? EditHistoryFile.Refusal, .unreadable) }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text, "\(text): left as it is")
        }
    }

    func testAnEmptyOrMissingFileIsMissingAndWrittenAsNew() throws {
        XCTAssertEqual(EditHistoryFile.read(at: url), .missing)
        try Data(" \n".utf8).write(to: url)
        XCTAssertEqual(EditHistoryFile.read(at: url), .missing)
        try EditHistoryFile.write(file(), to: url)
        XCTAssertEqual(try history(EditHistoryFile.read(at: url)).steps.count, 3)
    }

    func testAFileWithNoVersionIsCopiedOnceBeforeItsFirstVersionedWrite() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: file().json()) as? [String: Any])
        object["version"] = nil
        let original = try JSONSerialization.data(withJSONObject: object)
        try original.write(to: url)
        XCTAssertFalse(try history(EditHistoryFile.read(at: url)).hadVersion)
        try EditHistoryFile.write(file(), to: url)
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("v1.bak")), original)
        XCTAssertTrue(try history(EditHistoryFile.read(at: url)).hadVersion)
    }

    // MARK: Cap

    func testTheCapKeepsTheOriginalAndTheNewestSteps() {
        guard let full = UndoHistory(steps: Array(0..<150), current: 149) else { return XCTFail() }
        let trimmed = full.trimmed(keeping: 100)
        XCTAssertEqual(trimmed.steps.count, 101)
        XCTAssertEqual(trimmed.steps.first, 0, "the Original is never trimmed")
        XCTAssertEqual(Array(trimmed.steps.dropFirst()), Array(50..<150))
        XCTAssertEqual(trimmed.current, 149)
    }

    func testTheCapKeepsTheCurrentStepWhenItIsOlderThanTheNewest() {
        // 120 steps undone: the current step and the ones redo brings next are kept, the newest redo steps go.
        guard let full = UndoHistory(steps: Array(0..<150), current: 10) else { return XCTFail() }
        let trimmed = full.trimmed(keeping: 100)
        XCTAssertEqual(trimmed.steps.count, 101)
        XCTAssertEqual(trimmed.steps.first, 0)
        XCTAssertEqual(trimmed.current, 10)
        XCTAssertEqual(trimmed.steps[1], 10)
        XCTAssertEqual(trimmed.steps.last, 109)
        var undone = trimmed
        XCTAssertTrue(undone.undo())
        XCTAssertEqual(undone.current, 0, "one undo from the current step goes to the Original")
        guard let atOriginal = UndoHistory(steps: Array(0..<150), current: 0) else { return XCTFail() }
        XCTAssertEqual(atOriginal.trimmed(keeping: 100).current, 0)
        XCTAssertEqual(atOriginal.trimmed(keeping: 100).steps.last, 149)
    }

    func testAHistoryReadBackUndoesAndRedoesAsBefore() {
        guard var history = UndoHistory(steps: ["a", "b", "c", "d"], current: 2) else { return XCTFail() }
        XCTAssertEqual(history.current, "c")
        XCTAssertEqual(history.steps, ["a", "b", "c", "d"])
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current, "d")
        XCTAssertTrue(history.jump(to: 0))
        XCTAssertEqual(history.current, "a")
        XCTAssertNil(UndoHistory<String>(steps: [], current: 0))
    }

    func testAmendFoldsIntoTheStepJustMade() {
        var history = UndoHistory("a")
        history.apply(gesture: "drag") { $0 = "b" }
        XCTAssertTrue(history.amend { $0 += "+" })
        XCTAssertEqual(history.steps, ["a", "b+"])
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, "a", "one undo takes both back")
        var fresh = UndoHistory("x")
        XCTAssertTrue(fresh.amend { $0 = "y" })
        XCTAssertEqual(fresh.steps, ["x", "y"], "nothing to fold into: a step of its own")
    }

    // MARK: Size

    /// The heavy synthetic edit of the plan (s.2): 40 controls, 25 heals, three 400-point brush masks and three neural
    /// strokes, about 51 KB a step; 100 one-slider steps after the Original stay under 50 KB on disk.
    func testAHeavyHundredStepHistoryIsSmall() throws {
        var document: [String: Any] = ["profile": ["id": "lc.color"], "process": 7]
        var light: [String: Any] = [:]
        for index in 0..<40 { light["control\(index)"] = Double(index) * 1.37 }
        document["light"] = light
        var spots: [[String: Any]] = []
        for index in 0..<25 {
            let shift = Double(index) / 100
            let points: [[Double]] = [[0.1 + shift, 0.2], [0.3, 0.4 + shift]]
            spots.append(["mode": "heal", "points": points, "radius": 0.013, "feather": 0.5, "source": [0.6, 0.7], "opacity": 1])
        }
        document["spots"] = spots
        var masks: [[String: Any]] = []
        for mask in 0..<3 {
            var points: [[Double]] = []
            for point in 0..<400 {
                let x = Double(point) / 400 + Double(mask) / 1000
                let y = sin(Double(point) / 20) * 0.3 + 0.5
                points.append([x, y, 0.8])
            }
            let stroke: [String: Any] = ["points": points, "size": 0.04, "flow": 0.7, "density": 1]
            let settings: [String: Any] = ["exposure": 0.3 * Double(mask), "contrast": 10]
            masks.append(["kind": "brush", "id": "mask-\(mask)", "strokes": [stroke], "settings": settings])
        }
        document["masks"] = masks
        let base = try XCTUnwrap(EditState.canonical(document))
        let strokes = (0..<3).map { stroke("stroke-\($0)", points: 120) }
        let catalogue = (0..<40).map { "light.control\($0)" }
        var steps = [EditHistoryFile.Step(kind: .original, label: "Original", at: "2026-12-03T10:00:00Z",
                                          state: EditState(document: #"{"profile":{"id":"lc.color"}}"#))]
        for index in 0..<100 {
            var values: [String: Double] = [:]
            for (n, id) in catalogue.enumerated() { values[id] = Double(n) * 1.37 }
            values[catalogue[index % 40]] = Double(index) / 7
            steps.append(EditHistoryFile.Step(kind: .edit, label: "Exposure", at: "2026-12-03T10:00:00Z",
                                              state: EditState(document: base, controls: EditSettings(base: values, baseProfile: "lc.color"),
                                                               neural: strokes, superDenoise: SuperDenoiseSettings(on: index % 2 == 0))))
        }
        let heavy = EditHistoryFile(image: .init(key: "abc", paths: ["a.CR2"]), sidecar: .init(sha256: "x", lightTable: "y"), current: 100,
                                    steps: steps)
        try EditHistoryFile.write(heavy, to: url)
        let size = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.size] as? Int)
        let raw = heavy.json().count
        print("HIST2 heavy synthetic history: \(steps.count) steps, \(raw) bytes of JSON, \(size) bytes on disk (LZMA)")
        XCTAssertGreaterThan(raw / steps.count, 40_000, "each step is a heavy edit")
        XCTAssertLessThan(size, 50_000)
        XCTAssertEqual(try history(EditHistoryFile.read(at: url)).steps, steps)
    }

    // MARK: Sidecar hashes

    func testOnlyLightTablesOwnPartChangesItsHash() {
        let packet = { (crs: String, lc: String) in
            Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:lc="http://ns.lightcraft.app/lc/1.0/" crs:Exposure2012="\#(crs)"><lc:settings>\#(lc)</lc:settings></rdf:Description></rdf:RDF></x:xmpmeta>"#.utf8)
        }
        let a = EditHistoryFile.hashes(ofSidecar: packet("+0.5", "{}"))
        let lightroom = EditHistoryFile.hashes(ofSidecar: packet("+1.0", "{}"))
        let mine = EditHistoryFile.hashes(ofSidecar: packet("+0.5", #"{"x":1}"#))
        XCTAssertNotEqual(a.sha256, lightroom.sha256)
        XCTAssertEqual(a.lightTable, lightroom.lightTable, "a Lightroom change leaves LightTable's part")
        XCTAssertNotEqual(a.lightTable, mine.lightTable)
        XCTAssertNil(EditHistoryFile.hashes(ofSidecar: nil).sha256)
    }
}
