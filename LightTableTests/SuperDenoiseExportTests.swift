//
//  SuperDenoiseExportTests.swift
//  LightTableTests
//
//  Slice RF2b, export honours Super Denoise: the plan (blend or not), the 8 and 16-bit buffer mix, the one rewrite of
//  the held temp (pixels and metadata), B's held picture against a fake engine (its temp goes to the Trash), and the
//  exporter on the linked-in engine with made-up JPEG originals standing in for the RAW and its derived file. Files are
//  made in a unique $TMPDIR folder and removed with the run root at bundle end; only the exporter's own hidden temps are moved to the Trash.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

final class SuperDenoiseExportPlanTests: XCTestCase {
    private let derived = URL(fileURLWithPath: "/x/IMG_1.superdenoise.dng")

    func testOffOrAmountZeroIsTheCurrentExport() {
        XCTAssertEqual(SuperDenoiseExportPlan.plan(SuperDenoiseSettings(on: false, amount: 50), derived: derived, exists: true, fresh: true), .plain)
        XCTAssertEqual(SuperDenoiseExportPlan.plan(SuperDenoiseSettings(on: true, amount: 0), derived: derived, exists: false, fresh: false), .plain)
    }

    func testAMissingOrStaleFileIsToBeMade() {
        let on = SuperDenoiseSettings(on: true, amount: 40)
        XCTAssertEqual(SuperDenoiseExportPlan.plan(on, derived: derived, exists: false, fresh: false), .make("its denoised file isn't there"))
        XCTAssertEqual(SuperDenoiseExportPlan.plan(on, derived: derived, exists: true, fresh: false), .make("its denoised file is out of date"))
    }

    func testANoteEndsInOneFullStop() {
        XCTAssertEqual(SuperDenoiseExport.note("a.CR2", "It failed."), "a.CR2 was exported without Neural Denoise: It failed.")
        XCTAssertTrue(SuperDenoiseExport.isNote(SuperDenoiseExport.note("a.CR2", "x")))
    }

    func testAFreshFileBlendsAtTheAmount() {
        XCTAssertEqual(SuperDenoiseExportPlan.plan(SuperDenoiseSettings(on: true, amount: 40), derived: derived, exists: true, fresh: true),
                       .blend(derived: derived, t: 0.4))
    }
}

final class PixelBlendBufferTests: XCTestCase {
    private func buffer(_ value: Int, depth: Int, width: Int = 2, height: Int = 2) -> PixelBlend.Buffer {
        let stride = width * 4 * depth / 8
        var data = Data(count: stride * height)
        data.withUnsafeMutableBytes { raw in
            for index in 0..<(width * 4 * height) {
                if depth == 8 { raw.storeBytes(of: UInt8(value), toByteOffset: index, as: UInt8.self) } else {
                    raw.storeBytes(of: UInt16(value), toByteOffset: index * 2, as: UInt16.self)
                }
            }
        }
        return PixelBlend.Buffer(width: width, height: height, depth: depth, stride: stride, bytes: data)
    }

    private func values(_ buffer: PixelBlend.Buffer) -> Set<Int> {
        buffer.bytes.withUnsafeBytes { raw in
            Set((0..<(buffer.bytes.count * 8 / buffer.depth)).map {
                buffer.depth == 8 ? Int(raw.load(fromByteOffset: $0, as: UInt8.self)) : Int(raw.load(fromByteOffset: $0 * 2, as: UInt16.self))
            })
        }
    }

    func testTheEndsAreAAndB() {
        for depth in [8, 16] {
            let (a, b) = (buffer(10, depth: depth), buffer(200, depth: depth))
            XCTAssertEqual(PixelBlend.lerp(a: a, b: b, t: 0), a)
            XCTAssertEqual(PixelBlend.lerp(a: a, b: b, t: 1), b)
        }
    }

    func testTheMidpoint8Bit() {
        XCTAssertEqual(values(PixelBlend.lerp(a: buffer(100, depth: 8), b: buffer(200, depth: 8), t: 0.5)), [150])
        XCTAssertEqual(values(PixelBlend.lerp(a: buffer(200, depth: 8), b: buffer(100, depth: 8), t: 0.25)), [175])
    }

    func testTheMidpoint16Bit() {
        XCTAssertEqual(values(PixelBlend.lerp(a: buffer(0, depth: 16), b: buffer(65535, depth: 16), t: 0.5)), [32768])
        XCTAssertEqual(values(PixelBlend.lerp(a: buffer(40000, depth: 16), b: buffer(20000, depth: 16), t: 0.25)), [35000])
    }

    func testADifferentSizeOrDepthIsA() {
        let a = buffer(10, depth: 8)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: buffer(200, depth: 8, width: 3), t: 0.5), a)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: buffer(200, depth: 16), t: 0.5), a)
    }
}

final class SuperDenoiseExportFileTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableRF2b-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func flat(_ value: Int, depth: Int = 8, width: Int = 8, height: Int = 6) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = depth == 16 ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: depth, bytesPerRow: 0, space: space, bitmapInfo: info))
        let level = CGFloat(value) / CGFloat(depth == 8 ? 255 : 65535)
        ctx.setFillColor(CGColor(colorSpace: space, components: [level, level, level, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func write(_ image: CGImage, _ url: URL, _ type: UTType, properties: [CFString: Any] = [:]) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = 1.0
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func read(_ url: URL) throws -> (image: CGImage, properties: [CFString: Any]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return (try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:])
    }

    /// The centre pixel's red value as stored (no colour conversion: drawn into the file's own space and depth).
    private func centre(_ image: CGImage) throws -> Int {
        let space = try XCTUnwrap(image.colorSpace)
        let buffer = try XCTUnwrap(PixelBlend.buffer(image, depth: image.bitsPerComponent, space: space))
        let offset = (buffer.height / 2) * buffer.stride + (buffer.width / 2) * 4 * buffer.depth / 8
        return buffer.bytes.withUnsafeBytes { raw in
            buffer.depth == 16 ? Int(raw.load(fromByteOffset: offset, as: UInt16.self)) : Int(raw.load(fromByteOffset: offset, as: UInt8.self))
        }
    }

    func testThePNGFinalIsTheMixAndKeepsItsProfile() throws {
        let file = root.appending(path: ".a.png.lt-export-1")
        try write(try flat(200), file, .png)
        var notes: [String] = []
        XCTAssertNil(SuperDenoiseExport.finish(file, mix: (try flat(100), 0.5), layer: nil, settings: ExportSettings(format: .png),
                                               name: "a.CR2", notes: &notes))
        XCTAssertEqual(notes, [])
        let (image, properties) = try read(file)
        XCTAssertEqual(try centre(image), 150)
        XCTAssertTrue((properties[kCGImagePropertyProfileName] as? String ?? "").contains("sRGB"))
    }

    func testA16BitPNGIsMixedAt16Bits() throws {
        let file = root.appending(path: ".a.png.lt-export-2")
        try write(try flat(60000, depth: 16), file, .png)
        var notes: [String] = []
        XCTAssertNil(SuperDenoiseExport.finish(file, mix: (try flat(20000, depth: 16), 0.25), layer: nil, settings: ExportSettings(format: .png, bitDepth: 16),
                                               name: "a.CR2", notes: &notes))
        let image = try read(file).image
        XCTAssertEqual(image.bitsPerComponent, 16)
        XCTAssertEqual(try centre(image), 50000, accuracy: 2)
    }

    /// The bytes of the file's EXIF block (JPEG APP1 `Exif`, PNG `eXIf`), where TIFF Artist, Copyright and ImageDescription
    /// live. ImageIO does not report a JPEG's or PNG's Artist in its TIFF dictionary even when it is there, so the block is
    /// read (as ExportCreditWriterTests does).
    private func exifBlock(_ url: URL) throws -> Data? {
        let data = try Data(contentsOf: url)
        let png = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let marker = png ? Data("eXIf".utf8) : Data("Exif\0\0".utf8)
        guard let at = data.range(of: marker) else { return nil }
        let length = png ? data[(at.lowerBound - 4)..<at.lowerBound].reduce(0) { $0 << 8 | Int($1) }
            : Int(data[at.lowerBound - 2]) << 8 | Int(data[at.lowerBound - 1])
        return data[at.upperBound..<min(data.count, at.upperBound + length)]
    }

    private func xmp(_ url: URL, _ path: String) throws -> String? {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, path as CFString) as String? }
    }

    func testTheFinalKeepsArtistCopyrightDescriptionCommentIPTCAndXMP() throws {
        for (type, name) in [(UTType.jpeg, ".a.jpg.lt-export-3"), (UTType.png, ".a.png.lt-export-5")] {
            let file = root.appending(path: name)
            try write(try flat(200), file, type, properties: [
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "RF2b Artist", kCGImagePropertyTIFFCopyright: "(c) RF2b Holder",
                                                 kCGImagePropertyTIFFImageDescription: "RF2b description"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "RF2b comment"],
                kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCByline: ["RF2b Artist"], kCGImagePropertyIPTCCopyrightNotice: "(c) RF2b Holder"]])
            var notes: [String] = []
            XCTAssertNil(SuperDenoiseExport.finish(file, mix: (try flat(100), 0.5), layer: nil, settings: ExportSettings(format: type == .png ? .png : .jpeg),
                                                   name: "a.CR2", notes: &notes))
            let (image, properties) = try read(file)
            XCTAssertEqual(try centre(image), 150, accuracy: 2, name)
            let exif = try XCTUnwrap(try exifBlock(file), "\(name): an EXIF block")
            for text in ["RF2b Artist", "(c) RF2b Holder", "RF2b description"] {
                XCTAssertNotNil(exif.range(of: Data(text.utf8)), "\(name): EXIF holds \(text)")
            }
            XCTAssertEqual((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCopyright] as? String, "(c) RF2b Holder", name)
            XCTAssertEqual((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] as? String, "RF2b comment", name)
            XCTAssertEqual(try xmp(file, "dc:creator[0]"), "RF2b Artist", name)
            XCTAssertEqual(try xmp(file, "dc:description[x-default]"), "RF2b description", name)
            XCTAssertTrue((properties[kCGImagePropertyProfileName] as? String ?? "").contains("sRGB"), name)
            if type == .jpeg {
                let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
                XCTAssertEqual(iptc?[kCGImagePropertyIPTCByline] as? [String], ["RF2b Artist"], name)
                XCTAssertEqual(iptc?[kCGImagePropertyIPTCCopyrightNotice] as? String, "(c) RF2b Holder", name)
            }
        }
    }

    func testAMixThatCannotBeMadeLeavesTheFileAloneWithANote() throws {
        let file = root.appending(path: ".a.png.lt-export-4")
        try write(try flat(200), file, .png)
        let before = try Data(contentsOf: file)
        var notes: [String] = []
        XCTAssertNil(SuperDenoiseExport.finish(file, mix: (try flat(100, width: 9), 0.5), layer: nil, settings: ExportSettings(format: .png),
                                               name: "a.CR2", notes: &notes))
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].hasPrefix("a.CR2 was exported without Neural Denoise"))
    }

    func testThePictureIsReadFromItsHeldTempWhichGoesToTheTrash() async throws {
        let target = root.appending(path: "a.png")
        let held = SuperDenoiseExport.pictureTarget(for: target)
        XCTAssertEqual(held.lastPathComponent, "a.superdenoise.png")
        let temp = root.appending(path: ".a.superdenoise.png.lt-export-fake")
        let made = try flat(90)
        let png = try { () throws -> Data in
            let out = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, made, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return out as Data
        }()
        let derived = root.appending(path: "a.superdenoise.dng")
        let picture = await SuperDenoiseExport.picture(derived: derived, for: target, document: "{\"doc\":1}", name: "a.CR2") { file, at, document in
            XCTAssertEqual(file, derived)
            XCTAssertEqual(at, held)
            XCTAssertEqual(document, "{\"doc\":1}")
            try png.write(to: temp)
            return EmbeddedRenderEngine.ExportReply(width: 8, height: 6, temp: temp)
        }
        XCTAssertEqual(picture.notes, [])
        XCTAssertEqual(try centre(try XCTUnwrap(picture.image)), 90)
        XCTAssertFalse(fm.fileExists(atPath: temp.path), "B's temp is moved to the Trash")
    }

    func testAFailedPictureIsANoteAndLeavesNothing() async throws {
        let target = root.appending(path: "a.png")
        struct Boom: LocalizedError { var errorDescription: String? { "the engine said no" } }
        let picture = await SuperDenoiseExport.picture(derived: root.appending(path: "a.superdenoise.dng"), for: target, document: nil,
                                                       name: "a.CR2") { _, _, _ in throw Boom() }
        XCTAssertNil(picture.image)
        XCTAssertEqual(picture.notes, ["a.CR2 was exported without Neural Denoise: the engine said no."])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
    }
}

/// The exporter on the linked-in engine: two flat JPEG originals stand in for the RAW and its derived file.
@MainActor
final class SuperDenoiseExporterTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableRF2bExport-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func original(_ url: URL, grey: CGFloat) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(colorSpace: space, components: [grey, grey, grey, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func centre(_ url: URL) throws -> Int {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        return Int(data[(image.height / 2) * image.bytesPerRow + (image.width / 2) * (image.bitsPerPixel / 8)])
    }

    private func export(_ plan: SuperDenoiseExportPlan, _ original: URL, into finals: URL, engine: EmbeddedRenderEngine) async -> ExportResult {
        var exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(format: .png), protectedFolders: [])
        exporter.neuralCheck = { _ in .none }
        exporter.superDenoiseCheck = { _ in plan }
        return await exporter.export(original, to: finals.appending(path: "a.png"), expecting: nil, metadata: .none)
    }

    func testTheFinalIsTheMixOfBothExportsAndNothingIsLeftBehind() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let photos = try folder("photos")
        let (a, b) = (photos.appending(path: "a.jpg"), photos.appending(path: "b.jpg"))
        try original(a, grey: 0.8)
        try original(b, grey: 0.3)
        let (plainA, plainB, mixed) = (try folder("plainA"), try folder("plainB"), try folder("mixed"))
        let resultA = await export(.plain, a, into: plainA, engine: engine)
        let resultB = await export(.plain, b, into: plainB, engine: engine)
        let resultMix = await export(.blend(derived: b, t: 0.5), a, into: mixed, engine: engine)
        XCTAssertEqual([resultA, resultB, resultMix], [.done, .done, .done])
        let expected = (try centre(plainA.appending(path: "a.png")) + (try centre(plainB.appending(path: "a.png")))) / 2
        XCTAssertEqual(try centre(mixed.appending(path: "a.png")), expected, accuracy: 2)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: mixed.path), ["a.png"], "no temp of A or B is left")
    }

    /// Q1c: a mixed JPEG is drawn on as a 16-bit TIFF and encoded once by the engine (4:4:4 at 98, its YCbCr dither),
    /// never re-encoded by ImageIO (which would make a second generation at 4:2:0); the TIFF leaves nothing behind.
    func testAMixedJPEGIsOneEngineGenerationAt444() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let photos = try folder("photos")
        let (a, b) = (photos.appending(path: "a.jpg"), photos.appending(path: "b.jpg"))
        try original(a, grey: 0.8)
        try original(b, grey: 0.3)
        func jpeg(_ plan: SuperDenoiseExportPlan, _ original: URL, into finals: URL) async -> ExportResult {
            var exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(), protectedFolders: [])
            exporter.neuralCheck = { _ in .none }
            exporter.superDenoiseCheck = { _ in plan }
            return await exporter.export(original, to: finals.appending(path: "a.jpg"), expecting: nil, metadata: .none)
        }
        let (plainA, plainB, mixed) = (try folder("jpegA"), try folder("jpegB"), try folder("jpegMixed"))
        let results = [await jpeg(.plain, a, into: plainA), await jpeg(.plain, b, into: plainB), await jpeg(.blend(derived: b, t: 0.5), a, into: mixed)]
        XCTAssertEqual(results, [.done, .done, .done])
        let expected = (try centre(plainA.appending(path: "a.jpg")) + (try centre(plainB.appending(path: "a.jpg")))) / 2
        XCTAssertEqual(try centre(mixed.appending(path: "a.jpg")), expected, accuracy: 2)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: mixed.path), ["a.jpg"], "no TIFF or temp is left")
        let bytes = [UInt8](try Data(contentsOf: mixed.appending(path: "a.jpg")))
        let frame = try XCTUnwrap((0..<bytes.count - 1).first { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xC0 }, "a baseline frame")
        XCTAssertEqual((0..<3).map { bytes[frame + 11 + $0 * 3] }, [0x11, 0x11, 0x11], "4:4:4, as the engine encodes it")
        let quant = try XCTUnwrap((0..<bytes.count - 1).first { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xDB })
        let plainBytes = [UInt8](try Data(contentsOf: plainA.appending(path: "a.jpg")))
        let plainQuant = try XCTUnwrap((0..<plainBytes.count - 1).first { plainBytes[$0] == 0xFF && plainBytes[$0 + 1] == 0xDB })
        XCTAssertEqual(bytes[quant..<quant + 69], plainBytes[plainQuant..<plainQuant + 69], "the engine's own tables at 98")
    }

    func testWithoutAFreshFileTheExportIsPlainWithItsNote() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let photos = try folder("photos")
        let a = photos.appending(path: "a.jpg")
        try original(a, grey: 0.6)
        let (finals, broken) = (try folder("finals"), try folder("broken"))
        let plain = await export(.without("a.jpg was exported without Neural Denoise: stale."), a, into: finals, engine: engine)
        XCTAssertEqual(plain, .noted(["a.jpg was exported without Neural Denoise: stale."]))
        let result = await export(.blend(derived: photos.appending(path: "gone.dng"), t: 0.5), a, into: broken, engine: engine)
        guard case let .noted(notes) = result else { return XCTFail("a B that fails is a note, not a failure: \(result)") }
        XCTAssertTrue(notes.allSatisfy { $0.hasPrefix("a.jpg was exported without Neural Denoise") })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: broken.path), ["a.png"])
        XCTAssertEqual(try centre(broken.appending(path: "a.png")), try centre(finals.appending(path: "a.png")), accuracy: 1)
    }

    // MARK: DENOISE-EXPORT: the derived file made first

    /// The exporter with a plan that asks for the derived file until `make` has answered.
    private func exportMaking(_ made: SuperDenoiseExport.Made, then blend: SuperDenoiseExportPlan, _ original: URL, into finals: URL,
                              settings: ExportSettings = ExportSettings(format: .png), engine: EmbeddedRenderEngine) async -> (ExportResult, makes: Int) {
        let makes = Count()
        var exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: [])
        exporter.neuralCheck = { _ in .none }
        exporter.superDenoiseCheck = { _ in makes.value > 0 && made == .made ? blend : .make("its denoised file isn't there") }
        exporter.superDenoiseMake = { _ in
            makes.add()
            return made
        }
        let result = await exporter.export(original, to: finals.appending(path: "a.\(settings.format.fileExtension)"), expecting: nil, metadata: .none)
        return (result, makes.value)
    }

    func testAMissingFileIsMadeThenMixedIn() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let photos = try folder("photos")
        let (a, b) = (photos.appending(path: "a.jpg"), photos.appending(path: "b.jpg"))
        try original(a, grey: 0.8)
        try original(b, grey: 0.3)
        let (ready, making) = (try folder("ready"), try folder("making"))
        let known = await export(.blend(derived: b, t: 0.5), a, into: ready, engine: engine)
        let (result, makes) = await exportMaking(.made, then: .blend(derived: b, t: 0.5), a, into: making, engine: engine)
        XCTAssertEqual([known, result], [.done, .done])
        XCTAssertEqual(makes, 1)
        XCTAssertEqual(try centre(making.appending(path: "a.png")), try centre(ready.appending(path: "a.png")))
    }

    func testAFailedDenoiseExportsThePhotoAndSaysWhy() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let a = try folder("photos").appending(path: "a.jpg")
        try original(a, grey: 0.6)
        let finals = try folder("finals")
        let (result, _) = await exportMaking(.failed("Neural Denoise ran out of memory."), then: .plain, a, into: finals, engine: engine)
        XCTAssertEqual(result, .noted(["a.jpg was exported without Neural Denoise: Neural Denoise ran out of memory."]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["a.png"])
    }

    /// Update finals, and an export over finals rendered elsewhere first: a denoise that fails, or a denoised file that
    /// can't be mixed in, leaves the old final as it is.
    func testAFailedDenoiseNeverReplacesAnOldFinal() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let photos = try folder("photos")
        let a = photos.appending(path: "a.jpg")
        try original(a, grey: 0.6)
        let finals = try folder("finals")
        let final = finals.appending(path: "a.jpg")
        try original(final, grey: 0.2)
        let before = try Data(contentsOf: final)
        let stamp = try XCTUnwrap(FileStamp.of(final))
        var exporter = EmbeddedFinalExporter.forFinals(engine: engine, protectedFolders: [])
        exporter.neuralCheck = { _ in .none }
        exporter.superDenoiseCheck = { _ in .make("its denoised file isn't there") }
        exporter.superDenoiseMake = { _ in .failed("Neural Denoise ran out of memory.") }
        let expected = ExpectedFinal(size: stamp.size, modified: stamp.modified)
        let failed = await exporter.export(a, to: final, expecting: expected, metadata: .none)
        XCTAssertEqual(failed, .failed("kept the old final: Neural Denoise ran out of memory."))

        let gone = photos.appending(path: "gone.dng")
        exporter.superDenoiseCheck = { _ in .blend(derived: gone, t: 0.5) }
        let unmixed = await exporter.export(a, to: final, expecting: expected, metadata: .none)
        guard case let .failed(why) = unmixed else { return XCTFail("\(unmixed)") }
        XCTAssertTrue(why.hasPrefix("kept the old final: "), why)
        XCTAssertEqual(try Data(contentsOf: final), before, "the old final's bytes are unchanged")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["a.jpg"], "no .bak and no temp")

        let staging = try folder("staging")
        exporter.superDenoiseCheck = { _ in .make("its denoised file isn't there") }
        let run = ExportRun()
        run.replacing = true
        let staged = await ExportRun.$current.withValue(run) { [exporter] in
            await exporter.export(a, to: staging.appending(path: "a.jpg"), expecting: nil, metadata: .none)
        }
        XCTAssertEqual(staged, .failed("kept the old final: Neural Denoise ran out of memory."))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging.path), [], "nothing to move over the old final")
    }

    func testACancelledDenoiseWritesNothing() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let a = try folder("photos").appending(path: "a.jpg")
        try original(a, grey: 0.6)
        let finals = try folder("finals")
        let (result, _) = await exportMaking(.stopped, then: .plain, a, into: finals, engine: engine)
        XCTAssertEqual(result, .failed(ExportWords.stoppedDenoising))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), [])
    }

    func testAJPEGXLIsRefusedBeforeAnythingIsDenoised() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let a = try folder("photos").appending(path: "a.jpg")
        try original(a, grey: 0.6)
        let (result, makes) = await exportMaking(.made, then: .plain, a, into: try folder("finals"), settings: ExportSettings(format: .jxl), engine: engine)
        XCTAssertEqual(result, .failed(ExportWords.jpegXLDenoise))
        XCTAssertTrue(ExportWords.jpegXLDenoise.contains("Neural Denoise"))
        XCTAssertEqual(makes, 0)
    }
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func add() { lock.withLock { stored += 1 } }
}

/// Denoises by name: `fails` throw, `holds` wait until cancelled, the rest succeed.
private actor NamedRunner: SuperDenoiseRunning {
    let fails: Set<String>
    let holds: Set<String>
    private(set) var runs: [String] = []

    init(fails: Set<String> = [], holds: Set<String> = []) { (self.fails, self.holds) = (fails, holds) }

    var isSetUp: Bool { true }
    func setUp(progress: @escaping SuperDenoiseRunner.Progress) async throws {}

    func run(raw: URL, quality: SuperDenoiseQuality, size: (width: Int, height: Int)?,
             progress: @escaping SuperDenoiseRunner.Progress) async throws -> URL {
        let name = raw.lastPathComponent
        runs.append(name)
        progress(SuperDenoiseProgress(phase: .denoising, fraction: 0.4))
        if fails.contains(name) { throw SuperDenoiseError.failed(step: "denoising", status: 1, detail: "out of memory") }
        if holds.contains(name) { try await Task.sleep(for: .seconds(60)) }
        return SuperDenoisePaths.derived(for: raw)
    }
}

/// The sheet's model over a batch of three, its runner denoising through `SuperDenoiseExport.make` as the exporter does.
@MainActor
final class SuperDenoiseBatchTests: XCTestCase {
    private let fm = FileManager.default

    private func batch(_ denoiser: NamedRunner, lowRes: Bool = false) async throws -> (model: ExportSheetModel, out: URL) {
        let root = fm.testTemporaryDirectory.appending(path: "LightTableDenoiseBatch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let (photos, out) = (root.appending(path: "photos", directoryHint: .isDirectory), root.appending(path: "out", directoryHint: .isDirectory))
        for folder in [photos, out] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let files = ["a.CR2", "b.CR2", "c.CR2"].map { photos.appending(path: $0) }
        for file in files { try Data([1, 2, 3]).write(to: file) }
        let model = ExportSheetModel(request: ExportAsk(files: files), preferences: PreferencesStore(folder: nil), records: [:], runner: { original, folder, settings, _, _ in
            var notes: [String] = []
            switch await SuperDenoiseExport.make(original, runner: denoiser, size: { _ in nil }) {
            case .made: break
            case let .failed(why):
                notes = [SuperDenoiseExport.note(original.lastPathComponent, why)]
                if ExportRun.current?.replacing == true { return .failed(SuperDenoiseExport.keptOld(notes[0])) }
            case .stopped: return .failed(ExportWords.stoppedDenoising)
            }
            let target = folder.appending(path: ExportFileName.name(of: original, versionName: nil, settings: settings))
            do { try Data([1]).write(to: target) } catch { return .failed(error.localizedDescription) }
            return notes.isEmpty ? .done : .noted(notes)
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none })
        model.alsoLowRes = lowRes
        model.chooseDestination(out)
        await model.settled()
        return (model, out)
    }

    private func summary(_ model: ExportSheetModel) throws -> ExportSummary {
        guard case let .finished(summary) = model.phase else {
            XCTFail("not finished: \(model.phase)")
            return ExportSummary()
        }
        return summary
    }

    func testABatchOfThreeNamesTheOneThatWentWithoutIt() async throws {
        let denoiser = NamedRunner(fails: ["b.CR2"])
        let (model, out) = try await batch(denoiser, lowRes: true)
        await model.run()
        let summary = try summary(model)
        XCTAssertEqual(summary.exported, 3)
        XCTAssertTrue(summary.failed.isEmpty)
        XCTAssertTrue(summary.line.contains("without Neural Denoise"), summary.line)
        XCTAssertEqual(summary.withoutDenoise, 2, "b's own file and its low-res copy")
        XCTAssertEqual(summary.details.first, "b.CR2 was exported without Neural Denoise: Neural Denoise ran out of memory. Close other apps and try again.")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".jpg") }.sorted(), ["a.jpg", "b.jpg", "c.jpg"])
        let failedRuns = await denoiser.runs.filter { $0 == "b.CR2" }.count
        XCTAssertEqual(failedRuns, 1, "a photo that failed is not tried again for its low-res copy")
    }

    func testOnlyAPhotoWithAnOldFileCountsAsReplacing() async throws {
        let (model, out) = try await batch(NamedRunner(fails: ["a.CR2", "b.CR2"]))
        let old = out.deletingLastPathComponent().appending(path: "old", directoryHint: .isDirectory)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appending(path: "b.jpg"))
        model.replacesIn = old
        await model.run()
        let summary = try summary(model)
        XCTAssertEqual(summary.failed.map(\.name), ["b.CR2"])
        XCTAssertEqual(summary.withoutDenoise, 1, "a is a new file: it goes out plain, with its note")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.path).sorted(), ["a.jpg", "c.jpg"])
        XCTAssertEqual(try Data(contentsOf: old.appending(path: "b.jpg")), Data("old".utf8))
    }

    func testCancelWhileTheSecondDenoisesStopsItAndSaysItIsDenoising() async throws {
        let (model, out) = try await batch(NamedRunner(holds: ["b.CR2"]))
        let run = Task { await model.run() }
        for _ in 0..<500 where model.stage != "Denoising b.CR2… 40%" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.stage, "Denoising b.CR2… 40%")
        model.cancel()
        await run.value
        let summary = try summary(model)
        XCTAssertEqual([summary.exported, summary.failed.count, summary.notStarted], [1, 0, 2])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.path), ["a.jpg"])
    }
}
