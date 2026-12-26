//
//  ExportRealSizesTests.swift
//  LightTableTests
//
//  The Export sheet's size estimate (ExportJob.swift estimatedBytes, bytesPerPixel) against real exports of the approved
//  CR2 (LT_RAW_SAMPLE), one per format, through the sheet model and the real EmbeddedFinalExporter, the same path as
//  ExportSheetModel.liveRunner (ExportJob.swift:449) but with this test's own engine. Skipped without the sample.
//  The estimate is content-blind and measured on this very photo.
//  Everything is written to a unique $TMPDIR folder and removed with the run root at bundle end.
//

import CoreGraphics
import ImageIO
import LightTableKit
import XCTest

@MainActor
final class ExportRealSizesTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    /// A real file may land at 0.8 to 1.25 times its estimate (the estimate is a content-blind rate).
    private let band = 0.8...1.25

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableExportRealSizes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private struct Case {
        var label: String
        var format: ExportSettings.Format
        var quality = 100.0
        var bitDepth = 8
        var compression: ExportSettings.Compression = .lzw
        var tiffCompressionTag: Int?
    }

    func testEachFormatOfTheRealCR2ExportsAtTheEstimatedSizeWithTheRightDepth() async throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample: set LT_RAW_SAMPLE to the approved CR2")
        let originals = try folder("Originals")
        let raw = originals.appending(path: "IMG_1.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let defaults = PreferencesStore(folder: nil)

        let cases: [Case] = [
            Case(label: "JPEG 100", format: .jpeg, quality: 100),
            Case(label: "JPEG 95", format: .jpeg, quality: 95),
            Case(label: "PNG 8", format: .png),
            Case(label: "PNG 16", format: .png, bitDepth: 16),
            Case(label: "TIFF 8 LZW", format: .tiff, compression: .lzw, tiffCompressionTag: 5),
            Case(label: "TIFF 8 none", format: .tiff, compression: .none, tiffCompressionTag: 1),
            Case(label: "TIFF 16 LZW", format: .tiff, bitDepth: 16, compression: .lzw, tiffCompressionTag: 5),
            Case(label: "TIFF 16 none", format: .tiff, bitDepth: 16, compression: .none, tiffCompressionTag: 1),
        ]
        var report: [String] = []
        for (n, c) in cases.enumerated() {
            let model = ExportSheetModel(
                request: ExportAsk(files: [raw], persona: nil, startFolder: nil, protectedFolders: []), preferences: defaults,
                runner: { original, folder, settings, metadata, protected in
                    let made = await EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: protected)
                        .exportAll([original], into: folder, metadata: metadata)
                    return made.outcomes.first?.result ?? .failed("not run")
                },
                planDelay: .zero)
            model.format = c.format
            model.quality = c.quality
            model.bitDepth = c.bitDepth
            model.compression = c.compression
            let out = try folder("Out-\(n)")
            model.chooseDestination(out)
            await model.settled()
            let line = try XCTUnwrap(model.plan.first, c.label)
            let estimate = try XCTUnwrap(model.estimatedBytes(for: line), "\(c.label): the CR2's pixel size is known")
            model.start()
            for _ in 0..<6_000 {
                if case .finished = model.phase { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard case .finished(let summary) = model.phase else { return XCTFail("\(c.label): did not finish") }
            XCTAssertEqual(summary.exported, 1, "\(c.label): \(summary)")
            let file = try XCTUnwrap(try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first, c.label)
            let bytes = try XCTUnwrap(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let ratio = Double(bytes) / Double(estimate)
            report.append("\(c.label): real \(bytes / 1_000_000) MB, estimate \(estimate / 1_000_000) MB, ratio \(String(format: "%.2f", ratio))")
            XCTAssertTrue(band.contains(ratio), "\(c.label): real \(bytes) B against estimate \(estimate) B, ratio \(ratio), band \(band). All so far: \(report)")

            let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil), c.label)
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], c.label)
            XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 5_760, "\(c.label): full size")
            XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 3_840, "\(c.label): full size")
            XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, c.bitDepth, "\(c.label): bit depth")
            if let tag = c.tiffCompressionTag {
                XCTAssertEqual((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCompression] as? Int, tag,
                               "\(c.label): TIFF compression")
            }
        }
        print("EXPORT SIZES \(report)")
    }
}
