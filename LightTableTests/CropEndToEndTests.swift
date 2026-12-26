//
//  CropEndToEndTests.swift
//  LightTableTests
//
//  Slice A1, the crop audit: crop proven end to end on the linked-in engine, headless, on made-up grey pictures in this
//  run's own temporary folder (nothing is deleted, nothing of his is read). The commands through EditSession and what
//  the document and the picture are after each; one undo step per drag, Esc and Reset; the save through SidecarWriter; a
//  fresh session on the same photo; the embedded export's size, bit depth and straighten; a Lightroom crs: crop; and the
//  crop tool's frame against the engine's own crop-off and cropped pictures.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class CropEndToEndTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var engine: EmbeddedRenderEngine!

    private let width = 600
    private let height = 400

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCropAudit-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    private var shoot: URL { root.appending(path: "shoot", directoryHint: .isDirectory) }
    private var finals: URL { root.appending(path: "Finals", directoryHint: .isDirectory) }

    // MARK: Made-up pictures and readings

    /// A grey picture, `value(x, y)` per pixel, in the shoot folder.
    private func picture(_ name: String, type: UTType = .jpeg, width w: Int? = nil, height h: Int? = nil,
                         value: (Int, Int) -> UInt8) throws -> URL {
        let (w, h) = (w ?? width, h ?? height)
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { pixels[y * w + x] = value(x, y) } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = shoot.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary : nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func gradient(_ x: Int, _ y: Int) -> UInt8 { UInt8(40 + (x * 3 + y * 2) % 170) }

    private func session(_ original: URL, engine: EmbeddedRenderEngine? = nil) async throws -> EditSession {
        let engine = engine ?? self.engine!
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed, "crop commands are allowed on \(original.lastPathComponent)")
        return session
    }

    private func geometry(_ session: EditSession, source: CGSize? = nil) throws -> EditGeometry {
        try XCTUnwrap(EditGeometry(settings: try XCTUnwrap(session.document), source: source ?? CGSize(width: width, height: height)))
    }

    private func object(_ text: String?) throws -> NSMutableDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8), options: .mutableContainers) as? NSMutableDictionary)
    }

    private func text(_ object: NSDictionary) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The document's `crop` as a whole (geometry, aspect lock, flips).
    private func crop(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try object(text)["crop"] as? NSDictionary)
    }

    private func assertRect(_ session: EditSession, _ want: [Double], _ label: String, accuracy: Double = 1e-6, line: UInt = #line) {
        let got = CropFrame.rect(of: session.document)
        for (i, name) in ["x0", "y0", "x1", "y1"].enumerated() {
            XCTAssertEqual(got[i], want[i], accuracy: accuracy, "\(label): \(name) of \(got)", line: line)
        }
    }

    /// Width over height of the crop in pixels.
    private func aspect(_ geometry: EditGeometry) -> Double {
        let rect = geometry.cropInStraightened
        return rect.width / rect.height
    }

    /// The crop's four corners, taken back to the oriented photo, are inside it: no blank corner in the picture.
    private func assertInsideTheTurnedPhoto(_ geometry: EditGeometry, _ label: String, line: UInt = #line) {
        let r = geometry.cropInStraightened
        for corner in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)] {
            let p = geometry.oriented(fromStraightened: corner)
            XCTAssertTrue(p.x > -0.5 && p.x < geometry.oriented.width + 0.5 && p.y > -0.5 && p.y < geometry.oriented.height + 0.5,
                          "\(label): corner \(corner) is outside the turned photo at \(p)", line: line)
        }
    }

    private func rendered(_ session: EditSession, _ original: URL, engine: EmbeddedRenderEngine? = nil) async throws -> RenderedImage {
        let engine = engine ?? self.engine!
        let photo = try await engine.open(original)
        try await engine.setEdits(session.renderArguments, of: photo)
        let image = try await engine.render(RenderRequest(photo: photo, width: 1200, height: 1200, requestID: 1))
        await engine.closePhoto(photo)
        return image
    }

    /// The picture made from the session's edits has the document's crop proportions.
    private func assertPicture(_ session: EditSession, _ original: URL, _ label: String, source: CGSize? = nil, line: UInt = #line) async throws {
        let image = try await rendered(session, original)
        let want = aspect(try geometry(session, source: source))
        XCTAssertEqual(Double(image.width) / Double(image.height), want, accuracy: 0.01 * max(want, 1),
                       "\(label): the picture is \(image.width) x \(image.height), the crop says \(want)", line: line)
    }

    private func lock(_ session: EditSession) -> (w: Int, h: Int)? { CropFrame.shapeLock(of: session.document) }

    private func grey(_ image: RenderedImage, _ x: Int, _ y: Int) -> Double {
        var sum = 0.0
        for dy in -1...1 { for dx in -1...1 {
            let (px, py) = (min(max(x + dx, 0), image.width - 1), min(max(y + dy, 0), image.height - 1))
            sum += Double(image.rgba[py * image.stride + px * 4])
        } }
        return sum / 9
    }

    private func image(_ url: URL) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
    }

    /// An exported file's pixels as 8-bit sRGB, red channel, row by row.
    private func srgb(_ image: CGImage) throws -> [UInt8] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 0, to: px.count, by: 4).map { px[$0] }
    }

    /// A sidecar as Lightroom Classic writes it (crs: attributes, no `lc:settings`), made for this test.
    private static func lightroom(angle: String) -> String {
        #"""
        <?xpacket begin="\#u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            crs:Version="15.0" crs:ProcessVersion="11.0" crs:HasSettings="True" xmp:Rating="3"
            crs:HasCrop="True" crs:CropTop="0.1" crs:CropLeft="0.2" crs:CropBottom="0.9" crs:CropRight="0.8" crs:CropAngle="\#(angle)"
            crs:CropConstrainToWarp="0" crs:Exposure2012="+0.25"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """#
    }

    // MARK: 1. Every command, the document and the picture after it

    func testEveryCropCommandLeavesTheGeometryAndThePictureItPromises() async throws {
        let original = try picture("CMD.jpg", value: gradient)
        let session = try await session(original)
        func run(_ id: String, _ params: String = "{}", line: UInt = #line) async throws {
            let changed = try await session.perform(id, params: params)
            XCTAssertTrue(changed, "\(id) \(params) changed the document", line: line)
        }

        try await run("crop.set", #"{"rect":[0.1,0.1,0.6,0.9]}"#)
        assertRect(session, [0.1, 0.1, 0.6, 0.9], "set")
        XCTAssertEqual(try geometry(session).angle, 0)
        try await assertPicture(session, original, "set")

        try await run("crop.drag", #"{"handle":"topLeft","from":[0.1,0.1],"to":[0.2,0.3],"start":[0.1,0.1,0.6,0.9]}"#)
        assertRect(session, [0.2, 0.3, 0.6, 0.9], "drag topLeft")
        try await run("crop.drag", #"{"handle":"right","from":[0.6,0.5],"to":[0.7,0.5],"start":[0.2,0.3,0.6,0.9]}"#)
        assertRect(session, [0.2, 0.3, 0.7, 0.9], "drag right")
        try await run("crop.drag", #"{"handle":"move","from":[0.4,0.5],"to":[0.45,0.45],"start":[0.2,0.3,0.7,0.9]}"#)
        assertRect(session, [0.25, 0.25, 0.75, 0.85], "move")
        try await run("crop.drag", #"{"handle":"bottomRight","from":[0.75,0.85],"to":[1.3,1.4],"start":[0.25,0.25,0.75,0.85]}"#)
        assertRect(session, [0.25, 0.25, 1, 1], "a corner stops at the edge")
        try await run("crop.drag", #"{"handle":"move","from":[0.5,0.5],"to":[0.1,0.1],"start":[0.25,0.25,1,1]}"#)
        assertRect(session, [0, 0, 0.75, 0.75], "a move stops at the edge and keeps the size")
        try await assertPicture(session, original, "after the drags")

        try await run("crop.straighten", #"{"angle":5}"#)
        XCTAssertEqual(try geometry(session).angle, 5, accuracy: 1e-9)
        assertInsideTheTurnedPhoto(try geometry(session), "straighten 5")
        try await assertPicture(session, original, "straighten 5")

        try await run("crop.set", #"{"angle":-3}"#)
        XCTAssertEqual(try geometry(session).angle, -3, accuracy: 1e-9, "crop.set with an angle alone straightens")
        assertInsideTheTurnedPhoto(try geometry(session), "set angle -3")

        try await run("crop.aspect", #"{"aspect":"1x1"}"#)
        XCTAssertEqual(aspect(try geometry(session)), 1, accuracy: 1e-3, "1x1 is square in pixels")
        XCTAssertNotNil(lock(session), "and locked")
        assertInsideTheTurnedPhoto(try geometry(session), "1x1")
        try await assertPicture(session, original, "1x1")

        // A landscape crop first, so the named ratio's orientation is known.
        try await run("crop.set", #"{"rect":[0.1,0.1,0.9,0.6]}"#)
        try await run("crop.aspect", #"{"aspect":"4x3"}"#)
        XCTAssertEqual(aspect(try geometry(session)), 4.0 / 3, accuracy: 1e-3, "4x3 on a landscape crop")
        assertInsideTheTurnedPhoto(try geometry(session), "4x3")
        try await assertPicture(session, original, "4x3")
        try await run("crop.rotateAspect")
        XCTAssertEqual(aspect(try geometry(session)), 3.0 / 4, accuracy: 1e-3, "rotate-aspect swaps it")
        assertInsideTheTurnedPhoto(try geometry(session), "rotate-aspect")
        try await assertPicture(session, original, "rotate-aspect")
        try await run("crop.aspect", #"{"aspect":"16x9"}"#)
        XCTAssertEqual(aspect(try geometry(session)), 9.0 / 16, accuracy: 1e-3, "16x9 takes the portrait crop's orientation")
        try await run("crop.aspect", #"{"aspect":"original"}"#)
        XCTAssertEqual(aspect(try geometry(session)), 400.0 / 600, accuracy: 1e-3, "original, in the crop's orientation")
        XCTAssertNotNil(lock(session))

        let shape = aspect(try geometry(session))
        try await run("crop.aspect", #"{"aspect":"toggle"}"#)
        XCTAssertNil(lock(session), "toggle frees a lock")
        try await run("crop.aspect", #"{"aspect":"toggle"}"#)
        XCTAssertNotNil(lock(session), "and locks a free crop")
        XCTAssertEqual(aspect(try geometry(session)), shape, accuracy: 1e-3, "at its present shape")
        try await run("crop.aspect", #"{"aspect":"free"}"#)
        XCTAssertNil(lock(session))

        // The lock holds through a drag (the engine's drag honours it).
        try await run("crop.aspect", #"{"aspect":"1x1"}"#)
        let square = CropFrame.rect(of: session.document)
        try await run("crop.drag", #"{"handle":"bottomRight","from":[\#(square[2]),\#(square[3])],"to":[\#(square[2] - 0.05),\#(square[3] - 0.02)],"start":\#(square)}"#)
        XCTAssertEqual(aspect(try geometry(session)), 1, accuracy: 1e-3, "a locked drag stays square")

        // Flip (no LightTable command exists: a document edit, as the engine stores it), then Reset clears it.
        try await run("develop.merge", #"{"settings":{"crop":{"flip_h":true}}}"#)
        XCTAssertTrue(try geometry(session).flipH)
        XCTAssertNotNil(lock(session), "a flip leaves the rest of the crop")
        try await assertPicture(session, original, "flipped")
        try await run("crop.reset")
        assertRect(session, [0, 0, 1, 1], "reset")
        let reset = try geometry(session)
        XCTAssertEqual(reset.angle, 0)
        XCTAssertFalse(reset.flipH, "Reset clears the flips")
        XCTAssertFalse(reset.flipV)
        XCTAssertNil(lock(session))
        try await assertPicture(session, original, "reset")

        // Rotate (likewise a document edit): the oriented size turns, and a crop is normalised to it.
        try await run("develop.merge", #"{"settings":{"orientation":"Rotate90"}}"#)
        let turned = CGSize(width: width, height: height)
        XCTAssertEqual(try geometry(session, source: turned).oriented, CGSize(width: 400, height: 600))
        try await assertPicture(session, original, "rotate right", source: turned)
        try await run("crop.set", #"{"rect":[0,0,1,0.5]}"#)
        XCTAssertEqual(aspect(try geometry(session, source: turned)), 400.0 / 300, accuracy: 1e-3)
        try await assertPicture(session, original, "rotate right, cropped", source: turned)
        try await run("develop.merge", #"{"settings":{"orientation":"Rotate270"}}"#)
        try await assertPicture(session, original, "rotate left", source: turned)
        try await run("crop.reset")
        XCTAssertEqual(try object(session.document)["orientation"] as? String, "Rotate270", "Reset leaves the rotation")
    }

    // MARK: 2. Undo, redo, Esc, Reset

    func testADragIsOneUndoStepEscPutsItBackAndResetWithItsFlipIsOneStep() async throws {
        let original = try picture("UNDO.jpg", value: gradient)
        let session = try await session(original)
        let opened = session.document
        let driver = CropDragDriver(session: session, idle: .seconds(60), currentRect: { [weak session] in CropFrame.rect(of: session?.document) })

        driver.begin(handle: "topLeft", at: CGPoint(x: 0, y: 0))
        for step in 1...6 {
            driver.move(to: CGPoint(x: 0.03 * Double(step), y: 0.04 * Double(step)))
            await driver.settled()
        }
        driver.end()
        await driver.settled()
        XCTAssertFalse(driver.isDragging)
        XCTAssertFalse(session.commandGestureIsOpen, "the drag's gesture is ended")
        assertRect(session, [0.18, 0.24, 1, 1], "six moves")
        let dragged = session.document
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened, "one undo takes the whole drag back")
        XCTAssertFalse(session.canUndo, "and it was one step")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.document, dragged)
        XCTAssertFalse(session.canRedo)

        driver.begin(handle: "bottomRight", at: CGPoint(x: 1, y: 1))
        for step in 1...3 {
            driver.move(to: CGPoint(x: 1 - 0.05 * Double(step), y: 1 - 0.05 * Double(step)))
            await driver.settled()
        }
        XCTAssertNotEqual(session.document, dragged, "the drag moved the frame")
        driver.cancel()
        XCTAssertEqual(session.document, dragged, "Esc puts the start back")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened, "Esc left no step")
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.redo())

        _ = try await session.perform("develop.merge", params: #"{"settings":{"crop":{"flip_v":true}}}"#)
        _ = try await session.pickShape(.fourFive)
        let flipped = session.document
        XCTAssertTrue(try geometry(session).flipV)
        let changed = try await session.resetCrop()
        XCTAssertTrue(changed)
        assertRect(session, [0, 0, 1, 1], "reset")
        XCTAssertFalse(try geometry(session).flipV, "Reset clears the flip")
        XCTAssertNil(lock(session))
        XCTAssertTrue(CropFrame.isUncropped(session.document), "nothing left for Reset")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, flipped, "one undo brings the crop, lock and flip back")
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, dragged, "the shape pick and the flip were a step each")
    }

    // MARK: 3 and 4. Save, then a fresh session

    func testASavedCropLandsInLCSettingsOnlyAndAFreshSessionShowsTheSame() async throws {
        let original = try picture("SAVE.jpg", value: gradient)
        let sidecar = shoot.appending(path: "SAVE.xmp")
        let marked = LightCraftSidecarFixture.edited.replacingOccurrences(
            of: "<xmp:Rating>0</xmp:Rating>",
            with: "<xmp:Rating>4</xmp:Rating>\n   <xmp:Label>Red</xmp:Label>\n   <dc:subject><rdf:Bag><rdf:li>LtKeywordOne</rdf:li><rdf:li>LtKeywordTwo</rdf:li></rdf:Bag></dc:subject>")
        XCTAssertNotEqual(marked, LightCraftSidecarFixture.edited)
        try Data(marked.utf8).write(to: sidecar)
        let originalBytes = try Data(contentsOf: original)

        let session = try await session(original)
        _ = try await session.perform("crop.set", params: #"{"rect":[0.1,0.2,0.7,0.9]}"#)
        _ = try await session.perform("crop.straighten", params: #"{"angle":-4}"#)
        _ = try await session.pickShape(.fourFive)
        _ = try await session.perform("develop.merge", params: #"{"settings":{"crop":{"flip_h":true}}}"#)
        let held = try crop(session.document)
        let before = try await rendered(session, original)
        await session.save()
        XCTAssertEqual(session.saving, .saved)

        let written = try object(SidecarReader.read(sidecar)?.lcSettings)
        XCTAssertEqual(written["crop"] as? NSDictionary, held, "the whole crop as the document held it")
        XCTAssertEqual(written.value(forKeyPath: "light.contrast") as? Double, 22, "the rest is the sidecar's")
        let text = try String(contentsOf: sidecar, encoding: .utf8)
        for mark in ["<xmp:Rating>4</xmp:Rating>", "<xmp:Label>Red</xmp:Label>", "LtKeywordOne", "LtKeywordTwo"] {
            XCTAssertTrue(text.contains(mark), "kept: \(mark)")
        }
        XCTAssertEqual(try Data(contentsOf: original), originalBytes, "the original is untouched")
        let backup = SidecarWriter.backupURL(sidecar)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path).sorted(), ["SAVE.jpg", "SAVE.xmp", backup.lastPathComponent].sorted(),
                       "nothing else is written beside the original")
        XCTAssertEqual(try Data(contentsOf: backup), Data(marked.utf8), ".bak is the sidecar as found")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), [])
        _ = await session.close()

        let fresh = try EmbeddedRenderEngine(configFolder: root.appending(path: "config2", directoryHint: .isDirectory))
        let reopened = try await self.session(original, engine: fresh)
        XCTAssertEqual(try crop(reopened.document), held, "the same crop, lock and flip")
        XCTAssertFalse(reopened.hasUnsavedEdits)
        XCTAssertFalse(reopened.canUndo)
        XCTAssertEqual(CropFrame.shapeLock(of: reopened.document).map { [$0.w, $0.h] }, CropFrame.shapeLock(of: session.document).map { [$0.w, $0.h] })
        let after = try await rendered(reopened, original, engine: fresh)
        XCTAssertEqual([after.width, after.height], [before.width, before.height], "the same rendered size")
    }

    // MARK: 5. Export

    func testTheExportIsTheCroppedSizeWithTheStraightenInEveryFormat() async throws {
        // Brightness follows y only, so a level crop's rows are flat and a straightened one's are not.
        let original = try picture("EXP.jpg") { _, y in UInt8(30 + 190 * y / 399) }
        let session = try await session(original)
        _ = try await session.perform("crop.set", params: #"{"rect":[0.2,0.1,0.8,0.8]}"#)
        _ = try await session.perform("crop.straighten", params: #"{"angle":6}"#)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let g = try geometry(session)
        let want = (g.cropInStraightened.width, g.cropInStraightened.height)
        print(String(format: "MEASURE export: the crop is %.2f x %.2f px", want.0, want.1))

        let formats: [(ExportSettings, String, Int)] = [
            (ExportSettings(), "EXP.jpg", 8), (ExportSettings(format: .png), "EXP-8.png", 8),
            (ExportSettings(format: .png, bitDepth: 16), "EXP-16.png", 16),
            (ExportSettings(format: .tiff, bitDepth: 8), "EXP-8.tif", 8), (ExportSettings(format: .tiff, bitDepth: 16), "EXP-16.tiff", 16),
        ]
        for (settings, name, depth) in formats {
            let target = finals.appending(path: name)
            let result = await EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: []).export(original, to: target, expecting: nil)
            XCTAssertEqual(result, .done, name)
            let made = try image(target)
            print("MEASURE export \(name): \(made.width) x \(made.height), \(made.bitsPerComponent) bits")
            XCTAssertLessThanOrEqual(abs(Double(made.width) - want.0), 1, "\(name): width \(made.width)")
            XCTAssertLessThanOrEqual(abs(Double(made.height) - want.1), 1, "\(name): height \(made.height)")
            XCTAssertEqual(made.bitsPerComponent, depth, name)

            let size = CGSize(width: made.width, height: made.height)
            let px = try srgb(made)
            func value(_ u: Double, _ v: Double) -> (Double, CGPoint) {
                let (i, j) = (Int(u * size.width), Int(v * size.height))
                return (Double(px[j * made.width + i]), g.source(fromOutput: CGPoint(x: Double(i) + 0.5, y: Double(j) + 0.5), size: size))
            }
            let (left, right) = (value(0.1, 0.2), value(0.9, 0.2))
            XCTAssertGreaterThan(abs(right.1.y - left.1.y), 15, "the turn moves the source row by many pixels")
            XCTAssertGreaterThan((right.0 - left.0) * (right.1.y - left.1.y), 0, "\(name): the row slopes the way the straighten says")
            XCTAssertGreaterThan(abs(right.0 - left.0), 4, "\(name): the straighten is in the export")
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), formats.map(\.1).sorted(), "no temp left")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path).sorted(), ["EXP.jpg", "EXP.xmp"], "nothing written beside the original")
    }

    // MARK: 6. A Lightroom crs: crop

    /// FIN1: Lightroom's crop is ignored (the photo is the untouched original), so the whole frame opens and exports; a
    /// drag saves LightTable's own crop and every `crs:` value stays as Lightroom left it.
    func testALightroomCropIsIgnoredTakesADragSavesReopensAndExportsAtItsSize() async throws {
        let original = try picture("LR.jpg", value: gradient)
        let sidecar = shoot.appending(path: "LR.xmp")
        try Data(Self.lightroom(angle: "3").utf8).write(to: sidecar)
        let found = try XCTUnwrap(SidecarReader.read(sidecar))
        let want = LightroomCrop.Geometry(x0: 0, y0: 0, x1: 1, y1: 1, angle: 0)

        // Exported before any edit: the whole frame.
        let first = finals.appending(path: "LR-first.jpg")
        let firstResult = await EmbeddedFinalExporter(engine: engine, settings: ExportSettings(), protectedFolders: []).export(original, to: first, expecting: nil)
        XCTAssertEqual(firstResult, .done)
        let firstImage = try image(first)
        let corrected = EditGeometry(source: CGSize(width: width, height: height),
                                     crop: CGRect(x: want.x0, y: want.y0, width: want.x1 - want.x0, height: want.y1 - want.y0), angle: want.angle)
        XCTAssertLessThanOrEqual(abs(Double(firstImage.width) - corrected.cropInStraightened.width), 1, "width \(firstImage.width)")
        XCTAssertLessThanOrEqual(abs(Double(firstImage.height) - corrected.cropInStraightened.height), 1, "height \(firstImage.height)")

        let session = try await session(original)
        assertRect(session, [want.x0, want.y0, want.x1, want.y1], "opened uncropped", accuracy: 1e-9)
        XCTAssertEqual(try geometry(session).angle, 0, accuracy: 1e-9)
        try await assertPicture(session, original, "untouched")
        let start = CropFrame.rect(of: session.document)
        let changed = try await session.perform("crop.drag", params: #"{"handle":"left","from":[\#(start[0]),0.5],"to":[\#(start[0] + 0.05),0.5],"start":\#(start)}"#)
        XCTAssertTrue(changed)
        assertRect(session, [start[0] + 0.05, start[1], start[2], start[3]], "the left edge moved in")
        let held = try crop(session.document)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(try object(SidecarReader.read(sidecar)?.lcSettings)["crop"] as? NSDictionary, held, "the dragged crop in lc:settings")
        let saved = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(saved.crsDigest, found.crsDigest, "every crs: value as Lightroom left it")
        XCTAssertEqual(saved.crsCrop, found.crsCrop)
        let savedText = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(savedText.contains(#"xmp:Rating="3""#) || savedText.contains("<xmp:Rating>3</xmp:Rating>"), "rating kept")
        _ = await session.close()

        let fresh = try EmbeddedRenderEngine(configFolder: root.appending(path: "config2", directoryHint: .isDirectory))
        let reopened = try await self.session(original, engine: fresh)
        XCTAssertEqual(try crop(reopened.document), held, "lc:settings now wins")
        XCTAssertNil(reopened.cropRefusal)

        let second = finals.appending(path: "LR-saved.png")
        let secondResult = await EmbeddedFinalExporter(engine: fresh, settings: ExportSettings(format: .png, bitDepth: 16), protectedFolders: []).export(original, to: second, expecting: nil)
        XCTAssertEqual(secondResult, .done)
        let secondImage = try image(second)
        let g = try geometry(reopened)
        XCTAssertLessThanOrEqual(abs(Double(secondImage.width) - g.cropInStraightened.width), 1, "width \(secondImage.width)")
        XCTAssertLessThanOrEqual(abs(Double(secondImage.height) - g.cropInStraightened.height), 1, "height \(secondImage.height)")
        XCTAssertEqual(secondImage.bitsPerComponent, 16)
    }

    // MARK: 7. The crop tool's picture and frame

    private struct Framing {
        var orientation: String
        var rect: [Double]
        var angle: Double
        var flipH = false
        var flipV = false
    }

    private func document(_ framing: Framing, base: String) throws -> String {
        let settings = try object(base)
        settings["orientation"] = framing.orientation
        settings["crop"] = [
            "geometry": ["rect": ["x0": framing.rect[0], "y0": framing.rect[1], "x1": framing.rect[2], "y1": framing.rect[3]], "angle": framing.angle],
            "aspect": NSNull(), "flip_h": framing.flipH, "flip_v": framing.flipV,
        ] as [String: Any]
        return try text(settings)
    }

    func testTheCropToolsFrameOverTheCropOffPictureShowsWhatTheCropDrawsAndRoundTrips() async throws {
        let (w, h) = (400, 300)
        let across = try picture("across.png", type: .png, width: w, height: h) { x, _ in UInt8(40 + 175 * x / (w - 1)) }
        let down = try picture("down.png", type: .png, width: w, height: h) { _, y in UInt8(40 + 175 * y / (h - 1)) }
        let photo = try await engine.open(across)
        let base = try await engine.settings(of: photo)
        await engine.closePhoto(photo)
        let framings = [
            Framing(orientation: "Normal", rect: [0.15, 0.2, 0.7, 0.8], angle: 7),
            Framing(orientation: "Rotate90", rect: [0.1, 0.25, 0.75, 0.7], angle: -9, flipH: true),
            Framing(orientation: "Rotate270", rect: [0.2, 0.15, 0.8, 0.75], angle: 4, flipV: true),
            Framing(orientation: "Rotate180", rect: [0.1, 0.1, 0.6, 0.9], angle: 12, flipH: true, flipV: true),
        ]
        for framing in framings {
            let label = "\(framing.orientation) angle \(framing.angle) flips \(framing.flipH) \(framing.flipV)"
            let document = try document(framing, base: base)
            let model = try XCTUnwrap(EditGeometry(settings: document, source: CGSize(width: w, height: h)))
            var worst = 0.0
            var sampled = 0
            var frameSeen: CropFrame?
            for url in [across, down] {
                let queue = EditRenderQueue.editor(for: url, engine: engine)
                func picture(cropTool: Bool) async throws -> RenderedImage {
                    let outcome = await queue.submit(EditRenderQueue.Job(arguments: [EditSession.documentFlag, document], cropTool: cropTool))
                    guard case let .picture(image) = outcome else { throw RenderEngineError.other("no picture: \(outcome)") }
                    return image
                }
                let tool = try await picture(cropTool: true)
                let cropped = try await picture(cropTool: false)
                XCTAssertEqual(Double(tool.width) / Double(tool.height), model.oriented.width / model.oriented.height, accuracy: 0.01,
                               "\(label): with the tool open the picture is the whole oriented photo")
                let screen = CGRect(x: 30, y: 20, width: Double(tool.width), height: Double(tool.height))
                let frame = try XCTUnwrap(CropFrame(document: document, picture: CGSize(width: tool.width, height: tool.height), in: screen))
                frameSeen = frame
                let size = CGSize(width: cropped.width, height: cropped.height)
                for fx in stride(from: 0.1, through: 0.9, by: 0.1) { for fy in stride(from: 0.1, through: 0.9, by: 0.1) {
                    let (i, j) = (Int(fx * size.width), Int(fy * size.height))
                    let q = model.straightened(fromOutput: CGPoint(x: Double(i) + 0.5, y: Double(j) + 0.5), size: size)
                    let s = frame.screen(fromStraightened: CGPoint(x: q.x / model.oriented.width, y: q.y / model.oriented.height))
                    let (ti, tj) = (Int(s.x - screen.minX), Int(s.y - screen.minY))
                    guard ti > 4, tj > 4, ti < tool.width - 4, tj < tool.height - 4 else { continue }
                    worst = max(worst, abs(grey(cropped, i, j) - grey(tool, ti, tj)))
                    sampled += 1
                } }
            }
            print(String(format: "MEASURE crop tool frame %@: worst %.2f levels over %d points", label, worst, sampled))
            XCTAssertGreaterThan(sampled, 100, label)
            XCTAssertLessThan(worst, 5, "\(label): the frame's inside on the crop-off picture is what the crop draws")

            let frame = try XCTUnwrap(frameSeen)
            for p in [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.93, y: 0.07), CGPoint(x: 0, y: 1)] {
                let back = frame.straightened(fromScreen: frame.screen(fromStraightened: p))
                XCTAssertEqual(back.x, p.x, accuracy: 1e-9, "\(label): round trip of \(p)")
                XCTAssertEqual(back.y, p.y, accuracy: 1e-9, "\(label): round trip of \(p)")
            }
            for (got, want) in zip(frame.rect, framing.rect) {
                XCTAssertEqual(got, want, accuracy: 1e-12, "\(label): the drag's start is the document's rect")
            }
            XCTAssertEqual(frame.handles.count, 8)
            XCTAssertEqual(frame.hit(at: frame.screen(fromStraightened: CGPoint(x: (framing.rect[0] + framing.rect[2]) / 2, y: (framing.rect[1] + framing.rect[3]) / 2)), radius: 16), CropFrame.move)
            for handle in frame.handles {
                XCTAssertEqual(frame.hit(at: handle.at, radius: 16), handle.name, "\(label): \(handle.name) is hit at its own place")
            }
        }
    }
}
