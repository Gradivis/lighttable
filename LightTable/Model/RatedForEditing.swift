//
//  RatedForEditing.swift
//  LightTable
//
//  SCAN1: "anything that has been imported and marked 4 or 5 stars should also be selected for editing".
//  "Selected for editing" is the Originals pick (picks.json, stage `editing`). Two ways in, both only ever adding:
//  a new 3 to 5 star rating (208-E5; 4 or 5 until then) selects the original (Library.mark, so every rating path), and the first time a photoshoot is opened
//  its originals already rated 4 or 5 are selected, once (Library.sweepRatedForEditing). Lowering a rating never takes a selection off.
//

import Foundation

enum RatedForEditing {
    /// The first-open catch-up's stars (existing ratings): 4 and 5 only, so old 3 star photos are not swept in.
    static let stars = 4...5
    /// 208-E5: a new rating selects from 3,
    /// as decision mode's 3 to 5 do, so no one has to rate and then pick.
    static let newRatingStars = Keepers.stars

    /// Of `names` rated now by `change`, those the rating selects: a 3, 4 or 5 on the Originals, the switch on, not selected yet.
    static func newlySelected(_ names: Set<String>, change: PhotoChange, side: PhotoshootSide, picks: Set<String>, on: Bool) -> Set<String> {
        guard on, side == .originals, case let .rating(rating) = change, newRatingStars.contains(rating) else { return [] }
        return names.subtracting(picks)
    }

    /// The catch-up's candidates: listed originals rated 4 or 5 and not selected yet (so the count is what it will change).
    static func candidates(keys: [String], ratings: [String: Int], picks: Set<String>) -> Set<String> {
        Set(keys.filter { stars.contains(ratings[$0] ?? 0) && !picks.contains($0) })
    }

    // PLACEHOLDER WORDING: The user to change.
    static let undoName = "Select for Editing"
    static func notice(_ count: Int) -> String { "\(count) photo\(count == 1 ? "" : "s") rated 4 or 5 selected for editing." }
    static let undo = "Undo"
}
