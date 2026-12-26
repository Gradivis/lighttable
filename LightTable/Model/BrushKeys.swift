//
//  BrushKeys.swift
//  LightTable
//
//  HEAL-UX-b: the bracket keys every brush shares (heal and the Lens Blur brushes), as in Lightroom and Photoshop:
//  [ and ] make the brush smaller and larger, Shift-[ and Shift-] (typed as { and }) make its edge harder and softer.
//

import Foundation

/// HEAL-SIZE, LB-SIZE: every brush's Size slider (heal and the Lens Blur brushes) moves the size by equal ratios, so a
/// point of track is the same visible step at every size, and shows the size beside it.
enum BrushSize {
    static let scale = SliderScale.logarithmic

    /// The size as shown beside its slider: the radius as a percentage of the long edge, finer when small.
    static func text(_ size: Double) -> String {
        let percent = size * 100
        let decimals = percent < 1 ? 2 : percent < 10 ? 1 : 0
        return String(format: "%.\(decimals)f%%", percent)
    }
}

enum BrushKey: Equatable {
    case smaller, larger, harder, softer

    /// The key typed (its characters, so Shift-[ arrives as "{"); nil for any other key.
    static func of(_ characters: String) -> BrushKey? {
        switch characters {
        case "[": .smaller
        case "]": .larger
        case "{": .harder
        case "}": .softer
        default: nil
        }
    }

    /// One press of a size key: 15% of the size, so a press is the same visible step at every size.
    static let sizeFactor = 1.15
    /// One press of a feather key, in the feather's 0...100.
    static let featherStep = 10.0

    /// The size after this key, held to `range`; unchanged for a feather key.
    func size(_ value: Double, in range: ClosedRange<Double>) -> Double {
        switch self {
        case .smaller: min(max(value / Self.sizeFactor, range.lowerBound), range.upperBound)
        case .larger: min(max(value * Self.sizeFactor, range.lowerBound), range.upperBound)
        case .harder, .softer: value
        }
    }

    /// The feather after this key, held to 0...100; unchanged for a size key.
    func feather(_ value: Double) -> Double {
        switch self {
        case .harder: max(value - Self.featherStep, 0)
        case .softer: min(value + Self.featherStep, 100)
        case .smaller, .larger: value
        }
    }
}
