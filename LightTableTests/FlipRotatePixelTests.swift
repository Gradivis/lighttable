//
//  FlipRotatePixelTests.swift
//  LightTableTests
//
//  Rotate left and right on a mirrored photo, proven by pixels: for every flip state (none, horizontal, vertical, both)
//  and both turns, the picture after the turn is the picture before it turned a quarter turn, clockwise for right and
//  anticlockwise for left, on screen. The same holds with a crop, a straightened crop, an aspect lock, a mask and a spot
//  on a recognisable feature. Headless, on a made-up grey picture in this run's own temporary folder (nothing deleted,
//  nothing of his read), through the loupe's render path.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class FlipRotatePixelTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var engine: EmbeddedRenderEngine!

    private let width = 600
    private let height = 400

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFlipRotate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    private var shoot: URL { root.appending(path: "shoot", directoryHint: .isDirectory) }

    // MARK: The picture and its edits

    /// A gradient with four different corners and a black disc at (0.25, 0.3), radius 30 pixels: the feature the spot covers.
    private func value(_ x: Int, _ y: Int) -> UInt8 {
        let (dx, dy) = (x - 150, y - 120)
        if dx * dx + dy * dy <= 30 * 30 { return 0 }
        return UInt8(60 + 120 * x / width + 60 * y / height)
    }

    private struct Flips: CustomStringConvertible {
        var h: Bool
        var v: Bool
        var description: String { "flip_h \(h) flip_v \(v)" }
        static let all = [Flips(h: false, v: false), Flips(h: true, v: false), Flips(h: false, v: true), Flips(h: true, v: true)]
    }

    private enum Scene: String, CaseIterable {
        case plain, crop, straightened, lock, mask, spot, maskStraightened, spotStraightened

        /// The partial `lc:settings` its sidecar carries, nil for none.
        var settings: String? {
            switch self {
            case .mask, .maskStraightened:
                return #"{"masks":[{"id":1,"name":"mark","visible":true,"on_photo":true,"adjust":{"exposure":-4},"components":[{"shape":{"kind":"radial","center":{"x":0.75,"y":0.65},"rx":0.08,"ry":0.08,"angle":0,"feather":0,"invert":false}}]}]}"#
            default:
                return nil
            }
        }
    }

    private func picture(_ name: String, settings: String?) throws -> URL {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = value(x, y) } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = shoot.appending(path: "\(name).png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        if let settings {
            let xmp = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:lc="http://ns.lightcraft.app/lc/1.0/"><lc:settings>"#
                + settings + "</lc:settings></rdf:Description></rdf:RDF></x:xmpmeta>"
            try Data(xmp.utf8).write(to: shoot.appending(path: "\(name).xmp"))
        }
        return url
    }

    private func session(_ scene: Scene, _ flips: Flips) async throws -> (EditSession, URL) {
        let original = try picture("\(scene.rawValue)-\(flips.h ? "h" : "")\(flips.v ? "v" : "")", settings: scene.settings)
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        switch scene {
        case .crop: try await session.perform("crop.set", params: #"{"rect":[0.1,0.15,0.8,0.9]}"#)
        case .straightened: try await session.perform("crop.set", params: #"{"rect":[0.15,0.2,0.7,0.85],"angle":5}"#)
        case .lock:
            try await session.perform("crop.set", params: #"{"rect":[0.1,0.15,0.8,0.9]}"#)
            try await session.pickShape(.fourFive)
        case .spot, .spotStraightened:
            if scene == .spotStraightened { try await session.perform("crop.set", params: #"{"rect":[0.05,0.1,0.9,0.9],"angle":5}"#) }
            // A clone over the black disc, radius 0.08 of the long edge (48 px), from plain gradient below and to the right.
            let added = try await session.perform("spot.add", params: #"{"mode":"clone","points":[[0.25,0.3]],"size":0.08,"feather":0,"source":[0.3,0.3]}"#)
            XCTAssertTrue(added)
        case .maskStraightened: try await session.perform("crop.set", params: #"{"rect":[0.05,0.1,0.9,0.9],"angle":5}"#)
        default: break
        }
        if flips.h { try await session.turn(.flipHorizontal) }
        if flips.v { try await session.turn(.flipVertical) }
        return (session, original)
    }

    // MARK: Renders and their comparison

    private struct Picture {
        var width: Int
        var height: Int
        var red: [UInt8]

        /// The mean of the pixels whose centres are inside the normalised rectangle u0...u1, v0...v1.
        func mean(_ u0: Double, _ v0: Double, _ u1: Double, _ v1: Double) -> Double {
            let xs = Int((u0 * Double(width)).rounded())..<max(Int((u1 * Double(width)).rounded()), Int((u0 * Double(width)).rounded()) + 1)
            let ys = Int((v0 * Double(height)).rounded())..<max(Int((v1 * Double(height)).rounded()), Int((v0 * Double(height)).rounded()) + 1)
            var sum = 0.0
            for y in ys { for x in xs { sum += Double(red[min(y, height - 1) * width + min(x, width - 1)]) } }
            return sum / Double(xs.count * ys.count)
        }
    }

    private var requests: UInt64 = 0

    private func render(_ session: EditSession, _ original: URL) async throws -> Picture {
        let photo = try await engine.open(original)
        try await engine.setEdits(session.renderArguments, of: photo)
        requests += 1
        let seen = try await engine.render(RenderRequest(photo: photo, width: 360, height: 360, requestID: requests), priority: .editor)
        let bytes = [UInt8](seen.rgba)
        var red = [UInt8](repeating: 0, count: seen.width * seen.height)
        for y in 0..<seen.height { for x in 0..<seen.width { red[y * seen.width + x] = bytes[y * seen.stride + x * 4] } }
        return Picture(width: seen.width, height: seen.height, red: red)
    }

    private static let blocks = 20

    /// The largest difference, over a 20 x 20 grid of blocks of `after`, between each block and the block of `before` a
    /// quarter turn puts there: clockwise after(u, v) = before(v, 1 - u), anticlockwise after(u, v) = before(1 - v, u).
    private func turnDifference(_ before: Picture, _ after: Picture, clockwise: Bool) -> Double {
        let n = Double(Self.blocks)
        var worst = 0.0
        for j in 0..<Self.blocks { for i in 0..<Self.blocks {
            let (u0, u1, v0, v1) = (Double(i) / n, Double(i + 1) / n, Double(j) / n, Double(j + 1) / n)
            let there = clockwise ? before.mean(v0, 1 - u1, v1, 1 - u0) : before.mean(1 - v1, u0, 1 - v0, u1)
            worst = max(worst, abs(after.mean(u0, v0, u1, v1) - there))
        } }
        return worst
    }

    /// The largest block difference between two pictures of the same frame.
    private func difference(_ a: Picture, _ b: Picture) -> Double {
        let n = Double(Self.blocks)
        var worst = 0.0
        for j in 0..<Self.blocks { for i in 0..<Self.blocks {
            let (u0, u1, v0, v1) = (Double(i) / n, Double(i + 1) / n, Double(j) / n, Double(j + 1) / n)
            worst = max(worst, abs(a.mean(u0, v0, u1, v1) - b.mean(u0, v0, u1, v1)))
        } }
        return worst
    }

    private func storedFlips(of session: EditSession) throws -> (Bool, Bool) {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(session.document).utf8)) as? [String: Any])
        let crop = object["crop"] as? [String: Any]
        return ((crop?["flip_h"] as? Bool) ?? false, (crop?["flip_v"] as? Bool) ?? false)
    }

    // MARK: The checks

    /// Turns `scene` right and left under every flip state and checks the pixels, the size and the one undo step.
    private func assertTurns(_ scene: Scene, line: UInt = #line) async throws {
        for flips in Flips.all {
            let label = "\(scene) \(flips)"
            let (session, original) = try await session(scene, flips)
            let before = try await render(session, original)
            let held = session.document
            let lockBefore = CropFrame.shapeLock(of: held)
            if scene == .lock { XCTAssertNotNil(lockBefore, label, line: line) }

            for turn in [EditSession.Turn.right, .left] {
                let changed = try await session.turn(turn)
                XCTAssertTrue(changed, "\(label) \(turn)", line: line)
                let after = try await render(session, original)
                XCTAssertEqual(Double(after.width), Double(before.height), accuracy: 1, "\(label) \(turn): the width is the height before", line: line)
                XCTAssertEqual(Double(after.height), Double(before.width), accuracy: 1, "\(label) \(turn): the height is the width before", line: line)
                let off = turnDifference(before, after, clockwise: turn == .right)
                XCTAssertLessThan(off, 12, "\(label) \(turn): the picture turned a quarter turn \(turn == .right ? "clockwise" : "anticlockwise")", line: line)
                let turned = try storedFlips(of: session)
                XCTAssertEqual([turned.0, turned.1], flips.h == flips.v ? [flips.h, flips.v] : [flips.v, flips.h],
                               "\(label) \(turn): a quarter turn swaps a single flip's axis", line: line)
                if scene == .lock, let lockBefore {
                    let lock = try XCTUnwrap(CropFrame.shapeLock(of: session.document), label, line: line)
                    XCTAssertEqual([lock.w, lock.h], [lockBefore.h, lockBefore.w], "\(label) \(turn): the lock turns", line: line)
                    XCTAssertEqual(Double(after.width) / Double(after.height), Double(lock.w) / Double(lock.h), accuracy: 0.02,
                                   "\(label) \(turn): the frame keeps the lock", line: line)
                }
                XCTAssertTrue(session.undo(), label, line: line)
                XCTAssertEqual(session.document, held, "\(label) \(turn): one undo step, exact", line: line)
            }
        }
    }

    func testAPlainPhotoTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.plain) }

    func testACropTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.crop) }

    func testAStraightenedCropTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.straightened) }

    func testAnAspectLockTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.lock) }

    func testAMaskTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.mask) }

    func testASpotTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.spot) }

    func testAMaskUnderAStraightenedCropTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.maskStraightened) }

    func testASpotUnderAStraightenedCropTurnsOnScreenUnderEveryFlip() async throws { try await assertTurns(.spotStraightened) }

    /// The mask and the spot really show (else the turns above would prove nothing about them): each changes the picture.
    func testTheMaskAndTheSpotChangeThePicture() async throws {
        let (plain, plainURL) = try await session(.plain, Flips(h: true, v: false))
        let base = try await render(plain, plainURL)
        for scene in [Scene.mask, .spot] {
            let (session, original) = try await session(scene, Flips(h: true, v: false))
            let edited = try await render(session, original)
            XCTAssertGreaterThan(difference(base, edited), 40, "\(scene) shows")
        }
    }
}
