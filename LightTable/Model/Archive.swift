//
//  Archive.swift
//  LightTable
//
//  Alpha 60: Archive HIDES a photoshoot from Photoshoots and Galleries; Unarchive brings it
//  back. Its archive record (folder, id, name, persona, when, the online flag, a copy of its photoshoot.json and its
//  client's details) is kept in archive.json beside personas.json, so it follows the settings to iCloud Drive. Nothing in
//  the photoshoot's folder, its Originals, Finals, previews, Lightroom catalog, galleries or client folder is written,
//  moved or deleted, and its listing stays. The online side is a flag only: nothing is taken down.
//

import Foundation

/// One archived photoshoot, as archive.json holds it.
struct ArchivedPhotoshoot: Identifiable, Equatable, Sendable {
    /// The photoshoot folder's path (`Library.pathKey`), which is what is hidden.
    let folder: String
    let photoshootID: String?
    let name: String
    let persona: String?
    let archived: Date?
    /// Alpha 60: recorded for the later "please contact me" page; nothing reads it yet.
    let onlineArchived: Bool

    var id: String { folder }

    init?(_ entry: [String: Any]) {
        guard let folder = entry["folder"] as? String, !folder.isEmpty else { return nil }
        self.folder = folder
        photoshootID = entry["id"] as? String
        name = (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? URL(fileURLWithPath: folder).lastPathComponent
        persona = (entry["persona"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        archived = (entry["archived"] as? String).flatMap { PhotoshootArchive.dates.date(from: $0) }
        onlineArchived = (entry["online"] as? [String: Any])?["archived"] as? Bool ?? false
    }
}

enum PhotoshootArchive {
    static let fileName = "archive.json"
    static let version = 1
    static let listKey = "photoshoots"

    static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    struct Read: Equatable, Sendable {
        var entries: [ArchivedPhotoshoot] = []
        /// Why archive.json couldn't be read (whatever could be read is in `entries`), or nil.
        var problem: String?
    }

    /// Another tool's `photoshoots` (not a list) is never replaced.
    struct OtherShape: LocalizedError {
        var errorDescription: String? { "archive.json's list was written by another tool in another shape, so it was left as it is" }
    }

    static func url(in settings: URL) -> URL { settings.appending(path: fileName) }

    /// Off the main thread. Missing reads as nothing archived; a newer file is read all the same (it is only never
    /// written), so what it hides stays hidden.
    static func read(in settings: URL) -> Read {
        let url = url(in: settings)
        guard let object = JSONFile.read(url) else {
            if JSONFile.stillDownloading(url) { return Read(problem: ArchiveWords.downloading) }
            return JSONFile.isBlank(url) ? Read() : Read(problem: ArchiveWords.unreadable)
        }
        guard let list = object[listKey] else { return Read() }
        guard let list = list as? [Any] else { return Read(problem: ArchiveWords.unreadable) }
        return Read(entries: list.compactMap { ($0 as? [String: Any]).flatMap(ArchivedPhotoshoot.init) })
    }

    /// Adds one entry (an entry for the same folder already there is left, and nothing written twice). Every other
    /// entry and key is kept as it was.
    static func add(_ entry: [String: Any], in settings: URL) throws {
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try JSONFile.write(url(in: settings), version: version) { old in
            var out = old
            var list = try entries(in: old)
            if !list.contains(where: { ($0 as? [String: Any])?["folder"] as? String == entry["folder"] as? String }) { list.append(entry) }
            out[listKey] = list
            return out
        }
    }

    /// Takes the entries for `folder` off the list; every other entry and key is kept as it was.
    static func remove(folder: String, in settings: URL) throws {
        try JSONFile.write(url(in: settings), version: version) { old in
            var out = old
            out[listKey] = try entries(in: old).filter { ($0 as? [String: Any])?["folder"] as? String != folder }
            return out
        }
    }

    private static func entries(in object: [String: Any]) throws -> [Any] {
        guard let list = object[listKey] else { return [] }
        guard let list = list as? [Any] else { throw OtherShape() }
        return list
    }
}

/// Alpha 60: the words for Archive and Unarchive (vocabulary guard: Photoshoot; no project, shoot, session or import).
enum ArchiveWords {
    static let archive = "Archive This Photoshoot\u{2026}"
    static let unarchive = "Unarchive"
    static let unarchivePhotoshoot = "Unarchive This Photoshoot"
    static let title = "Archive This Photoshoot"
    static let listTitle = "Archived"
    static let listNote = "Hidden from Photoshoots and Galleries. Unarchive brings one back; nothing on disk was changed."
    static let help = "Hide it from Photoshoots and Galleries; nothing is deleted or moved, and Unarchive brings it back"
    static let already = "That photoshoot is archived already, so nothing was changed."
    static let notArchived = "That photoshoot isn't archived, so nothing was changed."
    static let unreadable = "LightTable's list of archived photoshoots (archive.json) can't be read, so archived photoshoots may show and nothing can be archived until it can."
    static let downloading = "LightTable's list of archived photoshoots (archive.json) is still being downloaded from iCloud, so archived photoshoots may show for a moment."

    static func question(_ name: String) -> String {
        "Archive \(RegistrationWords.quoted(name))? It is hidden from Photoshoots and Galleries until you unarchive it. Nothing is deleted or moved: its folder, Originals, Finals, Lightroom catalog and every image stay where they are, and LightTable keeps a note of it, with its client's details, beside your persona settings."
    }

    static func couldNot(_ what: String, _ error: Error) -> String {
        "It couldn't be \(what): \(error.localizedDescription). Nothing was changed."
    }

    static func archivedOn(_ date: Date?) -> String {
        date.map { "archived " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "archived"
    }
}
