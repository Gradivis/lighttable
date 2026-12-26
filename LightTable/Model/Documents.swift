//
//  Documents.swift
//  LightTable
//
//  A client's documents: ordinary PDFs in `<client folder>/documents/`, listed in `<client folder>/documents.json`
//  (contract section 4.6) with their type, status and dates. An entry may have no file yet (something still needed).
//  Adding a PDF copies it in and leaves the original alone; removing an entry leaves its file where it is, and a file
//  goes to the Trash only when the user asks for exactly that. No PDF is ever edited, filled in or signed here.
//

import Foundation

enum DocumentType: String, CaseIterable, Identifiable {
    case contract, release, consent, other
    var id: String { rawValue }

    var label: String {
        switch self {
        case .contract: "Contract"
        case .release: "Photo release"
        case .consent: "Image consent"
        case .other: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .contract: "doc.text"
        case .release: "signature"
        case .consent: "checkmark.seal"
        case .other: "doc"
        }
    }
}

enum DocumentStatus: String, CaseIterable, Identifiable {
    case needed, sent, signed, expired
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

struct ClientDocument: Identifiable, Hashable {
    var id: String
    var type: DocumentType
    var title: String
    var status: DocumentStatus
    var sent: Date?
    var signed: Date?
    var expires: Date?
    /// The code of the gallery it applies to, or nil for all of the client's galleries.
    var gallery: String?
    /// The PDF's name inside documents/, or nil while there is no file.
    var file: String?
    /// The title was made from the PDF's file name (alpha 29, `title_from_file`) and the user has not changed it since,
    /// so the server is sent the type's label instead: a file name may hold the client's name.
    var titleFromFile = false

    init(id: String = DocumentStore.newID(), type: DocumentType, title: String, status: DocumentStatus = .needed,
         sent: Date? = nil, signed: Date? = nil, expires: Date? = nil, gallery: String? = nil, file: String? = nil,
         titleFromFile: Bool = false) {
        self.id = id
        self.type = type
        self.title = title
        self.status = status
        self.sent = sent
        self.signed = signed
        self.expires = expires
        self.gallery = gallery
        self.file = file
        self.titleFromFile = titleFromFile
    }

    /// Alpha 55: `disk` with every field `after` changed from `before`, so fields changed elsewhere meanwhile are kept.
    static func merging(from before: ClientDocument, to after: ClientDocument, onto disk: ClientDocument) -> ClientDocument {
        var out = disk
        func take<T: Equatable>(_ field: WritableKeyPath<ClientDocument, T>) {
            if before[keyPath: field] != after[keyPath: field] { out[keyPath: field] = after[keyPath: field] }
        }
        take(\.type); take(\.title); take(\.status); take(\.sent); take(\.signed); take(\.expires)
        take(\.gallery); take(\.file); take(\.titleFromFile)
        return out
    }

    /// The status as of `today`: a sent or signed document whose expiry date has passed counts as expired.
    func status(on today: Date) -> DocumentStatus {
        if status != .needed, let expires, expires < Calendar.current.startOfDay(for: today) { return .expired }
        return status
    }

    /// Changes the status, filling in today's date for sent or signed when it has none yet.
    mutating func set(_ new: DocumentStatus, today: Date = .now) {
        status = new
        if new == .sent, sent == nil { sent = Calendar.current.startOfDay(for: today) }
        if new == .signed, signed == nil { signed = Calendar.current.startOfDay(for: today) }
    }
}

enum DocumentStore {
    static let registryName = "documents.json"
    static let version = 1
    static let folderName = "documents"

    static func registryURL(_ clientFolder: URL) -> URL { RecordStore.url(registryName, in: clientFolder) }
    static func filesFolder(_ clientFolder: URL) -> URL { clientFolder.appending(path: folderName, directoryHint: .isDirectory) }
    static func fileURL(_ document: ClientDocument, in clientFolder: URL) -> URL? {
        document.file.map { filesFolder(clientFolder).appending(path: $0) }
    }

    static func newID() -> String { "doc-" + (0..<4).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

    static func read(_ clientFolder: URL) -> [ClientDocument] { readChecked(clientFolder) ?? [] }

    /// Alpha 54 review B: nil when documents.json is there but can't be read (not JSON, evicted by iCloud, a coordinator
    /// error), never "no documents". A missing or blank file is a client with none yet.
    static func readChecked(_ clientFolder: URL) -> [ClientDocument]? {
        let url = registryURL(clientFolder)
        var error: NSError?
        var object: [String: Any]?
        var unreadable = false
        FileReads.note(url)
        if JSONFile.stillDownloading(url) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            object = JSONFile.read(url)
            if object == nil { unreadable = !JSONFile.isBlank(url) }
        }
        if object == nil, unreadable || (error != nil && FileManager.default.fileExists(atPath: url.path)) { return nil }
        return entries(in: object ?? [:])
    }

    static func entries(in object: [String: Any]) -> [ClientDocument] {
        (object["documents"] as? [[String: Any]] ?? []).compactMap(document(from:))
    }

    static func document(from entry: [String: Any]) -> ClientDocument? {
        guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
        func date(_ key: String) -> Date? { (entry[key] as? String).flatMap { Gallery.day.date(from: $0) } }
        func text(_ key: String) -> String? { (entry[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let type = text("type").flatMap(DocumentType.init) ?? .other
        let title = text("title") ?? text("file") ?? type.label
        // Entries from before alpha 29 have no flag: a title that reads as the file's name is taken to have come from it.
        // One with no file left (moved to the Trash, or never had one) has nothing to compare, and whether its title was
        // typed or made from a file name can't be told, so it is taken as from the file: the server gets the type's name
        // until the title is edited.
        let fromFile = (entry["title_from_file"] as? Bool) ?? (text("file") == nil || text("title") == nil || isFileName(title, of: text("file")))
        return ClientDocument(id: id, type: type, title: title,
                              status: text("status").flatMap(DocumentStatus.init) ?? .needed,
                              sent: date("sent"), signed: date("signed"), expires: date("expires"),
                              gallery: text("gallery"), file: text("file"), titleFromFile: fromFile)
    }

    /// Whether `title` reads as `file`'s name: the whole name or its stem, ignoring case, accents and runs of
    /// whitespace, and the `-2` (and so on) a copy is given when the name is taken (freeName).
    static func isFileName(_ title: String, of file: String?) -> Bool {
        guard let file else { return false }
        func key(_ s: String) -> String { Tags.key(s.split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
        let stem = (file as NSString).deletingPathExtension
        let unnumbered = stem.replacingOccurrences(of: "-[0-9]+$", with: "", options: .regularExpression)
        return Set([file, stem, unnumbered].map(key)).contains(key(title))
    }

    /// `documents` written over `base`: entries keep keys LightTable doesn't know (matched by id), as does the file;
    /// entries no longer listed are dropped.
    static func merged(_ documents: [ClientDocument], into base: [String: Any]) -> [String: Any] {
        var out = base
        out["version"] = out["version"] ?? 1
        let old = Dictionary((base["documents"] as? [[String: Any]] ?? []).compactMap { e in (e["id"] as? String).map { ($0, e) } },
                             uniquingKeysWith: { a, _ in a })
        out["documents"] = documents.map { d -> [String: Any] in
            var entry = old[d.id] ?? [:]
            entry["id"] = d.id
            entry["type"] = d.type.rawValue
            entry["title"] = d.title
            entry["status"] = d.status.rawValue
            entry["sent"] = d.sent.map { Gallery.day.string(from: $0) }
            entry["signed"] = d.signed.map { Gallery.day.string(from: $0) }
            entry["expires"] = d.expires.map { Gallery.day.string(from: $0) }
            entry["gallery"] = d.gallery
            entry["file"] = d.file
            entry["title_from_file"] = d.titleFromFile
            return entry
        }
        return out
    }

    static func write(_ documents: [ClientDocument], in clientFolder: URL) throws {
        try JSONFile.write(registryURL(clientFolder), version: version) { merged(documents, into: $0) }
    }

    /// Alpha 54 review B: a change made to the list as it is on disk at the moment of writing (inside the same
    /// coordinated replace), never to a list held in memory, so entries another Mac added meanwhile are kept.
    static func update(in clientFolder: URL, _ change: ([ClientDocument]) throws -> [ClientDocument]) throws {
        try JSONFile.write(registryURL(clientFolder), version: version) { old in merged(try change(entries(in: old)), into: old) }
    }

    /// Copies the PDF into the client's documents/ under its own name (-2 and so on when taken) and returns the name
    /// it was given. The original is only read.
    static func copyIn(_ source: URL, to clientFolder: URL) throws -> String {
        let folder = filesFolder(clientFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = freeName(source.lastPathComponent, in: folder)
        var error: NSError?
        var failure: Error?
        FileReads.note(source)
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], writingItemAt: folder.appending(path: name), options: [],
                                       error: &error) { from, to in
            do { try FileManager.default.copyItem(at: from, to: to) } catch { failure = error }
        }
        if let failure = error ?? failure { throw failure }
        return name
    }

    /// `name`, or `name-2.pdf` and so on, whichever is free in `folder`. Never " 2", which reads as an iCloud duplicate.
    static func freeName(_ name: String, in folder: URL) -> String {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = name
        var n = 2
        while FileManager.default.fileExists(atPath: folder.appending(path: candidate).path) {
            candidate = "\(stem)-\(n)" + (ext.isEmpty ? "" : ".\(ext)")
            n += 1
        }
        return candidate
    }

    /// A first guess at a PDF's type from its name; the user can change it.
    static func guessType(_ fileName: String) -> DocumentType {
        let name = fileName.lowercased()
        if name.contains("consent") { return .consent }
        if name.contains("release") { return .release }
        if name.contains("contract") || name.contains("agreement") { return .contract }
        return .other
    }

    static func title(for fileName: String) -> String { (fileName as NSString).deletingPathExtension }

    /// What Document Details' Save keeps: an empty title becomes the type's label. A title the user has written is theirs
    /// to send; one left as the file's name is not.
    static func saved(_ edited: ClientDocument, from original: ClientDocument) -> ClientDocument {
        var saved = edited
        let trimmed = edited.title.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.title = trimmed.isEmpty ? edited.type.label : trimmed
        if saved.title != original.title { saved.titleFromFile = false }
        return saved
    }

    /// The PDFs directly inside a templates folder, by name.
    static func templates(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
