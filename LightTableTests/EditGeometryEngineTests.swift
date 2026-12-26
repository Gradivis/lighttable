//
//  EditGeometryEngineTests.swift
//  LightTableTests
//
//  Crop slice (a), step 1 ("Crop slice (a) step 1"): EditGeometry checked against the
//  linked-in engine's own pictures. The source is a made-up grey PNG whose brightness rises along one axis, rendered
//  once untouched (the reference: brightness to source position) and once with a crop, straighten, orientation and
//  flips; the brightness at an output pixel then says which source position the engine drew there, to compare with
//  `EditGeometry.source(fromOutput:)`. Nothing here is a photo of his: every file is made in this run's own temporary
//  folder and nothing is deleted. Also the two upstream checks (#2687 sign of a Lightroom sidecar's CropAngle, #3313 a
//  CR2's crop), on a made-up Lightroom-format sidecar and a copy of the approved raw sample (skipped where it is missing).
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class EditGeometryEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var engine: EmbeddedRenderEngine!

    private let width = 400
    private let height = 300

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableCropGeometry/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
    }

    // MARK: Made-up pictures

    /// A grey PNG, `value(x, y)` per pixel, so the engine's own tone curve is the only thing between it and the render.
    private func makePNG(_ name: String, value: (Int, Int) -> UInt8) throws -> URL {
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

    private func object(_ text: String) throws -> NSMutableDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8), options: .mutableContainers) as? NSMutableDictionary)
    }

    private func text(_ object: NSDictionary) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func grey(_ image: RenderedImage, _ x: Int, _ y: Int) -> Double {
        var sum = 0.0
        var count = 0.0
        for dy in -1...1 { for dx in -1...1 {
            let (px, py) = (min(max(x + dx, 0), image.width - 1), min(max(y + dy, 0), image.height - 1))
            sum += Double(image.rgba[py * image.stride + px * 4])
            count += 1
        } }
        return sum / count
    }

    /// The source position (continuous, along one axis) whose reference brightness is `value`.
    private func position(of value: Double, in table: [Double]) -> Double {
        guard let first = table.first, let last = table.last else { return 0 }
        if value <= first { return 0.5 }
        if value >= last { return Double(table.count) - 0.5 }
        for i in 1..<table.count where table[i] >= value {
            let span = table[i] - table[i - 1]
            let fraction = span > 0 ? (value - table[i - 1]) / span : 1
            return Double(i - 1) + 0.5 + fraction
        }
        return Double(table.count) - 0.5
    }

    /// One axis of the picture: a photo whose brightness is the position along it, and its untouched render.
    private struct Axis {
        var photo: PhotoID
        var table: [Double]
    }

    private func axis(_ name: String, along x: Bool) async throws -> Axis {
        let w = Double(width - 1), h = Double(height - 1)
        let url = try makePNG(name) { px, py in UInt8(40 + 175 * (x ? Double(px) / w : Double(py) / h)) }
        let photo = try await engine.open(url)
        let image = try await engine.render(RenderRequest(photo: photo, width: width, height: height, requestID: 1))
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, height)
        let table = (0..<(x ? width : height)).map { grey(image, x ? $0 : width / 2, x ? height / 2 : $0) }
        for i in 1..<table.count { XCTAssertGreaterThanOrEqual(table[i] + 1.5, table[i - 1], "the reference rises (\(name) \(i))") }
        return Axis(photo: photo, table: table)
    }

    private struct Framing {
        var orientation = "Normal"
        var rect = (x0: 0.0, y0: 0.0, x1: 1.0, y1: 1.0)
        var angle = 0.0
        var flipH = false
        var flipV = false
    }

    private func document(_ framing: Framing, base: String) throws -> String {
        let settings = try object(base)
        settings["orientation"] = framing.orientation
        settings["crop"] = [
            "geometry": ["rect": ["x0": framing.rect.x0, "y0": framing.rect.y0, "x1": framing.rect.x1, "y1": framing.rect.y1], "angle": framing.angle],
            "aspect": NSNull(), "flip_h": framing.flipH, "flip_v": framing.flipV,
        ] as [String: Any]
        return try text(settings)
    }

    /// The worst distance, in source pixels, between where EditGeometry says an output pixel came from and where the
    /// engine's picture says it did, over a grid of output pixels that come from inside the photo.
    private func worstError(_ framing: Framing, geometry: EditGeometry? = nil, sampled: inout Int) async throws -> Double {
        let across = try await axis("across.png", along: true)
        let down = try await axis("down.png", along: false)
        let base = try await engine.settings(of: across.photo)
        let document = try document(framing, base: base)
        try await engine.setEdits(values: [:], document: document, of: across.photo)
        try await engine.setEdits(values: [:], document: document, of: down.photo)
        let a = try await engine.render(RenderRequest(photo: across.photo, width: 2000, height: 2000, requestID: 2))
        let d = try await engine.render(RenderRequest(photo: down.photo, width: 2000, height: 2000, requestID: 2))
        XCTAssertEqual(a.width, d.width)
        XCTAssertEqual(a.height, d.height)
        let model = try geometry ?? XCTUnwrap(EditGeometry(settings: document, source: CGSize(width: width, height: height)))
        let size = CGSize(width: a.width, height: a.height)
        var worst = 0.0
        for fx in stride(from: 0.1, through: 0.9, by: 0.1) { for fy in stride(from: 0.1, through: 0.9, by: 0.1) {
            let (i, j) = (Int(fx * size.width), Int(fy * size.height))
            let expected = model.source(fromOutput: CGPoint(x: Double(i) + 0.5, y: Double(j) + 0.5), size: size)
            guard expected.x > 12, expected.x < Double(width) - 12, expected.y > 12, expected.y < Double(height) - 12 else { continue }
            let drawn = CGPoint(x: position(of: grey(a, i, j), in: across.table), y: position(of: grey(d, i, j), in: down.table))
            worst = max(worst, hypot(drawn.x - expected.x, drawn.y - expected.y))
            sampled += 1
        } }
        return worst
    }

    private let tolerance = 2.5

    private func assertAgrees(_ framing: Framing, _ label: String) async throws {
        var sampled = 0
        let worst = try await worstError(framing, sampled: &sampled)
        print(String(format: "MEASURE %@: worst %.2f source px over %d points", label, worst, sampled))
        XCTAssertGreaterThan(sampled, 15, "\(label): enough points came from inside the photo")
        XCTAssertLessThan(worst, tolerance, "\(label): EditGeometry and the engine's picture differ by \(worst) source pixels")
    }

    // MARK: Straighten sign, crop rectangle, flips, orientation

    func testACropWithNoAngleLandsWhereEditGeometrySaysAndTheHarnessSeesAWrongOne() async throws {
        var framing = Framing()
        framing.rect = (0.1, 0.3, 0.6, 0.8)
        try await assertAgrees(framing, "crop only")
    }

    func testAPositiveStraightenTurnsTheWayEditGeometrySays() async throws {
        var framing = Framing()
        framing.rect = (0.1, 0.3, 0.6, 0.8)
        framing.angle = 8
        try await assertAgrees(framing, "angle +8")
        framing.angle = -12
        try await assertAgrees(framing, "angle -12")
    }

    func testTheHarnessCanTellTheStraightenSignApart() async throws {
        var framing = Framing()
        framing.rect = (0.1, 0.3, 0.6, 0.8)
        framing.angle = 8
        let base = try XCTUnwrap(EditGeometry(settings: try document(framing, base: "{}"), source: CGSize(width: width, height: height)))
        var wrong = base
        wrong.angle = -8
        var sampled = 0
        let worst = try await worstError(framing, geometry: wrong, sampled: &sampled)
        XCTAssertGreaterThan(worst, 8, "the opposite sign is far off, so agreement above means the sign is right")
    }

    func testFlipsAreOnTheOutputAfterTheCrop() async throws {
        for (h, v) in [(true, false), (false, true), (true, true)] {
            var framing = Framing()
            framing.rect = (0.1, 0.3, 0.6, 0.8)
            framing.angle = 6
            framing.flipH = h
            framing.flipV = v
            try await assertAgrees(framing, "flip h:\(h) v:\(v)")
        }
    }

    func testEveryOrientationBeforeTheStraightenAndCrop() async throws {
        for orientation in EditGeometry.Orientation.allCases {
            var framing = Framing()
            framing.orientation = orientation.rawValue
            framing.rect = (0.1, 0.25, 0.65, 0.8)
            framing.angle = -7
            try await assertAgrees(framing, "orientation \(orientation.rawValue)")
        }
    }

    func testRotateFlipStraightenAndCropTogether() async throws {
        var framing = Framing()
        framing.orientation = "Rotate90"
        framing.rect = (0.15, 0.2, 0.7, 0.75)
        framing.angle = 9
        framing.flipH = true
        framing.flipV = true
        try await assertAgrees(framing, "Rotate90 with both flips")
    }

    // MARK: #2687, a Lightroom sidecar's crs:CropAngle

    /// A sidecar as Lightroom Classic writes it (crs: attributes, no `lc:settings`), made for this test.
    private static let lightroomSidecar = #"""
    <?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        crs:Version="15.0" crs:ProcessVersion="11.0" crs:HasSettings="True"
        crs:HasCrop="True" crs:CropTop="0.1" crs:CropLeft="0.2" crs:CropBottom="0.9" crs:CropRight="0.8"
        crs:CropAngle="3" crs:CropConstrainToWarp="0" crs:Exposure2012="+0.25"/>
     </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """#

    /// The canary for the correction (docs/CROP-PLAN.md): the engine at this pin still reads a Lightroom crop as stored.
    /// When a pin bump fixes #2687 upstream this fails, and LightroomCropReading must then be removed, or the crop is
    /// turned twice.
    func testTheEngineStillReadsALightroomCropAsStored() async throws {
        let url = try makePNG("lr.png") { x, _ in UInt8(x % 200) }
        try Data(Self.lightroomSidecar.utf8).write(to: folder.appending(path: "lr.xmp"))
        let read = try object(try await engine.engineLook(of: url))
        XCTAssertEqual(read.value(forKeyPath: "crop.geometry.angle") as? Double, 3, "3 in, 3 out: not turned the other way (#2687)")
        XCTAssertEqual(read.value(forKeyPath: "crop.geometry.rect.x0") as? Double, 0.2, "the corners as stored, not mapped through the angle")
        XCTAssertEqual(read.value(forKeyPath: "crop.geometry.rect.y0") as? Double, 0.1)
        XCTAssertEqual(read.value(forKeyPath: "crop.geometry.rect.x1") as? Double, 0.8)
        XCTAssertEqual(read.value(forKeyPath: "crop.geometry.rect.y1") as? Double, 0.9)
        XCTAssertEqual(read.value(forKeyPath: "light.exposure") as? Double, 0.25, "the rest of the sidecar is read")
    }

    /// What Lightroom's crs values mean, in the stored image's pixels: the crop's top-left corner at (Left, Top), its
    /// bottom-right at (Right, Bottom), its top edge turned by CropAngle (y down; the sign Lightroom's own export pins,
    /// LightroomCropTests). Output fraction (u, v) of the picture is this source point.
    private func lightroomSource(u: Double, v: Double) -> CGPoint {
        let (left, top, right, bottom, angle) = (0.2 * Double(width), 0.1 * Double(height), 0.8 * Double(width), 0.9 * Double(height), 3 * Double.pi / 180)
        let (e1, e2) = ((cos(angle), sin(angle)), (-sin(angle), cos(angle)))
        let (dx, dy) = (right - left, bottom - top)
        let (w, h) = (dx * e1.0 + dy * e1.1, dx * e2.0 + dy * e2.1)
        return CGPoint(x: left + u * w * e1.0 + v * h * e2.0, y: top + u * w * e1.1 + v * h * e2.1)
    }

    /// The worst distance, in source pixels, between where Lightroom's crop puts an output pixel and where the engine drew it.
    private func worstFromLightroom(_ a: RenderedImage, _ d: RenderedImage, across: Axis, down: Axis, sampled: inout Int) -> Double {
        var worst = 0.0
        for fx in stride(from: 0.05, through: 0.95, by: 0.1) { for fy in stride(from: 0.05, through: 0.95, by: 0.1) {
            let (i, j) = (Int(fx * Double(a.width)), Int(fy * Double(a.height)))
            let expected = lightroomSource(u: (Double(i) + 0.5) / Double(a.width), v: (Double(j) + 0.5) / Double(a.height))
            guard expected.x > 12, expected.x < Double(width) - 12, expected.y > 12, expected.y < Double(height) - 12 else { continue }
            let drawn = CGPoint(x: position(of: grey(a, i, j), in: across.table), y: position(of: grey(d, i, j), in: down.table))
            worst = max(worst, hypot(drawn.x - expected.x, drawn.y - expected.y))
            sampled += 1
        } }
        return worst
    }

    func testTheLightroomCropCorrectionDrawsTheRectangleLightroomMeant() async throws {
        let w = Double(width - 1), h = Double(height - 1)
        _ = try makePNG("across.png") { px, _ in UInt8(40 + 175 * Double(px) / w) }
        _ = try makePNG("down.png") { _, py in UInt8(40 + 175 * Double(py) / h) }
        for name in ["across", "down"] {
            try Data(Self.lightroomSidecar.utf8).write(to: folder.appending(path: "\(name).xmp"))
        }
        let a = try await engine.open(folder.appending(path: "across.png"))
        let d = try await engine.open(folder.appending(path: "down.png"))
        // The reference: the same reading (so the same tone) with the crop taken off. FIN1: the engine's own reading of
        // the Lightroom sidecar, which the photo no longer opens with.
        let acrossFile = folder.appending(path: "across.png")
        let look = try await engine.engineLook(of: acrossFile)
        let whole = try object(look)
        whole.setValue(["rect": ["x0": 0, "y0": 0, "x1": 1, "y1": 1], "angle": 0], forKeyPath: "crop.geometry")
        try await engine.setEdits(values: [:], document: try text(whole), of: a)
        try await engine.setEdits(values: [:], document: try text(whole), of: d)
        let ra = try await engine.render(RenderRequest(photo: a, width: width, height: height, requestID: 1))
        let rd = try await engine.render(RenderRequest(photo: d, width: width, height: height, requestID: 1))
        XCTAssertEqual(ra.width, width)
        let across = Axis(photo: a, table: (0..<width).map { grey(ra, $0, height / 2) })
        let down = Axis(photo: d, table: (0..<height).map { grey(rd, width / 2, $0) })
        // FIN1: the photo opens without Lightroom's crop; the correction (kept, no longer called on open) is checked here
        // on the engine's own reading.
        try await engine.setEdits(values: [:], of: a)
        let untouched = try object(try await engine.settings(of: a))
        XCTAssertEqual(untouched.value(forKeyPath: "crop.geometry.rect.x0") as? Double, 0, "opened uncropped")
        guard case let .corrected(fixed) = LightroomCropReading.outcome(LightroomCropReading.xmp(of: acrossFile, sidecar: folder.appending(path: "across.xmp")),
                                                                        document: look, photo: LightroomCropReading.photo(acrossFile)) else {
            return XCTFail("corrected")
        }
        try await engine.setEdits(values: [:], document: fixed, of: a)
        try await engine.setEdits(values: [:], document: fixed, of: d)
        let opened = try object(fixed)
        let want = LightroomCrop.normal(.init(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 3), aspect: Double(width) / Double(height))
        XCTAssertEqual(opened.value(forKeyPath: "crop.geometry.angle") as? Double ?? 0, -3, accuracy: 1e-12, "the angle turns the other way")
        for (key, value) in [("x0", want.x0), ("y0", want.y0), ("x1", want.x1), ("y1", want.y1)] {
            XCTAssertEqual(opened.value(forKeyPath: "crop.geometry.rect.\(key)") as? Double ?? -1, value, accuracy: 1e-12, key)
        }
        XCTAssertEqual(opened.value(forKeyPath: "light.exposure") as? Double, 0.25, "the rest of the reading is the engine's")

        let pa = try await engine.render(RenderRequest(photo: a, width: 2000, height: 2000, requestID: 2))
        let pd = try await engine.render(RenderRequest(photo: d, width: 2000, height: 2000, requestID: 2))
        let corner = lightroomSource(u: 1, v: 0)
        let lightroomAspect = hypot(corner.x - 80, corner.y - 30) / hypot(lightroomSource(u: 0, v: 1).x - 80, lightroomSource(u: 0, v: 1).y - 30)
        XCTAssertEqual(Double(pa.width) / Double(pa.height), lightroomAspect, accuracy: 0.005, "the frame has Lightroom's proportions")
        var sampled = 0
        let worst = worstFromLightroom(pa, pd, across: across, down: down, sampled: &sampled)
        print(String(format: "MEASURE corrected Lightroom crop: worst %.2f source px over %d points", worst, sampled))
        XCTAssertGreaterThan(sampled, 40)
        XCTAssertLessThan(worst, tolerance, "the engine draws Lightroom's rectangle")

        // The engine's own reading, drawn the same way, is far off: the harness tells the two apart.
        let asRead = try await engine.engineLook(of: folder.appending(path: "across.png"))
        try await engine.setEdits(values: [:], document: asRead, of: a)
        try await engine.setEdits(values: [:], document: asRead, of: d)
        let wa = try await engine.render(RenderRequest(photo: a, width: 2000, height: 2000, requestID: 3))
        let wd = try await engine.render(RenderRequest(photo: d, width: 2000, height: 2000, requestID: 3))
        sampled = 0
        let uncorrected = worstFromLightroom(wa, wd, across: across, down: down, sampled: &sampled)
        print(String(format: "MEASURE uncorrected Lightroom crop: worst %.2f source px over %d points", uncorrected, sampled))
        XCTAssertGreaterThan(uncorrected, 8, "uncorrected, the crop is elsewhere")
    }

    // MARK: #3313, a CR2's crop

    private func rawCopy() throws -> URL {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        let copy = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: copy)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.path)
        return copy
    }

    func testACropInLcSettingsIsAppliedAndALightroomCropIsNotByTheEmbeddedRender() async throws {
        let raw = try rawCopy()
        let photo = try await engine.open(raw)
        let whole = try await engine.render(RenderRequest(photo: photo, width: 600, height: 600, requestID: 1))
        XCTAssertEqual(whole.width, 600, "3:2 landscape, no crop")
        XCTAssertEqual(whole.height, 400)

        // lc:settings crop (the document the editor holds)
        var framing = Framing()
        framing.rect = (0.1, 0.1, 0.6, 0.9)
        try await engine.setEdits(values: [:], document: try document(framing, base: try await engine.settings(of: photo)), of: photo)
        let cropped = try await engine.render(RenderRequest(photo: photo, width: 600, height: 600, requestID: 2))
        XCTAssertEqual(Double(cropped.width) / Double(cropped.height), (0.5 * 5760) / (0.8 * 3840), accuracy: 0.01)

        // crs: crop beside the raw, no lc:settings (a Lightroom sidecar)
        await engine.closePhoto(photo)
        try fm.copyItem(at: raw, to: folder.appending(path: "IMG2.CR2"))
        let second = folder.appending(path: "IMG2.CR2")
        let handle = try FileHandle(forWritingTo: second)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        let lightroom = Self.lightroomSidecar.replacingOccurrences(of: #"crs:CropAngle="3""#, with: #"crs:CropAngle="0""#)
        try Data(lightroom.utf8).write(to: folder.appending(path: "IMG2.xmp"))
        let other = try await engine.open(second)
        let fromCrs = try await engine.render(RenderRequest(photo: other, width: 600, height: 600, requestID: 1))
        XCTAssertEqual(Double(fromCrs.width) / Double(fromCrs.height), 1.5, accuracy: 0.01, "FIN1: the crs: crop is ignored")
    }

    // MARK: Crop slice (a) step 2a: the crop tool's picture (applyCrop off)

    func testTheJobsFlagsDropApplyCropOnlyForTheCropToolAndTellTheTwoApart() {
        typealias Job = EditRenderQueue.Job
        XCTAssertEqual(Job(arguments: []).flags, [.applyCrop], "as before")
        XCTAssertEqual(Job(arguments: [], draft: true).flags, [.applyCrop, .draft])
        XCTAssertEqual(Job(arguments: [], cropTool: true).flags, [])
        XCTAssertEqual(Job(arguments: [], draft: true, cropTool: true).flags, [.draft])
        XCTAssertNotEqual(Job(arguments: ["a"]), Job(arguments: ["a"], cropTool: true))
    }

    func testWithTheCropToolTheQueueDrawsTheWholeOrientedUnturnedPhotoAndWithoutItTheCrop() async throws {
        let url = try makePNG("tool.png") { x, y in UInt8(40 + (x * 3 + y) % 170) }
        let photo = try await engine.open(url)
        let base = try await engine.settings(of: photo)
        await engine.closePhoto(photo)
        var framing = Framing()
        framing.rect = (0.1, 0.1, 0.6, 0.9)
        framing.angle = 8
        framing.flipH = true
        let cropped = try document(framing, base: base)
        let whole = try document(Framing(flipH: true), base: base)
        let queue = EditRenderQueue.editor(for: url, engine: engine)

        func picture(_ document: String, cropTool: Bool) async throws -> RenderedImage {
            let outcome = await queue.submit(EditRenderQueue.Job(arguments: [EditSession.documentFlag, document], cropTool: cropTool))
            guard case let .picture(image) = outcome else { throw RenderEngineError.other("no picture: \(outcome)") }
            return image
        }

        let reference = try await picture(whole, cropTool: false)
        XCTAssertEqual(Double(reference.width) / Double(reference.height), 4.0 / 3.0, accuracy: 0.01)
        // Twice each way, alternating, so a picture kept for one can't stand in for the other.
        for _ in 0..<2 {
            let tool = try await picture(cropped, cropTool: true)
            XCTAssertEqual(tool.width, reference.width, "the whole oriented photo")
            XCTAssertEqual(tool.height, reference.height)
            var worst = 0.0
            for fx in stride(from: 0.1, through: 0.9, by: 0.2) { for fy in stride(from: 0.1, through: 0.9, by: 0.2) {
                let (i, j) = (Int(fx * Double(tool.width)), Int(fy * Double(tool.height)))
                worst = max(worst, abs(grey(tool, i, j) - grey(reference, i, j)))
            } }
            XCTAssertLessThan(worst, 3, "unturned and uncropped, the flip kept: the same picture as no crop at all")

            let done = try await picture(cropped, cropTool: false)
            XCTAssertEqual(Double(done.width) / Double(done.height), (0.5 * 400) / (0.8 * 300), accuracy: 0.02, "the crop is drawn")
        }
    }
}
