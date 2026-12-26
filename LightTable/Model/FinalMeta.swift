//
//  FinalMeta.swift
//  LightTable
//
//  FINAL-META: a photoshoot's finals with their words and stars, for
//  set_final_metadata and export_finals_meta. Words are the accepted description and keywords in the photoshoot's
//  analysis.json (CAP1; his own words win over anything generated, SG1 suggestions and Vision facts are never part of
//  them); stars are the Finals side's quality stars in picks.json. finals-meta.json is a derived file in the photoshoot's
//  own folder, beside analysis.json and never inside a Finals folder, rewritten whole each time by atomic replace.
//

import Foundation

/// One current final of a photoshoot, and what finals.json records of it.
struct FinalMetaFinal: Equatable, Sendable {
    /// Its key in its Finals folder, as picks.json keys it: the file name, or `Sub/name.jpg` one level down.
    var name: String
    var url: URL
    /// The Finals folder it is in (Finals, V1 Finals or V2 Finals).
    var folder: URL
    /// The original finals.json records it was made from, when LightTable exported it.
    var original: String?
    /// The version 2+ it was made from (VC1b), nil for main.
    var version: String?
}

enum FinalMeta {
    static let fileName = "finals-meta.json"
    static let version = 1

    enum KeywordsMode: String, CaseIterable, Sendable { case add, replace }

    /// Every final in the photoshoot's Finals folders now (each folder and one level down, Collages left out), the
    /// current folder first; a name both V1 and V2 have is V2's, as RawIdentity.byFinal reads them.
    /// LT-FINALS-MATCH: a final finals.json has no row for (made by the Export sheet, Lightroom or by hand) gets its
    /// original from the finals watcher's matching, else by its name in the RAW Workbench now, and its version 2+ from
    /// its name (`FinalNameMatch`). Found afresh on every call and never written, so no record changes.
    static func finals(of record: PhotoshootRecord, shoot: URL) -> [FinalMetaFinal] {
        var seen = Set<String>()
        var out: [FinalMetaFinal] = []
        let byName = FinalNameMatch(shoot: shoot, workingCopy: record.photoDumpPath)
        for folder in FinalsVersions.folders(of: record) {
            let contents = FinalsRecord.read(in: shoot, finals: folder)
            for url in FinalsCaptions.finals(in: [folder]) {
                let name = Originals.key(url, in: folder)
                guard seen.insert(name).inserted else { continue }
                if let recorded = contents.records[name] {
                    out.append(FinalMetaFinal(name: name, url: url, folder: folder, original: recorded.original, version: recorded.version))
                    continue
                }
                let original = contents.matching?.matched[name] ?? byName.original(of: name, in: folder)
                out.append(FinalMetaFinal(name: name, url: url, folder: folder, original: original,
                                          version: original.flatMap { byName.version(of: name, original: $0) }))
            }
        }
        return out
    }

    /// 207-A: each final's original (its key in the RAW Workbench), for FinalMarks' read-through.
    static func originals(of record: PhotoshootRecord, shoot: URL) -> [String: String] {
        finals(of: record, shoot: shoot).reduce(into: [:]) { out, final in out[final.name] = final.original }
    }

    /// LT-FINALS-MATCH: the version 2+ whose export name the final's name ends with, as Export names it
    /// (`VersionNaming.exportStem`, so `Juniper-DSC01234-bw.png` for a version "BW" of DSC01234, whatever prefix the
    /// photoshoot's name or a typed one put before it), also with a numbered copy's `-2` after it. A live version first,
    /// else a deleted one; nil for none, or when two versions give the same name.
    static func version(named final: String, original: String, versions: [PhotoVersion]) -> String? {
        let raw = URL(fileURLWithPath: original)
        let stem = ((final as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        func tail(_ version: PhotoVersion) -> String { VersionNaming.exportStem(raw, versionName: version.name).lowercased() }
        func endsWith(_ stem: String, _ tail: String) -> Bool {
            guard stem.hasSuffix(tail) else { return false }
            let before = stem.dropLast(tail.count)
            return before.last.map { [" ", "-", "_"].contains($0) } ?? true
        }
        var stems = [stem]
        if let dash = stem.lastIndex(of: "-"), case let number = stem[stem.index(after: dash)...], !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber) {
            stems.append(String(stem[..<dash]))
        }
        for candidate in stems {
            let found = versions.filter { endsWith(candidate, tail($0)) }
            guard let longest = found.map({ tail($0).count }).max() else { continue }
            let best = Set(found.filter { tail($0).count == longest }.map(\.id))
            return best.count == 1 ? best.first : nil
        }
        return nil
    }

    /// The final's version family: the other finals in its folder made from the same original where it or they are a
    /// version 2+ (an alternate such as its black and white). Two mains of one original (a second copy) are not partners.
    static func partners(of final: FinalMetaFinal, in all: [FinalMetaFinal]) -> [FinalMetaFinal] {
        guard let original = final.original else { return [] }
        return all.filter {
            $0.name != final.name && $0.folder == final.folder && $0.original == original && (final.version != nil || $0.version != nil)
        }
    }

    /// The main final a version 2+ final was made beside (same folder, same original), else nil. With more than one
    /// main, the shortest name, then the first by name.
    static func variantOf(_ final: FinalMetaFinal, in all: [FinalMetaFinal]) -> String? {
        guard final.version != nil else { return nil }
        return partners(of: final, in: all).filter { $0.version == nil }
            .min { ($0.name.count, $0.name) < ($1.name.count, $1.name) }?.name
    }

    /// His words over what is stored, as the Info panel's edit saves them (source user): nil leaves a field as it is;
    /// `add` puts the new keywords after the ones shown now (his own or embedded in the photo), each once.
    static func applied(_ stored: Caption, embedded: Caption, description: String?, keywords: [String]?, mode: KeywordsMode) -> Caption {
        let words = keywords.map { mode == .add ? CaptionWords.trimmed(FinalAnalysis.combined(stored: stored, embedded: embedded).keywords + $0) : $0 }
        return FinalAnalysis.merged(stored, description: description, keywords: words, source: .user, model: nil)
    }

    /// finals-meta.json's contents: every final listed, keyed by name, with its RAW (null when none is known), its
    /// accepted words, its stars (null when unrated, never 0) and `variant_of`.
    /// LT-PHOTOSHOOT-RENAME (still v1, keys added): `aliases` and `slug` at the top, `formerly` per final (its name before
    /// the newest photoshoot rename, else null).
    /// 207-A (still v1, key added): `content`, the final's content flags (nudity, sexual, explicit; [] when none), sorted.
    /// Stars and content are the Finals side's own, else its original's (FinalMarks), as the caller passes them.
    static func document(photoshoot: String, finals: [FinalMetaFinal], words: [String: Caption], raws: [String: RawIdentity],
                         stars: [String: Int], content: [String: Set<String>] = [:], generated: Date, aliases: [String] = [],
                         slug: String? = nil, formerly: [String: String] = [:]) -> [String: Any] {
        var entries: [String: Any] = [:]
        for final in finals {
            let caption = words[final.name] ?? Caption()
            let raw: Any = raws[final.name].map { ["name": $0.name, "captured": orNull($0.captured)] as [String: Any] } ?? NSNull()
            let rating = stars[final.name].flatMap { (1...5).contains($0) ? $0 : nil }
            entries[final.name] = ["raw": raw, "description": caption.description, "keywords": caption.keywords,
                                   "stars": orNull(rating), "content": (content[final.name] ?? []).sorted(),
                                   "variant_of": orNull(variantOf(final, in: finals)),
                                   "formerly": orNull(formerly[final.name])] as [String: Any]
        }
        let date = ISO8601DateFormatter().string(from: generated)
        return ["version": version, "photoshoot": photoshoot, "generated": date, "finals": entries, "aliases": aliases,
                "slug": orNull(slug)]
    }

    private static func orNull(_ value: Any?) -> Any { value ?? NSNull() }

    /// 210-A: what a final carried in finals-meta.json, the file the licensing site reads. `content` is nil when the file
    /// is from before 207-A and has no `content` key, so a flag change can't be told.
    struct Sent: Equatable, Sendable {
        var stars: Int
        var content: Set<String>?
    }

    /// 210-A: each final as finals-meta.json last sent it (stars 0 when null), by name; empty when there is none yet, or it
    /// is still downloading or can't be read. Only read: writing the file again (export_finals_meta) is what updates it.
    static func sent(in shootFolder: URL) -> [String: Sent] {
        let url = shootFolder.appending(path: fileName)
        guard !JSONFile.stillDownloading(url), let finals = JSONFile.read(url)?["finals"] as? [String: Any] else { return [:] }
        return finals.reduce(into: [:]) { out, item in
            guard let entry = item.value as? [String: Any] else { return }
            out[item.key] = Sent(stars: entry["stars"] as? Int ?? 0, content: (entry["content"] as? [String]).map(Set.init))
        }
    }

    /// Plain UTF-8 JSON, sorted keys, by coordinated atomic replace; a file still downloading from iCloud is refused.
    /// What was there is replaced whole: the file is derived and never read back.
    static func write(_ document: [String: Any], to url: URL) throws {
        if JSONFile.stillDownloading(url) { throw JSONFile.StillDownloading(name: url.lastPathComponent) }
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var error: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
            do { try (data + Data("\n".utf8)).write(to: url, options: .atomic) } catch { failure = error }
        }
        if let failure = error ?? failure { throw failure }
    }
}

/// LT-FINALS-MATCH: a photoshoot's finals with no finals.json row, matched by name. The RAW Workbench is listed, and
/// versions.json read, once and only when such a final asks; both are only read.
final class FinalNameMatch {
    private let shoot: URL
    private let workingCopy: URL?
    private var matchers: [URL: (String) -> URL?] = [:]
    private lazy var originals: [URL] = self.workingCopy.map { Originals.list($0.path).files } ?? []
    private lazy var lookup: (VersionLookup, VersionStore.Contents)? = self.workingCopy.flatMap { [shoot = self.shoot] work in
        let lookup = VersionLookup.photoshoot(shoot, workingCopy: work, index: OriginalsIndex.read(in: shoot))
        return lookup.store.map { (lookup, $0.read()) }
    }

    init(shoot: URL, workingCopy: String) {
        self.shoot = shoot
        self.workingCopy = workingCopy.isEmpty ? nil : URL(fileURLWithPath: workingCopy, isDirectory: true)
    }

    /// The final's original as the finals watcher would find it (FinalsSync.matcher: the same stem, or the RAW's name
    /// as a whole token of the final's name), by its key in the RAW Workbench; nil when it is offline or none matches.
    func original(of final: String, in folder: URL) -> String? {
        guard let workingCopy, !originals.isEmpty else { return nil }
        if matchers[folder] == nil { matchers[folder] = FinalsSync.matcher(originals: originals, workingCopy: workingCopy, finalsFolder: folder) }
        return matchers[folder]?(final).map { Originals.key($0, in: workingCopy) }
    }

    /// Every original whose name is in the final's (LicenceLink's test for an ambiguous one): why `original` gave none.
    func candidates(of final: String) -> [String] {
        guard let workingCopy else { return [] }
        let stem = (final as NSString).deletingPathExtension.lowercased()
        return originals.filter { original in
            let name = original.deletingPathExtension().lastPathComponent.lowercased()
            return name == stem || FinalsSync.tokenStem(in: stem, longestFirst: [name]) != nil
        }.map { Originals.key($0, in: workingCopy) }
    }

    /// The version 2+ of `original` (a key in the RAW Workbench) the final's name says it was made from.
    func version(of final: String, original: String) -> String? {
        guard let workingCopy, let store = lookup else { return nil }
        let image = store.1.image(store.0.identify(workingCopy.appending(path: original)))
        guard !image.versions.isEmpty || !image.deleted.isEmpty else { return nil }
        return FinalMeta.version(named: final, original: original, versions: Array(image.versions.values))
            ?? FinalMeta.version(named: final, original: original, versions: Array(image.deleted.values))
    }
}
