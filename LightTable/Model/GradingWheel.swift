//
//  GradingWheel.swift
//  LightTable
//
//  Colour Grading wheels (the user's Darkroom cue "love-these"): pure maths for the round hue and saturation wheel and
//  its thin luminance arc. Display only: the layout table and the control ids are unchanged.
//  Hue runs clockwise on screen from 3 o'clock (the way AngularGradient does), saturation is the distance from the
//  centre, and the luminance arc spans 100 degrees on the wheel's right, top = lightest.
//

import Foundation

enum GradingWheel {
    static let zones = ["global", "highlights", "midtones", "shadows"]
    static let hueRange: ClosedRange<Double> = 0...360
    static let satRange: ClosedRange<Double> = 0...100
    static let lumRange: ClosedRange<Double> = -100...100
    static let arcSpanDegrees = 100.0

    static func controlIDs(for zone: String) -> [String] {
        ["hue", "sat", "lum"].map { "grading.\(zone).\($0)" }
    }

    /// Every id the wheels replace; the panel's remaining sliders are shown as normal rows.
    static var wheelIDs: Set<String> { Set(zones.flatMap(controlIDs(for:))) }

    static func hasEdits(_ zone: String, isDefault: (String) -> Bool) -> Bool {
        controlIDs(for: zone).contains { !isDefault($0) }
    }

    static func title(_ zone: String) -> String { zone.prefix(1).uppercased() + zone.dropFirst() }

    /// Offset of the puck from the wheel's centre.
    static func point(hue: Double, sat: Double, radius: Double) -> (x: Double, y: Double) {
        let distance = radius * clamp(sat, satRange) / satRange.upperBound
        let angle = clamp(hue, hueRange) * .pi / 180
        return (distance * cos(angle), distance * sin(angle))
    }

    /// Hue and saturation for a drag at an offset from the centre; the centre keeps the hue it had, and outside the disc clamps to the rim.
    static func hueSat(dx: Double, dy: Double, radius: Double, currentHue: Double) -> (hue: Double, sat: Double) {
        let distance = (dx * dx + dy * dy).squareRoot()
        guard radius > 0, distance > 0.0001 else { return (clamp(currentHue, hueRange), 0) }
        var degrees = atan2(dy, dx) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        let sat = min(distance / radius, 1) * satRange.upperBound
        return (degrees, sat)
    }

    /// Angle in degrees on screen (clockwise from 3 o'clock, so the lightest end is negative, at the top).
    static func arcAngle(forLum lum: Double) -> Double {
        let fraction = (clamp(lum, lumRange) - lumRange.lowerBound) / (lumRange.upperBound - lumRange.lowerBound)
        return arcSpanDegrees / 2 - fraction * arcSpanDegrees
    }

    static func lum(forArcAngle degrees: Double) -> Double {
        let fraction = (arcSpanDegrees / 2 - clamp(degrees, -arcSpanDegrees / 2 ... arcSpanDegrees / 2)) / arcSpanDegrees
        return lumRange.lowerBound + fraction * (lumRange.upperBound - lumRange.lowerBound)
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
