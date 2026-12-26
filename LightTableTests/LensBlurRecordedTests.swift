//
//  LensBlurRecordedTests.swift
//  LightTableTests
//
//  LB6: Lens Blur uses what an iPhone recorded with a Portrait photo (depth, portrait matte) before any estimate. Headless
//  on the linked-in engine with a synthetic JPEG written here (a recorded disparity and portrait matte drawn in code),
//  with no depth model; then the two PUBLIC Openize Portrait HEICs in the samples folder, read only (never in the
//  repo, skipped without them; the engine opens no HEIC). Nothing of his is read, nothing is downloaded, no screen.
//

import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import LightTableKit
import PhotoSense
import XCTest

@MainActor
final class LensBlurRecordedTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private static let bench = TestSamples.folder + "/lb-bench/inputs"
    private static let portrait = URL(fileURLWithPath: bench + "/heic-portrait/iphone_portrait_photo.heic")
    private static let ios18 = URL(fileURLWithPath: bench + "/heic-ios18/iphone_iOS18_tmap+MatteMaps.heic")

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableLB6/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Helpers

    /// A 600 x 400 JPEG (a soft gradient) carrying a disparity, the top half near, and a portrait matte, the left half.
    private func portraitJPEG() throws -> URL {
        let url = folder.appending(path: "PORTRAIT.JPG")
        let (w, h) = (600, 400)
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in stride(from: 0, to: w, by: 20) {
            context.setFillColor(red: Double(x) / Double(w), green: 0.5, blue: x % 40 == 0 ? 0.2 : 0.8, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 20, height: h))
        }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        let disparity = (0 ..< 60 * 40).map { $0 / 60 < 20 ? Float(2) : Float(0.25) }
        add(destination, kCGImageAuxiliaryDataTypeDisparity, width: 60, height: 40, format: kCVPixelFormatType_DisparityFloat32,
            data: disparity.withUnsafeBytes { Data($0) })
        add(destination, kCGImageAuxiliaryDataTypePortraitEffectsMatte, width: 300, height: 200, format: kCVPixelFormatType_OneComponent8,
            data: Data((0 ..< 300 * 200).map { $0 % 300 < 150 ? 255 : 0 }))
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func add(_ destination: CGImageDestination, _ type: CFString, width: Int, height: Int, format: OSType, data: Data) {
        let info: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: data,
            kCGImageAuxiliaryDataInfoDataDescription: ["Width": width, "Height": height, "BytesPerRow": data.count / height, "PixelFormat": format],
        ]
        CGImageDestinationAddAuxiliaryDataInfo(destination, type, info as CFDictionary)
    }

    private func session(_ original: URL) async throws -> EditSession {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        XCTAssertNil(environment.depthModel(), "no model anywhere in these tests")
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func storedMap(_ document: String?) throws -> DepthMap {
        let grid = try XCTUnwrap(LensBlurDepthGrid(document: document))
        return DepthMap(width: grid.width, height: grid.height, bytes: grid.bytes)
    }

    private func mean(_ map: DepthMap, rows: Range<Double>) -> Double {
        let y0 = Int(rows.lowerBound * Double(map.height)), y1 = Int(rows.upperBound * Double(map.height))
        let slice = map.bytes[(y0 * map.width) ..< (y1 * map.width)]
        return Double(slice.reduce(0) { $0 + Int($1) }) / Double(slice.count)
    }

    // MARK: Through the engine, no model

    /// Amount raised on a Portrait photo with no model: the recorded depth and the recorded matte arrive together, as ONE
    /// undo step, and the map is the recorded one (near on top), stored like the estimate.
    func testRecordedDepthAndMatteNeedNoModelAndAreOneUndoStep() async throws {
        let session = try await session(try portraitJPEG())
        XCTAssertTrue(session.hasRecordedLensBlurDepth)
        let control = try XCTUnwrap(session.catalogue[LensBlurSubject.amountID])
        session.edit { $0.set(control, to: 60) }
        let before = session.document
        let prepared = try await session.prepareLensBlur(subject: true, depth: true, depthModel: nil)
        XCTAssertTrue(prepared)
        XCTAssertFalse(session.lensBlurSubjectMissing)
        XCTAssertTrue(LensBlurSubject.hasFocus(session.document))
        let map = try storedMap(session.document)
        XCTAssertEqual([map.width, map.height], [512, 341])
        XCTAssertGreaterThan(mean(map, rows: 0.05 ..< 0.4), 230, "near on top, as recorded")
        XCTAssertLessThan(mean(map, rows: 0.6 ..< 0.95), 25)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one step back: neither")
    }

    /// Focus › Depth on a Portrait photo with no model and no stored map: the recorded depth is stored and used, one step.
    func testFocusByDepthUsesTheRecordedDepthWithoutTheModel() async throws {
        let session = try await session(try portraitJPEG())
        let before = session.document
        let on = try await session.useLensBlurDepth(true)
        XCTAssertTrue(on)
        XCTAssertTrue(LensBlurFocalRange.usesDepth(session.document))
        XCTAssertGreaterThan(mean(try storedMap(session.document), rows: 0.05 ..< 0.4), 230)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
    }

    /// The Subject button keeps the recorded portrait matte (the left half) in focus rather than asking Vision.
    func testTheSubjectIsTheRecordedMatte() async throws {
        let url = try portraitJPEG()
        let found = try await LensBlurSubject.matte(of: url, document: nil)
        let matte = try XCTUnwrap(found)
        XCTAssertEqual([matte.width, matte.height], [300, 200], "the recorded matte's own size, not Vision's")
        let session = try await session(url)
        let kept = try await session.findLensBlurSubject()
        XCTAssertTrue(kept)
        XCTAssertTrue(LensBlurSubject.hasFocus(session.document))
    }

    /// A plain photo has nothing recorded: no model means no depth, as before LB6.
    func testAPlainPhotoStillNeedsTheModel() async throws {
        let plain = folder.appending(path: "PLAIN.JPG")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(plain as CFURL, "public.jpeg" as CFString, 1, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let session = try await session(plain)
        XCTAssertFalse(session.hasRecordedLensBlurDepth)
        let on = try await session.useLensBlurDepth(true)
        XCTAssertFalse(on)
        XCTAssertFalse(LensBlurDepth.hasMap(session.document))
    }

    /// The user's Rotate / Flip turns the recorded depth with the picture, as the estimate's input is turned.
    func testTheRecordedDepthFollowsTheUsersRotation() throws {
        let url = try portraitJPEG()
        let turned = try XCTUnwrap(LensBlurDepth.recorded(of: url, document: #"{"orientation":"Rotate180"}"#))
        XCTAssertLessThan(mean(turned, rows: 0.05 ..< 0.4), 25, "turned 180: near is now below")
        XCTAssertGreaterThan(mean(turned, rows: 0.6 ..< 0.95), 230)
        let quarter = try XCTUnwrap(LensBlurDepth.recorded(of: url, document: #"{"orientation":"Rotate90"}"#))
        XCTAssertEqual([quarter.width, quarter.height], [341, 512])
    }

    // MARK: Public Portrait HEICs (read only)

    func testPublicPortraitHEICsGiveWhatTheyRecorded() throws {
        try XCTSkipUnless(fm.fileExists(atPath: Self.portrait.path) && fm.fileExists(atPath: Self.ios18.path),
                          "LB-BENCH's Openize Portrait HEICs are not on this Mac")
        let tea = try XCTUnwrap(LensBlurDepth.recorded(of: Self.portrait, document: nil), "disparity only")
        XCTAssertEqual([tea.width, tea.height], [384, 512])
        XCTAssertNil(LensBlurSubject.recordedMatte(of: Self.portrait, document: nil))
        XCTAssertNil(LensBlurDepth.recorded(of: Self.ios18, document: nil), "matte only")
        let feet = try XCTUnwrap(LensBlurSubject.recordedMatte(of: Self.ios18, document: nil))
        XCTAssertEqual([feet.width, feet.height], [1512, 2016], "upright like the photo")
    }
}
