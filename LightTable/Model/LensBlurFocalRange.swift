//
//  LensBlurFocalRange.swift
//  LightTable
//
//  LB4: Lens Blur focuses by the photo's stored depth map (LB3), as Lightroom
//  Classic's Focal Range does. In Focus: Subject (the subject, a mask or a shape, as before) or Depth
//  (`lens_blur.depth`). With Depth, a click on the photo focuses at the depth there, a box dragged on it keeps the depths
//  inside the box in focus, the Subject button keeps the subject's depths in focus, and a two-thumb slider sets the near
//  and far ends. Each is one `develop.merge`: one undo step. Visualize Depth colours the photo by its depth (blue far,
//  orange near): view-only, never in the settings, never exported.
//
//  The engine reads `focal_distance` (0 far .. 100 near) and `focal_range` (the share of the depth range kept sharp,
//  centred on the distance): a span lo...hi on the depth is distance (lo + hi) / 2 and range hi - lo.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation

enum LensBlurFocalRangeWords {
    static let focus = "Focus"
    static let subject = "Subject"
    static let depth = "Depth"
    static let focusHelp = "What stays sharp: the subject, or what lies within the focal range on the photo's depth"
    static let focalRange = "Focal Range"
    static let focalRangeHelp = "The depths kept sharp, far on the left to near on the right"
    static let pick = "Pick"
    static let pickHelp = "Click the photo to focus at that depth, or drag a box to keep the depths inside it sharp"
    static let visualize = "Visualize Depth"
    static let visualizeHelp = "Colours the photo by its depth, blue far to orange near. Only shown here, never exported"
    static let subjectDepthHelp = "Keeps the subject's depths in focus"
    static let estimating = "Estimating depth…"
    static let noModel = "Download the depth model in Settings › Modules"
    static let couldNot = "Lens Blur could not focus there"
    static let all = [focus, subject, depth, focusHelp, focalRange, focalRangeHelp, pick, pickHelp, visualize, visualizeHelp,
                      subjectDepthHelp, estimating, noModel, couldNot]
}

/// A depth map's bytes over the masks' frame (the uncropped, oriented photo): 0 far .. 255 near, rows top first.
struct LensBlurDepthGrid: Equatable, Sendable {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(width: Int, height: Int, bytes: [UInt8]) {
        guard width > 0, height > 0, bytes.count >= width * height else { return nil }
        self.width = width
        self.height = height
        self.bytes = Array(bytes.prefix(width * height))
    }

    /// The document's stored `lens_blur.depth_map`; nil without one, or when it doesn't decode.
    init?(document: String?) {
        guard let map = (LensBlurFocalRange.settings(document)?["lens_blur"] as? [String: Any])?["depth_map"] as? [String: Any],
              let w = (map["width"] as? NSNumber)?.intValue, let h = (map["height"] as? NSNumber)?.intValue,
              let text = map["data"] as? String, let deflated = Data(base64Encoded: text),
              let raw = try? (deflated as NSData).decompressed(using: .zlib) as Data, raw.count == w * h else { return nil }
        self.init(width: w, height: h, bytes: [UInt8](raw))
    }

    /// The depth (0 far ... 1 near) at a point of the masks' frame, sampled bilinearly between cell centres, as the
    /// engine's `depth_at` does.
    func value(at point: CGPoint) -> Double {
        let fx = min(max(Double(point.x) * Double(width) - 0.5, 0), Double(width - 1))
        let fy = min(max(Double(point.y) * Double(height) - 0.5, 0), Double(height - 1))
        let (x0, y0) = (Int(fx), Int(fy))
        let (x1, y1) = (min(x0 + 1, width - 1), min(y0 + 1, height - 1))
        let (tx, ty) = (fx - Double(x0), fy - Double(y0))
        func v(_ x: Int, _ y: Int) -> Double { Double(bytes[y * width + x]) / 255 }
        let top = v(x0, y0) + (v(x1, y0) - v(x0, y0)) * tx
        let bottom = v(x0, y1) + (v(x1, y1) - v(x0, y1)) * tx
        return top + (bottom - top) * ty
    }

    /// The share of the cells left out at each end of a span, so a few cells across an edge don't stretch it.
    static let spanTrim = 0.05

    /// The depths (0 ... 1) of the cells whose centres `inside` accepts, without the outer 5 % at each end; nil when
    /// none is inside.
    func span(where inside: (CGPoint) -> Bool) -> ClosedRange<Double>? {
        var values: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width where inside(CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height))) {
                values.append(bytes[y * width + x])
            }
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        let cut = Int((Double(values.count - 1) * Self.spanTrim).rounded())
        return Double(values[cut]) / 255 ... Double(values[values.count - 1 - cut]) / 255
    }
}

/// Where the masks' frame is on screen over the developed (cropped, straightened, flipped) picture drawn in `image`.
/// Masks are normalised to the oriented photo (EditGeometry step 2), so the way to the screen is the straighten turn,
/// the crop and the flips: one affine map. Lens corrections and perspective are not in it (as EditGeometry).
struct LensBlurDepthFrame: Equatable {
    let geometry: EditGeometry
    let image: CGRect

    /// `oriented`: the oriented photo's size, or any size of its aspect (the stored map's). nil when either has no size
    /// or the document is not a settings object.
    init?(document: String, oriented: CGSize, in image: CGRect) {
        guard oriented.width > 0, oriented.height > 0, image.width > 0, image.height > 0,
              var geometry = EditGeometry(settings: document, source: oriented) else { return nil }
        if geometry.oriented != oriented { geometry.source = CGSize(width: oriented.height, height: oriented.width) }
        self.geometry = geometry
        self.image = image
    }

    func screen(fromMask point: CGPoint) -> CGPoint {
        let out = geometry.output(fromStraightened: geometry.straightened(fromOriented: geometry.oriented(fromNormalised: point)), size: image.size)
        return CGPoint(x: image.minX + out.x, y: image.minY + out.y)
    }

    func mask(fromScreen point: CGPoint) -> CGPoint {
        let straightened = geometry.straightened(fromOutput: CGPoint(x: point.x - image.minX, y: point.y - image.minY), size: image.size)
        return geometry.normalised(fromOriented: geometry.oriented(fromStraightened: straightened))
    }

    /// The masks' unit square onto the screen, for drawing the depth map.
    var maskToScreen: CGAffineTransform {
        let (a, b, c) = (screen(fromMask: .zero), screen(fromMask: CGPoint(x: 1, y: 0)), screen(fromMask: CGPoint(x: 0, y: 1)))
        return CGAffineTransform(a: b.x - a.x, b: b.y - a.y, c: c.x - a.x, d: c.y - a.y, tx: a.x, ty: a.y)
    }
}

enum LensBlurFocalRange {
    static let label = "Lens Blur Focus"
    /// The engine's `LensBlur::DEFAULT_FOCAL_RANGE`: a click keeps this much around its depth when there is no range yet.
    static let defaultRange = 10.0
    /// The engine's own `focusAt` switches Lens Blur on at this Amount when it has none.
    static let switchOnAmount = 50.0

    static func settings(_ document: String?) -> [String: Any]? {
        document.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    private static func lensBlur(_ document: String?) -> [String: Any] { settings(document)?["lens_blur"] as? [String: Any] ?? [:] }

    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    /// Focusing by depth: switched on, with a stored map (the engine's `by_depth`).
    static func usesDepth(_ document: String?) -> Bool {
        lensBlur(document)["depth"] as? Bool == true && LensBlurDepth.hasMap(document)
    }

    /// The focal range as its near and far ends on the depth, 0 (far) ... 100 (near).
    static func span(_ document: String?) -> ClosedRange<Double> {
        let blur = lensBlur(document)
        let distance = number(blur["focal_distance"]) ?? 0, range = number(blur["focal_range"]) ?? 0
        let lo = min(max(distance - range / 2, 0), 100), hi = min(max(distance + range / 2, 0), 100)
        return lo ... max(lo, hi)
    }

    /// The `lens_blur` fields that focus by depth on `lo...hi` (0 ... 100): Lens Blur on (with an Amount when it has none).
    static func depthFields(_ span: ClosedRange<Double>, document: String?) -> [String: Any] {
        let lo = min(max(span.lowerBound, 0), 100), hi = min(max(span.upperBound, lo), 100)
        return depthFields(distance: (lo + hi) / 2, range: hi - lo, document: document)
    }

    static func depthFields(distance: Double, range: Double, document: String?) -> [String: Any] {
        var fields: [String: Any] = ["enabled": true, "depth": true, "focal_distance": min(max(distance, 0), 100),
                                     "focal_range": min(max(range, 0), 100)]
        if number(lensBlur(document)["amount"]) ?? 0 <= 0 { fields["amount"] = switchOnAmount }
        return fields
    }

    /// The whole `develop.merge`: `lens_blur` fields plus, when its eye is off, the Lens Blur section switched back on.
    static func mergeParams(_ fields: [String: Any], document: String?, extra: [String: Any] = [:]) -> String? {
        var changes = extra
        var blur = extra["lens_blur"] as? [String: Any] ?? [:]
        blur.merge(fields) { _, new in new }
        changes["lens_blur"] = blur
        if let off = settings(document)?["disabled_sections"] as? [String], off.contains("lensBlur"), fields["enabled"] as? Bool == true {
            changes["disabled_sections"] = off.filter { $0 != "lensBlur" }
        }
        let params: [String: Any] = ["label": label, "settings": changes]
        guard let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The slider's two ends.
    static func rangeParams(_ span: ClosedRange<Double>, document: String?) -> String? {
        mergeParams(depthFields(span, document: document), document: document)
    }

    /// A click at `point` (the masks' frame): the focal distance at its depth, the range kept (or the default one), as
    /// the engine's `lensBlur.focusAt`.
    static func clickParams(at point: CGPoint, grid: LensBlurDepthGrid, document: String?) -> String? {
        let range = number(lensBlur(document)["focal_range"]).flatMap { $0 > 0 ? $0 : nil } ?? defaultRange
        return mergeParams(depthFields(distance: grid.value(at: point) * 100, range: range, document: document), document: document)
    }

    /// A box dragged on screen from `a` to `b`: the depths of the map's cells inside it.
    static func boxSpan(from a: CGPoint, to b: CGPoint, frame: LensBlurDepthFrame, grid: LensBlurDepthGrid) -> ClosedRange<Double>? {
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let toScreen = frame.maskToScreen
        guard let span = grid.span(where: { box.contains($0.applying(toScreen)) }) else { return nil }
        return span.lowerBound * 100 ... span.upperBound * 100
    }

    /// Switching to Subject: depth off, the range kept for coming back.
    static func subjectParams(document: String?) -> String? {
        let params: [String: Any] = ["label": label, "settings": ["lens_blur": ["depth": false]]]
        guard let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Switching to Depth: the range already set, when depth was used before; else the subject's depths (`subject`, a
    /// `SegMask`), or a default range at the middle of the photo.
    static func depthOnParams(document: String?, grid: LensBlurDepthGrid, subject: [String: Any]?) -> String? {
        let blur = lensBlur(document)
        if (number(blur["focal_range"]) ?? 0) > 0 || (number(blur["focal_distance"]) ?? 0) > 0 {
            return rangeParams(span(document), document: document)
        }
        if let subject, let span = subjectSpan(subject, grid: grid) { return rangeParams(span, document: document) }
        return clickParams(at: CGPoint(x: 0.5, y: 0.5), grid: grid, document: document)
    }

    // MARK: The subject's depth

    /// The `seg` of LB1's "Lens Blur Subject" mask, when the document has one.
    static func storedSubject(_ document: String?) -> [String: Any]? {
        let masks = settings(document)?["masks"] as? [[String: Any]] ?? []
        let mine = masks.first(where: LensBlurSubject.isOwn)
        let component = (mine?["components"] as? [[String: Any]])?.first
        return (component?["shape"] as? [String: Any])?["seg"] as? [String: Any]
    }

    /// A `SegMask` (side x side logits over the masks' frame stretched to a square) as its in-or-out grid.
    static func selection(_ seg: [String: Any]) -> (side: Int, inside: [Bool])? {
        guard let side = (seg["side"] as? NSNumber)?.intValue, side > 0, let text = seg["data"] as? String,
              let deflated = Data(base64Encoded: text), let raw = try? (deflated as NSData).decompressed(using: .zlib) as Data,
              raw.count == side * side else { return nil }
        return (side, raw.map { Int8(bitPattern: $0) > 0 })
    }

    /// The subject's depths, 0 ... 100.
    static func subjectSpan(_ seg: [String: Any], grid: LensBlurDepthGrid) -> ClosedRange<Double>? {
        guard let (side, inside) = selection(seg) else { return nil }
        let span = grid.span { p in
            let x = min(max(Int(p.x * Double(side)), 0), side - 1), y = min(max(Int(p.y * Double(side)), 0), side - 1)
            return inside[y * side + x]
        }
        return span.map { $0.lowerBound * 100 ... $0.upperBound * 100 }
    }

    // MARK: Visualize Depth

    /// The map as colours, blue far to orange near (the same ramp as the slider's track), RGBA rows top first.
    static func colour(_ depth: Double) -> (r: Double, g: Double, b: Double) {
        let stops: [(Double, Double, Double)] = [(0.16, 0.32, 0.95), (0.35, 0.75, 0.85), (0.95, 0.85, 0.35), (1.0, 0.5, 0.1)]
        let t = min(max(depth, 0), 1) * Double(stops.count - 1)
        let i = min(Int(t), stops.count - 2), f = t - Double(i)
        let (a, b) = (stops[i], stops[i + 1])
        return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f, a.2 + (b.2 - a.2) * f)
    }

    static func picture(_ grid: LensBlurDepthGrid) -> CGImage? {
        let table: [[UInt8]] = (0...255).map { v in
            let c = colour(Double(v) / 255)
            return [UInt8(c.r * 255), UInt8(c.g * 255), UInt8(c.b * 255), 255]
        }
        let pixels = grid.bytes.flatMap { table[Int($0)] }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: grid.width, height: grid.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: grid.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Visualize Depth and the focal-range picker of one loupe window. View-only: nothing here is in the settings.
@MainActor
@Observable
final class LensBlurDepthTool {
    var visualize = false
    /// Clicks and drags on the photo set the focal range (the loupe's own click-to-zoom waits meanwhile).
    var picking = false
    /// The box being dragged, in the overlay's space.
    private(set) var box: (start: CGPoint, end: CGPoint)?
    private(set) var notice: String?
    /// The coloured map, made once per stored map.
    @ObservationIgnored private var cached: (grid: LensBlurDepthGrid, image: CGImage)?

    /// A drag shorter than this is a click.
    static let clickSlop: CGFloat = 4

    func close() {
        visualize = false
        picking = false
        box = nil
        notice = nil
    }

    func escape() -> Bool {
        if box != nil { box = nil; return true }
        guard picking else { return false }
        picking = false
        return true
    }

    func picture(_ grid: LensBlurDepthGrid) -> CGImage? {
        if let cached, cached.grid == grid { return cached.image }
        guard let image = LensBlurFocalRange.picture(grid) else { return nil }
        cached = (grid, image)
        return image
    }

    func dragged(from start: CGPoint, to end: CGPoint) { box = (start, end) }

    /// The press is released: a click focuses at the depth there, a box on the depths inside it. One undo step.
    @discardableResult
    func release(at end: CGPoint, from start: CGPoint, frame: LensBlurDepthFrame, in session: EditSession) async -> Bool {
        box = nil
        let done: Bool
        if hypot(end.x - start.x, end.y - start.y) <= Self.clickSlop {
            done = (try? await session.focusLensBlurDepth(at: frame.mask(fromScreen: end))) ?? false
        } else {
            done = (try? await session.focusLensBlurDepth(boxFrom: start, to: end, frame: frame)) ?? false
        }
        notice = done ? nil : LensBlurFocalRangeWords.couldNot
        return done
    }
}
