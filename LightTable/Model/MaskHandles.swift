//
//  MaskHandles.swift
//  LightTable
//
//  Masks step 2C: the sums behind drawing and dragging a linear or radial mask on the photo, no
//  views (MaskOverlay draws, MaskTool holds the drag and sends it). The engine says once where a grid of the picture's
//  points lie in the frame masks are kept in (MaskMap, from `lt.maskPoints`); everything here goes through that one map,
//  both ways, so a handle, the pointer and the rendered mask agree under any crop, turn or correction, and no move of the
//  pointer waits for the engine.
//

import CoreGraphics
import Foundation
import LightTableKit
import SwiftUI

/// A linear or radial mask's shape, as the settings document keeps it: points in fractions of the photo's width and height,
/// a radial's radii in fractions of its long edge, its angle in degrees there.
enum MaskShape: Equatable {
    /// All of the mask at `start`, none of it at `end`.
    case linear(start: CGPoint, end: CGPoint)
    case radial(center: CGPoint, rx: Double, ry: Double, angle: Double, feather: Double, invert: Bool)

    init?(stored shape: [String: Any]) {
        func number(_ key: String) -> Double? { (shape[key] as? NSNumber)?.doubleValue }
        func point(_ key: String) -> CGPoint? {
            guard let p = shape[key] as? [String: Any], let x = p["x"] as? NSNumber, let y = p["y"] as? NSNumber else { return nil }
            return CGPoint(x: x.doubleValue, y: y.doubleValue)
        }
        switch shape["kind"] as? String {
        case "linear":
            guard let start = point("start"), let end = point("end") else { return nil }
            self = .linear(start: start, end: end)
        case "radial":
            guard let center = point("center"), let rx = number("rx"), let ry = number("ry") else { return nil }
            self = .radial(center: center, rx: rx, ry: ry, angle: number("angle") ?? 0, feather: number("feather") ?? 0,
                           invert: shape["invert"] as? Bool ?? false)
        default: return nil
        }
    }

    /// `mask.update`'s shape.
    var stored: [String: Any] {
        object { ["x": Double($0.x), "y": Double($0.y)] }
    }

    /// `mask.add`'s params.
    var added: [String: Any] {
        object { [Double($0.x), Double($0.y)] }
    }

    private func object(_ point: (CGPoint) -> Any) -> [String: Any] {
        switch self {
        case let .linear(start, end): ["kind": "linear", "start": point(start), "end": point(end)]
        case let .radial(center, rx, ry, angle, feather, invert):
            ["kind": "radial", "center": point(center), "rx": rx, "ry": ry, "angle": angle, "feather": feather, "invert": invert]
        }
    }
}

/// Where the picture's points lie in the frame masks are kept in, and back. The engine is asked once for a grid of them,
/// three pictures wide and high with the picture in the middle, so a handle beside the picture has its place too. With no
/// lens or perspective correction the map is a plain turn and scale, exact everywhere; with one, points between the grid's
/// are worked out from the four round them (within a small fraction of a point), and one it has no place for is nil.
struct MaskMap: Equatable {
    private static let low = -1.0
    private static let cells = 96
    private static let perPicture = 32.0
    private static let side = cells + 1

    /// The picture's points to ask the engine about, as fractions of its width and height.
    static let nodes: [CGPoint] = (0..<side * side).map { node($0 % side, $0 / side) }
    private static func node(_ i: Int, _ j: Int) -> CGPoint { CGPoint(x: low + Double(i) / perPicture, y: low + Double(j) / perPicture) }

    /// The frame's size, of which only the shape counts.
    let size: CGSize
    private let grid: [CGPoint?]
    private let plain: CGAffineTransform?
    private let back: CGAffineTransform
    /// The length of the picture's diagonal in that frame, in long edges: how far a line must go to cross the picture.
    let reach: Double

    /// nil when the engine gave no place for the picture's own corners.
    init?(points: [CGPoint?], size: CGSize) {
        guard points.count == Self.nodes.count, size.width > 0, size.height > 0 else { return nil }
        func at(_ x: Int, _ y: Int) -> CGPoint? { points[(y + 1) * 32 * Self.side + (x + 1) * 32] }
        guard let o = at(0, 0), let x = at(1, 0), let y = at(0, 1) else { return nil }
        let straight = CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y)
        guard abs(straight.a * straight.d - straight.b * straight.c) > 1e-12 else { return nil }
        let exact = zip(Self.nodes, points).allSatisfy { from, to in
            guard let to else { return false }
            let p = from.applying(straight)
            return abs(p.x - to.x) < 1e-7 && abs(p.y - to.y) < 1e-7
        }
        (self.size, grid, plain, back) = (size, points, exact ? straight : nil, straight.inverted())
        let long = max(size.width, size.height)
        func length(_ dx: CGFloat, _ dy: CGFloat) -> Double { Double(hypot(dx * size.width / long, dy * size.height / long)) }
        reach = max(length(straight.a + straight.c, straight.b + straight.d), length(straight.a - straight.c, straight.b - straight.d))
    }

    var isPlain: Bool { plain != nil }

    /// The grid square `p` is in, its corners there, and where in it `p` is.
    private func square(_ p: CGPoint) -> (CGPoint, CGPoint, CGPoint, CGPoint, u: CGFloat, v: CGFloat)? {
        let (x, y) = ((p.x - Self.low) * Self.perPicture, (p.y - Self.low) * Self.perPicture)
        guard x >= 0, y >= 0, x <= CGFloat(Self.cells), y <= CGFloat(Self.cells) else { return nil }
        let (i, j) = (min(Int(x), Self.cells - 1), min(Int(y), Self.cells - 1))
        guard let a = grid[j * Self.side + i], let b = grid[j * Self.side + i + 1],
              let c = grid[(j + 1) * Self.side + i], let d = grid[(j + 1) * Self.side + i + 1] else { return nil }
        return (a, b, c, d, x - CGFloat(i), y - CGFloat(j))
    }

    func mask(fromPicture p: CGPoint) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite else { return nil }
        if let plain { return p.applying(plain) }
        guard let (a, b, c, d, u, v) = square(p) else { return nil }
        func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat { (a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + d * u) * v }
        return CGPoint(x: mix(a.x, b.x, c.x, d.x), y: mix(a.y, b.y, c.y, d.y))
    }

    /// The same map the other way: the picture's point whose place in the mask's frame is `m`. `near`: a point close to it,
    /// when one is known (the last one along a line).
    func picture(fromMask m: CGPoint, near: CGPoint? = nil) -> CGPoint? {
        guard m.x.isFinite, m.y.isFinite else { return nil }
        if plain != nil { return m.applying(back) }
        if let near, let found = search(m, from: near) { return found }
        if let found = search(m, from: CGPoint(x: 0.5, y: 0.5)) { return found }
        // A strong correction can lead the search astray from the middle: from the nearest of a coarser grid instead.
        var best: (distance: CGFloat, node: CGPoint)?
        for j in stride(from: 0, through: Self.cells, by: 8) {
            for i in stride(from: 0, through: Self.cells, by: 8) {
                guard let q = grid[j * Self.side + i] else { continue }
                let distance = hypot(q.x - m.x, q.y - m.y)
                if distance < best?.distance ?? .infinity { best = (distance, Self.node(i, j)) }
            }
        }
        return best.flatMap { search(m, from: $0.node) }
    }

    /// Newton's method over the grid; nil when it ends anywhere but at `m`.
    private func search(_ m: CGPoint, from start: CGPoint) -> CGPoint? {
        var p = start
        for _ in 0..<24 {
            guard let (a, b, c, d, u, v) = square(p), let q = mask(fromPicture: p) else { return nil }
            // How the place moves along the picture's x and y here.
            let (xx, xy) = (((b.x - a.x) * (1 - v) + (d.x - c.x) * v) * Self.perPicture, ((b.y - a.y) * (1 - v) + (d.y - c.y) * v) * Self.perPicture)
            let (yx, yy) = (((c.x - a.x) * (1 - u) + (d.x - b.x) * u) * Self.perPicture, ((c.y - a.y) * (1 - u) + (d.y - b.y) * u) * Self.perPicture)
            let determinant = xx * yy - xy * yx
            guard abs(determinant) > 1e-12 else { return nil }
            let (ex, ey) = (m.x - q.x, m.y - q.y)
            var (dx, dy) = ((ex * yy - ey * yx) / determinant, (ey * xx - ex * xy) / determinant)
            if hypot(dx, dy) < 1e-7 { return p }
            let far = hypot(dx, dy) / 0.25
            if far > 1 { (dx, dy) = (dx / far, dy / far) }
            let limits = CGFloat(Self.low)...CGFloat(Self.low) + CGFloat(Self.cells) / CGFloat(Self.perPicture)
            p = CGPoint(x: min(max(p.x + dx, limits.lowerBound), limits.upperBound), y: min(max(p.y + dy, limits.lowerBound), limits.upperBound))
        }
        return nil
    }
}

/// The map with the picture where it is drawn now: the mask's frame to the screen and back.
struct MaskCanvas: Equatable {
    let map: MaskMap
    /// Where the picture is drawn, in the overlay's space, and that space's size.
    let image: CGRect
    let view: CGSize

    func screen(_ mask: CGPoint, near: CGPoint? = nil) -> CGPoint? {
        map.picture(fromMask: mask, near: near.map(picture)).map(screen(ofPicture:))
    }

    func screen(ofPicture point: CGPoint) -> CGPoint { CGPoint(x: image.minX + point.x * image.width, y: image.minY + point.y * image.height) }

    func mask(_ screen: CGPoint) -> CGPoint? { map.mask(fromPicture: picture(screen)) }

    func picture(_ screen: CGPoint) -> CGPoint { CGPoint(x: (screen.x - image.minX) / image.width, y: (screen.y - image.minY) / image.height) }

    // Lengths and angles are only true in long edges, not in fractions of the width and the height.
    private var perLong: CGSize {
        let long = max(map.size.width, map.size.height)
        return CGSize(width: map.size.width / long, height: map.size.height / long)
    }
    func long(_ mask: CGPoint) -> CGPoint { CGPoint(x: mask.x * perLong.width, y: mask.y * perLong.height) }
    func fractions(_ long: CGPoint) -> CGPoint { CGPoint(x: long.x / perLong.width, y: long.y / perLong.height) }
    func long(fromScreen point: CGPoint) -> CGPoint? { mask(point).map(long) }
    func screen(fromLong point: CGPoint, near: CGPoint? = nil) -> CGPoint? { screen(fractions(point), near: near) }
}

/// What a press takes hold of.
enum MaskHandle: Hashable {
    /// Linear: the line where all of the mask ends, the one where none is left, and the middle.
    case full, none, middle
    /// Radial: its centre or anywhere inside, one of the four edges (right, below, left, above of the unturned oval), the
    /// handle that turns it, and the one on the inner outline.
    case centre, inside, edge(Int), turn, feather
}

enum MaskGeometry {
    /// A handle is taken from this far from its middle, however small it is drawn; a line from this far either side.
    static let reach: CGFloat = 13
    static let lineReach: CGFloat = 7
    /// A radial's handles stay this far from its centre, so a small one can still be taken by each.
    static let apart: CGFloat = 18
    /// How far outside the oval the handle that turns it is.
    static let turnGap: CGFloat = 26
    static let snapDegrees = 15.0
    /// The smallest a mask can be made, in long edges.
    static let minLength = 0.004
    static let minRadius = 0.002
    /// Along which direction of the oval the feather's handle is: between two edges.
    static let featherDirection = CGVector(dx: 0.5.squareRoot(), dy: 0.5.squareRoot())

    static func axis(_ edge: Int) -> CGVector { [CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1)][edge] }

    /// `point` turned about `anchor` to the nearest 15 degrees as seen on screen, as far from it as it was.
    static func snapped(_ point: CGPoint, about anchor: CGPoint) -> CGPoint {
        let (dx, dy) = (point.x - anchor.x, point.y - anchor.y)
        let step = snapDegrees * .pi / 180
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(x: anchor.x + cos(angle) * length, y: anchor.y + sin(angle) * length)
    }

    /// A point of the oval's own frame (its radii along x and y) in long edges.
    static func rim(_ center: CGPoint, _ angle: Double, _ x: Double, _ y: Double) -> CGPoint {
        let (s, c) = (sin(angle * .pi / 180), cos(angle * .pi / 180))
        return CGPoint(x: center.x + x * c - y * s, y: center.y + x * s + y * c)
    }

    /// And back.
    static func local(_ point: CGPoint, _ center: CGPoint, _ angle: Double) -> CGPoint {
        let (s, c) = (sin(angle * .pi / 180), cos(angle * .pi / 180))
        let (dx, dy) = (point.x - center.x, point.y - center.y)
        return CGPoint(x: dx * c + dy * s, y: dy * c - dx * s)
    }

    /// The shape a drag from `a` to `b` on the photo draws, both on screen. Linear: from all of the mask to none, `even`
    /// (Shift) at a step of 15 degrees. Radial: from the centre out to a corner of the box round it, `even` a circle as far
    /// out as the pointer. Never a sliver: neither radius under a tenth of the other. nil when a point has no place.
    static func drawn(_ kind: MaskPlace.Shape, from a: CGPoint, to b: CGPoint, even: Bool, on canvas: MaskCanvas) -> MaskShape? {
        switch kind {
        case .linear:
            guard hypot(b.x - a.x, b.y - a.y) >= 1, let start = canvas.long(fromScreen: a), let end = canvas.long(fromScreen: even ? snapped(b, about: a) : b)
            else { return nil }
            return .linear(start: canvas.fractions(start), end: canvas.fractions(apart(end, from: start, else: end)))
        case .radial:
            var (width, height) = (abs(b.x - a.x), abs(b.y - a.y))
            if even { (width, height) = (hypot(width, height), hypot(width, height)) }
            (width, height) = (max(width, height / 10, 1), max(height, width / 10, 1))
            let points = [a, CGPoint(x: a.x + width, y: a.y), CGPoint(x: a.x, y: a.y + height)]
            return MaskPlace.shape(.radial, points: points.map(canvas.mask), size: canvas.map.size)
        }
    }

    /// `end`, no nearer to `start` than a mask may be short; on the side of `fallback` when the two meet.
    fileprivate static func apart(_ end: CGPoint, from start: CGPoint, else fallback: CGPoint) -> CGPoint {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length < minLength else { return end }
        let towards = length > 1e-9 ? end : fallback
        let (dx, dy) = (towards.x - start.x, towards.y - start.y)
        let whole = max(hypot(dx, dy), 1e-12)
        return CGPoint(x: start.x + dx / whole * minLength, y: start.y + dy / whole * minLength)
    }
}

/// One handle's drag: the shape as it was at the press, moved by what the pointer has moved since, so nothing jumps to the
/// pointer when it was taken a little off its middle, and a zoom meanwhile changes nothing.
struct MaskDrag: Equatable {
    let handle: MaskHandle
    let from: MaskShape
    /// Where it was taken, in long edges.
    private let press: CGPoint
    /// The side the turning handle was on, kept through the drag.
    let turnEdge: Int

    /// nil when the press has no place in the photo.
    init?(_ handle: MaskHandle, of shape: MaskShape, at point: CGPoint, turnEdge: Int = 3, on canvas: MaskCanvas) {
        guard let press = canvas.long(fromScreen: point) else { return nil }
        (self.handle, from, self.press, self.turnEdge) = (handle, shape, press, turnEdge)
    }

    /// The shape with the pointer at `point`; `even`: Shift. nil when that has no place in the photo (the last one stays).
    func shape(at point: CGPoint, even: Bool, on canvas: MaskCanvas) -> MaskShape? {
        guard let now = canvas.long(fromScreen: point) else { return nil }
        let moved = CGVector(dx: now.x - press.x, dy: now.y - press.y)
        func shifted(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + moved.dx, y: p.y + moved.dy) }
        switch from {
        case let .linear(start, end):
            let (a, b) = (canvas.long(start), canvas.long(end))
            /// The end being dragged, the other one still.
            func pulled(_ mine: CGPoint, _ other: CGPoint) -> CGPoint {
                var to = shifted(mine)
                if even, let anchor = canvas.screen(fromLong: other), let place = canvas.screen(fromLong: to),
                   let snapped = canvas.long(fromScreen: MaskGeometry.snapped(place, about: anchor)) { to = snapped }
                return canvas.fractions(MaskGeometry.apart(to, from: other, else: mine))
            }
            switch handle {
            case .full: return .linear(start: pulled(a, b), end: end)
            case .none: return .linear(start: start, end: pulled(b, a))
            case .middle: return .linear(start: canvas.fractions(shifted(a)), end: canvas.fractions(shifted(b)))
            default: return nil
            }
        case let .radial(center, rx, ry, angle, feather, invert):
            let middle = canvas.long(center)
            let (was, at) = (MaskGeometry.local(press, middle, angle), MaskGeometry.local(now, middle, angle))
            switch handle {
            case .centre, .inside:
                return .radial(center: canvas.fractions(shifted(middle)), rx: rx, ry: ry, angle: angle, feather: feather, invert: invert)
            case let .edge(index):
                let axis = MaskGeometry.axis(index)
                let out = Double((at.x - was.x) * axis.dx + (at.y - was.y) * axis.dy)
                let radius = axis.dx != 0 ? rx : ry
                let new = min(max(radius + out, MaskGeometry.minRadius), 10)
                let ratio = new / max(radius, 1e-9)
                func other(_ r: Double) -> Double { even ? min(max(r * ratio, MaskGeometry.minRadius), 10) : r }
                return .radial(center: center, rx: axis.dx != 0 ? new : other(rx), ry: axis.dx != 0 ? other(ry) : new, angle: angle,
                               feather: feather, invert: invert)
            case .turn:
                func direction(_ p: CGPoint) -> Double { Double(atan2(p.y - middle.y, p.x - middle.x)) * 180 / .pi }
                var turned = angle + direction(now) - direction(press)
                if even {
                    let (axis, length) = (MaskGeometry.axis(turnEdge), max(rx, ry))
                    let tip = MaskGeometry.rim(middle, turned, Double(axis.dx) * length, Double(axis.dy) * length)
                    if let anchor = canvas.screen(fromLong: middle), let place = canvas.screen(fromLong: tip),
                       let snapped = canvas.long(fromScreen: MaskGeometry.snapped(place, about: anchor)) { turned += direction(snapped) - direction(tip) }
                }
                return .radial(center: center, rx: rx, ry: ry, angle: Self.halfTurn(turned), feather: feather, invert: invert)
            case .feather:
                // Along the handle's own direction, in radii: the inner outline is at 1 less the feather.
                func out(_ p: CGPoint) -> Double {
                    Double(p.x) / max(rx, 1e-9) * MaskGeometry.featherDirection.dx + Double(p.y) / max(ry, 1e-9) * MaskGeometry.featherDirection.dy
                }
                let new = feather - (out(at) - out(was)) * 100
                return .radial(center: center, rx: rx, ry: ry, angle: angle, feather: min(max(new, 0), 100).rounded(), invert: invert)
            default: return nil
            }
        }
    }

    /// The same angle between -180 and 180.
    private static func halfTurn(_ degrees: Double) -> Double {
        let turned = degrees.remainder(dividingBy: 360)
        return turned.isFinite ? turned : 0
    }
}

/// A mask's outline and handles, on screen.
struct MaskDrawing: Equatable {
    struct Knob: Equatable {
        let handle: MaskHandle
        let at: CGPoint
    }

    /// Linear: the lines where all of the mask ends and where none is left, and the middle one. Radial: the outer outline
    /// and the inner one. Each in the pieces that have a place on the picture.
    private(set) var full: [[CGPoint]] = []
    private(set) var none: [[CGPoint]] = []
    private(set) var middle: [[CGPoint]] = []
    private(set) var outer: [[CGPoint]] = []
    private(set) var inner: [[CGPoint]] = []
    /// The line that joins a linear mask's handles, or a radial's edge to the handle that turns it.
    private(set) var stem: [CGPoint] = []
    private(set) var knobs: [Knob] = []
    private(set) var turnEdge = 3

    /// `turnEdge`: the side the turning handle is held on by a drag; otherwise the first with room in the view.
    init(_ shape: MaskShape, on canvas: MaskCanvas, turnEdge held: Int? = nil) {
        switch shape {
        case let .linear(start, end): linear(canvas.long(start), canvas.long(end), canvas)
        case let .radial(center, rx, ry, angle, feather, _): radial(canvas.long(center), rx, ry, angle, feather, canvas, held)
        }
    }

    private mutating func linear(_ a: CGPoint, _ b: CGPoint, _ canvas: MaskCanvas) {
        let length = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
        let across = CGVector(dx: -(b.y - a.y) / length, dy: (b.x - a.x) / length)
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let picture = canvas.map.mask(fromPicture: CGPoint(x: 0.5, y: 0.5)).map(canvas.long) ?? mid
        /// The line through `p`, from its point nearest the picture's middle far enough each way to cross the picture.
        func line(_ p: CGPoint) -> [[CGPoint]] {
            let along = (picture.x - p.x) * across.dx + (picture.y - p.y) * across.dy
            let steps = canvas.map.isPlain ? 1 : 32
            return Self.pieces((-steps...steps).map { step in
                let s = along + CGFloat(step) / CGFloat(steps) * 1.5 * canvas.map.reach
                return CGPoint(x: p.x + across.dx * s, y: p.y + across.dy * s)
            }, canvas)
        }
        (full, middle, none) = (line(a), line(mid), line(b))
        for (handle, p) in [(MaskHandle.full, a), (.none, b), (.middle, mid)] {
            if let at = canvas.screen(fromLong: p) { knobs.append(Knob(handle: handle, at: at)) }
        }
        stem = Self.pieces((0...8).map { CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / 8, y: a.y + (b.y - a.y) * CGFloat($0) / 8) }, canvas).first ?? []
    }

    private mutating func radial(_ center: CGPoint, _ rx: Double, _ ry: Double, _ angle: Double, _ feather: Double, _ canvas: MaskCanvas, _ held: Int?) {
        let within = 1 - min(max(feather, 0), 100) / 100
        func outline(_ part: Double) -> [[CGPoint]] {
            Self.pieces((0...96).map { step in
                let t = Double(step) / 96 * 2 * .pi
                return MaskGeometry.rim(center, angle, cos(t) * rx * part, sin(t) * ry * part)
            }, canvas)
        }
        outer = outline(1)
        if within > 0.01, within < 0.99 { inner = outline(within) }
        guard let middle = canvas.screen(fromLong: center) else { return }
        /// The place `part` of the way out along `axis`, and the direction it lies in, no nearer the centre than `apart`.
        func out(_ axis: CGVector, _ part: Double) -> (at: CGPoint, way: CGVector)? {
            guard let tip = canvas.screen(fromLong: MaskGeometry.rim(center, angle, Double(axis.dx) * rx * part, Double(axis.dy) * ry * part), near: middle),
                  let rim = part == 1 ? tip : canvas.screen(fromLong: MaskGeometry.rim(center, angle, Double(axis.dx) * rx, Double(axis.dy) * ry), near: middle)
            else { return nil }
            let length = hypot(rim.x - middle.x, rim.y - middle.y)
            guard length > 0.01 else { return nil }
            let way = CGVector(dx: (rim.x - middle.x) / length, dy: (rim.y - middle.y) / length)
            guard hypot(tip.x - middle.x, tip.y - middle.y) < MaskGeometry.apart else { return (tip, way) }
            return (CGPoint(x: middle.x + way.dx * MaskGeometry.apart, y: middle.y + way.dy * MaskGeometry.apart), way)
        }
        knobs.append(Knob(handle: .centre, at: middle))
        let edges = (0..<4).map { out(MaskGeometry.axis($0), 1) }
        for (index, edge) in edges.enumerated() { if let edge { knobs.append(Knob(handle: .edge(index), at: edge.at)) } }
        if let feather = out(MaskGeometry.featherDirection, within) { knobs.append(Knob(handle: .feather, at: feather.at)) }
        func turn(_ index: Int) -> CGPoint? {
            edges[index].map { CGPoint(x: $0.at.x + $0.way.dx * MaskGeometry.turnGap, y: $0.at.y + $0.way.dy * MaskGeometry.turnGap) }
        }
        let room = CGRect(origin: .zero, size: canvas.view).insetBy(dx: 8, dy: 8)
        turnEdge = held ?? [3, 1, 0, 2].first { turn($0).map(room.contains) == true } ?? 3
        if let at = turn(turnEdge), let edge = edges[turnEdge] {
            knobs.append(Knob(handle: .turn, at: at))
            stem = [edge.at, at]
        }
    }

    /// The points on screen, broken where one has no place.
    private static func pieces(_ points: [CGPoint], _ canvas: MaskCanvas) -> [[CGPoint]] {
        var (pieces, piece): ([[CGPoint]], [CGPoint]) = ([], [])
        for point in points {
            if let at = canvas.screen(fromLong: point, near: piece.last) { piece.append(at) } else {
                if piece.count > 1 { pieces.append(piece) }
                piece = []
            }
        }
        return piece.count > 1 ? pieces + [piece] : pieces
    }

    /// The oval's inside, where a drag moves it; empty for a linear mask.
    var inside: Path { Self.path(outer, closed: true) }

    /// What a press at `point` takes: the nearest handle within reach, else one of a linear mask's lines, else the inside.
    func hit(_ point: CGPoint) -> MaskHandle? {
        func distance(_ p: CGPoint) -> CGFloat { hypot(p.x - point.x, p.y - point.y) }
        if let knob = knobs.min(by: { distance($0.at) < distance($1.at) }), distance(knob.at) <= MaskGeometry.reach { return knob.handle }
        let lines: [(MaskHandle, CGFloat)] = [(.full, full), (.none, none), (.middle, middle)].compactMap { handle, pieces in
            pieces.compactMap { HealFrame.distance(from: point, to: $0) }.min().map { (handle, $0) }
        }
        if let line = lines.min(by: { $0.1 < $1.1 }), line.1 <= MaskGeometry.lineReach { return line.0 }
        return inside.contains(point) ? .inside : nil
    }

    static func path(_ pieces: [[CGPoint]], closed: Bool = false) -> Path {
        Path { path in
            for piece in pieces {
                path.addLines(piece)
                if closed { path.closeSubpath() }
            }
        }
    }
}

/// The loupe's tools that work on the picture itself, and the Masks panel, which they give way to and which gives way to them.
@MainActor
struct PictureTools {
    let crop: CropToolModel
    let heal: HealToolModel
    let redEye: RedEyeToolModel
    let editor: LoupeEditor?

    var isOpen: Bool {
        if crop.wanted || heal.wanted || redEye.wanted { return true }
        guard let editor else { return false }
        return editor.lensBlurBrush.isPainting || editor.dodgeBurnBrush.isPainting || editor.lensBlurDepth.picking || editor.lensBlurDepth.visualize
    }

    /// Every one of them put down: the Masks panel opens.
    func close() {
        crop.close()
        heal.close()
        redEye.close()
        editor?.lensBlurBrush.close()
        editor?.dodgeBurnBrush.close()
        editor?.lensBlurDepth.close()
    }

    /// One of them opened: the Develop panels come back in the Masks panel's place, open or shut.
    func closeMasks() {
        guard let editor, editor.showingMasks else { return }
        editor.maskTool.putAway()
        editor.dockView = .develop
    }
}
