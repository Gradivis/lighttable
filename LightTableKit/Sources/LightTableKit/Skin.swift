//
//  Skin.swift
//  LightTableKit
//
//  SK1 (theme sprint T1): the look as data. A `Skin` is a plain value of named tokens: colour roles (light and dark),
//  a type scale, spacing, radii, shadows, the glitch edge's numbers and motion. No AppKit, UIKit or SwiftUI, so the Mac
//  app reads it today and LightTable Mobile can later. `Skin.standard` is today's Mac look, token for token; the Mac's
//  `SkinPinTests` hold every value to the constant it replaced.
//

import Foundation

/// An sRGB colour, each channel 0 ... 1. A grey (all three equal) is drawn as a white level, as the greys always were.
public struct SkinColour: Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(white: Double) { self.init(red: white, green: white, blue: white) }

    /// `#RRGGBB`, else nil.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// A number 0 ... 1 (a grey), `#RRGGBB`, or `[red, green, blue]` of numbers 0 ... 1.
    public init?(json: Any?) {
        if let text = json as? String {
            self.init(hex: text)
        } else if let list = json as? [Any] {
            let channels = list.compactMap(SkinJSON.number).filter { (0...1).contains($0) }
            guard list.count == 3, channels.count == 3 else { return nil }
            self.init(red: channels[0], green: channels[1], blue: channels[2])
        } else if let value = SkinJSON.number(json), (0...1).contains(value) {
            self.init(white: value)
        } else {
            return nil
        }
    }

    public var isGrey: Bool { red == green && green == blue }

    public var hex: String {
        func byte(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// A grey as its number, any other colour as `#RRGGBB` when that is exact, else `[red, green, blue]`.
    public var json: Any {
        if isGrey { return red }
        return SkinColour(hex: hex) == self ? hex : [red, green, blue]
    }

    public func map(_ transform: (Double) -> Double) -> SkinColour {
        SkinColour(red: transform(red), green: transform(green), blue: transform(blue))
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1 ... 21.
    public func contrast(with other: SkinColour) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public static let black = SkinColour(white: 0)
    public static let white = SkinColour(white: 1)
}

/// A colour for light mode and one for dark mode.
public struct SkinColourPair: Equatable, Hashable, Sendable {
    public var light: SkinColour
    public var dark: SkinColour

    public init(light: SkinColour, dark: SkinColour) {
        self.light = light
        self.dark = dark
    }

    /// The same colour in both modes.
    public init(_ both: SkinColour) { self.init(light: both, dark: both) }

    public static func grey(light: Double, dark: Double) -> SkinColourPair {
        SkinColourPair(light: SkinColour(white: light), dark: SkinColour(white: dark))
    }

    /// One colour for both modes, or `{"light": …, "dark": …}` with both sides readable.
    public init?(json: Any?) {
        if let object = json as? [String: Any] {
            guard let light = SkinColour(json: object["light"]), let dark = SkinColour(json: object["dark"]) else { return nil }
            self.init(light: light, dark: dark)
        } else if let both = SkinColour(json: json) {
            self.init(both)
        } else {
            return nil
        }
    }

    public var json: Any { light == dark ? light.json : ["light": light.json, "dark": dark.json] }
}

public enum SkinFontWeight: String, CaseIterable, Sendable {
    case ultraLight, thin, light, regular, medium, semibold, bold, heavy, black
}

/// A system font at a size and weight (skins name no font files: system fonts only in v1).
public struct SkinFont: Equatable, Hashable, Sendable {
    public static let sizeRange: ClosedRange<Double> = 8...48

    public var size: Double
    public var weight: SkinFontWeight

    public init(size: Double, weight: SkinFontWeight = .regular) {
        self.size = size
        self.weight = weight
    }

    /// `{"size": 13, "weight": "medium"}`; the weight may be left out (regular).
    public init?(json: Any?) {
        guard let object = json as? [String: Any], let size = SkinJSON.number(object["size"]), Self.sizeRange.contains(size) else { return nil }
        var weight = SkinFontWeight.regular
        if let name = object["weight"] {
            guard let named = (name as? String).flatMap(SkinFontWeight.init(rawValue:)) else { return nil }
            weight = named
        }
        self.init(size: size, weight: weight)
    }

    public var json: [String: Any] { ["size": size, "weight": weight.rawValue] }
}

public enum SkinAppearance: String, Sendable {
    case light, dark
}

/// A foreground the app draws on a skin's background that reads poorly (WCAG contrast below `minimum`).
public struct SkinContrastWarning: Equatable, Sendable {
    public var mode: SkinAppearance
    public var foreground: String
    public var background: String
    public var ratio: Double
    public var minimum: Double

    public var message: String {
        String(format: "%@ on %@ (%@): %.1f to 1, under %.1f", foreground, background, mode.rawValue, ratio, minimum)
    }
}

public struct Skin: Equatable, Sendable {
    /// The file's top-level token groups.
    public enum Group: String, CaseIterable, Sendable {
        case colours, type, spacing, radii, shadows, lines, glitch, motion
    }

    /// Every number in the look. `standard` is today's value; a file's value outside `range` is not used.
    public enum Metric: String, CaseIterable, Sendable {
        // radii
        case corner, tileCorner, chipCorner, avatarCornerFraction
        // shadows
        case hoverShadowRadius, restShadowRadius
        // lines
        case hairlineOpacity, barHairlineOpacity, panelOpacity, dividerOpacity, dividerWidth, insertionLineHeight
        case scrollerOpacity, subheadingOpacity, groupHeadingOpacity, resetOpacity
        // spacing
        case cardPadding, controlHeight, pageInset, sectionGap, pageMaxWidth, pageTop, barGap
        case tilePictureRatio, tilePictureInset, tileNameRow, cardColumnMin, cardColumnMax, cardColumnSpacing
        case groupHeadingHeight, sectionHeaderHeight, sectionSpacing, dividerSpaceAbove, dividerSpaceBelow, rowRuleSpace, scrollerGutter
        // type
        case panelTitleSize, sectionTitleSize, subheadingSize, groupHeadingSize, resetSize, expandedSectionTitleSize
        // glitch
        case glitchOffsetFraction, ghostOpacity, glassEdgeLineWidth, glassEdgeNudge
        // motion
        case duration, drift, quickDuration

        public var group: Group {
            switch self {
            case .corner, .tileCorner, .chipCorner, .avatarCornerFraction: .radii
            case .hoverShadowRadius, .restShadowRadius: .shadows
            case .hairlineOpacity, .barHairlineOpacity, .panelOpacity, .dividerOpacity, .dividerWidth, .insertionLineHeight,
                 .scrollerOpacity, .subheadingOpacity, .groupHeadingOpacity, .resetOpacity: .lines
            case .panelTitleSize, .sectionTitleSize, .subheadingSize, .groupHeadingSize, .resetSize, .expandedSectionTitleSize: .type
            case .glitchOffsetFraction, .ghostOpacity, .glassEdgeLineWidth, .glassEdgeNudge: .glitch
            case .duration, .drift, .quickDuration: .motion
            default: .spacing
            }
        }

        public var standard: Double {
            switch self {
            case .corner: 5
            case .tileCorner: 4
            case .chipCorner: 3
            case .avatarCornerFraction: 0.14
            case .hoverShadowRadius: 5
            case .restShadowRadius: 2
            case .hairlineOpacity: 0.12
            case .barHairlineOpacity: 0.08
            case .panelOpacity: 0.72
            case .dividerOpacity: 0.225
            case .dividerWidth: 1
            case .insertionLineHeight: 2
            case .scrollerOpacity: 0.45
            case .subheadingOpacity: 0.5
            case .groupHeadingOpacity: 0.75
            case .resetOpacity: 0.55
            case .cardPadding: 14
            case .controlHeight: 28
            case .pageInset: 44
            case .sectionGap: 40
            case .pageMaxWidth: 1400
            case .pageTop: 48
            case .barGap: 26
            case .tilePictureRatio: 1.1
            case .tilePictureInset: 12
            case .tileNameRow: 26
            case .cardColumnMin: 240
            case .cardColumnMax: 340
            case .cardColumnSpacing: 28
            case .groupHeadingHeight: 20
            case .sectionHeaderHeight: 20
            case .sectionSpacing: 8
            case .dividerSpaceAbove: 15
            case .dividerSpaceBelow: 9
            case .rowRuleSpace: 5
            case .scrollerGutter: 6
            case .panelTitleSize: 12
            case .sectionTitleSize: 12
            case .subheadingSize: 11
            case .groupHeadingSize: 13
            case .resetSize: 11
            case .expandedSectionTitleSize: 14
            case .glitchOffsetFraction: 0.08
            case .ghostOpacity: 0.6
            case .glassEdgeLineWidth: 0.75
            case .glassEdgeNudge: 1
            case .duration: 0.22
            case .drift: 12
            case .quickDuration: 0.16
            }
        }

        /// What a skin may set: wide enough for a very different look, narrow enough that nothing breaks.
        public var range: ClosedRange<Double> {
            switch self {
            case .corner, .tileCorner, .chipCorner: 0...24
            case .avatarCornerFraction: 0...0.5
            case .hoverShadowRadius, .restShadowRadius: 0...20
            case .hairlineOpacity, .barHairlineOpacity, .panelOpacity, .dividerOpacity, .scrollerOpacity, .ghostOpacity: 0...1
            case .subheadingOpacity, .groupHeadingOpacity, .resetOpacity: 0.2...1
            case .dividerWidth, .glassEdgeLineWidth, .glassEdgeNudge: 0...4
            case .insertionLineHeight: 0.5...6
            case .cardPadding, .tilePictureInset, .cardColumnSpacing: 0...80
            case .controlHeight: 18...48
            case .pageInset, .sectionGap, .pageTop: 0...160
            case .pageMaxWidth: 600...4000
            case .barGap: 0...80
            case .tilePictureRatio: 0.5...2
            case .tileNameRow, .groupHeadingHeight, .sectionHeaderHeight: 12...48
            case .cardColumnMin, .cardColumnMax: 120...800
            case .sectionSpacing, .dividerSpaceAbove, .dividerSpaceBelow, .rowRuleSpace, .scrollerGutter: 0...40
            case .panelTitleSize, .sectionTitleSize, .subheadingSize, .groupHeadingSize, .resetSize, .expandedSectionTitleSize: SkinFont.sizeRange
            case .glitchOffsetFraction: 0...0.3
            case .duration, .quickDuration: 0...1
            case .drift: 0...60
            }
        }
    }

    /// Every colour the chrome draws. `isAdaptive` roles change with light and dark mode; the others are drawn on the
    /// loupe's and edit panel's dark chrome in both modes and use their dark value.
    public enum ColourRole: String, CaseIterable, Sendable {
        case well, card, bar, sidebar, tile, tileHover, raised, pressed
        case loupe, loupeBar, editPanel, panelShade, wheel
        case warning, glitchMagenta, glitchCyan

        public var isAdaptive: Bool {
            switch self {
            case .well, .card, .bar, .sidebar, .tile, .tileHover, .raised, .pressed: true
            default: false
            }
        }

        public var standard: SkinColourPair {
            switch self {
            case .well: .grey(light: 0.965, dark: 0.105)
            case .card: .grey(light: 1, dark: 0.15)
            case .bar, .sidebar: .grey(light: 0.985, dark: 0.125)
            case .tile: .grey(light: 0.995, dark: 0.145)
            case .tileHover: .grey(light: 0.93, dark: 0.18)
            case .raised: .grey(light: 0.915, dark: 0.2)
            case .pressed: .grey(light: 0.86, dark: 0.25)
            case .loupe: SkinColourPair(SkinColour(white: 0.055))
            case .loupeBar, .panelShade: SkinColourPair(.black)
            case .editPanel: SkinColourPair(SkinColour(white: 0.1))
            case .wheel: SkinColourPair(SkinColour(white: 0.2))
            case .warning: SkinColourPair(.white)
            case .glitchMagenta: SkinColourPair(SkinColour(red: 1, green: 0.165, blue: 0.427))
            case .glitchCyan: SkinColourPair(SkinColour(red: 0.02, green: 0.851, blue: 0.91))
            }
        }
    }

    /// Colours the standard skin leaves to the platform (the asset catalogue's accent, the system's red and indigo).
    /// A skin may set them; nil keeps the platform's own.
    public enum Tint: String, CaseIterable, Sendable {
        case accent, reject, edited
    }

    public enum TextStyle: String, CaseIterable, Sendable {
        case pageTitle, sheetTitle, headline, body, caption, small

        public var standard: SkinFont {
            switch self {
            case .pageTitle: SkinFont(size: 24, weight: .semibold)
            case .sheetTitle: SkinFont(size: 17, weight: .semibold)
            case .headline: SkinFont(size: 14, weight: .semibold)
            case .body: SkinFont(size: 13)
            case .caption: SkinFont(size: 12)
            case .small: SkinFont(size: 11)
            }
        }
    }

    private var metrics: [Metric: Double] = [:]
    private var colours: [ColourRole: SkinColourPair] = [:]
    private var tints: [Tint: SkinColourPair] = [:]
    private var fonts: [TextStyle: SkinFont] = [:]

    public init() {}

    /// Today's Mac look.
    public static let standard = Skin()

    public subscript(metric: Metric) -> Double {
        get { metrics[metric] ?? metric.standard }
        set { metrics[metric] = newValue == metric.standard ? nil : newValue }
    }

    public subscript(role: ColourRole) -> SkinColourPair {
        get { colours[role] ?? role.standard }
        set { colours[role] = newValue == role.standard ? nil : newValue }
    }

    public subscript(tint: Tint) -> SkinColourPair? {
        get { tints[tint] }
        set { tints[tint] = newValue }
    }

    public subscript(style: TextStyle) -> SkinFont {
        get { fonts[style] ?? style.standard }
        set { fonts[style] = newValue == style.standard ? nil : newValue }
    }

    // MARK: Contrast

    /// Text the app draws (black in light mode, white in dark, white on the dark chrome and on the accent) against each
    /// background this skin sets, below WCAG's 4.5 to 1 for text, 3 to 1 for a button label on the accent.
    public func contrastWarnings() -> [SkinContrastWarning] {
        var out: [SkinContrastWarning] = []
        func check(_ fg: SkinColour, _ fgName: String, on bg: SkinColour, _ bgName: String, _ mode: SkinAppearance, minimum: Double) {
            let ratio = fg.contrast(with: bg)
            if ratio < minimum { out.append(SkinContrastWarning(mode: mode, foreground: fgName, background: bgName, ratio: ratio, minimum: minimum)) }
        }
        for role in ColourRole.allCases where role.isAdaptive && role != .pressed {
            check(.black, "text", on: self[role].light, role.rawValue, .light, minimum: 4.5)
            check(.white, "text", on: self[role].dark, role.rawValue, .dark, minimum: 4.5)
        }
        for role in [ColourRole.loupe, .editPanel] {
            check(.white, "text", on: self[role].dark, role.rawValue, .dark, minimum: 4.5)
        }
        if let accent = self[.accent] {
            check(.white, "button label", on: accent.light, Tint.accent.rawValue, .light, minimum: 3)
            check(.white, "button label", on: accent.dark, Tint.accent.rawValue, .dark, minimum: 3)
        }
        return out
    }
}

/// Reading JSON values the way preferences.json is read: a wrong type is no value.
enum SkinJSON {
    /// A finite number that is not a boolean.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}
