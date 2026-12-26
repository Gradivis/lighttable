//
//  AppleScore.swift
//  LightTable
//
//  V5 (slice 10): Apple's aesthetics score as an aid only. Generic taste, not his: V0 saw
//  blurred copies score higher and `isUtility` fire on an ordinary interior. So it is kept quietly beside his own stars and
//  picks, for a later model to learn his taste from, and offered as a grid sort that is never the default. It never
//  picks, stars, rejects, flags or hides a photo, and shows no badge or hint.
//
//  The log: each time a star or pick changes on a photo Vision has scored, one JSON line per photo goes at the end of
//  `TasteLog/<photoshoot>.jsonl` in LightTable's own folder (Application Support): never iCloud, never the shoot folder,
//  never sent anywhere. Lines already there are never rewritten.
//

import Foundation
import PhotoSense

enum TasteLog {
    static let folderName = "TasteLog"

    /// One line: `{"key", "side", "score", "isUtility", "stars", "picked", "date"}`. `key` is the photo's key in
    /// picks.json (its path in the Workbench or the Finals folder), `stars` 0 to 5 (0: none), `date` ISO 8601.
    struct Line: Codable, Equatable, Sendable {
        var key: String
        var side: String
        var score: Float
        var isUtility: Bool
        var stars: Int
        var picked: Bool
        var date: String
    }

    /// His marks on one photo just after a change.
    struct Marks: Equatable, Sendable {
        var key: String
        var stars: Int
        var picked: Bool
    }

    static func url(shootID: String, in folder: URL) -> URL {
        let safe = String(shootID.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        return folder.appending(path: folderName).appending(path: "\(safe).jsonl")
    }

    /// Apple's score for each key on one side that has one, from the photoshoot's analysis.json: an original's own
    /// reading (`side: original`), a final's under its RAW (else under its own name).
    static func scores(_ keys: some Sequence<String>, side: PhotoshootSide, shootFolder: URL) -> [String: VisionRecord.Aesthetics] {
        guard let analysis = ShootAnalysis.load(RecordStore.url(ShootAnalysis.fileName, in: shootFolder)), !analysis.photos.isEmpty else { return [:] }
        var out: [String: VisionRecord.Aesthetics] = [:]
        switch side {
        case .originals:
            let rows = Dictionary(OriginalsIndex.read(in: shootFolder).values.map { ($0.path, $0) }) { a, _ in a }
            for key in keys {
                guard let row = rows[key] else { continue }
                out[key] = analysis.original(RawIdentity(name: row.name, captured: row.captured))?.aesthetics
            }
        case .finals:
            let raws = RawIdentity.byFinal(in: shootFolder)
            for key in keys {
                let name = (key as NSString).lastPathComponent
                out[key] = analysis.entry(final: name, raw: raws[name])?.vision?.aesthetics
            }
        }
        return out
    }

    /// The lines for these marks: only photos with a score.
    static func lines(_ marks: [Marks], side: PhotoshootSide, scores: [String: VisionRecord.Aesthetics], date: Date) -> [Line] {
        let stamp = ISO8601DateFormatter().string(from: date)
        return marks.compactMap { mark in
            scores[mark.key].map { Line(key: mark.key, side: side.rawValue, score: $0.overallScore, isUtility: $0.isUtility,
                                        stars: mark.stars, picked: mark.picked, date: stamp) }
        }
    }

    /// Adds the lines at the end of the file, in one append-only write; what is there already is never read or rewritten.
    static func append(_ lines: [Line], to url: URL) throws {
        guard !lines.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for line in lines { data += try encoder.encode(line) + Data("\n".utf8) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_APPEND: two changes landing together each add their own lines whole, never over each other's.
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).write(contentsOf: data)
    }

    static func read(_ url: URL) -> [Line] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
    }
}

/// The photo grid's order: as listed (the default) or by Apple's aesthetics score, highest first, unscored photos after
/// in listed order. Held by the grid only and never saved, so it changes no default and no saved sort.
enum PhotoSort: String, CaseIterable, Hashable {
    case listed, appleScore

    static let initial = PhotoSort.listed

    // PLACEHOLDER WORDING: The user to change.
    var label: String {
        switch self {
        case .listed: "Listed order"
        case .appleScore: "Apple score"
        }
    }

    func sorted(_ files: [URL], score: (URL) -> Float?) -> [URL] {
        guard self == .appleScore else { return files }
        let scored = files.enumerated().map { (index: $0.offset, url: $0.element, score: score($0.element)) }
        return scored.sorted { a, b in
            switch (a.score, b.score) {
            case let (x?, y?) where x != y: x > y
            case (_?, nil): true
            case (nil, _?): false
            default: a.index < b.index
            }
        }.map(\.url)
    }
}
