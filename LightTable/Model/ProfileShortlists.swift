//
//  ProfileShortlists.swift
//  LightTable
//
//  S-C: the Profile menu's Favourites (starred, in the order starred) and Recent (the last five profiles picked, newest
//  first). Each is ONE key holding an ordered list of profile ids, in preferences.json since SET1 (UserDefaults before,
//  imported once). An id the engine no longer lists is not shown but is kept when the list is written. A stored value
//  that is not a list of strings is kept once beside it, under `<key>.unreadable`, before it is overwritten (the same
//  lesson as the favourite-tools store; PreferencesStore does it). Nothing is ever deleted.
//

import Foundation
import LightTableKit
import Observation

@MainActor
@Observable
final class ProfileShortlists {
    static let favouritesKey = "profileFavourites"
    static let recentKey = "profileRecent"
    static let backupSuffix = PreferencesStore.unreadableSuffix
    static let recentLimit = 5

    @ObservationIgnored private let store: PreferencesStore
    private(set) var favourites: [String]
    private(set) var recent: [String]

    static let shared = ProfileShortlists(store: .shared)

    init(store: PreferencesStore) {
        self.store = store
        favourites = Self.read(Self.favouritesKey, from: store)
        recent = Self.read(Self.recentKey, from: store)
    }

    /// The stored list; a value of another shape reads as empty (its copy is made when the list is next written).
    private static func read(_ key: String, from store: PreferencesStore) -> [String] {
        store.strings(key) ?? []
    }

    private func write(_ list: [String], key: String) { store.set(list, forKey: key) }

    func isFavourite(_ id: String) -> Bool { favourites.contains(id) }

    /// Stars the profile (at the end) or unstars it; ids of profiles not listed now are left where they are.
    func toggleFavourite(_ id: String) {
        guard !id.isEmpty, id != EditSettings.unknownProfile else { return }
        if let index = favourites.firstIndex(of: id) { favourites.remove(at: index) } else { favourites.append(id) }
        write(favourites, key: Self.favouritesKey)
    }

    /// A pick was applied: this profile goes first, once, and only the last five are kept.
    func noteApplied(_ id: String) {
        guard !id.isEmpty, id != EditSettings.unknownProfile else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        write(recent, key: Self.recentKey)
    }

    /// Picks a profile in the session; the Recent list changes only when the pick was applied (never when it is refused).
    @discardableResult
    func pick(_ id: String, in session: EditSession) -> Bool {
        let applied = session.pickProfile(id)
        if applied { noteApplied(id) }
        return applied
    }

    /// The shown entries: the stored ids the engine lists now, in stored order.
    func favouriteChoices(in profiles: [ProfileChoice]) -> [ProfileChoice] { Self.shown(favourites, in: profiles) }
    func recentChoices(in profiles: [ProfileChoice]) -> [ProfileChoice] { Self.shown(recent, in: profiles) }

    private static func shown(_ ids: [String], in profiles: [ProfileChoice]) -> [ProfileChoice] {
        ids.compactMap { id in profiles.first { $0.id == id } }
    }
}
