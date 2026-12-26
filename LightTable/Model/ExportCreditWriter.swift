//
//  ExportCreditWriter.swift
//  LightTable
//
//  E1m: writes a persona's credit (ExportMetadata) into an export's own hidden temp file,
//  before the file is given its name. The engine can't: it only writes the photo's own catalogue fields and no IPTC.
//  The fields are those of the maker's own watermark export, without a title:
//  EXIF/TIFF Artist and Copyright, IPTC By-line and CopyrightNotice (JPEG; ImageIO fills them from dc:creator and
//  dc:rights), XMP dc:creator, dc:rights, xmpRights:WebStatement and xmpRights:Marked (only with a copyright). What
//  the file already has stays, except where a credit field replaces it, and except its location (GPS and place
//  names), which is always taken out.
//  - JPEG: a metadata-only copy (CGImageDestinationCopyImageSource): the compressed picture is copied, not re-encoded.
//  - TIFF (S-T): written again like a PNG (lossless). The metadata-only copy is not used: it carries a TIFF's old IPTC
//    block through, place names and all. ImageIO takes the new file's compression from the file's own tiff:Compression,
//    so none stays none and LZW stays LZW; the bit depth, ICC profile and pixels stay the same (ExportCreditWriterTests
//    and EmbeddedFinalExporterTests check each), and the write is refused if the compression or depth would change.
//    Artist and Copyright go in the TIFF tags, By-line and CopyrightNotice in its IPTC block, the rest in its XMP.
//  - PNG: that copy writes no XMP into a PNG, so the decoded picture is written again with the metadata. PNG is
//    lossless, so the pixels, the bit depth and the ICC profile stay the same (ExportCreditWriterTests checks each).
//  Only ever called on the exporter's own temp, whose contents it replaces.
//

import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

extension ExportMetadata {
    /// Nothing to write: every field missing or blank.
    var isEmpty: Bool { [artist, copyright, website].allSatisfy { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

enum ExportCreditWriter {
    /// Writes `credit` into `temp`, or says why not. A refusal before the write leaves `temp` as it was; a failed write
    /// can leave it empty or partly written. Either way it is only the engine's own hidden temp, which the caller then
    /// moves to the Trash. `rewrite` makes a PNG or TIFF again from its decoded picture and the new metadata (a test may
    /// swap it, to show the TIFF backstop refuses).
    /// ALT-EXPORT-TIME: with `captureOffsetMs` above 0 the file's capture times are moved that much later too
    /// (CaptureTimeOffset); with an empty `credit`, only the times change (the engine's export has no location to take out).
    static func write(_ credit: ExportMetadata, captureOffsetMs: Int = 0, into temp: URL,
                      rewrite: (CGImage, CGImageMetadata, CFString) -> NSMutableData? = rewritten) -> String? {
        // Read whole first: ImageIO reads a file lazily, and the same file is written below. Not mapped: the file is
        // truncated and written again below, which a mapping must never see.
        guard let bytes = try? Data(contentsOf: temp),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source), CGImageSourceGetCount(source) == 1 else { return "it is not a picture ImageIO can read" }
        // The file's own metadata with its location taken out (no export carries a place), then the
        // credit over it; written whole (not merged), so nothing taken out comes back.
        let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        removeLocation(from: metadata)
        CGImageMetadataEnumerateTagsUsingBlock(tags(for: credit), nil, nil) { path, tag in CGImageMetadataSetTagWithPath(metadata, nil, path, tag) }
        if captureOffsetMs > 0 {
            CaptureTimeOffset.shift(metadata, from: CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], byMilliseconds: captureOffsetMs)
        }
        let kind = UTType(type as String)
        let out: NSMutableData
        if kind == .png || kind == .tiff {
            // Never a silent change to how a TIFF is stored: read how it is stored first (refused when that can't be read).
            let before = kind == .tiff ? storage(source) : nil
            if kind == .tiff, before == nil { return "how the TIFF is stored could not be read" }
            // The decoded picture lives only for the rewrite.
            guard let made = autoreleasepool(invoking: { CGImageSourceCreateImageAtIndex(source, 0, nil).flatMap { rewrite($0, metadata, type) } })
            else { return "the \(type) could not be written" }
            if kind == .tiff {
                guard let after = CGImageSourceCreateWithData(made, nil).flatMap(storage), after == before else {
                    return "the TIFF's compression, bit depth, channels or colour model would change"
                }
            }
            out = made
        } else {
            out = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else { return "ImageIO can't write \(type)" }
            var error: Unmanaged<CFError>?
            let options = [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: false,
                           kCGImageMetadataShouldExcludeGPS: true] as CFDictionary
            guard CGImageDestinationCopyImageSource(destination, source, options, &error) else {
                return error.map { ($0.takeRetainedValue() as Error).localizedDescription } ?? "the \(type) could not be written"
            }
        }
        do {
            // On disk before it is renamed into place, as the engine's own temp is (sync_all). Written from `out` itself,
            // not a copy of it (a 64 Mpx 16-bit picture is about 384 MB).
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try withExtendedLifetime(out) {
                try handle.write(contentsOf: Data(bytesNoCopy: out.mutableBytes, count: out.length, deallocator: .none))
            }
            try handle.synchronize()
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    /// The picture written again with `metadata`, lossless for PNG and TIFF (a TIFF keeps the compression its own
    /// tiff:Compression names).
    static func rewritten(_ image: CGImage, _ metadata: CGImageMetadata, _ type: CFString) -> NSMutableData? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else { return nil }
        CGImageDestinationAddImageAndMetadata(destination, image, metadata, [kCGImageMetadataShouldExcludeGPS: true] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out : nil
    }

    /// How a TIFF is stored: compression, bits per sample, samples per pixel (an added alpha changes it) and its
    /// photometric interpretation (nil when ImageIO does not report it, for both sides alike).
    struct Storage: Equatable {
        var compression: Int
        var depth: Int
        var samples: Int
        var photometric: Int?
    }

    /// nil when the compression, the depth or the samples per pixel can't be read. Reads the header only.
    static func storage(_ source: CGImageSource) -> Storage? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
              let compression = tiff[kCGImagePropertyTIFFCompression] as? Int, let depth = props[kCGImagePropertyDepth] as? Int, depth > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return Storage(compression: compression, depth: depth, samples: image.bitsPerPixel / max(image.bitsPerComponent, 1),
                       photometric: tiff[kCGImagePropertyTIFFPhotometricInterpretation] as? Int)
    }

    static func storage(_ data: Data) -> Storage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(storage)
    }

    /// The XMP paths that name a place (IPTC IIM City, Sub-location, Province-State and Country are written from
    /// these), and every EXIF GPS tag.
    static let locationPaths = ["photoshop:City", "photoshop:State", "photoshop:Country", "Iptc4xmpCore:Location",
                                "Iptc4xmpCore:CountryCode", "Iptc4xmpExt:LocationCreated", "Iptc4xmpExt:LocationShown"]

    private static func removeLocation(from metadata: CGMutableImageMetadata) {
        var gps: [String] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, tag in
            if (CGImageMetadataTagCopyNamespace(tag) as String?) == (kCGImageMetadataNamespaceExif as String),
               (CGImageMetadataTagCopyName(tag) as String?)?.hasPrefix("GPS") == true { gps.append(path as String) }
            return true
        }
        for path in locationPaths + gps { CGImageMetadataRemoveTagWithPath(metadata, nil, path as CFString) }
    }

    private static func tags(for credit: ExportMetadata) -> CGMutableImageMetadata {
        let tags = CGImageMetadataCreateMutable()
        func set(_ namespace: CFString, _ prefix: CFString, _ name: String, _ type: CGImageMetadataType, _ value: CFTypeRef) {
            guard let tag = CGImageMetadataTagCreate(namespace, prefix, name as CFString, type, value) else { return }
            CGImageMetadataSetTagWithPath(tags, nil, "\(prefix):\(name)" as CFString, tag)
        }
        let given = { (s: String?) in s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        if let artist = given(credit.artist) {
            set(kCGImageMetadataNamespaceTIFF, kCGImageMetadataPrefixTIFF, "Artist", .string, artist as CFString)
            set(kCGImageMetadataNamespaceDublinCore, kCGImageMetadataPrefixDublinCore, "creator", .arrayOrdered, [artist] as CFArray)
        }
        if let copyright = given(credit.copyright) {
            set(kCGImageMetadataNamespaceTIFF, kCGImageMetadataPrefixTIFF, "Copyright", .string, copyright as CFString)
            // A plain value, not a language alternative: ImageIO writes no XMP at all for an rdf:Alt built by hand.
            CGImageMetadataSetValueWithPath(tags, nil, "dc:rights" as CFString, copyright as CFString)
            set(kCGImageMetadataNamespaceXMPRights, kCGImageMetadataPrefixXMPRights, "Marked", .string, "True" as CFString)
        }
        if let website = given(credit.website) {
            set(kCGImageMetadataNamespaceXMPRights, kCGImageMetadataPrefixXMPRights, "WebStatement", .string, website as CFString)
        }
        return tags
    }
}

/// ALT-EXPORT-TIME: an exported alternate (any version but Main) carries a capture time a little
/// later than Main's, so Apple Photos pairs Main and its alternates instead of sorting identical times by import batch.
/// Alternate n (its place in the photo's stored order, 1 first) is 100 ms later, then 10 ms more for each further one
/// (100, 110, 120 ... 190), capped under a 5 fps frame gap (200 ms), so it never passes the next real frame. Main, the
/// originals, sidecars and versions.json are never changed.
enum CaptureTimeOffset {
    static let firstAlternateMs = 100
    static let alternateFollowOnStepMs = 10
    /// The tenth alternate reaches it; an eleventh and on share it with the tenth.
    static let alternateOffsetCapMs = 190

    /// 0 for Main (n 0).
    static func milliseconds(forAlternate n: Int) -> Int {
        n <= 0 ? 0 : min(firstAlternateMs + alternateFollowOnStepMs * (n - 1), alternateOffsetCapMs)
    }

    struct Shifted: Equatable {
        /// EXIF form, `YYYY:MM:DD HH:MM:SS`.
        var dateTime: String
        /// Three digits (milliseconds); nil only when nothing was moved and the file had none.
        var subSec: String?
    }

    /// `dateTimeOriginal` (EXIF form) with its sub-second digits `subSec` (a missing one is 000), `ms` later, the
    /// milliseconds carried into the seconds and on into the day. Unchanged for `ms` 0 or less; nil when the date can't be read.
    static func shifted(dateTimeOriginal: String, subSec: String?, byMilliseconds ms: Int) -> Shifted? {
        guard ms > 0 else { return Shifted(dateTime: dateTimeOriginal, subSec: subSec) }
        let numbers = dateTimeOriginal.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            .split(whereSeparator: { $0 == ":" || $0 == " " }).compactMap { Int($0) }
        guard numbers.count == 6 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        // UTC: the camera's own clock is moved as written, never through a daylight-saving change.
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = DateComponents(calendar: calendar, year: numbers[0], month: numbers[1], day: numbers[2],
                                   hour: numbers[3], minute: numbers[4], second: numbers[5])
        guard parts.isValidDate, let date = parts.date else { return nil }
        let total = milliseconds(subSec) + ms
        guard let moved = calendar.date(byAdding: .second, value: total / 1000, to: date) else { return nil }
        let out = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: moved)
        let text = String(format: "%04ld:%02ld:%02ld %02ld:%02ld:%02ld", out.year ?? 0, out.month ?? 0, out.day ?? 0,
                          out.hour ?? 0, out.minute ?? 0, out.second ?? 0)
        return Shifted(dateTime: text, subSec: String(format: "%03ld", total % 1000))
    }

    /// An EXIF SubSecTime is a decimal fraction of a second: `5` is 500 ms, `95` 950 ms, `0123` 12 ms.
    static func milliseconds(_ subSec: String?) -> Int {
        let digits = String((subSec ?? "").filter { $0.isASCII && $0.isNumber }.prefix(3))
        return Int(digits.padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
    }

    /// Each date the file has, with its own sub-second field: DateTimeOriginal + SubSecTimeOriginal, DateTimeDigitized +
    /// SubSecTimeDigitized, and ModifyDate (TIFF DateTime) + SubSecTime. A date the file lacks is left out.
    static let fields: [(dictionary: CFString, date: CFString, subSec: CFString)] = [
        (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifSubsecTimeOriginal),
        (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifSubsecTimeDigitized),
        (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFDateTime, kCGImagePropertyExifSubsecTime),
    ]

    /// Moves `metadata`'s capture times `ms` later, reading them from the same file's `properties`.
    static func shift(_ metadata: CGMutableImageMetadata, from properties: [CFString: Any]?, byMilliseconds ms: Int) {
        guard ms > 0, let properties else { return }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        for field in fields {
            let dates = properties[field.dictionary] as? [CFString: Any] ?? [:]
            guard let date = dates[field.date] as? String,
                  let moved = shifted(dateTimeOriginal: date, subSec: exif[field.subSec] as? String, byMilliseconds: ms),
                  let subSec = moved.subSec else { continue }
            // The date first: ImageIO keeps a date's fraction with it, so the sub-second field is set after it.
            CGImageMetadataSetValueMatchingImageProperty(metadata, field.dictionary, field.date, moved.dateTime as CFString)
            CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyExifDictionary, field.subSec, subSec as CFString)
        }
    }

    /// Each live alternate's number by its id (version ids are unique): its place in its photo's stored order, 1 first.
    static func alternateNumbers(_ images: some Sequence<ImageVersions>) -> [String: Int] {
        var out: [String: Int] = [:]
        for image in images {
            for (n, id) in image.ids.enumerated() where n > 0 { out[id] = n }
        }
        return out
    }
}
