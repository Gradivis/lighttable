import Foundation
import LightTableKit

/// The look the person chose: accent colour, the RGB glitch edge, and how light the neutral greys run. A pure value, so
/// the maths is tested without a window. `AppearanceSettings()` is today's look: the catalogue accent, the glitch at the
/// strength of `GlitchStarStyle`, the greys of `Theme` untouched. SK2: the skin is chosen here too, and every slider
/// applies on top of it (the skin gives the base colours, the sliders move them).
struct AppearanceSettings: Codable, Equatable {
    static let intensityRange: ClosedRange<Double> = 0...1.5
    static let lightnessRange: ClosedRange<Double> = -1...1
    /// How far a full slider push moves a grey toward white (lighter) or black (darker). FB1: 0.8 (was 0.6), so the
    /// dark greys reach a light grey (about 0.82) at the top and near black (about 0.02) at the bottom.
    static let lightnessStrength = 0.8
    /// How far a full push scales a rule's opacity (unchanged by FB1).
    static let ruleStrength = 0.6
    static let preferencesKey = "appearance"

    /// `#RRGGBB`, or nil for the built-in accent (the asset catalogue's, light and dark).
    var accentHex: String?
    /// `#RRGGBB` of the warning symbol (an original that can't be reached). Today's look is white.
    var warningHex = AppearanceSettings.defaultWarningHex
    var glitchEnabled = true
    /// 1 is today's strength; 0 switches the ghost edge off; above 1 is stronger.
    var glitchIntensity = 1.0
    /// The ghost edge on the filled accent buttons too, not only on selected controls.
    var glitchyButtons = false
    /// Window background, top bar and set bar: darker below 0, lighter above.
    var backgroundLightness = 0.0
    /// Cards, tiles, raised and pressed greys: darker below 0, lighter above.
    var panelLightness = 0.0
    /// FB1: the main left menu and the loupe's left and right sidebars, apart from the other two. At 0 the menu is the
    /// bar's grey (moved by the background) and the loupe sidebars are the glass they were.
    var sidebarLightness = 0.0
    /// UI1: larger, rounder buttons, menus and filters (`ControlDensity`). Off is today's look.
    var roomyControls = false
    /// SK2: the chosen skin's file name in the Skins folder; nil is the built-in standard skin.
    var skinFile: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppearanceSettings()
        let hex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        accentHex = hex.flatMap { Self.rgb(hex: $0) == nil ? nil : $0 }
        let warning = try c.decodeIfPresent(String.self, forKey: .warningHex)
        warningHex = warning.flatMap { Self.rgb(hex: $0) == nil ? nil : $0 } ?? d.warningHex
        glitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .glitchEnabled) ?? d.glitchEnabled
        glitchIntensity = try c.decodeIfPresent(Double.self, forKey: .glitchIntensity) ?? d.glitchIntensity
        glitchyButtons = try c.decodeIfPresent(Bool.self, forKey: .glitchyButtons) ?? d.glitchyButtons
        backgroundLightness = try c.decodeIfPresent(Double.self, forKey: .backgroundLightness) ?? d.backgroundLightness
        panelLightness = try c.decodeIfPresent(Double.self, forKey: .panelLightness) ?? d.panelLightness
        sidebarLightness = try c.decodeIfPresent(Double.self, forKey: .sidebarLightness) ?? d.sidebarLightness
        roomyControls = try c.decodeIfPresent(Bool.self, forKey: .roomyControls) ?? d.roomyControls
        skinFile = (try? c.decodeIfPresent(String.self, forKey: .skinFile)).flatMap { $0 }
        self = clamped()
    }

    func clamped() -> AppearanceSettings {
        var out = self
        out.glitchIntensity = Self.clamp(glitchIntensity, Self.intensityRange)
        out.backgroundLightness = Self.clamp(backgroundLightness, Self.lightnessRange)
        out.panelLightness = Self.clamp(panelLightness, Self.lightnessRange)
        out.sidebarLightness = Self.clamp(sidebarLightness, Self.lightnessRange)
        if let hex = accentHex, Self.rgb(hex: hex) == nil { out.accentHex = nil }
        if Self.rgb(hex: warningHex) == nil { out.warningHex = Self.defaultWarningHex }
        return out
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range == intensityRange ? 1 : 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    // MARK: Greys

    /// A grey (0 black ... 1 white) moved by `lightness` (-1 ... 1): the identity at 0, never outside 0 ... 1, and
    /// monotone in both the grey and the lightness.
    static func adjustedGrey(_ base: Double, lightness: Double) -> Double {
        let l = clamp(lightness, lightnessRange)
        let b = min(max(base, 0), 1)
        let moved = l >= 0 ? b + (1 - b) * l * lightnessStrength : b + b * l * lightnessStrength
        return min(max(moved, 0), 1)
    }

    func background(_ base: Double) -> Double { Self.adjustedGrey(base, lightness: backgroundLightness) }
    func panel(_ base: Double) -> Double { Self.adjustedGrey(base, lightness: panelLightness) }
    /// The main left menu's grey: the background's move first (as the bar had), then the sidebars' own.
    func sidebar(_ base: Double) -> Double { Self.adjustedGrey(background(base), lightness: sidebarLightness) }

    /// A sidebar drawn over glass (the loupe's): a flat grey laid over it, none at 0, solid from a half push either way.
    var sidebarOverlay: (grey: Double, opacity: Double) {
        (Self.adjustedGrey(Self.editPanelGrey, lightness: sidebarLightness), min(abs(sidebarLightness) * 2, 1))
    }

    /// The greys that were literals before the Appearance settings reached them, now the active skin's (SK1; standard
    /// 0.055, 0.1 and 0.2). A skin may make them colours: `Theme` then moves each channel (`background(_:)` below).
    static var loupeGrey: Double { ActiveSkin.current[.loupe].dark.red }
    static var editPanelGrey: Double { ActiveSkin.current[.editPanel].dark.red }
    static var wheelGrey: Double { ActiveSkin.current[.wheel].dark.red }

    /// A skin's colour moved by the same slider as a grey, channel by channel: a grey moves exactly as before.
    func background(_ colour: SkinColour) -> SkinColour { colour.map(background) }
    func panel(_ colour: SkinColour) -> SkinColour { colour.map(panel) }
    func sidebar(_ colour: SkinColour) -> SkinColour { colour.map(sidebar) }

    /// A rule's, divider's or fill's opacity (a white or primary overlay) scaled with the lightness of the surface it
    /// sits on: the identity at 0, stronger on a lighter surface, fainter on a darker one, within 0 ... 1.
    static func ruleOpacity(_ base: Double, lightness: Double) -> Double {
        let l = clamp(lightness, lightnessRange)
        return min(max(base * (1 + l * ruleStrength), 0), 1)
    }

    func backgroundRule(_ base: Double) -> Double { Self.ruleOpacity(base, lightness: backgroundLightness) }
    func panelRule(_ base: Double) -> Double { Self.ruleOpacity(base, lightness: panelLightness) }

    var controlDensity: ControlDensity { ControlDensity(roomy: roomyControls) }

    // MARK: Glitch

    /// What the glitch edge and the stars use: 0 when off, else the intensity.
    var effectiveGlitchIntensity: Double { glitchEnabled ? Self.clamp(glitchIntensity, Self.intensityRange) : 0 }
    var showsGlitch: Bool { effectiveGlitchIntensity > 0 }
    /// The ghost's opacity: `GlitchStarStyle`'s own, scaled, never above 1.
    var ghostOpacity: Double { min(1, GlitchStarStyle.ghostOpacity * effectiveGlitchIntensity) }
    /// A multiplier for the ghost's offset (and an edge's width).
    var ghostScale: Double { effectiveGlitchIntensity }

    // MARK: Accent

    static func rgb(hex: String) -> (r: Double, g: Double, b: Double)? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    static func hex(r: Double, g: Double, b: Double) -> String {
        func byte(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    var accentRGB: (r: Double, g: Double, b: Double)? { accentHex.flatMap { Self.rgb(hex: $0) } }

    static let defaultWarningHex = "#FFFFFF"
    var warningRGB: (r: Double, g: Double, b: Double) { Self.rgb(hex: warningHex) ?? (1, 1, 1) }

    /// The accent drawn: the person's, else the skin's, else nil (the asset catalogue's).
    func accent(on skin: Skin) -> SkinColourPair? {
        accentRGB.map { SkinColourPair(SkinColour(red: $0.r, green: $0.g, blue: $0.b)) } ?? skin[.accent]
    }

    /// The warning drawn: the person's, unless it is the default white, which leaves the skin's.
    func warning(on skin: Skin) -> SkinColour {
        guard warningHex.uppercased() == Self.defaultWarningHex else { return SkinColour(red: warningRGB.r, green: warningRGB.g, blue: warningRGB.b) }
        return skin[.warning].dark
    }

    /// The swatches offered: the built-in accent first (nil hex), then seven others.
    static let accentPresets: [(name: String, hex: String?)] = [
        ("Teal", nil), ("Blue", "#3B82F6"), ("Violet", "#8B5CF6"), ("Magenta", "#D946A8"),
        ("Red", "#EF4444"), ("Orange", "#F97316"), ("Amber", "#EAB308"), ("Green", "#22C55E"),
    ]

    // MARK: Preferences

    static func load(from store: PreferencesStore) -> AppearanceSettings {
        guard let json = store.object(forKey: preferencesKey) as? [String: Any],
              JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json),
              let settings = try? JSONDecoder().decode(AppearanceSettings.self, from: data) else { return AppearanceSettings() }
        return settings
    }

    static func save(_ settings: AppearanceSettings, to store: PreferencesStore) {
        guard let data = try? JSONEncoder().encode(settings),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        store.set(json, forKey: preferencesKey)
    }
}

/// The live holder: views read `settings` (through `Theme`) and so redraw the moment it changes. Saved to
/// preferences.json on every change. SK2: it also loads the chosen skin into `ActiveSkin` (at launch, when the choice
/// changes, and on Reload); a chosen skin that can't be read draws the standard one and stays chosen.
@Observable
final class AppearanceStore: @unchecked Sendable {
    static let shared = AppearanceStore(store: .shared)

    var settings: AppearanceSettings {
        didSet {
            let tidy = settings.clamped()
            if tidy != settings { settings = tidy; return }
            if settings != oldValue { AppearanceSettings.save(settings, to: store) }
            if settings.skinFile != oldValue.skinFile { reloadSkin() }
        }
    }
    @ObservationIgnored private let store: PreferencesStore
    @ObservationIgnored let skins: SkinLibrary
    @ObservationIgnored private let active: ActiveSkin

    init(store: PreferencesStore, skins: SkinLibrary = .app, active: ActiveSkin = .shared) {
        self.store = store
        self.skins = skins
        self.active = active
        settings = AppearanceSettings.load(from: store)
        reloadSkin()
    }

    func reset() { settings = AppearanceSettings() }

    /// Reads the chosen skin's file again (there is no file watcher).
    func reloadSkin() {
        let name = settings.skinFile
        let skin = name.flatMap(skins.load)
        active.skin = skin ?? .standard
        active.fileName = skin == nil ? nil : name
    }
}
