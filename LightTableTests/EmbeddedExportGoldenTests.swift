//
//  EmbeddedExportGoldenTests.swift
//  LightTableTests
//
//  E1: the embedded export against the CLI's recorded golden (s2-export-0.21.1, the
//  equivalence anchor), and a three-photo batch (two made-up JPEGs and a scratch copy of the approved CR2) for upstream
//  #4183 (a batch's CR2 exported at a low resolution) and #4453 (the preview not matching the export). Slow: run on
//  purpose (`-only-testing:LightTableTests/EmbeddedExportGoldenTests`). The batch's made-up photos are recorded as
//  goldens with LT_RECORD_GOLDEN=1, once; no golden of the CR2 is ever stored (it is a real photo). Nothing is deleted.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class EmbeddedExportGoldenTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var goldens: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/Goldens", directoryHint: .isDirectory)
    }
    private var recording: Bool { ProcessInfo.processInfo.environment["LT_RECORD_GOLDEN"] == "1" }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableExportGolden-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Exactly AlphaSeventyFiveTests' procedural picture, the original the CLI golden was recorded from.
    private func procedural(at url: URL, flat: Bool = false) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if flat {
            ctx.setFillColor(CGColor(red: 0.3, green: 0.55, blue: 0.4, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        } else {
            let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1), CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)] as CFArray, locations: nil)!
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 96, y: 64), options: [])
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func rgba(_ url: URL) throws -> RenderedImage {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil))
        let (w, h) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return RenderedImage(width: w, height: h, stride: w * 4, rgba: Data(bytes), requestID: 0)
    }

    private func cr2Copy(in folder: URL) throws -> URL {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        let raw = folder.appending(path: "IMG_3.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        return raw
    }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
    }

    /// The loupe's picture of `original` at a `side` box, as a golden (recorded in a scratch folder) for the export to
    /// be compared with: #4453.
    private func preview(_ original: URL, side: Int, engine: EmbeddedRenderEngine, as name: String) async throws -> URL {
        let photo = try await engine.open(original)
        let picture = try await engine.render(RenderRequest(photo: photo, width: side, height: side, requestID: 1))
        await engine.closePhoto(photo)
        let folder = try folder("previews")
        XCTAssertEqual(try GoldenHarness.check(picture, named: name, in: folder, record: true), .recorded)
        return folder
    }

    func testTheEmbeddedJpegMatchesTheCLIGolden() async throws {
        let copy = try folder("copy"), finals = try folder("finals")
        let original = copy.appending(path: "IMG_1.JPG")
        try procedural(at: original)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: copy.appending(path: "IMG_1.xmp"))
        let exporter = EmbeddedFinalExporter(engine: try engine(), settings: ExportSettings(quality: LightCraft.jpegQuality), protectedFolders: [])
        let target = finals.appending(path: "IMG_1.jpg")
        let result = await exporter.export(original, to: target, expecting: nil)
        XCTAssertEqual(result, .done)
        let image = try rgba(target)
        XCTAssertEqual([image.width, image.height], [96, 64])
        let outcome = try GoldenHarness.check(image, named: "s2-export-\(PreviewKey.engineVersion)", in: goldens, tolerance: .init(channel: 4, pixels: 0.02))
        XCTAssertEqual(outcome, .matches, "the embedded export does not match what lightcraft-cli made")
    }

    func testABatchOfThreeWithACR2IsFullSizeAndMatchesThePreview() async throws {
        let copy = try folder("copy"), finals = try folder("finals"), small = try folder("small")
        let graded = copy.appending(path: "IMG_1.JPG"), flat = copy.appending(path: "IMG_2.JPG")
        try procedural(at: graded)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: copy.appending(path: "IMG_1.xmp"))
        try procedural(at: flat, flat: true)
        let raw = try cr2Copy(in: copy)
        let engine = try engine()
        let batch = [graded, flat, raw]

        // Full size: #4183, the CR2 in a batch comes out at its own full size, as the loupe's full-size picture is.
        let full = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(quality: LightCraft.jpegQuality), protectedFolders: [])
        let (outcomes, notStarted) = await full.exportAll(batch, into: finals)
        XCTAssertEqual(notStarted, 0)
        XCTAssertEqual(outcomes.map(\.result), [.done, .done, .done])
        let rawFull = try await engine.fullSize(raw)
        let rawExport = try rgba(finals.appending(path: "IMG_3.jpg"))
        XCTAssertEqual([rawExport.width, rawExport.height], [rawFull.width, rawFull.height], "#4183: the batch's CR2 is not full size")
        XCTAssertGreaterThanOrEqual(max(rawExport.width, rawExport.height), 5760, "#4183: the 5D Mark III frame is 5760 px long")

        // The made-up photos are this slice's goldens (recorded once, on purpose).
        for name in ["IMG_1", "IMG_2"] {
            let outcome = try GoldenHarness.check(try rgba(finals.appending(path: "\(name).jpg")), named: "e1-batch-\(name)-\(PreviewKey.engineVersion)",
                                                  in: goldens, tolerance: .init(channel: 4, pixels: 0.02), record: recording)
            XCTAssertTrue(outcome == .matches || outcome == .recorded, "\(name): \(outcome) (record once with LT_RECORD_GOLDEN=1)")
        }

        // #4453: the export at a long edge matches the loupe's picture at that size. Tolerance is a first guess (the
        // export resizes from a larger source with its own filter): tighten or loosen it from the first real run.
        let side = 512
        let sized = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(quality: LightCraft.jpegQuality, longEdge: side), protectedFolders: [])
        let (smallOutcomes, _) = await sized.exportAll(batch, into: small)
        XCTAssertEqual(smallOutcomes.map(\.result), [.done, .done, .done])
        for original in batch {
            let stem = original.deletingPathExtension().lastPathComponent
            let exported = try rgba(small.appending(path: "\(stem).jpg"))
            // The made-up photos are smaller than `side` and never enlarged: their preview is asked at their own size.
            let previews = try await preview(original, side: max(exported.width, exported.height), engine: engine, as: stem)
            let outcome = try GoldenHarness.check(exported, named: stem, in: previews, tolerance: .init(channel: 16, pixels: 0.05))
            XCTAssertEqual(outcome, .matches, "#4453: \(original.lastPathComponent)'s export does not match its preview")
        }
    }
}
