//
//  ArtemisCountsTool.swift
//  LightTable
//
//  MCP-COUNTS: get_library_counts, a read Artemis can poll. Counts come from what is listed already and from the
//  records: photoshoots and galleries from the Library, originals from originals.json, videos from videos.json, and
//  finals and collages from a listing of their folders (names only, as the photoshoot screen's watcher lists them every
//  two seconds). No image is opened or decoded. originals.json and videos.json are parsed again only when their size or
//  modification time has changed since the last call, so a poll is a stat per record and a listing per folder.
//

import Foundation

extension ArtemisTools {
    var countTools: [Tool] {
        [Tool(name: "get_library_counts",
              description: "Quick counts across the whole library, fast enough to poll: photoshoots (total, active, archived), galleries, originals (in the RAW Workbench, from originals.json: total, raws, other photos; removed ones left out), videos (from videos.json), finals (files in each photoshoot's Finals folders: total, finals for a photoshoot with only Finals, v1 and v2 for one that started V2) and collages (files in Collages folders, recipes left out). Each per-photoshoot count whose record or folder can't be read now (downloading, offline drive) is left out of its total and the photoshoot named under not_counted. Examples are never counted. Read only: nothing is written.",
              inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]) { [self] a in
            try only(a, [])
            return .ok(await libraryCounts())
        }]
    }

    private func libraryCounts() async -> JSON {
        let started = ContinuousClock.now
        let shoots = library.allPhotoshoots.filter { !$0.isDemo }
        let archived = shoots.filter { library.isArchived($0) }.count
        let inputs = shoots.map { LibraryCounts.Input(name: $0.record.name, folder: $0.folder, finalsPath: $0.record.finalsPath) }
        let galleries = library.all.count
        let counts = await Task.detached(priority: .userInitiated) { LibraryCounts.of(inputs, cache: LibraryCounts.cache) }.value
        let elapsed = started.duration(to: .now)
        func n(_ value: Int) -> JSON { .number(Double(value)) }
        return [
            "photoshoots": ["total": n(shoots.count), "active": n(shoots.count - archived), "archived": n(archived)],
            "galleries": n(galleries),
            "originals": ["total": n(counts.raws + counts.otherPhotos), "raws": n(counts.raws), "other_photos": n(counts.otherPhotos)],
            "videos": n(counts.videos),
            "finals": ["total": n(counts.finals + counts.v1 + counts.v2), "finals": n(counts.finals), "v1": n(counts.v1), "v2": n(counts.v2)],
            "collages": n(counts.collages),
            "not_counted": .object(counts.notCounted.mapValues { .array($0.sorted().map(JSON.string)) }),
            "elapsed_ms": n(Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)),
        ]
    }
}

/// The per-photoshoot counts, worked out off the main thread.
enum LibraryCounts {
    struct Input: Sendable {
        let name: String
        let folder: URL
        let finalsPath: String
    }

    struct Totals: Equatable {
        var raws = 0
        var otherPhotos = 0
        var videos = 0
        var finals = 0
        var v1 = 0
        var v2 = 0
        var collages = 0
        /// What could not be counted ("originals", "videos", "finals", "collages"), with the photoshoots' names.
        var notCounted: [String: [String]] = [:]
    }

    /// The rows of an index, kept by its path with the stamp it had when read.
    final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String: (stamp: FileStamp, rows: [String])] = [:]

        /// The live rows' keys of the index at `url`: read again only when its stamp changed. A missing file is no rows;
        /// nil when it can't be read now.
        func rows(_ url: URL, read: (URL) -> [String: OriginalEntry]?) -> [String]? {
            guard let stamp = FileStamp.of(url) else { return FileManager.default.fileExists(atPath: url.path) ? nil : [] }
            lock.lock()
            let hit = kept[url.path]
            lock.unlock()
            if let hit, hit.stamp == stamp { return hit.rows }
            guard let rows = read(url) else { return nil }
            let live = rows.values.filter { $0.removed == nil }.map(\.path)
            lock.lock()
            kept[url.path] = (stamp, live)
            lock.unlock()
            return live
        }
    }

    static let cache = Cache()

    static func of(_ shoots: [Input], cache: Cache) -> Totals {
        var t = Totals()
        func missed(_ what: String, _ name: String) { t.notCounted[what, default: []].append(name) }
        for shoot in shoots {
            if let rows = cache.rows(RecordStore.url(OriginalsIndex.fileName, in: shoot.folder), read: { OriginalsIndex.rows($0, key: "originals") }) {
                let raws = rows.filter { LightCraft.isRaw(URL(fileURLWithPath: $0)) }.count
                t.raws += raws
                t.otherPhotos += rows.count - raws
            } else { missed("originals", shoot.name) }
            if let rows = cache.rows(VideosIndex.url(in: shoot.folder), read: { OriginalsIndex.rows($0, key: VideosIndex.key) }) {
                t.videos += rows.count
            } else { missed("videos", shoot.name) }
            if !shoot.finalsPath.isEmpty {
                let current = URL(fileURLWithPath: shoot.finalsPath, isDirectory: true)
                let v1 = FinalsVersions.v1Folder(finalsPath: shoot.finalsPath)
                for folder in [current] + [v1].compactMap({ $0 }) {
                    let listing = Originals.list(folder.path)
                    if case .unreachable = listing { missed("finals", shoot.name); continue }
                    let count = listing.files.count
                    if FinalsVersions.isV2(folder) { t.v2 += count } else if v1 != nil { t.v1 += count } else { t.finals += count }
                }
            }
            if let collages = Collages.list(in: shoot.folder) { t.collages += collages.count } else if FileManager.default.fileExists(atPath: Collages.folder(in: shoot.folder).path) { missed("collages", shoot.name) }
        }
        return t
    }
}
