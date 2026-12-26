//
//  CameraProfileOneTests.swift
//  LightTableTests
//
//  CP1: the Canon EOS 5D Mark III colour profile LightTable ships into the engine's own (here temporary) config
//  folder, the name LightCraft looks it up by, and a real CR2 developed with and without it.
//

import ImageIO
import LightTableKit
import XCTest

final class CameraProfileOneTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let model = "Canon EOS 5D Mark III"
    private let fileName = "Canon_EOS_5D_Mark_III.json"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: LightTestRunRoot.path).appending(path: "lt-cp1-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func cr2() throws -> URL {
        let path = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"] ?? TestSamples.folder + "/lt-raw-sample/5DM39758.CR2"
        try XCTSkipUnless(fm.fileExists(atPath: path), "no sample at \(path)")
        return URL(fileURLWithPath: path)
    }

    func testTheProfileIsShippedUnderTheNameLightCraftLooksUpForTheModel() throws {
        let config = root.appending(path: "Engine")
        XCTAssertTrue(BundledCameraProfiles.install(into: config).contains(fileName))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: BundledCameraProfiles.folder(in: config).appending(path: fileName))) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, model)
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual((json["matrix"] as? [[Double]])?.flatMap { $0 }.count, 9)
        let table = try XCTUnwrap(json["hue_sat"] as? [String: Any])
        let cells = ["hue_divisions", "sat_divisions", "val_divisions"].compactMap { table[$0] as? Int }.reduce(1, *)
        XCTAssertEqual((table["data"] as? [Any])?.count, cells)
        XCTAssertNotNil(json["tone"])

        // LightCraft `camera_profiles::file_name`: letters, digits, `-` and `_` kept, anything else `_`
        let lightCraftName = String(model.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }) + ".json"
        XCTAssertEqual(lightCraftName, fileName)
    }

    func testTheRealCR2ReportsTheModelTheProfileIsFor() throws {
        let sample = try cr2()  // outside XCTUnwrap, which reports a skip as a failure
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(sample as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel] as? String, model)
    }

    func testACR2DevelopsDifferentlyWithTheProfileThanWithout() async throws {
        let sample = try cr2()
        let with = try await develop(sample, config: root.appending(path: "With"))

        // a file of that name already there stays (it may be his own); an unusable one leaves the photo's own fit
        let without = root.appending(path: "Without")
        try fm.createDirectory(at: BundledCameraProfiles.folder(in: without), withIntermediateDirectories: true)
        try Data("not a profile".utf8).write(to: BundledCameraProfiles.folder(in: without).appending(path: fileName))
        let plain = try await develop(sample, config: without)

        XCTAssertEqual(with.width, plain.width)
        XCTAssertEqual(with.height, plain.height)
        let difference = zip(with.rgba, plain.rgba).enumerated().reduce(0) { $1.offset % 4 == 3 ? $0 : $0 + abs(Int($1.element.0) - Int($1.element.1)) }
        let mean = Double(difference) / Double(with.width * with.height * 3)
        print(String(format: "MEASURE CP1 mean abs difference with/without profile: %.2f of 255", mean))
        XCTAssertGreaterThan(mean, 0.5, "the profile's colour is used for a 5D Mark III CR2")
    }

    private func develop(_ sample: URL, config: URL) async throws -> RenderedImage {
        let folder = root.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: copy)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.path)
        let engine = try EmbeddedRenderEngine(configFolder: config)
        let photo = try await engine.open(copy)
        let image = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 1))
        await engine.closePhoto(photo)
        return image
    }
}
