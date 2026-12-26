//
//  Thumbnails.swift
//  LightTable
//
//  Grid thumbnails made with ImageIO into ~/Library/Caches/LightTable/Thumbnails, never into the Finals folder.
//  Keyed by path, size and modification date, so an edited photo gets a new one. A memory cache in front keeps
//  scrolling smooth; the disk cache can be deleted at any time. Work is capped at a few photos at a time and skipped
//  for tiles scrolled past before their turn, so a folder of thousands stays smooth.
//
//  Loupe images are larger, decoded on demand and kept in memory only.
//

import AppKit
import CryptoKit
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

enum Thumbnails {
    static let pixelSize = 720
    /// The decode for tiles wider than 360 pt (the 3 and 2 per row grid zooms): the size the previews are made at.
    static let largePixelSize = Previews.pixelSize
    static let loupePixelSize = 3000
    /// What `large` decodes for when no view says (full screen, the other loupe, snapshots): the old 3000 px long edge.
    static let loupeBox = FitRenderSize.Box(square: loupePixelSize)
    /// The tiles' memory cache, by count and by the decoded pixels' bytes (a 720-pixel tile is about 1.5 MB).
    static let memoryCostLimit = 256 << 20

    private static let memory: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 800
        cache.totalCostLimit = memoryCostLimit
        return cache
    }()
    private static let memoryLarge: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 120
        cache.totalCostLimit = memoryCostLimit
        return cache
    }()
    /// A loupe decode and the long edge it was made at (Q1b: a different box that needs the same edge reuses it).
    private final class Large {
        let image: NSImage
        let edge: Int
        init(image: NSImage, edge: Int) {
            self.image = image
            self.edge = edge
        }
    }
    private static let loupeMemory: NSCache<NSURL, Large> = {
        let cache = NSCache<NSURL, Large>()
        cache.countLimit = 8
        cache.totalCostLimit = 256 << 20
        return cache
    }()
    private static let gate = DecodeGate(limit: max(2, ProcessInfo.processInfo.activeProcessorCount / 2))

    static var folder: URL = {
        let url = URL.cachesDirectory.appending(path: "LightTable/Thumbnails")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func store(_ size: Int) -> NSCache<NSURL, NSImage> { size > pixelSize ? memoryLarge : memory }
    static func cached(_ url: URL, pixelSize size: Int = pixelSize) -> NSImage? { store(size).object(forKey: url as NSURL) }
    static func cachedLarge(_ url: URL) -> NSImage? { loupeMemory.object(forKey: url as NSURL)?.image }

    /// `memory: false` (collages only) skips the URL-keyed memory cache, which would keep an edited file's old picture;
    /// the disk cache is keyed by path, size and date, so it is still used.
    static func image(for url: URL, pixelSize size: Int = pixelSize, memory useMemory: Bool = true) async -> NSImage? {
        if useMemory, let hit = cached(url, pixelSize: size) { return hit }
        await gate.enter()
        guard !Task.isCancelled else { await gate.leave(); return nil }
        // Review fix: a tile that goes away (the sheet closed, a fast scroll) cancels its decode if it has not started.
        let work = Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard !Task.isCancelled else { return nil }
            let file = cacheFile(for: url, pixelSize: size)
            // Combined pass F: a cache miss is a missing file, so it is never opened (ImageIO logs "can't open" for each).
            if let file, FileManager.default.fileExists(atPath: file.path), let cg = decode(file) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            guard !Task.isCancelled, FileManager.default.fileExists(atPath: url.path), let cg = makeThumbnail(url, size: size) else { return nil }
            if let file { write(cg, to: file) }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        let image = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        await gate.leave()
        if useMemory, let image { store(size).setObject(image, forKey: url as NSURL, cost: cost(image)) }
        return image
    }

    /// The loupe's decode, kept in memory only (one per file). Q1b: made to fill `box` (the loupe's screen pixels) at
    /// fit, so it is drawn 1:1, and never past the file's own pixels or 5120 (FitRenderSize.fittedEdge); one already
    /// kept at that long edge is used as it is.
    static func large(for url: URL, box: FitRenderSize.Box = loupeBox) async -> NSImage? {
        let kept = loupeMemory.object(forKey: url as NSURL)
        return await Perf.measure("preview.large", note: kept == nil ? "miss" : "kept") { await decodeLarge(url, box: box, kept: kept) }
    }

    private static func decodeLarge(_ url: URL, box: FitRenderSize.Box, kept: Large?) async -> NSImage? {
        let made = await Task.detached(priority: .userInitiated) { () -> (image: NSImage, edge: Int, new: Bool)? in
            let edge = loupeEdge(url, box: box)
            if let kept, kept.edge == edge { return (kept.image, edge, false) }
            guard let cg = makeThumbnail(url, size: edge) else { return nil }
            return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), edge, true)
        }.value
        guard let made else { return kept?.image }
        if made.new { loupeMemory.setObject(Large(image: made.image, edge: made.edge), forKey: url as NSURL, cost: cost(made.image)) }
        return made.image
    }

    /// An image's own pixels: LightTable makes every picture's NSImage at its pixel size (renders, decodes, proofs). Its
    /// representation is no help: a CGImage-backed one reports the screen's scale times that.
    static func pixels(of image: NSImage) -> CGSize { image.size }

    /// Q1b: the long edge to decode `url` at for `box`: its own pixels as shown (turned by its orientation) fitted into
    /// the box. A file whose size cannot be read gets the box's long edge.
    static func loupeEdge(_ url: URL, box: FitRenderSize.Box) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            return FitRenderSize.fittedEdge(pixels: .zero, box: box)
        }
        let turned = ((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        let shown = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return FitRenderSize.fittedEdge(pixels: shown, box: box)
    }

    static func cacheKey(for url: URL, pixelSize size: Int = pixelSize) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        let key = "\(url.path)|\(values.fileSize ?? 0)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(size)"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Alpha 49: a photoshoot's tile is drawn from its preview in PreviewCache, which is already the small copy; it is
    /// decoded into memory only, so the same tile never sits in two caches on disk.
    static func keepsOnDisk(_ url: URL) -> Bool {
        !url.standardizedFileURL.path.hasPrefix(PreviewCache.root.standardizedFileURL.path + "/")
    }

    private static func cacheFile(for url: URL, pixelSize size: Int = pixelSize) -> URL? {
        guard keepsOnDisk(url) else { return nil }
        return cacheKey(for: url, pixelSize: size).map { folder.appending(path: $0 + ".jpg") }
    }

    /// Decoded here, off the main thread, so drawing the tile never stalls a scroll.
    private static func decode(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func cost(_ image: NSImage) -> Int { Int(image.size.width * image.size.height) * 4 }

    /// Review fix: the thumbnail already in the file first (a camera raw file's embedded JPEG), so a card's raw files
    /// are never developed whole for a tile; the image itself is decoded only when the file has none, or one smaller
    /// than the tile needs (a JPEG's 160-pixel EXIF thumbnail). `embedded` says which.
    static func makeThumbnailRoute(_ url: URL, size: Int) -> (image: CGImage, embedded: Bool)? {
        // Alpha 68: a RAF ImageIO cannot read falls back to the JPEG in its header.
        let raf = { RafPreview.image(url, maxPixelSize: size).map { ($0, true) } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return raf() }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longEdge = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].compactMap { (props?[$0] as? NSNumber)?.intValue }.max()
        let wanted = min(size, longEdge ?? size)
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
        ]
        let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        if let embedded, max(embedded.width, embedded.height) >= wanted { return (embedded, true) }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        if let made = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return (made, false) }
        return raf() ?? embedded.map { ($0, true) }
    }

    static func makeThumbnail(_ url: URL, size: Int) -> CGImage? { makeThumbnailRoute(url, size: size)?.image }

    private static func write(_ image: CGImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }
}

/// Lets `limit` callers through at once; the rest wait their turn in order.
actor DecodeGate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    /// For tests: how many callers are queued at the gate.
    var waitingCount: Int { waiting.count }

    func enter() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}
