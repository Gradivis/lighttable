//
//  RotateFlipTests.swift
//  LightTableTests
//
//  Rotate left and right, flip horizontally and vertically (the engine's own `photo.*` library commands, let through the
//  wrapper by name), proven on the linked-in engine, headless, on made-up grey pictures in this run's own temporary
//  folder (nothing is deleted, nothing of his is read): one undo step each, exact undo and redo, the inverse returns to the
//  start, the crop frame and its aspect lock turn with a rotate and stay with a flip, the save through SidecarWriter, a
//  fresh session, the geometry round trips and the exported pixels in every format.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class RotateFlipTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var engine: EmbeddedRenderEngine!

    private let width = 600
    private let height = 400

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableRotateFlip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    private var shoot: URL { root.appending(path: "shoot", directoryHint: .isDirectory) }
    private var finals: URL { root.appending(path: "Finals", directoryHint: .isDirectory) }

    // MARK: Made-up pictures and readings

    /// Four different corners: top left darkest, then bottom left, top right, bottom right brightest.
    private func corners(_ x: Int, _ y: Int) -> UInt8 { UInt8(20 + 150 * x / 600 + 60 * y / 400) }

    private func picture(_ name: String, value: (Int, Int) -> UInt8) throws -> URL {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = value(x, y) } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = shoot.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func session(_ original: URL, engine: EmbeddedRenderEngine? = nil) async throws -> EditSession {
        let engine = engine ?? self.engine!
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        return session
    }

    private func geometry(_ session: EditSession) throws -> EditGeometry {
        try XCTUnwrap(EditGeometry(settings: try XCTUnwrap(session.document), source: CGSize(width: width, height: height)))
    }

    private func object(_ text: String?) throws -> NSMutableDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8), options: .mutableContainers) as? NSMutableDictionary)
    }

    private func orientation(_ session: EditSession) throws -> String? { try object(session.document)["orientation"] as? String }

    private func assertRect(_ session: EditSession, _ want: [Double], _ label: String, line: UInt = #line) {
        let got = CropFrame.rect(of: session.document)
        for (i, name) in ["x0", "y0", "x1", "y1"].enumerated() {
            XCTAssertEqual(got[i], want[i], accuracy: 1e-6, "\(label): \(name) of \(got)", line: line)
        }
    }

    private func image(_ url: URL) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
    }

    private func srgb(_ image: CGImage) throws -> [UInt8] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 0, to: px.count, by: 4).map { px[$0] }
    }

    /// The four corners of an exported picture (a patch well inside each), top left, top right, bottom left, bottom right.
    private func cornerValues(_ image: CGImage) throws -> [Double] {
        let px = try srgb(image)
        func patch(_ u: Double, _ v: Double) -> Double {
            let (cx, cy) = (Int(u * Double(image.width)), Int(v * Double(image.height)))
            var sum = 0.0
            for dy in -2...2 { for dx in -2...2 { sum += Double(px[(cy + dy) * image.width + cx + dx]) } }
            return sum / 25
        }
        return [patch(0.1, 0.1), patch(0.9, 0.1), patch(0.1, 0.9), patch(0.9, 0.9)]
    }

    /// The positions from darkest to brightest.
    private func ranking(_ values: [Double]) -> [Int] { values.indices.sorted { values[$0] < values[$1] } }

    /// The source's corners [TL, TR, BL, BR] are about 20, 170, 80, 230 in brightness: where each lands after a turn or a flip.
    /// Only their order is asserted, never the values.
    private static let source = [20.0, 170, 80, 230]
    private static func expected(_ turn: EditSession.Turn) -> [Double] {
        let (tl, tr, bl, br) = (source[0], source[1], source[2], source[3])
        switch turn {
        case .right: return [bl, tl, br, tr]
        case .left: return [tr, br, tl, bl]
        case .flipHorizontal: return [tr, tl, br, bl]
        case .flipVertical: return [bl, br, tl, tr]
        }
    }

    // MARK: 1. One undo step, exact undo and redo, the inverse returns to the start

    func testEachTurnIsOneUndoStepAndFourRotatesOrTwoFlipsReturnToTheStart() async throws {
        let session = try await session(try picture("STEPS.jpg", value: corners))
        let opened = session.document
        for turn in EditSession.Turn.allCases {
            let changed = try await session.turn(turn)
            XCTAssertTrue(changed, "\(turn)")
            let after = session.document
            XCTAssertNotEqual(after, opened, "\(turn) changed the document")
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.document, opened, "\(turn): one undo is exact")
            XCTAssertFalse(session.canUndo, "\(turn) was one step")
            XCTAssertTrue(session.redo())
            XCTAssertEqual(session.document, after, "\(turn): redo is exact")
            XCTAssertTrue(session.undo())
        }

        for _ in 1...4 { try await session.turn(.right) }
        XCTAssertEqual(session.document, opened, "four right turns are the start")
        for _ in 1...4 { try await session.turn(.left) }
        XCTAssertEqual(session.document, opened, "four left turns are the start")
        try await session.turn(.right)
        try await session.turn(.left)
        XCTAssertEqual(session.document, opened, "right then left is the start")
        for turn in [EditSession.Turn.flipHorizontal, .flipVertical] {
            try await session.turn(turn)
            XCTAssertNotEqual(session.document, opened)
            try await session.turn(turn)
            XCTAssertEqual(session.document, opened, "\(turn) twice is the start")
        }
        XCTAssertEqual(try orientation(session), "Normal")
    }

    func testTheOrientationAndTheFlipsAreWhatTheDocumentSays() async throws {
        let session = try await session(try picture("FIELDS.jpg", value: corners))
        try await session.turn(.right)
        XCTAssertEqual(try orientation(session), "Rotate90")
        XCTAssertEqual(try geometry(session).oriented, CGSize(width: height, height: width), "the oriented size turns")
        try await session.turn(.right)
        XCTAssertEqual(try orientation(session), "Rotate180")
        try await session.turn(.left)
        try await session.turn(.left)
        try await session.turn(.left)
        XCTAssertEqual(try orientation(session), "Rotate270")
        try await session.turn(.flipHorizontal)
        XCTAssertTrue(try geometry(session).flipH)
        XCTAssertFalse(try geometry(session).flipV)
        try await session.turn(.flipVertical)
        XCTAssertTrue(try geometry(session).flipV)
        XCTAssertEqual(try orientation(session), "Rotate270", "a flip leaves the rotation")
    }

    // MARK: 2. The crop frame, its lock and the straighten under a turn

    func testARotateTurnsTheCropAndItsLockAndAFlipLeavesThem() async throws {
        let session = try await session(try picture("FRAME.jpg", value: corners))
        try await session.perform("crop.set", params: #"{"rect":[0.1,0.2,0.6,0.9],"angle":5}"#)
        try await session.pickShape(.fourFive)
        let before = session.document
        let rect = CropFrame.rect(of: before)
        let lock = try XCTUnwrap(CropFrame.shapeLock(of: before))

        try await session.turn(.right)
        assertRect(session, [1 - rect[3], rect[0], 1 - rect[1], rect[2]], "turned right")
        let swapped = try XCTUnwrap(CropFrame.shapeLock(of: session.document))
        XCTAssertEqual([swapped.w, swapped.h], [lock.h, lock.w], "the lock's width and height turn with the photo")
        let turned = try geometry(session)
        XCTAssertEqual(turned.angle, 5, "the straighten stays")
        for corner in [CGPoint(x: 0.0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)] {
            let r = turned.cropInStraightened
            let p = turned.oriented(fromStraightened: CGPoint(x: r.minX + corner.x * r.width, y: r.minY + corner.y * r.height))
            XCTAssertTrue(p.x > -0.5 && p.x < turned.oriented.width + 0.5 && p.y > -0.5 && p.y < turned.oriented.height + 0.5, "inside the turned photo: \(p)")
        }

        try await session.turn(.flipHorizontal)
        try await session.turn(.flipVertical)
        assertRect(session, [1 - rect[3], rect[0], 1 - rect[1], rect[2]], "flips leave the rect")
        XCTAssertEqual(CropFrame.shapeLock(of: session.document).map { [$0.w, $0.h] }, [lock.h, lock.w], "and the lock")
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.undo())

        try await session.turn(.left)
        assertRect(session, rect, "right then left")
        XCTAssertEqual(CropFrame.shapeLock(of: session.document).map { [$0.w, $0.h] }, [lock.w, lock.h])
        XCTAssertEqual(try geometry(session).angle, 5)
    }

    func testTheGeometryRoundTripsHoldAfterEveryTurn() async throws {
        let session = try await session(try picture("ROUND.jpg", value: corners))
        try await session.perform("crop.set", params: #"{"rect":[0.15,0.2,0.7,0.85],"angle":-7}"#)
        for turn in EditSession.Turn.allCases + [.right] {
            try await session.turn(turn)
            let g = try geometry(session)
            let r = g.cropInStraightened
            for p in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.minY)] {
                let back = g.straightened(fromOriented: g.oriented(fromStraightened: p))
                XCTAssertEqual(back.x, p.x, accuracy: 1e-6, "\(turn)")
                XCTAssertEqual(back.y, p.y, accuracy: 1e-6, "\(turn)")
            }
            let size = CGSize(width: r.width, height: r.height)
            for source in [CGPoint(x: 300, y: 200), CGPoint(x: 250, y: 180)] {
                let there = g.output(fromSource: source, size: size)
                let back = g.source(fromOutput: there, size: size)
                XCTAssertEqual(back.x, source.x, accuracy: 1e-6, "\(turn)")
                XCTAssertEqual(back.y, source.y, accuracy: 1e-6, "\(turn)")
            }
            XCTAssertGreaterThan(r.width, 0)
            XCTAssertLessThanOrEqual(r.maxX, g.oriented.width + 1e-6, "\(turn): the crop still fits the oriented photo")
        }
    }

    // MARK: 2b. A refused turn says so

    func testARefusedTurnShowsTheSentenceChangesNothingAndTheSentenceClears() async throws {
        let refusedPhoto = try picture("REFUSED.jpg", value: corners)
        let sidecar = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
          crs:HasCrop="True" crs:CropTop="0.1" crs:CropLeft="0.2" crs:CropBottom="0.9" crs:CropRight="0.8" crs:CropAngle="tilted"/>
        </rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """
        try Data(sidecar.utf8).write(to: shoot.appending(path: "REFUSED.xmp"))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue).withLightroomCropGates()
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(refusedPhoto, catalogue: catalogue, environment: environment) { true }
        let refused = try XCTUnwrap(opened)
        _ = await refused.settledCropRefusal()
        XCTAssertFalse(refused.cropEditsAllowed)
        let held = refused.document

        let tool = CropToolModel()
        XCTAssertNil(tool.turnMessage)
        for turn in EditSession.Turn.allCases {
            await tool.turn(turn, on: refused)
            XCTAssertEqual(tool.turnMessage, EditWords.cropFromLightroom, "\(turn) says why")
            XCTAssertEqual(refused.document, held, "\(turn) changed nothing")
            XCTAssertFalse(refused.canUndo, "\(turn) left no undo step")
        }

        let fine = try await session(try picture("FINE.jpg", value: corners))
        await tool.turn(.right, on: fine)
        XCTAssertNil(tool.turnMessage, "the next turn that works clears it")
        XCTAssertEqual(try orientation(fine), "Rotate90")

        await tool.turn(.left, on: refused)
        XCTAssertNotNil(tool.turnMessage)
        tool.close()
        XCTAssertNil(tool.turnMessage, "closing the tool clears it")
    }

    // MARK: 3. Save, then a fresh session

    func testTheTurnsAreSavedThroughTheSidecarWriterAndAFreshSessionShowsTheSame() async throws {
        let original = try picture("SAVE.jpg", value: corners)
        let originalBytes = try Data(contentsOf: original)
        let session = try await session(original)
        try await session.perform("crop.set", params: #"{"rect":[0.1,0.2,0.7,0.9]}"#)
        try await session.turn(.right)
        try await session.turn(.flipHorizontal)
        try await session.turn(.flipVertical)
        let held = session.document
        await session.save()
        XCTAssertEqual(session.saving, .saved)

        let sidecar = shoot.appending(path: "SAVE.xmp")
        let written = try object(SidecarReader.read(sidecar)?.lcSettings)
        XCTAssertEqual(written["orientation"] as? String, "Rotate90")
        let crop = try XCTUnwrap(written["crop"] as? NSDictionary)
        XCTAssertEqual(crop["flip_h"] as? Bool, true)
        XCTAssertEqual(crop["flip_v"] as? Bool, true)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes, "the original is untouched")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path).sorted(), ["SAVE.jpg", "SAVE.xmp"], "only the sidecar was written")
        _ = await session.close()

        let fresh = try EmbeddedRenderEngine(configFolder: root.appending(path: "config2", directoryHint: .isDirectory))
        let reopened = try await self.session(original, engine: fresh)
        XCTAssertEqual(try orientation(reopened), "Rotate90")
        let g = try geometry(reopened)
        XCTAssertTrue(g.flipH)
        XCTAssertTrue(g.flipV)
        XCTAssertEqual(CropFrame.rect(of: reopened.document), CropFrame.rect(of: held))
        XCTAssertFalse(reopened.hasUnsavedEdits)
        XCTAssertFalse(reopened.canUndo)
    }

    // MARK: 4. Export

    func testTheExportComesOutTurnedAndFlippedAtTheRightSizeInEveryFormat() async throws {
        let formats: [(ExportSettings, String)] = [
            (ExportSettings(), "jpg"), (ExportSettings(format: .png), "png"), (ExportSettings(format: .tiff, bitDepth: 8), "tif"),
        ]
        let plain = try picture("PLAIN.jpg", value: corners)
        let start = try await session(plain)
        let baseline = try cornerValues(try await exported(start, plain, ExportSettings(), "PLAIN-base.jpg"))
        XCTAssertEqual(ranking(baseline), ranking(Self.source), "the fixture reads as 20, 170, 80, 230 in rank")

        for turn in EditSession.Turn.allCases {
            let name = "\(turn)".prefix(6)
            let original = try picture("T-\(name).jpg", value: corners)
            let session = try await session(original)
            try await session.turn(turn)
            await session.save()
            XCTAssertEqual(session.saving, .saved)
            for (settings, ext) in formats {
                let made = try await exported(session, original, settings, "T-\(name).\(ext)")
                let turnsAxes = turn == .left || turn == .right
                XCTAssertEqual([made.width, made.height], turnsAxes ? [height, width] : [width, height], "\(turn) \(ext): the size")
                XCTAssertEqual(ranking(try cornerValues(made)), ranking(Self.expected(turn)), "\(turn) \(ext): the pixels are where the turn puts them")
            }
        }
    }

    private func exported(_ session: EditSession, _ original: URL, _ settings: ExportSettings, _ name: String) async throws -> CGImage {
        if session.hasUnsavedEdits { await session.save() }
        let target = finals.appending(path: name)
        let result = await EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: []).export(original, to: target, expecting: nil)
        XCTAssertEqual(result, .done, name)
        return try image(target)
    }
}
