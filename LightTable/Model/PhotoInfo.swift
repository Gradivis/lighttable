import Foundation
import ImageIO
import LightTableKit

/// What the left photo panel's Info section shows about the photo open in the loupe: read once from the file's own
/// metadata, and worded here so the view only lays it out.
struct PhotoDetails: Equatable, Sendable {
    var iso: Int?
    var fNumber: Double?
    var exposureTime: Double?
    var focalLength: Double?
    var make: String?
    var model: String?
    var lens: String?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var fileName = ""
    var fileSize: Int64?
    var fileType: String?
    var colourProfile: String?
    /// The camera's "2026:11:15 12:05:09".
    var captured: String?
    /// RAF1: a Fujifilm RAF's film simulation ("Pro Neg. Std"); no row at all for other photos.
    var filmSimulation: String?

    static let missing = "-"

    struct Cell: Equatable {
        let symbol: String
        let text: String
        /// The small label under the value, from the symbol so the cell's identity stays one field.
        var caption: String {
            switch symbol {
            case "circle.grid.3x3": "ISO"
            case "camera.aperture": "Aperture"
            case "timer": "Shutter"
            default: "Focal"
            }
        }
        var isMissing: Bool { text == PhotoDetails.missing }
    }

    struct Row: Equatable {
        let key: String
        let value: String
    }

    /// ISO, aperture, shutter and focal length, in the order the row shows them.
    var cells: [Cell] {
        [Cell(symbol: "circle.grid.3x3", text: iso.map(String.init) ?? Self.missing),
         Cell(symbol: "camera.aperture", text: Self.apertureText(fNumber) ?? Self.missing),
         Cell(symbol: "timer", text: Self.shutterText(exposureTime) ?? Self.missing),
         Cell(symbol: "scope", text: Self.focalText(focalLength) ?? Self.missing)]
    }

    var rows: [Row] {
        // Many cameras repeat the make inside the model ("Canon", "Canon EOS R5"): say it once.
        let camera: String
        if let make, let model { camera = model.localizedCaseInsensitiveContains(make) ? model : "\(make) \(model)" }
        else { camera = make ?? model ?? "" }
        return [Row(key: "Date", value: Self.dateText(captured) ?? Self.missing),
                Row(key: "Dimensions", value: Self.dimensionsText(pixelWidth, pixelHeight) ?? Self.missing),
                Row(key: "File Name", value: fileName.isEmpty ? Self.missing : fileName),
                Row(key: "Size", value: Self.sizeText(fileSize) ?? Self.missing),
                Row(key: "File Format", value: fileType.flatMap { $0.isEmpty ? nil : $0.uppercased() } ?? Self.missing),
                Row(key: "Colour profile", value: colourProfile ?? Self.missing),
                Row(key: "Camera", value: camera.isEmpty ? Self.missing : camera),
                Row(key: "Lens", value: lens ?? Self.missing)]
            + (filmSimulation.map { [Row(key: "Film simulation", value: $0)] } ?? [])
    }

    static func apertureText(_ f: Double?) -> String? {
        guard let f, f > 0 else { return nil }
        return String(format: "f/%.1f", f)
    }

    /// "1/1000" under a second, "2.5 s" from a second up.
    static func shutterText(_ seconds: Double?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        if seconds < 1, case let denominator = Int((1 / seconds).rounded()), denominator >= 2 { return "1/\(denominator)" }
        let rounded = (seconds * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded)) s" : String(format: "%.1f s", rounded)
    }

    static func focalText(_ mm: Double?) -> String? {
        guard let mm, mm > 0 else { return nil }
        return "\(Int(mm.rounded())) mm"
    }

    /// Decimal units, one decimal for KB and MB, two for GB.
    static func sizeText(_ bytes: Int64?) -> String? {
        guard let bytes, bytes >= 0 else { return nil }
        let value = Double(bytes)
        if value < 1000 { return "\(bytes) B" }
        if value < 1_000_000 { return String(format: "%.1f KB", value / 1000) }
        if value < 1_000_000_000 { return String(format: "%.1f MB", value / 1_000_000) }
        return String(format: "%.2f GB", value / 1_000_000_000)
    }

    static func dimensionsText(_ width: Int?, _ height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width) x \(height)"
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "15 Nov 2026, 12:05" from "2026:11:15 12:05:09", with no locale or time zone in the way.
    static func dateText(_ raw: String?) -> String? {
        guard let raw, raw.count >= 16 else { return nil }
        let date = raw.prefix(10).split(separator: ":").compactMap { Int($0) }
        guard date.count == 3, (1...12).contains(date[1]), (1...31).contains(date[2]) else { return nil }
        let time = raw.dropFirst(11).prefix(5)
        guard time.count == 5, time.dropFirst(2).first == ":" else { return nil }
        return "\(date[2]) \(months[date[1] - 1]) \(date[0]), \(time)"
    }

    /// Reads the file's properties (RAW included) with ImageIO; blocking, so call it off the main thread.
    static func read(_ url: URL) -> PhotoDetails {
        var info = PhotoDetails()
        info.fileName = url.lastPathComponent
        info.fileType = url.pathExtension.isEmpty ? nil : url.pathExtension.lowercased()
        info.fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        info.filmSimulation = FujiFilmSimulation.name(url)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return info }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func text(_ value: Any?) -> String? {
            (value as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
        info.iso = ((exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first).map(\.intValue).flatMap { $0 > 0 ? $0 : nil }
        info.fNumber = number(exif[kCGImagePropertyExifFNumber])
        info.exposureTime = number(exif[kCGImagePropertyExifExposureTime])
        info.focalLength = number(exif[kCGImagePropertyExifFocalLength])
        info.lens = text(exif[kCGImagePropertyExifLensModel])
        info.captured = text(exif[kCGImagePropertyExifDateTimeOriginal])
        info.make = text(tiff[kCGImagePropertyTIFFMake])
        info.model = text(tiff[kCGImagePropertyTIFFModel])
        info.pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        info.pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        info.colourProfile = text(props[kCGImagePropertyProfileName])
        return info
    }
}
