//
//  Navigator.swift
//  LightTable
//
//  The window's history of screens, as a browser keeps one: the persona picker, Home, Clients, and each gallery on
//  one of its sections. Going somewhere new drops anything ahead of the current place; Back and Forward (⌘[ and ⌘])
//  step through the rest. Each place remembers which persona was chosen there, so Back to an earlier Home shows that
//  persona's galleries again.
//

import AppKit
import Observation

enum GalleryTab: String, CaseIterable, Identifiable {
    case photos = "Photos", profiles = "Profiles", settings = "Settings"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .profiles: "person.2"
        case .settings: "slider.horizontal.3"
        }
    }

    /// ⌘1, ⌘2 or ⌘3.
    var shortcut: Character { Character("\((Self.allCases.firstIndex(of: self) ?? 0) + 1)") }
}

enum Screen: Hashable {
    case personas
    /// A persona's Home: its photoshoots (alpha 35).
    case home
    /// The same Home switched to its galleries (alpha 35), every gallery, with or without a photoshoot.
    case galleries
    case clients
    /// COL-M2: the collage maker, its own page under Customers in the sidebar.
    case collages
    /// BATCH6: every photoshoot's backups and sends to the Photography Vault, read only, under Collages in the sidebar.
    case vault
    /// One client's page, by id, within the persona on screen.
    case client(String)
    /// One photoshoot's own screen (alpha 35), by `Photoshoot.id`.
    case photoshoot(URL)
    case gallery(URL, GalleryTab)

    /// Home either way round: its photoshoots or its galleries, one screen with a switch, so the search and filters
    /// belong to both.
    var isHome: Bool { self == .home || self == .galleries }

    var galleryID: URL? {
        if case let .gallery(id, _) = self { return id }
        return nil
    }
}

@Observable
final class Navigator {
    private(set) var history: [Screen]
    private(set) var position: Int
    /// The persona chosen at each place in `history`.
    private var scopes: [PersonaScope]
    /// The screen on before the last move, so the move can be shown going deeper or back out (`Motion.direction`).
    private(set) var cameFrom: Screen?

    init(start: Screen = .home, scope: PersonaScope = .unassigned) {
        history = [start]
        scopes = [scope]
        position = 0
    }

    var current: Screen { history[position] }
    /// The persona whose Home, Clients and galleries are on screen.
    var scope: PersonaScope { scopes[position] }
    var personaID: String? {
        if case let .persona(id) = scope { return id }
        return nil
    }

    /// BUG1: Back inside the screen on show, tried before the window's history (a photoshoot's own pages, its loupe and
    /// Decision mode), so Back leaves a photoshoot only when there is nothing earlier inside it.
    struct InnerBack {
        let owner: UUID
        let screen: Screen
        /// Where it goes, for the Back button's label.
        let title: String
        let step: () -> Void
    }

    var inner: InnerBack?
    private var innerHere: InnerBack? { inner?.screen == current ? inner : nil }
    var innerBackTitle: String? { innerHere?.title }

    var canGoBack: Bool { innerHere != nil || position > 0 }
    /// Where Back goes in the window's history, and the persona chosen there, for the Back button's label.
    var previous: (screen: Screen, scope: PersonaScope)? { position > 0 ? (history[position - 1], scopes[position - 1]) : nil }
    var canGoForward: Bool { position < history.count - 1 }
    /// Home and Clients belong to a chosen persona (or Unassigned); on the picker before one is chosen there is none.
    var canGoHome: Bool { !(current == .personas && personaID == nil) }

    func go(_ screen: Screen) { go(screen, scope: scope) }

    func go(_ screen: Screen, scope: PersonaScope) {
        guard screen != current || scope != self.scope else { return }
        cameFrom = current
        history = Array(history[...position]) + [screen]
        scopes = Array(scopes[...position]) + [scope]
        position = history.count - 1
    }

    /// FBB1: the default persona, chosen on the starting picker before anything else has happened (never pushed onto the
    /// history, so Back does not return to a persona-less picker).
    func start(with persona: String) {
        guard history.count == 1, personaID == nil else { return }
        scopes[0] = .persona(persona)
    }

    /// RESUME1: at launch, the place LightTable was left on becomes the start while nothing has moved the window yet
    /// (never pushed, so Back does not return to the picker). False when the window has already moved.
    @discardableResult
    func resume(at screen: Screen, scope: PersonaScope) -> Bool {
        guard history.count == 1 else { return false }
        history = [screen]
        scopes = [scope]
        position = 0
        return true
    }

    /// Opens a persona's Home, from the picker or the switcher.
    func choose(_ scope: PersonaScope) { go(.home, scope: scope) }

    func back() {
        if let innerHere { return innerHere.step() }
        if position > 0 { cameFrom = current; position -= 1 }
    }
    func forward() { if canGoForward { cameFrom = current; position += 1 } }

    /// Takes a gallery that is no longer listed out of the history, so Back never lands on it.
    func forget(_ gallery: URL) {
        let here = current
        cameFrom = here
        var kept: [(Screen, PersonaScope)] = []
        var newPosition = 0
        for (index, screen) in history.enumerated() {
            if screen.galleryID == gallery { continue }
            if let last = kept.last, last.0 == screen, last.1 == scopes[index] { continue }
            kept.append((screen, scopes[index]))
            if index <= position { newPosition = kept.count - 1 }
        }
        if kept.isEmpty { kept = [(.home, scope)] }
        history = kept.map(\.0)
        scopes = kept.map(\.1)
        position = min(newPosition, kept.count - 1)
        if here.galleryID == gallery, current != .home { go(.home) }
    }

    /// Takes a deleted persona's places out of the history and goes back to the picker.
    func forget(persona id: String) {
        let gone = PersonaScope.persona(id)
        cameFrom = current
        var kept: [(Screen, PersonaScope)] = []
        for (index, screen) in history.enumerated() where scopes[index] != gone || screen == .personas {
            if let last = kept.last, last.0 == screen, last.1 == scopes[index] { continue }
            kept.append((screen, scopes[index] == gone ? .unassigned : scopes[index]))
        }
        if kept.isEmpty { kept = [(.personas, .unassigned)] }
        history = kept.map(\.0)
        scopes = kept.map(\.1)
        position = kept.count - 1
        if current != .personas { go(.personas, scope: .unassigned) }
    }

    /// Follows a persona whose id changed.
    func rename(persona old: String, to new: String) {
        scopes = scopes.map { $0 == .persona(old) ? .persona(new) : $0 }
    }
}

/// BUG1: the places visited inside one photoshoot, for its Back. A page is a stage (or none chosen), the Photos or
/// Settings tab and the Originals or Finals side; an overlay is the loupe, Decision mode or Edit's editor, open over a
/// page. Back closes an open overlay onto the page it opened over and steps to the page before, in one press; it
/// never reopens a closed overlay. Edit's editor stands in for the Edit page, so Back from it goes to the page before
/// Edit. Closing an overlay is not a step of its own.
struct PhotoshootTrail: Equatable {
    struct Page: Hashable {
        var stage: String?
        var tab: PhotoshootTab
        var side: PhotoshootSide
    }

    enum Overlay: Hashable { case none, loupe, decision, editLanding }

    struct Place: Hashable {
        var page: Page
        var overlay: Overlay = .none
    }

    private(set) var places: [Place] = []

    init(start: Place? = nil) { places = start.map { [$0] } ?? [] }

    var canGoBack: Bool { places.count > 1 || (places.last.map { $0.overlay != .none } ?? false) }

    /// Where Back would land, without going.
    var destination: Place? {
        var copy = self
        return copy.back()
    }

    mutating func visit(_ place: Place) {
        if place.overlay == .none {
            while places.count > 1, places[places.count - 1].overlay != .none { places.removeLast() }
            if places.count == 1, places[0].overlay != .none, places[0].page == place.page { places[0].overlay = .none }
        }
        guard places.last != place else { return }
        if place.overlay == .editLanding, let last = places.last, last.page == place.page, last.overlay == .none { places.removeLast() }
        places.append(place)
    }

    @discardableResult
    mutating func back() -> Place? {
        guard canGoBack else { return nil }
        if places.count > 1 { places.removeLast() }
        while places.count > 1, places[places.count - 1].overlay != .none { places.removeLast() }
        places[places.count - 1].overlay = .none
        return places.last
    }
}

/// When the Delete (Backspace) key goes Back. Only in the main window with no sheet or alert over it, never while
/// text is being edited (a text, tag or search field, where Backspace deletes a character or a tag). With photos
/// selected it still goes Back (leaving drops the selection); nothing in the app deletes photos. While the loupe is
/// open Delete does not go Back; Esc closes the loupe. ⌘⌫ and other modified presses are left alone.
struct BackKeyRule: Equatable {
    static let deleteKeyCode: UInt16 = 51

    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
    var inMainWindow: Bool
    var sheetOpen: Bool
    var editingText: Bool
    var loupeOpen: Bool
    var canGoBack: Bool

    private var plainDeleteOnAScreen: Bool {
        let held = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        return keyCode == Self.deleteKeyCode && held.isEmpty && inMainWindow && !sheetOpen && !editingText
    }

    var goesBack: Bool { plainDeleteOnAScreen && !loupeOpen && canGoBack }

    /// In the loupe the key is taken before it reaches any view, so it does nothing whether or not the loupe's own
    /// key handler would have seen it.
    var stopsInLoupe: Bool { plainDeleteOnAScreen && loupeOpen }

    static let escapeKeyCode: UInt16 = 53
    /// The photo grid takes Escape itself (to clear a selection), so it is left alone there.
    var photosOnScreen = false

    /// Escape with nothing to cancel. Left to AppKit it becomes `cancelOperation:`, which no responder takes, and
    /// `NSApplication doCommandBySelector:` beeps (answering `cancelOperation:` on NSApplication or `.onExitCommand` at
    /// the root did not stop it), so the monitor takes the key before the window ever sees it.
    var takesQuietEscape: Bool {
        let held = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        return keyCode == Self.escapeKeyCode && held.isEmpty && inMainWindow && !sheetOpen && !editingText && !loupeOpen
            && !photosOnScreen
    }
}

// Here rather than in ContentView so the test target (Model and Artemis, no Views) has it.
extension Library {
    /// A screen's name for the Back button's help: the persona's name for its Home, the client's or gallery's own
    /// name, or the section when Back stays in the same gallery.
    func title(of screen: Screen, scope: PersonaScope, from here: Screen) -> String {
        switch screen {
        case .personas: return "Personas"
        case .home:
            guard case let .persona(id) = scope else { return "Unassigned" }
            return personas.persona(id).map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "Home"
        case .galleries: return "Galleries"
        case let .photoshoot(id): return photoshoot(id).map { summary(of: $0).name } ?? "Photoshoot"
        case .clients: return "Customers"
        case .collages: return "Collages"
        case .vault: return VaultPageWords.title
        case let .client(id): return (client(id, in: scope) ?? client(fromBuyer: id))?.name ?? licences.buyer(id)?.name ?? "Customer"
        case let .gallery(id, tab):
            if here.galleryID == id { return tab.rawValue }
            return all.first { $0.id == id }?.name ?? "Gallery"
        }
    }
}
