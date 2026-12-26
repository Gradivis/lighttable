//
//  CropSuggestionTests.swift
//  LightTableTests
//
//  V6: the crop tool's suggested crop and Level, turned into the crop commands' frame (rotate, flips, lock, angle),
//  accepted as one undo step each through FakeCropEngine (CropResetTests), and the stored record's subject reused.
//  Synthetic pictures only, in this run's own temporary folder.
//

import CoreGraphics
import ImageIO
import LightTableKit
import PhotoSense
import XCTest

@MainActor
final class CropSuggestionTests: XCTestCase {
    private var folder: URL!
    private let size = CGSize(width: 400, height: 300)

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableCropSuggestionTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func document(orientation: String = "Normal", aspect: [Int]? = nil, angle: Double = 0, rect: [Double] = [0, 0, 1, 1]) -> String {
        var crop: [String: Any] = ["geometry": ["angle": angle, "rect": ["x0": rect[0], "y0": rect[1], "x1": rect[2], "y1": rect[3]]]]
        if let aspect { crop["aspect"] = aspect }
        return EditState.canonical(["orientation": orientation, "crop": crop])!
    }

    func testTheCropIsFramingsOnAnUnturnedPhotoAndGoesOnceItIsTheCrop() throws {
        let subject = CGRect(x: 0.6, y: 0.3, width: 0.2, height: 0.3)
        let hints = CropSuggestion.Hints(subject: subject, level: nil, size: size)
        let rect = try XCTUnwrap(CropSuggestion.crop(hints, document: document()))
        let expected = try XCTUnwrap(Framing.crop(around: subject, in: size))
        for (got, want) in zip(rect, [expected.minX, expected.minY, expected.maxX, expected.maxY]) { XCTAssertEqual(got, want, accuracy: 1e-9) }
        XCTAssertNil(CropSuggestion.crop(hints, document: document(rect: rect)))
        XCTAssertNil(CropSuggestion.crop(CropSuggestion.Hints(subject: nil, level: nil, size: size), document: document()))
    }

    func testTheCropHonoursTheLockInTheTurnedFrame() throws {
        // Top left of the upright photo is top right once turned a quarter clockwise; the frame is 300 x 400 there.
        let hints = CropSuggestion.Hints(subject: CGRect(x: 0.05, y: 0.05, width: 0.15, height: 0.15), level: nil, size: size)
        let rect = try XCTUnwrap(CropSuggestion.crop(hints, document: document(orientation: "Rotate90", aspect: [400, 500])))
        XCTAssertGreaterThan((rect[0] + rect[2]) / 2, 0.5)
        XCTAssertLessThan((rect[1] + rect[3]) / 2, 0.5)
        XCTAssertEqual((rect[2] - rect[0]) * 300 / ((rect[3] - rect[1]) * 400), 0.8, accuracy: 1e-6)
        let landscape = try XCTUnwrap(CropSuggestion.crop(hints, document: document(aspect: [1600, 900])))
        XCTAssertEqual((landscape[2] - landscape[0]) * 400 / ((landscape[3] - landscape[1]) * 300), 16.0 / 9, accuracy: 1e-6)
    }

    func testLevelNeedsAHorizonTurnsWithAFlipAndGoesOnceLevel() {
        let hints = CropSuggestion.Hints(subject: nil, level: 2, size: size)
        XCTAssertEqual(CropSuggestion.level(hints, document: document()), 2)
        XCTAssertEqual(CropSuggestion.level(hints, document: document(orientation: "Rotate270")), 2)
        XCTAssertEqual(CropSuggestion.level(hints, document: document(orientation: "FlipH")), -2)
        XCTAssertEqual(CropSuggestion.level(hints, document: document(angle: 5)), 2, "the angle to go to")
        XCTAssertNil(CropSuggestion.level(hints, document: document(angle: 2)), "already level")
        XCTAssertNil(CropSuggestion.level(CropSuggestion.Hints(subject: nil, level: nil, size: size), document: document()), "no horizon")
    }

    // MARK: Accepting: one undo step each

    private func open(_ engine: FakeCropEngine) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    func testAcceptingTheCropIsOneCropSetAndOneUndoStep() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = session.document
        let hints = CropSuggestion.Hints(subject: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), level: nil, size: size)
        let rect = try XCTUnwrap(CropSuggestion.crop(hints, document: session.document))
        let accepted = try await session.perform("crop.set", params: CropSuggestion.cropParams(rect))
        XCTAssertTrue(accepted)
        XCTAssertEqual(engine.commands, ["crop.set"])
        for (got, want) in zip(CropFrame.rect(of: session.document), rect) { XCTAssertEqual(got, want, accuracy: 1e-9) }
        XCTAssertNil(CropSuggestion.crop(hints, document: session.document), "accepted: not offered again")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo)
        XCTAssertNotNil(CropSuggestion.crop(hints, document: session.document), "undone: offered again")
    }

    func testAcceptingTheLevelIsOneStraightenAndOneUndoStep() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = session.document
        // The fake opens turned a quarter (which keeps the tilt) with the output flipped across (after the straighten,
        // so no change either) at 7.5 degrees: the suggestion is 2.
        let level = try XCTUnwrap(CropSuggestion.level(CropSuggestion.Hints(subject: nil, level: 2, size: size), document: session.document))
        XCTAssertEqual(level, 2)
        let accepted = try await session.straighten(to: level)
        XCTAssertTrue(accepted)
        XCTAssertEqual(engine.commands, ["crop.straighten"])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo)
    }

    // MARK: Hints

    func testAStoredSubjectIsReusedAndTheHorizonReadFromTheThumbnail() async throws {
        let file = folder.appending(path: "flat.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let stored = VisionRecord(attention: [.init(x: 0.1, y: 0.6, width: 0.2, height: 0.3)])
        let read = await CropSuggestion.hints(file, record: stored)
        let hints = try XCTUnwrap(read)
        let subject = try XCTUnwrap(hints.subject)
        for (got, want) in [(subject.minX, 0.1), (subject.minY, 0.1), (subject.width, 0.2), (subject.height, 0.3)] {
            XCTAssertEqual(got, want, accuracy: 1e-9, "the record's box, turned top-left")
        }
        XCTAssertEqual(hints.size, CGSize(width: 400, height: 300))
        XCTAssertNil(hints.level, "a flat picture has no horizon")
    }
}
