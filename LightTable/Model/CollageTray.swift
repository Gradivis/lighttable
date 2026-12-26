//
//  CollageTray.swift
//  LightTable
//
//  COL-M3: the collage tray. Add to Collage on any photoshoot's Finals grid puts the
//  finals here; the Collages view offers them as its first set of sources and starts a collage from them when it opens.
//  Kept in preferences.json under `collageTray` (`{"version": 1, "items": [{"photoshoot", "final"}]}`), so it lasts
//  across photoshoots and launches. Only names are kept, never a file: a final that has gone stays listed, dimmed, until
//  it is removed or the tray cleared.
//

import CollageKit
import Foundation

@MainActor @Observable
final class CollageTray {
    static let shared = CollageTray(store: .shared)
    nonisolated static let preferencesKey = "collageTray"
    nonisolated static let currentVersion = 1

    @ObservationIgnored private let store: PreferencesStore
    private(set) var items: [CollageSource]
    /// False when the stored tray is from a newer LightTable or of unknown version: it reads as empty and changes last
    /// until LightTable quits, never written over it.
    @ObservationIgnored let writable: Bool

    init(store: PreferencesStore) {
        self.store = store
        let stored = store.object(forKey: Self.preferencesKey)
        writable = Self.isWritable(stored)
        items = writable ? Self.items(from: stored) : []
    }

    /// Adds the finals not in the tray yet, in the order given, after those already there.
    func add(_ sources: [CollageSource]) {
        var next = items
        for source in sources where !next.contains(source) { next.append(source) }
        change(next)
    }

    /// The JPEG finals among files of a photoshoot's Finals grid, by their path in its Finals folder, in the order given.
    nonisolated static func sources(_ files: [URL], photoshoot: String, finalsFolder: URL) -> [CollageSource] {
        files.filter(CollageFiles.isFinal).map { CollageSource(photoshoot: photoshoot, final: Originals.key($0, in: finalsFolder)) }
    }

    func remove(_ source: CollageSource) { change(items.filter { $0 != source }) }

    func clear() { change([]) }

    private func change(_ next: [CollageSource]) {
        guard next != items else { return }
        items = next
        guard writable else { return }
        store.set(Self.encoded(next, over: store.object(forKey: Self.preferencesKey)), forKey: Self.preferencesKey)
    }

    // MARK: The stored form

    nonisolated static func isWritable(_ value: Any?) -> Bool {
        guard let object = value as? [String: Any] else { return true }
        return JSONFile.refusal(object, name: PreferencesStore.fileName, current: currentVersion) == nil
    }

    /// The tray's finals as stored, each once; an entry of another shape is skipped.
    nonisolated static func items(from value: Any?) -> [CollageSource] {
        let entries = (value as? [String: Any])?["items"] as? [Any] ?? []
        var out: [CollageSource] = []
        for case let source? in entries.map(source) where !out.contains(source) { out.append(source) }
        return out
    }

    nonisolated private static func source(_ entry: Any) -> CollageSource? {
        guard let entry = entry as? [String: Any], let photoshoot = entry["photoshoot"] as? String, let final = entry["final"] as? String,
              !photoshoot.isEmpty, !final.isEmpty else { return nil }
        return CollageSource(photoshoot: photoshoot, final: final)
    }

    /// Written over what is stored, so keys this version does not know stay, at the top and in each entry kept.
    nonisolated static func encoded(_ items: [CollageSource], over old: Any?) -> [String: Any] {
        var out = old as? [String: Any] ?? [:]
        let oldEntries = (out["items"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        out["version"] = currentVersion
        out["items"] = items.map { item -> [String: Any] in
            let kept = oldEntries.first { source($0) == item } ?? [:]
            return kept.merging(["photoshoot": item.photoshoot, "final": item.final]) { $1 }
        }
        return out
    }

    // MARK: What the Collages view can use

    enum Availability: Equatable {
        case ready(URL)
        /// Its photoshoot is not offered here (another persona's, archived, an example, or no longer listed).
        case notOffered
        /// Its file is no longer in the photoshoot's Finals folder.
        case gone
    }

    nonisolated static func availability(of source: CollageSource, in shoots: [Photoshoot]) -> Availability {
        guard let url = CollageFiles.url(of: source, in: shoots) else { return .notOffered }
        return FileManager.default.fileExists(atPath: url.path) ? .ready(url) : .gone
    }

    /// The tray's finals that can go into a collage here, in the tray's order.
    nonisolated static func usable(_ items: [CollageSource], in shoots: [Photoshoot]) -> [CollageSource] {
        items.filter { if case .ready = availability(of: $0, in: shoots) { true } else { false } }
    }

    /// A new collage from the tray: the first layout with room for every usable final (up to the largest), filled in order.
    nonisolated static func document(from items: [CollageSource], in shoots: [Photoshoot]) -> CollageDocument? {
        let usable = usable(items, in: shoots)
        guard !usable.isEmpty,
              let layout = CollageLayout.all.first(where: { $0.cells.count >= usable.count }) ?? CollageLayout.all.max(by: { $0.cells.count < $1.cells.count })
        else { return nil }
        var document = CollageDocument(layout: layout)
        for (index, source) in usable.prefix(document.sources.count).enumerated() { document.place(source, at: index) }
        return document
    }
}

enum CollageTrayWords {
    static let add = "Add to Collage"
    static let tray = "Collage Tray"
    static let clear = "Clear Tray"
    static let remove = "Remove from Tray"
    static let empty = "The tray is empty. Add to Collage on a photoshoot's Finals grid puts finals here."
    static let gone = "No longer in its Finals folder. Remove it from the tray."
    static let notOffered = "Its photoshoot is not offered here: another persona's, archived, an example, or no longer listed."

    static func trayItem(count: Int) -> String { count == 0 ? tray : "\(tray) (\(count))" }
}
