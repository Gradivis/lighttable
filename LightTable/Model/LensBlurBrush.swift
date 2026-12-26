//
//  LensBlurBrush.swift
//  LightTable
//
//  LB2: Lens Blur's Focus and Blur refine brushes, as Lightroom Classic's, and the
//  engine's fixed focus shapes. A stroke is captured as the heal brush's is (BrushStrokeCapture, over the crop-off
//  picture, so in the masks' own frame) and sent as ONE `lensBlur.brushStroke`: one undo step. Painting with Lens Blur
//  off switches it on in the same step. "Reset brushes" is `lensBlur.brushReset` (strokes only). The Shape picker is a
//  `develop.merge`: a fixed shape stands in for the focus only while no focus mask is named, so picking one clears the
//  focus mask, and Auto points it back at LB1's subject mask when there is one.
//

import CoreGraphics
import Foundation
import Observation

enum LensBlurBrushMode: String, CaseIterable, Sendable {
    case focus, blur

    var words: String { self == .focus ? LensBlurBrushWords.focus : LensBlurBrushWords.blur }
    var help: String { self == .focus ? LensBlurBrushWords.focusHelp : LensBlurBrushWords.blurHelp }
}

/// The engine's `FocusShape`, by its JSON name.
enum LensBlurShape: String, CaseIterable, Sendable {
    case auto, round, wide, tall

    var words: String {
        switch self {
        case .auto: LensBlurBrushWords.shapeAuto
        case .round: LensBlurBrushWords.shapeRound
        case .wide: LensBlurBrushWords.shapeHorizontal
        case .tall: LensBlurBrushWords.shapeVertical
        }
    }
}

enum LensBlurBrushWords {
    static let refine = "Refine"
    static let focus = "Focus"
    static let blur = "Blur"
    static let focusHelp = "Paint on the photo what should stay sharp"
    static let blurHelp = "Paint on the photo what should be blurred"
    static let reset = "Reset brushes"
    static let resetHelp = "Removes the Focus and Blur brush strokes; the rest of Lens Blur stays"
    static let size = "Size"
    static let feather = "Feather"
    static let flow = "Flow"
    static let shape = "Shape"
    static let shapeHelp = "What stays in focus: the subject (Auto), or a fixed shape in the middle of the photo"
    static let shapeAuto = "Auto"
    static let shapeRound = "Round"
    static let shapeHorizontal = "Horizontal"
    static let shapeVertical = "Vertical"
    static let couldNot = "Lens Blur could not take that stroke"
    static let bokeh = "Bokeh"
    static let bokehHelp = "The shape the blurred highlights take: Circle, Bubble, 5-Blade, Ring or Cat Eye"
    static let all = [refine, focus, blur, focusHelp, blurHelp, reset, resetHelp, size, feather, flow, shape, shapeHelp,
                      shapeAuto, shapeRound, shapeHorizontal, shapeVertical, couldNot, bokeh, bokehHelp]
        + LensBlurBokeh.allCases.map(\.words)
}

/// LB5: the engine's `Bokeh`, by its JSON name, in Lightroom's order. Circle is the engine's default, which it leaves out
/// of the stored JSON.
enum LensBlurBokeh: String, CaseIterable, Sendable {
    case circle, bubble, blades5, ring, catEye

    var words: String {
        switch self {
        case .circle: "Circle"
        case .bubble: "Bubble"
        case .blades5: "5-Blade"
        case .ring: "Ring"
        case .catEye: "Cat Eye"
        }
    }

    var symbol: String {
        switch self {
        case .circle: "circle.fill"
        case .bubble: "circle.inset.filled"
        case .blades5: "pentagon.fill"
        case .ring: "circle"
        case .catEye: "oval.portrait.fill"
        }
    }
}

enum LensBlurBrush {
    /// The engine clamps a stroke's size to 0.001...0.5 of the long edge; this is the useful part of it.
    static let sizeRange: ClosedRange<Double> = 0.005...0.25
    /// LB-SIZE: as the heal Size slider (HEAL-SIZE); the default 0.03 sits near the middle of the track.
    static let sizeScale = BrushSize.scale
    /// The engine's own `BrushStroke` defaults.
    static let defaultSize = 0.03
    static let defaultFeather = 50.0
    static let defaultFlow = 100.0
    /// The Amount Lens Blur gets when a stroke switches it on at 0 (the engine's own `findSubject` does the same).
    static let switchOnAmount = 50.0

    private static func settings(_ document: String?) -> [String: Any]? {
        document.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    private static func lensBlur(_ document: String?) -> [String: Any] { settings(document)?["lens_blur"] as? [String: Any] ?? [:] }

    private static func json(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The `lensBlur.brushStroke` parameters for one stroke.
    static func strokeParams(_ mode: LensBlurBrushMode, points: [CGPoint], size: Double, feather: Double, flow: Double) -> String? {
        guard !points.isEmpty else { return nil }
        return json(["mode": mode.rawValue, "points": points.map { [Double($0.x), Double($0.y)] },
                     "size": size, "feather": feather, "flow": flow])
    }

    /// The `develop.merge` that switches Lens Blur on (with an Amount when it has none); nil when it is already on.
    static func switchOnParams(_ document: String?) -> String? {
        let blur = lensBlur(document)
        guard blur["enabled"] as? Bool != true else { return nil }
        var on: [String: Any] = ["enabled": true]
        if (blur["amount"] as? NSNumber)?.doubleValue ?? 0 <= 0 { on["amount"] = switchOnAmount }
        return json(["label": "Lens Blur", "settings": ["lens_blur": on]])
    }

    /// The strokes of both brushes.
    static func strokeCount(_ document: String?) -> Int {
        let blur = lensBlur(document)
        return ((blur["focus_strokes"] as? [Any])?.count ?? 0) + ((blur["blur_strokes"] as? [Any])?.count ?? 0)
    }

    /// The focus mask the document names, when that mask exists.
    private static func focusMask(_ settings: [String: Any]) -> NSNumber? {
        guard let id = (settings["lens_blur"] as? [String: Any])?["focus_mask"] as? NSNumber else { return nil }
        return (settings["masks"] as? [[String: Any]] ?? []).contains { ($0["id"] as? NSNumber) == id } ? id : nil
    }

    /// The shape in effect: Auto while a focus mask is named (it wins over a shape), else the document's.
    static func shape(_ document: String?) -> LensBlurShape {
        guard let settings = settings(document), focusMask(settings) == nil else { return .auto }
        return ((settings["lens_blur"] as? [String: Any])?["shape"] as? String).flatMap(LensBlurShape.init(rawValue:)) ?? .auto
    }

    /// LB5: the bokeh shape in the document (Circle when it leaves it out, as the engine does).
    static func bokeh(_ document: String?) -> LensBlurBokeh {
        (lensBlur(document)["bokeh"] as? String).flatMap(LensBlurBokeh.init(rawValue:)) ?? .circle
    }

    /// The `develop.merge` for `bokeh`.
    static func bokehParams(_ bokeh: LensBlurBokeh) -> String? {
        json(["label": "Lens Blur Bokeh", "settings": ["lens_blur": ["bokeh": bokeh.rawValue]]])
    }

    /// Whether a fixed shape is in focus (the subject is then not looked for on its own).
    static func hasFixedShape(_ document: String?) -> Bool { shape(document) != .auto }

    /// The `develop.merge` for `shape`: a fixed one at its preset place (no moved area), with no focus mask; Auto with
    /// LB1's subject mask in focus again when there is one, else the engine's own subject estimate.
    static func shapeParams(_ shape: LensBlurShape, document: String?) -> String? {
        guard let settings = settings(document) else { return nil }
        var blur: [String: Any] = ["shape": shape.rawValue, "area": NSNull()]
        if shape == .auto {
            let mine = (settings["masks"] as? [[String: Any]] ?? []).first(where: LensBlurSubject.isOwn)
            blur["focus_mask"] = mine?["id"] ?? NSNull()
        } else {
            blur["focus_mask"] = NSNull()
        }
        return json(["label": "Lens Blur Shape", "settings": ["lens_blur": blur]])
    }
}

/// The refine brush of one loupe window: which brush is chosen (none: not painting), its size, feather and flow, and the
/// stroke being painted. The Lens Blur panel chooses; the loupe paints over the crop-off picture while one is chosen.
@MainActor
@Observable
final class LensBlurBrushTool {
    private(set) var mode: LensBlurBrushMode?
    var size = LensBlurBrush.defaultSize
    var feather = LensBlurBrush.defaultFeather
    var flow = LensBlurBrush.defaultFlow
    private(set) var stroke: BrushStrokeCapture?
    /// The last stroke was refused or failed; cleared by the next one that worked.
    private(set) var notice: String?

    var isPainting: Bool { mode != nil }

    /// The brush button: chooses that brush, or puts it down when it is the one chosen.
    func choose(_ wanted: LensBlurBrushMode) {
        mode = mode == wanted ? nil : wanted
        stroke = nil
    }

    func close() {
        mode = nil
        stroke = nil
        notice = nil
    }

    func begin(at point: CGPoint, picture: CGSize) {
        guard mode != nil, stroke == nil else { return }
        var capture = BrushStrokeCapture(size: size, picture: picture)
        capture.add(point)
        stroke = capture
    }

    func extend(to point: CGPoint) { stroke?.add(point) }

    /// The press is released: the stroke goes to the engine as one undo step. False when nothing was painted.
    @discardableResult
    func finish(in session: EditSession) async -> Bool {
        guard let capture = stroke, let mode else { return false }
        stroke = nil
        let painted = (try? await session.paintLensBlur(mode, points: capture.points, size: size, feather: feather, flow: flow)) ?? false
        notice = painted ? nil : LensBlurBrushWords.couldNot
        return painted
    }

    /// Esc: a stroke going is dropped; else the brush is put down. False when there was nothing to do.
    func escape() -> Bool {
        if stroke != nil { stroke = nil; return true }
        guard mode != nil else { return false }
        close()
        return true
    }

    func focusLost() { stroke = nil }
}
