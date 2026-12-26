//
//  ShownList.swift
//  LightTable
//
//  PERF-184: the photoshoot grid's list (filter, marks, culling hints, sort), worked out once for each change of what it
//  reads. A selection change reads it dozens of times in one screen update; each read used to key every photo again.
//

import Foundation

struct ShownInputs: Equatable {
    var files: [URL]
    var folder: URL
    var filter: OriginalsFilter
    var picks: Set<String>
    var flags: Set<String>
    var notExported: Set<String>
    var ratings: [String: Int]
    var content: [String: Set<String>]
    /// The keys whose webshop record is licensed (`WebshopRules.isLicensed`).
    var licensed: Set<String>
    var pending: Set<URL>
    var marksFilter: PhotoMarksFilter
    var cullFilter: CullFilter
    var cullMarks: CullMarks
    var cullHints: Bool
    var photoSort: PhotoSort
    var scores: [String: Float]
    /// DK3: the keys the Unedited Picks filter shows (`UneditedPicks.keys`).
    var uneditedPicks: Set<String> = []
    /// CULL1: the originals picked for Final Selection (P), for the Culled Photoshoot and Decide Later tabs.
    var picked: Set<String> = []
}

enum ShownList {
    static func compute(_ i: ShownInputs) -> [URL] {
        let folder = i.folder
        let missing = OriginalsFilter.missingShown(i.filter, i.files, in: folder, picks: i.picks, flags: i.flags).map { folder.appending(path: $0) }
        let marked = (i.filter.apply(i.files, in: folder, picks: i.picks, flags: i.flags, notExported: i.notExported, ratings: i.ratings, picked: i.picked) + missing)
            .filter { url in
                let key = Originals.key(url, in: folder)
                return i.marksFilter.passes(rating: i.ratings[key] ?? 0, content: i.content[key] ?? [],
                                            licensed: i.licensed.contains(key), suggestions: i.pending.contains(url),
                                            uneditedPick: i.uneditedPicks.contains(key))
            }
        let culled = i.cullFilter.apply(marked, marks: i.cullMarks, key: { Originals.key($0, in: folder) }, enabled: i.cullHints)
        return i.photoSort.sorted(culled) { i.scores[Originals.key($0, in: folder)] }
    }
}

/// Holds the last list and what it was worked out from; a read with the same inputs returns it as it is.
final class ShownMemo {
    private var last: (inputs: ShownInputs, shown: [URL])?
    private(set) var computed = 0

    func shown(_ inputs: ShownInputs) -> [URL] {
        if let last, last.inputs == inputs { return last.shown }
        computed += 1
        let shown = ShownList.compute(inputs)
        last = (inputs, shown)
        return shown
    }
}
