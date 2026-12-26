//
//  FinalsWriteBatch.swift
//  LightTable
//
//  SCAN1: the Finals analysis pass used to rewrite a photoshoot's whole analysis.json (a coordinated, atomic replace) for
//  every final it looked at, which kept the Mac busy and iCloud churning. Results now wait here and go out together, one
//  write per photoshoot, every `size` finals or `maxAge` seconds, and always when the pass ends or is cancelled.
//

import Foundation

struct FinalsWriteBatch {
    static let size = 25
    static let maxAge: TimeInterval = 30

    struct Item {
        var path: String
        var place: AnalysisPlace
        var entry: CaptionIndex.Entry
        /// What was read from the file when the final was looked at; kept when the file can't be written.
        var stored: Caption
        var embedded: Caption
        var change: @Sendable (Caption) -> Caption
    }

    private(set) var items: [Item] = []
    private var oldest: Date?

    var isEmpty: Bool { items.isEmpty }

    mutating func add(_ item: Item, now: Date = .now) {
        if items.isEmpty { oldest = now }
        items.append(item)
    }

    func isDue(every size: Int, after maxAge: TimeInterval, now: Date = .now) -> Bool {
        guard let oldest else { return false }
        return items.count >= size || now.timeIntervalSince(oldest) >= maxAge
    }

    mutating func take() -> [Item] {
        defer { items = []; oldest = nil }
        return items
    }

    /// One `update` per photoshoot file, each final's change applied to the caption the file holds now (compare-before-write
    /// stays inside `update`: a batch that changes nothing writes nothing). The returned items carry the caption the search
    /// cache should hold; a file that can't be written (a newer LightTable's, still downloading) leaves its finals with the
    /// caption they would have had and the reason, so the search has them.
    static func write(_ items: [Item], update: (URL, (inout ShootAnalysis) -> Void) throws -> ShootAnalysis = { try ShootAnalysis.update($0, change: $1) }) -> [Item] {
        var out: [Item] = []
        for group in Dictionary(grouping: items, by: { $0.place.file.path }).sorted(by: { $0.key < $1.key }).map(\.value) {
            do {
                let file = try update(group[0].place.file) { shoot in
                    for item in group {
                        shoot.set(item.change(shoot.entry(final: item.place.name, raw: item.place.raw) ?? Caption()), final: item.place.name, raw: item.place.raw)
                    }
                }
                for var item in group {
                    item.entry.caption = FinalAnalysis.combined(stored: file.entry(final: item.place.name, raw: item.place.raw) ?? Caption(), embedded: item.embedded)
                    out.append(item)
                }
            } catch {
                for var item in group {
                    item.entry.caption = FinalAnalysis.combined(stored: item.change(item.stored), embedded: item.embedded)
                    item.entry.problem = error.localizedDescription
                    out.append(item)
                }
            }
        }
        return out
    }
}

enum FinalsCaptionWords {
    /// Placeholder wording (SCAN1).
    static let cancelled = "Stopped. Analysis carries on the next time the Mac is idle."
    static let cancel = "Cancel"

    /// Settings' line and Cancel while a pass is working; nil otherwise.
    static func progress(_ state: FinalsCaptions.State) -> String? {
        guard case let .working(done, total) = state else { return nil }
        return progress(done: done, of: total)
    }

    static func progress(done: Int, of total: Int) -> String { "Analysing photos: \(done) of \(total)" }
}
