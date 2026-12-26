//
//  HealEngineTests.swift
//  LightTableTests
//
//  Heal engine, headless on the linked-in engine: spot commands through EditSession are
//  one undo step each (a drag included), round trip through `lc:settings`, and render as the engine says. The pictures
//  are made-up grey PNGs (a smooth gradient with a dark blob, a soft texture, a wide strip) made in this run's own
//  temporary folder; nothing is deleted and nothing of his is read.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HealEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableHealEngine/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Made-up pictures and helpers

    private func makePNG(_ name: String, width: Int, height: Int, value: (Int, Int) -> UInt8) throws -> URL {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = value(x, y) } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// 400 x 300: a gentle left-to-right gradient with a dark blob of radius 6 at (200, 150), the photo's centre.
    private func blemish() throws -> URL {
        try makePNG("blemish.png", width: 400, height: 300) { x, y in
            hypot(Double(x - 200), Double(y - 150)) <= 6 ? 30 : UInt8(110 + 40 * Double(x) / 399)
        }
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

    /// XCTAssert's autoclosures can't await, so the answer is awaited first.
    private func assertChanged(_ changed: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(changed, file: file, line: line)
    }

    private func assertUnchanged(_ changed: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(changed, message, file: file, line: line)
    }

    private func picture(_ engine: EmbeddedRenderEngine, _ photo: PhotoID, _ session: EditSession, width: Int, height: Int,
                         request: UInt64, region: PixelRect? = nil) async throws -> RenderedImage {
        try await engine.setEdits(session.renderArguments, of: photo)
        return try await engine.render(RenderRequest(photo: photo, width: width, height: height, requestID: request, region: region),
                                       priority: .editor)
    }

    private func grey(_ image: RenderedImage, _ x: Int, _ y: Int) -> Double { Double(image.rgba[y * image.stride + x * 4]) }

    private func mean(_ image: RenderedImage, around centre: (Int, Int), from inner: Double, to outer: Double) -> Double {
        var (sum, count) = (0.0, 0.0)
        for y in 0..<image.height { for x in 0..<image.width {
            let d = hypot(Double(x - centre.0), Double(y - centre.1))
            if d >= inner, d <= outer { sum += grey(image, x, y); count += 1 }
        } }
        return sum / max(count, 1)
    }

    private func object(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    private static let heal = #"{"mode":"heal","points":[[0.5,0.5]],"size":0.03,"source":[0.15,0]}"#

    // MARK: Render proof

    func testAHealSpotPullsTheBlemishToItsSurroundingsAndLeavesTheRestAlone() async throws {
        let url = try blemish()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let before = try await picture(engine, photo, session, width: 400, height: 300, request: 1)
        XCTAssertEqual(before.width, 400)
        assertChanged(try await session.perform("spot.add", params: Self.heal))
        let after = try await picture(engine, photo, session, width: 400, height: 300, request: 2)

        // Radius 0.03 of the long edge is 12 px at this size; the blob is 6 px.
        let centre = (200, 150)
        let ring = mean(before, around: centre, from: 16, to: 22)
        let blobBefore = mean(before, around: centre, from: 0, to: 4)
        let blobAfter = mean(after, around: centre, from: 0, to: 4)
        XCTAssertGreaterThan(ring - blobBefore, 40, "the blob is dark to start with (\(blobBefore) against \(ring))")
        XCTAssertLessThan(abs(blobAfter - ring), 0.15 * (ring - blobBefore),
                          "healed: \(blobBefore) became \(blobAfter), the surroundings are \(ring)")

        var worst = 0.0
        for y in 0..<after.height { for x in 0..<after.width where hypot(Double(x - centre.0), Double(y - centre.1)) > 30 {
            worst = max(worst, abs(grey(after, x, y) - grey(before, x, y)))
        } }
        print("HEAL blob \(blobBefore) -> \(blobAfter), ring \(ring), worst change outside 30 px \(worst)")
        XCTAssertLessThanOrEqual(worst, 2, "pixels well outside the spot (its source included) keep their value")
    }

    func testACloneSpotCopiesItsSourceRegion() async throws {
        let url = try makePNG("texture.png", width: 400, height: 300) { x, y in
            UInt8(110 + 60 * sin(Double(x) / 4) * cos(Double(y) / 6))
        }
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let before = try await picture(engine, photo, session, width: 400, height: 300, request: 1)
        // Feather 0: fully the source out to the radius (12 px). The source is 40 px to the right.
        assertChanged(try await session.perform("spot.add", params: #"{"mode":"clone","points":[[0.5,0.5]],"size":0.03,"feather":0,"source":[0.1,0]}"#))
        let after = try await picture(engine, photo, session, width: 400, height: 300, request: 2)

        var (worstCopy, moved, count) = (0.0, 0.0, 0.0)
        for y in 142...158 { for x in 192...208 where hypot(Double(x - 200), Double(y - 150)) <= 8 {
            worstCopy = max(worstCopy, abs(grey(after, x, y) - grey(before, x + 40, y)))
            moved += abs(grey(after, x, y) - grey(before, x, y))
            count += 1
        } }
        print("CLONE worst difference from the source \(worstCopy), mean change at the target \(moved / count)")
        XCTAssertLessThanOrEqual(worstCopy, 3, "the target shows the source region")
        XCTAssertGreaterThan(moved / count, 10, "and is not what was there")
    }

    func testAZoomedWindowAgreesWithTheWholeFrameOnASpot() async throws {
        let url = try blemish()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        assertChanged(try await session.perform("spot.add", params: Self.heal))
        let whole = try await picture(engine, photo, session, width: 400, height: 300, request: 1)
        // The window cuts the spot in half and its source (60 px right) is outside it: the engine reads past the window.
        for (n, window) in [PixelRect(x: 150, y: 100, width: 50, height: 100), PixelRect(x: 190, y: 140, width: 30, height: 30)].enumerated() {
            let tile = try await picture(engine, photo, session, width: whole.width, height: whole.height, request: UInt64(2 + n), region: window)
            XCTAssertEqual(tile.width, window.width)
            XCTAssertEqual(tile.height, window.height)
            var worst = 0.0
            for y in 0..<window.height { for x in 0..<window.width {
                worst = max(worst, abs(grey(tile, x, y) - grey(whole, window.x + x, window.y + y)))
            } }
            print("HEAL region \(window) worst difference from the whole frame \(worst)")
            XCTAssertLessThanOrEqual(worst, 2, "window \(window)")
        }
    }

    func testASpotReadingTooFarBeyondAWindowGivesTheWholeFrame() async throws {
        // A 9:1 strip drawn 9000 px wide: past 8192 px of reads the engine renders the whole frame instead.
        let url = try makePNG("strip.png", width: 900, height: 100) { x, _ in UInt8(80 + x % 90) }
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let frame = (width: 9000, height: 1000)
        let window = PixelRect(x: 300, y: 300, width: 400, height: 400)
        let zoom = LoupeZoom.Region(frameWidth: frame.width, frameHeight: frame.height, window: window)

        // Source 0.3 of the width away (2700 px): the reads fit, so the window alone comes back.
        assertChanged(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.05,0.5]],"size":0.005,"source":[0.3,0]}"#))
        let near = try await picture(engine, photo, session, width: frame.width, height: frame.height, request: 1, region: window)
        XCTAssertEqual(LoupeZoom.placement(width: near.width, height: near.height, for: zoom), window)

        // Source 0.9 away (8100 px, plus the spot's own reach): the whole frame at that size.
        assertChanged(try await session.perform("spot.update", params: #"{"index":0,"source":[0.9,0]}"#))
        let far = try await picture(engine, photo, session, width: frame.width, height: frame.height, request: 2, region: window)
        XCTAssertEqual(far.width, frame.width)
        XCTAssertEqual(far.height, frame.height)
        XCTAssertEqual(LoupeZoom.placement(width: far.width, height: far.height, for: zoom),
                       PixelRect(x: 0, y: 0, width: frame.width, height: frame.height))
    }

    // MARK: Rotate and flip over existing spots (integration)

    /// The rendered picture's dark blob: the centroid of its pixels darker than 70, and how many there are.
    private func darkBlob(_ image: RenderedImage) -> (centre: (Int, Int), count: Int) {
        var (sx, sy, n) = (0, 0, 0)
        for y in 0..<image.height { for x in 0..<image.width where grey(image, x, y) < 70 { sx += x; sy += y; n += 1 } }
        return n == 0 ? ((-1, -1), 0) : ((sx / n, sy / n), n)
    }

    /// Where two renders of the same framing differ by more than 8 levels: the centroid and how many pixels.
    private func changed(_ a: RenderedImage, _ b: RenderedImage) -> (centre: (Int, Int), count: Int) {
        var (sx, sy, n) = (0, 0, 0)
        for y in 0..<a.height { for x in 0..<a.width where abs(grey(a, x, y) - grey(b, x, y)) > 8 { sx += x; sy += y; n += 1 } }
        return n == 0 ? ((-1, -1), 0) : ((sx / n, sy / n), n)
    }

    /// Spots sit in the oriented frame before the crop. Rotate and flip are document edits
    /// here (`develop.merge` of `orientation` and `crop.flip_h`/`flip_v`, as CropEndToEndTests does) until lt-rotate-flip
    /// lands. Two copies of one picture, one with a heal spot over its blob, take the same framings; the copy without a spot
    /// shows where the blob lands, and the difference between the two shows where the heal landed.
    func testRotatingOrFlippingKeepsAnExistingSpotsStoredPositionAndItsHealOnTheBlemish() async throws {
        // 400 x 300 soft texture, a dark blob of radius 6 at (100, 90): off centre, so a turn or a flip moves it.
        func texture(_ x: Int, _ y: Int) -> UInt8 {
            hypot(Double(x - 100), Double(y - 90)) <= 6 ? 30 : UInt8(120 + 15 * sin(Double(x) / 5) * cos(Double(y) / 7))
        }
        let plainURL = try makePNG("plain.png", width: 400, height: 300, value: texture)
        let spotURL = try makePNG("spotted.png", width: 400, height: 300, value: texture)
        let engine = try engine()
        let plain = try await session(plainURL, engine: engine)
        let spotted = try await session(spotURL, engine: engine)
        let plainPhoto = try await engine.open(plainURL)
        let spotPhoto = try await engine.open(spotURL)
        assertChanged(try await spotted.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.3]],"size":0.03,"source":[0.15,0]}"#))
        let stored = try XCTUnwrap(spotted.spots.first ?? nil)

        let framings: [(String, String?)] = [
            ("as opened", nil),
            ("flip_h", #"{"crop":{"flip_h":true}}"#),
            ("flip_v", #"{"crop":{"flip_h":false,"flip_v":true}}"#),
            ("Rotate90", #"{"orientation":"Rotate90","crop":{"flip_h":false,"flip_v":false}}"#),
            ("Rotate270", #"{"orientation":"Rotate270"}"#),
            ("Rotate90 + flip_h", #"{"orientation":"Rotate90","crop":{"flip_h":true}}"#),
        ]
        var request: UInt64 = 0
        for (label, merge) in framings {
            if let merge {
                _ = try await plain.perform("develop.merge", params: #"{"settings":\#(merge)}"#)
                _ = try await spotted.perform("develop.merge", params: #"{"settings":\#(merge)}"#)
            }
            // (a) The stored spot is untouched by the framing: the same numbers, so still the as-opened oriented frame.
            XCTAssertEqual(spotted.spots, [stored], "\(label): the stored spot")

            request += 2
            let before = try await picture(engine, plainPhoto, plain, width: 400, height: 400, request: request)
            let after = try await picture(engine, spotPhoto, spotted, width: 400, height: 400, request: request + 1)
            XCTAssertEqual(after.width, before.width)
            let blob = darkBlob(before)
            let left = darkBlob(after)
            let heal = changed(before, after)
            let ring = mean(before, around: blob.centre, from: 16, to: 22)
            let blobAfter = mean(after, around: blob.centre, from: 0, to: 4)
            print("HEAL-ORIENT \(label): picture \(after.width)x\(after.height), blob at \(blob.centre) (\(blob.count) px), "
                  + "dark left after heal \(left.count) px at \(left.centre), heal changed \(heal.count) px around \(heal.centre), "
                  + "blob \(blobAfter) against ring \(ring)")
            XCTAssertGreaterThan(blob.count, 50, "\(label): the blob is in the picture")
            // (b) The heal still sits on the blob. Measured 2026-11-27 on v0.21.1: true for both flips; after a quarter turn
            // made as a raw document edit the stored numbers are kept but now read in the turned frame, so the heal misses
            // (the blob stays dark, 113 px). LightTable turns through `photo.rotate*`, whose wrapper turns the spots
            // (testRotateAndFlipKeepSpotsAndMasksOnTheirFeaturesAndAFullCircleIsTheStart); a raw `orientation` edit never does.
            let onTheBlob = {
                XCTAssertEqual(left.count, 0, "\(label): no dark blob left after the heal")
                XCTAssertLessThan(abs(blobAfter - ring), 25, "\(label): the blob came to its surroundings")
                XCTAssertLessThanOrEqual(hypot(Double(heal.centre.0 - blob.centre.0), Double(heal.centre.1 - blob.centre.1)), 4,
                                         "\(label): the heal changed the picture around the blob, at \(heal.centre) against \(blob.centre)")
            }
            if merge?.contains("Rotate") == true {
                XCTExpectFailure("\(label): a raw orientation edit does not turn spots (only photo.rotate* does, in the wrapper)",
                                 failingBlock: onTheBlob)
            } else {
                onTheBlob()
            }
        }
    }

    /// The centroid of the pixels `inside` picks, and how many there are.
    private func centroid(_ image: RenderedImage, _ inside: (Double) -> Bool) -> (centre: (Int, Int), count: Int) {
        var (sx, sy, n) = (0, 0, 0)
        for y in 0..<image.height { for x in 0..<image.width where inside(grey(image, x, y)) { sx += x; sy += y; n += 1 } }
        return n == 0 ? ((-1, -1), 0) : ((sx / n, sy / n), n)
    }

    private func numbers(_ document: String?) throws -> [Double] {
        let d = try object(document)
        let spots = try XCTUnwrap(d["spots"] as? [NSDictionary])
        var out: [Double] = []
        for s in spots {
            let p = try XCTUnwrap((s["points"] as? [NSDictionary])?.first)
            out += [p["x"], p["y"]].compactMap { $0 as? Double }
            if let o = s["source_offset"] as? NSDictionary { out += [o["x"], o["y"]].compactMap { $0 as? Double } }
            out += [s["size"], s["feather"]].compactMap { $0 as? Double }
        }
        let centre = try XCTUnwrap(d.value(forKeyPath: "masks.components.shape.center") as? [[NSDictionary]]).first?.first
        out += [centre?["x"], centre?["y"]].compactMap { $0 as? Double }
        return out
    }

    /// `photo.rotateLeft`/`Right` turn spots with the photo (the wrapper does it, as the engine
    /// turns masks). A manual-source heal over one blob, an automatic-source remove over another, and a radial mask that
    /// darkens a bright mark: after every turn and a flip, each still acts on its own feature, and a full circle gives
    /// back the starting numbers. A second copy with none of them, turned the same way, shows where each feature landed.
    func testRotateAndFlipKeepSpotsAndMasksOnTheirFeaturesAndAFullCircleIsTheStart() async throws {
        // 400 x 300 soft texture (105...135); blob A grey 30 at (100, 90), blob B grey 60 at (300, 220), mark C 230 at (300, 80).
        func texture(_ x: Int, _ y: Int) -> UInt8 {
            if hypot(Double(x - 100), Double(y - 90)) <= 6 { return 30 }
            if hypot(Double(x - 300), Double(y - 220)) <= 6 { return 60 }
            if hypot(Double(x - 300), Double(y - 80)) <= 6 { return 230 }
            return UInt8(120 + 15 * sin(Double(x) / 5) * cos(Double(y) / 7))
        }
        let plainURL = try makePNG("plain.png", width: 400, height: 300, value: texture)
        let editedURL = try makePNG("edited.png", width: 400, height: 300, value: texture)
        let engine = try engine()
        let plain = try await session(plainURL, engine: engine)
        let edited = try await session(editedURL, engine: engine)
        let plainPhoto = try await engine.open(plainURL)
        let editedPhoto = try await engine.open(editedURL)
        assertChanged(try await edited.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.3]],"size":0.03,"source":[0.15,0]}"#))
        assertChanged(try await edited.perform("spot.add", params: #"{"mode":"remove","points":[[0.75,0.7333]],"size":0.03}"#))
        let mask = #"{"settings":{"masks":[{"id":1,"name":"mark","visible":true,"on_photo":true,"adjust":{"exposure":-2},"#
            + #""components":[{"shape":{"kind":"radial","center":{"x":0.75,"y":0.2667},"rx":0.03,"ry":0.03,"angle":0,"feather":0,"invert":false}}]}]}}"#
        assertChanged(try await edited.perform("develop.merge", params: mask))
        let start = try numbers(edited.document)
        // The remove spot's source is picked at add and stored, so both carry an offset.
        XCTAssertEqual(start.count, 2 * 6 + 2, "two spots (point, offset, size, feather) and the mask's centre")

        var request: UInt64 = 100
        func check(_ label: String) async throws {
            request += 2
            let before = try await picture(engine, plainPhoto, plain, width: 400, height: 400, request: request)
            let after = try await picture(engine, editedPhoto, edited, width: 400, height: 400, request: request + 1)
            let (a, b, c) = (centroid(before) { $0 < 45 }, centroid(before) { $0 > 50 && $0 < 75 }, centroid(before) { $0 > 190 })
            // Counted near each blob only: the mask's darkened disc around C falls in B's grey band too.
            func left(_ blob: (centre: (Int, Int), count: Int), _ inside: (Double) -> Bool) -> Int {
                var n = 0
                for y in 0..<after.height { for x in 0..<after.width
                    where hypot(Double(x - blob.centre.0), Double(y - blob.centre.1)) <= 20 && inside(grey(after, x, y)) { n += 1 } }
                return n
            }
            let (aLeft, bLeft) = (left(a) { $0 < 45 }, left(b) { $0 > 50 && $0 < 75 })
            let markBefore = mean(before, around: c.centre, from: 0, to: 3)
            let markAfter = mean(after, around: c.centre, from: 0, to: 3)
            let aroundMark = abs(mean(after, around: c.centre, from: 26, to: 34) - mean(before, around: c.centre, from: 26, to: 34))
            print("TURN \(label): \(after.width)x\(after.height), A \(a) left \(aLeft), B \(b) left \(bLeft), "
                  + "mark C \(c) \(markBefore) -> \(markAfter), change around it \(aroundMark)")
            XCTAssertGreaterThan(a.count, 50, "\(label): blob A is in the picture")
            XCTAssertGreaterThan(b.count, 50, "\(label): blob B is in the picture")
            XCTAssertGreaterThan(c.count, 50, "\(label): mark C is in the picture")
            XCTAssertEqual(aLeft, 0, "\(label): the manual-source heal still covers blob A at \(a.centre)")
            XCTAssertEqual(bLeft, 0, "\(label): the automatic-source spot still covers blob B at \(b.centre)")
            XCTAssertLessThan(markAfter, markBefore - 60, "\(label): the mask still darkens mark C at \(c.centre)")
            XCTAssertLessThan(aroundMark, 3, "\(label): and only there")
        }
        func turn(_ t: EditSession.Turn) async throws {
            assertChanged(try await plain.turn(t))
            assertChanged(try await edited.turn(t))
        }

        try await check("as opened")
        try await turn(.right)
        try await check("right")
        XCTAssertNotEqual(try numbers(edited.document), start, "a quarter turn moves them")
        try await turn(.left)
        try await check("right then left")
        try await turn(.left)
        try await check("left")
        try await turn(.right)
        for n in 1...4 {
            try await turn(.right)
            try await check("full circle, turn \(n)")
        }
        for (got, want) in zip(try numbers(edited.document), start) {
            XCTAssertEqual(got, want, accuracy: 1e-9, "four turns give back the start")
        }
        let beforeFlip = edited.spots
        try await turn(.flipHorizontal)
        XCTAssertEqual(edited.spots, beforeFlip, "a flip does not move the stored spots")
        try await check("flipped")
    }

    // MARK: Undo, save and reopen

    func testEverySpotCommandAndADragIsOneUndoStepAndSpotsRoundTripThroughTheSidecar() async throws {
        let url = try blemish()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let opened = session.document
        XCTAssertEqual(session.spots, [])

        var steps = [opened]
        assertChanged(try await session.perform("spot.add", params: Self.heal))
        steps.append(session.document)
        XCTAssertEqual(session.spots.count, 1)
        let added = try XCTUnwrap(session.spots[0])
        XCTAssertEqual(added.mode, .heal)
        XCTAssertEqual(added.size, 0.03)
        XCTAssertEqual(added.sourceOffset, CGPoint(x: 0.15, y: 0))

        assertChanged(try await session.moveSpot(0, to: CGPoint(x: 0.4, y: 0.45)))
        steps.append(session.document)
        assertChanged(try await session.perform("spot.update", params: #"{"index":0,"size":0.05}"#))
        steps.append(session.document)

        // A drag: many moves, one step, ending exactly at the last pointer.
        let drag = session.beginCommandGesture()
        for point in [CGPoint(x: 0.42, y: 0.46), CGPoint(x: 0.47, y: 0.5), CGPoint(x: 0.55, y: 0.52)] {
            assertChanged(try await session.moveSpot(0, to: point, in: drag))
        }
        session.endCommandGesture(drag)
        steps.append(session.document)
        let moved = try XCTUnwrap(session.spots[0])
        XCTAssertEqual(try XCTUnwrap(moved.centre).x, 0.55, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(moved.centre).y, 0.52, accuracy: 1e-12)
        XCTAssertEqual(moved.sourceOffset, added.sourceOffset, "the source goes with the spot")

        assertChanged(try await session.perform("spot.add", params: #"{"mode":"clone","points":[[0.2,0.2]],"source":[0,0.1]}"#))
        steps.append(session.document)
        assertChanged(try await session.perform("spot.delete", params: #"{"index":0}"#))
        steps.append(session.document)
        XCTAssertEqual(session.spots.map { $0?.mode }, [.clone])

        for step in steps.dropLast().reversed() {
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.document, step)
        }
        XCTAssertFalse(session.undo(), "back at the photo as opened")
        for step in steps.dropFirst() {
            XCTAssertTrue(session.redo())
            XCTAssertEqual(session.document, step)
        }

        // A slider edit on top keeps the spots, and the save writes them through SidecarWriter.
        let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 0.3) }
        let spots = session.spots
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let sidecar = folder.appending(path: "blemish.xmp")
        let written = try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)
        XCTAssertEqual(HealSpot.spots(inSettings: written), spots)
        XCTAssertEqual(try object(written).value(forKeyPath: "light.exposure") as? Double, 0.3)

        // Reopened from disk in a new engine: the same spots.
        let fresh = try self.engine()
        let again = try await self.session(url, engine: fresh)
        XCTAssertEqual(again.spots, spots)
        XCTAssertEqual(try object(again.document)["spots"] as? NSArray, try object(written)["spots"] as? NSArray)
    }

    func testRefusedSpotCommandsChangeNothing() async throws {
        let url = try blemish()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        assertChanged(try await session.perform("spot.add", params: Self.heal))
        let document = session.document
        for (command, params) in [("spot.update", #"{"size":0.1}"#), ("spot.delete", "{}"), ("spot.select", #"{"index":0}"#),
                                  ("spot.findDust", "{}"), ("spot.findBlemishes", "{}")] {
            do {
                try await session.perform(command, params: params)
                XCTFail("\(command) was let through")
            } catch {}
            XCTAssertEqual(session.document, document, command)
        }
        assertUnchanged(try await session.moveSpot(4, to: CGPoint(x: 0.5, y: 0.5)), "no such spot")
        XCTAssertEqual(session.document, document)
    }
}
