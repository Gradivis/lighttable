import XCTest
import ImageIO
import LightTableKit

/// Alpha 68: a Fujifilm RAF behaves like a CR2 (listed, a thumbnail, a preview).
final class AlphaSixtyEightTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: LightTestRunRoot.path).appending(path: "lt-alpha68-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func sample(_ env: String, _ path: String) throws -> URL {
        let path = ProcessInfo.processInfo.environment[env] ?? TestSamples.folder + path
        try XCTSkipUnless(fm.fileExists(atPath: path), "no sample at \(path)")
        return URL(fileURLWithPath: path)
    }
    private func raf() throws -> URL { try sample("LT_RAF_SAMPLE", "/lt-raf-sample/DSCF6996.RAF") }
    private func cr2() throws -> URL { try sample("LT_RAW_SAMPLE", "/lt-raw-sample/5DM39758.CR2") }

    /// A header with the RAF magic and this offset and length, then `body`.
    private func fake(_ name: String, offset: UInt32, length: UInt32, body: Data) throws -> URL {
        var data = Data("FUJIFILMCCD-RAW 0201FF129502X-T2".utf8)
        data.append(Data(count: RafPreview.headerSize - data.count))
        for (at, value) in [(RafPreview.offsetAt, offset), (RafPreview.lengthAt, length)] {
            data.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: value.bigEndian) { Data($0) })
        }
        data.append(body)
        let url = root.appending(path: name)
        try data.write(to: url)
        return url
    }

    func testRAFIsAnImageInAnyCase() {
        for name in ["x.RAF", "x.raf", "x.Raf"] { XCTAssertTrue(Originals.isImage(URL(fileURLWithPath: "/tmp/" + name)), name) }
    }

    func testTheHeaderOffsetsMatchTheSample() throws {
        let sample = try raf()  // outside XCTUnwrap, which reports a skip as a failure
        let jpeg = try XCTUnwrap(RafPreview.jpeg(sample))
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil), "the embedded JPEG decodes")
    }

    func testTheRealRAFHasAThumbnailAndAPreview() throws {
        let url = try raf()
        let tile = try XCTUnwrap(Thumbnails.makeThumbnail(url, size: 400))
        XCTAssertEqual(max(tile.width, tile.height), 400)
        let preview = try XCTUnwrap(PreviewCache.image(url))
        XCTAssertGreaterThan(max(preview.image.width, preview.image.height), 1000)
    }

    /// A RAF ImageIO cannot read (the sample cut off just after its JPEG, raw data gone) still gets both, from the JPEG.
    func testARAFImageIOCannotReadFallsBackToItsJPEG() throws {
        let whole = try Data(contentsOf: try raf())
        let header = whole.prefix(RafPreview.headerSize)
        let end = Int(header[RafPreview.offsetAt..<RafPreview.offsetAt + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            + Int(header[RafPreview.lengthAt..<RafPreview.lengthAt + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        let cut = root.appending(path: "CUT.RAF")
        try Data(whole.prefix(end)).write(to: cut)
        let tile = try XCTUnwrap(Thumbnails.makeThumbnail(cut, size: 400))
        XCTAssertEqual(max(tile.width, tile.height), 400)
        let preview = try XCTUnwrap(PreviewCache.image(cut))
        XCTAssertTrue(preview.embedded)
        XCTAssertGreaterThan(max(preview.image.width, preview.image.height), 1000)
    }

    func testAJPEGOver64MBIsRefused() throws {
        let length = UInt32(64 * 1024 * 1024) + 1
        let url = try fake("big.raf", offset: UInt32(RafPreview.headerSize), length: length, body: Data([0xFF, 0xD8]))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(RafPreview.headerSize) + UInt64(length))  // sparse: nothing real is written
        try handle.close()
        XCTAssertNil(RafPreview.jpeg(url))
    }

    func testALinkToARAFIsNotFollowed() throws {
        let jpegBody = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 60))
        let good = try fake("target.raf", offset: UInt32(RafPreview.headerSize), length: UInt32(jpegBody.count), body: jpegBody)
        XCTAssertNotNil(RafPreview.jpeg(good))
        let link = root.appending(path: "link.raf")
        try fm.createSymbolicLink(at: link, withDestinationURL: good)
        XCTAssertNil(RafPreview.jpeg(link))
    }

    func testTheHelperRefusesWhatDoesNotAddUp() throws {
        let jpegBody = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 60))
        let good = try fake("good.raf", offset: UInt32(RafPreview.headerSize), length: UInt32(jpegBody.count), body: jpegBody)
        XCTAssertNotNil(RafPreview.jpeg(good), "the fake itself is well formed")
        let truncated = root.appending(path: "truncated.raf")
        try Data(try Data(contentsOf: good).prefix(50)).write(to: truncated)
        XCTAssertNil(RafPreview.jpeg(truncated))
        XCTAssertNil(RafPreview.jpeg(try fake("bad-offset.raf", offset: UInt32(RafPreview.headerSize) + 4, length: 8, body: jpegBody)))
        XCTAssertNil(RafPreview.jpeg(try fake("inside-header.raf", offset: 10, length: 8, body: jpegBody)))
        XCTAssertNil(RafPreview.jpeg(try fake("too-long.raf", offset: UInt32(RafPreview.headerSize), length: UInt32(jpegBody.count) + 1, body: jpegBody)))
        XCTAssertNil(RafPreview.jpeg(try fake("huge.raf", offset: .max, length: .max, body: jpegBody)))
        let renamed = root.appending(path: "good.cr2")
        try fm.copyItem(at: good, to: renamed)
        XCTAssertNil(RafPreview.jpeg(renamed), "only a .raf is ever read this way")
    }

    func testAMixedCR2AndRAFPhotoshootListsAndPreviewsBoth() throws {
        let (cr2, raf) = (try cr2(), try raf())
        try fm.copyItem(at: cr2, to: root.appending(path: cr2.lastPathComponent))
        try fm.copyItem(at: raf, to: root.appending(path: raf.lastPathComponent))
        let names = Originals.list(root.path).files.map(\.lastPathComponent)
        XCTAssertEqual(Set(names), [cr2.lastPathComponent, raf.lastPathComponent])
        XCTAssertNotNil(Thumbnails.makeThumbnail(root.appending(path: raf.lastPathComponent), size: 400))
        XCTAssertNotNil(PreviewCache.image(root.appending(path: raf.lastPathComponent)))
        let canon = try XCTUnwrap(PreviewCache.image(root.appending(path: cr2.lastPathComponent)))
        XCTAssertTrue(canon.embedded, "the CR2 still takes ImageIO's embedded route")
        XCTAssertEqual(max(canon.image.width, canon.image.height), 1600)
        XCTAssertNil(RafPreview.jpeg(cr2))
    }
}
