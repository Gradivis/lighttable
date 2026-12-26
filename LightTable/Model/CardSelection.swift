//
//  CardSelection.swift
//  LightTable
//
//  Alpha 50, card selection (the user: "I don't want a dummy import feature that copies a card
//  each time"). What the ingest sheet shows of a card or folder: every image file with its size and date, marked when
//  originals.json already has it (by name and size, a present copy: "Already in this photoshoot"; a row Batch delete
//  marked removed: "Deleted earlier"), grouped by day or by the card's own folders; and what he has ticked. Marked
//  files start unticked and Tick All leaves them out; he can still tick one on purpose. Ingest's own skips stay the
//  backstop underneath. The card is only listed and stat'ed here, never opened.
//

import Foundation

enum CardMark: Equatable {
    case none, alreadyHere, deletedEarlier

    var label: String? {
        switch self {
        case .none: nil
        case .alreadyHere: "Already in this photoshoot"
        case .deletedEarlier: "Deleted earlier"
        }
    }

    var symbol: String? {
        switch self {
        case .none: nil
        case .alreadyHere: "checkmark.seal"
        case .deletedEarlier: "trash"
        }
    }
}

enum CardGrouping: String, CaseIterable, Identifiable {
    case day = "By Day"
    case folder = "By Folder"
    var id: String { rawValue }
}

struct CardFile: Hashable, Identifiable {
    let url: URL
    /// Its path on the card (relative to the chosen card or folder).
    let rel: String
    let size: Int64
    let modified: Date
    var mark: CardMark = .none
    var id: URL { url }
    var name: String { url.lastPathComponent }
    /// The card's own folder it is in (`DCIM/100CANON`), empty at the top.
    var folder: String { (rel as NSString).deletingLastPathComponent }
    /// Combined pass C: a video clip, ticked and copied like a photo but shown with no picture.
    var isVideo: Bool { Originals.isVideo(url) }
}

struct CardGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let files: [CardFile]
}

enum CardListing {
    static let topFolder = "Top of the card or folder"

    /// The photos and video clips in the chosen card or folder (Ingest.candidates), each stat'ed and marked from the photoshoot's
    /// originals.json. Off the main thread. Alpha 55: nil while originals.json can't be read yet, so nothing is shown
    /// as new that may already be here or have been deleted on purpose.
    static func read(_ source: URL, shoot: Photoshoot) -> [CardFile]? {
        let index: [String: OriginalEntry]
        if shoot.isDemo || shoot.record.photoDumpPath.isEmpty {
            index = [:]
        } else {
            guard let read = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else { return nil }
            index = read
        }
        let files = Ingest.candidates(in: source).compactMap { url -> CardFile? in
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            return CardFile(url: url, rel: Ingest.relative(url, in: source), size: Int64(info.st_size), modified: Date(timeIntervalSince1970: mtime))
        }
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let card = Ingest.label(of: source)
        let found = marked(files, index: index, workingCopy: dump, card: card)
        // A clip is also marked when the same file is among his finished videos (the photoshoot's Videos folder,
        // videos.json), which ingest skips too; a clip in the RAW Workbench (Videos/ or an old day folder) is marked above.
        guard !shoot.isDemo, files.contains(where: \.isVideo), PhotoshootPlan.isFolder(VideosFolder.folder(in: shoot.folder)) else { return found }
        guard let videos = VideosIndex.readChecked(in: shoot.folder) else { return nil }
        let inVideos = marked(found.filter { $0.isVideo && $0.mark == .none }, index: videos, workingCopy: VideosFolder.folder(in: shoot.folder), card: card)
        let byURL = Dictionary(inVideos.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        return found.map { byURL[$0.url] ?? $0 }
    }

    /// Review fix: a row is this card file only when the name on the card (a suffixed copy counts), the size, the
    /// modification time (to the second, as originals.json keeps it) and, when the row records one, the card's label
    /// all match. Uncompressed raw files from a second body or a reset counter share names and sizes; those stay
    /// unmarked and Ingest's hash decides. No file is hashed here. A present copy wins over a removed row.
    static func marked(_ files: [CardFile], index: [String: OriginalEntry], workingCopy: URL, card: String) -> [CardFile] {
        var byName: [String: [OriginalEntry]] = [:]
        for e in index.values { byName[Ingest.baseName(e.name), default: []].append(e) }
        func present(_ e: OriginalEntry) -> Bool {
            var info = stat()
            return e.removed == nil && lstat(workingCopy.appending(path: e.path).path, &info) == 0 && Int64(info.st_size) == e.size
        }
        return files.map { file in
            var out = file
            let rows = (byName[file.name] ?? []).filter {
                $0.size == file.size && abs($0.modified.timeIntervalSince1970 - file.modified.timeIntervalSince1970) < 1
                    && ($0.source.isEmpty || $0.source == card)
            }
            if rows.contains(where: present) { out.mark = .alreadyHere } else if rows.contains(where: { $0.removed != nil }) { out.mark = .deletedEarlier }
            return out
        }
    }

    /// By day (the files' own dates, newest first) or by the card's folders (in name order).
    static func groups(_ files: [CardFile], by grouping: CardGrouping, calendar: Calendar = .current) -> [CardGroup] {
        switch grouping {
        case .day:
            let grouped = Dictionary(grouping: files) { calendar.startOfDay(for: $0.modified) }
            return grouped.keys.sorted(by: >).map { day in
                CardGroup(id: "day-\(day.timeIntervalSince1970)", title: day.formatted(date: .complete, time: .omitted), files: grouped[day]!)
            }
        case .folder:
            let grouped = Dictionary(grouping: files, by: \.folder)
            return grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { folder in
                CardGroup(id: "folder-\(folder)", title: folder.isEmpty ? topFolder : folder,
                          files: grouped[folder]!.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            }
        }
    }
}

/// The grouped list, worked out once per listing or change of grouping (never on a tick): the groups, the files in
/// the order shown, and each file by its URL.
struct CardLayout: Equatable {
    let groups: [CardGroup]
    let order: [CardFile]
    private let byURL: [URL: CardFile]

    init(files: [CardFile], grouping: CardGrouping) {
        groups = CardListing.groups(files, by: grouping)
        order = groups.flatMap(\.files)
        byURL = Dictionary(order.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func file(_ url: URL?) -> CardFile? { url.flatMap { byURL[$0] } }
}

/// What he has ticked on the card. Nothing to begin with; Tick All (and a group's tick) leaves marked files out; a click
/// ticks or unticks one, marked or not; a ⇧-click ticks every unmarked file shown between the last one clicked and
/// this one, and this one (the photoshoot grid's rule, alpha 41).
struct CardTicks: Equatable {
    private(set) var ticked: Set<URL> = []
    /// The last file clicked: where a ⇧-click range starts, and what the preview panel shows.
    private(set) var last: URL?

    var count: Int { ticked.count }
    func contains(_ url: URL) -> Bool { ticked.contains(url) }

    mutating func click(_ file: CardFile, extending: Bool, order: [CardFile]) {
        if extending, let last, let from = order.firstIndex(where: { $0.url == last }), let to = order.firstIndex(of: file) {
            ticked.formUnion(order[min(from, to)...max(from, to)].filter { $0.mark == .none }.map(\.url))
            ticked.insert(file.url)
        } else if ticked.contains(file.url) {
            ticked.remove(file.url)
        } else {
            ticked.insert(file.url)
        }
        last = file.url
    }

    mutating func tickAll(_ files: [CardFile]) { ticked.formUnion(files.filter { $0.mark == .none }.map(\.url)) }
    mutating func untick(_ files: [CardFile]) { ticked.subtract(files.map(\.url)) }

    mutating func tickNone() {
        ticked = []
        last = nil
    }

    func bytes(of files: [CardFile]) -> Int64 { files.filter { ticked.contains($0.url) }.reduce(0) { $0 + $1.size } }
    func summary(of files: [CardFile]) -> String { "\(count.formatted()) ticked · \(IngestJob.bytes(bytes(of: files)))" }
    /// The ticked files in the order shown: exactly what Copy hands to the ingest.
    func chosen(in order: [CardFile]) -> [URL] { order.filter { ticked.contains($0.url) }.map(\.url) }
}
