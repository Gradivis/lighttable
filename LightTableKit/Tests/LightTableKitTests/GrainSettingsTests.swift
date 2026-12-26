//
//  GrainSettingsTests.swift
//  LightTableKitTests
//
//  G1c, from the caller: Film Grain's `lt:grain` round trips through the one sidecar writer
//  with every unknown field and byte kept, a newer or unreadable one is never written over, Reset takes it off, a saved
//  history carries it per step (unknown keys kept, hashes unchanged without it), and paste and presets never carry the
//  photo's seed. Every file is in this run's own folder.
//

import Foundation
@testable import LightTableKit
import XCTest

final class GrainSettingsTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "GrainSettings/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }

    private func packet(_ grain: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
         <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/" xmlns:lt="http://ns.lighttable.app/lt/1.0/"
           xmlns:foo="http://example.com/foo/" foo:kept="yes">
          <lc:settings>{"light":{"exposure":1}}</lc:settings>
          \(grain)
          <foo:thing>unknown &amp; kept</foo:thing>
         </rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """
    }

    private let sample = GrainSettings(amount: 40, size: 30, roughness: 55, colour: 20, tone: -10, iso: 800, seed: 123_456)

    // MARK: The text

    func testRoundTripKeepsUnknownFields() throws {
        let text = #"{"amount":40,"colour":20,"future":{"a":1},"iso":800,"roughness":55,"seed":123456,"size":30,"tone":-10,"v":1}"#
        let reading = GrainSettings.read(text)
        XCTAssertTrue(reading.writable)
        var grain = try XCTUnwrap(reading.grain)
        XCTAssertEqual(grain.seed, 123_456)
        XCTAssertEqual(grain.iso, 800)
        grain.amount = 60
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(grain.json.utf8)) as? [String: Any])
        XCTAssertEqual(again["amount"] as? Double, 60)
        XCTAssertEqual((again["future"] as? [String: Any])?["a"] as? Int, 1, "a field a newer build added is kept")
        XCTAssertEqual(GrainSettings.read(grain.json).grain, grain)
    }

    func testAbsentIsNoneAndWritable() {
        XCTAssertEqual(GrainSettings.read(nil), GrainSettings.Reading(grain: nil, writable: true))
    }

    func testNewerVersionAndUnreadableTextAreRefused() {
        let newer = GrainSettings.read(#"{"v":2,"amount":40,"seed":5}"#)
        XCTAssertNil(newer.grain, "a newer format is not drawn with this build's model")
        XCTAssertFalse(newer.writable)
        XCTAssertEqual(newer.newer, 2)
        XCTAssertNotNil(newer.writeRefusal)
        for text in ["not json", "[1,2]", #"{"amount":40}"#, #"{"v":"1"}"#, #"{"v":0}"#, #"{"v":1.5}"#] {
            let reading = GrainSettings.read(text)
            XCTAssertFalse(reading.writable, text)
            XCTAssertNil(reading.grain, text)
        }
    }

    func testBadFieldsFallBackAndTheEngineGetsOnlyNumbers() throws {
        let grain = try XCTUnwrap(GrainSettings.read(#"{"v":1,"amount":"lots","size":500,"tone":-900,"seed":-3,"x":"y"}"#).grain)
        XCTAssertEqual(grain.amount, 0)
        XCTAssertEqual(grain.size, 100)
        XCTAssertEqual(grain.tone, -100)
        XCTAssertEqual(grain.seed, 0)
        XCTAssertEqual(Set(grain.engineObject.keys), ["amount", "size", "roughness", "colour", "tone", "iso", "seed"])
    }

    // MARK: The sidecar

    func testSidecarRoundTripKeepsEveryOtherByte() throws {
        try Data(packet("").utf8).write(to: sidecar)
        let stamp = try SidecarWriter.update(sidecar: sidecar, expected: PathStamp.of(sidecar)) { SidecarWriter.setGrain(self.sample.json, in: $0) }
        let read = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(GrainSettings.read(read.ltGrain).grain, sample)
        XCTAssertEqual(read.lcSettings, #"{"light":{"exposure":1}}"#, "lc:settings is untouched: Film Grain is never in it")
        XCTAssertFalse(read.lcSettings?.contains("grain") ?? true)
        let text = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(text.contains(#"foo:kept="yes""#))
        XCTAssertTrue(text.contains("<foo:thing>unknown &amp; kept</foo:thing>"))
        XCTAssertEqual(try String(contentsOf: SidecarWriter.backupURL(sidecar), encoding: .utf8), packet(""), ".bak is the sidecar as found")

        try SidecarWriter.update(sidecar: sidecar, expected: stamp) { SidecarWriter.setGrain(nil, in: $0) }
        XCTAssertNil(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain, "switched off: the property is gone")
    }

    func testOlderBuildFixtureKeepsTheKey() throws {
        // What an older LightTable does to a sidecar with Film Grain: it writes only the properties it knows, through
        // the same packet edit, so `lt:grain` stays exactly as it was.
        let grain = #"<lt:grain>{"amount":40,"future":true,"seed":9,"v":1}</lt:grain>"#
        try Data(packet(grain).utf8).write(to: sidecar)
        try SidecarWriter.update(sidecar: sidecar, expected: PathStamp.of(sidecar)) {
            SidecarWriter.setSettings(#"{"light":{"exposure":2}}"#, in: $0)
            SidecarWriter.setSuperDenoise(#"{"amount":30,"on":true}"#, in: $0)
        }
        XCTAssertEqual(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain, #"{"amount":40,"future":true,"seed":9,"v":1}"#)
    }

    func testResetRemovesItUnlessKept() throws {
        try Data(packet(#"<lt:grain>{"amount":40,"seed":9,"v":1}</lt:grain>"#).utf8).write(to: sidecar)
        let kept = try SidecarWriter.clearLightTableEdits(sidecar: sidecar, expected: PathStamp.of(sidecar), grain: false)
        XCTAssertNotNil(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain, "a Film Grain this build can't write is kept")
        try SidecarWriter.clearLightTableEdits(sidecar: sidecar, expected: kept)
        let read = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertNil(read.ltGrain)
        XCTAssertNil(read.lcSettings)
        XCTAssertTrue(try String(contentsOf: sidecar, encoding: .utf8).contains("<foo:thing>unknown &amp; kept</foo:thing>"))
    }

    // MARK: History

    private func history(grain: GrainSettings?) -> EditHistoryFile {
        let state = EditState(document: #"{"profile":{"id":"lc.color"}}"#, controls: EditSettings(baseProfile: "lc.color"), grain: grain)
        return EditHistoryFile(image: .init(key: "abc", paths: []), sidecar: .init(sha256: nil, lightTable: "own"), current: 1,
                               steps: [.init(id: "s0", kind: .original, label: "Original", at: "t0", state: EditState(document: state.document, controls: state.controls)),
                                       .init(id: "s1", kind: .edit, label: "Film Grain", at: "t1", state: state)])
    }

    func testHistoryStepsCarryGrainAndItsUnknownKeys() throws {
        let url = folder.appending(path: "abc~main.lthistory")
        let written = history(grain: sample)
        try EditHistoryFile.write(written, to: url)
        guard case let .history(read) = EditHistoryFile.read(at: url) else { return XCTFail("not read") }
        XCTAssertEqual(read.steps, written.steps)
        XCTAssertNil(read.steps[0].state.grain)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: read.json()) as? [String: Any])
        var steps = try XCTUnwrap(object["steps"] as? [[String: Any]])
        XCTAssertNil(steps[0]["grain"], "a step with no Film Grain has no key")
        steps[1]["grain"] = (steps[1]["grain"] as! [String: Any]).merging(["zzGrain": 3]) { $1 }
        steps.append(["id": "s2", "kind": "edit", "label": "x", "at": "t2", "controls": ["baseProfile": "lc.color"],
                      "grain": ["v": 7, "amount": 10]])
        object["steps"] = steps
        let carried = try JSONSerialization.data(withJSONObject: object)
        guard case var .history(again) = EditHistoryFile.read(carried) else { return XCTFail("not read") }
        XCTAssertNil(again.steps[2].state.grain, "a newer step's Film Grain is not drawn")
        again.current = 2
        let rewritten = try XCTUnwrap(JSONSerialization.jsonObject(with: again.json()) as? [String: Any])
        let out = try XCTUnwrap(rewritten["steps"] as? [[String: Any]])
        XCTAssertEqual((out[1]["grain"] as? [String: Any])?["zzGrain"] as? Int, 3)
        XCTAssertEqual((out[2]["grain"] as? [String: Any])?["v"] as? Int, 7, "a newer step's Film Grain is kept as it is")
    }

    func testSidecarHashesUnchangedWithoutGrain() throws {
        let plain = Data(packet("").utf8)
        let own: [Any] = [#"{"light":{"exposure":1}}"#, NSNull(), NSNull()]
        let text = try JSONSerialization.data(withJSONObject: own, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(EditHistoryFile.hashes(ofSidecar: plain).lightTable, EditHistoryFile.hex(text), "the hash every history was written with")
        let withGrain = Data(packet(#"<lt:grain>{"amount":40,"seed":9,"v":1}</lt:grain>"#).utf8)
        XCTAssertNotEqual(EditHistoryFile.hashes(ofSidecar: withGrain).lightTable, EditHistoryFile.hashes(ofSidecar: plain).lightTable)
    }

    // MARK: Paste and presets (Q4)

    func testPasteNeverCopiesTheSeed() {
        let target = GrainSettings(amount: 5, iso: 100, seed: 77, unknown: #"{"mine":1}"#)
        let pasted = sample.pasted(over: target)
        XCTAssertEqual(pasted.seed, 77, "the target keeps its own seed")
        XCTAssertEqual(pasted.amount, sample.amount)
        XCTAssertEqual(pasted.iso, sample.iso)
        XCTAssertEqual(pasted.unknown, #"{"mine":1}"#)
        let fresh = sample.pasted(over: nil)
        XCTAssertNotEqual(fresh.seed, sample.seed, "a photo with none gets a fresh seed, never the source's")
        XCTAssertNotEqual(fresh.seed, 0)
    }

    func testPresetObjectHasNoSeed() throws {
        XCTAssertNil(sample.object(seed: false)["seed"])
        let preset = try XCTUnwrap(GrainSettings.preset(sample.object(seed: false)))
        XCTAssertEqual(preset.amount, 40)
        XCTAssertEqual(preset.pasted(over: GrainSettings(seed: 31)).seed, 31)
        XCTAssertNil(GrainSettings.preset(["v": 2, "amount": 1]))
    }

    func testSwitchedOnMakesAFreshSeed() {
        XCTAssertNotEqual(GrainSettings.switchedOn().seed, 0)
    }
}
