//
//  PrintExportTests.swift
//  LightTableTests
//
//  SP3: Export for Print, from the caller's side. On the linked-in engine with made-up JPEG
//  originals in a unique $TMPDIR folder (removed with the run root at bundle end): the file is a 16-bit TIFF in the
//  printer's own channels with its profile embedded (the macOS generic CMYK profile, and an RGB one written here), the
//  print layer changes the pixels, the intent and black point compensation reach the conversion, the credit is kept, and
//  the original, its sidecar and picks.json are never written. The sheet's print mode against a recording runner.
//

import ColorSync
import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class PrintExportTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTablePrintSP3-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func names(_ url: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: url.path).sorted() }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    /// A graded sRGB JPEG from near black to bright colour, as a camera's JPEG would be (an original), with the edited sidecar.
    private func original(in folder: URL, name: String = "IMG_1") throws -> URL {
        let url = folder.appending(path: "\(name).JPG")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.02, green: 0.03, blue: 0.05, alpha: 1),
                                                               CGColor(red: 0.1, green: 0.8, blue: 0.9, alpha: 1)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 96, y: 64), options: [])
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "\(name).xmp"))
        return url
    }

    private func export(_ engine: EmbeddedRenderEngine, _ original: URL, to target: URL, proof: SoftProofSettings = SoftProofSettings(),
                        layer: PrintLayer? = nil, metadata: ExportMetadata = .none) async -> ExportResult {
        let exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(), protectedFolders: [], print: PrintJob(proof: proof, layer: layer))
        return await exporter.export(original, to: target, expecting: nil, metadata: metadata)
    }

    private func image(_ url: URL) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
    }

    /// The decoded picture's stored samples, as the file holds them (no colour conversion).
    private func stored(_ url: URL) throws -> Data { try XCTUnwrap(try image(url).dataProvider?.data) as Data }

    /// The raw bytes of a TIFF's ICC profile tag (34675) in its first IFD, read from the file itself.
    private func iccTag(_ url: URL) throws -> Data? {
        let d = [UInt8](try Data(contentsOf: url))
        let little = d[0] == 0x49
        func u16(_ at: Int) -> Int { little ? Int(d[at]) | Int(d[at + 1]) << 8 : Int(d[at]) << 8 | Int(d[at + 1]) }
        func u32(_ at: Int) -> Int { little ? u16(at) | u16(at + 2) << 16 : u16(at) << 16 | u16(at + 2) }
        let ifd = u32(4)
        for entry in 0..<u16(ifd) {
            let at = ifd + 2 + entry * 12
            guard u16(at) == 34675 else { continue }
            let (count, offset) = (u32(at + 4), u32(at + 8))
            return Data(d[offset..<(offset + count)])
        }
        return nil
    }

    private func profileBytes(_ url: URL) throws -> Data {
        let profile = try XCTUnwrap(ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue())
        return try XCTUnwrap(ColorSyncProfileCopyData(profile, nil)?.takeRetainedValue()) as Data
    }

    /// An RGB output profile (Display P3's), as a lab's RGB printer profile would be chosen from a file.
    private func rgbProfile() throws -> URL {
        let url = root.appending(path: "RGB printer.icc")
        try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)?.copyICCData() as Data?).write(to: url)
        return url
    }

    /// The macOS generic CMYK profile shares one table among its intents, so a perceptual print is the same as a relative
    /// one through it. This copy's perceptual table (B2A0, lut8) has a lighter black channel, so the intent shows.
    private func cmykWithItsOwnPerceptualTable() throws -> URL {
        var bytes = [UInt8](try Data(contentsOf: SoftProofSettings.genericProfile))
        func u32(_ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        func put(_ value: Int, at: Int) { for k in 0..<4 { bytes[at + k] = UInt8(truncatingIfNeeded: value >> (24 - 8 * k)) } }
        let entry = try XCTUnwrap((0..<u32(128)).map { 132 + 12 * $0 }.first { Array(bytes[$0..<($0 + 4)]) == Array("B2A0".utf8) })
        let (offset, size) = (u32(entry + 4), u32(entry + 8))
        var table = Array(bytes[offset..<(offset + size)])
        XCTAssertEqual(Array(table[0..<4]), Array("mft1".utf8))
        let black = table.count - 256
        for i in black..<table.count { table[i] = UInt8(Double(table[i]) * 0.8) }
        while bytes.count % 4 != 0 { bytes.append(0) }
        put(bytes.count, at: entry + 4)
        bytes += table
        put(bytes.count, at: 0)
        for i in 84..<100 { bytes[i] = 0 }
        let url = root.appending(path: "CMYK perceptual.icc")
        try Data(bytes).write(to: url)
        return url
    }

    // MARK: The file

    func testACMYKProfileGivesA16BitCMYKTiffWithItEmbeddedAndNothingElseWritten() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints")
        let original = try original(in: copy)
        let sidecar = copy.appending(path: "IMG_1.xmp")
        let (originalBytes, sidecarBytes) = (try Data(contentsOf: original), try Data(contentsOf: sidecar))
        let target = out.appending(path: "IMG_1.tif")
        let result = await export(engine, original, to: target)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(try names(out), ["IMG_1.tif"], "no hidden temp left")
        let made = try image(target)
        XCTAssertEqual([made.width, made.height], [96, 64])
        XCTAssertEqual(made.bitsPerComponent, 16)
        XCTAssertEqual(made.colorSpace?.model, .cmyk)
        XCTAssertEqual(made.bitsPerPixel, 64, "four channels, no alpha")
        XCTAssertEqual(try iccTag(target), try profileBytes(SoftProofSettings.genericProfile))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil)), 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyColorModel] as? String, kCGImagePropertyColorModelCMYK as String)
        XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, 16)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBytes, "the main edit's sidecar is byte for byte the same")
        XCTAssertEqual(try names(copy), ["IMG_1.JPG", "IMG_1.xmp"], "no picks.json, sidecar or file written beside the original")
    }

    func testAnRGBProfileGivesA16BitRGBTiffWithItEmbedded() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints")
        let profile = try rgbProfile()
        var proof = SoftProofSettings()
        proof.profilePath = profile.path
        let target = out.appending(path: "IMG_1.tif")
        let result = await export(engine, try original(in: copy), to: target, proof: proof)
        XCTAssertEqual(result, .done)
        let made = try image(target)
        XCTAssertEqual(made.bitsPerComponent, 16)
        XCTAssertEqual(made.colorSpace?.model, .rgb)
        XCTAssertEqual(made.bitsPerPixel, 48, "three channels, no alpha")
        XCTAssertEqual(try iccTag(target), try profileBytes(profile))
    }

    func testThePrintLayerChangesThePixelsAndIsNeverWritten() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints")
        let original = try original(in: copy)
        let sidecarBytes = try Data(contentsOf: copy.appending(path: "IMG_1.xmp"))
        let plain = await export(engine, original, to: out.appending(path: "plain.tif"))
        let brighter = await export(engine, original, to: out.appending(path: "brighter.tif"),
                                    layer: PrintLayer(offsets: ["light.exposure": 1]))
        XCTAssertEqual([plain, brighter], [.done, .done])
        XCTAssertNotEqual(try stored(out.appending(path: "plain.tif")), try stored(out.appending(path: "brighter.tif")))
        XCTAssertEqual(try Data(contentsOf: copy.appending(path: "IMG_1.xmp")), sidecarBytes)
        XCTAssertEqual(try names(copy), ["IMG_1.JPG", "IMG_1.xmp"])
    }

    func testTheIntentAndBlackPointCompensationReachTheConversion() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints")
        let original = try original(in: copy)
        let profile = try cmykWithItsOwnPerceptualTable()
        func made(_ name: String, _ intent: ProofIntent, bpc: Bool) async throws -> Data {
            var proof = SoftProofSettings()
            proof.profilePath = profile.path
            proof.intent = intent
            proof.blackPointCompensation = bpc
            let target = out.appending(path: "\(name).tif")
            let result = await export(engine, original, to: target, proof: proof)
            XCTAssertEqual(result, .done, name)
            return try stored(target)
        }
        let relativeBPC = try await made("relBPC", .relative, bpc: true)
        let relative = try await made("rel", .relative, bpc: false)
        let perceptualBPC = try await made("percBPC", .perceptual, bpc: true)
        let perceptual = try await made("perc", .perceptual, bpc: false)
        XCTAssertNotEqual(relativeBPC, relative, "black point compensation changes a relative colorimetric print")
        XCTAssertNotEqual(perceptual, relative, "the intent changes the print")
        XCTAssertEqual(perceptualBPC, perceptual, "as Soft Proof: perceptual already maps black, so the switch does nothing there")
    }

    func testTheCreditIsKeptThroughTheConversion() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints")
        let target = out.appending(path: "IMG_1.tif")
        let who = ExportMetadata(artist: "SP3ArtistMarker", copyright: "SP3CopyrightMarker", website: "SP3WebsiteMarker")
        let result = await export(engine, try original(in: copy), to: target, metadata: who)
        XCTAssertEqual(result, .done)
        let md = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil)), 0, nil))
        let web = CGImageMetadataCopyTagWithPath(md, nil, "xmpRights:WebStatement" as CFString).flatMap { CGImageMetadataTagCopyValue($0) as? String }
        XCTAssertEqual(web, "SP3WebsiteMarker")
        let text = String(decoding: try Data(contentsOf: target), as: UTF8.self)
        for marker in ["SP3ArtistMarker", "SP3CopyrightMarker"] { XCTAssertTrue(text.contains(marker), marker) }
        XCTAssertEqual(try image(target).colorSpace?.model, .cmyk)
    }

    // MARK: SP4: neural heals in a print

    private let healID = "6f1c2b3a-0d4e-4f5a-9b8c-7d6e5f4a3b2c"

    /// A red and blue checkerboard of 4-pixel squares, opaque.
    private func checker(_ w: Int, _ h: Int) -> NeuralPatch {
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let red = (x / 4 + y / 4) % 2 == 0
                (rgba[o], rgba[o + 1], rgba[o + 2]) = red ? (220, 30, 10) : (10, 30, 230)
            }
        }
        return NeuralPatch(width: w, height: h, rgba: rgba)
    }

    private func healLayer(sidecar: URL) -> NeuralComposite.Layer {
        NeuralComposite.Layer(sidecar: sidecar, patches: [.init(id: healID, basis: .init(w: 96, h: 64),
                                                                rect: PixelRect(x: 24, y: 16, width: 48, height: 32), stale: false)],
                              framing: .init())
    }

    private func healStroke() -> NeuralStroke {
        NeuralStroke(id: healID, points: [[0.45, 0.5], [0.55, 0.5]], size: 0.1, feather: 0.5, model: .init(id: "fake", version: "1", adapter: "test"),
                     basis: .init(w: 96, h: 64), rect: [24, 16, 48, 32], settingsHash: "x", created: "2026-12-02T00:00:00Z")
    }

    private func printer(_ engine: EmbeddedRenderEngine, layer: PrintLayer?, proof: SoftProofSettings, heals: NeuralComposite.Layer?,
                         filler: @escaping PrintHeals.Filler) -> EmbeddedFinalExporter {
        var exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(), protectedFolders: [], print: PrintJob(proof: proof, layer: layer))
        exporter.neuralCheck = { _ in heals.map { .current($0) } ?? .none }
        exporter.superDenoiseCheck = { _ in .plain }
        exporter.printHealStrokes = { [stroke = healStroke()] _ in [stroke] }
        exporter.printHealFiller = filler
        return exporter
    }

    /// A 16-bit RGB print's samples, drawn in its own colour space (so unconverted) as host-order RGBX, 8 bytes a pixel.
    private func samples(_ url: URL) throws -> Data {
        let made = try image(url)
        let space = try XCTUnwrap(made.colorSpace)
        var data = Data(count: made.width * made.height * 8)
        try data.withUnsafeMutableBytes { raw in
            let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: made.width, height: made.height, bitsPerComponent: 16, bytesPerRow: made.width * 8,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
            ctx.draw(made, in: CGRect(x: 0, y: 0, width: made.width, height: made.height))
        }
        return data
    }

    private func sample(_ data: Data, width: Int, _ x: Int, _ y: Int) -> [UInt16] {
        data.withUnsafeBytes { raw in (0..<3).map { UInt16(littleEndian: raw.load(fromByteOffset: (y * width + x) * 8 + $0 * 2, as: UInt16.self)) } }
    }

    func testAHealedPhotoExportsForPrintAt16BitWithItsSavedPatch() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints"), heals = try folder("heals")
        let original = try original(in: copy)
        let sidecar = heals.appending(path: "IMG_1.xmp")
        try NeuralPatchStore.write(checker(48, 32), id: healID, sidecar: sidecar)
        var proof = SoftProofSettings()
        proof.profilePath = try rgbProfile().path
        let never: PrintHeals.Filler = { throw PrintHeals.Failure(words: "no layer, so nothing is filled again") }
        let plain = await printer(engine, layer: nil, proof: proof, heals: nil, filler: never)
            .export(original, to: out.appending(path: "plain.tif"), expecting: nil, metadata: .none)
        let healed = await printer(engine, layer: nil, proof: proof, heals: healLayer(sidecar: sidecar), filler: never)
            .export(original, to: out.appending(path: "healed.tif"), expecting: nil, metadata: .none)
        XCTAssertEqual([plain, healed], [.done, .done])
        let made = try image(out.appending(path: "healed.tif"))
        XCTAssertEqual(made.bitsPerComponent, 16)
        XCTAssertEqual(made.bitsPerPixel, 48)
        let (a, b) = (try samples(out.appending(path: "plain.tif")), try samples(out.appending(path: "healed.tif")))
        XCTAssertNotEqual(sample(a, width: 96, 40, 30), sample(b, width: 96, 40, 30), "the patch shows where healed")
        XCTAssertEqual(sample(a, width: 96, 2, 2), sample(b, width: 96, 2, 2), "and nowhere else")
        XCTAssertEqual(sample(a, width: 96, 90, 60), sample(b, width: 96, 90, 60))
        let red = sample(b, width: 96, 40, 32), blue = sample(b, width: 96, 44, 32)
        XCTAssertGreaterThan(red[0], red[2], "the checkerboard's red square: \(red)")
        XCTAssertGreaterThan(blue[2], blue[0], "and its blue one: \(blue)")
        XCTAssertEqual(try names(copy), ["IMG_1.JPG", "IMG_1.xmp"])
        XCTAssertEqual(try names(out), ["healed.tif", "plain.tif"])
    }

    private final class Recorder: InpaintFiller, @unchecked Sendable {
        let id = "fake", version = "1", maxCropEdge = 1024, adapter = "test"
        private let lock = NSLock()
        private var seen: [PixelCrop] = []
        var inputs: [PixelCrop] { lock.withLock { seen } }

        func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop {
            lock.withLock { seen.append(crop) }
            var rgb = [UInt8](repeating: 0, count: crop.width * crop.height * 3)
            for i in 0..<(crop.width * crop.height) { rgb[i * 3 + 1] = (i % 2 == 0) ? 255 : 0 }
            return PixelCrop(width: crop.width, height: crop.height, rgb: rgb)
        }
    }

    private func mean(_ crop: PixelCrop) -> Double { Double(crop.rgb.reduce(0) { $0 + Int($1) }) / Double(max(crop.rgb.count, 1)) }

    func testWithAPrintLayerTheHealsAreFilledAgainOnThePictureWithTheLayer() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints"), heals = try folder("heals")
        let original = try original(in: copy)
        // No saved patch file: the print must draw the remade patch, never the saved one.
        let layer = healLayer(sidecar: heals.appending(path: "IMG_1.xmp"))
        var proof = SoftProofSettings()
        proof.profilePath = try rgbProfile().path
        let brighter = PrintLayer(offsets: ["light.exposure": 1])
        let printed = Recorder()
        let plain = await printer(engine, layer: brighter, proof: proof, heals: nil, filler: { printed })
            .export(original, to: out.appending(path: "plain.tif"), expecting: nil, metadata: .none)
        let healed = await printer(engine, layer: brighter, proof: proof, heals: layer, filler: { printed })
            .export(original, to: out.appending(path: "healed.tif"), expecting: nil, metadata: .none)
        XCTAssertEqual([plain, healed], [.done, .done])
        XCTAssertEqual(printed.inputs.count, 1, "filled again once, for the one stroke")

        let edit = Recorder()
        let picture = try await engine.printHealPicture(original, printLayer: PrintLayer())
        XCTAssertEqual([picture.width, picture.height], [96, 64])
        _ = try await PrintHeals.remade(layer, strokes: [healStroke()], on: picture, filler: edit)
        let (withLayer, without) = (try XCTUnwrap(printed.inputs.first), try XCTUnwrap(edit.inputs.first))
        XCTAssertGreaterThan(mean(withLayer), mean(without) + 5, "filled on the picture with the print layer, not the edit's")

        let made = try image(out.appending(path: "healed.tif"))
        XCTAssertEqual(made.bitsPerComponent, 16)
        let (a, b) = (try samples(out.appending(path: "plain.tif")), try samples(out.appending(path: "healed.tif")))
        XCTAssertNotEqual(sample(a, width: 96, 48, 32), sample(b, width: 96, 48, 32), "the remade patch shows where healed")
        XCTAssertEqual(sample(a, width: 96, 2, 2), sample(b, width: 96, 2, 2))
        XCTAssertEqual(try names(heals), [], "nothing saved: the remade patches live only for the export")
        XCTAssertEqual(try names(copy), ["IMG_1.JPG", "IMG_1.xmp"])
    }

    func testWithoutTheModelAPrintWithALayerAndHealsFailsBeforeAnythingIsMade() async throws {
        let engine = try engine()
        let copy = try folder("copy"), out = try folder("Prints")
        let original = try original(in: copy)
        let result = await printer(engine, layer: PrintLayer(offsets: ["light.exposure": 1]), proof: SoftProofSettings(),
                                   heals: healLayer(sidecar: copy.appending(path: "IMG_1.xmp")), filler: { throw NeuralFillError.modelMissing })
            .export(original, to: out.appending(path: "IMG_1.tif"), expecting: nil, metadata: .none)
        XCTAssertEqual(result, .failed(PrintWords.healsNotRemade(PrintWords.healModelMissing)))
        XCTAssertEqual(try names(out), [])
    }

    func testCurrentHealsBlockNoPrintButStillBlockA16BitPlainExport() {
        let layer = healLayer(sidecar: root.appending(path: "x.xmp"))
        let print = PrintJob.renderSettings(ExportSettings())
        XCTAssertNil(NeuralExportCheck.blocking(.current(layer), print, forPrint: true))
        XCTAssertEqual(NeuralExportCheck.blocking(.current(layer), print), .sixteenBit, "a plain export is as before")
        XCTAssertEqual(NeuralExportCheck.blocking(.blocked(.stale(count: 1)), print, forPrint: true), .stale(count: 1), "a stale heal still blocks a print")
    }

    func testThe16BitCompositeMatchesThe8BitOneOnAnSRGBPicture() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func grey(_ depth: Int) throws -> CGImage {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: depth, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)))
            ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
            return try XCTUnwrap(ctx.makeImage())
        }
        var patch = checker(48, 32)
        for i in 0..<16 { patch.rgba[i * 4 + 3] = UInt8(i * 16) }
        let layer = healLayer(sidecar: root.appending(path: "x.xmp"))
        let eight = try XCTUnwrap(NeuralExportComposite.composited(layer, over: try grey(8), read: { _, _ in patch }))
        let deep = try XCTUnwrap(NeuralExportComposite.composited16(layer, over: try grey(16), read: { _, _ in patch }))
        XCTAssertEqual(deep.bitsPerComponent, 16)
        let a = try XCTUnwrap(PixelBlend.buffer(eight, depth: 8, space: space)), b = try XCTUnwrap(PixelBlend.buffer(deep, depth: 16, space: space))
        var worst = 0
        b.bytes.withUnsafeBytes { raw in
            for i in 0..<(96 * 64 * 4) where i % 4 != 3 {
                let wide = Double(raw.load(fromByteOffset: i * 2, as: UInt16.self)) / 257
                worst = max(worst, abs(Int(wide.rounded()) - Int(a.bytes[i])))
            }
        }
        XCTAssertLessThanOrEqual(worst, 1, "the same picture, to 8-bit rounding")
        XCTAssertNil(NeuralExportComposite.composited16(layer, over: try grey(16), read: { _, _ in nil }), "a missing patch fails")
    }

    // MARK: Without the engine

    func testAProfileThatCantBePrintedToIsNamedBeforeAnythingIsMade() throws {
        XCTAssertNil(PrintConversion.problem(SoftProofSettings()))
        var proof = SoftProofSettings()
        proof.profilePath = try rgbProfile().path
        XCTAssertNil(PrintConversion.problem(proof))
        let junk = root.appending(path: "junk.icc")
        try Data("not a profile".utf8).write(to: junk)
        proof.profilePath = junk.path
        XCTAssertNotNil(PrintConversion.problem(proof))
    }

    func testTheLayerAddsToTheEditsValuesHeldToRange() {
        let catalogue = ControlCatalogue([
            Control(id: "light.exposure", label: "Exposure", section: "Light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
            Control(id: "light.contrast", label: "Contrast", section: "Light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
        ])
        let layer = PrintLayer(offsets: ["light.exposure": 0.5, "light.contrast": 80, "unknown.control": 3, "color.saturation": 0])
        XCTAssertEqual(layer.values(over: ["light.exposure": 1.25, "light.contrast": 50], in: catalogue),
                       ["light.exposure": 1.75, "light.contrast": 100])
        XCTAssertEqual(PrintLayer().values(over: ["light.exposure": 1], in: catalogue), [:])
    }

    // MARK: The sheet

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [(URL, ExportSettings, PrintJob)] = []
        private var plainCount = 0
        var prints: [(URL, ExportSettings, PrintJob)] { lock.withLock { made } }
        var plain: Int { lock.withLock { plainCount } }
        func add(_ original: URL, _ settings: ExportSettings, _ job: PrintJob) { lock.withLock { made.append((original, settings, job)) } }
        func addPlain() { lock.withLock { plainCount += 1 } }
    }

    func testTheSheetForPrintFixesTheRenderAndHandsEachPhotoItsLayerAndThePrintSetup() async throws {
        let shoot = try folder("Originals"), out = try folder("Prints")
        let (a, b) = (shoot.appending(path: "a.jpg"), shoot.appending(path: "b.jpg"))
        try Data([1]).write(to: a)
        try Data([1]).write(to: b)
        let layer = PrintLayer(offsets: ["light.exposure": 0.3])
        let ask = ExportAsk(files: [a, b], persona: nil, startFolder: nil, forPrint: true, printLayers: [a: layer])
        var proof = SoftProofSettings()
        proof.intent = .relative
        var saved: [SoftProofSettings] = []
        let calls = Calls()
        let m = ExportSheetModel(request: ask, preferences: PreferencesStore(folder: nil), runner: { [calls] _, _, _, _, _ in
            calls.addPlain()
            return .done
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none },
           proof: proof, saveProof: { saved.append($0) }, printRunner: { [calls] original, _, settings, _, _, job in
            calls.add(original, settings, job)
            return .done
        })
        XCTAssertTrue(m.forPrint)
        XCTAssertEqual(m.settings.format, .tiff)
        XCTAssertEqual(m.settings.colourSpace, .adobeRGB)
        XCTAssertEqual(m.settings.bitDepth, 16)
        m.printSettings?.blackPointCompensation = false
        XCTAssertEqual(saved.last?.blackPointCompensation, false, "a change is kept as Soft Proof's")
        m.chooseDestination(out)
        await m.run()
        XCTAssertEqual(calls.plain, 0)
        XCTAssertEqual(calls.prints.map(\.0), [a, b])
        XCTAssertEqual(calls.prints.map(\.2.layer), [layer, nil])
        XCTAssertEqual(calls.prints.first?.2.proof.intent, .relative)
        XCTAssertEqual(calls.prints.first?.2.proof.blackPointCompensation, false)
        XCTAssertEqual(PrintJob.renderSettings(try XCTUnwrap(calls.prints.first?.1)),
                       ExportSettings(format: .tiff, colourSpace: .adobeRGB, bitDepth: 16, compression: .lzw))
    }

    func testPrintsRememberTheirOwnFolderApartFromPlainExports() throws {
        let shoot = try folder("Originals"), prints = try folder("Prints"), finals = try folder("Finals")
        let a = shoot.appending(path: "a.jpg")
        try Data([1]).write(to: a)
        let store = PreferencesStore(folder: try folder("prefs"))
        func sheet(forPrint: Bool) -> ExportSheetModel {
            ExportSheetModel(request: ExportAsk(files: [a], persona: "dinidh", startFolder: nil, forPrint: forPrint), preferences: store,
                             pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none })
        }
        sheet(forPrint: false).chooseDestination(finals)
        sheet(forPrint: true).chooseDestination(prints)
        XCTAssertEqual(sheet(forPrint: true).pickerStart?.standardizedFileURL.path, prints.standardizedFileURL.path)
        XCTAssertEqual(sheet(forPrint: false).pickerStart?.standardizedFileURL.path, finals.standardizedFileURL.path)
        let again = PreferencesStore(folder: root.appending(path: "prefs", directoryHint: .isDirectory))
        XCTAssertEqual(ExportDestinations.last(for: "dinidh", forPrint: true, in: again)?.standardizedFileURL.path, prints.standardizedFileURL.path,
                       "kept in preferences.json under its own key")
        XCTAssertEqual(ExportDestinations.last(for: "dinidh", in: again)?.standardizedFileURL.path, finals.standardizedFileURL.path)
        XCTAssertNil(ExportDestinations.last(for: "intrepid-libertine", forPrint: true, in: again), "per persona")
    }

    func testAProfileThatCantBePrintedToKeepsExportOff() throws {
        let shoot = try folder("Originals"), out = try folder("Prints")
        let a = shoot.appending(path: "a.jpg")
        try Data([1]).write(to: a)
        let junk = root.appending(path: "junk.icc")
        try Data("not a profile".utf8).write(to: junk)
        var proof = SoftProofSettings()
        proof.profilePath = junk.path
        let m = ExportSheetModel(request: ExportAsk(files: [a], persona: nil, startFolder: nil, forPrint: true),
                                 preferences: PreferencesStore(folder: nil), pixels: { _ in nil }, calibrator: { _, _ in nil },
                                 planDelay: .zero, neuralCheck: { _ in .none }, proof: proof)
        m.chooseDestination(out)
        XCTAssertNotNil(m.printProblem)
        XCTAssertEqual(m.startBlocker, m.printProblem)
        m.printSettings?.profilePath = nil
        XCTAssertNil(m.printProblem)
    }
}
