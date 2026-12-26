//
//  RedEyeToolTests.swift
//  LightTableTests
//
//  RE1, headless on the linked-in engine: the Red Eye tool from its caller's side. Pictures are
//  made-up PNGs in this run's own temporary folder; nothing is deleted, nothing of his is read, and no screen is driven.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class RedEyeToolTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableRedEye/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Made-up picture and helpers

    /// 400 x 300 mid grey with two red "pupils" of radius 8: one at the centre (200, 150), one at (100, 150).
    private func redEyes() throws -> URL {
        let (width, height) = (400, 300)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let red = hypot(Double(x - 200), Double(y - 150)) <= 8 || hypot(Double(x - 100), Double(y - 150)) <= 8
            let i = (y * width + x) * 4
            (pixels[i], pixels[i + 1], pixels[i + 2]) = red ? (210, 30, 30) : (120, 120, 120)
        } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: "eyes.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
    }

    private func session(_ original: URL, engine: EmbeddedRenderEngine) async throws -> EditSession {
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    /// The picture drawn at its own size, one point per pixel.
    private func frame(_ session: EditSession) throws -> HealFrame {
        try XCTUnwrap(HealFrame(document: try XCTUnwrap(session.document), picture: CGSize(width: 400, height: 300),
                                in: CGRect(x: 0, y: 0, width: 400, height: 300)))
    }

    private func press(_ tool: RedEyeToolModel, from: CGPoint, to: CGPoint? = nil, _ frame: HealFrame, _ session: EditSession) async {
        tool.pointerDown(at: from, frame: frame, in: session)
        if let to { tool.pointerMoved(to: to, frame: frame) }
        await tool.pointerUp(in: session)?.value
    }

    private func object(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    private func redEyeKey(_ document: String?) throws -> [NSDictionary] {
        try XCTUnwrap(try object(document)["red_eye"] as? [NSDictionary])
    }

    // MARK: Adding and removing

    func testAClickOrADragAddsAnEyeAndDeleteTakesItOffEachOneUndoStepAndTheSidecarKeepsThem() async throws {
        let url = try redEyes()
        let session = try await session(url, engine: try engine())
        let frame = try frame(session)
        let tool = RedEyeToolModel()
        let opened = session.document
        XCTAssertEqual(try redEyeKey(opened).count, 0)

        await press(tool, from: CGPoint(x: 200, y: 150), frame, session)
        let one = session.document
        var eyes = try redEyeKey(one)
        XCTAssertEqual(eyes.count, 1)
        XCTAssertEqual(eyes[0].value(forKeyPath: "center.x") as? Double ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(eyes[0].value(forKeyPath: "center.y") as? Double ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(eyes[0]["rx"] as? Double, RedEyeToolModel.clickRadius, "a click: the engine's default size")
        XCTAssertEqual(eyes[0]["ry"] as? Double, RedEyeToolModel.clickRadius)
        XCTAssertEqual(eyes[0]["pupil_size"] as? Double, 50)
        XCTAssertEqual(eyes[0]["darken"] as? Double, 50)
        XCTAssertEqual(tool.selection(in: session), 0, "the new eye is selected")

        // A drag from the centre: its length (40 px of a 400 px long edge) is the radius.
        tool.setPupilSize(70)
        tool.setDarken(90)
        await press(tool, from: CGPoint(x: 100, y: 150), to: CGPoint(x: 140, y: 150), frame, session)
        let two = session.document
        eyes = try redEyeKey(two)
        XCTAssertEqual(eyes.count, 2)
        XCTAssertEqual(eyes[1]["rx"] as? Double ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(eyes[1]["ry"] as? Double ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(eyes[1]["pupil_size"] as? Double, 70)
        XCTAssertEqual(eyes[1]["darken"] as? Double, 90)

        // A click on an eye selects it and adds nothing.
        await press(tool, from: CGPoint(x: 203, y: 151), frame, session)
        XCTAssertEqual(session.document, two)
        XCTAssertEqual(tool.selection(in: session), 0)
        XCTAssertEqual(tool.pupilSize, 50, "the sliders show the selected eye")

        let deleted = await tool.deleteSelected(in: session)
        XCTAssertTrue(deleted)
        let three = session.document
        eyes = try redEyeKey(three)
        XCTAssertEqual(eyes.count, 1)
        XCTAssertEqual(eyes[0].value(forKeyPath: "center.x") as? Double ?? 0, 0.25, accuracy: 1e-9, "later eyes move down")
        XCTAssertNil(tool.selection(in: session))

        // Every other part of the document is as it was opened.
        let strip = { (text: String?) throws -> NSDictionary in
            let all = try XCTUnwrap(try self.object(text).mutableCopy() as? NSMutableDictionary)
            all.removeObject(forKey: "red_eye")
            return all
        }
        XCTAssertEqual(try strip(three), try strip(opened))

        for step in [two, one, opened] {
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.document, step)
        }
        XCTAssertFalse(session.undo(), "one step each: back at the photo as opened")
        for step in [one, two, three] {
            XCTAssertTrue(session.redo())
            XCTAssertEqual(session.document, step)
        }

        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let written = try XCTUnwrap(SidecarReader.read(folder.appending(path: "eyes.xmp"))?.lcSettings)
        XCTAssertEqual(RedEyeCorrection.all(inSettings: written), session.redEyes)
        let again = try await self.session(url, engine: try engine())
        XCTAssertEqual(again.redEyes, session.redEyes, "reopened from disk in a new engine")
    }

    func testTheSlidersChangeTheSelectedEyeAsOneUndoStep() async throws {
        let session = try await session(try redEyes(), engine: try engine())
        let tool = RedEyeToolModel()
        let added = await tool.add(at: CGPoint(x: 0.5, y: 0.5), radius: 0.03, in: session)
        XCTAssertTrue(added)
        let before = session.document
        tool.setPupilSize(80)
        tool.setDarken(20)
        let applied = await tool.applyToSelected(in: session)
        XCTAssertTrue(applied)
        let eye = try XCTUnwrap(session.redEyes.first ?? nil)
        XCTAssertEqual(session.redEyes.count, 1)
        XCTAssertEqual(eye.pupilSize, 80)
        XCTAssertEqual(eye.darken, 20)
        XCTAssertEqual(eye.rx, 0.03)
        XCTAssertEqual(eye.centre, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(tool.selection(in: session), 0)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "the delete and the add are one step")
        let unchanged = await tool.applyToSelected(in: session)
        XCTAssertFalse(unchanged, "an undo drops the selection")
    }

    func testNothingIsSentAtTheCap() async throws {
        let session = try await session(try redEyes(), engine: try engine())
        let tool = RedEyeToolModel()
        for n in 0..<RedEyeToolModel.maxEyes {
            let added = await tool.add(at: CGPoint(x: 0.1 + 0.012 * Double(n), y: 0.2), radius: 0.005, in: session)
            XCTAssertTrue(added)
        }
        XCTAssertEqual(tool.message(for: session), EditWords.redEyeCap)
        let document = session.document
        let refused = await tool.add(at: CGPoint(x: 0.5, y: 0.8), radius: 0.01, in: session)
        XCTAssertFalse(refused)
        XCTAssertEqual(session.document, document)
    }

    // MARK: Render

    func testRedEyeChangesTheCorrectedEyeOnly() async throws {
        let url = try redEyes()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        func render(_ request: UInt64) async throws -> RenderedImage {
            try await engine.setEdits(session.renderArguments, of: photo)
            return try await engine.render(RenderRequest(photo: photo, width: 400, height: 300, requestID: request), priority: .editor)
        }
        let before = try await render(1)
        let added = await RedEyeToolModel().add(at: CGPoint(x: 0.5, y: 0.5), radius: 0.04, in: session)
        XCTAssertTrue(added)
        let after = try await render(2)
        XCTAssertEqual(after.width, 400)

        func rgb(_ image: RenderedImage, _ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = y * image.stride + x * 4
            return (Double(image.rgba[i]), Double(image.rgba[i + 1]), Double(image.rgba[i + 2]))
        }
        let (r0, g0, _) = rgb(before, 200, 150)
        let (r1, g1, _) = rgb(after, 200, 150)
        XCTAssertGreaterThan(r0 - g0, 100, "the corrected pupil is red to start with (\(r0), \(g0))")
        XCTAssertLessThan(r1 - g1, 0.25 * (r0 - g0), "corrected: red \(r0 - g0) became \(r1 - g1)")
        XCTAssertLessThan(r1, r0)

        // The eye's radius is 16 px; nothing further than 24 px from it moves, the other red pupil included.
        var worst = 0.0
        for y in 0..<after.height { for x in 0..<after.width where hypot(Double(x - 200), Double(y - 150)) > 24 {
            let (a, b) = (rgb(before, x, y), rgb(after, x, y))
            worst = max(worst, abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
        } }
        XCTAssertLessThanOrEqual(worst, 1, "outside the eye")
        let other = rgb(after, 100, 150)
        XCTAssertGreaterThan(other.0 - other.1, 100, "the uncorrected pupil stays red")
    }

    // MARK: Presets and Paste Settings

    func testPresetsAndPasteTreatRedEyeAsTheyTreatSpots() throws {
        let document = #"{"light":{"exposure":0.5},"spots":[{"mode":"heal"}],"red_eye":[{"center":{"x":0.5,"y":0.5},"rx":0.02,"ry":0.02}]}"#
        let groups = EditCopyGroups.known
        let byDefault = EditCopyGroups.documentKeys(of: EditCopyGroups.defaultSelection(groups), groups: groups)
        XCTAssertFalse(byDefault.contains("red_eye"))
        XCTAssertFalse(byDefault.contains("spots"))
        let preset = try XCTUnwrap(EditCopyGroups.presetSettings(document, keys: byDefault))
        XCTAssertNil(preset["red_eye"], "Save as Preset's default ticks never carry red eyes, as they never carry spots")
        XCTAssertNil(preset["spots"])
        XCTAssertNotNil(preset["light"])

        // Ticked, the one group carries both, for a preset and for a paste alike.
        let healing = EditCopyGroups.documentKeys(of: ["healing"], groups: groups)
        XCTAssertEqual(Set(healing), ["spots", "red_eye"])
        let target = #"{"light":{"exposure":0}}"#
        let pasted = try object(EditCopyGroups.pastedDocument(document, over: target, keys: healing))
        XCTAssertNotNil(pasted["red_eye"])
        let notPasted = try object(EditCopyGroups.pastedDocument(document, over: target, keys: byDefault))
        XCTAssertNil(notPasted["red_eye"])
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for line in EditWords.redEyeAll {
            XCTAssertFalse(line.isEmpty)
            XCTAssertFalse(line.contains("\u{2014}"), line)
        }
    }
}
