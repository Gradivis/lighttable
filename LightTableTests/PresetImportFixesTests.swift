//
//  PresetImportFixesTests.swift
//  LightTableTests
//
//  PRE-FIX: File › Import Lightroom Preset… carries over what the pinned engine drops or misreads in some third-party
//  presets (flat tone curves, invented sharpening names, a relative Temperature), and no longer lists colour grading's
//  SplitToning duplicates as lost. The real-CLI tests import three made-up presets written in those odd ways
//  (Fixtures/UnusualPresets) and four in Lightroom's own form into a temporary Presets folder.
//

import LightTableKit
import XCTest

final class PresetImportFixesTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var presets: URL!
    private var scratch: URL!
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetFixes/\(UUID().uuidString)", directoryHint: .isDirectory)
        presets = folder.appending(path: "Presets", directoryHint: .isDirectory)
        scratch = folder.appending(path: "scratch", directoryHint: .isDirectory)
        for made in [presets!, scratch!] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
    }

    private func unusual(_ name: String) -> URL {
        fixtures.appending(path: "UnusualPresets/\(name).xmp")
    }

    /// Imports `files` through the real CLI exactly as the menu item does; returns the preview and each written Preset's settings.
    private func importReal(_ files: [URL]) async throws -> (PresetImportPreview, [String: [String: Any]]) {
        let bridge = EditCLIBridge(cli: try RealSample.cli(), runner: LightCraft.runner)
        let preview = try await PresetImport.preview(files, bridge: bridge, folder: presets)
        let outcome = try await PresetImport.perform(preview, chosen: preview.defaultChoice, bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.written.count, files.count, "\(outcome)")
        var settings: [String: [String: Any]] = [:]
        for name in outcome.written { settings[name] = try written(name) }
        return (preview, settings)
    }

    private func written(_ name: String) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: presets.appending(path: "\(name).lcpreset"))) as? [String: Any]
        return (json?["presets"] as? [[String: Any]])?.first?["settings"] as? [String: Any] ?? [:]
    }

    /// Points as x/255, y/255 (to the last bit or so: the file round-trips through JSON).
    private func assertPoints(_ points: [[String: Double]]?, _ pairs: [(Double, Double)], line: UInt = #line) {
        XCTAssertEqual(points?.count, pairs.count, line: line)
        for (point, pair) in zip(points ?? [], pairs) {
            XCTAssertEqual(point["x"] ?? -1, pair.0 / 255, accuracy: 1e-12, line: line)
            XCTAssertEqual(point["y"] ?? -1, pair.1 / 255, accuracy: 1e-12, line: line)
        }
    }

    private static func curve(_ settings: [String: Any], _ channel: String) -> [[String: Double]]? {
        (settings["curve"] as? [String: Any])?[channel] as? [[String: Double]]
    }

    // MARK: Real CLI, the unusual presets

    func testAFlatToneCurveCarriesOverWithItsChannels() async throws {
        let (preview, settings) = try await importReal([unusual("Flat Curve")])
        let flat = try XCTUnwrap(settings["Flat Curve"])
        assertPoints(Self.curve(flat, "master"), [(0, 12), (40, 50), (100, 105), (160, 165), (210, 215), (255, 250)])
        assertPoints(Self.curve(flat, "red"), [(0, 5), (120, 124), (255, 253)])
        assertPoints(Self.curve(flat, "green"), [(0, 3), (120, 120), (255, 251)])
        assertPoints(Self.curve(flat, "blue"), [(0, 14), (120, 116), (255, 244)])
        XCTAssertEqual(preview.items.first?.unmapped, [], "the curves carry and the ColorGrade fields are SplitToning duplicates")
        let wb = flat["wb"] as? [String: Any]
        XCTAssertEqual(wb?["temp"] as? Double, 5200, "a real Kelvin with WhiteBalance is left as the engine wrote it")
        XCTAssertEqual(wb?["scale"] as? String, "kelvin")
    }

    func testInventedSharpeningNamesCarryOver() async throws {
        let (preview, settings) = try await importReal([unusual("Renamed Sharpening")])
        let renamed = try XCTUnwrap(settings["01 - Renamed Sharpening"])
        let detail = renamed["detail"] as? [String: Any]
        XCTAssertEqual(detail?["sharpen_radius"] as? Double, 1.4)
        XCTAssertEqual(detail?["sharpen_detail"] as? Double, 33)
        XCTAssertEqual(detail?["sharpen_masking"] as? Double, 12)
        XCTAssertEqual(detail?["sharpen_amount"] as? Double, 44, "the engine's own mapping is kept")
        XCTAssertEqual(preview.items.first?.unmapped, ["CameraProfile"], "only Embedded is left, which names no profile on a raw")
        let wb = renamed["wb"] as? [String: Any]
        XCTAssertEqual(wb?["temp"] as? Double ?? 0, LightroomPresetFixes.relativeToKelvin(-6), accuracy: 1e-9, "IncrementalTemperature as the engine wrote it")
        XCTAssertNil(wb?["scale"])
        XCTAssertEqual(Self.curve(renamed, "master")?.count, 5, "the engine's rdf:Seq curve is kept")
    }

    func testARelativeTemperatureIsReadAsTheRelativeScale() async throws {
        let (_, settings) = try await importReal([unusual("Relative_Temperature")])
        let wb = try XCTUnwrap(settings["Relative Temperature"]?["wb"] as? [String: Any])
        XCTAssertEqual(wb["temp"] as? Double ?? 0, LightroomPresetFixes.relativeToKelvin(-15), accuracy: 1e-6, "-15 on the relative scale, not -15 K")
        XCTAssertNil(wb["scale"])
        XCTAssertEqual(wb["mode"] as? String, "custom")
    }

    // MARK: Real CLI, presets in Lightroom's own form: nothing changes

    func testAnOrdinaryLightroomPresetComesThroughAsTheEngineWroteIt() async throws {
        let files = try fm.contentsOfDirectory(at: fixtures.appending(path: "LightroomPresets"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xmp" }
        XCTAssertEqual(files.count, 4)
        let bridge = EditCLIBridge(cli: try RealSample.cli(), runner: LightCraft.runner)
        let export = scratch.appending(path: "engine.lcpreset")
        _ = try await bridge.importPresets(files, dryRun: false, exportTo: export)
        let engine = try JSONSerialization.jsonObject(with: Data(contentsOf: export)) as? [String: Any]

        let (_, settings) = try await importReal(files)
        XCTAssertEqual(settings.count, 4)
        for preset in engine?["presets"] as? [[String: Any]] ?? [] {
            let name = try XCTUnwrap(preset["name"] as? String)
            var theirs = preset["settings"] as? [String: Any] ?? [:]
            var ours = try XCTUnwrap(settings[name], name)
            theirs["profile"] = nil
            ours["profile"] = nil
            XCTAssertEqual(NSDictionary(dictionary: ours), NSDictionary(dictionary: theirs), name)
        }
    }

    // MARK: Fake CLI, the edges

    func testTheEdgesOfEachFix() async throws {
        let edge = folder.appending(path: "Edge.xmp")
        try Data(#"""
        <rdf:Description crs:Temperature="5000" crs:ToneCurvePV2012="0, 0, 255, 255" crs:ToneCurvePV2012Red="0, 10, 255, 255"
         crs:SharpeningRadius="+5" crs:SharpeningDetail="40" crs:SharpenDetail="10" crs:SharpeningMasking="-3"
         crs:ColorGradeShadowHue="200" crs:ColorGradeHighlightHue="40" crs:SplitToningHighlightHue="40"/>
        """#.utf8).write(to: edge)
        let dry = #"{"command":"preset.import","ok":true,"result":{"effects":[],"failed":[],"skipped":0,"imported":["#
            + #"{"file":"\#(edge.path)","group":"Film","id":"e","name":"Edge","profile":null,"#
            + #""unmapped":["ColorGradeHighlightHue","ColorGradeShadowHue","SharpeningDetail","SharpeningMasking","SharpeningRadius","ToneCurvePV2012Red"]}]}}"#
        let exported = #"{"format":"lightcraft.preset","version":1,"presets":[{"id":"e","name":"Edge","group":"Film","settings":"#
            + #"{"wb":{"mode":"custom","scale":"kelvin","temp":5000},"detail":{"sharpen_detail":10},"curve":{"split_mid":50}}}]}"#
        let bridge = EditCLIBridge(cli: "/fake/lightcraft-cli") { _, arguments in
            if arguments.contains("dryRun=true") { return .init(status: 0, stdout: dry) }
            if let path = arguments.first(where: { $0.hasPrefix("path=") })?.dropFirst(5) {
                try? Data(exported.utf8).write(to: URL(fileURLWithPath: String(path)))
            }
            return .init(status: 0, stdout: #"{"command":"preset.import","ok":true,"result":{"imported":[],"failed":[],"effects":[],"skipped":0}}"#)
        }
        let preview = try await PresetImport.preview([edge], bridge: bridge, folder: presets)
        XCTAssertEqual(preview.items.first?.unmapped, ["ColorGradeShadowHue", "SharpeningDetail"],
                       "a ColorGrade field with no SplitToning twin, and a name the Adobe one overrides, are still listed")

        _ = try await PresetImport.perform(preview, chosen: preview.defaultChoice, bridge: bridge, folder: presets, scratch: scratch)
        let settings = try written("Edge")
        let curve = settings["curve"] as? [String: Any]
        XCTAssertEqual(curve?["master"] as? [[String: Double]], [], "a straight line is no curve")
        XCTAssertNil(curve?["red"], "channel curves only with all three")
        XCTAssertEqual(curve?["split_mid"] as? Double, 50, "the engine's parametric curve is kept")
        let detail = settings["detail"] as? [String: Any]
        XCTAssertEqual(detail?["sharpen_radius"] as? Double, 3, "clamped to the control")
        XCTAssertEqual(detail?["sharpen_masking"] as? Double, 0, "clamped to the control")
        XCTAssertEqual(detail?["sharpen_detail"] as? Double, 10, "the Adobe name wins")
        let wb = settings["wb"] as? [String: Any]
        XCTAssertEqual(wb?["temp"] as? Double, 5000, "a Kelvin value stays Kelvin")
        XCTAssertEqual(wb?["scale"] as? String, "kelvin")
    }
}
