//
//  FilmstripFilter.swift
//  LightTable
//
//  FILTER1: the edit screen's filmstrip filter. Pure: it reads only the facts handed to it (the grid's in-memory picks,
//  ratings, edited set and finals match), never a file. The loupe evaluates it once when the filter changes or the loupe
//  opens and keeps that set of matching keys, so a rating or a pick made meanwhile never makes the strip jump.
//

import Foundation

struct FilmstripFilter: Equatable {
    enum Edited: Equatable { case any, edited, notEdited }

    /// Only the photos selected for editing (picks.json's stage; the app's own wording stays on the control).
    var picksOnly = false
    /// 0 is off; otherwise this many quality stars and above.
    var minQuality = 0
    var edited = Edited.any
    var notExportedOnly = false
    /// DK3: only originals picked for Final Selection with no final yet.
    var uneditedPicksOnly = false
    /// BATCH3A: only the originals still undecided (no stars, not Rejected, not picked), offered in
    /// decision mode.
    var undecidedOnly = false

    struct Facts: Equatable {
        var picked = false
        var quality = 0
        var edited = false
        var notExported = false
        var uneditedPick = false
        var undecided = false
    }

    var isActive: Bool { self != FilmstripFilter() }

    func passes(_ facts: Facts) -> Bool {
        if picksOnly, !facts.picked { return false }
        if uneditedPicksOnly, !facts.uneditedPick { return false }
        if undecidedOnly, !facts.undecided { return false }
        if facts.quality < minQuality { return false }
        switch edited {
        case .any: break
        case .edited: if !facts.edited { return false }
        case .notEdited: if facts.edited { return false }
        }
        return !notExportedOnly || facts.notExported
    }

    /// The keys that pass now; nil when the filter is off (every photo shows).
    func matching(keys: [String], facts: (String) -> Facts) -> Set<String>? {
        isActive ? Set(keys.filter { passes(facts($0)) }) : nil
    }

    /// The strip's photos: those that match, and always the current one, in their natural order. REJ-2: never a `hidden`
    /// one (Rejected while the loupe is open).
    static func visible(matching: Set<String>?, keys: [String], current: Int, hidden: Set<String> = []) -> [Int] {
        keys.indices.filter { !hidden.contains(keys[$0]) && ($0 == current || matching?.contains(keys[$0]) ?? true) }
    }

    /// The offset of the next (direction > 0) or previous (< 0) matching photo from `current`; nil at an edge or when none
    /// matches that way. A `hidden` photo is passed over.
    static func offset(from current: Int, direction: Int, matching: Set<String>?, keys: [String], hidden: Set<String> = []) -> Int? {
        let step = direction < 0 ? -1 : 1
        var index = current + step
        while keys.indices.contains(index) {
            if !hidden.contains(keys[index]), matching?.contains(keys[index]) ?? true { return index - current }
            index += step
        }
        return nil
    }

    /// "12 of 40": the photos in the strip of those in the list.
    static func countText(shown: Int, total: Int) -> String { "\(shown) of \(total)" }
}
