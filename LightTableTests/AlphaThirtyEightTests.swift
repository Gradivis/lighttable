//
//  AlphaThirtyEightTests.swift
//  LightTableTests
//
//  Alpha 38: previews as WebP (quality 80, 1600 px on the long edge) made with the bundled libwebp, old JPEG
//  previews still read. Alpha 49: made into the preview cache, the old ones copied from. Every photo is a generated one in a temporary folder; nothing real is read.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

final class AlphaThirtyEightTests: XCTestCase {
    private var root: URL!
    private var shoot: URL!
    private var working: URL!
    private let fm = FileManager.default
    private var savedCache: URL?

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableAlpha38-\(UUID().uuidString)", directoryHint: .isDirectory)
        shoot = root.appending(path: "Photoshoot", directoryHint: .isDirectory)
        working = root.appending(path: "Working copy", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: working.appending(path: "2026-11-15"), withIntermediateDirectories: true)
        savedCache = PreviewCache.root
        PreviewCache.root = root.appending(path: "Previews", directoryHint: .isDirectory)
        PreviewCache.forgetKeys()
    }

    override func tearDownWithError() throws {
        if let savedCache { PreviewCache.root = savedCache }
        PreviewCache.forgetKeys()
        if let root { try? fm.removeItem(at: root) }
    }

    // MARK: Fixtures

    /// A photo-like image: smooth gradients with sensor-like noise, so neither encoder gets an easy ride.
    private func noisyImage(width: Int = 3000, height: Int = 2000) -> CGImage {
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let base = [Double(x) / Double(width) * 200, Double(y) / Double(height) * 180, 120 + 60 * sin(Double(x + y) / 300)]
                for c in 0..<3 { pixels[i + c] = UInt8(max(0, min(255, base[c] + Double(Int.random(in: -18...18, using: &generator))))) }
            }
        }
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return context.makeImage()!
    }

    private func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.95) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// An original in the working copy and its index entry.
    private func original(_ name: String = "IMG_0001.JPG", image: CGImage? = nil, bytes: Data? = nil) throws -> (OriginalEntry, URL) {
        let path = "2026-11-15/\(name)"
        let url = working.appending(path: path)
        if let bytes { try bytes.write(to: url) } else { try writeJPEG(image ?? noisyImage(width: 300, height: 200), to: url) }
        let size = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.size] as? Int64)
        let entry = OriginalEntry(path: path, size: size, modified: .now, captured: nil, bodySerial: nil, imageUniqueID: nil, fileNumber: 1,
                                  shutterCount: nil, sha256: try Ingest.hash(url), ingested: .now, source: "Generated")
        return (entry, url)
    }

    private func legacyJPEG(for entry: OriginalEntry) -> URL {
        Previews.file(for: entry, in: shoot).deletingPathExtension().appendingPathExtension("jpg")
    }

    // MARK: Alpha 49: the same previews, made into the preview cache

    private var cache: URL { root.appending(path: "Previews", directoryHint: .isDirectory) }

    private var photoshoot: Photoshoot {
        Photoshoot(folder: shoot, record: PhotoshootRecord(json: ["id": "ps-38", "name": "Rooftops", "photoDumpPath": working.path]))
    }

    /// What the photoshoot's screen does for these originals: the cache's previews, then each missing one made.
    private func fill(_ entries: [OriginalEntry]) -> (shown: [String: URL], failed: [String]) {
        let plan = PreviewCache.plan(.originals, files: entries.map { working.appending(path: $0.path) }, listed: working, shoot: photoshoot)
        var shown = plan.shown, failed: [String] = []
        for work in plan.work {
            if let url = PreviewCache.make(work) { shown[work.key] = url } else { failed.append(work.key) }
        }
        return (shown, failed.sorted())
    }

    // MARK: Tests

    func testPreviewIsWebPAt1600OnTheLongEdgeAndImageIOReadsIt() throws {
        let (entry, url) = try original(image: noisyImage())
        let preview = try XCTUnwrap(PreviewCache.make(.originals, key: entry.path, source: url, shoot: photoshoot))
        XCTAssertEqual(fill([entry]).shown[entry.path], preview, "found again, not made again")
        XCTAssertEqual(preview.pathExtension, "webp")
        XCTAssertEqual(preview.lastPathComponent, "IMG_0001.JPG-\(try XCTUnwrap(PreviewCache.digest(.originals, of: url))).webp", "alpha 70: named by PreviewKey")
        XCTAssertEqual(preview.deletingLastPathComponent().standardizedFileURL, cache.appending(path: "ps-38/originals/2026-11-15", directoryHint: .isDirectory).standardizedFileURL)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(preview as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(max(image.width, image.height), 1600)
        XCTAssertEqual(image.height, 1067, accuracy: 1)
        XCTAssertNil(try fm.contentsOfDirectory(atPath: preview.deletingLastPathComponent().path).first { $0.hasPrefix(".") }, "no partial file left")
    }

    func testAnOldJPEGPreviewIsCopiedIntoTheCacheAndLeftAsItWas() throws {
        let (entry, _) = try original()
        try OriginalsIndex.add([entry], in: shoot, photoshoot: "ps-38")
        let old = legacyJPEG(for: entry)
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeJPEG(noisyImage(width: 160, height: 100), to: old)
        let before = try Data(contentsOf: old)

        let copy = try XCTUnwrap(fill([entry]).shown[entry.path])
        XCTAssertEqual(copy.pathExtension, "jpg", "a JPEG preview stays a JPEG")
        XCTAssertEqual(try Data(contentsOf: copy), before)
        XCTAssertFalse(fm.fileExists(atPath: Previews.file(for: entry, in: shoot).path), "no WebP made beside the old JPEG")
        XCTAssertEqual(try Data(contentsOf: old), before, "the JPEG preview is left as it was")
        XCTAssertEqual(fill([entry]).shown[entry.path], copy, "found in the cache the next time")
    }

    func testAMissingPreviewIsMadeAgainAsWebP() throws {
        let (entry, _) = try original()
        let made = fill([entry])
        XCTAssertEqual(made.failed, [])
        XCTAssertEqual(try XCTUnwrap(made.shown[entry.path]).pathExtension, "webp")
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: Previews.folderName).path), "nothing in the photoshoot's folder")
    }

    func testACorruptFileGetsNoPreview() throws {
        let (raw, _) = try original("IMG_0002.CR3", bytes: Data("not an image, not even close".utf8))
        let jpeg = try original("IMG_0003.JPG", image: noisyImage(width: 300, height: 200)).0
        let cut = working.appending(path: "2026-11-15/IMG_0004.JPG")
        try Data(try Data(contentsOf: working.appending(path: jpeg.path)).prefix(200)).write(to: cut)
        let truncated = try original("IMG_0004.JPG", bytes: try Data(contentsOf: cut)).0
        let made = fill([raw, truncated])
        XCTAssertEqual(made.failed, [raw.path, truncated.path])
        XCTAssertTrue(made.shown.isEmpty)
    }

    func testTheWebPPreviewIsSmallerThanTheOldJPEGOne() throws {
        let (entry, url) = try original(image: noisyImage())
        let preview = try XCTUnwrap(PreviewCache.make(.originals, key: entry.path, source: url, shoot: photoshoot))
        let webp = try XCTUnwrap(fm.attributesOfItem(atPath: preview.path)[.size] as? Int)
        let jpeg = root.appending(path: "old.jpg")
        try writeJPEG(try XCTUnwrap(Previews.image(url)), to: jpeg, quality: 0.85)
        let old = try XCTUnwrap(fm.attributesOfItem(atPath: jpeg.path)[.size] as? Int)
        XCTAssertLessThan(webp, old)
        print("Alpha 38 preview sizes: WebP q80 \(webp) bytes, JPEG q0.85 \(old) bytes (\(100 - webp * 100 / old)% smaller)")
    }

    func testRecordsAndOriginalsAreLeftUntouched() throws {
        let gallery = shoot.appending(path: "gallery.json")
        let record = shoot.appending(path: "photoshoot.json")
        try Data(#"{"name":"Rooftops"}"#.utf8).write(to: gallery)
        try Data(#"{"id":"ps-1","photoDumpPath":"x"}"#.utf8).write(to: record)
        let (entry, url) = try original()
        let files = [gallery, record, url]
        func state() throws -> [[FileAttributeKey: Any]] { try files.map { try fm.attributesOfItem(atPath: $0.path) } }
        let bytes = try files.map { try Data(contentsOf: $0) }
        let before = try state()

        XCTAssertEqual(fill([entry]).failed, [])
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, bytes)
        for (a, b) in zip(before, try state()) {
            XCTAssertEqual(a[.modificationDate] as? Date, b[.modificationDate] as? Date)
            XCTAssertEqual(a[.size] as? Int, b[.size] as? Int)
        }
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: shoot.path)), ["gallery.json", "photoshoot.json"], "alpha 49: no previews/ here")
    }

    func testAWriteOutsideTheCacheIsRefused() throws {
        let (_, url) = try original()
        XCTAssertFalse(Previews.write(from: url, to: shoot.appending(path: "previews/x.webp")))
        XCTAssertFalse(Previews.write(from: url, to: cache.appending(path: "../escape.webp")))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path), [])
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "escape.webp").path))
    }
}
