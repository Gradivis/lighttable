//
//  ExportCreditWriterTests.swift
//  LightTableTests
//
//  E1m: the credit written into an export's own temp file with ImageIO, without the engine.
//  S-T: TIFF too (8 and 16-bit, none and LZW), whose compression must survive the write.
//  Made-up pictures in a unique $TMPDIR folder (removed with the run root at bundle end). For every format and colour space: the
//  fields read back (JPEG: EXIF/TIFF, IPTC and XMP; PNG: EXIF, XMP and PNG text, since IPTC in PNG is not standard),
//  what the file already had stays (but never its location), and the pixels and the ICC profile are byte for byte the same.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

final class ExportCreditWriterTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let credit = ExportMetadata(artist: "LTE1m Artist", copyright: "(c) 2026 LTE1m Artist. All rights reserved.", website: "https://lte1m.example")

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableExportE1m-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// A graded picture with an embedded profile and some metadata of its own (a creator to be replaced, a title to keep).
    private func picture(_ name: String, _ type: UTType, bits: Int, space: CFString) throws -> URL {
        let (w, h) = (40, 30)
        let cs = try XCTUnwrap(CGColorSpace(name: space))
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0, space: cs, bitmapInfo: info))
        for y in 0..<h {
            for x in 0..<w {
                ctx.setFillColor(CGColor(colorSpace: cs, components: [CGFloat(x) / 39, CGFloat(y) / 29, 0.3 + CGFloat((x * y) % 11) / 1000, 1])!)
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let own = CGImageMetadataCreateMutable()
        XCTAssertTrue(CGImageMetadataSetValueWithPath(own, nil, "dc:title" as CFString, "LTE1m Kept Title" as CFString))
        let old = CGImageMetadataTagCreate(kCGImageMetadataNamespaceDublinCore, kCGImageMetadataPrefixDublinCore, "creator" as CFString,
                                           .arrayOrdered, ["LTE1m Old Creator"] as CFArray)!
        XCTAssertTrue(CGImageMetadataSetTagWithPath(own, nil, "dc:creator" as CFString, old))
        let url = root.appending(path: name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(dest, try XCTUnwrap(ctx.makeImage()), own, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func source(_ url: URL) throws -> CGImageSource {
        try XCTUnwrap(CGImageSourceCreateWithData(try Data(contentsOf: url) as CFData, nil))
    }

    /// The decoded pixels, their depth and the embedded profile.
    private func pixels(_ url: URL) throws -> (Data, Int, Data?) {
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try source(url), 0, nil))
        return (try XCTUnwrap(image.dataProvider?.data) as Data, image.bitsPerComponent, image.colorSpace?.copyICCData() as Data?)
    }

    private func xmp(_ url: URL, _ path: String) throws -> String? {
        guard let md = CGImageSourceCopyMetadataAtIndex(try source(url), 0, nil),
              let tag = CGImageMetadataCopyTagWithPath(md, nil, path as CFString), let value = CGImageMetadataTagCopyValue(tag) else { return nil }
        if let text = value as? String { return text }
        let items = (value as? [CGImageMetadataTag] ?? []).compactMap { CGImageMetadataTagCopyValue($0) as? String }
        return items.isEmpty ? nil : items.joined(separator: "; ")
    }

    private func properties(_ url: URL, _ dictionary: CFString) throws -> [String: Any] {
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try source(url), 0, nil) as? [String: Any])
        return props[dictionary as String] as? [String: Any] ?? [:]
    }

    /// The bytes of the file's EXIF block (JPEG APP1 `Exif`, PNG `eXIf`), where TIFF Artist and Copyright live.
    private func exifBlock(_ url: URL) throws -> Data? {
        let data = try Data(contentsOf: url)
        let marker = url.pathExtension == "png" ? Data("eXIf".utf8) : Data("Exif\0\0".utf8)
        guard let at = data.range(of: marker) else { return nil }
        let length: Int
        if url.pathExtension == "png" {
            length = data[(at.lowerBound - 4)..<at.lowerBound].reduce(0) { $0 << 8 | Int($1) }
        } else {
            length = Int(data[at.lowerBound - 2]) << 8 | Int(data[at.lowerBound - 1])
        }
        return data[at.upperBound..<min(data.count, at.upperBound + length)]
    }

    /// A JPEG from its start-of-scan marker on (the compressed picture), found by walking the segments.
    private func scan(_ data: Data) -> Data? {
        var at = data.startIndex + 2
        while at + 3 < data.endIndex, data[at] == 0xFF {
            if data[at + 1] == 0xDA { return data[at...] }
            at += 2 + (Int(data[at + 2]) << 8 | Int(data[at + 3]))
        }
        return nil
    }

    private func check(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let before = try pixels(url)
        XCTAssertNil(ExportCreditWriter.write(credit, into: url), file: file, line: line)
        let after = try pixels(url)
        let name = url.lastPathComponent
        XCTAssertEqual(after.0, before.0, "\(name): the pixels are the same", file: file, line: line)
        XCTAssertEqual(after.1, before.1, "\(name): the bit depth is the same", file: file, line: line)
        XCTAssertNotNil(before.2, file: file, line: line)
        XCTAssertEqual(after.2, before.2, "\(name): the ICC profile is the same", file: file, line: line)
        XCTAssertEqual(try xmp(url, "dc:creator"), "LTE1m Artist", name, file: file, line: line)
        XCTAssertEqual(try xmp(url, "dc:rights"), credit.copyright, name, file: file, line: line)
        XCTAssertEqual(try xmp(url, "xmpRights:WebStatement"), "https://lte1m.example", name, file: file, line: line)
        XCTAssertEqual(try xmp(url, "xmpRights:Marked")?.lowercased(), "true", name, file: file, line: line)
        XCTAssertEqual(try xmp(url, "dc:title"), "LTE1m Kept Title", "\(name): what the file had stays", file: file, line: line)
        let exif = try XCTUnwrap(try exifBlock(url), "\(name): an EXIF block", file: file, line: line)
        for text in ["LTE1m Artist", credit.copyright!] {
            XCTAssertNotNil(exif.range(of: Data(text.utf8)), "\(name): EXIF holds \(text)", file: file, line: line)
        }
        XCTAssertEqual(try properties(url, kCGImagePropertyTIFFDictionary)[kCGImagePropertyTIFFCopyright as String] as? String, credit.copyright, name, file: file, line: line)
    }

    func testAJpegGetsEveryFieldAndKeepsItsPixelsAndProfile() throws {
        for (space, name) in [(CGColorSpace.sRGB, "s.jpg"), (CGColorSpace.displayP3, "p3.jpg"), (CGColorSpace.adobeRGB1998, "adobe.jpg")] {
            let url = try picture(name, .jpeg, bits: 8, space: space)
            let bytesBefore = try Data(contentsOf: url)
            try check(url)
            let iptc = try properties(url, kCGImagePropertyIPTCDictionary)
            XCTAssertEqual(iptc[kCGImagePropertyIPTCByline as String] as? [String], ["LTE1m Artist"], name)
            XCTAssertEqual(iptc[kCGImagePropertyIPTCCopyrightNotice as String] as? String, credit.copyright, name)
            let after = try XCTUnwrap(scan(try Data(contentsOf: url)))
            XCTAssertEqual(after, try XCTUnwrap(scan(bytesBefore)), "\(name): the compressed picture is copied, not re-encoded")
        }
    }

    func testAPngGetsEveryFieldAtEightAndSixteenBitsInEachColourSpace() throws {
        for (bits, space, name) in [(8, CGColorSpace.sRGB, "s8.png"), (8, CGColorSpace.adobeRGB1998, "adobe8.png"),
                                    (16, CGColorSpace.displayP3, "p3-16.png"), (16, CGColorSpace.sRGB, "s16.png")] {
            let url = try picture(name, .png, bits: bits, space: space)
            try check(url)
            let png = try properties(url, kCGImagePropertyPNGDictionary)
            XCTAssertEqual(png[kCGImagePropertyPNGAuthor as String] as? String, "LTE1m Artist", name)
            XCTAssertEqual(png[kCGImagePropertyPNGCopyright as String] as? String, credit.copyright, name)
        }
    }

    /// S-T: a TIFF (as the engine writes them: RGB, 8 or 16-bit, none or LZW) made with a title and a creator of its own.
    private func tiff(_ name: String, bits: Int, space: CFString, compression: Int) throws -> URL {
        let url = try picture(name, .tiff, bits: bits, space: space)
        // The picture again with its compression set (ImageIO takes a TIFF's compression from its tiff:Compression).
        let src = try source(url)
        let md = try XCTUnwrap(CGImageMetadataCreateMutableCopy(try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(src, 0, nil))))
        CGImageMetadataSetValueWithPath(md, nil, "tiff:Compression" as CFString, compression as CFNumber)
        CGImageMetadataSetValueWithPath(md, nil, "xmp:Rating" as CFString, 4 as CFNumber)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(dest, try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil)), md, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertEqual(try stored(url), [compression, bits], "\(name): made as asked")
        return url
    }

    private func stored(_ url: URL) throws -> [Int?] {
        let s = ExportCreditWriter.storage(try Data(contentsOf: url))
        return [s?.compression, s?.depth]
    }

    /// The backstop: a rewrite that would store the TIFF differently (here LZW made uncompressed, or an added alpha
    /// channel) is refused and the file is left as it was.
    func testATiffRewriteThatWouldChangeHowItIsStoredIsRefused() throws {
        let url = try tiff("backstop.tif", bits: 16, space: CGColorSpace.sRGB, compression: 5)
        let bytes = try Data(contentsOf: url)
        let uncompressed: (CGImage, CGImageMetadata, CFString) -> NSMutableData? = { image, metadata, type in
            let md = CGImageMetadataCreateMutableCopy(metadata)!
            CGImageMetadataSetValueWithPath(md, nil, "tiff:Compression" as CFString, 1 as CFNumber)
            return ExportCreditWriter.rewritten(image, md, type)
        }
        let withAlpha: (CGImage, CGImageMetadata, CFString) -> NSMutableData? = { image, metadata, type in
            let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: 0,
                                space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return ExportCreditWriter.rewritten(ctx.makeImage()!, metadata, type)
        }
        for (rewrite, what) in [(uncompressed, "uncompressed"), (withAlpha, "alpha")] {
            let problem = ExportCreditWriter.write(credit, into: url, rewrite: rewrite)
            XCTAssertTrue(problem?.contains("would change") == true, "\(what): \(problem ?? "written")")
            XCTAssertEqual(try Data(contentsOf: url), bytes, "\(what): the file is as it was")
        }
        XCTAssertNil(ExportCreditWriter.write(credit, into: url), "the real rewrite passes")
    }

    /// A TIFF whose storage ImageIO can't read is refused, not passed as "nothing changed".
    func testATiffWhoseStorageCantBeReadIsRefused() throws {
        XCTAssertNil(ExportCreditWriter.storage(Data("not a picture".utf8)))
        XCTAssertNil(ExportCreditWriter.storage(try Data(contentsOf: try picture("not-tiff.png", .png, bits: 8, space: CGColorSpace.sRGB))),
                     "no TIFF compression to read")
    }

    func testATiffGetsEveryFieldAndKeepsItsPixelsProfileDepthAndCompression() throws {
        for (bits, space, compression, name) in [(8, CGColorSpace.sRGB, 1, "s8-none.tif"), (8, CGColorSpace.adobeRGB1998, 5, "adobe8-lzw.tif"),
                                                 (16, CGColorSpace.displayP3, 5, "p3-16-lzw.tif"), (16, CGColorSpace.sRGB, 1, "s16-none.tif")] {
            let url = try tiff(name, bits: bits, space: space, compression: compression)
            let before = try pixels(url)
            XCTAssertNil(ExportCreditWriter.write(credit, into: url), name)
            let after = try pixels(url)
            XCTAssertEqual(after.0, before.0, "\(name): the pixels are the same")
            XCTAssertEqual(after.1, bits, "\(name): the bit depth is the same")
            XCTAssertNotNil(before.2)
            XCTAssertEqual(after.2, before.2, "\(name): the ICC profile is the same")
            XCTAssertEqual(try stored(url), [compression, bits], "\(name): the compression survives")
            XCTAssertEqual(try xmp(url, "xmp:Rating"), "4", "\(name): the rating survives")
            XCTAssertEqual(try xmp(url, "dc:creator"), "LTE1m Artist", name)
            XCTAssertEqual(try xmp(url, "dc:rights"), credit.copyright, name)
            XCTAssertEqual(try xmp(url, "xmpRights:WebStatement"), "https://lte1m.example", name)
            XCTAssertEqual(try xmp(url, "xmpRights:Marked")?.lowercased(), "true", name)
            XCTAssertEqual(try xmp(url, "dc:title"), "LTE1m Kept Title", "\(name): what the file had stays")
            let tags = try properties(url, kCGImagePropertyTIFFDictionary)
            XCTAssertEqual(tags[kCGImagePropertyTIFFArtist as String] as? String, "LTE1m Artist", name)
            XCTAssertEqual(tags[kCGImagePropertyTIFFCopyright as String] as? String, credit.copyright, name)
            let iptc = try properties(url, kCGImagePropertyIPTCDictionary)
            XCTAssertEqual(iptc[kCGImagePropertyIPTCByline as String] as? [String], ["LTE1m Artist"], name)
            XCTAssertEqual(iptc[kCGImagePropertyIPTCCopyrightNotice as String] as? String, credit.copyright, name)
        }
    }

    /// no export carries a place. A file that has GPS and place names loses them in the write,
    /// keeps its keywords and title, and gains the credit.
    func testLocationIsTakenOutAndTheRestStays() throws {
        for (type, name) in [(UTType.jpeg, "placed.jpg"), (UTType.png, "placed.png"), (UTType.tiff, "placed.tif")] {
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(CGColor(colorSpace: space, components: [0.6, 0.3, 0.2, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            let url = root.appending(path: name)
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
            let props: [CFString: Any] = [
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 38.7, kCGImagePropertyGPSLatitudeRef: "N",
                                                kCGImagePropertyGPSLongitude: 9.1, kCGImagePropertyGPSLongitudeRef: "W"],
                kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "LTE1mCity", kCGImagePropertyIPTCSubLocation: "LTE1mSublocation",
                                                 kCGImagePropertyIPTCProvinceState: "LTE1mState", kCGImagePropertyIPTCCountryPrimaryLocationName: "LTE1mCountry",
                                                 kCGImagePropertyIPTCKeywords: ["LTE1mKeyword"], kCGImagePropertyIPTCObjectName: "LTE1mTitle"],
            ]
            CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), props as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            XCTAssertFalse(try properties(url, kCGImagePropertyGPSDictionary).isEmpty, "\(name): the made-up file has GPS")
            let before = try pixels(url)
            XCTAssertNil(ExportCreditWriter.write(credit, into: url))
            XCTAssertEqual(try pixels(url).0, before.0, name)
            XCTAssertTrue(try properties(url, kCGImagePropertyGPSDictionary).isEmpty, "\(name): no GPS")
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            for place in ["LTE1mCity", "LTE1mSublocation", "LTE1mState", "LTE1mCountry"] {
                XCTAssertFalse(text.contains(place), "\(name): \(place) is gone")
            }
            for path in ExportCreditWriter.locationPaths { XCTAssertNil(try xmp(url, path), "\(name): \(path)") }
            XCTAssertTrue(text.contains("LTE1mKeyword"), "\(name): keywords stay")
            XCTAssertTrue(text.contains("LTE1mTitle"), "\(name): the title stays")
            XCTAssertEqual(try xmp(url, "dc:creator"), "LTE1m Artist", name)
            XCTAssertEqual(try xmp(url, "xmpRights:WebStatement"), "https://lte1m.example", name)
            XCTAssertEqual(try xmp(url, "dc:rights"), credit.copyright, name)
        }
    }

    /// The © and an accented name come back intact from every field ImageIO reads, in a JPEG and a PNG.
    func testTheCopyrightSignAndAccentsRoundTrip() throws {
        let artist = "Dinidh \u{00D3} Briain", copyright = "\u{00A9} 2026 Dinidh \u{00D3} Briain. All rights reserved. dinidh.com"
        var wrong: [String] = []
        for (type, name) in [(UTType.jpeg, "accent.jpg"), (UTType.png, "accent.png")] {
            let url = try picture(name, type, bits: 8, space: CGColorSpace.sRGB)
            XCTAssertNil(ExportCreditWriter.write(ExportMetadata(artist: artist, copyright: copyright, website: "dinidh.com"), into: url))
            var got: [String: String?] = [
                "XMP dc:creator": try xmp(url, "dc:creator"), "XMP dc:rights": try xmp(url, "dc:rights"),
                "TIFF Copyright": try properties(url, kCGImagePropertyTIFFDictionary)[kCGImagePropertyTIFFCopyright as String] as? String,
            ]
            if type == .jpeg {
                let iptc = try properties(url, kCGImagePropertyIPTCDictionary)
                got["IPTC By-line"] = (iptc[kCGImagePropertyIPTCByline as String] as? [String])?.first
                got["IPTC CopyrightNotice"] = iptc[kCGImagePropertyIPTCCopyrightNotice as String] as? String
            } else {
                let png = try properties(url, kCGImagePropertyPNGDictionary)
                got["PNG Author"] = png[kCGImagePropertyPNGAuthor as String] as? String
                got["PNG Copyright"] = png[kCGImagePropertyPNGCopyright as String] as? String
            }
            for (field, value) in got where value != (field.contains("creator") || field.contains("By-line") || field.contains("Author") ? artist : copyright) {
                wrong.append("\(name) \(field): \(value ?? "nil")")
            }
            let exif = try XCTUnwrap(try exifBlock(url))
            for text in [artist, copyright] where exif.range(of: Data(text.utf8)) == nil { wrong.append("\(name) EXIF bytes: \(text) not UTF-8") }
        }
        XCTAssertEqual(wrong, [], "fields that do not round-trip")
    }

    func testOnlyTheFieldsGivenAreWrittenAndNoCopyrightMeansNotMarked() throws {
        let url = try picture("artist-only.jpg", .jpeg, bits: 8, space: CGColorSpace.sRGB)
        XCTAssertNil(ExportCreditWriter.write(ExportMetadata(artist: "LTE1m Artist"), into: url))
        XCTAssertEqual(try xmp(url, "dc:creator"), "LTE1m Artist")
        XCTAssertNil(try xmp(url, "dc:rights"))
        XCTAssertNil(try xmp(url, "xmpRights:Marked"))
        XCTAssertNil(try xmp(url, "xmpRights:WebStatement"))
    }

    func testAFileThatIsNotAPictureIsReportedAndLeftAsItIs() throws {
        let url = root.appending(path: "not.jpg")
        try Data("not a picture".utf8).write(to: url)
        XCTAssertNotNil(ExportCreditWriter.write(credit, into: url))
        XCTAssertEqual(try Data(contentsOf: url), Data("not a picture".utf8))
    }

    func testEmptyMeansNothingToWrite() {
        XCTAssertTrue(ExportMetadata.none.isEmpty)
        XCTAssertTrue(ExportMetadata(artist: " ", copyright: "", website: "\n").isEmpty)
        XCTAssertFalse(ExportMetadata(website: "x").isEmpty)
    }

    // MARK: ALT-EXPORT-TIME: an alternate's capture times, a little later than Main's

    private func moved(_ date: String, _ subSec: String?, _ ms: Int) -> CaptureTimeOffset.Shifted? {
        CaptureTimeOffset.shifted(dateTimeOriginal: date, subSec: subSec, byMilliseconds: ms)
    }

    func testAHundredMillisecondsOnPoint950CarriesIntoTheNextSecond() {
        XCTAssertEqual(moved("2026:11:07 12:00:00", "950", 100), .init(dateTime: "2026:11:07 12:00:01", subSec: "050"))
        XCTAssertEqual(moved("2026:11:07 12:00:00", "850", 100), .init(dateTime: "2026:11:07 12:00:00", subSec: "950"), "no carry below a second")
    }

    func testTheCarryRunsOnIntoTheMinuteTheHourAndTheDay() {
        XCTAssertEqual(moved("2026:11:07 12:00:59", "950", 100)?.dateTime, "2026:11:07 12:01:00")
        XCTAssertEqual(moved("2026:11:07 12:59:59", "950", 100)?.dateTime, "2026:11:07 13:00:00")
        XCTAssertEqual(moved("2026:11:07 23:59:59", "950", 100), .init(dateTime: "2026:11:08 00:00:00", subSec: "050"))
        XCTAssertEqual(moved("2026:12:31 23:59:59", "950", 100), .init(dateTime: "2027:01:01 00:00:00", subSec: "050"), "and the year")
        XCTAssertEqual(moved("2028:02:28 23:59:59", "950", 100)?.dateTime, "2028:02:29 00:00:00", "a leap year's 29 February")
    }

    func testSubSecIsThreeDigitsWithLeadingZeros() {
        XCTAssertEqual(moved("2026:11:07 12:00:00", "000", 5)?.subSec, "005")
        XCTAssertEqual(moved("2026:11:07 12:00:00", "001", 1)?.subSec, "002")
        XCTAssertEqual(moved("2026:11:07 12:00:00", "5", 100)?.subSec, "600", "a SubSecTime is a fraction: 5 is 500 ms")
        XCTAssertEqual(moved("2026:11:07 12:00:00", "0123", 100)?.subSec, "112", "past three digits is cut, not rounded")
        XCTAssertEqual(moved("2026:11:07 12:00:00", "900", 100), .init(dateTime: "2026:11:07 12:00:01", subSec: "000"))
    }

    func testAnOffsetOfZeroChangesNothing() {
        XCTAssertEqual(moved("2026:11:07 12:00:00", "95", 0), .init(dateTime: "2026:11:07 12:00:00", subSec: "95"))
        XCTAssertEqual(moved("2026:11:07 12:00:00", nil, 0), .init(dateTime: "2026:11:07 12:00:00", subSec: nil))
        XCTAssertEqual(CaptureTimeOffset.milliseconds(forAlternate: 0), 0, "Main")
    }

    func testAMissingSubSecCountsAsZero() {
        XCTAssertEqual(moved("2026:11:07 12:00:00", nil, 100), .init(dateTime: "2026:11:07 12:00:00", subSec: "100"))
        XCTAssertEqual(moved("2026:11:07 12:00:00", "", 100)?.subSec, "100")
        XCTAssertEqual(moved("2026:11:07 12:00:00", "   ", 100)?.subSec, "100")
    }

    func testADateThatCannotBeReadIsLeftAlone() {
        XCTAssertNil(moved("", nil, 100))
        XCTAssertNil(moved("2026:11:07", "500", 100))
        XCTAssertNil(moved("2026:13:40 25:00:00", nil, 100))
    }

    func testTheFirstAlternateIsAHundredMillisecondsLaterAndEachNextTenMoreCappedUnderTheFrameGap() {
        XCTAssertEqual(CaptureTimeOffset.alternateOffsetCapMs, 190, "200 would reach the next frame at 5 fps")
        XCTAssertEqual((1...10).map(CaptureTimeOffset.milliseconds(forAlternate:)), [100, 110, 120, 130, 140, 150, 160, 170, 180, 190],
                       "ten alternates, ten distinct times, in their stored order")
        XCTAssertEqual(CaptureTimeOffset.milliseconds(forAlternate: 11), 190, "beyond the tenth they share the cap")
        XCTAssertEqual(CaptureTimeOffset.milliseconds(forAlternate: 12), 190)
    }

    func testAlternatesAreNumberedInThePhotosStoredOrder() {
        func version(_ id: String, _ created: String) -> PhotoVersion {
            PhotoVersion(id: id, name: id, created: created, basedOn: nil, basedOnName: nil, edit: VersionEdit(document: "{}"))
        }
        var image = ImageVersions(key: "k")
        image.versions = ["a": version("a", "2026-12-01T10:00:00Z"), "b": version("b", "2026-12-02T10:00:00Z"),
                          "c": version("c", "2026-12-03T10:00:00Z")]
        image.order = [VersionFile.mainID, "c", "a"]
        XCTAssertEqual(CaptureTimeOffset.alternateNumbers([image]), ["c": 1, "a": 2, "b": 3], "listed first, then any not listed")
        XCTAssertNil(CaptureTimeOffset.alternateNumbers([image])[VersionFile.mainID], "Main is never numbered")
    }

    /// A small JPEG whose EXIF carries the three dates with their sub-second fields (`subSec` nil: none at all).
    private func dated(_ name: String, _ date: String, subSec: String?) throws -> URL {
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.2, 0.5, 0.7, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: date, kCGImagePropertyExifDateTimeDigitized: date]
        if let subSec {
            for key in [kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized, kCGImagePropertyExifSubsecTime] { exif[key] = subSec }
        }
        let url = root.appending(path: name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        // ImageIO's JPEG writer drops a TIFF dictionary that holds only DateTime; a camera's always has its Make too.
        let tiff: [CFString: Any] = [kCGImagePropertyTIFFDateTime: date, kCGImagePropertyTIFFMake: "LTE1m Camera"]
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()),
                                   [kCGImagePropertyExifDictionary: exif, kCGImagePropertyTIFFDictionary: tiff,
                                    kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /// (DateTimeOriginal, SubSecTimeOriginal, DateTimeDigitized, SubSecTimeDigitized, ModifyDate, SubSecTime) as read back.
    private func times(_ url: URL) throws -> [String?] {
        let exif = try properties(url, kCGImagePropertyExifDictionary)
        let tiff = try properties(url, kCGImagePropertyTIFFDictionary)
        return [exif[kCGImagePropertyExifDateTimeOriginal as String], exif[kCGImagePropertyExifSubsecTimeOriginal as String],
                exif[kCGImagePropertyExifDateTimeDigitized as String], exif[kCGImagePropertyExifSubsecTimeDigitized as String],
                tiff[kCGImagePropertyTIFFDateTime as String], exif[kCGImagePropertyExifSubsecTime as String]].map { $0 as? String }
    }

    func testAnAlternatesCaptureTimesAreWrittenLaterIntoTheFileAndThePictureIsNotEncodedAgain() throws {
        let url = try dated("alternate.jpg", "2026:12:31 23:59:59", subSec: "950")
        XCTAssertEqual(try times(url), ["2026:12:31 23:59:59", "950", "2026:12:31 23:59:59", "950", "2026:12:31 23:59:59", "950"], "as made")
        let scanBefore = scan(try Data(contentsOf: url))
        XCTAssertNil(ExportCreditWriter.write(.none, captureOffsetMs: 100, into: url))
        let next = "2027:01:01 00:00:00"
        XCTAssertEqual(try times(url), [next, "050", next, "050", next, "050"])
        XCTAssertNotNil(scanBefore)
        XCTAssertEqual(scan(try Data(contentsOf: url)), scanBefore, "a metadata-only copy: the compressed picture is the same")
    }

    func testAnAlternateWithNoSubSecGetsOneAndOneWithNoDatesIsLeftWithout() throws {
        let url = try dated("no-subsec.jpg", "2026:11:07 12:00:00", subSec: nil)
        XCTAssertNil(ExportCreditWriter.write(.none, captureOffsetMs: 190, into: url))
        XCTAssertEqual(try times(url), ["2026:11:07 12:00:00", "190", "2026:11:07 12:00:00", "190", "2026:11:07 12:00:00", "190"])

        let plain = try picture("no-dates.jpg", .jpeg, bits: 8, space: CGColorSpace.sRGB)
        XCTAssertNil(ExportCreditWriter.write(.none, captureOffsetMs: 100, into: plain))
        XCTAssertEqual(try times(plain), [nil, nil, nil, nil, nil, nil], "no capture time is made up")
        XCTAssertEqual(try xmp(plain, "dc:title"), "LTE1m Kept Title", "the file's own metadata stays")
    }

    func testACreditAndAnAlternatesTimesAreWrittenTogether() throws {
        let url = try dated("credited.jpg", "2026:11:07 12:00:00", subSec: "950")
        XCTAssertNil(ExportCreditWriter.write(credit, captureOffsetMs: 100, into: url))
        XCTAssertEqual(try xmp(url, "dc:creator"), "LTE1m Artist")
        XCTAssertEqual(Array(try times(url).prefix(2)), ["2026:11:07 12:00:01", "050"])
    }
}
