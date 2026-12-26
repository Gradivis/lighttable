//
//  CollagesDisplay.swift
//  LightTable
//
//  Showing the photoshoot's collages as tiles, like its photos and videos ("Collages
//  as tiles"): the listing of the Collages folder, a preview per file made with the app's own thumbnails (the cache
//  under ~/Library/Caches, never beside the files), a few read-only facts, and a large view that only looks. Read only:
//  nothing in Collages is written, moved, renamed or deleted, and a file that is not an image, not downloaded from iCloud
//  or too large to decode safely is shown as a placeholder and never read.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// One listed collage with what a stat says; `notDownloaded` is an iCloud file whose contents are not on this Mac.
struct CollageItem: Equatable, Identifiable {
    var url: URL
    var size: Int64
    /// Modification time, seconds since 1970.
    var modified: TimeInterval = 0
    var notDownloaded: Bool
    /// COL-M4: its recipe is beside it, so it can be opened again on the Collages page.
    var hasRecipe = false
    var id: URL { url }

    /// A file's path, size and modification time: an edit at the same name is a new version, read again.
    struct Version: Hashable {
        var url: URL
        var size: Int64
        var modified: TimeInterval
    }

    var version: Version { Version(url: url, size: size, modified: modified) }

    /// The folder's files (and one level down) in Collages' own order; a missing or unreadable folder is an empty list.
    static func items(in shootFolder: URL, isDataless: (URL) -> Bool = JSONFile.isDataless) -> [CollageItem] {
        let folder = Collages.folder(in: shootFolder)
        return (Collages.list(in: shootFolder) ?? []).map { key in
            let url = folder.appending(path: key)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return CollageItem(url: url, size: 0, notDownloaded: isDataless(url)) }
            let modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
            return CollageItem(url: url, size: Int64(info.st_size), modified: modified, notDownloaded: isDataless(url),
                               hasRecipe: CollageReopen.hasRecipe(url))
        }
    }
}

/// Why a collage shows a placeholder, or that its picture may be made.
enum CollagePreviewVerdict: Equatable {
    case notDownloaded
    case notAnImage
    case tooLarge
    case unreadable
    case ready
}

/// What the header of a file said, with the verdict it earned. `pixels` is nil when the header was not read or gave none.
struct CollageCheck: Equatable {
    var verdict: CollagePreviewVerdict
    var pixels: CGSize?
}

enum CollagePreview {
    /// A file bigger than this on disk (400 MB) is not decoded, tile or large view.
    static let fileSizeLimit: Int64 = 400 << 20
    /// A picture of more pixels than this (100 megapixels) is not decoded: a full decode of a PSD costs width x height x
    /// bytes per pixel in memory, which is what a huge layered file would turn into.
    static let pixelLimit = 100_000_000
    /// The long edge of the large view's decode.
    static let largePixelSize = 3000

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "webp", "gif", "bmp", "psd", "psb"]

    static func isImageFile(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }

    /// The header read (never the pixels), off the main thread by the caller. Every refusal happens before a decode, and
    /// a file over the size cap is refused on its size alone, so a multi-GB PSB is never opened at all.
    static func inspect(_ url: URL, size: Int64? = nil, pixelLimit: Int = CollagePreview.pixelLimit,
                        isDataless: (URL) -> Bool = JSONFile.isDataless, open: (URL) -> CGImageSource? = CollagePreview.openSource) -> CollageCheck {
        if isDataless(url) { return CollageCheck(verdict: .notDownloaded) }
        guard isImageFile(url) else { return CollageCheck(verdict: .notAnImage) }
        var info = stat()
        let onDisk = size ?? (lstat(url.path, &info) == 0 ? Int64(info.st_size) : 0)
        if onDisk > fileSizeLimit { return CollageCheck(verdict: .tooLarge) }
        guard let source = open(url),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else {
            return CollageCheck(verdict: .unreadable)
        }
        let pixels = CGSize(width: w, height: h)
        if w * h > pixelLimit { return CollageCheck(verdict: .tooLarge, pixels: pixels) }
        return CollageCheck(verdict: .ready, pixels: pixels)
    }

    static func openSource(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// The tile's picture, through the app's thumbnail cache (gated, cancellable, kept off the files); nil unless allowed.
    /// The URL-keyed memory cache is skipped so an edited file is not shown with its old picture; the caller keeps the
    /// picture by the file's version.
    static func tile(_ url: URL, size: Int64? = nil) async -> (check: CollageCheck, image: NSImage?) {
        let check = await Task.detached(priority: .utility) { inspect(url, size: size) }.value
        guard check.verdict == .ready, !Task.isCancelled else { return (check, nil) }
        return (check, await Thumbnails.image(for: url, memory: false))
    }

    /// One large decode at a time: ImageIO decodes a PSD or TIFF composite whole before shrinking it, and a decode under
    /// way cannot be interrupted, so only this gate bounds the memory when the arrows race through big files.
    static let largeGate = DecodeGate(limit: 1)

    /// The large view's picture: one capped ImageIO decode (long edge `largePixelSize`), kept by the view only. A caller
    /// cancelled before its turn at the gate decodes nothing and gets no picture.
    static func large(_ url: URL, gate: DecodeGate = largeGate,
                      decode: @escaping @Sendable (URL) -> CGImage? = { CollagePreview.decodeLarge($0) }) async -> (check: CollageCheck, image: NSImage?) {
        let check = await Task.detached(priority: .utility) { inspect(url) }.value
        guard check.verdict == .ready, !Task.isCancelled else { return (check, nil) }
        await gate.enter()
        guard !Task.isCancelled else { await gate.leave(); return (check, nil) }
        let work = Task.detached(priority: .utility) { Task.isCancelled ? nil : decode(url) }
        let cg = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        await gate.leave()
        guard !Task.isCancelled else { return (check, nil) }
        guard let cg else { return (CollageCheck(verdict: .unreadable, pixels: check.pixels), nil) }
        return (check, NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
    }

    static func decodeLarge(_ url: URL) -> CGImage? {
        guard let source = openSource(url) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: largePixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

enum CollageState: Equatable {
    case reading
    case read(CollageCheck)
}

enum CollageWords {
    /// The file type in words, with its extension: "Photoshop Document (.psd)".
    static func format(extension ext: String) -> String {
        let lower = ext.lowercased()
        let name = UTType(filenameExtension: lower)?.localizedDescription ?? "File"
        return lower.isEmpty ? name : "\(name) (.\(lower))"
    }

    /// What a placeholder says in place of a picture; nil when there is nothing to say.
    static func note(_ verdict: CollagePreviewVerdict) -> String? {
        switch verdict {
        case .notDownloaded: "Not downloaded"
        case .notAnImage: "Not an image: no preview"
        case .tooLarge: "Too large to preview"
        case .unreadable: "Preview not available"
        case .ready: nil
        }
    }

    /// The read-only lines for the info panel. Pure, so it is tested without a picture.
    static func infoLines(name: String, extension ext: String, size: Int64?, state: CollageState) -> [String] {
        var lines = [name, "Format: \(format(extension: ext))"]
        switch state {
        case .reading:
            lines.append("Reading...")
        case let .read(check):
            if let note = note(check.verdict) { lines.append(note) }
            if let p = check.pixels { lines.append("Pixel size: \(Int(p.width)) x \(Int(p.height))") }
        }
        if let size { lines.append("Size: " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        return lines
    }
}

/// The collage selected on the photoshoot's screen and the one open large: apart from the photo selection and the photo
/// loupe, as the selected video is. Opening needs a double-click; nothing here ever acts on a file.
struct CollageSelection: Equatable {
    private(set) var selected: URL?
    private(set) var open: URL?

    /// A click selects (and, as the second of a double-click, opens). The photo selection is reset, so a collage and a
    /// photo are never highlighted together.
    mutating func click(_ url: URL, count: Int, photos: inout GridSelection) {
        photos.reset()
        selected = url
        if count >= 2 { open = url }
    }

    mutating func close() { open = nil }
    mutating func clear() { selected = nil; open = nil }

    /// A reload that no longer lists the file lets go of it.
    mutating func keep(only items: [CollageItem]) {
        let there = Set(items.map(\.url))
        if let selected, !there.contains(selected) { self.selected = nil }
        if let open, !there.contains(open) { self.open = nil }
    }

    /// The next or previous file in the list while the large view is open (nil at an end).
    func neighbour(of url: URL, by step: Int, in items: [CollageItem]) -> URL? {
        guard let i = items.firstIndex(where: { $0.url == url }), items.indices.contains(i + step) else { return nil }
        return items[i + step].url
    }

    mutating func step(_ step: Int, in items: [CollageItem]) {
        guard let open, let next = neighbour(of: open, by: step, in: items) else { return }
        self.open = next
        selected = next
    }
}
