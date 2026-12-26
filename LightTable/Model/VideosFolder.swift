//
//  VideosFolder.swift
//  LightTable
//
//  The photoshoot's Videos folder, beside Finals and Collages: his finished videos,
//  added in Finder, and (REEL-1) the reels LightTable makes from finals, each a new file, the only thing it writes there.
//  New Photoshoot makes it; an existing photoshoot gets it once, when its screen opens, never over
//  anything already at that name. Each video there is registered in videos.json (size, time, SHA-256) at photoshoot
//  open and before each backup. videos.json has originals.json's shape, keyed by the path inside Videos, so the backup
//  copies them the way it copies originals: verified against the recorded checksum. Nothing in it is ever shown,
//  picked, matched, moved, renamed or deleted (since slice V1 they are shown under Collages, never played: see
//  VideosDisplay.swift); Clean Up never sees it. (Card clips are another folder:
//  `Videos/` in the RAW Workbench copy, recorded in originals.json; see Ingest.run.)
//

import Foundation

enum VideosFolder {
    static let folderName = "Videos"
    static let help = "Your finished videos for this photoshoot: add them in Finder, or make a reel from checked finals. Shown under Collages (never played); backed up beside the originals to every backup destination, each copy checked. Clips from the card go to the RAW Workbench's own Videos folder."

    static func folder(in shootFolder: URL) -> URL { shootFolder.appending(path: folderName, directoryHint: .isDirectory) }

    /// Makes the empty folder, never over anything there and never anything above it.
    static func make(in shootFolder: URL) throws {
        try FileManager.default.createDirectory(at: folder(in: shootFolder), withIntermediateDirectories: false)
    }

    /// For a photoshoot from before the Videos folder: makes it when the photoshoot's own folder is reachable and holds
    /// its photoshoot.json, nothing (a file, a link, a folder) is at that name, and neither Finals nor the originals are
    /// read from the photoshoot's folder itself (their grids list one level down, so the folder would show there).
    /// Returns whether it made it.
    static func ensure(in shootFolder: URL, record: PhotoshootRecord) -> Bool {
        guard PhotoshootPlan.isFolder(shootFolder),
              FileManager.default.fileExists(atPath: shootFolder.appending(path: PhotoshootRecord.fileName).path) else { return false }
        var info = stat()
        guard lstat(folder(in: shootFolder).path, &info) != 0, errno == ENOENT else { return false }
        let own = shootFolder.standardizedFileURL.path
        for path in [record.finalsPath, record.photoDumpPath] where !path.isEmpty {
            if URL(fileURLWithPath: path).standardizedFileURL.path == own { return false }
        }
        return (try? make(in: shootFolder)) != nil
    }

    /// REEL-1: the Videos folder a reel may be written into: a real folder (never a link or a file of that name), made by
    /// `ensure` when there is none and looked at again after. The reason when it may not.
    static func writableFolder(in shootFolder: URL, record: PhotoshootRecord) -> Result<URL, CollageFiles.Refusal> {
        guard PhotoshootPlan.isFolder(shootFolder),
              FileManager.default.fileExists(atPath: shootFolder.appending(path: PhotoshootRecord.fileName).path) else {
            return .failure(.init(reason: "The photoshoot's folder or its photoshoot.json can't be reached."))
        }
        _ = ensure(in: shootFolder, record: record)
        let folder = folder(in: shootFolder)
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return .failure(.init(reason: "This photoshoot has no Videos folder and one could not be made.")) }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            return .failure(.init(reason: "Something that is not a folder is called Videos in this photoshoot, so no video was written."))
        }
        return .success(folder)
    }

    struct File: Equatable {
        /// Its path inside the Videos folder.
        var path: String
        var url: URL
        var size: Int64
        var mtime: Double
    }

    /// Every file in the folder, any depth, by path there; hidden files (LightTable's own partial copies among them)
    /// and anything that is not a plain file are left out, and a link is never followed. Nil when there is no Videos
    /// folder, it is a link, or it can't be read.
    static func files(in shootFolder: URL) -> [File]? {
        let root = folder(in: shootFolder)
        var info = stat()
        guard lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
        var out: [File] = []
        func scan(_ folder: URL, _ prefix: String) {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where !name.hasPrefix(".") {
                let url = folder.appending(path: name)
                var s = stat()
                guard lstat(url.path, &s) == 0 else { continue }
                switch s.st_mode & S_IFMT {
                case S_IFDIR: scan(url, prefix + name + "/")
                case S_IFREG where Originals.isVideo(url):
                    out.append(File(path: prefix + name, url: url, size: Int64(s.st_size),
                                    mtime: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9))
                default: continue
                }
            }
        }
        scan(root, "")
        return out
    }
}

extension Library {
    /// When a photoshoot's screen opens: makes its Videos folder if it has none (VideosFolder.ensure's rules), then
    /// registers what he added there by hand. Off the main thread; never for an example or an archived photoshoot.
    /// Returns whether the folder is there.
    func prepareVideosFolder(_ shoot: Photoshoot) async -> Bool {
        guard !shoot.isDemo, !isArchived(shoot) else { return false }
        let (folder, record) = (shoot.folder, shoot.record)
        return await Task.detached(priority: .utility) {
            _ = VideosFolder.ensure(in: folder, record: record)
            guard VideosFolder.files(in: folder) != nil else { return false }
            _ = VideosIndex.register(in: folder, photoshoot: record.id)
            return true
        }.value
    }
}

/// videos.json, beside originals.json: `{"version": 1, "photoshoot": <id>, "videos": {<path in Videos>: {...}}}`, each
/// row in originals.json's shape (name, size, mtime, sha256, ingested, source, ...). Written by the record rules. REEL-1:
/// and, under `made`, reels no backup has begun to copy.
enum VideosIndex {
    static let fileName = "videos.json"
    static let version = 1
    static let key = "videos"
    /// `source` of a file registered from the folder rather than copied from a card.
    static let addedByHand = "Videos folder"

    static func url(in shootFolder: URL) -> URL { RecordStore.url(fileName, in: shootFolder) }

    /// Nil while videos.json is still downloading from iCloud or can't be read; a missing file is no videos yet.
    static func readChecked(in shootFolder: URL) -> [String: OriginalEntry]? { OriginalsIndex.rows(url(in: shootFolder), key: key) }

    static func read(in shootFolder: URL) -> [String: OriginalEntry] { readChecked(in: shootFolder) ?? [:] }

    static func add(_ entries: [OriginalEntry], in shootFolder: URL, photoshoot: String) throws {
        try OriginalsIndex.add(entries, to: url(in: shootFolder), key: key, photoshoot: photoshoot)
    }

    static let notReadyReason = "this photoshoot's videos.json can't be read yet (it may still be downloading from iCloud)"
    static let notReady = "This photoshoot's videos.json can't be read yet (it may still be downloading from iCloud), so its videos were not looked at."

    struct Registration: Equatable {
        var registered: [String] = []
        /// Files iCloud has not downloaded yet: not read (that would download them), registered at a later look.
        var waiting: [String] = []
        var problem: String?
    }

    /// Registers each file in the Videos folder that videos.json does not have with the same size and time (to the
    /// second, as it keeps them): hashed once, off the main thread. Rows are never dropped; a file changed since gets
    /// its row replaced (the backup then keeps the earlier copy and says so). Only reads the folder.
    static func register(in shootFolder: URL, photoshoot: String, cancel: IngestCancel = IngestCancel(), now: () -> Date = { .now }) -> Registration {
        var out = Registration()
        guard let files = VideosFolder.files(in: shootFolder), !files.isEmpty else { return out }
        guard let index = readChecked(in: shootFolder) else { out.problem = notReady; return out }
        var pending: [OriginalEntry] = []
        lazy var made = madeReels(in: shootFolder)
        for file in files {
            if cancel.isCancelled { break }
            if let row = index[file.path], row.removed == nil, row.size == file.size, abs(row.modified.timeIntervalSince1970 - file.mtime) < 1 { continue }
            if let status = try? file.url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus, status != .current {
                out.waiting.append(file.path)
                continue
            }
            // REEL-1: a reel LightTable made waits for its row until a backup is about to copy it.
            if index[file.path] == nil, isMade(file, made) { continue }
            guard let sha = try? Ingest.hash(file.url, cancel: cancel) else { continue }
            // Changed while it was read (still being written): left for the next look.
            var after = stat()
            guard stat(file.url.path, &after) == 0, Int64(after.st_size) == file.size,
                  abs(Double(after.st_mtimespec.tv_sec) + Double(after.st_mtimespec.tv_nsec) / 1e9 - file.mtime) < 1e-6 else { continue }
            pending.append(OriginalEntry(path: file.path, size: file.size, modified: Date(timeIntervalSince1970: file.mtime), captured: nil,
                                         bodySerial: nil, imageUniqueID: nil, fileNumber: nil, shutterCount: nil, sha256: sha, ingested: now(),
                                         source: addedByHand))
        }
        do { try add(pending, in: shootFolder, photoshoot: photoshoot) } catch { out.problem = error.localizedDescription; return out }
        out.registered = pending.map(\.path)
        return out
    }

    // MARK: Reels (REEL-1)

    /// Beside `videos`: reels LightTable made that no backup has begun to copy, `{<path>: {"size", "mtime"}}`. A row in
    /// `videos` means "a backup may have copied it, so it is expected"; a reel gets one only just before its first copy, so
    /// one he deletes before that is simply not expected. Never pruned: an entry says nothing once its path has a row or
    /// the file there is another.
    static let madeKey = "made"

    private typealias Made = (size: Int64, modified: Date)

    private static func madeReels(in shootFolder: URL) -> [String: Made] {
        let url = url(in: shootFolder)
        var json: [String: Any]?
        var error: NSError?
        if JSONFile.stillDownloading(url) { return [:] }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { json = JSONFile.read($0) }
        return (json?[madeKey] as? [String: Any] ?? [:]).compactMapValues { value in
            guard let value = value as? [String: Any], let size = (value["size"] as? NSNumber)?.int64Value,
                  let modified = (value["mtime"] as? String).flatMap(OriginalsIndex.date) else { return nil }
            return (size, modified)
        }
    }

    /// The same path, size and time (to the second, as rows are compared).
    private static func isMade(_ file: VideosFolder.File, _ made: [String: Made]) -> Bool {
        made[file.path].map { $0.size == file.size && abs($0.modified.timeIntervalSince1970 - file.mtime) < 1 } ?? false
    }

    /// Notes `file` (the finished reel, under any name: a rename keeps its size and time) as the reel `name`. A name that
    /// already has a row is left alone, so the reel is then registered as any video.
    static func noteMade(_ file: URL, as name: String, in shootFolder: URL, photoshoot: String) throws {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw Ingest.Failure(message: "it can't be read") }
        let modified = RecordStore.timeStamp.string(from: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
        try JSONFile.write(url(in: shootFolder), version: version) { old in
            guard (old[key] as? [String: Any])?[name] == nil else { return old }
            var out = old
            var made = old[madeKey] as? [String: Any] ?? [:]
            made[name] = ["size": Int64(info.st_size), "mtime": modified]
            out["version"] = version
            out["photoshoot"] = photoshoot
            out[madeKey] = made
            return out
        }
    }

    /// The reels in the Videos folder that have no row yet, by path, with no checksum. One iCloud has not downloaded is
    /// left out, as `register` leaves any video. None when videos.json can't be read.
    static func unlistedReels(in shootFolder: URL) -> [OriginalEntry] {
        guard let files = VideosFolder.files(in: shootFolder), !files.isEmpty else { return [] }
        let made = madeReels(in: shootFolder)
        guard !made.isEmpty, let index = readChecked(in: shootFolder) else { return [] }
        return files.filter { index[$0.path] == nil && isMade($0, made) && !isInICloud($0.url) }.map { file in
            OriginalEntry(path: file.path, size: file.size, modified: Date(timeIntervalSince1970: file.mtime), captured: nil, bodySerial: nil,
                          imageUniqueID: nil, fileNumber: nil, shutterCount: nil, sha256: "", ingested: .distantPast, source: addedByHand)
        }
    }

    static func isUnlistedReel(_ url: URL, in shootFolder: URL) -> Bool {
        let path = Library.pathKey(url), folder = VideosFolder.folder(in: shootFolder)
        return unlistedReels(in: shootFolder).contains { Library.pathKey(folder.appending(path: $0.path)) == path }
    }

    /// Gives a reel its ordinary row, just before a backup first copies it. Nil when it is no longer there as it was.
    static func list(_ reel: OriginalEntry, in shootFolder: URL, photoshoot: String, cancel: IngestCancel, now: Date) throws -> OriginalEntry? {
        guard let files = VideosFolder.files(in: shootFolder) else { throw Ingest.Failure(message: BackupWords.videosGone) }
        guard let file = files.first(where: { $0.path == reel.path }), file.size == reel.size,
              abs(file.mtime - reel.modified.timeIntervalSince1970) < 1e-6 else { return nil }
        var row = reel
        row.sha256 = try Ingest.hash(file.url, cancel: cancel)
        row.ingested = now
        try add([row], in: shootFolder, photoshoot: photoshoot)
        return row
    }

    private static func isInICloud(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus).map { $0 != .current } ?? false
    }
}
