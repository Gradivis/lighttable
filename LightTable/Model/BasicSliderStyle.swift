//
//  BasicSliderStyle.swift
//  LightTable
//
//  Lightroom-style restyle of the Basic panel: which rows get which track, which show a centre mark,
//  the tick scale, and where faint rules and centred titles go. Pure decisions; the drawing is in BasicTrackSlider.
//

import Foundation

/// Which Basic rows are drawn in the Lightroom style, and how.
enum BasicSliderStyle {
    /// What the track behind a slider shows: neutral grey, or a colour only where it carries meaning.
    enum Track: Equatable {
        case neutral, temperature, tint
        /// Vibrance and Saturation: low saturation (grey, left) to full saturation (right), not a colour gradient.
        case greyToColour
        /// Colour Mixer and Color Grading: the hue spectrum, tinted around a mixer colour ("" for the full rainbow).
        case hue(String)
        /// Grey to the mixer colour ("" for grading's mid colour).
        case saturation(String)
        /// Dark to light of the mixer colour ("" for grading's black to white).
        case luminance(String)
        /// Lens Corrections: red to cyan, blue to yellow, and grey to purple or green for the defringe amounts.
        case aberrationRed, aberrationBlue, defringePurple, defringeGreen
        /// Sharpening Amount: a row of vertical hairlines, soft and faint on the left, crisp and bright on the right.
        case blurToSharp
    }

    static let sharpnessLineCount = 28

    /// One hairline of the blur-to-sharp track at `fraction` (0 left, 1 right): blur radius in points and opacity.
    static func sharpnessLine(at fraction: Double) -> (blur: Double, opacity: Double) {
        let f = min(max(fraction, 0), 1)
        return (blur: (1 - f) * 1.8, opacity: 0.25 + 0.6 * f)
    }

    /// Panels whose group titles centre and whose groups are split by faint rules.
    static let restyledPanels: Set<String> = ["basic", "colorMixer", "colorGrading", "detail", "lensCorrections"]

    /// Hue angle in degrees of each Colour Mixer colour, nil for anything else.
    static func hueDegrees(colour: String) -> Double? {
        ["red": 0, "orange": 30, "yellow": 60, "green": 120, "aqua": 180, "blue": 240, "purple": 270, "magenta": 300][colour]
    }

    private static func isColourControl(_ id: String) -> Bool {
        id.hasPrefix("mixer.") || id.hasPrefix("grading.") || id.hasPrefix("bw.") || id.hasPrefix("detail.") || id.hasPrefix("optics.")
            || id.hasPrefix(MaskSliders.prefix)
    }

    /// Every row restyled: Tone, White Balance and Presence, all of them centred on a neutral position.
    static let restyled: Set<String> = [
        "wb.temp", "wb.tint",
        "light.exposure", "light.contrast", "light.highlights", "light.shadows", "light.whites", "light.blacks",
        "effects.texture", "effects.clarity", "effects.dehaze", "color.vibrance", "color.saturation",
    ]

    /// THUMB1 (from a mock-up): the handle is the SF Symbol `timeline.selection` (U+1008C2 in SF Pro:
    /// a rounded frame with two bars, a small arrow pointing in from each side) at 17 pt, white at `thumbOpacity` (brighter
    /// when the control is changed), with a soft shadow; the RGB glitch edge (GlitchHighlight) shows on it only while dragging.
    static let thumbSymbol = "timeline.selection"
    static let thumbSize: CGFloat = 17
    /// The symbol is 33 x 18 pt at 17 pt: the track is inset by half the width and the drag highlight's nudge, so the handle
    /// at either end stays inside the row.
    static let thumbInset: CGFloat = 18
    /// The drag area's height: the symbol, its shadow and its highlight inside it, so nothing is cut in a section's last row.
    /// The ticks sit behind its top edge, and ControlSliderRow stays 40 pt (18 pt label row and this).
    static let sliderHeight: CGFloat = 22
    static let thumbOpacity: Double = 0.55
    static let thumbChangedOpacity: Double = 0.82
    static let thumbCorner: CGFloat = 2.5
    static let trackHeight: CGFloat = 2

    static let tickCount = 9

    /// Tick positions along the track, 0 at the left end and 1 at the right.
    static var tickFractions: [Double] { (0..<tickCount).map { Double($0) / Double(tickCount - 1) } }

    static func isRestyled(_ controlID: String) -> Bool { restyled.contains(controlID) || isColourControl(controlID) }

    /// Where a double-click resets a control: on its label and on its track, native slider or not (a native slider reads
    /// its own click count, SliderDoubleClick, rather than having a double-tap watcher over it).
    static func doubleClickResets(controlID: String) -> (label: Bool, track: Bool) { (true, true) }

    /// Shows a faint centre mark: every Basic row, and a colour row whose range spans zero or whose default is mid-range.
    static func isBipolar(_ controlID: String, min: Double, max: Double, defaultValue: Double) -> Bool {
        if restyled.contains(controlID) { return true }
        guard isColourControl(controlID) else { return false }
        if min < 0 && max > 0 { return true }
        return abs(defaultValue - (min + max) / 2) <= (max - min) * 0.1
    }

    static func track(forControl id: String) -> Track {
        switch id {
        case "wb.temp", "mask.temp": return .temperature
        case "wb.tint", "mask.tint": return .tint
        case "color.vibrance", "color.saturation", "mask.saturation": return .greyToColour
        case "mask.hue": return .hue("")
        case "detail.sharpenAmount": return .blurToSharp
        case "optics.caRed": return .aberrationRed
        case "optics.caBlue": return .aberrationBlue
        case "optics.defringePurple": return .defringePurple
        case "optics.defringeGreen": return .defringeGreen
        default: return colourTrack(forControl: id)
        }
    }

    private static func colourTrack(forControl id: String) -> Track {
        let parts = id.split(separator: ".").map(String.init)
        guard parts.count == 3, parts[0] == "mixer" || parts[0] == "grading" else { return .neutral }
        let colour = parts[0] == "mixer" ? parts[1] : ""
        switch parts[2] {
        case "hue": return .hue(colour)
        case "sat": return .saturation(colour)
        case "lum": return .luminance(colour)
        default: return .neutral
        }
    }

    static func centresTitles(panelID: String) -> Bool { restyledPanels.contains(panelID) }

    /// A faint rule above every group but the first.
    static func rulesAboveGroup(panelID: String, index: Int) -> Bool { centresTitles(panelID: panelID) && index > 0 }

    /// A faint rule splitting Tone into its two halves and Presence from Vibrance and Saturation.
    static func rulesAboveRow(_ controlID: String) -> Bool { controlID == "light.highlights" || controlID == "color.vibrance" }
}
