//
//  LightroomCropReading.swift
//  LightTable
//
//  #2687 (docs/CROP-PLAN.md, "Wrapper-side correction"): a photo with no `lc:settings` gets the engine's reading of
//  its `crs:` (a sidecar, else the file's own XMP), which takes a Lightroom crop as stored. Here that reading is checked
//  against the `crs:` values and, for a straightened crop on a photo in the Normal orientation, corrected with the
//  engine's catalog maths (LightroomCrop). Anything else it can't vouch for is `unresolved`, and crop commands are then
//  refused (EditSession.cropRefusal). Temporary, until the engine pin reads `crs:` crops itself: then remove it, or the
//  crop is turned twice (the canary is EditGeometryEngineTests.testTheEngineStillReadsALightroomCropAsStored).
//

import Foundation
import ImageIO
import LightTableKit

enum LightroomCropReading {
    /// The stored image as ImageIO reads it: its aspect (width / height) and whether its own orientation is Normal.
    struct Photo: Equatable {
        var aspect: Double
        var upright: Bool
    }

    enum Outcome: Equatable {
        /// Not a Lightroom crop the engine reads wrongly: the document is left alone.
        case unaffected
        /// The document holds the engine's reading of a straightened crop; this is it with the crop corrected.
        case corrected(String)
        /// The document already holds the corrected crop.
        case correct
        /// A Lightroom crop this can't vouch for (an angle or edge it can't read, an orientation not Normal, a document
        /// that is not the engine's reading of these values): crop commands are refused.
        case unresolved
    }

    /// The XMP the engine reads `crs:` from for this original: the sidecar, else the file's own.
    static func xmp(of original: URL, sidecar: URL?) -> SidecarReader? {
        if let sidecar { return SidecarReader.read(sidecar) }
        guard let source = CGImageSourceCreateWithURL(original as CFURL, nil),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let data = CGImageMetadataCreateXMPData(metadata, nil) else { return nil }
        return SidecarReader.read(data as Data)
    }

    static func photo(_ original: URL) -> Photo? {
        guard let source = CGImageSourceCreateWithURL(original as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return Photo(aspect: width / height, upright: orientation == 1)
    }

    static func outcome(_ xmp: SidecarReader?, document: String?, photo: Photo?) -> Outcome {
        guard let xmp, xmp.lcSettings == nil else { return .unaffected }
        let crs = xmp.crsCrop
        let angleText = crs["CropAngle"]
        guard hasCrop(crs["HasCrop"]) else {
            guard let angleText else { return .unaffected }
            return number(angleText) == 0 ? .unaffected : .unresolved
        }
        var angle = 0.0
        if let angleText {
            guard let read = number(angleText) else { return .unresolved }
            angle = min(max(read, -45), 45)
        }
        func edge(_ name: String, _ fallback: Double) -> Double? {
            guard let text = crs["Crop\(name)"] else { return fallback }
            return number(text).map { min(max($0, 0), 1) }
        }
        guard let x0 = edge("Left", 0), let y0 = edge("Top", 0), let x1 = edge("Right", 1), let y1 = edge("Bottom", 1),
              x1 > x0, y1 > y0 else { return .unresolved }
        let stored = LightroomCrop.Geometry(x0: x0, y0: y0, x1: x1, y1: y1, angle: angle)
        guard let document, let object = (try? JSONSerialization.jsonObject(with: Data(document.utf8), options: .mutableContainers)) as? NSMutableDictionary,
              (object["orientation"] as? String ?? "Normal") == "Normal", let photo, photo.upright else {
            return angle == 0 && document == nil && photo?.upright == true ? .unaffected : .unresolved
        }
        guard angle != 0 else { return .unaffected }
        let fixed = LightroomCrop.normal(stored, aspect: photo.aspect)
        let held = geometry(in: object)
        if held.map({ close($0, fixed) }) == true { return .correct }
        guard held.map({ close($0, stored) }) == true else { return .unresolved }
        object.setValue(["x0": fixed.x0, "y0": fixed.y0, "x1": fixed.x1, "y1": fixed.y1], forKeyPath: "crop.geometry.rect")
        object.setValue(fixed.angle, forKeyPath: "crop.geometry.angle")
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return .unresolved }
        return .corrected(text)
    }

    /// The engine's `crs:HasCrop` test (crs.rs `boolean`): trimmed, "true" in any case, or "1".
    static func hasCrop(_ text: String?) -> Bool {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return value.lowercased() == "true" || value == "1"
    }

    /// The engine's `crs:` number (crs.rs `num`): trimmed, an optional leading `+`, a fraction `n/d` allowed; finite only.
    static func number(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("+") { s.removeFirst() }
        if let slash = s.firstIndex(of: "/") {
            guard let n = Double(s[..<slash].trimmingCharacters(in: .whitespaces)),
                  let d = Double(s[s.index(after: slash)...].trimmingCharacters(in: .whitespaces)), d != 0 else { return nil }
            return (n / d).isFinite ? n / d : nil
        }
        return Double(s).flatMap { $0.isFinite ? $0 : nil }
    }

    private static func geometry(in object: NSDictionary) -> LightroomCrop.Geometry? {
        guard let geometry = object.value(forKeyPath: "crop.geometry") as? NSDictionary, let rect = geometry["rect"] as? NSDictionary,
              let x0 = (rect["x0"] as? NSNumber)?.doubleValue, let y0 = (rect["y0"] as? NSNumber)?.doubleValue,
              let x1 = (rect["x1"] as? NSNumber)?.doubleValue, let y1 = (rect["y1"] as? NSNumber)?.doubleValue,
              let angle = (geometry["angle"] as? NSNumber)?.doubleValue else { return nil }
        return LightroomCrop.Geometry(x0: x0, y0: y0, x1: x1, y1: y1, angle: angle)
    }

    private static func close(_ a: LightroomCrop.Geometry, _ b: LightroomCrop.Geometry) -> Bool {
        [(a.x0, b.x0), (a.y0, b.y0), (a.x1, b.x1), (a.y1, b.y1), (a.angle, b.angle)].allSatisfy { abs($0 - $1) < 1e-9 }
    }
}
