//
//  ResumePlace.swift
//  LightTable
//
//  RESUME1: on relaunch LightTable opens where it was left: the same screen, and on a photoshoot
//  the same tab, side (Originals or Finals, V1 or V2), loupe or grid, photo, scroll position, filter and sort. Kept in
//  preferences.json under `resumePlace`, file only, by stable ids (a photoshoot's photoshoot.json id, a gallery's
//  gallery.json id, a client's id), never by a folder's path. Saved a second after the last change and when LightTable
//  quits, never in a test or check launch; restored once, after the library has been read. Anything it names that has
//  gone falls back quietly (logged once, never a dialog): a photo to its photoshoot's grid at the nearest position, a
//  photoshoot, gallery, client or persona to the usual start, an unknown view, filter or sort to its default.
//

import Foundation
import os

struct ResumePlace: Codable, Equatable, Sendable {
    static let preferencesKey = "resumePlace"
    static let currentVersion = 1

    var version = ResumePlace.currentVersion
    /// The screen: personas, home, galleries, clients, collages, client, photoshoot or gallery.
    var screen: String
    /// The persona chosen there; nil for Unassigned.
    var persona: String?
    var photoshoot: String?
    var gallery: String?
    var client: String?
    /// A photoshoot's tab or a gallery's section, as each names it.
    var tab: String?
    var side: String?
    var finalsV1: Bool?
    var loupe: Bool?
    /// The highlighted photo, or the loupe's: its path in the side's folder.
    var photo: String?
    /// The top photo in view when last saved: its path in the side's folder, and its place in the grid's order.
    var top: String?
    var topIndex: Int?
    var filter: String?
    var minRating: Int?
    var ratingMatch: String?
    var content: String?
    var sort: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, screen, persona, photoshoot, gallery, client, tab, side, finalsV1, loupe, photo, top, topIndex, filter, minRating,
             ratingMatch, content, sort
    }

    init(screen: String, persona: String? = nil) {
        self.screen = screen
        self.persona = persona
    }

    // MARK: The stored form

    /// False for a place from a newer LightTable or of unknown version: it reads as nothing and is never written over.
    static func isWritable(_ value: Any?) -> Bool {
        guard let object = value as? [String: Any] else { return true }
        return JSONFile.refusal(object, name: PreferencesStore.fileName, current: currentVersion) == nil
    }

    /// The place as stored, or nil when there is none, it is of another shape, or from a newer LightTable.
    static func read(_ value: Any?) -> ResumePlace? {
        guard let object = value as? [String: Any], isWritable(object), JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(ResumePlace.self, from: data)
    }

    /// Written over what is stored, so keys this version does not know stay; a field it knows and no longer has goes.
    func encoded(over old: Any?) -> [String: Any] {
        var out = (old as? [String: Any] ?? [:]).filter { CodingKeys(rawValue: $0.key) == nil }
        guard let data = try? JSONEncoder().encode(self),
              let mine = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return out }
        out.merge(mine) { $1 }
        return out
    }

    /// One write of the place into preferences.json, unless the file can't be written or the stored place is from a
    /// newer LightTable. Quiet: a place that can't be saved raises no notice and leaves every other setting writable
    /// (it is only a convenience, and this runs off the main thread).
    static func write(_ place: ResumePlace, to store: PreferencesStore) {
        let old = store.object(forKey: preferencesKey)
        guard store.writable, isWritable(old) else { return }
        store.set(place.encoded(over: old), forKey: preferencesKey, quiet: true)
    }

    // MARK: Made from where the window is

    /// The screen and persona, by stable ids. A photoshoot or gallery with no id yet is saved as its persona's list.
    static func base(_ screen: Screen, scope: PersonaScope, photoshootID: (URL) -> String?, galleryID: (URL) -> String?) -> ResumePlace {
        let persona: String? = if case let .persona(id) = scope { id } else { nil }
        var place = ResumePlace(screen: "home", persona: persona)
        switch screen {
        case .personas: place.screen = "personas"
        case .home: place.screen = "home"
        case .galleries: place.screen = "galleries"
        case .clients: place.screen = "clients"
        case .collages: place.screen = "collages"
        case .vault: place.screen = "vault"
        case let .client(id):
            place.screen = "client"
            place.client = id
        case let .photoshoot(url):
            guard let id = photoshootID(url) else { break }
            place.screen = "photoshoot"
            place.photoshoot = id
        case let .gallery(url, tab):
            guard let id = galleryID(url) else { place.screen = "galleries"; break }
            place.screen = "gallery"
            place.gallery = id
            place.tab = tab.rawValue
        }
        return place
    }

    /// The photoshoot screen's own state put into a place made by `base` for that photoshoot.
    func with(_ shoot: ShootResume) -> ResumePlace {
        var place = self
        place.tab = shoot.tab.rawValue
        place.side = shoot.side.rawValue
        place.finalsV1 = shoot.finalsV1 ? true : nil
        place.loupe = shoot.loupe ? true : nil
        place.photo = shoot.photo
        place.top = shoot.top
        place.topIndex = shoot.topIndex
        place.filter = shoot.filter.rawValue
        place.minRating = shoot.marks.minRating
        place.ratingMatch = shoot.marks.ratingMatch.rawValue
        place.content = Self.stored(shoot.marks.content)
        place.sort = shoot.sort.rawValue
        return place
    }

    static func stored(_ content: PhotoMarksFilter.Content) -> String {
        switch content {
        case .any: "any"
        case .unflagged: "unflagged"
        case let .flag(flag): flag.rawValue
        case .licensed: "licensed"
        }
    }

    static func contentFilter(_ stored: String) -> PhotoMarksFilter.Content? {
        switch stored {
        case "any": .any
        case "unflagged": .unflagged
        case "licensed": .licensed
        default: ContentFlag(rawValue: stored).map(PhotoMarksFilter.Content.flag)
        }
    }

    /// Where a photo that has gone was: the first listed after it by name, else the last.
    static func nearest(_ key: String, in keys: [String]) -> String? {
        keys.first { key.localizedStandardCompare($0) != .orderedDescending } ?? keys.last
    }

    // MARK: Back where it was

    /// Where the place leads now, and one line for each part of it that fell back.
    static func resolve(_ place: ResumePlace?, in world: ResumeWorld) -> (target: ResumeTarget?, notes: [String]) {
        guard let place else { return (nil, []) }
        var notes: [String] = []
        let scope: PersonaScope?
        if let persona = place.persona {
            scope = world.personaExists(persona) ? .persona(persona) : nil
        } else {
            scope = .unassigned
        }
        func gone(_ what: String) -> (target: ResumeTarget?, notes: [String]) { (nil, ["\(what) is gone; opening the usual start"]) }
        switch place.screen {
        case "personas": return (nil, [])
        case "home", "galleries", "clients", "collages", "vault":
            guard let scope else { return gone("The persona") }
            let screen: Screen = switch place.screen {
            case "home": .home
            case "galleries": .galleries
            case "clients": .clients
            case "vault": .vault
            default: .collages
            }
            return (ResumeTarget(screen: screen, scope: scope), [])
        case "client":
            guard let scope else { return gone("The persona") }
            guard let id = place.client, world.clientExists(id, scope) else { return gone("The client") }
            return (ResumeTarget(screen: .client(id), scope: scope), [])
        case "gallery":
            guard let id = place.gallery, let gallery = world.gallery(id) else { return gone("The gallery") }
            let tab = place.tab.flatMap(GalleryTab.init(rawValue:))
            if tab == nil, let unknown = place.tab { notes.append("Unknown gallery section \(unknown); opening Photos") }
            return (ResumeTarget(screen: .gallery(gallery.id, tab ?? .photos), scope: gallery.scope), notes)
        case "photoshoot":
            guard let id = place.photoshoot, let found = world.photoshoot(id) else { return gone("The photoshoot") }
            let shoot = ShootResume(place, versioned: found.versioned, notes: &notes)
            return (ResumeTarget(screen: .photoshoot(found.id), scope: found.scope, shoot: shoot), notes)
        default:
            return (nil, ["Unknown screen \(place.screen); opening the usual start"])
        }
    }
}

/// What the restore can find now, so `ResumePlace.resolve` is tested without a library.
struct ResumeWorld {
    var personaExists: (String) -> Bool
    var photoshoot: (String) -> (id: Photoshoot.ID, scope: PersonaScope, versioned: Bool)?
    var gallery: (String) -> (id: URL, scope: PersonaScope)?
    var clientExists: (String, PersonaScope) -> Bool
}

extension ResumeWorld {
    @MainActor init(library: Library) {
        personaExists = { library.personas.persona($0) != nil }
        photoshoot = { id in
            library.allPhotoshoots.first { $0.record.id == id }.map { ($0.id, library.scope(of: $0), FinalsVersions.isVersioned($0.record)) }
        }
        gallery = { id in library.all.first { $0.galleryID == id }.map { ($0.id, library.scope(of: $0)) } }
        clientExists = { id, scope in
            library.client(id, in: scope) != nil || library.client(fromBuyer: id) != nil || library.licences.buyer(id) != nil
        }
    }
}

struct ResumeTarget: Equatable {
    var screen: Screen
    var scope: PersonaScope
    var shoot: ShootResume?
}

/// A photoshoot screen's state that is saved and restored.
struct ShootResume: Equatable {
    var tab: PhotoshootTab = .photos
    var side: PhotoshootSide = .originals
    var finalsV1 = false
    var loupe = false
    var photo: String?
    var top: String?
    /// The top photo's place in the grid's order, for when it has gone under a sort that is not by name.
    var topIndex: Int?
    var filter: OriginalsFilter = .all
    var marks = PhotoMarksFilter()
    var sort = PhotoSort.initial

    init(tab: PhotoshootTab = .photos, side: PhotoshootSide = .originals, finalsV1: Bool = false, loupe: Bool = false, photo: String? = nil,
         top: String? = nil, topIndex: Int? = nil, filter: OriginalsFilter = .all, marks: PhotoMarksFilter = PhotoMarksFilter(),
         sort: PhotoSort = .initial) {
        (self.tab, self.side, self.finalsV1, self.loupe, self.photo) = (tab, side, finalsV1, loupe, photo)
        (self.top, self.topIndex, self.filter, self.marks, self.sort) = (top, topIndex, filter, marks, sort)
    }

    /// Each value the place names, or its default with a note when this version does not know it.
    init(_ place: ResumePlace, versioned: Bool, notes: inout [String]) {
        func known<T>(_ raw: String?, _ what: String, _ make: (String) -> T?) -> T? {
            guard let raw else { return nil }
            if let value = make(raw) { return value }
            notes.append("Unknown \(what) \(raw); using the default")
            return nil
        }
        self.init()
        tab = known(place.tab, "tab", PhotoshootTab.init(rawValue:)) ?? .photos
        side = known(place.side, "side", PhotoshootSide.init(rawValue:)) ?? .originals
        finalsV1 = side == .finals && versioned && place.finalsV1 == true
        loupe = place.loupe == true
        photo = place.photo
        top = place.top
        topIndex = place.topIndex.flatMap { $0 >= 0 ? $0 : nil }
        filter = OriginalsFilter.onSwitch(known(place.filter, "filter", OriginalsFilter.init(rawValue:)) ?? .all, to: side)
        if let stars = place.minRating {
            if (0...5).contains(stars) { marks.minRating = stars } else { notes.append("Unknown rating \(stars); using the default") }
        }
        marks.ratingMatch = known(place.ratingMatch, "rating match", RatingMatch.init(rawValue:)) ?? .atLeast
        marks.content = known(place.content, "content filter", ResumePlace.contentFilter) ?? .any
        sort = known(place.sort, "sort", PhotoSort.init(rawValue:)) ?? .initial
    }

    /// What the grid does once the side is listed: the photo highlighted when it is still shown, and the grid scrolled
    /// to where it was. A photo that has gone highlights nothing and opens no loupe; the grid scrolls to where it was.
    /// Only a final's loupe opens again by itself: a final has no editor, while an original's loupe would build one at
    /// launch, before the engine has warmed up (review, 2026-12-10), so an original comes back highlighted on the grid,
    /// one Space or double-click from its loupe.
    struct Landing: Equatable {
        var highlight: String?
        var loupe = false
        var scroll: String?
        /// True: `scroll` goes to the top of the grid's view; false: to its middle.
        var atTop = false
        var note: String?
    }

    func landing(shown keys: [String]) -> Landing {
        var landing = Landing()
        let listed = Set(keys)
        if let photo {
            if listed.contains(photo) {
                landing.highlight = photo
                landing.loupe = loupe && side == .finals
            } else {
                landing.note = "The photo \(photo) is gone; opening the grid where it was"
            }
        }
        if let top, listed.contains(top) {
            (landing.scroll, landing.atTop) = (top, true)
        } else if let highlight = landing.highlight {
            landing.scroll = highlight
        } else if let near = nearest(in: keys) {
            (landing.scroll, landing.atTop) = (near, true)
        }
        return landing
    }

    /// Where the grid was, once what it was showing has gone: by name in the listed order, else by the top photo's
    /// place in the grid's order (another sort's neighbours are not neighbours by name).
    private func nearest(in keys: [String]) -> String? {
        guard !keys.isEmpty else { return nil }
        if sort != .listed, let topIndex { return keys[min(topIndex, keys.count - 1)] }
        return (photo ?? top).flatMap { ResumePlace.nearest($0, in: keys) }
    }


}

/// The tile at the top of a photoshoot's grid, as its scroll position reports it: held by reference and not observed,
/// so scrolling redraws nothing; read only when the place is saved.
@MainActor
final class GridTop {
    var url: URL?
    var key: String?
    /// Its place in the grid's order, whatever the sort.
    var index: Int?

    var anchor: (top: String, index: Int)? {
        guard let key, let index else { return nil }
        return (key, index)
    }
}

/// One wait that a newer request starts over; the action runs once, after the last request has waited `delay`.
@MainActor
final class Debouncer {
    let delay: Duration
    private let action: @MainActor () -> Void
    private(set) var pending: Task<Void, Never>?

    init(delay: Duration, action: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.action = action
    }

    func schedule() {
        pending?.cancel()
        pending = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.action()
        }
    }

    /// Stops the wait; true when one was waiting.
    @discardableResult
    func cancel() -> Bool {
        defer { pending = nil }
        guard let pending else { return false }
        pending.cancel()
        return true
    }
}

/// Where the window is, saved a second after it last moved and when LightTable quits, and the place restored at launch.
@MainActor
final class ResumeTracker {
    static let shared = ResumeTracker(store: .shared, saves: !ArtemisBridge.isHarnessLaunch)
    nonisolated static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.hyperhumans.lighttable", category: "Resume")

    private let store: PreferencesStore
    /// False in a test or check launch: nothing is restored or saved.
    let saves: Bool
    /// The place stored at launch, read once.
    let stored: ResumePlace?
    private(set) var restored = false
    private(set) var place: ResumePlace?
    private var shoot: ShootResume?
    private var pending: (shoot: Photoshoot.ID, state: ShootResume)?
    /// The photoshoot screen's top photo in view, asked only when the place is saved.
    private var anchor: (photoshoot: String, top: () -> (top: String, index: Int)?)?
    private var written: ResumePlace?
    private(set) lazy var saver = Debouncer(delay: delay) { [weak self] in self?.save(now: false) }
    private let delay: Duration
    /// Saves off the main thread; a test passes its own.
    private let write: (ResumePlace, PreferencesStore, Bool) -> Void

    init(store: PreferencesStore, saves: Bool, delay: Duration = .seconds(1),
         write: @escaping (ResumePlace, PreferencesStore, Bool) -> Void = ResumeTracker.defaultWrite) {
        self.store = store
        self.saves = saves
        self.delay = delay
        self.write = write
        stored = ResumePlace.read(store.object(forKey: ResumePlace.preferencesKey))
    }

    nonisolated static func defaultWrite(_ place: ResumePlace, _ store: PreferencesStore, _ now: Bool) {
        if now { return ResumePlace.write(place, to: store) }
        Task.detached(priority: .utility) { ResumePlace.write(place, to: store) }
    }

    // MARK: Restoring

    /// Once, after the library has been read; only while the window is still on its start (nothing has moved it yet).
    func restore(library: Library, navigator: Navigator) async {
        guard !restored else { return }
        guard saves else { return restored = true }
        while library.launching, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        // Cancelled (the window went before the library was read): nothing restored, and nothing marked as restored.
        guard !Task.isCancelled else { return }
        restore(in: ResumeWorld(library: library), navigator: navigator)
    }

    func restore(in world: ResumeWorld, navigator: Navigator) {
        defer { restored = true }
        let (target, notes) = ResumePlace.resolve(stored, in: world)
        for note in notes { Self.log.notice("\(note, privacy: .public)") }
        guard let target, navigator.resume(at: target.screen, scope: target.scope) else { return }
        guard case let .photoshoot(id) = target.screen, let state = target.shoot, let stored else { return }
        // Until its screen has opened at it, the photoshoot's state is the stored one (and so is any save meanwhile).
        pending = (id, state)
        shoot = state
        place = ResumePlace(screen: "photoshoot", persona: stored.persona)
        place?.photoshoot = stored.photoshoot
    }

    /// The photoshoot screen's state to open with, taken once.
    func take(for shoot: Photoshoot.ID) -> ShootResume? {
        guard let pending, pending.shoot == shoot else { return nil }
        self.pending = nil
        return pending.state
    }

    // MARK: Saving

    /// The window moved: a new screen starts with no photoshoot state until its screen reports it.
    func navigated(to base: ResumePlace) {
        guard base != place else { return }
        if base.photoshoot == nil || base.photoshoot != place?.photoshoot { (shoot, anchor, pending) = (nil, nil, nil) }
        place = base
        changed()
    }

    /// Ignored while a restored state waits for its screen to take it (the screen reports its defaults first).
    func photoshootChanged(_ state: ShootResume, photoshoot id: String) {
        guard pending == nil, place?.photoshoot == id, state != shoot else { return }
        shoot = state
        changed()
    }

    func anchor(photoshoot id: String, top: @escaping () -> (top: String, index: Int)?) { anchor = (id, top) }

    /// The place to save now: the screen, its photoshoot's state and the top photo in view.
    var current: ResumePlace? {
        guard let place else { return nil }
        guard var shoot, place.screen == "photoshoot" else { return place }
        if let anchor, anchor.photoshoot == place.photoshoot {
            let found = anchor.top()
            (shoot.top, shoot.topIndex) = (found?.top, found?.index)
        }
        return place.with(shoot)
    }

    /// Something changed, or the grid stopped scrolling: saved a second after the last one.
    func changed() {
        guard saves, restored else { return }
        saver.schedule()
    }

    /// When LightTable quits: a save still waiting is made at once.
    /// Always writes, even a place already handed to a background write that may not have landed yet.
    func flush() {
        saver.cancel()
        save(now: true)
    }

    private func save(now: Bool) {
        guard saves, restored, let place = current, now || place != written else { return }
        written = place
        write(place, store, now)
    }
}
