//
//  LensBlurSubject.swift
//  LightTable
//
//  LB1: Lens Blur keeps the photo's subject in focus, found by Apple Vision
//  (PhotoSense `subjectMatte`). The matte goes to the engine as an Object mask's stored segmentation (`SegMask`), named
//  "Lens Blur Subject", with no adjustments of its own, and `lens_blur.focus_mask` names it: one `develop.merge`, so one
//  undo step, and no engine change. It runs when Lens Blur's Amount is first raised with nothing in focus, and again
//  from the panel's Subject button, which replaces only its own mask.
//

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import PhotoSense

enum LensBlurSubjectWords {
    static let button = "Subject"
    static let help = "Keeps the photo's subject in focus, found on this Mac by Apple Vision"
    static let finding = "Finding the subject…"
    static let notFound = "No subject found"
    static let all = [button, help, finding, notFound]
}

enum LensBlurSubject {
    static let maskName = "Lens Blur Subject"
    static let amountID = "lensBlur.amount"
    /// The engine's `SegMask` grid is `side` x `side`, at most 1024 (`segmask::MAX_SIDE`).
    static let sides = 512 ... 1024
    /// Logits are stored in eighths, clamped to ±127 (`segmask::SCALE`).
    static let logitScale = 8.0

    private static func object(_ text: String?) -> [String: Any]? {
        text.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    /// Whether the document's Lens Blur already has something in focus: a focus mask that exists, or (LB2) a fixed shape.
    static func hasFocus(_ document: String?) -> Bool {
        if LensBlurBrush.hasFixedShape(document) { return true }
        guard let settings = object(document), let focus = (settings["lens_blur"] as? [String: Any])?["focus_mask"] as? NSNumber else { return false }
        return masks(settings).contains { ($0["id"] as? NSNumber) == focus }
    }

    /// Whether a mask of the document is Lens Blur's own: its name and nothing but object shapes. A gradient a preset
    /// happens to call so is not, and is never written to.
    static func isOwn(_ mask: [String: Any]) -> Bool { mask["name"] as? String == maskName && PhotoMasks.kinds(mask).allSatisfy { $0 == "object" } }

    private static func masks(_ settings: [String: Any]) -> [[String: Any]] { settings["masks"] as? [[String: Any]] ?? [] }

    /// The photo as the engine's masks see it: upright by its own orientation, then the user's Rotate / Flip
    /// (`orientation` in the document, an EXIF orientation by name), uncropped and before lens corrections.
    static func picture(of original: URL, document: String?) -> CGImage? {
        guard let image = PhotoLook.image(original) else { return nil }
        let orientation = userOrientation(document)
        guard orientation != .up else { return image }
        let turned = CIImage(cgImage: image).oriented(orientation)
        return CIContext().createCGImage(turned, from: turned.extent)
    }

    /// The user's Rotate / Flip (`orientation` in the document, an EXIF orientation by name); `.up` without one.
    static func userOrientation(_ document: String?) -> CGImagePropertyOrientation {
        let names = ["Normal", "FlipH", "Rotate180", "FlipV", "Transpose", "Rotate90", "Transverse", "Rotate270"]
        guard let name = object(document)?["orientation"] as? String, let index = names.firstIndex(of: name),
              let orientation = CGImagePropertyOrientation(rawValue: UInt32(index + 1)) else { return .up }
        return orientation
    }

    /// LB6: the portrait matte the camera recorded with the photo, in the frame of `picture(of:document:)`; nil when none.
    static func recordedMatte(of original: URL, document: String?) -> CGImage? {
        RecordedAux.portraitMatte(original, then: userOrientation(document))
    }

    /// The subject's matte over `picture(of:document:)`: the recorded portrait matte when there is one (LB6), else
    /// Vision's; nil when neither finds one or the photo can't be read.
    static func matte(of original: URL, document: String?) async throws -> CGImage? {
        if let recorded = recordedMatte(of: original, document: document) { return recorded }
        guard let picture = picture(of: original, document: document) else { return nil }
        return try await VisionRequests.subjectMatte(picture)
    }

    /// The matte as the engine's `SegMask` JSON: `side` x `side` logits over the whole picture stretched to a square, rows
    /// top first, quantized to eighths, raw DEFLATE (what Apple's zlib writes), base64.
    static func segMask(_ matte: CGImage) -> [String: Any]? {
        let side = max(sides.lowerBound, min(max(matte.width, matte.height), sides.upperBound))
        var grey = [UInt8](repeating: 0, count: side * side)
        let drawn = grey.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(matte, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let logits = grey.map { UInt8(bitPattern: quantized($0)) }
        guard let deflated = try? (Data(logits) as NSData).compressed(using: .zlib) else { return nil }
        return ["side": side, "data": (deflated as Data).base64EncodedString()]
    }

    /// A coverage byte as a stored logit: fully in or out at the ends, the logit of the coverage between.
    static func quantized(_ coverage: UInt8) -> Int8 {
        switch coverage {
        case 0: return -127
        case 255: return 127
        default:
            let c = Double(coverage) / 255
            return Int8(max(-127, min(127, (log(c / (1 - c)) * logitScale).rounded())))
        }
    }

    /// The `develop.merge` that puts `seg` in focus: its own mask (the focus mask when it is ours, else the first named
    /// ours) gets the new selection in place; without one, a new Object mask (id = highest + 1) is added after the rest.
    /// Every other mask is sent back as it is. Lens Blur is switched on (the engine renders it only then); `lensBlur`
    /// adds its own fields to the same step (LB4: the focal range over the subject's depth).
    static func mergeParams(document: String?, seg: [String: Any], lensBlur: [String: Any] = [:]) -> String? {
        guard let settings = object(document) else { return nil }
        var list = masks(settings)
        let focus = (settings["lens_blur"] as? [String: Any])?["focus_mask"] as? NSNumber
        let named = list.indices.filter { isOwn(list[$0]) }
        let component: [String: Any] = ["shape": ["kind": "object", "hint": [] as [Any], "seg": seg]]
        let id: Int
        if let mine = named.first(where: { list[$0]["id"] as? NSNumber == focus }) ?? named.first {
            id = (list[mine]["id"] as? NSNumber)?.intValue ?? 0
            list[mine]["components"] = [component]
        } else {
            id = (list.compactMap { ($0["id"] as? NSNumber)?.intValue }.max() ?? 0) + 1
            list.append(["id": id, "name": maskName, "visible": true, "invert": false, "components": [component]])
        }
        let blur = lensBlur.merging(["enabled": true, "focus_mask": id]) { _, new in new }
        let params: [String: Any] = ["label": maskName, "settings": ["masks": list, "lens_blur": blur]]
        guard let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
