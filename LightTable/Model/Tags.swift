//
//  Tags.swift
//  LightTable
//
//  Tags say what kind of shoot a gallery is (Wedding, Portrait, Editorial…). None are built in: suggestions come from
//  the tags the user's galleries already have. Two tags that differ only in case or accents are the same tag, and the
//  first spelling met is the one shown. Home filters by tags, client and a search box together (HomeFilter).
//

import Foundation

enum Tags {
    /// The form two tags are compared in.
    static func key(_ tag: String) -> String {
        tag.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Trimmed, inner runs of spaces made one, and nil when nothing is left. Commas end a tag, so none survive.
    static func normalised(_ tag: String) -> String? {
        let words = tag.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// Normalised, with repeats (by `key`) dropped, keeping the first spelling and the order.
    static func cleaned(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.compactMap(normalised).filter { seen.insert(key($0)).inserted }
    }

    static func adding(_ tag: String, to tags: [String]) -> [String] { cleaned(tags + [tag]) }

    static func removing(_ tag: String, from tags: [String]) -> [String] { tags.filter { key($0) != key(tag) } }

    /// Every tag in use, with how many of `tagLists` carry it, most used first, then by name.
    static func counts(_ tagLists: [[String]]) -> [(tag: String, count: Int)] {
        var spelling: [String: String] = [:]
        var count: [String: Int] = [:]
        for tags in tagLists {
            for tag in cleaned(tags) {
                let k = key(tag)
                if spelling[k] == nil { spelling[k] = tag }
                count[k, default: 0] += 1
            }
        }
        return count.map { (tag: spelling[$0.key]!, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
    }

    /// Tags from `known` (most used first) worth offering for what has been typed: those starting with it first, then
    /// those with a word starting with it, never one the gallery already has. Nothing typed offers the most used.
    static func suggestions(for typed: String, known: [(tag: String, count: Int)], excluding current: [String], limit: Int = 6) -> [String] {
        let have = Set(current.map(key))
        let candidates = known.map(\.tag).filter { !have.contains(key($0)) }
        let q = key(normalised(typed) ?? "")
        guard !q.isEmpty else { return Array(candidates.prefix(limit)) }
        let starts = candidates.filter { key($0).hasPrefix(q) }
        let words = candidates.filter { tag in
            !key(tag).hasPrefix(q) && key(tag).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(q) }
        }
        return Array((starts + words).prefix(limit))
    }
}

/// What a gallery or a photoshoot shows of itself to Home's filters.
struct GalleryFacts {
    var name: String
    var client: Client?
    var tags: [String]
    /// The persona it is under; nil leaves the persona filter out.
    var scope: PersonaScope?
    /// Whether at least one backup copy is verified: nil for a gallery outside any photoshoot, or when no backup
    /// destination is set up.
    var backedUp: Bool?
    /// A photoshoot's number of galleries; nil for a gallery.
    var galleries: Int?
    /// Alpha 58: a photoshoot's category and sub-group, nil for none (and for a gallery).
    var category: String?
    var subgroup: String?
    /// LT-PHOTOSHOOT-RENAME: a photoshoot's earlier names, which the search also finds.
    var aliases: [String] = []

    init(name: String, client: Client?, tags: [String], scope: PersonaScope? = nil, backedUp: Bool? = nil, galleries: Int? = nil,
         category: String? = nil, subgroup: String? = nil, aliases: [String] = []) {
        self.aliases = aliases
        self.name = name
        self.client = client
        self.tags = tags
        self.scope = scope
        self.backedUp = backedUp
        self.galleries = galleries
        self.category = category
        self.subgroup = subgroup
    }
}

extension Gallery {
    var facts: GalleryFacts { GalleryFacts(name: name, client: client, tags: tags) }
}

/// Home's filter row: persona (alpha 34: across the whole library, or the persona on screen), client, backup state,
/// with or without a gallery, tags and the search box, all applied together.
struct HomeFilter: Equatable {
    var client: ClientFilter = .all
    /// Tag keys (Tags.key) chosen in the chip row.
    var tags: Set<String> = []
    /// With two or more chips chosen: true shows galleries that have every one, false those with any.
    var matchAll = false
    var search = ""
    var persona: PersonaFilter = .onScreen
    var backup: BackupFilter = .all
    var gallery: GalleryPresence = .all
    /// Alpha 58: photoshoots only; a gallery always passes.
    var category: CategoryFilter = .all

    var isActive: Bool { persona != .onScreen || narrows }
    /// Whether anything but the persona filter is set, so fewer than the persona's (or the library's) items show.
    var narrows: Bool { client != .all || !tags.isEmpty || !searchWords.isEmpty || backup != .all || gallery != .all || category != .all }

    private var searchWords: [String] {
        Tags.key(search).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func passes(_ facts: GalleryFacts) -> Bool { passes(facts, onScreen: nil) }

    /// `onScreen` is the persona Home is showing; without it the persona filter is left out.
    func passes(_ facts: GalleryFacts, onScreen: PersonaScope?) -> Bool {
        passesAllButTags(facts, onScreen: onScreen) && passesTags(facts)
    }

    func passesAllButTags(_ facts: GalleryFacts, onScreen: PersonaScope? = nil) -> Bool {
        passesPersona(facts, onScreen: onScreen) && passesClient(facts) && passesSearch(facts) && passesBackup(facts) && passesGallery(facts)
            && passesCategory(facts)
    }

    func passesCategory(_ facts: GalleryFacts) -> Bool {
        guard facts.galleries != nil else { return true }
        switch category {
        case .all: return true
        case .none: return facts.category == nil
        case let .named(key): return facts.category.map(Tags.key) == key
        }
    }

    func passesPersona(_ facts: GalleryFacts, onScreen: PersonaScope?) -> Bool {
        guard let scope = facts.scope else { return true }
        switch persona {
        case .onScreen: return onScreen.map { $0 == scope } ?? true
        case .all: return true
        case let .only(chosen): return scope == chosen
        }
    }

    func passesBackup(_ facts: GalleryFacts) -> Bool {
        switch backup {
        case .all: true
        case .backedUp: facts.backedUp == true
        case .notYet: facts.backedUp == false
        }
    }

    func passesGallery(_ facts: GalleryFacts) -> Bool {
        switch gallery {
        case .all: true
        case .with: (facts.galleries ?? 1) > 0
        case .without: facts.galleries == 0
        }
    }

    func passesClient(_ facts: GalleryFacts) -> Bool {
        switch client {
        case .all: true
        case .none: facts.client == nil
        case let .client(id): facts.client?.id == id
        }
    }

    func passesTags(_ facts: GalleryFacts) -> Bool {
        guard !tags.isEmpty else { return true }
        let has = Set(facts.tags.map(Tags.key))
        return matchAll ? tags.isSubset(of: has) : !tags.isDisjoint(with: has)
    }

    /// Every word typed must appear in the name, the client's name, a tag or (a photoshoot) an earlier name.
    func passesSearch(_ facts: GalleryFacts) -> Bool {
        let words = searchWords
        guard !words.isEmpty else { return true }
        let haystack = Tags.key(([facts.name, facts.client?.name ?? ""] + facts.tags + facts.aliases).joined(separator: " "))
        return words.allSatisfy(haystack.contains)
    }

    /// The chips' counts: items that pass every filter but the tags and carry each tag, so a count says what
    /// choosing that chip would add.
    static func chipCounts(_ facts: [GalleryFacts], filter: HomeFilter, onScreen: PersonaScope? = nil) -> [(tag: String, count: Int)] {
        Tags.counts(facts.filter { filter.passesAllButTags($0, onScreen: onScreen) }.map(\.tags))
    }
}

/// Which galleries the home screen shows, by client.
enum ClientFilter: Hashable {
    case all, none
    case client(String)
}

/// Whose items Home shows: the persona on screen (the default, so Home is as before), every persona's, or one other's.
enum PersonaFilter: Hashable { case onScreen, all, only(PersonaScope) }

/// Offered only once a backup destination is set up.
enum BackupFilter: Hashable { case all, backedUp, notYet }

/// Photoshoots with at least one gallery (and every gallery), or photoshoots with none.
enum GalleryPresence: Hashable { case all, with, without }
