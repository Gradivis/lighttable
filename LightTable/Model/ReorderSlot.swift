//
//  ReorderSlot.swift
//  LightTable
//
//  S5: where a live-reordered row lands, and where the insertion line is drawn, for every reorderable list (the edit
//  panel's sections, items and favourites, and the left photo panel). Pure, so tests can see it.
//

import CoreGraphics

enum ReorderSlot {
    enum Edge: Equatable { case top, bottom }

    /// Height used for a row not measured yet. A zero there made every row collapse onto one edge, so a drag could only
    /// reach the first or the last place (Effects would only go first or last).
    static let unmeasuredHeight: CGFloat = 24

    /// How far below a row's top the pointer is taken to be: the row's centre, held to its heading for a tall
    /// (expanded) section, so the grip and the decision stay together.
    static let grabDepth: CGFloat = 14

    /// The rows' heights with unmeasured (zero) ones given the mean of the measured ones.
    static func filled(_ heights: [CGFloat]) -> [CGFloat] {
        let known = heights.filter { $0 > 0 }
        let stand = known.isEmpty ? unmeasuredHeight : known.reduce(0, +) / CGFloat(known.count)
        return heights.map { $0 > 0 ? $0 : stand }
    }

    /// The row `from` has been dragged `offset` points: the index it now belongs at, the row its grab point is over.
    static func target(forOffset offset: CGFloat, rowHeights: [CGFloat], from: Int) -> Int {
        guard rowHeights.indices.contains(from) else { return from }
        let heights = filled(rowHeights)
        let probe = heights[..<from].reduce(0, +) + min(heights[from] / 2, grabDepth) + offset
        var edge: CGFloat = 0
        for (index, height) in heights.enumerated() {
            edge += height
            if probe < edge { return index }
        }
        return heights.count - 1
    }

    /// Which edge of row `index` carries the insertion line: the side of the target row the dragged one will sit on.
    static func lineEdge(index: Int, from: Int, target: Int) -> Edge? {
        guard index == target, target != from else { return nil }
        return target > from ? .bottom : .top
    }
}
