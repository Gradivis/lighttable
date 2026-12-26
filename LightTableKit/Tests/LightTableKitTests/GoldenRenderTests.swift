//
//  GoldenRenderTests.swift
//  LightTableKitTests
//
//  The golden harness itself, on pictures FakeEngine makes. Each test uses its own unique folder in the run's temporary
//  folder (KitTestRunRoot, removed at the end of the run) and deletes nothing itself; goldens are only ever recorded when a test asks for it.
//

import XCTest
@testable import LightTableKit

final class GoldenRenderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableKitGolden/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func picture(_ settings: String = FakeEngine.defaultSettings, _ w: Int = 40, _ h: Int = 40) async throws -> RenderedImage {
        let engine = FakeEngine()
        let photo = try await engine.open(Contract.original)
        try await engine.setSettings(settings, of: photo)
        return try await Contract.render(engine, photo, w, h)
    }

    private func nudged(_ image: RenderedImage, pixels: Int, by amount: Int) -> RenderedImage {
        var copy = image
        var bytes = [UInt8](image.rgba)
        for p in 0..<pixels { bytes[p * 4] = UInt8(clamping: Int(bytes[p * 4]) + amount) }
        copy.rgba = Data(bytes)
        return copy
    }

    func testAGoldenIsMissingUntilRecordingIsAskedForAndThenMatches() async throws {
        let image = try await picture()
        XCTAssertEqual(try GoldenHarness.check(image, named: "base", in: folder), .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: GoldenHarness.fileURL(named: "base", in: folder).path), "checking never records")
        XCTAssertEqual(try GoldenHarness.check(image, named: "base", in: folder, record: true), .recorded)
        XCTAssertEqual(try GoldenHarness.check(image, named: "base", in: folder), .matches)
    }

    func testRecordingNeverOverwritesAnExistingGolden() async throws {
        let first = try await picture()
        let second = try await picture(#"{"version":1,"process":8,"light":{"exposure":1}}"#)
        _ = try GoldenHarness.check(first, named: "keep", in: folder, record: true)
        let outcome = try GoldenHarness.check(second, named: "keep", in: folder, record: true)
        guard case .differs = outcome else { return XCTFail("the old golden stays and the new picture is compared with it: \(outcome)") }
        XCTAssertEqual(try GoldenHarness.check(first, named: "keep", in: folder), .matches)
    }

    func testAChangedLookIsReportedWithItsWorstChannelAndShare() async throws {
        let image = try await picture()
        _ = try GoldenHarness.check(image, named: "look", in: folder, record: true)
        let moved = nudged(image, pixels: 16, by: 3)   // 16 of 1080 pixels (40 x 27), 3 levels
        XCTAssertEqual(try GoldenHarness.check(moved, named: "look", in: folder), .differs(worstChannel: 3, share: 16.0 / 1080.0))
    }

    func testTheToleranceAllowsSmallChannelDifferencesAndAShareOfPixels() async throws {
        let image = try await picture()
        _ = try GoldenHarness.check(image, named: "tol", in: folder, record: true)
        let small = nudged(image, pixels: image.width * image.height, by: 2)
        XCTAssertEqual(try GoldenHarness.check(small, named: "tol", in: folder, tolerance: .init(channel: 2)), .matches, "within 2 levels everywhere")
        XCTAssertNotEqual(try GoldenHarness.check(small, named: "tol", in: folder, tolerance: .init(channel: 1)), .matches)
        let few = nudged(image, pixels: 16, by: 40)
        XCTAssertEqual(try GoldenHarness.check(few, named: "tol", in: folder, tolerance: .init(channel: 2, pixels: 0.02)), .matches, "2% of pixels may differ")
        XCTAssertNotEqual(try GoldenHarness.check(few, named: "tol", in: folder, tolerance: .init(channel: 2, pixels: 0.01)), .matches)
    }

    func testADifferentSizeIsNeverCompared() async throws {
        let base = try await picture()
        _ = try GoldenHarness.check(base, named: "size", in: folder, record: true)
        let other = try await picture(FakeEngine.defaultSettings, 20, 20)
        XCTAssertEqual(try GoldenHarness.check(other, named: "size", in: folder), .sizeDiffers(golden: "40x27", rendered: "20x13"))
    }

    func testAFileThatIsNotAGoldenIsReportedNotOverwritten() async throws {
        let url = GoldenHarness.fileURL(named: "junk", in: folder)
        try Data("not a golden".utf8).write(to: url)
        let image = try await picture()
        XCTAssertEqual(try GoldenHarness.check(image, named: "junk", in: folder, record: true), .unreadableGolden)
        XCTAssertEqual(try Data(contentsOf: url), Data("not a golden".utf8))
    }

    func testEncodingDropsRowPaddingAndRoundTrips() throws {
        let padded = RenderedImage(width: 2, height: 2, stride: 12, rgba: Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 9, 9, 10, 11, 12, 13, 14, 15, 16, 17, 9, 9, 9, 9]), requestID: 1)
        let decoded = try XCTUnwrap(GoldenHarness.decode(GoldenHarness.encode(padded)))
        XCTAssertEqual([decoded.width, decoded.height], [2, 2])
        XCTAssertEqual(Array(decoded.rgba), [1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15, 16, 17])
        XCTAssertNil(GoldenHarness.decode(Data("LTG1 2 2\nshort".utf8)))
    }

    /// FakeEngine's pictures must be the same on every machine and every run, or goldens built on them mean nothing.
    func testFakeEnginePicturesAreStableAcrossRuns() async throws {
        let image = try await picture()
        var h = Fnv.hash("")
        for byte in image.rgba { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        XCTAssertEqual(String(h, radix: 16), "6571466d75c0c977")
    }
}
