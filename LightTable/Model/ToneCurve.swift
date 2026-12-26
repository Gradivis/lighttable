//
//  ToneCurve.swift
//  LightTable
//
//  The Tone Curve editor's point curves (the user's Darkroom cue "love-this"): pure maths and JSON for one channel's nodes.
//  These curves are not catalogue controls. They live in the settings document as `curve.master|red|green|blue`, each a
//  list of `{"x","y"}` in 0..1, and the engine's `develop.curve` command sets one (sorted and clamped, one undo step).
//  Empty, or just (0,0) and (1,1), is the identity.
//

import Foundation

struct ToneCurve: Equatable, Sendable {
    struct Node: Equatable, Sendable {
        var x: Double
        var y: Double
    }

    /// The editor's channel tabs. `engineName` is the `develop.curve` channel and the document key.
    enum Channel: String, CaseIterable, Sendable {
        case rgb, red, green, blue

        var engineName: String { self == .rgb ? "master" : rawValue }
        var title: String { self == .rgb ? "RGB" : String(rawValue.prefix(1)).uppercased() }
    }

    static let maxNodes = 16
    /// The least gap in x between neighbouring nodes, so two never stack.
    static let minGap = 0.02
    static let identityNodes = [Node(x: 0, y: 0), Node(x: 1, y: 1)]

    private(set) var nodes: [Node]

    /// Sorted by x, clamped to 0..1; fewer than two nodes means the identity's two ends.
    init(_ nodes: [Node] = ToneCurve.identityNodes) {
        let clamped = nodes.map { Node(x: min(max($0.x, 0), 1), y: min(max($0.y, 0), 1)) }.sorted { $0.x < $1.x }
        self.nodes = clamped.count < 2 ? ToneCurve.identityNodes : clamped
    }

    var isIdentity: Bool {
        nodes.count == 2 && nodes[0] == Node(x: 0, y: 0) && nodes[1] == Node(x: 1, y: 1)
    }

    private func isEnd(_ index: Int) -> Bool { index == 0 || index == nodes.count - 1 }

    // MARK: Editing

    /// Adds a node at `x` on the curve (or at `y` when given). Nil when full or too close to a neighbour.
    func adding(x: Double, y: Double? = nil) -> (curve: ToneCurve, index: Int)? {
        guard nodes.count < Self.maxNodes else { return nil }
        let x = min(max(x, 0), 1)
        guard !nodes.contains(where: { abs($0.x - x) < Self.minGap }) else { return nil }
        var next = nodes
        let index = next.firstIndex { $0.x > x } ?? next.count
        next.insert(Node(x: x, y: min(max(y ?? value(at: x), 0), 1)), at: index)
        return (ToneCurve(next), index)
    }

    /// Moves a node. The two ends keep their x; the others stay a `minGap` clear of their neighbours.
    func moving(_ index: Int, toX x: Double, y: Double) -> ToneCurve {
        guard nodes.indices.contains(index) else { return self }
        var next = nodes
        let lower = index == 0 ? 0 : next[index - 1].x + Self.minGap
        let upper = index == next.count - 1 ? 1 : next[index + 1].x - Self.minGap
        next[index].x = isEnd(index) ? next[index].x : min(max(x, lower), max(lower, upper))
        next[index].y = min(max(y, 0), 1)
        return ToneCurve(next)
    }

    /// Removes a node; the two ends stay.
    func removing(_ index: Int) -> ToneCurve {
        guard nodes.indices.contains(index), !isEnd(index) else { return self }
        var next = nodes
        next.remove(at: index)
        return ToneCurve(next)
    }

    /// The nearest node to (x, y) within `tolerance` (the plot's 0..1 units), else nil.
    func nodeIndex(near x: Double, _ y: Double, tolerance: Double) -> Int? {
        let scored = nodes.enumerated().map { ($0.offset, hypot($0.element.x - x, $0.element.y - y)) }
        return scored.filter { $0.1 <= tolerance }.min { $0.1 < $1.1 }?.0
    }

    // MARK: Shape

    /// The curve's y at x: a monotone cubic through the nodes (no overshoot between them), flat past the ends.
    func value(at x: Double) -> Double {
        guard let first = nodes.first, let last = nodes.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let slopes = tangents
        guard let i = nodes.indices.dropLast().first(where: { nodes[$0 + 1].x >= x }) else { return last.y }
        let (a, b) = (nodes[i], nodes[i + 1])
        let h = b.x - a.x
        let t = (x - a.x) / h
        let t2 = t * t, t3 = t2 * t
        let value = (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * h * slopes[i]
            + (-2 * t3 + 3 * t2) * b.y + (t3 - t2) * h * slopes[i + 1]
        return min(max(value, 0), 1)
    }

    /// Fritsch-Carlson tangents: zero where the data turns, never steeper than three times a neighbouring chord.
    private var tangents: [Double] {
        let n = nodes.count
        let chords = (0..<n - 1).map { (nodes[$0 + 1].y - nodes[$0].y) / (nodes[$0 + 1].x - nodes[$0].x) }
        var m = (0..<n).map { i -> Double in
            if i == 0 { return chords[0] }
            if i == n - 1 { return chords[n - 2] }
            return chords[i - 1] * chords[i] <= 0 ? 0 : (chords[i - 1] + chords[i]) / 2
        }
        for i in 0..<n - 1 {
            if chords[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let (a, b) = (m[i] / chords[i], m[i + 1] / chords[i])
            let size = (a * a + b * b).squareRoot()
            if size > 3 { m[i] = 3 * a / size * chords[i]; m[i + 1] = 3 * b / size * chords[i] }
        }
        return m
    }

    /// Points along the curve for drawing, `steps` + 1 of them across 0..1.
    func samples(steps: Int = 64) -> [Node] {
        (0...steps).map { i in
            let x = Double(i) / Double(steps)
            return Node(x: x, y: value(at: x))
        }
    }

    // MARK: Engine JSON

    /// The `develop.curve` parameters for this channel: `{"channel":"master","points":[[x,y],...]}`.
    func commandParams(_ channel: Channel) -> String {
        let pairs = nodes.map { "[\(Self.number($0.x)),\(Self.number($0.y))]" }.joined(separator: ",")
        return #"{"channel":"\#(channel.engineName)","points":[\#(pairs)]}"#
    }

    /// The `curve.reset` parameters that clear every point curve and leave the eight parametric sliders alone.
    static let resetPointCurvesParams = #"{"channel":"point"}"#

    private static func number(_ value: Double) -> String { String(format: "%.5f", value) }

    /// A channel's curve from a settings document; the identity when it is missing, empty or unreadable.
    static func parse(document: String?, channel: Channel) -> ToneCurve {
        guard let document,
              let object = (try? JSONSerialization.jsonObject(with: Data(document.utf8))) as? [String: Any],
              let curve = object["curve"] as? [String: Any],
              let list = curve[channel.engineName] as? [[String: Any]] else { return ToneCurve() }
        let nodes = list.compactMap { entry -> Node? in
            guard let x = (entry["x"] as? NSNumber)?.doubleValue, let y = (entry["y"] as? NSNumber)?.doubleValue else { return nil }
            return Node(x: x, y: y)
        }
        return ToneCurve(nodes)
    }

    /// Whether any channel's point curve is off the identity (the panel's Reset has something to clear).
    static func hasEdits(_ document: String?) -> Bool {
        Channel.allCases.contains { !parse(document: document, channel: $0).isIdentity }
    }
}
