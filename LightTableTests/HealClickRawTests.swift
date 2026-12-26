//
//  HealClickRawTests.swift
//  LightTableTests
//
//  HEAL-FIX (alpha 177: "a click only flickers, nothing heals"): a click on the loupe's own cropped picture, driven
//  through the heal tool's model as the overlay drives it, on the public pixls.us CR2 (RealSample, never a private
//  photo). The spot must land in the edit and change the rendered picture, uncropped and cropped and straightened.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HealClickRawTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableHealClickRaw/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open(_ url: URL, _ engine: EmbeddedRenderEngine) async throws -> EditSession {
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(url, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func render(_ engine: EmbeddedRenderEngine, _ photo: PhotoID, _ session: EditSession, request: UInt64) async throws -> RenderedImage {
        try await engine.setEdits(session.renderArguments, of: photo)
        return try await engine.render(RenderRequest(photo: photo, width: 1200, height: 1200, requestID: request, region: nil), priority: .editor)
    }

    /// The mean absolute difference over a square of `half` pixels about `centre`, all four channels' first three.
    private func change(_ a: RenderedImage, _ b: RenderedImage, at centre: CGPoint, half: Int) -> Double {
        guard a.width == b.width, a.height == b.height else { return .infinity }
        var (sum, count) = (0.0, 0.0)
        let (cx, cy) = (Int(centre.x), Int(centre.y))
        for y in max(cy - half, 0)..<min(cy + half, a.height) { for x in max(cx - half, 0)..<min(cx + half, a.width) {
            for c in 0..<3 { sum += abs(Double(a.rgba[y * a.stride + x * 4 + c]) - Double(b.rgba[y * b.stride + x * 4 + c])); count += 1 }
        } }
        return sum / max(count, 1)
    }

    private func clickAddsAHealedSpot(crop: String?, exposure: Double? = nil) async throws {
        let url = try RealSample.cr2()
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let session = try await open(url, engine)
        let photo = try await engine.open(url)
        if let exposure {
            let control = try XCTUnwrap(session.catalogue["light.exposure"])
            XCTAssertTrue(session.edit { $0.set(control, to: exposure) })
        }
        if let crop {
            let cropped = try await session.perform("crop.set", params: crop)
            XCTAssertTrue(cropped)
        }
        let before = try await render(engine, photo, session, request: 1)
        let picture = CGSize(width: before.width, height: before.height)
        // The overlay's frame: the loupe's cropped picture, drawn here at half its pixels.
        let image = CGRect(x: 20, y: 10, width: picture.width / 2, height: picture.height / 2)
        let frame = try XCTUnwrap(HealFrame(framing: session.framing(source: picture), cropped: picture, in: image))

        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        model.open()
        XCTAssertEqual(HealToolState.of(session), .ready)
        let at = CGPoint(x: image.midX + 30, y: image.midY - 20)
        model.pointerDown(at: at, frame: frame, in: session)
        model.pointerMoved(to: at, frame: frame, in: session)
        await model.pointerUp(frame: frame, in: session)?.value
        await model.settled()

        XCTAssertEqual(session.spots.count, 1, "the click left a spot in the edit (notice: \(model.message(for: session) ?? "none"))")
        let spot = try XCTUnwrap(session.spots.first ?? nil)
        XCTAssertNotNil(spot.sourceOffset, "the engine picked a source")
        let shown = frame.screen(fromSpot: try XCTUnwrap(spot.centre))
        XCTAssertEqual(shown.x, at.x, accuracy: 0.5)
        XCTAssertEqual(shown.y, at.y, accuracy: 0.5)

        // Clicking the placed spot selects it, so Next source can be pressed (HEAL-UX-d: a new spot is not left selected).
        model.pointerDown(at: at, frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        XCTAssertEqual(model.selection(in: session), 0)

        let after = try await render(engine, photo, session, request: 2)
        let pixel = CGPoint(x: (at.x - image.minX) * 2, y: (at.y - image.minY) * 2)
        let healed = change(before, after, at: pixel, half: 4)
        let far = change(before, after, at: CGPoint(x: 10, y: 10), half: 4)
        print("HEAL-FIX crop \(crop ?? "none"): change at the spot \(healed), far away \(far), picture \(picture)")
        XCTAssertGreaterThan(healed, 0.5, "the render changed where the spot is")
        XCTAssertLessThan(far, 0.5, "and not far from it")
    }

    func testAClickOnTheUncroppedRawAddsASpotThatRenders() async throws {
        try await clickAddsAHealedSpot(crop: nil)
    }

    func testAClickOnACroppedStraightenedRawAddsASpotThatRenders() async throws {
        try await clickAddsAHealedSpot(crop: #"{"rect":[0.1,0.15,0.8,0.9],"angle":5}"#)
    }

    /// clicks failed on a photo that already had an Exposure edit too. A saved edit is the opened
    /// session's base, so `edits` is empty: the loupe's "no edits" path (the render restarted by a heal press cleared the
    /// picture, before 1cd442c) applies to it as to a photo never edited.
    func testASavedExposureEditOpensAsTheBaseSoTheLoupeCountsThePhotoAsUnedited() async throws {
        var pixels = [UInt8](repeating: 128, count: 64 * 48)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 64,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let url = folder.appending(path: "grey.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))

        let first = try await open(url, engine)
        let exposure = try XCTUnwrap(first.catalogue["light.exposure"])
        XCTAssertTrue(first.edit { $0.set(exposure, to: 0.4) })
        XCTAssertFalse(first.edits.isEmpty, "an edit made now is an override")
        await first.save()
        _ = await first.close()

        let again = try await open(url, engine)
        XCTAssertEqual(again.edits.value(exposure), 0.4, accuracy: 1e-9, "the saved edit is there")
        XCTAssertTrue(again.edits.isEmpty && again.spots.isEmpty && again.neuralStrokes.isEmpty,
                      "and the loupe's no-edits test holds for it")
    }

    /// The same click on a photo with an edit made in this session (an override, not the base).
    func testAClickOnARawWithAnExposureEditAddsASpotThatRenders() async throws {
        try await clickAddsAHealedSpot(crop: nil, exposure: 0.4)
    }
}
