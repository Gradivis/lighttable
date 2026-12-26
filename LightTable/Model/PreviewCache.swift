//
//  PreviewCache.swift
//  LightTable
//
//  Alpha 49: every preview of an original or a final lives in LightTable's own cache on
//  this Mac, `~/Library/Application Support/LightTable/Previews/<key>/{originals,finals}/<path>-<12 hex>.webp`, never
//  in a photoshoot's folder (usually in iCloud Drive). The key is the record's id; the 12 hex are of the file's size
//  and modification date, so a changed file gets a new preview and nothing is ever hashed over a slow drive. A
//  manifest per photoshoot lists what was there, so its grid and its card still show while the originals' drive is
//  offline. Old `previews/` folders in a photoshoot's folder are only ever copied from, once, to seed the cache.
//

import CryptoKit
import Darwin
import Foundation
import ImageIO
import LightTableKit
import Observation

/// One preview to make: by copying an old one (`seed`) when there is one, else from the file itself.
struct PreviewWork: Hashable, Sendable {
    let side: PhotoshootSide
    /// The file's path in its folder, as picks.json keys it.
    let key: String
    let source: URL
    let target: URL
    let seed: URL?
}

/// What a side of a photoshoot has in the cache now, and what is still to make.
struct PreviewPlan {
    var shown: [String: URL] = [:]
    var work: [PreviewWork] = []
    var entries: [String: PreviewManifest.Entry] = [:]
}

enum PreviewCache {
    /// Never a real folder under the tests.
    nonisolated(unsafe) static var root: URL = NSClassFromString("XCTestCase") != nil
        ? FileManager.default.runTemporaryDirectory.appending(path: "LightTableTestPreviews-\(getpid())/Previews", directoryHint: .isDirectory)
        : URL.applicationSupportDirectory.appending(path: "LightTable/Previews", directoryHint: .isDirectory)
    /// An old preview in iCloud Drive that is only a placeholder is never copied (that would download it); it is made again.
    nonisolated(unsafe) static var isDownloaded: (URL) -> Bool = downloaded

    static let offlineLine = "Originals offline"
    static let offlineNote = "The drive with the originals is offline, preview only"
    static let offlineSymbol = "externaldrive.badge.exclamationmark"
    static let notDownloadedNote = "Not downloaded from iCloud yet"

    // MARK: Where

    private static let lock = NSLock()
    nonisolated(unsafe) private static var keys: [String: String] = [:]

    static func forgetKeys() { lock.withLock { keys = [:] } }

    /// The record's id; `<id>-<8 hex of its folder>` when another photoshoot with the same id and another working copy
    /// already has `<id>`; `path-<16 hex of its folder>` for a record with no usable id.
    static func key(for shoot: Photoshoot) -> String {
        let path = shoot.folder.standardizedFileURL.path
        let id = shoot.record.id
        let usable = !id.isEmpty && id != "." && id != ".." && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        guard usable else { return "path-" + hex(path).prefix(16) }
        let memo = [root.path, id, shoot.record.photoDumpPath, path].joined(separator: "\n")
        if let known = lock.withLock({ keys[memo] }) { return known }
        let manifest = PreviewManifest.read(in: root.appending(path: id, directoryHint: .isDirectory))
        let owner = manifest.photoDumpPath
        // Review fix: with no manifest yet nothing is settled (another photoshoot with this id may claim it first), so
        // the answer is not remembered and is asked again next time.
        guard !owner.isEmpty else { return id }
        // Alpha 51: the same photoshoot folder keeps its previews after Relink Originals changes photoDumpPath.
        let key = owner == shoot.record.photoDumpPath || manifest.folder == path ? id : "\(id)-\(hex(path).prefix(8))"
        lock.withLock { keys[memo] = key }
        return key
    }

    static func folder(for shoot: Photoshoot) -> URL { root.appending(path: key(for: shoot), directoryHint: .isDirectory) }

    static func sideFolder(_ side: PhotoshootSide, in dir: URL) -> URL { dir.appending(path: side.rawValue, directoryHint: .isDirectory) }

    static func stamp(_ url: URL) -> FileStamp? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true, let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        return FileStamp(size: Int64(size), modified: date.timeIntervalSince1970)
    }

    /// The first 12 hex of SHA-256 of "size mtime", as alpha 39 named finals' previews.
    static func digest(_ stamp: FileStamp) -> String { String(hex("\(stamp.size) \(stamp.modified)").prefix(12)) }

    /// `<path>-<digest>.webp`, inside the side's folder.
    static func name(_ key: String, stamp: FileStamp, ext: String = "webp") -> String { "\(key)-\(digest(stamp)).\(ext)" }

    /// Alpha 70: `<path>-<PreviewKey digest>.webp`, the name of every new preview.
    static func name(_ key: String, digest: String, ext: String = "webp") -> String { "\(key)-\(digest).\(ext)" }

    /// Alpha 70: the PreviewKey digest of a file on this side. Nil (a link, gone) means new previews keep the old name.
    /// No sidecar yet, on either side: today's previews are ImageIO decodes that an XMP does not change, and keying them
    /// by it would blank the card and redo the preview on every XMP write. The slice that renders previews through the
    /// engine passes `LightCraft.sidecar(of:)` here for originals.
    /// P0-FIX: named under `PreviewKey.plainDecodeEngine`, never the current engine version: an ImageIO decode does not
    /// change with the engine, and a bump that renamed them remade every preview of a photoshoot at launch (alpha 174).
    static func digest(_ side: PhotoshootSide, of file: URL) -> String? {
        PreviewKey.digest(original: file, sidecar: nil, engine: PreviewKey.plainDecodeEngine)
    }

    /// FX1: the digests the file's previews had under earlier engine versions, newest first. P0-FIX: each is as good as
    /// the current name (the same decode), so a hit on one is shown and not made again.
    static func olderDigests(_ side: PhotoshootSide, of file: URL) -> [String] {
        guard let stamp = Cleanup.stamp(file), stamp.regular else { return [] }
        return PreviewKey.plainDecodeOlderEngines.map { PreviewKey.digest(original: stamp, sidecar: nil, engine: $0) }
    }

    /// FX1: whether `preview` is one of `key`'s previews from an earlier engine, to be shown while it is made again.
    static func isOlder(_ preview: URL, _ key: String, older: [String]) -> Bool {
        older.contains { d in ["webp", "jpg"].contains { preview.path.hasSuffix("/" + name(key, digest: d, ext: $0)) } }
    }

    /// The name a new preview is made under.
    static func newName(_ key: String, stamp: FileStamp, digest: String?, ext: String = "webp") -> String {
        digest.map { name(key, digest: $0, ext: ext) } ?? name(key, stamp: stamp, ext: ext)
    }

    /// The preview there is now: the WebP, else a JPEG copied from before alpha 38. Alpha 70: under the PreviewKey name
    /// first, then the old name (original's stamp only) as a fallback, so no preview made before is made again. FX1: then
    /// under each `older` engine's digest, newest first.
    /// SPEED-PLAN: each name is made and looked for only once the ones before it are not there; `older` most of all, six
    /// digests a file, for a photoshoot whose previews are all under the current name.
    static func existing(_ side: PhotoshootSide, _ key: String, stamp: FileStamp, digest: String? = nil, older: @autoclosure () -> [String] = [], in dir: URL) -> URL? {
        let folder = sideFolder(side, in: dir)
        func found(_ name: (_ ext: String) -> String) -> URL? {
            for ext in ["webp", "jpg"] {
                let url = folder.appending(path: name(ext))
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
            return nil
        }
        if let digest, let url = found({ name(key, digest: digest, ext: $0) }) { return url }
        if let url = found({ name(key, stamp: stamp, ext: $0) }) { return url }
        for digest in older() { if let url = found({ name(key, digest: digest, ext: $0) }) { return url } }
        return nil
    }

    // MARK: Plans

    /// Reads nothing but each file's size and date (and the names of old previews); writes nothing.
    static func plan(_ side: PhotoshootSide, files: [URL], listed folder: URL, shoot: Photoshoot) -> PreviewPlan {
        let dir = self.folder(for: shoot)
        let index = side == .originals ? OriginalsIndex.read(in: shoot.folder) : [:]
        var plan = PreviewPlan()
        for file in files {
            let key = Originals.key(file, in: folder)
            guard let stamp = stamp(file) else { continue }
            let fresh = digest(side, of: file)
            let hit = existing(side, key, stamp: stamp, digest: fresh, older: olderDigests(side, of: file), in: dir)
            if let hit {
                plan.shown[key] = hit
                plan.entries[key] = .init(size: stamp.size, mtime: stamp.modified, preview: Ingest.relative(hit, in: sideFolder(side, in: dir)))
                // P0-FIX: one named under an earlier engine is the same decode, so it is kept, not made again (FX1 remade it).
                continue
            }
            plan.entries[key] = .init(size: stamp.size, mtime: stamp.modified, preview: nil)
            let seed = legacy(side, key, stamp: stamp, index: index, in: shoot.folder)
            let target = sideFolder(side, in: dir).appending(path: newName(key, stamp: stamp, digest: fresh, ext: seed?.pathExtension.lowercased() == "jpg" ? "jpg" : "webp"))
            plan.work.append(PreviewWork(side: side, key: key, source: file, target: target, seed: seed))
        }
        return plan
    }

    /// An old preview in the photoshoot's own `previews/` folder (alpha 36 to 48) for this very file, downloaded.
    static func legacy(_ side: PhotoshootSide, _ key: String, stamp: FileStamp, index: [String: OriginalEntry], in shootFolder: URL) -> URL? {
        let candidates: [URL]
        switch side {
        case .originals:
            guard let entry = index[key], entry.size == stamp.size else { return nil }
            candidates = Previews.all(for: entry, in: shootFolder)
        case .finals:
            let url = shootFolder.appending(path: Previews.folderName, directoryHint: .isDirectory)
                .appending(path: FinalsPreviews.folderName, directoryHint: .isDirectory).appending(path: name(key, stamp: stamp))
            candidates = FileManager.default.fileExists(atPath: url.path) ? [url] : []
        }
        return candidates.first(where: isDownloaded)
    }

    /// The preview a card can show for one file, without making or copying anything.
    static func cached(_ side: PhotoshootSide, _ key: String, file: URL, shoot: Photoshoot, index: [String: OriginalEntry]) -> URL? {
        guard let stamp = stamp(file) else { return nil }
        return existing(side, key, stamp: stamp, digest: digest(side, of: file), older: olderDigests(side, of: file), in: folder(for: shoot)) ?? legacy(side, key, stamp: stamp, index: index, in: shoot.folder)
    }

    /// The side's files and previews as the manifest last saw them, for a folder that can't be reached now.
    /// Review fix: only a manifest of this version written for this very record and folder is used; one for another
    /// working copy (or Finals folder), or from a newer LightTable, lists nothing.
    /// Alpha 51 review fix 3: a manifest this photoshoot's folder wrote before a relink (or an undo) still lists its
    /// originals offline: the relative paths are the same in either place.
    static func relinkedFrom(_ manifest: PreviewManifest.Contents, _ shoot: Photoshoot) -> Bool {
        manifest.folder == shoot.folder.standardizedFileURL.path
            && (shoot.record.originalsRelinked || shoot.record.previousOriginals.contains { $0.path == manifest.photoDumpPath })
    }

    static func offline(_ side: PhotoshootSide, shoot: Photoshoot, in dir: URL? = nil) -> (files: [URL], previews: [String: URL]) {
        let dir = dir ?? folder(for: shoot)
        let manifest = PreviewManifest.read(in: dir)
        guard !manifest.newer, manifest.photoshoot == shoot.record.id,
              side == .originals ? manifest.photoDumpPath == shoot.record.photoDumpPath || relinkedFrom(manifest, shoot)
                                 : manifest.finalsPath == shoot.record.finalsPath
        else { return ([], [:]) }
        let entries = manifest.files(side)
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        var previews: [String: URL] = [:]
        for (key, entry) in entries {
            guard let preview = entry.preview else { continue }
            let url = sideFolder(side, in: dir).appending(path: preview)
            if FileManager.default.fileExists(atPath: url.path) { previews[key] = url }
        }
        let keys = entries.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return (keys.map { folder.appending(path: $0) }, previews)
    }

    // MARK: Making

    /// Copies the seed, else decodes the source; nil when neither gives a preview.
    static func make(_ work: PreviewWork) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: work.target.path) { return work.target }
        if let seed = work.seed, copy(seed, to: work.target) { return work.target }
        let webp = work.target.deletingPathExtension().appendingPathExtension("webp")
        if fm.fileExists(atPath: webp.path) { return webp }
        // Review fix: a file iCloud has not downloaded is never read (reading it would download it, and over a whole
        // photoshoot that is a mass download); its preview is made once it is downloaded.
        guard isDownloaded(work.source) else { return nil }
        return Previews.write(from: work.source, to: webp) ? webp : nil
    }

    /// Off the main actor, always (SE-0338). `notDownloaded` when nothing was made because the file is an iCloud placeholder.
    nonisolated static func making(_ work: PreviewWork) async -> (url: URL?, notDownloaded: Bool) {
        if let url = make(work) { return (url, false) }
        return (nil, !isDownloaded(work.source))
    }

    /// Ingest's preview phase: one original just copied in.
    @discardableResult
    static func make(_ side: PhotoshootSide, key: String, source: URL, shoot: Photoshoot) -> URL? {
        guard let stamp = stamp(source) else { return nil }
        let dir = folder(for: shoot)
        let fresh = digest(side, of: source)
        if let hit = existing(side, key, stamp: stamp, digest: fresh, older: olderDigests(side, of: source), in: dir) { return hit }
        return make(PreviewWork(side: side, key: key, source: source, target: sideFolder(side, in: dir).appending(path: newName(key, stamp: stamp, digest: fresh)), seed: nil))
    }

    /// Byte for byte, to a hidden partial file then renamed; the old file is only read.
    private static func copy(_ seed: URL, to target: URL) -> Bool {
        guard within(target, root), let data = try? Data(contentsOf: seed), !data.isEmpty else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).partial")
        do {
            try data.write(to: partial)
            try fm.moveItem(at: partial, to: target)
        } catch { try? fm.removeItem(at: partial) }
        return fm.fileExists(atPath: target.path)
    }

    /// The camera's embedded JPEG first (fast, especially over a network drive); the file is developed only when it
    /// has none or the one it has is smaller than the preview (1600 px, or the image itself if smaller).
    static func image(_ url: URL) -> (image: CGImage, embedded: Bool)? {
        // Alpha 68: a RAF ImageIO cannot read falls back to the JPEG in its header.
        let raf = { RafPreview.image(url, maxPixelSize: Previews.pixelSize).map { ($0, true) } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return raf() }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longEdge = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].compactMap { (props?[$0] as? NSNumber)?.intValue }.max()
        let wanted = min(Previews.pixelSize, longEdge ?? Previews.pixelSize)
        let embedded = thumbnail(source, from: nil)
        if let embedded, max(embedded.width, embedded.height) >= wanted { return (embedded, true) }
        if let full = thumbnail(source, from: kCGImageSourceCreateThumbnailFromImageAlways) { return (full, false) }
        return raf() ?? embedded.map { ($0, true) }
    }

    /// The whole file decoded by ImageIO (for a camera raw file, a full develop), then scaled to the preview's size;
    /// for measuring against the embedded JPEG.
    static func developed(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let scale = min(1, Double(Previews.pixelSize) / Double(max(full.width, full.height)))
        let width = Int((Double(full.width) * scale).rounded()), height = Int((Double(full.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// With no option, only a thumbnail already in the file (scaled down to the preview's size).
    private static func thumbnail(_ source: CGImageSource, from option: CFString?) -> CGImage? {
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: Previews.pixelSize]
        if let option { options[option] = true }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Settings: its size, and Clear previews

    static func usage(root: URL = root) -> (files: Int, bytes: Int64) {
        var files = 0, bytes: Int64 = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return (0, 0) }
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            files += 1
            bytes += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return (files, bytes)
    }

    struct Refusal: Equatable {
        var name: String
        var reason: String
    }

    struct ClearOutcome: Equatable {
        var removed = 0
        var refused: [Refusal] = []
        /// Set when nothing at all was cleared, saying why.
        var refusal: String?
    }

    /// Review fix (must-fix): why `root` may not be cleared, or nil. Never through a link (the folder itself or the
    /// LightTable folder holding it), and only the cache's own `Previews` folder, by its real path.
    static func clearRefusal(_ root: URL) -> String? {
        let path = root.standardizedFileURL.path
        for step in [path, (path as NSString).deletingLastPathComponent] {
            var info = stat()
            if lstat(step, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                return "The Previews folder is reached through a link, so nothing was cleared."
            }
        }
        let expected = resolved(self.root.deletingLastPathComponent().path) + "/Previews"
        guard let realRoot = real(path), realRoot != "/", (realRoot as NSString).lastPathComponent == "Previews", realRoot == expected else {
            return "That folder is not LightTable's own Previews folder, so nothing was cleared."
        }
        return nil
    }

    /// Removes the cache's own files: only regular files whose real path is inside the cache's real root. A link is
    /// never followed or removed, nor anything else that is not a plain file; a root not named Previews is refused.
    static func clear(root: URL = root) -> ClearOutcome {
        var outcome = ClearOutcome()
        var info = stat()
        guard lstat(root.standardizedFileURL.path, &info) == 0 else { return outcome }
        if let reason = clearRefusal(root) {
            outcome.refusal = reason
            return outcome
        }
        guard let realRoot = real(root.path) else { return outcome }
        let fm = FileManager.default
        var folders: [String] = []
        guard let walk = fm.enumerator(atPath: realRoot) else { return outcome }
        for case let relative as String in walk {
            let path = realRoot + "/" + relative
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: folders.append(path)
            case S_IFREG:
                guard let folder = real((path as NSString).deletingLastPathComponent), within(folder, realRoot) else {
                    outcome.refused.append(Refusal(name: relative, reason: "outside the previews folder"))
                    continue
                }
                if (try? fm.removeItem(atPath: folder + "/" + (path as NSString).lastPathComponent)) != nil { outcome.removed += 1 }
            case S_IFLNK: outcome.refused.append(Refusal(name: relative, reason: "a link; links are never followed"))
            default: outcome.refused.append(Refusal(name: relative, reason: "not a file"))
            }
        }
        // Emptied folders, deepest first; rmdir removes only an empty one.
        for folder in folders.sorted(by: { $0.count > $1.count }) { rmdir(folder) }
        forgetKeys()
        return outcome
    }

    // MARK: Helpers

    /// Only a file iCloud says is a placeholder counts as not downloaded; anything else is read (and fails as itself).
    private static func downloaded(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]) else { return true }
        return values.isUbiquitousItem == true ? values.ubiquitousItemDownloadingStatus == .current : true
    }

    private static func hex(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func within(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }

    /// Inside the cache, by the folder's real path (the file itself may not exist yet).
    static func within(_ url: URL, _ root: URL) -> Bool {
        !url.pathComponents.contains("..") && within(resolved(url.deletingLastPathComponent().path), resolved(root.path))
    }

    /// The real path of the deepest folder that exists, with the rest of the path after it.
    static func resolved(_ path: String) -> String {
        var folder = URL(fileURLWithPath: path).standardizedFileURL.path
        var tail: [String] = []
        while real(folder) == nil, folder != "/" {
            tail.insert((folder as NSString).lastPathComponent, at: 0)
            folder = (folder as NSString).deletingLastPathComponent
        }
        return ([real(folder) ?? folder] + tail).joined(separator: "/")
    }
}

/// `<cache>/<key>/manifest.json`, version 1: the photoshoot's folders and, per side, each file's size, date and preview,
/// so the grid and the card work while the drive is offline. LightTable's own cache, not a user record, but written by
/// the record rules (coordinated atomic replace, unknown keys kept, a newer one never rewritten).
enum PreviewManifest {
    static let fileName = "manifest.json"
    static let version = 1
    static let newerNote = "The preview list is from a newer LightTable"

    struct Entry: Equatable {
        var size: Int64
        var mtime: Double
        /// Relative to the side's folder in the cache; nil while there is none.
        var preview: String?
    }

    struct Contents: Equatable {
        var photoshoot = ""
        var folder = ""
        var photoDumpPath = ""
        var finalsPath = ""
        var originals: [String: Entry] = [:]
        var finals: [String: Entry] = [:]
        var newer = false

        func files(_ side: PhotoshootSide) -> [String: Entry] { side == .originals ? originals : finals }
    }

    static func url(in dir: URL) -> URL { dir.appending(path: fileName) }

    struct Refused: LocalizedError {
        let errorDescription: String?
    }

    /// Review fix: the manifest's folder must be inside the cache by its real path (a key folder that is a link out of
    /// it is refused).
    private static func inside(_ file: URL) throws {
        guard PreviewCache.within(file, PreviewCache.root) else {
            throw Refused(errorDescription: "\(fileName) would be written outside the previews folder, so it was not written")
        }
    }

    static func read(in dir: URL) -> Contents {
        guard let json = JSONFile.read(url(in: dir)) else { return Contents() }
        let newer = JSONFile.refusal(json, name: fileName, current: version) != nil
        func entries(_ value: Any?) -> [String: Entry] {
            (value as? [String: Any] ?? [:]).reduce(into: [:]) { out, item in
                guard let o = item.value as? [String: Any] else { return }
                out[item.key] = Entry(size: (o["size"] as? NSNumber)?.int64Value ?? 0, mtime: (o["mtime"] as? NSNumber)?.doubleValue ?? 0,
                                      preview: o["preview"] as? String)
            }
        }
        return Contents(photoshoot: json["photoshoot"] as? String ?? "", folder: json["folder"] as? String ?? "",
                        photoDumpPath: json["photoDumpPath"] as? String ?? "", finalsPath: json["finalsPath"] as? String ?? "",
                        originals: entries(json["originals"]), finals: entries(json["finals"]), newer: newer)
    }

    /// The side as just listed: its rows become exactly these (a file gone from the folder leaves the manifest; this is
    /// a cache), each keeping keys this version doesn't know. Written only when something changed, unless `force`.
    static func record(_ side: PhotoshootSide, _ entries: [String: Entry], shoot: Photoshoot, force: Bool = false) throws {
        try record(side, entries, photoshoot: shoot.record.id, folder: shoot.folder.standardizedFileURL.path,
                   photoDumpPath: shoot.record.photoDumpPath, finalsPath: shoot.record.finalsPath, in: PreviewCache.folder(for: shoot), force: force)
    }

    static func record(_ side: PhotoshootSide, _ entries: [String: Entry], photoshoot: String, folder: String, photoDumpPath: String,
                       finalsPath: String, in dir: URL, force: Bool = false) throws {
        let file = url(in: dir)
        try inside(file)
        if let old = JSONFile.read(file), let refusal = JSONFile.refusal(old, name: fileName, current: version) { throw refusal }
        let current = read(in: dir)
        // Review fix: never written over the manifest of another photoshoot or working copy.
        // Alpha 51 review fix 3: the same photoshoot (its id and its folder) may change its originals location (Relink).
        let samePhotoshoot = current.photoshoot == photoshoot && current.folder == folder
        if (!current.photoshoot.isEmpty && current.photoshoot != photoshoot)
            || (!samePhotoshoot && !current.photoDumpPath.isEmpty && current.photoDumpPath != photoDumpPath) {
            throw Refused(errorDescription: "\(fileName) belongs to another photoshoot, so it was left as it is")
        }
        // FX1: a row's preview is never replaced by nil, only by a new preview, so an interrupted remake (an engine bump,
        // a slow drive) never loses what the offline grid and card show.
        var entries = entries
        for (key, entry) in entries where entry.preview == nil {
            if let kept = current.files(side)[key]?.preview { entries[key]?.preview = kept }
        }
        if !force, current.photoshoot == photoshoot, current.folder == folder, current.photoDumpPath == photoDumpPath,
           current.finalsPath == finalsPath, current.files(side) == entries { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONFile.write(file, version: version) { old in
            var out = old
            out["photoshoot"] = photoshoot
            out["folder"] = folder
            out["photoDumpPath"] = photoDumpPath
            out["finalsPath"] = finalsPath
            let previous = old[side.rawValue] as? [String: Any] ?? [:]
            out[side.rawValue] = entries.reduce(into: [String: Any]()) { map, item in
                var o = previous[item.key] as? [String: Any] ?? [:]
                o["size"] = item.value.size
                o["mtime"] = item.value.mtime
                o["preview"] = item.value.preview ?? NSNull()
                map[item.key] = o
            }
            for other in PhotoshootSide.allCases where out[other.rawValue] == nil { out[other.rawValue] = [String: Any]() }
            return out
        }
    }

    /// Previews made since the side was recorded, by its rows; rows it doesn't have are left alone.
    static func setPreviews(_ side: PhotoshootSide, _ previews: [String: String], in dir: URL) throws {
        guard !previews.isEmpty else { return }
        try inside(url(in: dir))
        guard FileManager.default.fileExists(atPath: url(in: dir).path) else { return }
        try JSONFile.write(url(in: dir), version: version) { old in
            var out = old
            var map = old[side.rawValue] as? [String: Any] ?? [:]
            for (key, preview) in previews {
                guard var o = map[key] as? [String: Any] else { continue }
                o["preview"] = preview
                map[key] = o
            }
            out[side.rawValue] = map
            return out
        }
    }
}

/// Alpha 49: making a side's previews once its screen opens, a few at a time off the main thread (3 over a network
/// drive, half the cores on this Mac's own), the tiles on screen first, then in path order. One job per screen: starting
/// it again while it runs only adds work it doesn't have. Stopped when the side or the screen changes, or by Stop,
/// checked between files. What it made goes into the manifest in batches.
@MainActor
@Observable
final class PreviewJob {
    static let stopLabel = "Stop"

    /// Combined pass F: a quarter of the cores, at most 4, on this Mac's own drive (it was half, and a 700-file
    /// photoshoot held LightTable at about 80% CPU for two minutes); 3 over a network drive, where the wait is the network.
    nonisolated static func concurrency(local: Bool, cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        local ? min(4, max(1, cores / 4)) : 3
    }

    /// Combined pass F: how many workers may take a file now: one while the system says memory is short or the Mac is
    /// hot, else all of them. The others wait and take files again once it has passed.
    nonisolated static func allowed(_ workers: Int, memoryShort: Bool, thermal: ProcessInfo.ThermalState) -> Int {
        memoryShort || thermal == .serious || thermal == .critical ? 1 : workers
    }

    nonisolated static func allowedNow(_ workers: Int) -> Int {
        allowed(workers, memoryShort: MemoryPressure.shared.isShort, thermal: ProcessInfo.processInfo.thermalState)
    }

    nonisolated static func concurrency(for folder: URL) -> Int {
        concurrency(local: (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) != false)
    }

    /// The keys of the tiles on screen now.
    @ObservationIgnored var visible: Set<String> = []
    /// Called after each file (the tests).
    @ObservationIgnored var observer: ((String) -> Void)?
    private(set) var made: [String: URL] = [:]
    private(set) var failed: Set<String> = []
    private(set) var notDownloaded: Set<String> = []
    private(set) var done = 0
    private(set) var total = 0
    private(set) var running = false
    private(set) var side: PhotoshootSide?

    @ObservationIgnored private var pending: [PreviewWork] = []
    @ObservationIgnored private var queued: Set<URL> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var dir: URL?
    @ObservationIgnored private var unsaved: [String: String] = [:]
    @ObservationIgnored private var lastSave = Date()

    var counts: String { "\(min(done + 1, total).formatted()) of \(total.formatted())" }
    var line: String? { running ? "Making previews \(counts)" : nil }

    func start(_ work: [PreviewWork], side: PhotoshootSide, shoot: Photoshoot, concurrency: Int) {
        if running, self.side != side { stop() }
        if !running {
            made = [:]
            failed = []
            notDownloaded = []
            done = 0
            total = 0
            pending = []
            queued = []
            self.side = side
            dir = PreviewCache.folder(for: shoot)
        }
        let new = work.filter { !queued.contains($0.target) }
        guard !new.isEmpty else { return }
        queued.formUnion(new.map(\.target))
        pending += new.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        total += new.count
        guard !running else { return }
        running = true
        generation += 1
        let generation = generation
        // Combined pass F: at utility priority, so the tiles' own decodes and the window come first.
        let workers = max(1, concurrency)
        task = Task(priority: .utility) { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for worker in 0..<workers {
                    group.addTask(priority: .utility) { [weak self] in
                        while true {
                            while worker >= PreviewJob.allowedNow(workers), await self?.hasWork == true, !Task.isCancelled {
                                try? await Task.sleep(for: .milliseconds(500))
                            }
                            guard let item = await self?.next() else { break }
                            let made = await PreviewCache.making(item)
                            await self?.finish(item, made.url, notDownloaded: made.notDownloaded)
                        }
                    }
                }
            }
            self?.end(generation)
        }
    }

    func stop() {
        guard running else { return }
        task?.cancel()
        pending = []
        running = false
        save()
    }

    /// Returns once the job and its last manifest write are over.
    func finished() async {
        await task?.value
        await saving?.value
    }

    private var hasWork: Bool { running && !pending.isEmpty }

    private func next() -> PreviewWork? {
        guard running, !Task.isCancelled, !pending.isEmpty else { return nil }
        let i = pending.firstIndex { visible.contains($0.key) } ?? 0
        return pending.remove(at: i)
    }

    private func finish(_ item: PreviewWork, _ url: URL?, notDownloaded placeholder: Bool = false) {
        guard item.side == side else { return }
        done += 1
        if let url {
            made[item.key] = url
            if let dir { unsaved[item.key] = Ingest.relative(url, in: PreviewCache.sideFolder(item.side, in: dir)) }
        } else if placeholder {
            notDownloaded.insert(item.key)
        } else {
            failed.insert(item.key)
        }
        observer?(item.key)
        if unsaved.count >= 50 || Date().timeIntervalSince(lastSave) > 5 { save() }
    }

    private func end(_ generation: Int) {
        guard generation == self.generation else { return }
        running = false
        save()
        if !made.isEmpty { MobileMirrorJob.shared.changed() }
    }

    private func save() {
        lastSave = Date()
        guard let dir, let side, !unsaved.isEmpty else { return }
        let batch = unsaved, previous = saving
        unsaved = [:]
        saving = Task.detached(priority: .utility) {
            await previous?.value
            try? PreviewManifest.setPreviews(side, batch, in: dir)
        }
    }
}

/// Combined pass F: whether the system has said memory is short (a warning or critical, until it says normal again),
/// for the preview job to slow down to one file at a time. SPEED-KEEP: and for the engine to keep fewer originals.
final class MemoryPressure: @unchecked Sendable {
    static let shared = MemoryPressure()
    private let lock = NSLock()
    private var short = false
    private var listeners: [@Sendable (Bool) -> Void] = []
    private let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))

    private init() {
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.source.data
            self.set(short: event.contains(.warning) || event.contains(.critical))
        }
        source.resume()
    }

    var isShort: Bool { lock.withLock { short } }

    /// Told off the main thread when memory becomes short, and when it no longer is.
    func onChange(_ listener: @escaping @Sendable (_ short: Bool) -> Void) { lock.withLock { listeners.append(listener) } }

    /// The system's word (or a test's).
    func set(short now: Bool) {
        let told = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            guard short != now else { return [] }
            short = now
            return listeners
        }
        told.forEach { $0(now) }
    }
}
