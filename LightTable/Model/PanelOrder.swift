//
//  PanelOrder.swift
//  LightTable
//
//  Reorderable edit panel: the sections of the editing panel, and the controls inside each group of
//  a section, can be put in his own order. The order is kept in preferences.json under `panelOrder` as a list of section
//  ids and, per group key, a list of control ids. It is only ever applied over the Lightroom table's default order, so a
//  control or section added later lands beside its default neighbours, an id the catalogue no longer has is dropped, a
//  repeated id counts once (the first), and a missing or damaged value is the default order.
//

import Foundation

enum PanelOrder {
    static let preferencesKey = "panelOrder"

    /// What is kept: section ids in his order, and per group key (`LightroomLayout.Group.key`) its control ids in his order.
    struct Saved: Codable, Equatable {
        var panels: [String] = []
        var items: [String: [String]] = [:]

        init() {}

        /// The value as the file holds it; nil for anything that is not a dictionary. Entries of another shape are skipped.
        init?(json: Any?) {
            guard let dictionary = json as? [String: Any] else { return nil }
            panels = (dictionary["panels"] as? [Any])?.compactMap { $0 as? String } ?? []
            let groups = dictionary["items"] as? [String: Any] ?? [:]
            items = groups.compactMapValues { ($0 as? [Any])?.compactMap { $0 as? String } }
        }

        var json: [String: Any] { ["panels": panels, "items": items] }
    }

    /// What a drag carries: a control within its group, or a whole section.
    enum Drag: Equatable {
        case item(group: String, id: String)
        case panel(id: String)

        private static let separator: Character = "|"

        var payload: String {
            switch self {
            case let .item(group, id): "item|\(group)|\(id)"
            case let .panel(id): "panel|\(id)"
            }
        }

        init?(payload: String) {
            let parts = payload.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 3, parts[0] == "item" { self = .item(group: parts[1], id: parts[2]) }
            else if parts.count == 2, parts[0] == "panel" { self = .panel(id: parts[1]) }
            else { return nil }
        }
    }

    /// 2: Detail moved directly under Basic by default. A value kept without a version is older.
    static let currentVersion = 2

    /// A saved section order from before version 2 with Detail put directly under Basic; one without both is unchanged.
    static func detailUnderBasic(_ panels: [String]) -> [String] {
        guard panels.contains("detail"), let basic = panels.firstIndex(of: "basic") else { return panels }
        var out = panels.filter { $0 != "detail" }
        out.insert("detail", at: (out.firstIndex(of: "basic") ?? basic) + 1)
        return out
    }

    static func load(from store: PreferencesStore) -> Saved {
        let raw = store.object(forKey: preferencesKey)
        guard var saved = Saved(json: raw) else { return Saved() }
        let version = (raw as? [String: Any])?["version"] as? Int ?? 1
        if version < currentVersion { saved.panels = detailUnderBasic(saved.panels) }
        return saved
    }

    static func save(_ saved: Saved, to store: PreferencesStore) {
        store.set(saved.json.merging(["version": currentVersion]) { first, _ in first }, forKey: preferencesKey)
    }

    /// `defaults` in `saved`'s order. Saved ids not in `defaults` are dropped, repeats keep their first place, and an id
    /// `saved` lacks goes just after the nearest default neighbour before it (else just before the nearest one after it).
    static func merged(saved: [String], defaults: [String]) -> [String] {
        let known = Set(defaults)
        var placed = Set<String>()
        var out = saved.filter { known.contains($0) && placed.insert($0).inserted }
        for (index, id) in defaults.enumerated() where !placed.contains(id) {
            if let before = defaults[..<index].last(where: { placed.contains($0) }), let at = out.firstIndex(of: before) {
                out.insert(id, at: at + 1)
            } else if let after = defaults[(index + 1)...].first(where: { placed.contains($0) }), let at = out.firstIndex(of: after) {
                out.insert(id, at: at)
            } else {
                out.append(id)
            }
            placed.insert(id)
        }
        return out
    }

    /// The panels in his order: the sections, and the controls of each group.
    static func apply(_ saved: Saved, to panels: [LightroomLayout.Panel]) -> [LightroomLayout.Panel] {
        let byID = Dictionary(panels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return merged(saved: saved.panels, defaults: panels.map(\.id)).compactMap { byID[$0] }.map { panel in
            var ordered = panel
            ordered.groups = panel.groups.map { group in
                var part = group
                if let ids = saved.items[group.key] { part.ids = merged(saved: ids, defaults: group.ids) }
                return part
            }
            return ordered
        }
    }

    /// `id` taken out of `list` and put where `target` is (after it when moving down, before it when moving up).
    /// Unchanged when either is not in the list.
    static func moved(_ id: String, onto target: String, in list: [String]) -> [String] {
        guard id != target, let from = list.firstIndex(of: id), let to = list.firstIndex(of: target) else { return list }
        var out = list
        out.remove(at: from)
        out.insert(id, at: to)
        return out
    }

    /// `saved` after a section is dropped onto another; `panels` is what is shown now, which becomes the saved order.
    static func movedPanel(_ id: String, onto target: String, in saved: Saved, panels: [LightroomLayout.Panel]) -> Saved {
        var out = saved
        out.panels = moved(id, onto: target, in: panels.map(\.id))
        return out
    }

    /// `saved` after a control is dropped onto another control of the same group (`key`); any other drop changes nothing.
    static func movedItem(_ id: String, onto target: String, group key: String, in saved: Saved,
                          panels: [LightroomLayout.Panel]) -> Saved {
        guard let group = panels.flatMap(\.groups).first(where: { $0.key == key }), group.ids.contains(id), group.ids.contains(target) else { return saved }
        var out = saved
        out.items[key] = moved(id, onto: target, in: group.ids)
        return out
    }
}
