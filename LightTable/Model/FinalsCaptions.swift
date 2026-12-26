//
//  FinalsCaptions.swift
//  LightTable
//
//  AN1: Finals analysis. A local model writes a short description (one or two sentences) and
//  keywords for each final, when the Mac is idle, so the ⌘F search finds photos by what is in them. The user's own words
//  (typed here, or embedded in the file) always win: a run only fills what is empty or what an earlier run generated.
//  CAP1: kept only in the photoshoot's analysis.json (ShootAnalysis), under the RAW each final
//  was made from; nothing is ever written beside a photo. LightTable's own analysis.json is a rebuildable search cache.
//  SG1: a run no longer writes values. Its description and keywords arrive as suggestions, each
//  accepted, edited or dismissed by him; what earlier runs wrote stays as accepted.
//  V2: Apple Vision's reading of each final is kept in its entry's `vision` block, with
//  or without Apple Intelligence; with it off, Vision's labels arrive as keyword suggestions and there is no caption.
//

import Foundation
import ImageIO
import LightTableKit
import PhotoSense

/// One photo's caption and keywords and where each came from (nil: there is none). SG1: `description` and `keywords` are
/// the accepted values; what a model says since SG1 waits in `suggested` until he answers it. Values a model wrote before
/// SG1 (source `generated`) are read as accepted and never written over.
struct Caption: Equatable, Codable, Sendable {
    enum Source: String, Codable, Sendable { case generated, user }

    var description = ""
    var keywords: [String] = []
    var descriptionSource: Source?
    var keywordsSource: Source?
    /// The describer that generated what is marked generated.
    var model: String?
    var suggested: Suggestions?
    /// V2: Apple Vision's facts (labels, people, sharpness, saliency, aesthetics, text, horizon). Hints only: never
    /// accepted, never his data.
    var vision: VisionRecord?

    var isEmpty: Bool { description.isEmpty && keywords.isEmpty }
}

/// SG1: one suggested value, who made it and when, and what he did with it. Accepted and edited
/// ones are kept so the same model never offers them again; their value then lives in the photo's own field.
struct Suggested<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case suggested, accepted, edited, dismissed }

    var value: Value
    var state = State.suggested
    /// The model (later the Vision version) that made it: a dismissed one is offered again only by another.
    var model: String
    /// ISO 8601.
    var date: String
}

/// SG1: a photo's suggestions, one per field and one per keyword. Flags, crop and level will join as fields of their own.
struct Suggestions: Codable, Equatable, Sendable {
    var description: Suggested<String>?
    var keywords: [Suggested<String>] = []

    init(description: Suggested<String>? = nil, keywords: [Suggested<String>] = []) {
        self.description = description
        self.keywords = keywords
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        description = try container.decodeIfPresent(Suggested<String>.self, forKey: .description)
        keywords = try container.decodeIfPresent([Suggested<String>].self, forKey: .keywords) ?? []
    }

    var isEmpty: Bool { description == nil && keywords.isEmpty }
    var pendingDescription: String? { description?.state == .suggested ? description?.value : nil }
    var pendingKeywords: [String] { keywords.filter { $0.state == .suggested }.map(\.value) }
    var hasPending: Bool { pendingDescription != nil || !pendingKeywords.isEmpty }

    func isFrom(_ model: String) -> Bool {
        description?.model == model || keywords.contains { $0.model == model }
    }
}

/// SG1: which suggestion an answer is for.
enum SuggestionField: Hashable, Sendable {
    case description
    case keyword(String)
}

/// SG1: his answer to a suggestion. Saving an edit counts as accepting it.
enum SuggestionAnswer: Equatable, Sendable {
    case accept
    case edit(String)
    case dismiss
}

extension Caption {
    /// Applies his answer to a pending suggestion; an accepted or edited value becomes his (source `user`). Nothing
    /// happens when that suggestion is not pending.
    mutating func answer(_ field: SuggestionField, _ answer: SuggestionAnswer) {
        guard var all = suggested else { return }
        switch field {
        case .description:
            guard var item = all.description, item.state == .suggested else { return }
            item.state = Self.resolve(answer, value: item.value) { text in
                description = text
                descriptionSource = text.isEmpty ? nil : .user
            }
            all.description = item
        case let .keyword(word):
            guard let at = all.keywords.firstIndex(where: { $0.value == word && $0.state == .suggested }) else { return }
            all.keywords[at].state = Self.resolve(answer, value: word) { text in
                guard let word = CaptionWords.tidied([text]).first else { return }
                if !keywords.contains(word) { keywords.append(word) }
                keywordsSource = .user
            }
        }
        suggested = all
        if descriptionSource != .generated, keywordsSource != .generated { model = nil }
    }

    /// Every pending keyword accepted as it is.
    mutating func acceptAllKeywords() {
        for word in suggested?.pendingKeywords ?? [] { answer(.keyword(word), .accept) }
    }

    /// SG2: every pending keyword dismissed (the Keywords row's ×).
    mutating func dismissAllKeywords() {
        for word in suggested?.pendingKeywords ?? [] { answer(.keyword(word), .dismiss) }
    }

    private static func resolve(_ answer: SuggestionAnswer, value: String, keep: (String) -> Void) -> Suggested<String>.State {
        switch answer {
        case .accept:
            keep(value)
            return .accepted
        case let .edit(text):
            keep(text.trimmingCharacters(in: .whitespacesAndNewlines))
            return .edited
        case .dismiss:
            return .dismissed
        }
    }
}

/// What a describer says of one photo.
struct GeneratedCaption: Equatable, Sendable {
    var description: String
    var keywords: [String]
}

/// The local model, behind a seam so tests never run one.
protocol PhotoDescriber: Sendable {
    /// Names the model and prompt; a new one re-describes what an older one generated (never what the user wrote).
    var model: String { get }
    /// Why the model can't run on this Mac now (Apple Intelligence off, still downloading), or nil.
    func unavailable() async -> String?
    func describe(_ photo: URL) async throws -> GeneratedCaption
}

/// V2: Apple Vision, behind a seam so tests never run it unless they mean to.
protocol VisionReader: Sendable {
    /// A newer one reads again what an older one read.
    var version: Int { get }
    func read(_ photo: URL) async throws -> VisionRecord
}

/// When background work may run.
protocol IdleGate: Sendable {
    /// Returns once the Mac is idle (or the task is cancelled).
    func waitUntilIdle() async
}

/// Why a final could not be analysed or saved, in one sentence.
struct AnalysisProblem: LocalizedError, Equatable {
    let reason: String
    var errorDescription: String? { reason }
}

// MARK: - His words and generated ones

enum FinalAnalysis {
    /// The caption and keywords embedded in the photo (Lightroom writes them into an exported JPEG), read only, as his.
    /// Never read from a file iCloud has not downloaded (that would wait for it).
    static func embedded(_ final: URL) -> Caption {
        guard !LightCraft.isRaw(final), !JSONFile.isDataless(final),
              let source = CGImageSourceCreateWithURL(final as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let xmp = CGImageMetadataCreateXMPData(metadata, nil) as Data?, let reader = SidecarReader.read(xmp) else { return Caption() }
        var caption = Caption()
        caption.description = reader.dc["description"]?.first ?? ""
        caption.keywords = reader.dc["subject"] ?? []
        caption.descriptionSource = caption.description.isEmpty ? nil : .user
        caption.keywordsSource = caption.keywords.isEmpty ? nil : .user
        return caption
    }

    /// The stored values, with his embedded ones over anything generated.
    static func combined(stored: Caption, embedded: Caption) -> Caption {
        var out = stored
        if stored.descriptionSource != .user, !embedded.description.isEmpty {
            out.description = embedded.description
            out.descriptionSource = .user
        }
        if stored.keywordsSource != .user, !embedded.keywords.isEmpty {
            out.keywords = embedded.keywords
            out.keywordsSource = .user
        }
        if out.descriptionSource != .generated, out.keywordsSource != .generated { out.model = nil }
        return out
    }

    /// `stored` with the given values (nil leaves one as it is) from `source`: generated ones never land on his.
    /// Empty is kept empty, with no source, so a later run may fill it.
    static func merged(_ stored: Caption, description: String?, keywords: [String]?, source: Caption.Source, model: String?) -> Caption {
        var out = stored
        var description = description, keywords = keywords
        if source == .generated {
            if stored.descriptionSource == .user { description = nil }
            if stored.keywordsSource == .user { keywords = nil }
        }
        if let text = description?.trimmingCharacters(in: .whitespacesAndNewlines) {
            out.description = text
            out.descriptionSource = text.isEmpty ? nil : source
        }
        // His own words keep their case and number; only generated ones are normalised and capped.
        if let words = keywords.map({ source == .user ? CaptionWords.trimmed($0) : CaptionWords.tidied($0) }) {
            out.keywords = words
            out.keywordsSource = words.isEmpty ? nil : source
        }
        if source == .generated, description != nil || keywords != nil { out.model = model }
        if out.descriptionSource != .generated, out.keywordsSource != .generated { out.model = nil }
        return out
    }
}

// MARK: - Words and search

enum CaptionWords {
    /// Trimmed, no empties, each once (exactly as written), in order: no cap, no case change.
    static func trimmed(_ keywords: [String]) -> [String] {
        var seen = Set<String>()
        return keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Lowercased, trimmed, each once, in order, at most `limit`.
    static func tidied(_ keywords: [String], limit: Int = 20) -> [String] {
        var seen = Set<String>()
        return keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: " ").lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(limit).map { $0 }
    }

    /// Words a search ignores: how a question is asked, not what it asks for. "Me" too: nobody is recognised (AN1).
    static let ignored: Set<String> = [
        "a", "an", "the", "of", "with", "and", "in", "on", "at", "by", "for", "from", "to", "or", "me", "my", "i", "we", "us",
        "photo", "photos", "picture", "pictures", "image", "images", "shot", "shots", "taken", "show", "find", "some", "any", "all",
    ]

    /// One spelling for British and American, and the commonest endings off, so "coloured lights" meets "colorful light".
    static func stem(_ word: String) -> String {
        var w = word.lowercased().replacingOccurrences(of: "colour", with: "color").replacingOccurrences(of: "grey", with: "gray")
        for suffix in ["fully", "ful", "ing", "ed", "es", "s"] where w.count > suffix.count + 3 && w.hasSuffix(suffix) {
            w.removeLast(suffix.count)
            break
        }
        return w
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// What the search looks for: the query's words less the ignored ones, stemmed.
    static func terms(_ query: String) -> [String] {
        words(query).filter { !ignored.contains($0) }.map(stem)
    }

    /// Every term is in the caption or keywords (a stemmed word containing it).
    static func matches(_ caption: Caption, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        let haystack = Set(words(caption.description + " " + caption.keywords.joined(separator: " ")).map(stem))
        return terms.allSatisfy { term in haystack.contains { $0.contains(term) } }
    }
}

// MARK: - The search cache

/// analysis.json in LightTable's own folder: each final's analysis by path, and the final's size and time when read, so a
/// pass only looks again at what changed. CAP1: a cross-shoot search cache only, rebuildable from the photoshoots'
/// analysis.json files; never the source of truth.
struct CaptionIndex: Codable, Equatable {
    struct Entry: Codable, Equatable {
        /// The final's size and time when read.
        var stamp: String
        var caption: Caption
        /// The describer this pass ran with (a new one looks again).
        var model: String
        /// Why it could not be analysed or saved, in one sentence; such a photo is not tried again by the same model.
        var problem: String?
        /// V2: the Vision version this pass ran with (a new one looks again).
        var vision: Int?
    }

    static let fileName = "analysis.json"
    var version = 1
    var photos: [String: Entry] = [:]

    static func stamp(_ final: URL) -> String {
        FileStamp.of(final).map { "\($0.size)@\(Int(($0.modified * 1000).rounded()))" } ?? "-"
    }

    static func load(_ url: URL) -> CaptionIndex {
        guard !JSONFile.isDataless(url), let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(CaptionIndex.self, from: data), index.version == 1 else { return CaptionIndex() }
        return index
    }

    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// The paths whose caption or keywords hold every term, those with a keyword hit first, then by path.
    func search(_ query: String) -> [String] {
        hits(CaptionQuery(text: query)).map(\.path)
    }

    /// SG1: what matches on accepted values first; V4: then what matches once Vision's labels and the text in the photo
    /// are counted (facts, searched whatever `includeSuggestions` says), marked by which; then, with `includeSuggestions`,
    /// what matches only once pending suggestions are counted too, marked `suggested`. Within each, keyword hits first,
    /// then by path. V4: `people` keeps only those Vision counted people in (or none in); unread ones are left out.
    func hits(_ query: CaptionQuery) -> [CaptionHit] {
        let terms = CaptionWords.terms(query.text)
        guard !terms.isEmpty else { return [] }
        return photos.compactMap { path, entry -> (hit: CaptionHit, tier: Int, keyed: Bool)? in
            let caption = entry.caption
            guard query.people.passes(caption.vision?.people) else { return nil }
            if CaptionWords.matches(caption, terms: terms) {
                return (CaptionHit(path: path, suggested: false), 0, CaptionWords.matches(Caption(keywords: caption.keywords), terms: terms))
            }
            let labels = caption.vision?.labels ?? [], text = caption.vision?.text ?? ""
            var facts = caption
            facts.description += " " + text
            facts.keywords += labels
            if CaptionWords.matches(facts, terms: terms) {
                var sceneOnly = caption
                sceneOnly.keywords += labels
                let found: CaptionHit.FoundBy = CaptionWords.matches(sceneOnly, terms: terms) ? .scene : .text
                return (CaptionHit(path: path, suggested: false, found: found), 1, false)
            }
            guard query.includeSuggestions, let pending = caption.suggested, pending.hasPending else { return nil }
            let keywords = facts.keywords + pending.pendingKeywords
            let widened = Caption(description: facts.description + " " + (pending.pendingDescription ?? ""), keywords: keywords)
            guard CaptionWords.matches(widened, terms: terms) else { return nil }
            return (CaptionHit(path: path, suggested: true), 2, CaptionWords.matches(Caption(keywords: keywords), terms: terms))
        }
        .sorted { ($0.tier, $0.keyed ? 0 : 1, $0.hit.path) < ($1.tier, $1.keyed ? 0 : 1, $1.hit.path) }
        .map(\.hit)
    }
}

/// SG1: a ⌘F search. Suggestions are searched too unless switched off; what only they match is marked.
struct CaptionQuery: Equatable, Sendable {
    var text: String
    var includeSuggestions = true
    /// V4: with people in the photo, without, or either.
    var people = PeopleFilter.any
}

/// V4: ⌘F's people filter, by Vision's count of people. A photo Vision has not read passes only `any`.
enum PeopleFilter: String, CaseIterable, Sendable {
    case any, with, without

    func passes(_ people: Int?) -> Bool {
        switch self {
        case .any: true
        case .with: (people ?? 0) > 0
        case .without: people == 0
        }
    }
}

struct CaptionHit: Equatable, Sendable {
    /// V4: an analysis fact that made the hit, beyond his words.
    enum FoundBy: String, Sendable { case scene, text }

    var path: String
    /// Found only through a pending suggestion.
    var suggested: Bool
    /// Found through Vision's labels (`scene`) or the text in the photo (`text`); nil when his words match.
    var found: FoundBy? = nil

    var url: URL { URL(fileURLWithPath: path) }
}

// MARK: - The background run

@MainActor
@Observable
final class FinalsCaptions {
    enum State: Equatable {
        case off
        /// The model can't run now; the sentence says why.
        case waiting(String)
        case working(done: Int, of: Int)
        case finished(described: Int)
    }

    /// The app's own, in LightTable's folder; never started in a harness launch.
    static let shared = FinalsCaptions(indexURL: AppSettings.defaultFolder.appending(path: CaptionIndex.fileName),
                                       describer: AppleDescriber(), vision: AppleVision(), gate: MacIdleGate())

    let indexURL: URL
    private(set) var index: CaptionIndex
    private(set) var state = State.off
    /// Bumped on each change to `index`, for views that show a caption.
    private(set) var revision = 0
    /// Where each final's analysis is kept; the window sets it from the library.
    @ObservationIgnored var places: @MainActor () -> AnalysisPlaces = { AnalysisPlaces() }
    @ObservationIgnored let describer: any PhotoDescriber
    @ObservationIgnored let vision: any VisionReader
    @ObservationIgnored let gate: any IdleGate
    /// Between photos, so a run never takes the Mac over even when idle.
    @ObservationIgnored let pause: Duration
    /// Between passes over every Finals folder, for new finals.
    @ObservationIgnored let interval: Duration
    /// SCAN1: results held for one analysis.json write per photoshoot: written at this many, or this old, whichever first.
    @ObservationIgnored let flushEvery: Int
    @ObservationIgnored let flushAfter: TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var migration: Task<Void, Never>?
    /// SCAN1: set by `cancelPass`; the pass in hand stops after writing what it holds, the loop goes on as before.
    @ObservationIgnored private var cancelRequested = false

    init(indexURL: URL, describer: any PhotoDescriber, vision: any VisionReader, gate: any IdleGate, pause: Duration = .seconds(2),
         interval: Duration = .seconds(600), flushEvery: Int = FinalsWriteBatch.size, flushAfter: TimeInterval = FinalsWriteBatch.maxAge) {
        self.flushEvery = flushEvery
        self.flushAfter = flushAfter
        self.indexURL = indexURL
        self.describer = describer
        self.vision = vision
        self.gate = gate
        self.pause = pause
        self.interval = interval
        index = CaptionIndex.load(indexURL)
    }

    var isRunning: Bool { task != nil }

    /// Runs a pass over every final `places` knows now and again every `interval`, at background priority, until `stop`.
    func start(places: @escaping @MainActor () -> AnalysisPlaces) {
        self.places = places
        guard task == nil else { return }
        task = Task(priority: .background) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pass(places: places())
                try? await Task.sleep(for: self.interval)
            }
        }
    }

    /// Cancels the run; what it has done is kept, and the next start carries on from there.
    func stop() {
        task?.cancel()
        task = nil
        try? index.save(indexURL)
        state = .off
    }

    /// SCAN1: Settings' Cancel: this pass stops once what it holds is written; the next one starts after `interval`, as ever.
    func cancelPass() { cancelRequested = true }

    /// CAP1: AN1's captions.json beside the cache moved into the photoshoots' analysis.json files (AnalysisMigration),
    /// once per launch and only while it is there; the cache is read again after.
    func migrate(places: AnalysisPlaces) async {
        if migration == nil {
            let old = indexURL.deletingLastPathComponent().appending(path: AnalysisMigration.oldFileName), cache = indexURL
            migration = Task { [weak self] in
                guard FileManager.default.fileExists(atPath: old.path) else { return }
                _ = await Task.detached(priority: .background) { AnalysisMigration.run(old: old, cache: cache, places: places) }.value
                guard let self else { return }
                self.index = CaptionIndex.load(cache)
                self.revision += 1
            }
        }
        await migration?.value
    }

    /// Every final in the folders (and one level down, as the photoshoot screen lists them), Collages left out.
    nonisolated static func finals(in folders: [URL]) -> [URL] {
        var seen = Set<String>()
        return folders.flatMap { Originals.list($0.path).files }
            .filter { $0.deletingLastPathComponent().lastPathComponent != Collages.folderName && seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// One pass: each final not yet looked at by this describer and this Vision version (or changed since) is read from
    /// its photoshoot's analysis.json. Once the Mac is idle, Vision reads it where its `vision` block is missing or older,
    /// and the model is asked where its description or keywords are empty or from an older describer; the answers are
    /// saved there, Vision's as facts, the model's as suggestions (SG1), never as values. With the model unable to run,
    /// Vision's labels are the keyword suggestions. The cache is saved as it goes.
    func pass(places: AnalysisPlaces) async {
        let model = describer.model, visionVersion = vision.version
        await indexHistorical(places: places, model: model)
        let known = index.photos
        let (finals, todo, placed) = await Task.detached(priority: .background) {
            let finals = Self.finals(in: places.folders.map(\.finals))
            let todo = finals.filter { final in
                known[final.standardizedFileURL.path].map { $0.model != model || ($0.vision ?? 0) != visionVersion || $0.stamp != CaptionIndex.stamp(final) } ?? true
            }
            return (finals, todo, places.places(todo))
        }.value
        var shoots: [URL: ShootAnalysis?] = [:]
        var done = finals.count - todo.count
        /// Why the model can't run, asked once a pass and only when a final needs it; nil until asked.
        var noModel: String??
        var batch = FinalsWriteBatch()
        cancelRequested = false
        if !Task.isCancelled { state = .working(done: done, of: finals.count) }
        for final in todo {
            if Task.isCancelled || cancelRequested { break }
            if batch.isDue(every: flushEvery, after: flushAfter) { await flush(&batch) }
            guard let place = placed[final], !JSONFile.isDataless(final) else { done += 1; continue }
            if shoots[place.file] == nil {
                let file = place.file
                shoots[place.file] = await Task.detached(priority: .background) { ShootAnalysis.load(file) }.value
            }
            let stored = shoots[place.file]??.entry(final: place.name, raw: place.raw) ?? Caption()
            let embedded = await Task.detached(priority: .background) { FinalAnalysis.embedded(final) }.value
            var entry = CaptionIndex.Entry(stamp: "", caption: FinalAnalysis.combined(stored: stored, embedded: embedded), model: model,
                                           vision: visionVersion)
            let see = Self.needsVision(stored, version: visionVersion)
            var ask = Self.needsModel(entry.caption, model: model), labels = false
            if ask {
                if noModel == nil { noModel = .some(await describer.unavailable()) }
                if case .some(.some) = noModel {
                    ask = false
                    labels = true
                    // Not this describer's yet: the next pass asks again, in case the model can run by then.
                    entry.model = ""
                }
            }
            var queued = false
            if see || ask {
                await gate.waitUntilIdle()
                if Task.isCancelled || cancelRequested { break }
                let describer = describer, vision = vision, ask = ask, labels = labels
                let (seenRead, generatedRead): (Result<VisionRecord?, Error>, Result<GeneratedCaption?, Error>) = await Task.detached(priority: .background) {
                    let seen: Result<VisionRecord?, Error>, generated: Result<GeneratedCaption?, Error>
                    do { seen = .success(see ? try await vision.read(final) : nil) } catch { seen = .failure(error) }
                    do { generated = .success(ask ? try await describer.describe(final) : nil) } catch { generated = .failure(error) }
                    return (seen, generated)
                }.value
                // Each read is recorded on its own: a step that failed is left unstamped, so the next pass tries only that one.
                var seen: VisionRecord?, generated: GeneratedCaption?
                switch seenRead {
                case let .success(value): seen = value
                case let .failure(error): (entry.vision, entry.problem) = (nil, error.localizedDescription)
                }
                switch generatedRead {
                case let .success(value): generated = value
                case let .failure(error): (entry.model, entry.problem) = ("", error.localizedDescription)
                }
                if entry.problem == nil || seen != nil || generated != nil {
                    let (seen, generated) = (seen, generated)
                    let date = ISO8601DateFormatter().string(from: .now)
                    // Written with the rest of its photoshoot's batch; the search cache gets it then, so it is never ahead of the file.
                    entry.stamp = CaptionIndex.stamp(final)
                    batch.add(.init(path: final.standardizedFileURL.path, place: place, entry: entry, stored: stored, embedded: embedded,
                                    change: { Self.analysed($0, seen: seen, generated: generated, labels: labels, embedded: embedded, model: model, date: date) }))
                    queued = true
                }
                if pause > .zero { try? await Task.sleep(for: pause) }
            }
            if !queued {
                entry.stamp = CaptionIndex.stamp(final)
                index.photos[final.standardizedFileURL.path] = entry
                revision += 1
            }
            done += 1
            if Task.isCancelled { break }
            state = .working(done: done, of: finals.count)
            if done % 10 == 0 { try? index.save(indexURL) }
        }
        await flush(&batch)
        try? index.save(indexURL)
        guard !Task.isCancelled else { return }
        if cancelRequested {
            state = .waiting(FinalsCaptionWords.cancelled)
        } else if case let .some(reason?) = noModel {
            state = .waiting(reason)
        } else {
            state = .finished(described: index.photos.values.filter { !$0.caption.isEmpty || $0.caption.suggested?.isEmpty == false }.count)
        }
    }

    /// SCAN1: one coordinated write per photoshoot for what the batch holds, then those finals go into the search cache
    /// (with the file's own caption, or the problem when the file could not be written) and the cache is saved: it is
    /// never ahead of the files, so a quit between writes only means the unwritten finals are looked at again.
    private func flush(_ batch: inout FinalsWriteBatch) async {
        let items = batch.take()
        guard !items.isEmpty else { return }
        let written = await Task.detached(priority: .background) { FinalsWriteBatch.write(items) }.value
        for item in written { index.photos[item.path] = item.entry }
        revision += 1
        try? index.save(indexURL)
    }

    /// V2: Vision has not read it, or an older Vision did.
    nonisolated static func needsVision(_ caption: Caption, version: Int) -> Bool {
        (caption.vision?.visionVersion ?? 0) < version
    }

    /// V2: one run's answers over what is stored. Vision's new reading replaces the old one (keeping keys a newer
    /// LightTable wrote); the model's answer becomes suggestions; with `labels` (the model could not run), Vision's labels
    /// become keyword suggestions instead.
    nonisolated static func analysed(_ stored: Caption, seen: VisionRecord?, generated: GeneratedCaption?, labels: Bool, embedded: Caption,
                                     model: String, date: String) -> Caption {
        var out = stored
        if var seen {
            seen.unknown.merge(stored.vision?.unknown ?? [:]) { new, _ in new }
            out.vision = seen
        }
        if let generated { return suggesting(generated, over: out, embedded: embedded, model: model, date: date) }
        if labels, let seen, let words = seen.labels {
            return suggesting(labels: words, over: out, embedded: embedded, model: "apple-vision-\(seen.visionVersion)", date: date)
        }
        return out
    }

    /// V2: Vision's labels as keyword suggestions, added to those already there (whatever their model or his answer), none
    /// already a keyword and none when the keywords are his. No description is suggested.
    nonisolated static func suggesting(labels: [String], over stored: Caption, embedded: Caption, model: String, date: String) -> Caption {
        let current = FinalAnalysis.combined(stored: stored, embedded: embedded)
        guard current.keywordsSource != .user else { return stored }
        var all = stored.suggested ?? Suggestions()
        for word in CaptionWords.tidied(labels) where !current.keywords.contains(word) && !all.keywords.contains(where: { $0.value == word }) {
            all.keywords.append(Suggested(value: word, model: model, date: date))
        }
        var out = stored
        out.suggested = all.isEmpty ? nil : all
        return out
    }

    /// HE1: every file in the photoshoots' Historical Edits folders, put in the search cache from what is already known
    /// of it (its photoshoot's analysis.json, found by its RAW or its name, and words embedded in it), never from the
    /// model: Analyse Finals is for current finals only. A moved final's entry under its old Finals path, once nothing
    /// is there, is taken out, so the search shows it once, where it is now. 210-A: so is a Historical Edits path with
    /// nothing there any more (moved back, or its photoshoot renamed or moved), unless its photoshoot is one LightTable
    /// knows and can't reach now (a drive away).
    func indexHistorical(places: AnalysisPlaces, model: String) async {
        let known = index.photos
        let gone = await Task.detached(priority: .background) { Self.goneHistorical(Array(known.keys), places: places) }.value
        for path in gone { index.photos[path] = nil }
        if !gone.isEmpty { revision += 1 }
        let found = await Task.detached(priority: .background) { () -> [(path: String, old: String?, entry: CaptionIndex.Entry)] in
            var shoots: [URL: ShootAnalysis?] = [:]
            var out: [(path: String, old: String?, entry: CaptionIndex.Entry)] = []
            for folder in places.folders {
                guard let historical = folder.historical else { continue }
                let files = Originals.list(historical.path).files
                let placed = places.places(files)
                for file in files {
                    let path = file.standardizedFileURL.path, stamp = CaptionIndex.stamp(file)
                    let finalsPath = folder.finals.appending(path: Originals.key(file, in: historical)).standardizedFileURL.path
                    let old = known[finalsPath] != nil && !FileManager.default.fileExists(atPath: finalsPath) ? finalsPath : nil
                    if known[path]?.stamp == stamp, old == nil { continue }
                    guard let place = placed[file], !JSONFile.isDataless(file) else { continue }
                    if shoots[place.file] == nil { shoots[place.file] = ShootAnalysis.load(place.file) }
                    let stored = shoots[place.file]??.entry(final: place.name, raw: place.raw) ?? Caption()
                    let caption = FinalAnalysis.combined(stored: stored, embedded: FinalAnalysis.embedded(file))
                    out.append((path, old, CaptionIndex.Entry(stamp: stamp, caption: caption, model: model)))
                }
            }
            return out
        }.value
        for item in found {
            if let old = item.old { index.photos[old] = nil }
            index.photos[item.path] = item.entry
        }
        if !found.isEmpty { revision += 1 }
    }

    /// 210-A: the cached paths inside a Historical Edits folder whose file is gone, leaving those in a known Historical
    /// Edits folder whose photoshoot folder can't be reached now.
    nonisolated static func goneHistorical(_ paths: [String], places: AnalysisPlaces) -> [String] {
        let marker = "/" + HistoricalEdits.folderName + "/"
        let away = places.folders.compactMap(\.historical)
            .filter { !PhotoshootPlan.isFolder($0.deletingLastPathComponent()) }
            .map { $0.standardizedFileURL.path + "/" }
        return paths.filter { path in
            path.contains(marker) && !FileManager.default.fileExists(atPath: path) && !away.contains { path.hasPrefix($0) }
        }
    }

    /// SG1: the model's answer as suggestions beside what is stored, whose values are left as they are. None for a field
    /// that is his (stored, or embedded in the photo), nor one already its value. What this model suggested before keeps
    /// his answer (so a dismissed one stays dismissed); another model's suggestions give way to this one's.
    nonisolated static func suggesting(_ answer: GeneratedCaption, over stored: Caption, embedded: Caption, model: String, date: String) -> Caption {
        let current = FinalAnalysis.combined(stored: stored, embedded: embedded)
        let old = stored.suggested ?? Suggestions()
        var next = Suggestions()
        if current.descriptionSource != .user {
            let text = answer.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if let same = old.description, same.model == model {
                next.description = same
            } else if !text.isEmpty, text != current.description {
                next.description = Suggested(value: text, model: model, date: date)
            }
        }
        if current.keywordsSource != .user {
            for word in CaptionWords.tidied(answer.keywords) where !current.keywords.contains(word) {
                next.keywords.append(old.keywords.first { $0.value == word && $0.model == model } ?? Suggested(value: word, model: model, date: date))
            }
        }
        var out = stored
        out.suggested = next.isEmpty ? nil : next
        return out
    }

    /// Ask the model when a value is missing, or was generated by another describer, unless this describer has already
    /// made suggestions for the photo; never for a field that is his.
    nonisolated static func needsModel(_ caption: Caption, model: String) -> Bool {
        caption.suggested?.isFrom(model) != true
            && [caption.descriptionSource, caption.keywordsSource].contains { $0 == nil || $0 == .generated && caption.model != model }
    }

    /// What the panel shows: the cache's, else read now from the photoshoot's analysis.json.
    func caption(for final: URL) -> Caption {
        if let cached = index.photos[final.standardizedFileURL.path]?.caption { return cached }
        let place = places().place(of: final)
        let stored = ShootAnalysis.load(place.file)?.entry(final: place.name, raw: place.raw) ?? Caption()
        return FinalAnalysis.combined(stored: stored, embedded: FinalAnalysis.embedded(final))
    }

    /// The user's own description or keywords (nil leaves one as it is), saved as his in the photoshoot's analysis.json:
    /// no later run writes over them.
    func edit(_ final: URL, description: String?, keywords: [String]?) throws {
        try change(final) { FinalAnalysis.merged($0, description: description, keywords: keywords, source: .user, model: nil) }
    }

    /// FINAL-META: his own words for many finals at once, each saved as `edit` saves it (FinalAnalysis.merged, source
    /// user, via FinalMeta.applied), but one coordinated write per analysis.json (FinalsWriteBatch). Answers the problem
    /// of each final that could not be saved, by its standardised path; the search cache takes the rest.
    func edit(_ changes: [(final: URL, description: String?, keywords: [String]?)], mode: FinalMeta.KeywordsMode, places: AnalysisPlaces,
              update: (URL, (inout ShootAnalysis) -> Void) throws -> ShootAnalysis = { try ShootAnalysis.update($0, change: $1) }) -> [String: String] {
        let placed = places.places(changes.map(\.final))
        let items = changes.map { change -> FinalsWriteBatch.Item in
            let embedded = FinalAnalysis.embedded(change.final)
            let place = placed[change.final] ?? places.place(of: change.final)
            let (description, keywords) = (change.description, change.keywords)
            return FinalsWriteBatch.Item(path: change.final.standardizedFileURL.path, place: place,
                                         entry: .init(stamp: CaptionIndex.stamp(change.final), caption: Caption(), model: describer.model),
                                         stored: Caption(), embedded: embedded,
                                         change: { FinalMeta.applied($0, embedded: embedded, description: description, keywords: keywords, mode: mode) })
        }
        var problems: [String: String] = [:]
        for item in FinalsWriteBatch.write(items, update: update) {
            if let problem = item.entry.problem {
                problems[item.path] = problem
            } else {
                index.photos[item.path] = item.entry
            }
        }
        revision += 1
        try? index.save(indexURL)
        return problems
    }

    /// SG1: his answer to one pending suggestion (accept, edit, dismiss), saved in the photoshoot's analysis.json.
    func answer(_ final: URL, _ field: SuggestionField, _ answer: SuggestionAnswer) throws {
        try change(final) { caption in
            var caption = caption
            caption.answer(field, answer)
            return caption
        }
    }

    /// SG1: every pending keyword suggestion accepted as it is.
    func acceptAllKeywords(_ final: URL) throws {
        try change(final) { caption in
            var caption = caption
            caption.acceptAllKeywords()
            return caption
        }
    }

    /// SG2: every pending keyword suggestion dismissed.
    func dismissAllKeywords(_ final: URL) throws {
        try change(final) { caption in
            var caption = caption
            caption.dismissAllKeywords()
            return caption
        }
    }

    private func change(_ final: URL, _ edit: (Caption) -> Caption) throws {
        let place = places().place(of: final)
        let file: ShootAnalysis
        do {
            file = try ShootAnalysis.update(place.file) { file in
                file.set(edit(file.entry(final: place.name, raw: place.raw) ?? Caption()), final: place.name, raw: place.raw)
            }
        } catch {
            throw AnalysisProblem(reason: "It couldn't be saved: \(error.localizedDescription).")
        }
        let caption = FinalAnalysis.combined(stored: file.entry(final: place.name, raw: place.raw) ?? Caption(), embedded: FinalAnalysis.embedded(final))
        index.photos[final.standardizedFileURL.path] = .init(stamp: CaptionIndex.stamp(final), caption: caption, model: describer.model)
        revision += 1
        try? index.save(indexURL)
    }

    /// The finals whose description or keywords match every word of the query that is not a way of asking.
    func search(_ query: String) -> [URL] {
        index.search(query).map { URL(fileURLWithPath: $0) }
    }

    /// SG1: the same search, with suggestions in or out and what only a suggestion matched marked.
    func hits(_ query: CaptionQuery) -> [CaptionHit] {
        index.hits(query)
    }
}

extension Library {
    /// AN1, CAP1: every Finals folder LightTable knows, each photoshoot's (kept in its root) and each gallery's (kept in
    /// the gallery folder's parent, never inside Finals), the examples left out; photoshoots first.
    var analysisPlaces: AnalysisPlaces {
        var seen = Set<String>()
        // FV2: a photoshoot with V2 Finals has its V1 Finals here too, after V2, both kept in its root.
        let shoots = photoshoots.flatMap { shoot -> [AnalysisPlaces.Folder] in
            FinalsVersions.folders(of: shoot.record).enumerated().map { at, finals in
                .init(finals: finals, store: shoot.folder, shoot: shoot.folder, historical: at == 0 ? HistoricalEdits.folder(in: shoot.folder) : nil)
            }
        }
        let galleries = galleries.map { AnalysisPlaces.Folder(finals: $0.folder, store: AnalysisPlaces.store(forGallery: $0.folder), shoot: nil) }
        return AnalysisPlaces(folders: (shoots + galleries).filter { seen.insert(Self.pathKey($0.finals)).inserted })
    }

    /// Where a final found by the search opens: the photoshoot whose Finals folder holds it, else the gallery.
    func opening(final url: URL) -> PhotoPlace? {
        func holds(_ folder: String) -> Bool { Self.key(url, in: folder) != nil }
        if let shoot = photoshoots.first(where: { holds($0.record.finalsPath) }), let key = Self.key(url, in: shoot.record.finalsPath) {
            return (.photoshoot(shoot.id), scope(of: shoot), PhotoReveal(shoot: shoot.id, side: .finals, key: key))
        }
        // HE1: a historical final opens its photoshoot; it is not on the Finals side, so nothing is revealed.
        if let shoot = photoshoot(holdingHistorical: url) { return (.photoshoot(shoot.id), scope(of: shoot), nil) }
        // FV2: a V1 final opens its photoshoot; it is on the V1 tab, so nothing is revealed.
        if let shoot = photoshoots.first(where: { FinalsVersions.v1Folder(finalsPath: $0.record.finalsPath).map { holds($0.path) } ?? false }) {
            return (.photoshoot(shoot.id), scope(of: shoot), nil)
        }
        if let gallery = galleries.first(where: { holds($0.folder.path) }) { return (.gallery(gallery.id, .photos), scope(of: gallery), nil) }
        return nil
    }
}
