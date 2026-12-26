//
//  EditorGallery.swift
//  LightTable
//
//  EDG1: the editor's Gallery switch. The centre of the editor (picture and filmstrip) gives way to
//  a masonry of the filmstrip's own photos, mainly for ticking RAWs for export; the panels stay. The layout is worked out
//  from aspect ratios alone (no picture is loaded for it), and only the cells near the visible window are made.
//

import CoreGraphics
import Foundation
import ImageIO
import Observation

/// Columns of preserved aspect ratio: each photo goes into the shortest column so far (the leftmost on a tie), so the same
/// list at the same width always lands in the same places.
struct MasonryLayout: Equatable {
    /// A photo whose shape is not known yet is drawn 3:2 until it is.
    static let defaultAspect = 1.5
    /// A panorama or a sliver is held inside these, so one photo never fills or vanishes from a column.
    static let aspectRange = 0.25...4.0

    /// Each photo's frame, by its place in the list.
    let frames: [CGRect]
    /// Each column's photos, top to bottom (indices into `frames`).
    let columnItems: [[Int]]
    let height: CGFloat
    let columns: Int

    static let empty = MasonryLayout(aspects: [], width: 0, columns: 1, spacing: 0)

    /// `aspects`: width over height per photo, in list order; `width`: the area's width; `spacing`: between cells and at
    /// the edges.
    init(aspects: [Double], width: CGFloat, columns: Int, spacing: CGFloat) {
        let columns = max(1, columns)
        let cellWidth = max(1, (width - spacing * CGFloat(columns + 1)) / CGFloat(columns))
        var bottoms = Array(repeating: spacing, count: columns)
        var items = Array(repeating: [Int](), count: columns)
        var frames: [CGRect] = []
        frames.reserveCapacity(aspects.count)
        for (index, aspect) in aspects.enumerated() {
            var column = 0
            for candidate in 1..<columns where bottoms[candidate] < bottoms[column] { column = candidate }
            let height = (cellWidth / CGFloat(Self.clamped(aspect))).rounded()
            let x = spacing + CGFloat(column) * (cellWidth + spacing)
            frames.append(CGRect(x: x, y: bottoms[column], width: cellWidth, height: height))
            items[column].append(index)
            bottoms[column] += height + spacing
        }
        self.frames = frames
        self.columnItems = items
        self.columns = columns
        self.height = aspects.isEmpty ? 0 : bottoms.max() ?? 0
    }

    static func clamped(_ aspect: Double) -> Double {
        guard aspect.isFinite, aspect > 0 else { return defaultAspect }
        return min(max(aspect, aspectRange.lowerBound), aspectRange.upperBound)
    }

    /// How many columns fit `width` with cells near `target` points wide (at least one).
    static func columnCount(width: CGFloat, target: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0, target > 0 else { return 1 }
        return max(1, Int(((width - spacing) / (target + spacing)).rounded()))
    }

    /// The photos whose cells meet the band from `top` to `bottom`, widened by `margin` each way, in list order. Each
    /// column is searched by halves, so it costs the same with 30 photos or 3,000.
    func visible(top: CGFloat, bottom: CGFloat, margin: CGFloat) -> [Int] {
        let (low, high) = (top - margin, bottom + margin)
        guard high >= low else { return [] }
        var found: [Int] = []
        for column in columnItems {
            var (first, last) = (0, column.count)
            while first < last {
                let middle = (first + last) / 2
                if frames[column[middle]].maxY < low { first = middle + 1 } else { last = middle }
            }
            var at = first
            while at < column.count, frames[column[at]].minY <= high {
                found.append(column[at])
                at += 1
            }
        }
        return found.sorted()
    }
}

/// Whether the editor's centre shows the photo (with the filmstrip) or the gallery. It never moves the photo on screen:
/// switching back shows the same photo, and the gallery opens scrolled to it.
struct EditorCentre: Equatable {
    private(set) var showsGallery = false
    /// The photo on screen when the gallery opened, for its first scroll; nil while the photo is shown.
    private(set) var anchor: String?

    mutating func toggle(current: String) {
        showsGallery.toggle()
        anchor = showsGallery ? current : nil
    }

    mutating func showPhoto() {
        showsGallery = false
        anchor = nil
    }

    /// A double-click on a cell: the step from the photo on screen to it (nil when it is no longer listed), and the photo
    /// view back.
    mutating func open(_ key: String, keys: [String], current: Int) -> Int? {
        showPhoto()
        return keys.firstIndex(of: key).map { $0 - current }
    }

    /// What a click on a cell does: a double-click opens it; otherwise it is the filmstrip's own click.
    enum Click: Equatable {
        case open
        case strip(StripClick)

        static func resolve(clickCount: Int, command: Bool, shift: Bool) -> Click {
            let strip = StripClick.resolve(command: command, shift: shift)
            return clickCount >= 2 && strip == .plain ? .open : .strip(strip)
        }
    }

    /// The control's word and help (no "import", no em dash).
    static let label = "Gallery"
    static let shortcut = "g"
    static let help = "Show the filmstrip's photos as a gallery (G). Click to select, ⌘-click or ⇧-click to check more, double-click to open."
    static let backHelp = "Back to the photo (G)"
}

/// The shapes of previews already learned (from a loaded cell, or read from a preview file's header without decoding it),
/// by preview file, so the layout settles once and does not move as cells load.
@MainActor @Observable
final class GalleryAspects {
    static let shared = GalleryAspects()

    private(set) var ratios: [URL: Double] = [:]
    /// Moves on with every batch learned; the gallery lays out again when it changes.
    private(set) var revision = 0
    @ObservationIgnored private var reading: Task<Void, Never>?

    func aspect(_ preview: URL?) -> Double { preview.flatMap { ratios[$0] } ?? MasonryLayout.defaultAspect }

    func learn(_ preview: URL, size: CGSize) {
        guard size.width > 0, size.height > 0, ratios[preview] == nil else { return }
        ratios[preview] = size.width / size.height
        revision += 1
    }

    /// Reads the headers of the previews not known yet, off the main thread, a batch at a time; a newer call replaces it.
    func readHeaders(_ previews: [URL]) {
        let unknown = previews.filter { ratios[$0] == nil }
        reading?.cancel()
        guard !unknown.isEmpty else { return }
        reading = Task { [weak self] in
            for start in stride(from: 0, to: unknown.count, by: 400) {
                let batch = Array(unknown[start..<min(start + 400, unknown.count)])
                let read = await Task.detached(priority: .utility) { batch.compactMap { url in Self.headerAspect(url).map { (url, $0) } } }.value
                guard !Task.isCancelled, let self else { return }
                for (url, aspect) in read where self.ratios[url] == nil { self.ratios[url] = aspect }
                self.revision += 1
            }
        }
    }

    /// Width over height as shown (turned by its orientation), from the file's header only; nil when it cannot be read.
    nonisolated static func headerAspect(_ url: URL) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        let turned = ((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? height / width : width / height
    }
}
