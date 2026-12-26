//
//  GridSize.swift
//  LightTable
//
//  The photo size in a photoshoot's camera-roll grid: one free slider, one value for the whole app, kept under
//  `GridSize.key` in preferences.json's `ui` map since SET1 (UISettings; in UserDefaults before). The value is the grid's tile minimum in points. The default is today's grid, so nothing changes until he moves it. Up to `pointsLimit` (360 pt, what
//  the 720 px tile decode holds sharp on a retina screen) the value is the tile minimum, exactly as before. Above it the
//  slider runs on to `largest`: 400 is three photos per row and 440 two, whatever the window's width (`tile(_:gridWidth:)`
//  works the tile out from the grid's measured width, easing between the stops). Those tiles are decoded at the
//  previews' own 1600 px (`pixelSize(forTile:)`), so they stay sharp without making any preview bigger. An older build
//  clamps a stored value above 360 back to 360.
//

import Foundation

enum GridSize {
    /// Today's tile minimum, and the slider's lowest value.
    static let key = "photoGridSize"
    static let standard: Double = 170
    static let pointsLimit: Double = 360
    static let threeAcross: Double = 400
    static let largest: Double = 440
    static let gap: CGFloat = 16
    static let range: ClosedRange<Double> = standard...largest

    /// A stored or dragged value, kept in range; anything that isn't a number is the standard size.
    static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : standard
    }

    /// The remembered value (SET1: in preferences.json's `ui` map); missing or not a number is the standard size.
    static func stored(in store: PreferencesStore = .shared) -> Double {
        UISettings.double(key, in: store).map(clamped) ?? standard
    }

    /// The adaptive grid's smallest tile.
    static func minimum(_ value: Double) -> CGFloat { CGFloat(clamped(value)) }

    /// The adaptive grid's largest tile: today's 110 pt of room above the minimum, never above 360 pt, never below the minimum.
    static func maximum(_ value: Double) -> CGFloat {
        let size = clamped(value)
        return CGFloat(max(min(size + 110, pointsLimit), size))
    }

    /// One tile width that makes exactly `count` columns in a grid `width` wide, never narrower than the 360 pt step.
    static func columnWidth(_ count: Int, gridWidth width: CGFloat) -> CGFloat {
        max(CGFloat(pointsLimit), ((width - gap * CGFloat(count - 1)) / CGFloat(count)).rounded(.down) - 1)
    }

    /// The adaptive grid's smallest and largest tile for the slider value in a grid `gridWidth` wide (0 until measured).
    static func tile(_ value: Double, gridWidth width: CGFloat) -> (min: CGFloat, max: CGFloat) {
        let size = clamped(value)
        guard size > pointsLimit else { return (minimum(size), maximum(size)) }
        guard width > 0 else { return (CGFloat(pointsLimit), CGFloat(pointsLimit)) }
        let three = columnWidth(3, gridWidth: width)
        let two = max(columnWidth(2, gridWidth: width), three)
        let wide: CGFloat
        if size <= threeAcross {
            wide = CGFloat(pointsLimit) + (three - CGFloat(pointsLimit)) * CGFloat((size - pointsLimit) / (threeAcross - pointsLimit))
        } else {
            wide = three + (two - three) * CGFloat((size - threeAcross) / (largest - threeAcross))
        }
        return (wide, wide)
    }

    /// The decode a tile of this width needs: retina pixels, so 720 up to 360 pt and the previews' 1600 above.
    static func pixelSize(forTile points: CGFloat) -> Int {
        Int(points.rounded(.up)) * 2 <= Thumbnails.pixelSize ? Thumbnails.pixelSize : Thumbnails.largePixelSize
    }
}
