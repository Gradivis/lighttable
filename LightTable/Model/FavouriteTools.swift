//
//  FavouriteTools.swift
//  LightTable
//
//  Favourite tools: the editing panel's groups and panels a star has picked, shown again in a
//  Favourites section under Presets while the original stays in its home panel. Only the ordered list of keys
//  (LightroomLayout.Group.key) lives here, in the app's own settings, never in a sidecar or photoshoot file. A key no
//  panel knows (a control set that changed) is ignored when reading and kept when writing, so nothing is migrated.
//

import Foundation

struct Favourites: Equatable {
    private(set) var keys: [String]

    init(keys: [String] = []) { self.keys = keys }

    func isStarred(_ key: String) -> Bool { keys.contains(key) }

    /// A panel is starred when every one of its groups is.
    func isStarred(_ panel: LightroomLayout.Panel) -> Bool {
        !panel.groups.isEmpty && panel.groups.allSatisfy { isStarred($0.key) }
    }

    mutating func toggle(_ key: String) {
        if isStarred(key) { keys.removeAll { $0 == key } } else { keys.append(key) }
    }

    /// Starring a panel adds its groups not yet starred, in the panel's order; starring it again takes all of them out.
    mutating func toggle(_ panel: LightroomLayout.Panel) {
        if isStarred(panel) {
            let own = Set(panel.groupKeys)
            keys.removeAll { own.contains($0) }
        } else {
            for key in panel.groupKeys where !isStarred(key) { keys.append(key) }
        }
    }

    /// Moves a favourite one place among the `visible` ones (the keys the panels know), leaving unknown keys where they are.
    mutating func move(_ key: String, by step: Int, visible: [String]) {
        guard let at = visible.firstIndex(of: key), visible.indices.contains(at + step),
              let from = keys.firstIndex(of: key), let to = keys.firstIndex(of: visible[at + step]) else { return }
        keys.swapAt(from, to)
    }

    /// Drag: the dragged favourite takes the place of the one it is dropped on.
    mutating func move(_ key: String, onto target: String) {
        guard key != target, let from = keys.firstIndex(of: key), let to = keys.firstIndex(of: target) else { return }
        keys.remove(at: from)
        keys.insert(key, at: to)
    }
}

struct FavouritesStore {
    /// The UserDefaults key it was kept under before SET1 (imported once from there).
    static let key = "LightTable.favouriteTools"
    static let backupKey = "LightTable.favouriteTools.unreadable"
    /// SET1: preferences.json's key, a plain list of group keys.
    static let preferencesKey = "favouriteTools"

    var load: () throws -> Any?
    var save: (String) throws -> Void
    /// Keeps a stored value this build cannot read (another build's shape) before the first write replaces it.
    var keepUnreadable: (Any) throws -> Void = { _ in }

    /// The list in the JSON text the store is given; nil when it isn't one.
    static func keys(fromText text: String) -> [String]? {
        text.data(using: .utf8).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }

    /// The stored list (JSON text, or a list as preferences.json holds it); anything unreadable is an empty list.
    var favourites: Favourites { Favourites(keys: Self.list((try? load()) ?? nil) ?? []) }

    private static func list(_ stored: Any?) -> [String]? {
        if let keys = stored as? [String] { return keys }
        return (stored as? String).flatMap(keys(fromText:))
    }

    private var readable: Bool {
        guard let stored = (try? load()) ?? nil else { return true }
        return Self.list(stored) != nil
    }

    /// An unreadable stored value is copied to a backup key first (once, never over an earlier backup), then replaced,
    /// so a newer build's list is never lost to an older build's first star.
    func write(_ favourites: Favourites) {
        if !readable, let stored = (try? load()) ?? nil { try? keepUnreadable(stored) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(favourites.keys), let text = String(data: data, encoding: .utf8) else { return }
        try? save(text)
    }

    /// SET1: in preferences.json, which keeps a value of another shape beside (`favouriteTools.unreadable`) itself.
    static var standard: FavouritesStore { preferences(.shared) }

    static func preferences(_ store: PreferencesStore) -> FavouritesStore {
        FavouritesStore(load: { store.object(forKey: preferencesKey) },
                        save: { text in if let keys = keys(fromText: text) { store.set(keys, forKey: preferencesKey) } })
    }
}
