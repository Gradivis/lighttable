//
//  FinalsAnalysisStore.swift
//  LightTable
//
//  CAP1: where Finals analysis lives. One analysis.json per photoshoot, in its root beside
//  photoshoot.json, finals.json, originals.json and picks.json, so it travels with the shoot in iCloud. Each final's
//  description and keywords are listed under the RAW it was made from, named as originals.json records it (file name and
//  capture time), never by path, so moves and renames keep it. A gallery with no photoshoot keeps its file in the gallery
//  folder's parent, never inside a Finals folder. Nothing is ever written beside a photo, and no XMP at all.
//

import Foundation
import PhotoSense

/// The RAW a final was made from, as originals.json records it: its file name and the camera's capture time.
struct RawIdentity: Codable, Hashable, Sendable {
    var name: String
    var captured: String?

    /// Each final's RAW by the final's name, from finals.json (LightTable's export record, else the finals watcher's
    /// matching) and originals.json. A recorded original originals.json no longer lists keeps its file name.
    /// FV2: `finals` picks the record of that Finals folder (V2 Finals has its own); with nil, every Finals folder's,
    /// V2's winning a name both have.
    static func byFinal(in shoot: URL, finals: URL? = nil) -> [String: RawIdentity] {
        let v2 = shoot.appending(path: FinalsVersions.v2, directoryHint: .isDirectory)
        let records = finals.map { [FinalsRecord.read(in: shoot, finals: $0)] } ?? [FinalsRecord.read(in: shoot), FinalsRecord.read(in: shoot, finals: v2)]
        let originals = OriginalsIndex.read(in: shoot)
        var sources: [String: String] = [:]
        for contents in records {
            sources.merge(contents.matching?.matched ?? [:]) { $1 }
            for (name, record) in contents.records { sources[name] = record.original }
        }
        return sources.mapValues { key in
            let entry = originals[key]
            return RawIdentity(name: entry?.name ?? (key as NSString).lastPathComponent, captured: entry?.captured)
        }
    }
}

/// A photoshoot's analysis.json: `{"version": 1, "photos": {<key>: {"raw": {...}, "finals": {<final name>: <caption>}}}}`.
/// The key is `raw:<RAW name> <capture time>`, or `final:<final name>` for a final whose RAW is not known.
/// SG1: a caption may carry `"suggested": {"description": {"value", "state", "model", "date"}, "keywords": [<same>, ...]}`,
/// kept apart from its accepted values; files without it read as before, still version 1.
/// V3: an original's own facts sit beside its finals, under its RAW's key: `"side": "original", "vision": {...}`.
struct ShootAnalysis: Codable, Equatable, Sendable {
    struct Photo: Codable, Equatable, Sendable {
        /// V3: `side` when `vision` is the RAW's own reading (the cull's hints), not a final's.
        static let originalSide = "original"

        var raw: RawIdentity?
        var finals: [String: Caption] = [:]
        var side: String?
        var vision: VisionRecord?

        init(raw: RawIdentity? = nil, finals: [String: Caption] = [:]) {
            self.raw = raw
            self.finals = finals
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            raw = try container.decodeIfPresent(RawIdentity.self, forKey: .raw)
            finals = try container.decodeIfPresent([String: Caption].self, forKey: .finals) ?? [:]
            side = try container.decodeIfPresent(String.self, forKey: .side)
            vision = try container.decodeIfPresent(VisionRecord.self, forKey: .vision)
        }
    }

    static let fileName = "analysis.json"
    static let version = 1
    var photos: [String: Photo] = [:]

    init(photos: [String: Photo] = [:]) { self.photos = photos }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        photos = try container.decodeIfPresent([String: Photo].self, forKey: .photos) ?? [:]
    }

    static func key(raw: RawIdentity?, final name: String) -> String {
        guard let raw else { return "final:\(name)" }
        return "raw:\(raw.name)" + (raw.captured.map { " \($0)" } ?? "")
    }

    /// The final's entry under its RAW, else wherever it was listed before its RAW was known.
    func entry(final name: String, raw: RawIdentity?) -> Caption? {
        photos[Self.key(raw: raw, final: name)]?.finals[name] ?? photos.keys.sorted().lazy.compactMap { photos[$0]?.finals[name] }.first
    }

    /// Lists the final under its RAW (or itself), and nowhere else.
    mutating func set(_ caption: Caption, final name: String, raw: RawIdentity?) {
        let key = Self.key(raw: raw, final: name)
        for other in Array(photos.keys) where other != key && photos[other]?.finals[name] != nil {
            photos[other]?.finals[name] = nil
            if photos[other]?.finals.isEmpty == true, photos[other]?.vision == nil { photos[other] = nil }
        }
        photos[key, default: Photo(raw: raw)].finals[name] = caption
    }

    /// Empty when there is none; nil while it is still downloading from iCloud, from a newer LightTable or unreadable.
    static func load(_ url: URL) -> ShootAnalysis? {
        if JSONFile.stillDownloading(url) { return nil }
        var json: [String: Any]?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { json = JSONFile.read($0) }
        guard let json else { return JSONFile.isBlank(url) ? ShootAnalysis() : nil }
        guard JSONFile.refusal(json, name: fileName, current: version) == nil,
              let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(ShootAnalysis.self, from: data)
    }

    /// Read, change, write by coordinated, atomic replace (JSONFile.write): keys this version doesn't know are kept, and
    /// a file from a newer LightTable, still downloading or unreadable is refused and left as it is. Returns the file as
    /// written (or as it was, when the change changed nothing).
    @discardableResult
    static func update(_ url: URL, change: (inout ShootAnalysis) -> Void) throws -> ShootAnalysis {
        var result = ShootAnalysis()
        do {
            try JSONFile.write(url, version: version) { old in
                var value = ShootAnalysis()
                if !old.isEmpty {
                    guard let decoded = try? JSONDecoder().decode(ShootAnalysis.self, from: JSONSerialization.data(withJSONObject: old)) else {
                        throw JSONFile.Unreadable(name: fileName)
                    }
                    value = decoded
                }
                let before = value
                change(&value)
                result = value
                if value == before, !old.isEmpty { throw JSONFile.Unchanged() }
                let new = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
                let known = try JSONSerialization.jsonObject(with: JSONEncoder().encode(before))
                return JSONFile.keepingUnknown(new, old: old, known: known) as? [String: Any] ?? new
            }
        } catch is JSONFile.Unchanged {}
        return result
    }
}

/// Where one final's analysis is kept: the analysis.json, the final's file name, and its RAW when known.
struct AnalysisPlace: Equatable, Sendable {
    var file: URL
    var name: String
    var raw: RawIdentity?
}

/// The Finals folders LightTable knows and where each keeps its analysis.
struct AnalysisPlaces: Sendable {
    struct Folder: Equatable, Sendable {
        /// A photoshoot's Finals folder, or a gallery's folder.
        var finals: URL
        /// The folder analysis.json is in.
        var store: URL
        /// The photoshoot's root, whose finals.json and originals.json say which RAW each final was made from.
        var shoot: URL?
        /// HE1: the photoshoot's Historical Edits folder: old finals, searchable from what is stored, never analysed.
        var historical: URL? = nil

        func holds(_ path: String) -> Bool {
            ([finals] + [historical].compactMap { $0 }).contains { path.hasPrefix(Library.pathKey($0) + "/") }
        }
    }

    var folders: [Folder] = []

    /// A gallery's analysis.json folder: the gallery folder's parent, or, when that is inside a Finals folder
    /// (`Sona/Finals/Dark`), the folder holding that Finals folder (`Sona`). Never inside a Finals folder.
    static func store(forGallery folder: URL) -> URL {
        let parent = folder.deletingLastPathComponent()
        let parts = parent.standardizedFileURL.pathComponents
        guard let finals = parts.lastIndex(where: FinalsVersions.isFinalsFolderName), finals > 0 else { return parent }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<finals])), isDirectory: true)
    }

    /// The first folder holding the final (photoshoots come first).
    func folder(of final: URL) -> Folder? {
        let path = Library.pathKey(final)
        return folders.first { $0.holds(path) }
    }

    /// Each final's place, reading each photoshoot's finals.json and originals.json once. A final in none of the folders
    /// is placed as a gallery's would be, by its own folder. Only a final directly in a photoshoot's Finals folder has a
    /// RAW (the finals watcher matches only those).
    func places(_ finals: [URL]) -> [URL: AnalysisPlace] {
        var raws: [String: [String: RawIdentity]] = [:]
        var out: [URL: AnalysisPlace] = [:]
        for final in finals {
            let folder = folder(of: final)
            let store = folder?.store ?? Self.store(forGallery: final.deletingLastPathComponent())
            var raw: RawIdentity?
            let parent = Library.pathKey(final.deletingLastPathComponent())
            if let folder, let shoot = folder.shoot, parent == Library.pathKey(folder.finals) || folder.historical.map(Library.pathKey) == parent {
                // FV2: by the record of the folder the final is in (V1 Finals and V2 Finals each keep their own).
                let finals = parent == Library.pathKey(folder.finals) ? folder.finals : nil
                let key = Library.pathKey(shoot) + "|" + (finals.map(Library.pathKey) ?? "")
                if raws[key] == nil { raws[key] = RawIdentity.byFinal(in: shoot, finals: finals) }
                raw = raws[key]?[final.lastPathComponent]
            }
            out[final] = AnalysisPlace(file: RecordStore.url(ShootAnalysis.fileName, in: store), name: final.lastPathComponent, raw: raw)
        }
        return out
    }

    func place(of final: URL) -> AnalysisPlace {
        places([final])[final] ?? AnalysisPlace(file: RecordStore.url(ShootAnalysis.fileName, in: Self.store(forGallery: final.deletingLastPathComponent())),
                                                 name: final.lastPathComponent)
    }
}

/// CAP1: AN1 kept every caption in one captions.json in LightTable's folder, by path. This moves them, once, into each
/// photoshoot's analysis.json, with no model run, and fills the new search cache from them. Frames AN1 tagged "black and
/// white" are left out: its colour reading took dark colour frames for black and white, so the next pass asks the model
/// again for them. An entry already in a photoshoot's file wins (so a second run changes nothing), and a final no longer
/// there is dropped. Only when every photoshoot's file was written is captions.json renamed captions.json.migrated (kept,
/// never deleted); otherwise it is tried again at the next launch. One line per run in analysis-migration.log.
enum AnalysisMigration {
    static let oldFileName = "captions.json"
    static let doneSuffix = ".migrated"
    static let logName = "analysis-migration.log"

    struct Report: Equatable {
        var moved = 0
        var alreadyThere = 0
        var redo = 0
        var gone = 0
        var files = 0
        var failures: [String] = []
        var renamed = false
    }

    /// AN1's generated "black and white", from a colour reading that missed dark colour frames.
    static func needsRedo(_ caption: Caption) -> Bool {
        caption.keywordsSource == .generated && caption.keywords.contains("black and white")
    }

    static func run(old: URL, cache: URL, places: AnalysisPlaces, now: Date = .now) -> Report {
        var report = Report()
        guard !JSONFile.isDataless(old), let data = try? Data(contentsOf: old),
              let index = try? JSONDecoder().decode(CaptionIndex.self, from: data), index.version == 1 else {
            report.failures.append("\(old.lastPathComponent) can't be read")
            log(report, beside: cache, now: now)
            return report
        }
        var todo: [(url: URL, entry: CaptionIndex.Entry)] = []
        for (path, entry) in index.photos.sorted(by: { $0.key < $1.key }) {
            if !FileManager.default.fileExists(atPath: path) { report.gone += 1; continue }
            if needsRedo(entry.caption) { report.redo += 1; continue }
            todo.append((URL(fileURLWithPath: path), entry))
        }
        let placed = places.places(todo.map(\.url))
        var cached = CaptionIndex.load(cache)
        let groups = Dictionary(grouping: todo) { placed[$0.url]?.file.path ?? "" }
        for (file, items) in groups.sorted(by: { $0.key < $1.key }) where !file.isEmpty {
            do {
                let written = try ShootAnalysis.update(URL(fileURLWithPath: file)) { shoot in
                    for item in items {
                        guard let place = placed[item.url] else { continue }
                        if shoot.entry(final: place.name, raw: place.raw) == nil {
                            shoot.set(item.entry.caption, final: place.name, raw: place.raw)
                            report.moved += 1
                        } else {
                            report.alreadyThere += 1
                        }
                    }
                }
                report.files += 1
                // The cache holds what the photoshoot's file holds now (an entry there already wins).
                for item in items where cached.photos[item.url.standardizedFileURL.path] == nil {
                    let caption = placed[item.url].flatMap { written.entry(final: $0.name, raw: $0.raw) } ?? item.entry.caption
                    cached.photos[item.url.standardizedFileURL.path] = .init(stamp: CaptionIndex.stamp(item.url), caption: caption,
                                                                             model: item.entry.model, problem: item.entry.problem)
                }
            } catch {
                report.failures.append("\(file): \(error.localizedDescription)")
            }
        }
        do { try cached.save(cache) } catch { report.failures.append("\(cache.lastPathComponent): \(error.localizedDescription)") }
        if report.failures.isEmpty {
            do {
                try FileManager.default.moveItem(at: old, to: old.deletingLastPathComponent().appending(path: old.lastPathComponent + doneSuffix))
                report.renamed = true
            } catch {
                report.failures.append("\(old.lastPathComponent) couldn't be renamed: \(error.localizedDescription)")
            }
        }
        log(report, beside: cache, now: now)
        return report
    }

    private static func log(_ report: Report, beside cache: URL, now: Date) {
        let url = cache.deletingLastPathComponent().appending(path: logName)
        var line = "\(ISO8601DateFormatter().string(from: now)) moved \(report.moved) into \(report.files) analysis.json files; "
            + "\(report.alreadyThere) already there; \(report.redo) tagged black and white left for the model; \(report.gone) finals gone; "
            + (report.renamed ? "\(oldFileName) renamed \(oldFileName)\(doneSuffix)" : "\(oldFileName) kept, tried again next launch")
        if !report.failures.isEmpty { line += "; problems: " + report.failures.joined(separator: " | ") }
        let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "") + line + "\n"
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}
