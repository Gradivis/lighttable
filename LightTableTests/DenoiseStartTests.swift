//
//  DenoiseStartTests.swift
//  LightTableTests
//
//  LL-e: a denoise rule as an untouched photo's start value (the engine's, on a public raw.pixls.us CR2, skipped when it
//  is not there), and the settings document change it makes. Never the user's photos.
//

import XCTest
import LightTableKit

final class DenoiseStartTests: XCTestCase {
    func testARuleSetsClassicDenoiseInTheDocumentAndNothingElse() throws {
        let document = #"{"enhance":{"denoise":0,"denoise_on":false,"raw_details":false},"profile":{"id":"lc.color"}}"#
        let rules = [DenoiseRule(camera: "Canon EOS 6D Mark II", isoFrom: 1600, isoTo: nil, amount: 35)]
        let out = DenoiseStart.applied(to: document, model: "Canon EOS 6D Mark II", iso: 3200, rules: rules)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let enhance = try XCTUnwrap(object["enhance"] as? [String: Any])
        XCTAssertEqual(enhance["denoise"] as? Double, 35)
        XCTAssertNil(enhance["denoise_on"], "the switch follows the amount")
        XCTAssertEqual(enhance["raw_details"] as? Bool, false)
        XCTAssertEqual((object["profile"] as? [String: Any])?["id"] as? String, "lc.color")
        XCTAssertEqual(DenoiseStart.applied(to: document, model: "Canon EOS 6D Mark II", iso: 800, rules: rules), document, "no rule: as it is")
        XCTAssertEqual(DenoiseStart.applied(to: "not json", model: "Canon EOS 6D Mark II", iso: 3200, rules: rules), "not json")
    }

    func testAnUntouchedPhotoStartsFromItsRuleAndSavesItWithNoSidecarWrittenUntilThen() async throws {
        let sample = URL(fileURLWithPath: TestSamples.folder + "/lt-camcheck/samples/6DII-RAW.CR2")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "no public CR2 sample")
        let folder = FileManager.default.temporaryDirectory.appending(path: "denoise-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG.CR2")
        try FileManager.default.copyItem(at: sample, to: raw)
        let details = PhotoDetails.read(raw)
        let iso = try XCTUnwrap(details.iso)
        let saved = EmbeddedRenderEngine.denoiseRules
        defer { EmbeddedRenderEngine.denoiseRules = saved }
        EmbeddedRenderEngine.denoiseRules = { [DenoiseRule(camera: details.model ?? "", isoFrom: iso, isoTo: iso, amount: 42)] }
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config"))
        let json = try await engine.settings(of: raw, overrides: [:])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((object["enhance"] as? [String: Any])?["denoise"] as? Double, 42)
        XCTAssertNil(LightCraft.sidecar(of: raw), "a start value writes nothing")

        EmbeddedRenderEngine.denoiseRules = { [] }
        let plain = try await EmbeddedRenderEngine(configFolder: folder.appending(path: "config2")).settings(of: raw, overrides: [:])
        let plainObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(plain.utf8)) as? [String: Any])
        XCTAssertEqual((plainObject["enhance"] as? [String: Any])?["denoise"] as? Double ?? 0, 0)

        // A photo with LightTable's edits is not untouched: its own denoise stays.
        let sidecar = folder.appending(path: "IMG.xmp")
        try Data("""
            <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about=""/></rdf:RDF></x:xmpmeta>
            <?xpacket end="w"?>
            """.utf8).write(to: sidecar)
        try SidecarWriter.update(sidecar: sidecar, expected: Cleanup.stamp(sidecar)) {
            SidecarWriter.setSettings(#"{"version":1,"enhance":{"denoise":7}}"#, in: $0)
        }
        EmbeddedRenderEngine.denoiseRules = { [DenoiseRule(camera: "", isoFrom: 0, isoTo: nil, amount: 42)] }
        let edited = try await EmbeddedRenderEngine(configFolder: folder.appending(path: "config3")).settings(of: raw, overrides: [:])
        let editedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(edited.utf8)) as? [String: Any])
        XCTAssertEqual((editedObject["enhance"] as? [String: Any])?["denoise"] as? Double, 7)
    }
}
