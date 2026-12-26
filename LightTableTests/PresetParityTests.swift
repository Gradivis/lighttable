//
//  PresetParityTests.swift
//  LightTableTests
//
//  PP1: a Lightroom preset's `CameraProfile` gets the nearest LightCraft profile, listed as
//  approximate; an empty `Look` is not reported; ColorVariance is reported unmapped with why. The real-CLI test imports
//  four made-up presets in Lightroom's own form (Fixtures/LightroomPresets) into a temporary Presets folder.
//

import LightTableKit
import XCTest

final class PresetParityTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var presets: URL!
    private var scratch: URL!
    private let originals = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/LightroomPresets", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetParity/\(UUID().uuidString)", directoryHint: .isDirectory)
        presets = folder.appending(path: "Presets", directoryHint: .isDirectory)
        scratch = folder.appending(path: "scratch", directoryHint: .isDirectory)
        for made in [presets!, scratch!] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
    }

    // MARK: The table

    func testEveryProfileNameInTheFixturePresetsHasAStandIn() throws {
        let files = try fm.contentsOfDirectory(at: originals, includingPropertiesForKeys: nil).filter { $0.pathExtension == "xmp" }
        XCTAssertEqual(files.count, 4)
        let names = Set(files.compactMap(LightroomProfileMap.cameraProfile(inFile:)))
        XCTAssertEqual(names, ["Adobe Standard", "Camera Standard"], "the CameraProfile names the fixtures use")
        for name in names { XCTAssertEqual(LightroomProfileMap.profileID(forCameraProfile: name), "lc.color", name) }
    }

    func testTheTableMatchesLooselyAndNeverInventsAProfile() {
        XCTAssertEqual(LightroomProfileMap.profileID(forCameraProfile: "  adobe   STANDARD "), "lc.color")
        XCTAssertEqual(LightroomProfileMap.profileID(forCameraProfile: "Camera Monochrome"), "lc.mono")
        XCTAssertEqual(LightroomProfileMap.profileID(forCameraProfile: "Camera Velvia/Vivid"), "lc.vivid")
        XCTAssertNil(LightroomProfileMap.profileID(forCameraProfile: "Artistic 01"))
        XCTAssertNil(LightroomProfileMap.profileID(forCameraProfile: "Some Third Party DCP"))
        for id in Set(LightroomProfileMap.table.values) { XCTAssertNotNil(LightroomProfileMap.names[id], id) }
    }

    func testTheCameraProfileIsReadFromEveryPresetForm() {
        XCTAssertEqual(LightroomProfileMap.cameraProfile(inText: #"crs:CameraProfileDigest="AB12" crs:CameraProfile="Camera Standard""#),
                       "Camera Standard")
        XCTAssertEqual(LightroomProfileMap.cameraProfile(inText: "<crs:CameraProfile>Adobe Standard</crs:CameraProfile>"), "Adobe Standard")
        XCTAssertEqual(LightroomProfileMap.cameraProfile(inText: "\tCameraProfile = \"Adobe Standard\","), "Adobe Standard")
        XCTAssertNil(LightroomProfileMap.cameraProfile(inText: #"crs:CameraProfile="""#))
        XCTAssertNil(LightroomProfileMap.cameraProfile(inText: #"crs:Exposure2012="+0.30""#))
    }

    // MARK: The summary (fake CLI)

    private func xmp(_ name: String, cameraProfile: String) throws -> URL {
        let url = folder.appending(path: "\(name).xmp")
        try Data(#"<x:xmpmeta><rdf:Description crs:CameraProfile="\#(cameraProfile)"/></x:xmpmeta>"#.utf8).write(to: url)
        return url
    }

    private func fakeBridge(_ dry: String, exported: String) -> EditCLIBridge {
        EditCLIBridge(cli: "/fake/lightcraft-cli") { _, arguments in
            if arguments.contains("dryRun=true") { return .init(status: 0, stdout: dry) }
            if let path = arguments.first(where: { $0.hasPrefix("path=") })?.dropFirst(5) {
                try? Data(exported.utf8).write(to: URL(fileURLWithPath: String(path)))
            }
            return .init(status: 0, stdout: #"{"command":"preset.import","ok":true,"result":{"imported":[],"failed":[],"effects":[],"skipped":0}}"#)
        }
    }

    func testTheSummarySaysWhatIsApproximateAndWhatIsLeft() async throws {
        let plain = try xmp("Plain", cameraProfile: "Adobe Standard")
        let mono = try xmp("Mono", cameraProfile: "Camera Standard")
        let odd = try xmp("Odd", cameraProfile: "Their Own DCP")
        let dry = #"{"command":"preset.import","ok":true,"result":{"effects":[],"failed":[],"skipped":0,"imported":["#
            + #"{"file":"\#(plain.path)","group":"Film","id":"a","name":"Plain","profile":null,"unmapped":["CameraProfile","Look","ColorVariance"]},"#
            + #"{"file":"\#(mono.path)","group":"Film","id":"b","name":"Mono","profile":{"id":"lc.mono","name":"Adobe Monochrome"},"unmapped":["CameraProfile"]},"#
            + #"{"file":"\#(odd.path)","group":"Film","id":"c","name":"Odd","profile":null,"unmapped":["CameraProfile"]}]}}"#
        let preview = try await PresetImport.preview([folder], bridge: fakeBridge(dry, exported: ""), folder: presets)

        XCTAssertEqual(preview.items.map(\.unmapped), [["ColorVariance"], [], ["CameraProfile"]], "an empty Look names nothing, so is not reported")
        XCTAssertEqual(preview.items.map(\.mappedProfile), ["lc.color", nil, nil])
        XCTAssertEqual(preview.items[0].approximate, ["Profile “Adobe Standard” as LightTable's Color"])
        XCTAssertEqual(preview.items[1].approximate, ["Profile “Camera Standard” under “Adobe Monochrome”: only “Adobe Monochrome” is used"])
        XCTAssertEqual(preview.items[2].approximate, [], "a profile with no stand-in is never matched")
        XCTAssertEqual(preview.approximateCounts.map(\.count), [1, 1])
        XCTAssertEqual(preview.unmappedCounts.map { PresetImportWords.unmapped($0, of: 3) }, [
            "CameraProfile (a profile LightTable has no stand-in for): 1 of 3",
            "ColorVariance (Lightroom's Color Variance, new in October 2025: LightTable has no setting for it): 1 of 3",
        ])
    }

    func testTheMappedProfileIsWrittenOnlyWhereTheEngineSetNone() async throws {
        let plain = try xmp("Plain", cameraProfile: "Adobe Standard")
        let mono = try xmp("Mono", cameraProfile: "Adobe Standard")
        let dry = #"{"command":"preset.import","ok":true,"result":{"effects":[],"failed":[],"skipped":0,"imported":["#
            + #"{"file":"\#(plain.path)","group":"Film","id":"a","name":"Plain","profile":null,"unmapped":["CameraProfile"]},"#
            + #"{"file":"\#(mono.path)","group":"Film","id":"b","name":"Mono","profile":{"id":"lc.mono","name":"Adobe Monochrome"},"unmapped":["CameraProfile"]}]}}"#
        let exported = #"{"format":"lightcraft.preset","version":1,"presets":["#
            + #"{"id":"a","name":"Plain","group":"Film","settings":{"light":{"exposure":0.3}}},"#
            + #"{"id":"b","name":"Mono","group":"Film","settings":{"profile":{"id":"lc.mono","amount":100}}}]}"#
        let bridge = fakeBridge(dry, exported: exported)
        let preview = try await PresetImport.preview([folder], bridge: bridge, folder: presets)
        let outcome = try await PresetImport.perform(preview, chosen: preview.defaultChoice, bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.written.sorted(), ["Mono", "Plain"])
        XCTAssertEqual(try profile(of: "Plain"), "lc.color")
        XCTAssertEqual(try profile(of: "Mono"), "lc.mono", "the Look's profile is kept")
    }

    private func profile(of name: String) throws -> String? {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: presets.appending(path: "\(name).lcpreset"))) as? [String: Any]
        let settings = (json?["presets"] as? [[String: Any]])?.first?["settings"] as? [String: Any]
        return (settings?["profile"] as? [String: Any])?["id"] as? String
    }

    // MARK: Real CLI, the fixtures

    func testTheRealCLIImportsEachFixture() async throws {
        let bridge = EditCLIBridge(cli: try RealSample.cli(), runner: LightCraft.runner)
        let files = try fm.contentsOfDirectory(at: originals, includingPropertiesForKeys: nil).filter { $0.pathExtension == "xmp" }.sorted { $0.path < $1.path }
        XCTAssertEqual(files.count, 4)

        let preview = try await PresetImport.preview(files, bridge: bridge, folder: presets)
        XCTAssertEqual(preview.items.count, 4)
        XCTAssertEqual(preview.failed, [])
        XCTAssertEqual(preview.unmappedCounts, [], "every profile reference is either mapped or empty: \(preview.items.map(\.unmapped))")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: preview.approximateCounts.map { ($0.field, $0.count) }), [
            "Profile “Adobe Standard” as LightTable's Color": 2,
            "Profile “Camera Standard” as LightTable's Color": 1,
        ])

        let outcome = try await PresetImport.perform(preview, chosen: preview.defaultChoice, bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.written.count, 4, "\(outcome)")
        XCTAssertEqual(outcome.skipped, [])
        var ids: [String: String] = [:]
        for item in preview.items { ids[item.name] = try profile(of: item.name) }
        XCTAssertEqual(ids["Quiet Mono"], "lc.mono", "the engine's own Adobe Monochrome")
        XCTAssertEqual(ids["Orchard Dusk"], "lc.color")
        XCTAssertEqual(Set(ids.values), ["lc.color", "lc.mono"])
        XCTAssertEqual(EditPresetLibrary.read(folder: presets).presets.count, 4)
    }
}
