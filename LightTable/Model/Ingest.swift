//
//  Ingest.swift
//  LightTable
//
//  Alpha 36: Add from a Card or Folder (docs/PHOTOSHOOT.md, ADR 0008). The chosen files are
//  copied into the photoshoot's working copy under `<capture date>/`, names and modification times kept, each counted
//  only when a SHA-256 taken while reading the source matches one taken by reading the copy back. The source is only
//  ever read. Copies are made read-only and never rewritten. The originals index (originals.json) sits beside
//  photoshoot.json; the previews (alpha 49) go to LightTable's own cache on this Mac (PreviewCache). Both can be rebuilt.
//  Alpha 50: the copy is its own step, journalled in ingest-run.json and run by an app-level IngestJob (IngestJob.swift);
//  previews are made afterwards by the photoshoot screen's PreviewJob.
//

import CWebP
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One original as originals.json records it, keyed by its path in the working copy (`2026-11-15/IMG_0142.CR3`).
struct OriginalEntry: Equatable {
    var path: String
    var size: Int64
    var modified: Date
    /// The camera's own clock, as written (no time zone), with sub-seconds when the camera gives them.
    var captured: String?
    var bodySerial: String?
    var imageUniqueID: String?
    /// The four digits at the end of the file name's stem (IMG_0142, 5DM02203).
    var fileNumber: Int?
    /// The camera's own image or shutter count, when it writes one.
    var shutterCount: Int?
    var sha256: String
    var ingested: Date
    var source: String
    /// Alpha 37's `removed`: when Batch delete moved it to the Trash. Alpha 50: such a row is not "already ingested".
    var removed: Date? = nil

    var name: String { (path as NSString).lastPathComponent }
    var stem: String { (name as NSString).deletingPathExtension }
}

/// What the camera wrote into a file, read with ImageIO; every field may be missing.
struct CaptureFacts: Equatable {
    var day: String?
    var captured: String?
    var bodySerial: String?
    var imageUniqueID: String?
    var shutterCount: Int?

    static func read(_ url: URL) -> CaptureFacts {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return CaptureFacts() }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        var facts = CaptureFacts()
        // "2026:11:15 12:00:00", the camera's local time.
        // An unset clock ("0000:00:00 00:00:00", blanks) is no date: the modification day stands in for it.
        if let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String, raw.count >= 19,
           let date = ExportSubfolder.capture(exifText: raw)?.day {
            facts.day = date
            facts.captured = date + "T" + raw.dropFirst(11).prefix(8)
            if let sub = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String, !sub.isEmpty { facts.captured! += "." + sub }
        }
        func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        facts.bodySerial = text(exif[kCGImagePropertyExifBodySerialNumber]) ?? text(aux[kCGImagePropertyExifAuxSerialNumber])
        facts.imageUniqueID = text(exif[kCGImagePropertyExifImageUniqueID])
        facts.shutterCount = (aux[kCGImagePropertyExifAuxImageNumber] as? NSNumber)?.intValue
        return facts
    }

    /// The last four digits of a stem, the camera's file number: any `<prefix><4 digits>`, not only IMG_####.
    static func fileNumber(_ name: String) -> Int? {
        let stem = (name as NSString).deletingPathExtension
        guard stem.count >= 4 else { return nil }
        let tail = stem.suffix(4)
        return tail.allSatisfy(\.isASCII) && tail.allSatisfy(\.isNumber) ? Int(tail) : nil
    }
}

/// originals.json, beside photoshoot.json: `{"version": 1, "photoshoot": <id>, "originals": {<path>: {...}}}`.
enum OriginalsIndex {
    static let fileName = "originals.json"
    static let version = 1

    private static let stamps: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// For showing only (an info panel, a preview lookup): empty when originals.json can't be read yet.
    static func read(in shootFolder: URL) -> [String: OriginalEntry] { readChecked(in: shootFolder) ?? [:] }

    /// Alpha 55: nil while originals.json is still downloading from iCloud or can't be read, which is not "no originals":
    /// ingest, backup, Clean Up, Relink and the card's marks refuse rather than take every file as new. A missing or
    /// blank file is a photoshoot with no originals yet.
    static func readChecked(in shootFolder: URL) -> [String: OriginalEntry]? { rows(RecordStore.url(fileName, in: shootFolder), key: "originals") }

    /// The rows under `key` of an index in originals.json's shape (videos.json shares it), or nil as readChecked says.
    static func rows(_ url: URL, key: String) -> [String: OriginalEntry]? {
        var json: [String: Any]?
        var error: NSError?
        var unreadable = false
        FileReads.note(url)
        if JSONFile.stillDownloading(url) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            json = JSONFile.read(url)
            if json == nil { unreadable = !JSONFile.isBlank(url) }
        }
        if json == nil, unreadable || (error != nil && FileManager.default.fileExists(atPath: url.path)) { return nil }
        let originals = json?[key] as? [String: Any] ?? [:]
        return originals.reduce(into: [:]) { out, item in
            guard let o = item.value as? [String: Any], let sha = o["sha256"] as? String else { return }
            out[item.key] = OriginalEntry(
                path: item.key, size: (o["size"] as? NSNumber)?.int64Value ?? 0,
                modified: (o["mtime"] as? String).flatMap(date) ?? .distantPast,
                captured: o["captured"] as? String, bodySerial: o["bodySerial"] as? String, imageUniqueID: o["imageUniqueID"] as? String,
                fileNumber: (o["fileNumber"] as? NSNumber)?.intValue, shutterCount: (o["shutterCount"] as? NSNumber)?.intValue,
                sha256: sha, ingested: (o["ingested"] as? String).flatMap(date) ?? .distantPast, source: o["source"] as? String ?? "",
                removed: (o["removed"] as? String).flatMap(date))
        }
    }

    /// SELECT-FREEZE: the stamps this file writes (`2026-12-18T17:33:01Z`, UTC) read by hand. NSISO8601DateFormatter
    /// set ICU's date symbols up again on every parse, which a sample of a frozen select-all showed as most of the main
    /// thread. Anything else (an offset, a field out of range, a hand-edited stamp) still goes to the formatter.
    static func date(_ text: String) -> Date? {
        let u = Array(text.utf8)
        guard u.count == 20, u[4] == UInt8(ascii: "-"), u[7] == UInt8(ascii: "-"), u[10] == UInt8(ascii: "T"),
              u[13] == UInt8(ascii: ":"), u[16] == UInt8(ascii: ":"), u[19] == UInt8(ascii: "Z") else { return stamps.date(from: text) }
        func number(_ range: Range<Int>) -> Int32? {
            var value: Int32 = 0
            for i in range {
                let digit = u[i] &- UInt8(ascii: "0")
                guard digit < 10 else { return nil }
                value = value * 10 + Int32(digit)
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19) else { return stamps.date(from: text) }
        var parts = tm(tm_sec: second, tm_min: minute, tm_hour: hour, tm_mday: day, tm_mon: month - 1, tm_year: year - 1900,
                       tm_wday: 0, tm_yday: 0, tm_isdst: 0, tm_gmtoff: 0, tm_zone: nil)
        let seconds = timegm(&parts)
        // timegm rolls an out-of-range field over (31 February); the formatter refuses those, so they go to it.
        guard parts.tm_year == year - 1900, parts.tm_mon == month - 1, parts.tm_mday == day,
              parts.tm_hour == hour, parts.tm_min == minute, parts.tm_sec == second else { return stamps.date(from: text) }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Review fix 3: why nothing of the photoshoot `name` may be deleted now, or nil: originals.json downloading (try
    /// again in a moment), from a newer LightTable, or there and unreadable (it may be damaged; that won't pass by itself).
    static func deleteRefusal(name: String, in shootFolder: URL) -> (reason: String, notice: String)? {
        let url = RecordStore.url(fileName, in: shootFolder)
        if JSONFile.stillDownloading(url) { return (notReadyReason, notReady("nothing was deleted")) }
        if readChecked(in: shootFolder) == nil {
            return ("\(name)'s originals.json can't be read (it may be damaged); open the photoshoot's folder to check it, or restore it from a .bak copy beside it if there is one",
                    "\(name): originals.json can't be read (it may be damaged), so nothing was deleted. Open the photoshoot's folder to check it, or restore it from a .bak copy beside it if there is one.")
        }
        if let json = JSONFile.read(url), JSONFile.refusal(json, name: fileName, current: version) != nil {
            if JSONFile.version(of: json) == .unknown {
                return ("\(name)'s originals.json has a version this LightTable does not know",
                        "\(name): originals.json has a version this LightTable does not know, so nothing was deleted.")
            }
            return ("\(name)'s originals.json was written by a newer LightTable",
                    "\(name): originals.json was written by a newer LightTable, so nothing was deleted.")
        }
        return nil
    }

    /// Review fix 4: a row marked removed whose file is still at its place in the working copy, the same size, was
    /// not removed (a Batch Delete run that ended between marking and moving): every reader takes it as present.
    static func healed(_ index: [String: OriginalEntry], workingCopy: URL?) -> [String: OriginalEntry] {
        guard let workingCopy else { return index }
        return index.mapValues { e in
            guard e.removed != nil, stillThere(e, in: workingCopy) else { return e }
            var out = e
            out.removed = nil
            return out
        }
    }

    static func stillThere(_ e: OriginalEntry, in workingCopy: URL) -> Bool {
        guard let url = OriginalPath.safe(e.path, in: workingCopy) else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && Int64(info.st_size) == e.size
    }

    /// `readChecked`, with marks on originals still in `workingCopy` taken as stale.
    static func readChecked(in shootFolder: URL, workingCopy: URL?) -> [String: OriginalEntry]? {
        readChecked(in: shootFolder).map { healed($0, workingCopy: workingCopy) }
    }

    /// The working copy a photoshoot's marks are checked against, or nil when it records none. Alpha 56: also nil for a
    /// relinked photoshoot (its location is another copy, review finding iii) and for a working copy another listed
    /// photoshoot records too (a shared RAW Workbench folder: a file there may be the other's, finding ii), so marks
    /// stay as they are.
    static func workingCopy(of shoot: Photoshoot) -> URL? {
        guard !shoot.record.photoDumpPath.isEmpty, !shoot.record.originalsRelinked,
              !isShared(Library.workingCopyKey(shoot.record.photoDumpPath)) else { return nil }
        return URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
    }

    /// Alpha 56: each library's listed photoshoots by working copy (`Library.workingCopyKey` to photoshoot folders).
    nonisolated(unsafe) private static var listings: [ObjectIdentifier: [String: Set<String>]] = [:]
    private static let listingsLock = NSLock()

    /// Nil takes the library's listing out (when it goes).
    static func setListing(_ byKey: [String: Set<String>]?, owner: ObjectIdentifier) {
        listingsLock.withLock { listings[owner] = byKey }
    }

    /// Whether more than one listed photoshoot records this working copy.
    static func isShared(_ key: String) -> Bool {
        listingsLock.withLock { listings.values.reduce(into: Set<String>()) { $0.formUnion($1[key] ?? []) }.count > 1 }
    }

    /// Review fix 4: takes stale marks off in originals.json itself (Batch Delete's plan does this before listing).
    static func clearStaleMarks(in shootFolder: URL, workingCopy: URL?) throws {
        guard let workingCopy, let index = readChecked(in: shootFolder) else { return }
        let stale = index.values.filter { $0.removed != nil && stillThere($0, in: workingCopy) }.map(\.path)
        try markRemoved(stale, in: shootFolder, removed: false)
    }

    static let notReadyReason = "this photoshoot's originals.json can't be read yet (it may still be downloading from iCloud)"
    static func notReady(_ so: String) -> String {
        "This photoshoot's originals.json can't be read yet (it may still be downloading from iCloud), so \(so). Try again in a moment."
    }

    /// Adds or replaces these entries by coordinated replace; other entries, and keys this version does not know, stay.
    static func add(_ entries: [OriginalEntry], in shootFolder: URL, photoshoot: String) throws {
        try add(entries, to: RecordStore.url(fileName, in: shootFolder), key: "originals", photoshoot: photoshoot)
    }

    static func add(_ entries: [OriginalEntry], to url: URL, key: String, photoshoot: String) throws {
        guard !entries.isEmpty else { return }
        try JSONFile.write(url, version: version) { old in
            var out = old
            var originals = old[key] as? [String: Any] ?? [:]
            for e in entries {
                var o = originals[e.path] as? [String: Any] ?? [:]
                o["name"] = e.name
                o["stem"] = e.stem
                o["size"] = e.size
                o["mtime"] = stamps.string(from: e.modified)
                o["captured"] = e.captured ?? NSNull()
                o["bodySerial"] = e.bodySerial ?? NSNull()
                o["imageUniqueID"] = e.imageUniqueID ?? NSNull()
                o["fileNumber"] = e.fileNumber ?? NSNull()
                o["shutterCount"] = e.shutterCount ?? NSNull()
                o["sha256"] = e.sha256
                o["ingested"] = stamps.string(from: e.ingested)
                o["source"] = e.source
                // A new file at the place of one a Batch delete run moved to the Trash is not the removed one.
                o["removed"] = nil
                originals[e.path] = o
            }
            out["version"] = 1
            out["photoshoot"] = photoshoot
            out[key] = originals
            return out
        }
    }

    /// Alpha 37: marks the rows of originals a Batch delete run moved to the Trash with when, keeping every row (the index
    /// never drops one silently). Rows it does not have are left alone.
    /// `removed: false` takes the mark off again (review fix 3: an original that could not be moved after all).
    static func markRemoved(_ paths: [String], in shootFolder: URL, now: Date = .now, removed: Bool = true) throws {
        guard !paths.isEmpty else { return }
        try JSONFile.write(RecordStore.url(fileName, in: shootFolder), version: version) { old in
            var out = old
            var originals = old["originals"] as? [String: Any] ?? [:]
            for path in paths {
                guard var o = originals[path] as? [String: Any] else { continue }
                o["removed"] = removed ? stamps.string(from: now) : nil
                originals[path] = o
            }
            out["originals"] = originals
            return out
        }
    }

    /// The numbering warnings ("File numbering warning"): per camera body, the highest file number
    /// once it reaches 9000, 9500 or 9900. Combined pass C: photos only; a clip's name has no camera serial beside it
    /// and its own numbering, so it would give a warning that means nothing.
    static func numberingWarnings(_ entries: some Sequence<OriginalEntry>) -> [String] {
        var highest: [String: Int] = [:]
        for e in entries where !Originals.isVideo(URL(fileURLWithPath: e.path)) { if let n = e.fileNumber { highest[e.bodySerial ?? "", default: 0] = max(highest[e.bodySerial ?? ""] ?? 0, n) } }
        return highest.sorted { $0.key < $1.key }.compactMap { body, n in
            guard let mark = [9900, 9500, 9000].first(where: { n >= $0 }) else { return nil }
            let camera = body.isEmpty ? "A camera with no serial number in its files" : "Camera \(body)"
            return "\(camera) is at file number \(n), past \(mark). Change the file prefix or reset numbering in the camera before it rolls over at 9999."
        }
    }
}

/// Previews: a WebP about 1600 px on the long edge for every original. Alpha 38: WebP at
/// quality 80, encoded by the bundled libwebp (ImageIO reads WebP but cannot write it). Alpha 49: made only into
/// LightTable's own cache on this Mac (`PreviewCache`); the `previews/` folders earlier alphas kept in a photoshoot's
/// folder are only ever read, to seed the cache, and never written, moved or deleted.
enum Previews {
    static let folderName = "previews"
    static let pixelSize = 1600
    static let quality: Float = 80

    /// Where alpha 36 to 48 kept an original's preview: `previews/<date>/<name>-<first 12 of its SHA-256>.webp`.
    static func file(for entry: OriginalEntry, in shootFolder: URL) -> URL {
        let folder = (entry.path as NSString).deletingLastPathComponent
        var url = shootFolder.appending(path: folderName, directoryHint: .isDirectory)
        if !folder.isEmpty { url = url.appending(path: folder, directoryHint: .isDirectory) }
        return url.appending(path: "\(entry.name)-\(entry.sha256.prefix(12)).webp")
    }

    /// Every old preview this original has there, WebP first, then one from before alpha 38 (`.jpg`).
    static func all(for entry: OriginalEntry, in shootFolder: URL) -> [URL] {
        let webp = file(for: entry, in: shootFolder)
        return [webp, webp.deletingPathExtension().appendingPathExtension("jpg")].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The camera's embedded JPEG when it is big enough, else the system's own decoding (camera raw files included).
    static func image(_ url: URL) -> CGImage? { PreviewCache.image(url)?.image }

    /// Lossy WebP of the image, drawn into sRGB (a WebP with no colour profile is read as sRGB).
    static func webp(_ image: CGImage) -> Data? {
        let width = image.width, height = image.height, stride = width * 4
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var output: UnsafeMutablePointer<UInt8>?
        let size = WebPEncodeRGBA(pixels.assumingMemoryBound(to: UInt8.self), Int32(width), Int32(height), Int32(stride), quality, &output)
        defer { WebPFree(output) }
        guard size > 0, let output else { return nil }
        return Data(bytes: output, count: size)
    }

    /// Decodes `source`, encodes the WebP to a hidden partial file beside `target`, then renames it into place. Refused
    /// for any target outside the preview cache, so nothing but a photoshoot's records is ever written in its folder.
    static func write(from source: URL, to target: URL) -> Bool {
        guard PreviewCache.within(target, PreviewCache.root), let image = image(source), let data = webp(image) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).partial")
        do {
            try data.write(to: temporary)
            try fm.moveItem(at: temporary, to: target)
        } catch { try? fm.removeItem(at: temporary) }
        return fm.fileExists(atPath: target.path)
    }
}

/// Alpha 39 to 48 kept finals' previews at `previews/finals/<path in Finals>-<first 12 hex of SHA-256 of its size and
/// modification time>.webp` in the photoshoot's folder; alpha 49 names them the same way in the cache and only reads
/// the old ones, to seed it (`PreviewCache.legacy`). Finals files are only ever read.
enum FinalsPreviews {
    static let folderName = "finals"
}

/// Stops a run between two pieces of a file; whatever was mid-copy is our own partial file and is given up.
/// `cancel` is Stop (the journal is left to resume); `abandon` is Cancel (the run is marked cancelled).
final class IngestCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var abandoned = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    var isAbandoned: Bool { lock.withLock { abandoned } }
    func cancel() { lock.withLock { cancelled = true } }
    func abandon() { lock.withLock { cancelled = true; abandoned = true } }
}

struct IngestProgress: Equatable {
    /// Files finished before the one in hand.
    var done: Int
    var total: Int
    var name: String
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    /// Of `bytesDone`, the bytes of files skipped as already there (left out of the rate).
    var skippedBytes: Int64 = 0
}

struct IngestResult: Equatable {
    struct Problem: Equatable {
        var name: String
        var reason: String
    }

    /// MCP slice 1: a copy made beside a file of the same name and other bytes (already in the photoshoot, or copied
    /// earlier in this run), at `keptAs`. Also in `copied`; recorded only: the file there is never touched.
    struct Conflict: Equatable {
        var name: String
        var keptAs: String
    }

    var copied: [String] = []
    var conflicts: [Conflict] = []
    var skipped: [Problem] = []
    var failed: [Problem] = []
    var warnings: [String] = []
    /// Set when originals.json could not be written; the copies are in place and ingesting again records them.
    var indexProblem: String?
    /// Files not reached because the run was stopped.
    var notReached = 0
    var stopped = false
    /// Alpha 50: the card went away during the run; the journal is left to resume.
    var cardRemoved = false
    /// Alpha 50 review: hidden partial files an earlier run left in the working copy, reported once and never touched.
    var staleParts: [String] = []
    /// Alpha 50: not enough space before the start (nothing copied), or the disk filled up during the run.
    var noSpace: String?
    var filesTotal = 0
    var bytesTotal: Int64 = 0
    var bytesDone: Int64 = 0

    /// The summary as shown. It says what was copied and verified; it never says the card can be formatted or cleared.
    var lines: [String] {
        var out = ["Copied and verified: \(copied.count) \(copied.count == 1 ? "file" : "files")."]
        // Re-review B: what he deleted earlier is said apart from what is simply already here.
        let deleted = skipped.filter { $0.reason == PhotoshootIngestWords.deletedEarlier }.count
        if deleted > 0 { out.append("\(deleted) skipped: you deleted these earlier.") }
        if skipped.count > deleted { out.append("\(skipped.count - deleted) skipped: already in this photoshoot.") }
        if !failed.isEmpty { out.append("Not copied: \(failed.count).") }
        if cardRemoved {
            out.append(PhotoshootIngestWords.cardRemoved)
        } else if let noSpace {
            out.append(noSpace)
        } else if stopped {
            out.append("Stopped before the end: \(notReached) not copied yet. Resume copies only those.")
        }
        if !staleParts.isEmpty {
            out.append("Left as they are from an earlier run: \(staleParts.count) hidden partial \(staleParts.count == 1 ? "copy" : "copies") in the RAW Workbench (\(staleParts.joined(separator: ", "))).")
        }
        if let indexProblem { out.append("The originals index couldn't be written (\(indexProblem)). The copies are in place; importing the same card again records them.") }
        return out
    }
}

enum Ingest {
    /// Read and written in pieces this size, so a large raw file never sits whole in memory.
    nonisolated(unsafe) static var chunk = 4 << 20
    /// originals.json and the journal are written every this many verified files, or this often, and at the end.
    static let batchFiles = 50
    nonisolated(unsafe) static var batchSeconds: TimeInterval = 5
    /// Free space always left in the working copy's volume after an ingest.
    static let reserve: Int64 = 1 << 30

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Ends the run, not just the file: the card went away, or the working copy's disk is full.
    enum Halt: Error { case cardRemoved, noSpace }

    /// The image files (camera raw files included) and, since the combined pass, video clips anywhere in the chosen
    /// folder, dot-named files left out (HIDDEN-AUDIT: not Finder-hidden ones), by path. Only the chosen folder is
    /// listed: nothing else is ever looked at.
    static func candidates(in source: URL) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsPackageDescendants]) else { return [] }
        return DotNamed.visible(walk)
            .filter { Originals.isIngestible($0) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { relative($0, in: source).localizedStandardCompare(relative($1, in: source)) == .orderedAscending }
    }

    /// PERF-184: `standardizedFileURL` asks the file system (reachable, directory) each time, and the grid keys every
    /// photo on every pass. The answer is pure string work except the `/private` prefix, which is never memoised.
    static func relative(_ url: URL, in folder: URL) -> String {
        let (path, base) = (url.absoluteString, folder.absoluteString)
        guard !url.path.hasPrefix("/private"), !folder.path.hasPrefix("/private") else { return standardizedRelative(url, in: folder) }
        if let known = relativeLock.withLock({ relatives[base]?[path] }) { return known }
        let found = standardizedRelative(url, in: folder)
        relativeLock.withLock {
            if relatives.count > 64 { relatives = [:] }
            relatives[base, default: [:]][path] = found
        }
        return found
    }

    nonisolated(unsafe) private static var relatives: [String: [String: String]] = [:]
    private static let relativeLock = NSLock()

    private static func standardizedRelative(_ url: URL, in folder: URL) -> String {
        let base = folder.standardizedFileURL.path.hasSuffix("/") ? folder.standardizedFileURL.path : folder.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
    }

    /// What the source is called in the index: a card's volume name when the whole card was chosen, else the folder's.
    static func label(of source: URL) -> String {
        let values = try? source.resourceValues(forKeys: [.volumeURLKey, .volumeNameKey])
        if let volume = values?.volume, volume.standardizedFileURL.path == source.standardizedFileURL.path, let name = values?.volumeName { return name }
        return source.lastPathComponent
    }

    /// Bytes free for this folder's volume, counting what the system would purge for an important write.
    static func freeSpace(_ folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// `IMG_0142-2.JPG` → `IMG_0142.JPG`: the name a suffixed copy had on its card, for matching same-named files.
    static func baseName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        guard let dash = stem.lastIndex(of: "-"), dash != stem.startIndex else { return name }
        let digits = stem[stem.index(after: dash)...]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return name }
        let base = String(stem[..<dash])
        return ext.isEmpty ? base : base + "." + ext
    }

    /// `IMG_0142.JPG`, 2 → `IMG_0142-2.JPG`.
    static func suffixed(_ name: String, _ n: Int) -> String {
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        return ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
    }

    private struct Item {
        let url: URL
        let rel: String
        let size: Int64
        let mtime: Double
        let modified: Date
        var name: String { url.lastPathComponent }
    }

    /// Copies `files` from `source` into the photoshoot's working copy, each under `<capture date>/`, verified by a
    /// read-back with the page cache off. Runs on the caller's thread: call it off the main one. Previews are not made
    /// here (alpha 50): the photoshoot's screen gives the new files to its PreviewJob once the run is over.
    static func run(_ files: [URL], from source: URL, into shoot: Photoshoot, cancel: IngestCancel = IngestCancel(), now: @escaping () -> Date = { .now },
                    progress: (IngestProgress) -> Void = { _ in }, afterWrite: ((URL) -> Void)? = nil, chunkRead: () -> Void = {},
                    seams: IngestSeams = IngestSeams(), onFlush: () -> Void = {}) -> IngestResult {
        let fm = FileManager.default
        var result = IngestResult()
        result.filesTotal = files.count
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        guard !shoot.record.photoDumpPath.isEmpty, PhotoshootPlan.isFolder(dump) else {
            result.failed = files.map { .init(name: $0.lastPathComponent, reason: "the RAW Workbench folder can't be reached") }
            return result
        }
        // Alpha 51: a relinked originals location is only ever read.
        guard !shoot.record.originalsRelinked else {
            result.failed = files.map { .init(name: $0.lastPathComponent, reason: RelinkWords.readOnlyReason) }
            return result
        }
        // Alpha 55: before anything is copied: without the index, files already here and files deleted on purpose
        // would all look new.
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else {
            result.failed = files.map { .init(name: $0.lastPathComponent, reason: OriginalsIndex.notReadyReason) }
            return result
        }
        let label = label(of: source)
        let volume = seams.volumeID(source)
        let tag = seams.partialTag ?? UUID().uuidString
        result.staleParts = staleParts(in: dump)

        // Clips: copied into `Videos/` in the RAW Workbench copy, flat, in place of a
        // capture-date folder, and recorded in originals.json like every original. Before copying, a clip is also looked
        // for in the photoshoot's own Videos folder (videos.json, his finished videos): the same bytes there are not
        // copied again.
        let clips = files.contains(where: Originals.isVideo)
        let finished: [String: OriginalEntry]? = clips ? VideosIndex.readChecked(in: shoot.folder) : [:]

        // Every file's size and modification time, from the card's directory entries only (nothing is read yet).
        var items: [Item] = []
        for file in files {
            // Without videos.json, a clip already there would look new: refused, as for originals.json (alpha 55).
            if finished == nil, Originals.isVideo(file) {
                result.failed.append(.init(name: file.lastPathComponent, reason: VideosIndex.notReadyReason))
                continue
            }
            var info = stat()
            guard stat(file.path, &info) == 0 else {
                result.failed.append(.init(name: file.lastPathComponent, reason: "it can't be read"))
                continue
            }
            let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            items.append(Item(url: file, rel: relative(file, in: source), size: Int64(info.st_size), mtime: mtime,
                              modified: Date(timeIntervalSince1970: mtime)))
        }
        result.bytesTotal = items.reduce(0) { $0 + $1.size }

        /// An index and the folder its paths are in: the RAW Workbench copy with originals.json (0), where every file
        /// goes, and the photoshoot's Videos folder with videos.json (1), only looked in.
        struct Place {
            let root: URL
            var index: [String: OriginalEntry]
            /// By the name each copy had on its card, so a same-named file is found without going through the whole index.
            var byName: [String: [String]] = [:]
            init(root: URL, index: [String: OriginalEntry]) {
                self.root = root
                self.index = index
                for (path, e) in index { byName[Ingest.baseName(e.name), default: []].append(path) }
            }
        }
        var places = [Place(root: dump, index: index)]
        if let finished, !finished.isEmpty { places.append(Place(root: VideosFolder.folder(in: shoot.folder), index: finished)) }

        // The journal's word that a file is already copied and verified counts only for this card, the same size and
        // modification time, and a row in the index: then it is not read again, not even to hash it.
        let journal = IngestJournal.read(in: shoot.folder)
        // The same card: its label, and its volume's UUID when both runs know one.
        let sameCard = journal.map { !$0.newer && $0.card == label && ($0.volume == nil || volume == nil || $0.volume == volume) } ?? false
        let previous = sameCard ? journal?.rows ?? [:] : [:]
        /// A copy really here: a regular file of that size at its place, and an index row Batch delete has not marked
        /// removed. Never hashed.
        func present(_ p: Int, _ path: String, _ size: Int64) -> Bool {
            guard let row = places[p].index[path], row.removed == nil else { return false }
            var info = stat()
            return lstat(places[p].root.appending(path: path).path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && Int64(info.st_size) == size
        }
        /// Batch delete moved this original to the Trash: he deleted it on purpose, so it is not brought back.
        func deletedEarlier(_ p: Int, _ path: String, _ size: Int64) -> Bool { places[p].index[path].map { $0.removed != nil && $0.size == size } ?? false }
        /// The journal's word for this file: its target, and whether that original was deleted earlier.
        func verifiedBefore(_ item: Item) -> (target: String, deleted: Bool)? {
            guard let row = previous[item.rel], row.state == .verified, row.card == label, row.size == item.size,
                  abs(row.mtime - item.mtime) < 1e-6, let target = row.target else { return nil }
            if present(0, target, item.size) { return (target, false) }
            if deletedEarlier(0, target, item.size) { return (target, true) }
            return nil
        }
        /// Rows of a same-named file of this size, really here or deleted earlier, any of which may be this one.
        func sameName(_ p: Int, _ item: Item) -> [OriginalEntry] {
            (places[p].byName[baseName(item.name)] ?? []).compactMap { places[p].index[$0] }
                .filter { $0.size == item.size && (present(p, $0.path, $0.size) || deletedEarlier(p, $0.path, $0.size)) }
        }
        var run = IngestJournal.Run(photoshoot: shoot.record.id, card: label, source: source.standardizedFileURL.path, status: .running,
                                    started: now(), volume: volume)
        // Re-review C: conservative. Every file the journal has not verified counts in full (a same-named file of the
        // same size may still be other bytes), and a gigabyte is kept free.
        // Rows verified from this card in earlier runs stay, so ingesting the whole card again is quick too.
        run.rows = previous.filter { $0.value.state == .verified && $0.value.card == label }
        var needed: Int64 = 0
        for item in items {
            if let known = verifiedBefore(item) {
                run.rows[item.rel] = .init(state: .verified, card: label, size: item.size, mtime: item.mtime, target: known.target)
            } else {
                run.rows[item.rel] = .init(state: .planned, card: label, size: item.size, mtime: item.mtime)
                needed += item.size
            }
        }
        if let free = seams.freeSpace(dump), needed > 0, needed > free - reserve {
            result.noSpace = "Not enough free space for the RAW Workbench: it needs \(IngestJob.bytes(needed)) plus 1 GB kept free, and \(IngestJob.bytes(free)) is free. Nothing was copied."
            result.notReached = items.count
            return result
        }
        func writeJournal() { try? IngestJournal.write(run, in: shoot.folder, now: now()) }
        writeJournal()

        var pending: [OriginalEntry] = []
        var lastFlush = Date()
        func flush() {
            if !pending.isEmpty {
                do { try OriginalsIndex.add(pending, in: shoot.folder, photoshoot: shoot.record.id) } catch { result.indexProblem = error.localizedDescription }
                seams.indexWritten?()
                pending = []
            }
            // After the index, so a row the journal calls verified always has its index row (resume checks for it too).
            writeJournal()
            lastFlush = Date()
            onFlush()
        }
        func record(_ entry: OriginalEntry, _ item: Item) {
            places[0].index[entry.path] = entry
            places[0].byName[baseName(item.name), default: []].append(entry.path)
            pending.append(entry)
            run.rows[item.rel] = .init(state: .verified, card: label, size: item.size, mtime: item.mtime, target: entry.path)
            if pending.count >= batchFiles || Date().timeIntervalSince(lastFlush) >= batchSeconds { flush() }
        }

        var bytesDone: Int64 = 0, skippedBytes: Int64 = 0
        func report(_ at: Int, _ name: String, _ extra: Int64 = 0) {
            progress(IngestProgress(done: at, total: items.count, name: name, bytesDone: bytesDone + extra, bytesTotal: result.bytesTotal,
                                    skippedBytes: skippedBytes))
        }
        func skip(_ item: Item, _ reason: String) {
            result.skipped.append(.init(name: item.name, reason: reason))
            bytesDone += item.size
            skippedBytes += item.size
        }

        for (at, item) in items.enumerated() {
            if cancel.isCancelled {
                result.stopped = true
                result.notReached = items.count - at
                run.status = cancel.isAbandoned ? .cancelled : .stopped
                break
            }
            if let known = verifiedBefore(item) {
                skip(item, known.deleted ? PhotoshootIngestWords.deletedEarlier : PhotoshootIngestWords.alreadyHere)
                report(at + 1, item.name)
                continue
            }
            guard seams.sourcePresent(source) else {
                result.cardRemoved = true
                result.stopped = true
                result.notReached = items.count - at
                run.status = .cardRemoved
                run.message = PhotoshootIngestWords.cardRemoved
                break
            }
            report(at, item.name)
            run.rows[item.rel]?.state = .copying
            let clip = Originals.isVideo(item.url)
            do {
                // Combined pass C: a clip's facts are not read (ImageIO has none). Its folder is Videos, not a day.
                let facts = clip ? CaptureFacts() : CaptureFacts.read(item.url)
                // REJ-3: never Rejected, the folder the scanner passes over.
                let named = facts.day.flatMap { Rejects.isFolder($0) ? nil : $0 } ?? day.string(from: item.modified)
                let folder = clip ? VideosFolder.folderName : named
                let folderURL = dump.appending(path: folder, directoryHint: .isDirectory)
                func entry(_ path: String, _ sha: String) -> OriginalEntry {
                    OriginalEntry(path: path, size: item.size, modified: item.modified, captured: facts.captured, bodySerial: facts.bodySerial,
                                  imageUniqueID: facts.imageUniqueID, fileNumber: CaptureFacts.fileNumber(item.name), shutterCount: facts.shutterCount,
                                  sha256: sha, ingested: now(), source: label)
                }
                var sha: String?
                func sourceHash() throws -> String {
                    if let sha { return sha }
                    let made = try hash(item.url, cancel: cancel, source: source, seams: seams)
                    sha = made
                    return made
                }
                // Same name and same bytes, at any place this card's name was given (a suffix included, a clip's old
                // capture-date folder too): already here. A clip is also looked for in the photoshoot's Videos folder.
                var found = false
                for p in clip ? Array(places.indices) : [0] {
                    let rows = sameName(p, item)
                    guard !rows.isEmpty || p == 0 && fm.fileExists(atPath: folderURL.appending(path: item.name).path) else { continue }
                    let made = try sourceHash()
                    guard let hit = rows.first(where: { $0.sha256 == made && $0.removed == nil }) ?? rows.first(where: { $0.sha256 == made }) else { continue }
                    // The journal names only places in the RAW Workbench copy; a hit in Videos is looked for again next time.
                    run.rows[item.rel] = .init(state: .verified, card: label, size: item.size, mtime: item.mtime, target: p == 0 ? hit.path : nil)
                    skip(item, hit.removed == nil ? PhotoshootIngestWords.alreadyHere : PhotoshootIngestWords.deletedEarlier)
                    found = true
                    break
                }
                if found { continue }
                // The first free name: the card's own, else IMG_0142-2.JPG, -3 and on. Never over another file.
                var n = 1
                var placed: String?
                while placed == nil {
                    let name = n == 1 ? item.name : suffixed(item.name, n)
                    let path = folder + "/" + name
                    let target = folderURL.appending(path: name)
                    var info = stat()
                    if lstat(target.path, &info) == 0 {
                        if (info.st_mode & S_IFMT) == S_IFREG, Int64(info.st_size) == item.size, try hash(target, cancel: cancel) == sourceHash() {
                            // The same bytes already at their place (not in the index, or marked removed): recorded, not copied.
                            record(entry(path, try sourceHash()), item)
                            skip(item, PhotoshootIngestWords.alreadyHere)
                            placed = ""
                        }
                    } else if let row = places[0].index[path], row.sha256 != (try sourceHash()) {
                        // Re-review B: free on disk, but the name's row is another file's: never replaced, next suffix.
                    } else {
                        // Nothing at this name on disk, and no row, or this very file's row (its copy gone): the
                        // copy takes the name and its row is refreshed.
                        var written: Int64 = 0
                        let made = try copy(item.url, into: target, expected: (item.size, item.mtime), tag: tag, source: source, cancel: cancel,
                                            seams: seams, afterWrite: afterWrite, chunkRead: chunkRead,
                                            wrote: { written += $0; report(at, item.name, written) })
                        // MCP slice 1: said apart, never acted on: another file had this name (here, or in another
                        // capture-date folder), so the card's file is copied beside it. Compared with the copy's own
                        // hash: the card's file may not have been hashed yet, and unknown is not different.
                        let clash = n > 1 || (places[0].byName[baseName(item.name)] ?? []).contains { other in
                            places[0].index[other].map { $0.removed == nil && $0.name == item.name && $0.sha256 != made } ?? false
                        }
                        record(entry(path, made), item)
                        result.copied.append(path)
                        if clash { result.conflicts.append(.init(name: item.name, keptAs: path)) }
                        bytesDone += item.size
                        placed = path
                    }
                    n += 1
                }
            } catch Halt.cardRemoved {
                run.rows[item.rel]?.state = .planned
                result.cardRemoved = true
                result.stopped = true
                result.notReached = items.count - at
                run.status = .cardRemoved
                run.message = PhotoshootIngestWords.cardRemoved
                break
            } catch Halt.noSpace {
                run.rows[item.rel]?.state = .planned
                result.noSpace = PhotoshootIngestWords.noSpace
                result.stopped = true
                result.notReached = items.count - at
                run.status = .noSpace
                run.message = PhotoshootIngestWords.noSpace
                break
            } catch is CancellationError {
                run.rows[item.rel]?.state = .planned
                result.stopped = true
                result.notReached = items.count - at
                run.status = cancel.isAbandoned ? .cancelled : .stopped
                break
            } catch {
                run.rows[item.rel]?.state = .failed
                run.rows[item.rel]?.reason = error.localizedDescription
                result.failed.append(.init(name: item.name, reason: error.localizedDescription))
                bytesDone += item.size
            }
        }
        if !result.stopped {
            run.status = .finished
            run.message = nil
            report(items.count, "")
        }
        flush()
        result.bytesDone = bytesDone
        result.warnings = OriginalsIndex.numberingWarnings(places[0].index.values)
        return result
    }

    private static func isNoSpace(_ error: Error) -> Bool {
        let e = error as NSError
        return (e.domain == NSPOSIXErrorDomain && [Int(ENOSPC), Int(EDQUOT)].contains(e.code))
            || (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError)
    }

    /// A read error on the card: the card is gone (the run stops, to resume), or this file can't be read.
    private static func sourceProblem(_ error: Error, source: URL, seams: IngestSeams) -> Error {
        if error is CancellationError { return error }
        if !seams.sourcePresent(source) { return Halt.cardRemoved }
        return Failure(message: "it can't be read (\(error.localizedDescription))")
    }

    private static func posix(_ code: Int32) -> Error { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }

    /// Streams `file` into a hidden partial file beside `target`, hashing as it reads; reads the copy back with the
    /// page cache off (so the check reads the disk, not memory) and hashes it; only when the two match is the copy
    /// given the original's times, made read-only and renamed into place by a rename that never replaces a file.
    /// Whatever goes wrong, the partial file (only ever ours) is given up through `seams.discard`.
    /// Alpha 51: also the BackupJob's copy (the working copy to a backup destination), which passes `recorded`, the
    /// SHA-256 originals.json holds: the copy is then put in place only when what was read and read back is that one.
    static func copy(_ file: URL, into target: URL, expected: (size: Int64, mtime: Double), tag: String, source: URL, cancel: IngestCancel,
                     seams: IngestSeams, afterWrite: ((URL) -> Void)?, chunkRead: () -> Void, recorded: String? = nil, keepMode: Bool = false,
                     wrote: (Int64) -> Void) throws -> String {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        if !fm.fileExists(atPath: folder.path) { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        // The run's own name (its tag is a UUID), hidden, made new: never a file or link that was already there.
        let partial = folder.appending(path: ".\(target.lastPathComponent).\(tag).lighttable-partial")
        seams.opened?(file)
        let input = open(file.path, O_RDONLY)
        guard input >= 0 else { throw sourceProblem(posix(errno), source: source, seams: seams) }
        defer { close(input) }
        // The file opened is the one listed: the same size and modification time, or it changed on the card meanwhile.
        var card = stat()
        guard fstat(input, &card) == 0 else { throw sourceProblem(posix(errno), source: source, seams: seams) }
        let cardMtime = Double(card.st_mtimespec.tv_sec) + Double(card.st_mtimespec.tv_nsec) / 1e9
        guard Int64(card.st_size) == expected.size, abs(cardMtime - expected.mtime) < 1e-6 else {
            throw Failure(message: "it changed while it was being copied; nothing was recorded")
        }
        // The card is read once; keeping it out of the page cache leaves memory to the rest of the Mac.
        _ = fcntl(input, F_NOCACHE, 1)
        var output = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard output >= 0 else {
            throw Failure(message: "the copy couldn't be started in \(folder.lastPathComponent) (\(String(cString: strerror(errno)))); nothing there was touched")
        }
        var made = stat()
        guard fstat(output, &made) == 0 else { close(output); throw posix(errno) }
        let own = (device: made.st_dev, inode: made.st_ino)
        /// Whether the name still holds the very file this run made (not a link, not a file put there since).
        func stillOurs() -> Bool {
            var now = stat()
            return lstat(partial.path, &now) == 0 && now.st_dev == own.device && now.st_ino == own.inode
        }
        func closeOutput() { if output >= 0 { close(output); output = -1 } }
        do {
            _ = fcntl(output, F_NOCACHE, 1)
            let size = chunk
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
            defer { buffer.deallocate() }
            var hasher = SHA256()
            while true {
                let count: Int = try autoreleasepool {
                    do {
                        let n = Darwin.read(input, buffer, size)
                        if n < 0 { throw posix(errno) }
                        try seams.readFault?(file)
                        return n
                    } catch { throw sourceProblem(error, source: source, seams: seams) }
                }
                if count == 0 { break }
                if cancel.isCancelled { throw CancellationError() }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
                do {
                    try seams.beforeWrite?(partial)
                    var offset = 0
                    while offset < count {
                        let n = Darwin.write(output, buffer + offset, count - offset)
                        if n < 0 { throw posix(errno) }
                        offset += n
                    }
                } catch {
                    throw isNoSpace(error) ? Halt.noSpace : Failure(message: "the copy couldn't be written (\(error.localizedDescription))")
                }
                chunkRead()
                wrote(Int64(count))
            }
            if fsync(output) != 0 {
                let error = posix(errno)
                throw isNoSpace(error) ? Halt.noSpace : Failure(message: "the copy couldn't be written (\(error.localizedDescription))")
            }
            closeOutput()
            let read = hex(hasher.finalize())
            afterWrite?(partial)
            // Read back through a new descriptor, checked to be our own file, with the page cache off.
            let back = open(partial.path, O_RDONLY | O_NOFOLLOW)
            guard back >= 0 else { throw posix(errno) }
            defer { close(back) }
            var opened = stat()
            guard fstat(back, &opened) == 0, opened.st_dev == own.device, opened.st_ino == own.inode else {
                throw Failure(message: "the copy was replaced before it could be checked; nothing was recorded")
            }
            seams.readBack?(fcntl(back, F_NOCACHE, 1) == 0)
            guard try hash(fd: back, cancel: cancel, fault: nil) == read else {
                throw Failure(message: "the copy didn't match the source's checksum, so the copy was given up; the source is untouched")
            }
            if let recorded, recorded != read {
                throw Failure(message: "it no longer matches the checksum recorded when it was imported, so it was not backed up; nothing was placed")
            }
            // The source's own times to the nanosecond (a Date round trip loses the last digits), then read-only,
            // both through our own descriptor.
            var times = [card.st_atimespec, card.st_mtimespec]
            guard futimens(back, &times) == 0 else { throw Failure(message: "the copy's modification time couldn't be set") }
            // Alpha 52: a Lightroom catalog or an XMP keeps its own permissions (Lightroom writes them); an original is read-only.
            guard fchmod(back, keepMode ? card.st_mode & 0o777 : 0o444) == 0 else { throw Failure(message: "the copy couldn't be made read-only") }
            seams.beforeRename?(target)
            guard stillOurs() else { throw Failure(message: "the copy was replaced before it could be put in place; nothing was recorded") }
            // Atomic, and never over a file: RENAME_EXCL fails if the name is taken.
            guard renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno, why = String(cString: strerror(code))
                throw Failure(message: code == EEXIST
                    ? "a file named \(target.lastPathComponent) is already in \(folder.lastPathComponent) (\(why)); nothing was overwritten"
                    : "the copy couldn't be put in place (\(why))")
            }
            return read
        } catch {
            closeOutput()
            // Only the very file this run made is ever given up; anything else at the name is left as it is.
            if stillOurs() { seams.discard(partial) }
            throw error
        }
    }

    /// Hidden partial files in the working copy and its capture-date folders, as left by an earlier run.
    static func staleParts(in dump: URL) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        func scan(_ folder: URL, _ prefix: String, deeper: Bool) {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                if name.hasPrefix("."), name.hasSuffix(".lighttable-partial") { out.append(prefix + name); continue }
                var isFolder: ObjCBool = false
                if deeper, !name.hasPrefix("."), fm.fileExists(atPath: folder.appending(path: name).path, isDirectory: &isFolder), isFolder.boolValue {
                    scan(folder.appending(path: name, directoryHint: .isDirectory), prefix + name + "/", deeper: false)
                }
            }
        }
        scan(dump, "", deeper: true)
        return out.sorted()
    }


    static func hash(_ file: URL, cancel: IngestCancel = IngestCancel()) throws -> String {
        let input = open(file.path, O_RDONLY)
        guard input >= 0 else { throw posix(errno) }
        defer { close(input) }
        _ = fcntl(input, F_NOCACHE, 1)
        return try hash(fd: input, cancel: cancel, fault: nil)
    }

    /// A file on the card, hashed to compare with one already here: counted as opened, and a read error checks
    /// whether the card is still there.
    private static func hash(_ file: URL, cancel: IngestCancel, source: URL, seams: IngestSeams) throws -> String {
        seams.opened?(file)
        let input = open(file.path, O_RDONLY)
        guard input >= 0 else { throw sourceProblem(posix(errno), source: source, seams: seams) }
        defer { close(input) }
        _ = fcntl(input, F_NOCACHE, 1)
        do { return try hash(fd: input, cancel: cancel, fault: { try seams.readFault?(file) }) } catch { throw sourceProblem(error, source: source, seams: seams) }
    }

    private static func hash(fd: Int32, cancel: IngestCancel, fault: (() throws -> Void)?) throws -> String {
        let size = chunk
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        while true {
            let count: Int = try autoreleasepool {
                let n = Darwin.read(fd, buffer, size)
                if n < 0 { throw posix(errno) }
                try fault?()
                return n
            }
            if count == 0 { break }
            if cancel.isCancelled { throw CancellationError() }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
        }
        return hex(hasher.finalize())
    }

    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
}
