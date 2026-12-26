//
//  Theme.swift
//  LightTable
//
//  The shared looks: true neutral greys (never brown- or blue-tinted), one teal accent from the asset catalogue, the
//  quiet top bar, status chips, stars and flags. Every grey has a light and a dark value.
//  SK1: the tokens (colours, type scale, spacing, motion) are the active skin's (`ActiveSkin`); the standard skin's
//  are the values they were. The components below them still hold literals of their own until T3.
//

import LightTableKit
import SwiftUI

enum Theme {
    /// From the asset catalogue, so it holds even where the system accent would leak through (Color.accentColor).
    /// The person's accent from Appearance (Settings), else the catalogue's.
    /// SK2: else the skin's accent, then the catalogue's.
    static var accent: Color {
        guard let pair = AppearanceStore.shared.settings.accent(on: skin) else { return Color("AccentColor") }
        return colour(pair)
    }
    /// The person's warning colour from Appearance (Settings); the default (white) leaves the skin's, white by default.
    static var warning: Color { sRGB(AppearanceStore.shared.settings.warning(on: skin)) }
    static var skin: Skin { ActiveSkin.current }
    static var corner: CGFloat { ChromeStyle.corner }
    static var tileCorner: CGFloat { ChromeStyle.tileCorner }
    /// The photoshoot grid's slide-frame tile, shared by photo and video tiles: picture box ratio, margin round the picture, name row.
    static var tilePictureRatio: CGFloat { metric(.tilePictureRatio) }
    static var tilePictureInset: CGFloat { metric(.tilePictureInset) }
    static var tileNameRow: CGFloat { metric(.tileNameRow) }
    /// The side margin of every full-width page (Home, Clients, the picker), and the gap between page sections.
    static var pageInset: CGFloat { metric(.pageInset) }
    static var sectionGap: CGFloat { metric(.sectionGap) }
    static var pageMaxWidth: CGFloat { metric(.pageMaxWidth) }
    /// Room between the top bar and the first thing under it: a page title, or a gallery's set bar and forms, so no
    /// header sits tight under the window chrome.
    static var pageTop: CGFloat { metric(.pageTop) }
    static var barGap: CGFloat { metric(.barGap) }
    /// The cover cards' grid, shared by the picker and Home so both line up.
    static var cardColumns: [GridItem] {
        [GridItem(.adaptive(minimum: metric(.cardColumnMin), maximum: max(metric(.cardColumnMin), metric(.cardColumnMax))),
                  spacing: metric(.cardColumnSpacing), alignment: .top)]
    }
    static var quick: Animation { .easeOut(duration: skin[.quickDuration]) }

    static func metric(_ metric: Skin.Metric) -> CGFloat { CGFloat(skin[metric]) }

    /// How screens, sections, the loupe and More settings move (alpha 31, `Motion`): drift and fade, fade only under
    /// Reduce Motion, none in `--check-navigation`, whose window off every screen has no display clock.
    static func motion(reduceMotion: Bool) -> Motion.Style {
        #if DEBUG
        let checking = NavigationCheck.isRunning
        #else
        let checking = false
        #endif
        return Motion.style(reduceMotion: reduceMotion, checking: checking)
    }

    static func animation(_ style: Motion.Style) -> Animation? {
        style == .instant ? nil : .easeInOut(duration: Motion.duration)
    }

    /// The screen leaving only fades, so it never slides across the one arriving; the arriving one fades in and, going
    /// deeper or back out, drifts in from its side. A transition is read when its view comes or goes, so the leaving
    /// screen's (from the move before) must not depend on the direction.
    static func screenTransition(_ style: Motion.Style, _ direction: Motion.Direction = .across) -> AnyTransition {
        // No transition at all in the check, not just no animation: any other animation running at the same moment (a
        // hover, a scroll) would otherwise carry the fade, which never ends off screen, and leave the old screen in the
        // ZStack over the new one, where its scroll views still take clicks.
        if style == .instant { return .identity }
        let x = Motion.offset(style, direction)
        guard x != 0 else { return .opacity }
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: x)), removal: .opacity)
    }

    /// The type scale: every screen uses these sizes and no others.
    enum TypeScale {
        static var pageTitle: Font { font(.pageTitle) }
        static var sheetTitle: Font { font(.sheetTitle) }
        static var headline: Font { font(.headline) }
        static var body: Font { font(.body) }
        static var caption: Font { font(.caption) }
        static var small: Font { font(.small) }

        static func font(_ style: Skin.TextStyle) -> Font {
            let f = skin[style]
            return .system(size: f.size, weight: weight(f.weight))
        }

        static func weight(_ weight: SkinFontWeight) -> Font.Weight {
            switch weight {
            case .ultraLight: .ultraLight
            case .thin: .thin
            case .light: .light
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            }
        }
    }

    /// The surface photos sit on, like a light table's frame.
    /// The greys follow Appearance (Settings): the background group (well, bar) and the panel group (the rest) each
    /// have a lightness the person set. Computed, so a view reading one redraws when it changes.
    static var well: Color { background(.well) }
    /// Cards and panels raised off the well.
    static var card: Color { panel(.card) }
    /// The top bar and the set bar: a whisker off the well, so they read as chrome without a heavy line.
    static var bar: Color { background(.bar) }
    /// A photo's cell in the grid, and the same cell under the pointer.
    static var tile: Color { panel(.tile) }
    static var tileHover: Color { panel(.tileHover) }
    /// Placeholders and pressed states.
    static var raised: Color { panel(.raised) }
    static var pressed: Color { panel(.pressed) }

    private static func background(_ role: Skin.ColourRole) -> Color {
        let a = AppearanceStore.shared.settings, pair = skin[role]
        return dynamic(light: a.background(pair.light), dark: a.background(pair.dark))
    }

    private static func panel(_ role: Skin.ColourRole) -> Color {
        let a = AppearanceStore.shared.settings, pair = skin[role]
        return dynamic(light: a.panel(pair.light), dark: a.panel(pair.dark))
    }
    /// The main left menu: the bar's grey (the skin's sidebar colour), then the Sidebars lightness on top.
    static var sidebar: Color {
        let a = AppearanceStore.shared.settings, pair = skin[.sidebar]
        return dynamic(light: a.sidebar(pair.light), dark: a.sidebar(pair.dark))
    }
    /// The loupe's sidebars sit on glass; this is laid over it (nothing at the default).
    static var sidebarTint: Color {
        let a = AppearanceStore.shared.settings
        let colour = skin[.editPanel].dark.map { AppearanceSettings.adjustedGrey($0, lightness: a.sidebarLightness) }
        return flat(colour).opacity(a.sidebarOverlay.opacity)
    }
    static var hairline: Color { Color.primary.opacity(AppearanceStore.shared.settings.backgroundRule(skin[.barHairlineOpacity])) }
    /// The loupe's backdrop: near black in both modes, as photo viewers are.
    static var loupe: Color { flat(AppearanceStore.shared.settings.background(skin[.loupe].dark)) }
    /// The flat dark bars over the loupe's photo (black at `ChromeStyle.panelOpacity` by default).
    static var loupeBar: Color { flat(AppearanceStore.shared.settings.background(skin[.loupeBar].dark)).opacity(ChromeStyle.panelOpacity) }
    /// The dark edit panel (Edit, History).
    static var editPanel: Color { flat(AppearanceStore.shared.settings.panel(skin[.editPanel].dark)) }
    /// The grading wheels' backdrop.
    static var wheel: Color { flat(AppearanceStore.shared.settings.panel(skin[.wheel].dark)) }
    /// White rules, dividers and fills on the edit panel and its controls, following the panel group.
    static func panelRule(_ opacity: Double = ChromeStyle.hairlineOpacity) -> Color {
        Color.white.opacity(AppearanceStore.shared.settings.panelRule(opacity))
    }
    /// TITLE1: the divider between an editing panel's groups the accent at `ChromeStyle.dividerOpacity`, following the panel group.
    static var panelDivider: Color { accent.opacity(AppearanceStore.shared.settings.panelRule(ChromeStyle.dividerOpacity)) }
    /// The same on the loupe's chrome, following the background group.
    static func loupeRule(_ opacity: Double = ChromeStyle.hairlineOpacity) -> Color {
        Color.white.opacity(AppearanceStore.shared.settings.backgroundRule(opacity))
    }
    /// Black shading on the panel group (a curve's backdrop), black at `opacity` by default.
    static func panelShade(_ opacity: Double) -> Color { flat(AppearanceStore.shared.settings.panel(skin[.panelShade].dark)).opacity(opacity) }
    static var reject: Color { skin[.reject].map(colour) ?? Color(nsColor: .systemRed) }
    /// EDITCOL1: the edited pencil on the grid. A system colour so it holds in light and dark, and far
    /// from the default teal accent of the pick tick and from the reject red, so edited never reads as picked or as a warning.
    static var edited: Color { skin[.edited].map(colour) ?? Color(nsColor: .systemIndigo) }

    static func grey(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light, alpha: 1)
        })
    }

    /// A skin colour pair as one colour that follows light and dark mode; two greys are drawn exactly as `grey` drew them.
    static func dynamic(light: SkinColour, dark: SkinColour) -> Color {
        if light.isGrey, dark.isGrey { return grey(light: light.red, dark: dark.red) }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
        })
    }

    static func colour(_ pair: SkinColourPair) -> Color {
        pair.light == pair.dark ? sRGB(pair.light) : dynamic(light: pair.light, dark: pair.dark)
    }

    /// One colour in both modes; a grey as `Color(white:)`, as the loupe and edit panel always were.
    static func flat(_ c: SkinColour) -> Color { c.isGrey ? Color(white: c.red) : sRGB(c) }

    static func sRGB(_ c: SkinColour) -> Color { Color(.sRGB, red: c.red, green: c.green, blue: c.blue) }

    /// Red for missing, orange for expired, grey for still needed, blue for sent, green for signed.
    static func colour(for status: RequirementStatus) -> Color {
        switch status {
        case .missing: reject
        case .expired: Color(nsColor: .systemOrange)
        case .needed: .secondary
        case .sent: Color(nsColor: .systemBlue)
        case .signed: Color(nsColor: .systemGreen)
        }
    }

    static func colour(for state: PublishState) -> Color {
        switch state {
        case .draft: .secondary
        case .dev: .orange
        case .live: accent
        }
    }
}

struct StatusChip: View {
    let state: PublishState

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.colour(for: state)).frame(width: 6, height: 6)
            Text(state.label)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(state == .draft ? .secondary : Theme.colour(for: state))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.colour(for: state).opacity(state == .draft ? 0.1 : 0.13), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
    }
}

/// A gallery card's status: Live, Dev preview or Not live, always shown (StatusChip's look).
struct GalleryStatusLabel: View {
    let state: PublishState

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.colour(for: state)).frame(width: 6, height: 6)
            Text(state.cardStatus)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(state == .draft ? .secondary : Theme.colour(for: state))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.colour(for: state).opacity(state == .draft ? 0.1 : 0.13), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
    }
}

/// What PhotoBomb did with a photo LightTable sent it, as StatusChip shows a gallery's state. Failed and Refused
/// carry the reason as a tooltip; nothing in it is a link.
struct PhotoBombChip: View {
    let chip: PhotoBombStatus.Chip
    var size: CGFloat = 10

    private var colour: Color {
        switch chip.tone {
        case .quiet: .secondary
        case .progress: Color(nsColor: .systemBlue)
        case .waiting: Color(nsColor: .systemOrange)
        case .done: Color(nsColor: .systemGreen)
        case .problem: Theme.reject
        }
    }

    var body: some View {
        Text(chip.label)
            .font(.system(size: size, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(colour)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(colour.opacity(chip.tone == .quiet ? 0.1 : 0.13), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
            .help(chip.detail ?? "PhotoBomb: \(chip.label)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chip.accessibilityLabel)
    }
}

/// A document's or requirement's status as an icon and word in a soft capsule of its colour.
struct RequirementBadge: View {
    let status: RequirementStatus

    var body: some View {
        let colour = Theme.colour(for: status)
        HStack(spacing: 4) {
            Image(systemName: status.symbol).font(.system(size: 10, weight: .semibold))
            Text(status.label)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(colour)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(colour.opacity(status == .needed ? 0.1 : 0.13), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
        .fixedSize()
    }
}

/// A quiet button: a soft fill under the pointer, a deeper one while pressed, and the system focus ring when Full
/// Keyboard Access is on. For icon buttons, chips and plain text actions.
struct QuietButtonStyle: ButtonStyle {
    /// Nil follows the control density (ChromeStyle.corner unless Roomier controls is on).
    var corner: CGFloat?
    var selected = false

    func makeBody(configuration: Configuration) -> some View { QuietBody(configuration: configuration, fixedCorner: corner, selected: selected) }

    struct QuietBody: View {
        let configuration: Configuration
        let fixedCorner: CGFloat?
        let selected: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlDensity) private var density
        @State private var hovering = false

        private var corner: CGFloat { fixedCorner ?? density.corner }

        var body: some View {
            configuration.label
                .background(fill, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
        }

        private var fill: Color {
            guard enabled else { return selected ? Theme.raised : .clear }
            if configuration.isPressed { return Theme.pressed }
            if selected { return Theme.raised }
            return hovering ? Theme.raised.opacity(0.75) : .clear
        }
    }
}

/// The one primary action of a screen: a flat accent fill, small radius, no shadow, a touch darker while pressed.
struct PrimaryButtonStyle: ButtonStyle {
    /// A step bigger than the rest (Save Collage).
    var large = false
    /// Glitchy whatever the Glitchy Buttons setting says.
    var alwaysGlitch = false

    func makeBody(configuration: Configuration) -> some View {
        PrimaryBody(configuration: configuration, large: large, alwaysGlitch: alwaysGlitch)
    }

    struct PrimaryBody: View {
        let configuration: Configuration
        let large: Bool
        let alwaysGlitch: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlDensity) private var density

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: density.corner, style: .continuous)
            configuration.label
                .font(.system(size: large ? 14 : 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, density.buttonPadding + (large ? 6 : 0))
                .frame(minHeight: density.controlHeight + (large ? 6 : 0))
                .background(Theme.accent, in: shape)
                .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.18 : 0)))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .glitchyButton(always: alwaysGlitch, cornerRadius: density.corner)
        }
    }
}

/// For whole cards that open something: a slight press-in while held.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A rounded card with a hairline, the container for the Profiles and Publish rows.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(ChromeStyle.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// Names a control (a top bar item, a card, a row) so `--check-navigation` (Debug) can find it on screen, click it, and
/// check the pinned ones sit in the same place on every screen. Does nothing outside that check.
extension View {
    func navigationTag(_ name: String) -> some View {
        #if DEBUG
        modifier(NavigationTag(name: name))
        #else
        self
        #endif
    }
}

#if DEBUG
private struct NavigationTag: ViewModifier {
    let name: String
    /// A reference, not state: a view on its way out can report its geometry after it has disappeared, when its state
    /// may already be gone, and that frame is not on screen.
    private final class Registration {
        let token = UUID()
        var frame: CGRect?
        var gone = false
    }

    @State private var registration = Registration()

    func body(content: Content) -> some View {
        if NavigationCheck.isRunning {
            let registration = registration
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { new in
                    registration.frame = new
                    if !registration.gone { NavigationCheck.tagged[name, default: [:]][registration.token] = new }
                }
                .onAppear {
                    registration.gone = false
                    if let frame = registration.frame { NavigationCheck.tagged[name, default: [:]][registration.token] = frame }
                }
                .onDisappear {
                    registration.gone = true
                    NavigationCheck.tagged[name]?[registration.token] = nil
                }
        } else {
            content
        }
    }
}
#endif

/// The window's top bar (alpha 27), drawn in the content view like everything else, so it stays in full screen.
/// Left to right: Home, Back and Forward; the search field in the middle; the persona switcher in a fixed spot at
/// the far right, with nothing between it and the search. The window has no title bar of its own, so this is where it
/// is dragged from, and in a window (not full screen) the traffic lights sit over its leading inset.
struct TopBar: View {
    let library: Library
    @Bindable var navigator: Navigator
    @Binding var search: String
    var searching: FocusState<Bool>.Binding
    let fullScreen: Bool

    static let height: CGFloat = 52
    /// Room for the traffic lights, which full screen does not show.
    static func leadingInset(fullScreen: Bool) -> CGFloat { fullScreen ? 16 : 92 }

    private var jobs: [BackgroundJob] { library.backgroundJobs() }

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                BarIconButton(symbol: "house", help: navigator.canGoHome ? "Home: this persona's photoshoots (⇧⌘H)" : "Home: choose a persona first",
                              enabled: navigator.canGoHome, round: true) { navigator.go(.home) }
                    .navigationTag("home")
                BarIconButton(symbol: "chevron.left",
                              help: navigator.innerBackTitle.map { "Back to \($0) (⌘[)" } ?? navigator.previous.map { "Back to \(library.title(of: $0.screen, scope: $0.scope, from: navigator.current)) (⌘[ or Delete)" } ?? "Back (⌘[)",
                              enabled: navigator.canGoBack, round: true) { navigator.back() }
                    .navigationTag("back")
                BarIconButton(symbol: "chevron.right", help: "Forward (⌘])", enabled: navigator.canGoForward, round: true) { navigator.forward() }
                    .navigationTag("forward")
            }
            .fixedSize()
            SearchField(text: $search, focused: searching)
                .disabled(!navigator.canGoHome)
                .navigationTag("search")
                .frame(maxWidth: .infinity)
            // PUBLIC-BLUR: never on without saying so; a click turns it off.
            if UISettings.shared.publicMode {
                Button { UISettings.shared.publicMode = false } label: {
                    Label(PublicMode.badge, systemImage: "eye.slash").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help(PublicMode.badgeHelp)
                .fixedSize()
                .task(id: library.photoshoots.map(\.id)) { await library.loadPicksForPublicMode() }
            }
            // JOBS1: every background job in one pill, the first named with its step and Stop.
            JobsPill(jobs: jobs)
            PersonaSwitcher(library: library, navigator: navigator) { searching.wrappedValue = false }
                .navigationTag("switcher")
        }
        .padding(.leading, Self.leadingInset(fullScreen: fullScreen))
        .padding(.trailing, 16)
        .frame(height: Self.height)
        .background { TitleBarStrip() }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        // JOBS1: the 2 pt line along the top of the window, drawn over the bar's foot so nothing below moves.
        .overlay(alignment: .bottom) { if let first = jobs.first { JobLine(fraction: first.fraction) } }
        .overlay(alignment: .leading) { SnapshotTrafficLights() }
        .modifier(WindowDrag())
    }
}

/// The window's sidebar (alpha 27): Personas, Photoshoots (Galleries until alpha 35), Galleries (again its own page
/// since alpha 48) and Clients at the top, the one on screen chosen, and
/// Settings pinned at the foot under a divider. Photoshoots and Clients belong to a persona, so on the picker before
/// one is chosen they are dimmed, never hidden, and nothing moves.
struct Sidebar: View {
    let library: Library
    @Bindable var navigator: Navigator
    /// FB2: while a photo is open in the editor the menu shrinks to icons only, giving the editor the width.
    var compact = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let fullWidth = SidebarRecents.fullWidth
    static let compactWidth = SidebarRecents.compactWidth
    static func width(compact: Bool) -> CGFloat { SidebarRecents.menuWidth(compact: compact) }

    var body: some View {
        let here = navigator.current
        VStack(alignment: .leading, spacing: 4) {
            SidebarItem(title: "Personas", symbol: "person", help: "Personas: add, edit or choose one (⇧⌘P)",
                        compact: compact, selected: here == .personas) { navigator.go(.personas) }
                .navigationTag("sidebar.personas")
            SidebarItem(title: "Photoshoots", symbol: "camera",
                        help: navigator.canGoHome ? "This persona's photoshoots (⇧⌘H)" : "Photoshoots: choose a persona first",
                        enabled: navigator.canGoHome, compact: compact,
                        selected: here == .home || { if case .photoshoot = here { true } else { false } }()) {
                navigator.go(.home)
            }
                .navigationTag("sidebar.photoshoots")
            // Alpha 48: Galleries is a page of its own beside Photoshoots (it was the other side of a switch on Home).
            SidebarItem(title: "Galleries", symbol: "square.grid.2x2",
                        help: navigator.canGoHome ? "This persona's galleries" : "Galleries: choose a persona first",
                        enabled: navigator.canGoHome, compact: compact, selected: here == .galleries || here.galleryID != nil) {
                navigator.go(.galleries)
            }
                .navigationTag("sidebar.galleries")
            SidebarItem(title: "Customers", symbol: "person.2",
                        help: navigator.canGoHome ? "This persona's customers (⇧⌘K)" : "Customers: choose a persona first",
                        enabled: navigator.canGoHome, compact: compact, selected: here == .clients || { if case .client = here { true } else { false } }()) {
                navigator.go(.clients)
            }
            .navigationTag("sidebar.clients")
            // COL-M2: the collage maker, its own page, under Customers.
            SidebarItem(title: "Collages", symbol: "rectangle.split.2x2",
                        help: navigator.canGoHome ? "Make a collage from this persona's finals" : "Collages: choose a persona first",
                        enabled: navigator.canGoHome, compact: compact, selected: here == .collages) {
                navigator.go(.collages)
            }
            .navigationTag("sidebar.collages")
            // BATCH6: every photoshoot's backups and sends to the Photography Vault, read only.
            SidebarItem(title: VaultPageWords.title, symbol: "externaldrive",
                        help: navigator.canGoHome ? VaultPageWords.overviewHelp : "Vault: choose a persona first",
                        enabled: navigator.canGoHome, compact: compact, selected: here == .vault) {
                navigator.go(.vault)
            }
            .navigationTag("sidebar.vault")
            if !compact { SidebarRecentsView(library: library, navigator: navigator) }
            Spacer(minLength: 12)
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 6).padding(.bottom, 6)
            SidebarItem(title: "Settings", symbol: "gearshape", help: "Settings: business, branding and web server (⌘,)",
                        compact: compact, selected: false) {
                #if DEBUG
                // The check counts the request instead: a Settings window would open on screen.
                if NavigationCheck.isRunning { NavigationCheck.settingsRequests += 1; return }
                #endif
                openSettings()
            }
            .navigationTag("settings")
        }
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(width: Self.width(compact: compact))
        .frame(maxHeight: .infinity)
        .clipped()
        .background(Theme.sidebar)
        .animation(Theme.animation(Theme.motion(reduceMotion: reduceMotion)), value: compact)
    }
}

/// "Recent Photoshoots" and "Latest Galleries": five quiet rows each under the main items.
private struct SidebarRecentsView: View {
    let library: Library
    @Bindable var navigator: Navigator
    @State private var shootDates: [URL: Date] = [:]
    @State private var galleryDates: [URL: Date] = [:]

    private var shootRows: [SidebarRecents.Row] {
        SidebarRecents.photoshoots(library.photoshoots) { shootDates[$0.id] ?? $0.record.created }
    }

    private var galleryRows: [SidebarRecents.Row] {
        SidebarRecents.galleries(library.galleries.map {
            .init(id: $0.id, name: $0.name, state: $0.state, date: SidebarRecents.date(publishedAt: $0.publishedAt, fileDate: galleryDates[$0.id]))
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            section("Recent Photoshoots", rows: shootRows, shoots: true, empty: SidebarRecents.noPhotoshoots) { id in
                guard let shoot = library.photoshoots.first(where: { $0.id == id }) else { return }
                navigator.go(.photoshoot(id), scope: library.scope(of: shoot))
            }
            section("Latest Galleries", rows: galleryRows, empty: SidebarRecents.noGalleries) { id in
                guard let gallery = library.galleries.first(where: { $0.id == id }) else { return }
                navigator.go(.gallery(id, .photos), scope: library.scope(of: gallery))
            }
        }
        .padding(.top, 14)
        .task(id: library.photoshoots.count + library.galleries.count * 1000) {
            let shoots = library.photoshoots.map { ($0.id, RecordStore.url(PhotoshootRecord.fileName, in: $0.folder)) }
            let galleries = library.galleries.map { ($0.id, $0.sidecarURL) }
            let read = await Task.detached(priority: .utility) {
                func modified(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
                var s: [URL: Date] = [:], g: [URL: Date] = [:]
                for (id, url) in shoots { if let d = modified(url) { s[id] = d } }
                for (id, url) in galleries { if let d = modified(url) { g[id] = d } }
                return (s, g)
            }.value
            shootDates = read.0
            galleryDates = read.1
        }
    }

    private func section(_ title: String, rows: [SidebarRecents.Row], shoots: Bool = false, empty: String, open: @escaping (URL) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            if rows.isEmpty {
                Text(empty)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .frame(height: 24, alignment: .leading)
            }
            ForEach(rows) { row in
                if shoots, let shoot = library.photoshoots.first(where: { $0.id == row.id }) {
                    RecentShootRow(shoot: shoot, row: row, selected: navigator.current == .photoshoot(row.id)) { open(row.id) }
                } else {
                Button { open(row.id) } label: {
                    Text(row.name)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle(selected: false))
                .help(row.name)
                }
            }
        }
    }
}

/// FB2: a recent photoshoot as a compact row: a small featured image (the Home card's own preview, found off the main
/// thread and drawn by the shared thumbnail cache), the name, and a quiet date line. A neutral tile when it has no photo.
private struct RecentShootRow: View {
    let shoot: Photoshoot
    let row: SidebarRecents.Row
    let selected: Bool
    let action: () -> Void
    @State private var featured: URL?

    static let tile: CGFloat = 30

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Color.clear
                    .frame(width: Self.tile, height: Self.tile)
                    .overlay {
                        if let featured {
                            Thumbnail(url: featured, fill: true)
                        } else {
                            ZStack {
                                Theme.raised
                                Image(systemName: "camera").font(.system(size: 11, weight: .light)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.hairline))
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(Color.primary.opacity(selected ? 0.95 : 0.75))
                        .lineLimit(1)
                    if let date = row.date {
                        Text(SidebarRecents.dateLine(date)).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(selected: selected))
        .glitchHighlight(selected)
        .help(row.name)
        .accessibilityLabel(row.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: (shoot.record.featured ?? "") + shoot.id.path) {
            let shoot = shoot
            featured = await Task.detached(priority: .utility) { FeaturedImage.preview(of: shoot) }.value
        }
    }
}

private struct SidebarItem: View {
    let title: String
    let symbol: String
    let help: String
    var enabled = true
    /// Icon only (FB2): the word moves to the tooltip and the accessibility label.
    var compact = false
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Color.primary.opacity(0.7))
                    .frame(width: 20)
                if !compact {
                    Text(title)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .foregroundStyle(enabled ? Color.primary.opacity(selected ? 0.95 : 0.8) : Color.primary.opacity(0.3))
            .padding(.horizontal, compact ? 0 : 10)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(selected: selected))
        .glitchHighlight(selected)
        .disabled(!enabled)
        .help(compact && !help.hasPrefix(title) ? "\(title): \(help)" : help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Full-size content under a transparent, hidden title bar, and no toolbar at all (alpha 27): everything the window
/// shows, the navigation included, is in the content view, so full screen (which hides the title bar and any toolbar)
/// keeps it. Tells the content when the window enters or leaves full screen, for the traffic lights' inset.
/// `LIGHTTABLE_REGRESSION=dead-bar` (Debug) puts back alpha 5's unified toolbar, which `--check-navigation` catches.
struct WindowChrome: NSViewRepresentable {
    @Binding var fullScreen: Bool

    final class Coordinator {
        var observers: [NSObjectProtocol] = []
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let binding = $fullScreen
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            if Regression.on(.deadBar) {
                if window.toolbar == nil { window.toolbar = NSToolbar(identifier: "LightTableChrome") }
                window.toolbarStyle = .unified
            } else {
                window.toolbar = nil
            }
            binding.wrappedValue = window.styleMask.contains(.fullScreen)
            for (name, value) in [(NSWindow.didEnterFullScreenNotification, true), (NSWindow.didExitFullScreenNotification, false)] {
                context.coordinator.observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                    binding.wrappedValue = value
                })
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct WindowDrag: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        // A window drag is done by the window server at the real pointer, past every frame hook HarnessWindows has:
        // a harness click that lands on the bar's empty strip would carry the parked window onto a display.
        let harness = NavigationCheck.isRunning || Snapshots.isRunning
        #else
        let harness = false
        #endif
        if !harness {
            content.gesture(WindowDragGesture())
        } else {
            content
        }
    }
}

/// Combined pass E: the top bar's own background, behind every control, so only a double-click on its empty strip
/// does what a title bar double-click does (TitleBarDoubleClick: Zoom by default, never full screen); one on a button,
/// the search field or the switcher stays theirs. Not in a harness run, where it would move the parked window.
private struct TitleBarStrip: View {
    var body: some View {
        Rectangle().fill(Theme.bar)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                #if DEBUG
                if NavigationCheck.isRunning || Snapshots.isRunning { return }
                #endif
                TitleBarDoubleClick.current.perform(on: NSApp.keyWindow)
            }
            .accessibilityHidden(true)
    }
}

/// Offscreen snapshots have no window chrome; three quiet dots stand in for the traffic lights so the inset reads.
private struct SnapshotTrafficLights: View {
    var body: some View {
        #if DEBUG
        if Snapshots.isRunning {
            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.primary.opacity(0.14)).frame(width: 14, height: 14) }
            }
            .padding(.leading, 19)
        }
        #endif
    }
}

/// Tabs with a soft pill behind the chosen one: the gallery's sections (as icons), and its sets (as text).
struct PillTabs<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String
    var count: ((Item) -> Int)?
    var help: ((Item) -> String)?
    /// Draws each tab as its icon alone, its name in the tooltip.
    var symbol: ((Item) -> String)?
    /// Alpha 48: a photoshoot's tabs are tagged apart from a gallery's, for the navigation check.
    var tagPrefix = "tab."

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let chosen = item == selection
                Button { selection = item } label: {
                    HStack(spacing: 6) {
                        if let symbol {
                            Image(systemName: symbol(item)).font(.system(size: 14, weight: chosen ? .semibold : .regular))
                                .frame(width: 22, height: 18) // Alpha 48: a fixed height too, so the chosen tab's heavier symbol never changes the row's height.
                        } else {
                            Text(label(item))
                        }
                        if let count {
                            Text("\(count(item))").monospacedDigit().foregroundStyle(chosen ? .secondary : .tertiary)
                        }
                    }
                    .font(.system(size: 13, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? .primary : .secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(QuietButtonStyle(selected: chosen))
                .glitchHighlight(chosen)
                .navigationTag("\(tagPrefix)\(label(item))")
                .id(item)
                .help(help?(item) ?? label(item))
                .accessibilityLabel(label(item))
            }
        }
    }
}

/// Five stars, filled up to `rating`. Empty stars show only when `showEmpty`, so an unrated photo stays quiet.
struct Stars: View {
    let rating: Int
    var size: CGFloat = 10
    var showEmpty = false
    var colour: Color = .primary

    var body: some View {
        HStack(spacing: size * 0.18) {
            ForEach(1...5, id: \.self) { star in
                GlitchStar(filled: star <= rating, size: size,
                           colour: star <= rating ? colour.opacity(0.85) : colour.opacity(showEmpty ? 0.28 : 0))
            }
        }
    }
}

struct FlagBadge: View {
    let flag: Flag?
    var size: CGFloat = 12

    var body: some View {
        switch flag {
        case .pick: Image(systemName: "flag.fill").font(.system(size: size, weight: .semibold)).foregroundStyle(Theme.accent)
        case .reject: Image(systemName: "xmark").font(.system(size: size, weight: .bold)).foregroundStyle(Theme.reject.opacity(0.85))
        case nil: EmptyView()
        }
    }
}

/// PUBLIC-BLUR: a photo Public mode hides, blurred past recognising (PublicMode.blurRadius, from the size it is drawn at),
/// on screen only. Always applied, at radius 0 when not hidden, so turning Public mode on or off keeps the view's identity.
struct PublicBlur: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content.visualEffect { [hidden] view, proxy in
            view.blur(radius: hidden ? PublicMode.blurRadius(for: proxy.size) : 0, opaque: hidden)
        }
    }
}

extension View {
    func publicBlur(hidden: Bool) -> some View { modifier(PublicBlur(hidden: hidden)) }
}

/// A photo's thumbnail, loaded from the cache, with a quiet placeholder until it arrives.
struct Thumbnail: View {
    let url: URL
    var fill = false
    /// Shown, quietly, when nothing can be decoded from the file (alpha 36, the photoshoot's originals).
    var unreadable: String?
    /// S1: a new url keeps the picture shown until its own has decoded, and keeps it if it can't be (an edited original's
    /// preview standing in for its developed one).
    var keepsShown = false
    /// The decode wanted (Thumbnails.pixelSize unless the photoshoot grid is zoomed past 360 pt tiles).
    var pixelSize = Thumbnails.pixelSize
    /// PUBLIC-BLUR: set by a caller that knows the photo's flags (a grid whose `url` is a cache's preview); nil looks the
    /// photo up by `url` in the library.
    var hidden: Bool?
    @Environment(Library.self) private var library: Library?
    @State private var image: NSImage?
    /// PV1: the url `image` was decoded from, so an edited tile's preview can crossfade into its developed render.
    @State private var shown: URL?
    @State private var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Request: Hashable { var url: URL; var pixelSize: Int }

    private func land(_ loaded: NSImage?) {
        let fades = loaded != nil && RenderFade.grid(keepsShown: keepsShown, shown: shown, next: url, reduceMotion: reduceMotion)
        withAnimation(fades ? .easeInOut(duration: RenderFade.seconds) : nil) {
            image = loaded
            shown = loaded == nil ? nil : url
        }
    }

    /// PUBLIC-BLUR: by the photo the picture is of too, until the new one's lands.
    private var blurred: Bool {
        let hides = hidden ?? library?.hidesInPublicMode(url) ?? false
        return library?.hidesPicture(of: shown ?? url, on: url, hidden: hides) ?? hides
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: fill ? .fill : .fit)
                    .publicBlur(hidden: blurred)
                    .id(shown)
                    .transition(.opacity)
            } else {
                Rectangle().fill(Theme.raised.opacity(0.6))
                    .overlay { if failed, let unreadable { Text(unreadable).font(.system(size: 10.5)).foregroundStyle(.tertiary) } }
            }
        }
        .task(id: Request(url: url, pixelSize: pixelSize)) {
            failed = false
            let hit = Thumbnails.cached(url, pixelSize: pixelSize)
            if let hit { land(hit); return }
            if (keepsShown || pixelSize != Thumbnails.pixelSize) && image != nil {
                if let loaded = await Thumbnails.image(for: url, pixelSize: pixelSize), !Task.isCancelled { land(loaded) }
                return
            }
            land(hit)
            // A tile only flashing past during a fast scroll is cancelled here and never decoded.
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            let loaded = await Thumbnails.image(for: url, pixelSize: pixelSize)
            // Review fix: a decode for a URL no longer shown never lands on this tile.
            guard !Task.isCancelled else { return }
            land(loaded)
            failed = loaded == nil
        }
    }
}

/// 211-S: the second tier of button on a screen: the accent at low opacity, tinted fill and outline, no new colour.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { SecondaryBody(configuration: configuration) }

    struct SecondaryBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlDensity) private var density

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: density.corner, style: .continuous)
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, density.buttonPadding)
                .frame(minHeight: density.controlHeight)
                .background(Theme.accent.opacity(configuration.isPressed ? 0.24 : 0.12), in: shape)
                .overlay(shape.strokeBorder(Theme.accent.opacity(0.45)))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
        }
    }
}
