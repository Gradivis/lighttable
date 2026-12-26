//
//  LensBlurDepthTests.swift
//  LightTableTests
//
//  LB3, headless on the linked-in engine (with upstream #5150's `[patch]`): a depth map stored with the photo. The photo is
//  the PUBLIC pixls sample `5G4A9394.CR2`, copied into this run's own temporary folder; the stored map is drawn in code.
//  The model tests use the copy in the samples folder (never in the repo) and skip without it. Nothing is
//  downloaded, nothing of his is read, and no screen is driven.
//

import CoreGraphics
import Foundation
import LightTableKit
import PhotoSense
import XCTest

@MainActor
final class LensBlurDepthTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private static let sample = URL(fileURLWithPath: TestSamples.folder + "/0-lrtest/pixls/5G4A9394.CR2")
    private static let bench = URL(fileURLWithPath: TestSamples.folder + "/lb-bench/models", isDirectory: true)
    private static let size = (width: 960, height: 640)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableLB3/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Helpers

    private func photo() throws -> URL {
        try XCTSkipUnless(fm.fileExists(atPath: Self.sample.path), "the public pixls sample is not on this Mac")
        let copy = folder.appending(path: "5G4A9394.CR2")
        if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: Self.sample, to: copy) }
        return copy
    }

    private func engine(_ name: String = "config") throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: folder.appending(path: name, directoryHint: .isDirectory))
    }

    private func session(_ original: URL, engine: EmbeddedRenderEngine) async throws -> EditSession {
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func settings(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    /// 512 x 341 (the sample's aspect): the top half near (255), the bottom half far (0).
    private static let halves: DepthMap = {
        let (w, h) = (512, 341)
        return DepthMap(width: w, height: h, bytes: (0 ..< w * h).map { $0 / w < h / 2 ? 255 : 0 })
    }()

    private func render(_ session: EditSession, engine: EmbeddedRenderEngine, photo: PhotoID, request: UInt64) async throws -> RenderedImage {
        try await engine.setEdits(session.renderArguments, of: photo)
        return try await engine.render(RenderRequest(photo: photo, width: Self.size.width, height: Self.size.height, requestID: request),
                                       priority: .editor)
    }

    /// Mean absolute difference (0...255) between two renders over `rect` (normalized, from the top left).
    private static func difference(_ a: RenderedImage, _ b: RenderedImage, in rect: CGRect) -> Double {
        let x0 = Int(rect.minX * Double(a.width)), x1 = Int(rect.maxX * Double(a.width))
        let y0 = Int(rect.minY * Double(a.height)), y1 = Int(rect.maxY * Double(a.height))
        var sum = 0.0
        for y in y0..<y1 { for x in x0..<x1 {
            let i = y * a.stride + x * 4
            for c in 0..<3 { sum += abs(Double(a.rgba[i + c]) - Double(b.rgba[i + c])) }
        } }
        return sum / Double(3 * (x1 - x0) * (y1 - y0))
    }

    // MARK: Through the C ABI

    /// `lensBlur.setDepth` stores the map; it is in the sidecar a new engine opens; and focused near, the near half stays
    /// sharp while the far half blurs, and focused far the other way round.
    func testAStoredMapSurvivesSaveAndLoadAndFocusesNearOrFar() async throws {
        let url = try photo()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        XCTAssertFalse(LensBlurDepth.hasMap(session.document))
        let stored = try await session.storeLensBlur(matte: nil, depth: Self.halves)
        XCTAssertTrue(stored)
        XCTAssertTrue(LensBlurDepth.hasMap(session.document))
        let map = try XCTUnwrap(try settings(session.document).value(forKeyPath: "lens_blur.depth_map") as? NSDictionary)
        XCTAssertEqual(map["width"] as? Int, 512)
        XCTAssertEqual(map["height"] as? Int, 341)
        XCTAssertNil(try settings(session.document).value(forKeyPath: "lens_blur.depth"), "focusing by depth is LB4's")

        let flushed = await session.flush()
        XCTAssertTrue(flushed)
        let reopened = try await self.session(url, engine: try self.engine("config2"))
        XCTAssertEqual(try settings(reopened.document).value(forKeyPath: "lens_blur.depth_map") as? NSDictionary, map, "saved and read back")

        let photo = try await engine.open(url)
        let sharp = try await render(session, engine: engine, photo: photo, request: 1)
        let near = #"{"settings":{"lens_blur":{"enabled":true,"amount":100,"depth":true,"focal_distance":100,"focal_range":10}}}"#
        let nearFocused = try await session.perform("develop.merge", params: near)
        XCTAssertTrue(nearFocused)
        let focusedNear = try await render(session, engine: engine, photo: photo, request: 2)
        let farFocused = try await session.perform("develop.merge", params: #"{"settings":{"lens_blur":{"focal_distance":0}}}"#)
        XCTAssertTrue(farFocused)
        let focusedFar = try await render(session, engine: engine, photo: photo, request: 3)

        let top = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.3), bottom = CGRect(x: 0.05, y: 0.65, width: 0.9, height: 0.3)
        let nearTop = Self.difference(sharp, focusedNear, in: top), nearBottom = Self.difference(sharp, focusedNear, in: bottom)
        let farTop = Self.difference(sharp, focusedFar, in: top), farBottom = Self.difference(sharp, focusedFar, in: bottom)
        print(String(format: "LB3 PIXELS focus near: top %.2f bottom %.2f; focus far: top %.2f bottom %.2f", nearTop, nearBottom, farTop, farBottom))
        XCTAssertGreaterThan(nearBottom, 3 * nearTop, "focused near, the far half blurs")
        XCTAssertGreaterThan(farTop, 3 * farBottom, "focused far, the near half blurs")
        await engine.closePhoto(photo)
    }

    func testTheMapIsDeflatedBytesRowsTopFirst() throws {
        let params = try XCTUnwrap(LensBlurDepth.setDepthParams(Self.halves))
        let map = try XCTUnwrap(try settings(params)["map"] as? NSDictionary)
        let deflated = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(map["data"] as? String)))
        let bytes = [UInt8](try (deflated as NSData).decompressed(using: .zlib) as Data)
        XCTAssertEqual(bytes, Self.halves.bytes)
    }

    // MARK: With the model

    private func benchModel() throws -> URL {
        let compiled = Self.bench.appending(path: "DepthAnythingV2SmallF16.mlmodelc")
        try XCTSkipUnless(fm.fileExists(atPath: compiled.path), "no compiled Depth Anything V2 Small from LB-BENCH on this Mac")
        return compiled
    }

    /// Switching Lens Blur on with nothing in focus and the model present: the subject and the depth arrive together, as
    /// ONE undo step.
    func testSubjectAndDepthTogetherAreOneUndoStep() async throws {
        let model = try benchModel()
        let session = try await session(try photo(), engine: try engine())
        let control = try XCTUnwrap(session.catalogue[LensBlurSubject.amountID])
        session.edit { $0.set(control, to: 60) }
        let before = session.document
        let prepared = try await session.prepareLensBlur(subject: true, depthModel: model)
        XCTAssertTrue(prepared)
        XCTAssertTrue(LensBlurSubject.hasFocus(session.document))
        XCTAssertTrue(LensBlurDepth.hasMap(session.document))
        let map = try XCTUnwrap(try settings(session.document).value(forKeyPath: "lens_blur.depth_map") as? NSDictionary)
        XCTAssertEqual(map["width"] as? Int, 512, "long side 512")
        XCTAssertEqual(Double(map["height"] as? Int ?? 0), 512 * 2 / 3, accuracy: 1, "the 3:2 photo's aspect")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one step back: neither")
    }

    /// The pinned download, fed from LB-BENCH's copy of the same files: every hash matches and it compiles in place. A
    /// changed byte fails and leaves nothing behind.
    func testTheDownloadChecksEveryFileAndCompilesOnce() async throws {
        let package = Self.bench.appending(path: "DepthAnythingV2SmallF16.mlpackage", directoryHint: .isDirectory)
        try XCTSkipUnless(fm.fileExists(atPath: package.path), "no Depth Anything V2 Small package from LB-BENCH on this Mac")
        let base = LensBlurDepthModel.base
        let scratch = folder!
        let copy: @Sendable (URL) async throws -> URL = { url in
            let relative = String(url.absoluteString.dropFirst(base.absoluteString.count))
            let out = scratch.appending(path: UUID().uuidString)
            try FileManager.default.copyItem(at: package.appending(path: relative), to: out)
            return out
        }
        let models = folder.appending(path: "Models", directoryHint: .isDirectory)
        try await LensBlurDepthModel.install(into: models, fetch: copy)
        let installed = try XCTUnwrap(LensBlurDepthModel.installed(in: models))
        XCTAssertNoThrow(try DepthEstimator(modelURL: installed))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: models.path).sorted(), ["DepthAnythingV2SmallF16.mlmodelc", "DepthAnythingV2SmallF16.mlpackage"])

        let tampered = folder.appending(path: "Tampered", directoryHint: .isDirectory)
        let bad = LensBlurDepthModel.files.map { LensBlurDepthModel.File(path: $0.path, bytes: $0.bytes, sha256: String(repeating: "0", count: 64)) }
        do {
            try await LensBlurDepthModel.install(into: tampered, files: bad, fetch: copy)
            XCTFail("a wrong hash must fail")
        } catch {
            XCTAssertEqual(error as? LensBlurDepthModel.Failure, .wrongFile("Manifest.json"))
        }
        XCTAssertNil(LensBlurDepthModel.installed(in: tampered))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tampered.path), [], "nothing left behind")
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for words in LensBlurDepthWords.all { XCTAssertFalse(words.contains("\u{2014}"), words) }
        XCTAssertEqual(LensBlurDepthModel.sizeText, "49.8 MB")
    }
}
