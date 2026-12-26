//
//  BulkEdit.swift
//  LightTable
//
//  BE1 (rule B): several photos selected in a photoshoot, their data edited together. Opening
//  snapshots each photo's caption, keywords, stars and content flags; a field whose photos agree shows that value, else
//  Mixed. Saving writes only the fields changed here, to every selected photo, through the existing write paths
//  (Library.mark for picks.json, FinalsCaptions.edit for analysis.json), and only to photos whose changed fields still
//  hold their snapshot value: one changed underneath (the idle analysis pass, another Mac) is skipped and reported,
//  never written over. One save gives one undo, which puts every photo back the same careful way.
//

import Foundation

/// One photo's bulk-editable data. Caption and keywords are nil where there are none to edit (an original).
struct BulkFields: Equatable, Sendable {
    var caption: String?
    var keywords: [String]?
    var rating: Int?
    var content: Set<String>?

    var isEmpty: Bool { self == BulkFields() }
}

/// What a field shows over the selection.
enum BulkShown<Value: Equatable>: Equatable {
    case agreed(Value)
    case mixed

    init(_ values: [Value]) {
        guard let first = values.first else { self = .mixed; return }
        self = values.allSatisfy { $0 == first } ? .agreed(first) : .mixed
    }
}

/// A keyword over the selection: on every photo, or on some (`partial`, shown as a partial chip).
struct BulkKeyword: Equatable {
    var word: String
    var count: Int
    var partial: Bool
}

/// The pure part: the snapshot, the edits made, what each field shows and what each photo would be written.
struct BulkEditor: Equatable {
    /// Each photo's values when the bulk edit opened, by its picks key.
    private(set) var snapshot: [String: BulkFields]
    private(set) var caption: String?
    private(set) var rating: Int?
    private(set) var content: [ContentFlag: Bool] = [:]
    private(set) var added: [String] = []
    private(set) var removed: Set<String> = []

    init(snapshot: [String: BulkFields]) { self.snapshot = snapshot }

    var hasChanges: Bool { caption != nil || rating != nil || !content.isEmpty || !added.isEmpty || !removed.isEmpty }

    // MARK: Shown

    private var captioned: [BulkFields] { snapshot.keys.sorted().compactMap { snapshot[$0] }.filter { $0.caption != nil } }

    /// Nil when no selected photo has a caption to edit (originals).
    var shownCaption: BulkShown<String>? {
        if let caption { return .agreed(caption) }
        let values = captioned.compactMap(\.caption)
        return values.isEmpty ? nil : BulkShown(values)
    }

    var shownRating: BulkShown<Int> { rating.map { .agreed($0) } ?? BulkShown(snapshot.values.map { $0.rating ?? 0 }) }

    func shownContent(_ flag: ContentFlag) -> BulkShown<Bool> {
        content[flag].map { .agreed($0) } ?? BulkShown(snapshot.values.map { $0.content?.contains(flag.rawValue) == true })
    }

    /// Every keyword on any photo (first seen first), with how many photos carry it once the edits are made.
    var shownKeywords: [BulkKeyword] {
        let photos = captioned
        var order: [String] = []
        var counts: [String: Int] = [:]
        for photo in photos {
            for word in keywords(photo.keywords ?? []) {
                if counts[word] == nil { order.append(word) }
                counts[word, default: 0] += 1
            }
        }
        return order.map { BulkKeyword(word: $0, count: counts[$0] ?? 0, partial: (counts[$0] ?? 0) < photos.count) }
    }

    // MARK: Edits

    /// Takes these photos' values as they are now, keeping every edit not saved yet (after an Undo wrote them).
    mutating func refresh(_ fresh: [String: BulkFields]) { snapshot.merge(fresh) { _, now in now } }

    mutating func setCaption(_ text: String) { caption = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    mutating func setRating(_ stars: Int) { rating = max(0, min(5, stars)) }
    mutating func setContent(_ flag: ContentFlag, _ on: Bool) { content[flag] = on }

    /// Adds the words to every photo's own keywords (each photo keeps its others).
    mutating func addKeywords(_ words: [String]) {
        for word in CaptionWords.tidied(words, limit: .max) {
            removed.remove(word)
            if !added.contains(word) { added.append(word) }
        }
    }

    /// Takes the words off every photo that has them (each photo keeps its others).
    mutating func removeKeywords(_ words: [String]) {
        for word in CaptionWords.tidied(words, limit: .max) {
            added.removeAll { $0 == word }
            removed.insert(word)
        }
    }

    private func keywords(_ own: [String]) -> [String] {
        CaptionWords.tidied(own.filter { !removed.contains($0) } + added.filter { !own.contains($0) })
    }

    // MARK: What is written

    /// Per photo, the changed fields only, as each was in the snapshot and as it would be written; a photo whose
    /// changed fields already hold the new value is left out.
    var changes: [String: BulkChange] {
        snapshot.reduce(into: [:]) { out, item in
            let (key, old) = item
            var change = BulkChange()
            if let caption, let was = old.caption, was != caption {
                change.from.caption = was
                change.to.caption = caption
            }
            if !added.isEmpty || !removed.isEmpty, let was = old.keywords {
                let now = keywords(was)
                if now != was { change.from.keywords = was; change.to.keywords = now }
            }
            if let rating, (old.rating ?? 0) != rating {
                change.from.rating = old.rating ?? 0
                change.to.rating = rating
            }
            if !content.isEmpty {
                let was = old.content ?? []
                var now = was
                for (flag, on) in content {
                    if on { now.insert(flag.rawValue) } else { now.remove(flag.rawValue) }
                }
                if now != was { change.from.content = was; change.to.content = now }
            }
            if !change.to.isEmpty { out[key] = change }
        }
    }
}

/// One photo's changed fields: as they must still be, and what they become. Fields not changed are nil in both.
struct BulkChange: Equatable, Sendable {
    var from = BulkFields()
    var to = BulkFields()

    var reversed: BulkChange { BulkChange(from: to, to: from) }
}

/// What a save (or its undo) did.
struct BulkReport: Equatable {
    /// Photos written, by key.
    var written: Set<String> = []
    /// Photos left as they are because a changed field no longer held its snapshot value (or couldn't be read).
    var changedUnderneath: Set<String> = []
    /// Writes that failed, one sentence each.
    var failures: [String] = []
    /// Puts every written photo back; nil when nothing was written.
    var undo: BulkUndo?
}

/// One bulk edit's undo: one step for every photo it wrote, itself compare-and-set against what the edit wrote.
struct BulkUndo: Equatable {
    let changes: [String: BulkChange]
}

/// BE1's one door to the captions and keywords in a photoshoot's analysis.json. SG1 (suggested and accepted states)
/// changes the format behind FinalsAnalysisStore: only this adapter needs to follow it. The field is the stored
/// (accepted) value; words embedded in the photo and suggestions are not part of it.
@MainActor
struct BulkCaptionAdapter {
    let captions: FinalsCaptions

    /// Nil while analysis.json can't be read (still downloading, from a newer LightTable).
    func read(_ final: URL) -> (caption: String, keywords: [String])? {
        stored([final])[final].map { ($0.description, $0.keywords) }
    }

    /// Nil leaves that one as it is; what is written is his (`source: user`), as the Info panel's edit is.
    func write(_ final: URL, caption: String?, keywords: [String]?) throws {
        try captions.edit(final, description: caption, keywords: keywords)
    }

    /// BE2: whether the photo has a suggestion waiting for an answer in that field, read from analysis.json now.
    func hasPending(_ final: URL, _ field: BulkSuggestionField) -> Bool {
        pending([final])[field]?.contains(final) == true
    }

    /// SELECT-FREEZE: hasPending for every photo at once, the selection's places and analysis.json files read once.
    func pending(_ finals: [URL]) -> [BulkSuggestionField: Set<URL>] {
        var out: [BulkSuggestionField: Set<URL>] = [:]
        for (final, caption) in stored(finals) {
            guard let suggested = caption.suggested else { continue }
            if suggested.pendingDescription != nil { out[.description, default: []].insert(final) }
            if !suggested.pendingKeywords.isEmpty { out[.keywords, default: []].insert(final) }
        }
        return out
    }

    /// BE2: the field's pending suggestion accepted or dismissed, as the single photo's ✓ / Accept all and × do.
    func answer(_ final: URL, _ field: BulkSuggestionField, accept: Bool) throws {
        switch field {
        case .description: try captions.answer(final, .description, accept ? .accept : .dismiss)
        case .keywords: try accept ? captions.acceptAllKeywords(final) : captions.dismissAllKeywords(final)
        }
    }

    /// Each photo's stored caption, a photo whose analysis.json can't be read left out. SELECT-FREEZE: the places are
    /// found in one pass (each photoshoot's finals.json and originals.json read once, not once per photo) and each
    /// analysis.json is loaded once; done per photo, a select-all of a large photoshoot froze the window for seconds.
    func stored(_ finals: [URL]) -> [URL: Caption] {
        let places = captions.places().places(finals)
        var files: [URL: ShootAnalysis?] = [:]
        var out: [URL: Caption] = [:]
        for final in finals {
            guard let place = places[final] else { continue }
            if files.index(forKey: place.file) == nil { files[place.file] = .some(ShootAnalysis.load(place.file)) }
            guard let file = files[place.file] ?? nil else { continue }
            out[final] = file.entry(final: place.name, raw: place.raw) ?? Caption()
        }
        return out
    }
}

/// BE2: a field whose suggestions are answered across the selection.
enum BulkSuggestionField: CaseIterable, Hashable {
    case description, keywords
}

/// A bulk edit over photos of one side of a photoshoot, open from snapshot to save.
@MainActor
struct BulkEditSession {
    let shoot: Photoshoot
    let side: PhotoshootSide
    /// Each photo's file, by its picks key.
    let files: [String: URL]
    let library: Library
    /// Finals only: captions and keywords are edited too.
    let analysis: BulkCaptionAdapter?
    var editor: BulkEditor
    /// Photos left out of the edit because their analysis.json couldn't be read when it opened, for the panel to say.
    private(set) var unreadable: Set<String> = []

    /// `folder` is the side's folder the keys are made in (the Originals or Finals folder).
    init(photos: [URL], in folder: URL, side: PhotoshootSide, shoot: Photoshoot, library: Library, analysis: BulkCaptionAdapter?) {
        self.shoot = shoot
        self.side = side
        self.library = library
        self.analysis = side == .finals ? analysis : nil
        files = Dictionary(photos.map { (Originals.key($0, in: folder), $0) }) { first, _ in first }
        editor = BulkEditor(snapshot: [:])
        let snapshot = current(files.keys)
        editor = BulkEditor(snapshot: snapshot)
        unreadable = Set(files.keys).subtracting(snapshot.keys)
    }

    /// The photos' values now: stars and flags from the library's picks, caption and keywords from analysis.json. A
    /// photo whose analysis.json can't be read is left out. SELECT-FREEZE: read for all the keys at once, not per photo.
    private func current(_ keys: some Sequence<String>) -> [String: BulkFields] {
        let urls = keys.compactMap { key in files[key].map { (key, $0) } }
        let (ratings, content) = (library.ratings(side, of: shoot), library.content(side, of: shoot))
        let stored = analysis?.stored(urls.map { $0.1 })
        var out: [String: BulkFields] = [:]
        for (key, url) in urls {
            var fields = BulkFields(rating: ratings[key] ?? 0, content: content[key] ?? [])
            if let stored {
                guard let caption = stored[url] else { continue }
                fields.caption = caption.description
                fields.keywords = caption.keywords
            }
            out[key] = fields
        }
        return out
    }

    /// Reads these photos again into the edit's starting values; the edits not saved yet stay.
    mutating func refresh(_ keys: Set<String>) {
        editor.refresh(current(keys))
    }

    /// Writes the edits; the report carries their undo.
    func save() async -> BulkReport { await Self.apply(editor.changes, session: self) }

    /// The bulk edit's one undo step.
    func undo(_ undo: BulkUndo) async -> BulkReport { await Self.apply(undo.changes.mapValues(\.reversed), session: self) }

    private static func apply(_ changes: [String: BulkChange], session: BulkEditSession) async -> BulkReport {
        var report = BulkReport()
        guard !changes.isEmpty else { return report }
        guard session.library.picksReady(session.shoot) else {
            report.changedUnderneath = Set(changes.keys)
            report.failures.append("picks.json hasn't been read yet, so nothing was saved.")
            return report
        }
        var ready: [String: BulkChange] = [:]
        let current = session.current(changes.keys)
        for (key, change) in changes {
            guard let now = current[key], holds(now, change.from) else {
                report.changedUnderneath.insert(key)
                continue
            }
            ready[key] = change
        }
        var failed = Set<String>()
        var tasks: [(Set<String>, Task<Void, Error>)] = []
        for (stars, keys) in Dictionary(grouping: ready.keys, by: { ready[$0]?.to.rating }) {
            guard let stars else { continue }
            tasks.append((Set(keys), session.library.mark(Set(keys), .rating(stars), side: session.side, in: session.shoot)))
        }
        for flag in ContentFlag.allCases {
            for on in [true, false] {
                let keys = ready.filter { _, change in
                    guard let from = change.from.content, let to = change.to.content else { return false }
                    return from.contains(flag.rawValue) != on && to.contains(flag.rawValue) == on
                }.map(\.key)
                if keys.isEmpty { continue }
                tasks.append((Set(keys), session.library.mark(Set(keys), .content(flag, on), side: session.side, in: session.shoot)))
            }
        }
        if let analysis = session.analysis {
            for (key, change) in ready.sorted(by: { $0.key < $1.key }) where change.to.caption != nil || change.to.keywords != nil {
                guard let url = session.files[key] else { continue }
                do {
                    try analysis.write(url, caption: change.to.caption, keywords: change.to.keywords)
                } catch {
                    failed.insert(key)
                    report.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        for (keys, task) in tasks {
            do { try await task.value } catch {
                failed.formUnion(keys)
                report.failures.append(error.localizedDescription)
            }
        }
        report.written = Set(ready.keys).subtracting(failed)
        let done = ready.filter { report.written.contains($0.key) }
        if !done.isEmpty { report.undo = BulkUndo(changes: done) }
        return report
    }

    /// Every changed field still holds the value it is changed from.
    private static func holds(_ now: BulkFields, _ from: BulkFields) -> Bool {
        (from.caption == nil || now.caption == from.caption)
            && (from.keywords == nil || now.keywords == from.keywords)
            && (from.rating == nil || now.rating == from.rating)
            && (from.content == nil || now.content == from.content)
    }
}
