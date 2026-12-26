//
//  Categories.swift
//  LightTable
//
//  Alpha 58: photoshoot categories. Each persona keeps its own list in personas.json, each
//  category with its own sub-groups; until the list is first changed it is the seed for that persona (11 for a client
//  persona, the IL press gallery's tabs for Intrepid Libertine) and nothing is written. A photoshoot names its category,
//  and optionally a sub-group inside it, in photoshoot.json's `category`, beside its Type (`kind`).
//

import Foundation

/// One entry of a persona's list.
struct PersonaCategory: Codable, Hashable, Identifiable {
    /// The name's key (Tags.key). Written for entries LightTable makes, so personas.json's writer matches them by it and
    /// keeps keys it doesn't know; an entry read without one is written without one (matched by position, as any
    /// id-less list entry is), so its other keys survive too.
    var id: String
    var name: String
    var subgroups: [String] = []
    /// Review fix: whether the entry has an `id` on disk; a synthesised one is never written.
    private var idStored = true

    private enum CodingKeys: String, CodingKey { case id, name, subgroups }

    init(_ name: String, subgroups: [String] = []) {
        id = Tags.key(name)
        self.name = name
        self.subgroups = subgroups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        idStored = c.contains(.id)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Tags.key(name)
        subgroups = try c.decodeIfPresent([String].self, forKey: .subgroups) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if idStored { try c.encode(id, forKey: .id) }
        try c.encode(name, forKey: .name)
        try c.encode(subgroups, forKey: .subgroups)
    }
}

struct CategoryRefusal: Error, Equatable {
    let message: String
}

enum PhotoshootCategories {
    static let clientSeed = ["Wedding", "Engagement", "Family", "Portrait", "Couples", "Maternity", "Headshots", "Event", "Boudoir",
                             "Small Business", "Collaboration"]
    /// Read from the press gallery's own set list: its tab labels, in order.
    static let libertineSeed = ["Wild and Natural", "Fine Art and Form", "Nova Nights", "Myth and Ritual",
                                "Profiles + Extras"]
    static let noSubgroup = "No Sub-group"
    static let maxLength = 60

    static func isLibertine(_ persona: Persona) -> Bool {
        ["il", "intrepidlibertine", "intrepid-libertine"].contains(persona.id)
            || [persona.name, persona.businessName].contains { Tags.key($0).contains("intrepid libertine") }
            || persona.server.siteAddress.lowercased().contains("intrepidlibertine.com")
    }

    static func seed(for persona: Persona) -> [PersonaCategory] {
        (isLibertine(persona) ? libertineSeed : clientSeed).map { PersonaCategory($0) }
    }

    /// The name as kept: trimmed, inner runs of spaces made one. A line break or other control character is refused
    /// rather than folded into a space.
    static func cleaned(_ typed: String) -> Result<String, CategoryRefusal> {
        if typed.unicodeScalars.contains(where: { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }) {
            return .failure(CategoryRefusal(message: "A name can't hold a line break or a control character."))
        }
        let name = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if name.isEmpty { return .failure(CategoryRefusal(message: "Type a name first.")) }
        if name.count > maxLength { return .failure(CategoryRefusal(message: "Keep the name to \(maxLength) characters.")) }
        return .success(name)
    }

    /// The list with the category added, and the name to use: one already there (compared without case or accents)
    /// is chosen as it is spelt, never added twice.
    static func adding(_ typed: String, to list: [PersonaCategory]) -> Result<(list: [PersonaCategory], name: String), CategoryRefusal> {
        cleaned(typed).map { name in
            if let found = list.first(where: { Tags.key($0.name) == Tags.key(name) }) { return (list, found.name) }
            return (list + [PersonaCategory(name)], name)
        }
    }

    static func addingSubgroup(_ typed: String, to category: String, in list: [PersonaCategory]) -> Result<(list: [PersonaCategory], name: String), CategoryRefusal> {
        guard let at = list.firstIndex(where: { Tags.key($0.name) == Tags.key(category) }) else {
            return .failure(CategoryRefusal(message: "\u{201C}\(category)\u{201D} isn't in this persona's categories, so the sub-group wasn't added."))
        }
        return cleaned(typed).map { name in
            if let found = list[at].subgroups.first(where: { Tags.key($0) == Tags.key(name) }) { return (list, found) }
            var list = list
            list[at].subgroups.append(name)
            return (list, name)
        }
    }

    /// The photoshoots in groups by sub-group: the category's own sub-groups in its order (matched without case), then
    /// any others by name, then those with none. Empty groups are left out; the order inside a group is kept.
    static func grouped(_ shoots: [Photoshoot], order: [String]) -> [(title: String, shoots: [Photoshoot])] {
        var groups: [String: (title: String, shoots: [Photoshoot])] = [:]
        var none: [Photoshoot] = []
        for shoot in shoots {
            guard let sub = shoot.record.category?.subgroup else { none.append(shoot); continue }
            let key = Tags.key(sub)
            let title = order.first { Tags.key($0) == key } ?? groups[key]?.title ?? sub
            groups[key, default: (title, [])].shoots.append(shoot)
        }
        let ordered = order.map(Tags.key)
        let listed = ordered.compactMap { groups[$0] }
        let others = groups.filter { !ordered.contains($0.key) }.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return listed + others + (none.isEmpty ? [] : [(noSubgroup, none)])
    }
}

extension Persona {
    var categoryList: [PersonaCategory] { categories ?? PhotoshootCategories.seed(for: self) }
}

extension PersonaRegistry {
    /// Why this persona's list can't be changed now, or nil.
    func categoryRefusal(_ persona: Persona) -> CategoryRefusal? {
        if paused { return CategoryRefusal(message: SettingsLocation.paused) }
        if notReady { return CategoryRefusal(message: "LightTable is still reading your settings (personas.json may still be downloading from iCloud), so nothing was added. Try again in a moment.") }
        if !writable { return CategoryRefusal(message: "personas.json can't be read, or a newer LightTable wrote it, so it was left as it is and nothing was added.") }
        if persona.categoriesUnreadable {
            return CategoryRefusal(message: "This persona's categories in personas.json are of a kind LightTable can't read (another tool's), so they were left as they are and nothing was added.")
        }
        return nil
    }

    private func changeCategories(of personaID: String,
                                  _ change: ([PersonaCategory]) -> Result<(list: [PersonaCategory], name: String), CategoryRefusal>) -> Result<String, CategoryRefusal> {
        guard var persona = persona(personaID) else { return .failure(CategoryRefusal(message: "That persona isn't in LightTable any more.")) }
        if let refusal = categoryRefusal(persona) { return .failure(refusal) }
        return change(persona.categoryList).map { changed in
            // The seed is written out whole with the first change, so the list on disk is the one shown.
            if persona.categoryList != changed.list {
                persona.categories = changed.list
                update(persona)
            }
            return changed.name
        }
    }

    /// Alpha 58: adds a category to the persona's list (saved in personas.json), or finds the one already there; the
    /// name to use, or why nothing changed.
    func addCategory(_ typed: String, to personaID: String) -> Result<String, CategoryRefusal> {
        changeCategories(of: personaID) { PhotoshootCategories.adding(typed, to: $0) }
    }

    func addSubgroup(_ typed: String, to category: String, of personaID: String) -> Result<String, CategoryRefusal> {
        changeCategories(of: personaID) { PhotoshootCategories.addingSubgroup(typed, to: category, in: $0) }
    }
}

/// Alpha 58: every label of the slice, in one place (the vocabulary guard: Photoshoot is the word).
enum CategoryWords {
    static let category = "Category"
    static let subgroup = "Sub-group"
    static let all = "All Categories"
    static let none = "No Category"
    static let noSubgroup = PhotoshootCategories.noSubgroup
    static let newCategory = "New Category\u{2026}"
    static let newSubgroup = "New Sub-group\u{2026}"
    static let view = "View"
    static let allPhotoshoots = "All Photoshoots"
    static let bySubgroup = "By Sub-group"
    static let photoshootsOnly = "Categories belong to photoshoots: choose one on the Photoshoots page"
    static let add = "Add"
    static let menuWidth: CGFloat = 170
}

/// Home's Category menu: every photoshoot, those with none, or one category (by its key).
enum CategoryFilter: Hashable {
    case all, none
    case named(String)
}
