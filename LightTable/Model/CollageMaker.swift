//
//  CollageMaker.swift
//  LightTable
//
//  COL-M2: the model behind the Collages view. A collage is a CollageKit recipe plus,
//  per cell, the final it shows (its photoshoot's id and its path in that photoshoot's Finals folder, never a full
//  path). Saved as one JPEG and its recipe beside it, written as identical copies into the Collages folder of every
//  photoshoot it uses, under Collages' guards; a photoshoot that may not be written to is skipped and named.
//

import CollageKit
import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// One final a cell shows: its photoshoot (`PhotoshootRecord.id`) and its path in that photoshoot's Finals folder.
struct CollageSource: Codable, Hashable {
    var photoshoot: String
    var final: String
}

/// What the recipe file holds: the Kit's recipe and the source of each cell, in the cells' order.
struct CollageDocument: Codable, Equatable {
    static let currentVersion = 1
    var version = currentVersion
    var recipe: CollageRecipe
    var sources: [CollageSource?]

    init(layout: CollageLayout, aspect: CollageAspect? = nil) {
        recipe = CollageRecipe(layout: layout, canvas: aspect.map { CollageCanvas(aspect: $0) })
        sources = Array(repeating: nil, count: recipe.cells.count)
    }

    /// Another layout keeps the cells there are, in order, and the canvas, colours, border and gutter.
    mutating func use(_ layout: CollageLayout) {
        recipe.layoutID = layout.id
        let count = layout.cells.count
        recipe.cells = Array((recipe.cells + Array(repeating: CollageCell(), count: count)).prefix(count))
        sources = Array((sources + Array(repeating: nil, count: count)).prefix(count))
    }

    /// Puts a final into a cell, centred and unzoomed.
    mutating func place(_ source: CollageSource, at index: Int) {
        guard sources.indices.contains(index) else { return }
        sources[index] = source
        recipe.cells[index] = CollageCell()
    }

    /// The first empty cell, else nil.
    var firstEmpty: Int? { sources.firstIndex { $0 == nil } }

    mutating func swap(_ a: Int, _ b: Int) {
        guard sources.indices.contains(a), sources.indices.contains(b) else { return }
        recipe.swapCells(a, b)
        sources.swapAt(a, b)
    }

    /// The photoshoots it uses, each once, in the order their first cell comes.
    var photoshoots: [String] {
        var seen: [String] = []
        for case let source? in sources where !seen.contains(source.photoshoot) { seen.append(source.photoshoot) }
        return seen
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Undo and redo for the collage on screen, through the window's UndoManager (so Cmd+Z and Shift+Cmd+Z in the Edit
/// menu). In memory only. `settle` is called once a change has come to rest, so a drag or a slider is one step.
@MainActor @Observable final class CollageHistory {
    @ObservationIgnored private var settled: CollageDocument?
    /// COL-M4: what a collage was opened over while the page had no undo manager yet.
    @ObservationIgnored private var waiting: (document: CollageDocument, notes: [CollageNote])?
    /// What the opened collage's cells have to say: gone with an undo back past the opening, back with a redo.
    private(set) var notes: [CollageNote] = []
    @ObservationIgnored var apply: (CollageDocument) -> Void = { _ in }

    func settle(_ document: CollageDocument, undo: UndoManager?) {
        attach(undo)
        guard let before = settled else { settled = document; return }
        guard document != before else { return }
        settled = document
        register(before, notes: notes, undo: undo)
    }

    /// COL-M4: a saved collage opened over `current`, as one step back to `current` exactly as it stands, a change that
    /// had not settled yet included.
    func open(_ document: CollageDocument, notes: [CollageNote] = [], over current: CollageDocument, undo: UndoManager?) {
        let before = self.notes
        settled = document
        self.notes = notes
        guard document != current else { return }
        if undo == nil { waiting = (current, before) } else { register(current, notes: before, undo: undo) }
    }

    /// The page's undo manager, once there is one: the way back from a collage opened before that is registered then.
    func attach(_ undo: UndoManager?) {
        guard undo != nil, let before = waiting else { return }
        waiting = nil
        register(before.document, notes: before.notes, undo: undo)
    }

    private func register(_ state: CollageDocument, notes: [CollageNote], undo: UndoManager?) {
        guard let undo else { return }
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: self) { [weak undo] history in
            MainActor.assumeIsolated {
                guard let current = history.settled else { return }
                let currentNotes = history.notes
                history.settled = state
                history.notes = notes
                history.apply(state)
                history.register(current, notes: currentNotes, undo: undo)
            }
        }
        undo.setActionName("Collage Change")
        undo.endUndoGrouping()
    }
}

enum CollageEditing {
    /// A drag inside a cell moves the photo with the pointer: the offset is the share of the photo's overflow, so the
    /// move is the translation over half the overflow, with the sign reversed (the Kit's offset -1 shows the left edge).
    /// No overflow on an axis leaves that axis alone.
    static func panned(_ cell: CollageCell, by translation: CGSize, cell size: CGSize, image: CGSize) -> CollageCell {
        guard image.width > 0, image.height > 0 else { return cell }
        let zoom = cell.clamped.zoom
        let scale = max(size.width / image.width, size.height / image.height) * zoom
        let spareX = (image.width * scale - size.width) / 2, spareY = (image.height * scale - size.height) / 2
        var next = cell
        if spareX > 0.5 { next.offset.x -= translation.width / spareX }
        if spareY > 0.5 { next.offset.y -= translation.height / spareY }
        return next.clamped
    }

    /// The cell under a point, in a preview of `size` showing the recipe's canvas.
    static func cell(at point: CGPoint, in size: CGSize, recipe: CollageRecipe) -> Int? {
        let (w, h) = recipe.canvas.pixelSize
        guard w > 0, h > 0, size.width > 0 else { return nil }
        let scale = size.width / CGFloat(w)
        let canvasPoint = CGPoint(x: point.x / scale, y: point.y / scale)
        return recipe.cellRects.firstIndex { $0.contains(canvasPoint) }
    }

    /// The aspects offered, with their names.
    static let aspects: [(name: String, aspect: CollageAspect)] = [
        ("4:5", .portrait4x5), ("1:1", .square), ("9:16", .story9x16), ("16:9", .wide16x9), ("3:2", .landscape3x2), ("2:3", .portrait2x3),
    ]

    // MARK: COL-M4: the canvas size

    /// Pixels per side: below, a grid's cells are too small to use; above, the render and its sources outgrow the memory
    /// this is written for (8000 x 8000 is 256 MB).
    static let sizeRange = 320...8000
    static let sizeWords = "\(sizeRange.lowerBound) to \(sizeRange.upperBound) px a side"

    /// Exactly these pixels, each side brought within `sizeRange`: the size as the aspect and its long side as the long
    /// edge, for which the Kit's rounding gives back both sides unchanged.
    static func canvas(width: Int, height: Int) -> CollageCanvas {
        let w = min(max(width, sizeRange.lowerBound), sizeRange.upperBound), h = min(max(height, sizeRange.lowerBound), sizeRange.upperBound)
        return CollageCanvas(aspect: CollageAspect(width: w, height: h), longEdge: max(w, h))
    }

    /// The picker's name for a canvas, nil for a custom one (another aspect, or one of these at another size).
    static func preset(of canvas: CollageCanvas) -> String? {
        canvas.longEdge == CollageCanvas.defaultLongEdge ? aspects.first { $0.aspect == canvas.aspect }?.name : nil
    }

    /// A canvas read from a file: checked before its pixel size is worked out, which would trap on absurd numbers.
    static func isSensible(_ canvas: CollageCanvas) -> Bool {
        guard canvas.aspect.width > 0, canvas.aspect.height > 0, sizeRange.contains(canvas.longEdge) else { return false }
        let (w, h) = canvas.pixelSize
        return sizeRange.contains(w) && sizeRange.contains(h)
    }

    /// A typed side, nil when it is not a whole number.
    static func side(_ text: String) -> Int? { Int(text.filter { $0 != " " && $0 != "," }) }

    /// Whether border and gutter leave every cell room: on a long narrow canvas, shares of the width can use it all.
    static func hasRoom(_ recipe: CollageRecipe) -> Bool {
        recipe.cellRects.allSatisfy { $0.size.width >= 1 && $0.size.height >= 1 }
    }

    // MARK: COL-M4: the eyedropper

    /// The photo's colour under a point of a preview of `size`, in sRGB; nil off the photos (border, gutter, an empty
    /// cell). Taken from the recipe's own render, never the screen, so blur, display profile and scaling play no part.
    static func colour(at point: CGPoint, in size: CGSize, recipe: CollageRecipe, images: [CGImage?]) -> CollageColor? {
        guard let index = cell(at: point, in: size, recipe: recipe), images.indices.contains(index), images[index] != nil, size.height > 0,
              let rendered = recipe.render(images) else { return nil }
        let x = min(max(Int(point.x / size.width * CGFloat(rendered.width)), 0), rendered.width - 1)
        let y = min(max(Int(point.y / size.height * CGFloat(rendered.height)), 0), rendered.height - 1)
        guard let pixel = rendered.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)), let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: sRGB,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return drawn ? CollageColor(red: Double(bytes[0]) / 255, green: Double(bytes[1]) / 255, blue: Double(bytes[2]) / 255) : nil
    }

    /// "Grid 6, landscape" for "grid6-landscape".
    static func name(of layout: CollageLayout) -> String {
        let family = layout.id.split(separator: "-").first.map(String.init) ?? layout.id
        let word = switch family {
        case "diptych": "Diptych"
        case "triptych": "Triptych"
        default: family.replacingOccurrences(of: "grid", with: "Grid ")
        }
        return "\(word), \(layout.orientation.rawValue)"
    }
}

/// Where a collage goes and under what name.
struct CollagePlan: Equatable {
    struct Target: Equatable {
        var photoshoot: String
        var name: String
        var shootFolder: URL
        var record: PhotoshootRecord
    }

    var imageName: String
    var recipeName: String
    var targets: [Target]
    /// Photoshoots used but not written to, by name, with why.
    var skipped: [String]
}

struct CollageSaveResult: Equatable {
    var written: [URL]
    var problems: [String]

    /// What the view says once saved.
    var lines: [String] {
        let saved = written.map { "Saved: \(PhotoshootPlan.shown($0))" }
        return (saved.isEmpty ? ["Nothing was saved."] : saved) + problems
    }
}

enum CollageFiles {
    struct Refusal: Error, Equatable { var reason: String }

    static let recipeSuffix = ".collage.json"

    /// "Collage 2026-12-07 1430".
    static func baseName(at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "Collage \(formatter.string(from: date))"
    }

    /// The first of base, base-2, base-3... whose JPEG and recipe are both free in every folder, so every copy has the
    /// same name and nothing is ever overwritten. A link counts as taken.
    static func names(base: String, in folders: [URL]) -> (image: String, recipe: String) {
        func taken(_ name: String) -> Bool {
            folders.contains { folder in
                var info = stat()
                return lstat(folder.appending(path: name).path, &info) == 0
            }
        }
        var number = 1
        while true {
            let stem = number == 1 ? base : "\(base)-\(number)"
            let image = stem + ".jpg", recipe = stem + recipeSuffix
            if !taken(image), !taken(recipe) { return (image, recipe) }
            number += 1
        }
    }

    /// Every photoshoot the collage uses that may be written to, and those that may not with why. Nothing is made here:
    /// a missing Collages folder is made by `write`, under `Collages.ensure`.
    static func plan(_ document: CollageDocument, shoots: [Photoshoot], at date: Date, timeZone: TimeZone = .current) -> CollagePlan {
        var targets: [CollagePlan.Target] = [], skipped: [String] = []
        for id in document.photoshoots {
            guard let shoot = shoots.first(where: { $0.record.id == id }) else {
                skipped.append("A photoshoot that is no longer listed was skipped.")
                continue
            }
            let name = shoot.record.name.isEmpty ? shoot.folder.lastPathComponent : shoot.record.name
            if shoot.isDemo {
                skipped.append("\(name) was skipped: it is an example.")
                continue
            }
            if let reason = check(shoot.folder, record: shoot.record) {
                skipped.append("\(name) was skipped: \(reason).")
                continue
            }
            targets.append(.init(photoshoot: id, name: name, shootFolder: shoot.folder, record: shoot.record))
        }
        let (image, recipe) = names(base: baseName(at: date, timeZone: timeZone), in: targets.map { Collages.folder(in: $0.shootFolder) })
        return CollagePlan(imageName: image, recipeName: recipe, targets: targets, skipped: skipped)
    }

    /// Collages' guards without making anything.
    static func check(_ shootFolder: URL, record: PhotoshootRecord) -> String? {
        if let reason = Collages.blocker(in: shootFolder, record: record) { return reason }
        var info = stat()
        if lstat(Collages.folder(in: shootFolder).path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
            return "something that is not a folder is called Collages there"
        }
        return nil
    }

    /// Writes the same JPEG and recipe bytes into each target's Collages folder, each file new (never over one there).
    /// A target that fails is named and the rest go on; nothing already in a Collages folder is touched.
    static func write(_ plan: CollagePlan, jpeg: Data, recipe: Data) -> CollageSaveResult {
        var result = CollageSaveResult(written: [], problems: plan.skipped)
        for target in plan.targets {
            switch Collages.writableFolder(in: target.shootFolder, record: target.record) {
            case let .failure(refusal):
                result.problems.append("\(target.name) was skipped: \(refusal.reason).")
            case let .success(folder):
                let image = folder.appending(path: plan.imageName)
                do {
                    try jpeg.write(to: image, options: .withoutOverwriting)
                } catch {
                    result.problems.append("\(target.name): the collage could not be written (\(error.localizedDescription)).")
                    continue
                }
                result.written.append(image)
                do {
                    try recipe.write(to: folder.appending(path: plan.recipeName), options: .withoutOverwriting)
                } catch {
                    result.problems.append("\(target.name): the collage was saved but its recipe could not be (\(error.localizedDescription)).")
                }
            }
        }
        return result
    }

    /// The JPEG's bytes at the Kit's quality, with the image's colour profile and no other metadata (no GPS).
    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: Collage.jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The long edge a source is decoded at to save: enough for the canvas with room to zoom, capped for memory.
    static let sourceLongEdge = 6000

    /// COL-M4: more than `sourceLongEdge` when a cell draws its photo larger than that (a large canvas, or zoom), within
    /// the memory that length was set for: twelve sources of it, shared by those there are.
    static func decodeLongEdge(image: CGSize, cell: CGSize, zoom: Double, sources: Int) -> Int {
        guard image.width > 0, image.height > 0 else { return sourceLongEdge }
        let drawn = Double(max(image.width, image.height) * max(cell.width / image.width, cell.height / image.height)) * zoom
        let cap = Double(sourceLongEdge) * (12 / Double(min(max(sources, 1), 12))).squareRoot()
        return Int(min(max(drawn.rounded(.up), Double(sourceLongEdge)), cap))
    }

    /// The pixel size of a final once upright, from its header.
    static func uprightSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        let turned = ((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Every cell's photo, decoded for the size it is drawn at, or a line for each that can't be drawn. Nothing is decoded
    /// once a file is known to be missing.
    private static func sources(of document: CollageDocument, in shoots: [Photoshoot]) -> Result<[CGImage?], Unusable> {
        let rects = document.recipe.cellRects, count = document.sources.compactMap { $0 }.count
        let line = { (index: Int, source: CollageSource, reason: String) in "Cell \(index + 1): \(source.final) can't be used, \(reason)." }
        var problems: [String] = []
        for (index, source) in document.sources.enumerated() {
            if let source, let reason = trouble(with: source, in: shoots) { problems.append(line(index, source, reason)) }
        }
        guard problems.isEmpty else { return .failure(Unusable(lines: problems)) }
        let images = document.sources.enumerated().map { index, source -> CGImage? in
            guard let source, let file = url(of: source, in: shoots) else { return nil }
            var longEdge = sourceLongEdge
            if rects.indices.contains(index), document.recipe.cells.indices.contains(index), let size = uprightSize(file) {
                longEdge = decodeLongEdge(image: size, cell: rects[index].size, zoom: document.recipe.cells[index].clamped.zoom, sources: count)
            }
            guard let image = decode(file, longEdge: longEdge) else {
                problems.append(line(index, source, "it can't be read as a picture"))
                return nil
            }
            return image
        }
        return problems.isEmpty ? .success(images) : .failure(Unusable(lines: problems))
    }

    private struct Unusable: Error { var lines: [String] }

    /// COL-M4: why a final can't go into a collage, from its file's name and a stat; nil when it can. One still in iCloud is
    /// never opened, which would wait for its download.
    static func trouble(with source: CollageSource, in shoots: [Photoshoot]) -> String? {
        guard let file = url(of: source, in: shoots) else { return "its photoshoot is no longer listed or has no Finals folder" }
        guard isFinal(file) else { return "it is not a JPEG" }
        if JSONFile.isEvicted(file) { return "it is still in iCloud (open its folder in Finder to download it)" }
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return "it is no longer in its photoshoot's Finals folder" }
        return info.st_mode & S_IFMT == S_IFREG ? nil : "it is not a file"
    }

    /// A final decoded upright (its orientation applied), no larger than `longEdge`.
    static func decode(_ url: URL, longEdge: Int = sourceLongEdge) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The final a source names, in its photoshoot's Finals folder; nil when the photoshoot is not listed.
    static func url(of source: CollageSource, in shoots: [Photoshoot]) -> URL? {
        guard let shoot = shoots.first(where: { $0.record.id == source.photoshoot }), !shoot.record.finalsPath.isEmpty else { return nil }
        // FV2: new collages use V2 Finals; a source chosen before V2 started is found in V1 Finals.
        let current = URL(fileURLWithPath: shoot.record.finalsPath).appending(path: source.final)
        if let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath)?.appending(path: source.final),
           !FileManager.default.fileExists(atPath: current.path), FileManager.default.fileExists(atPath: v1.path) { return v1 }
        return current
    }

    /// COL-M4: both V2 and V1 Finals hold a file of this name. `url(of:)` takes V2's, and a recipe from before V2 meant V1's.
    static func isInBothVersions(_ source: CollageSource, in shoots: [Photoshoot]) -> Bool {
        guard let shoot = shoots.first(where: { $0.record.id == source.photoshoot }), let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath) else { return false }
        return [URL(fileURLWithPath: shoot.record.finalsPath), v1].allSatisfy { FileManager.default.fileExists(atPath: $0.appending(path: source.final).path) }
    }

    /// The finals a collage may use: JPEGs in the Finals folder and one level down.
    static func isFinal(_ url: URL) -> Bool { ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) }

    /// Renders and writes the collage: every source decoded, the Kit's render, then `write`. Off the main thread.
    /// COL-M4: a cell whose final can't be found or decoded stops it, named, with nothing written: never a cell saved blank.
    static func save(_ document: CollageDocument, shoots: [Photoshoot], at date: Date = .now) -> CollageSaveResult {
        let plan = plan(document, shoots: shoots, at: date)
        guard !plan.targets.isEmpty else { return CollageSaveResult(written: [], problems: plan.skipped) }
        let images: [CGImage?]
        switch sources(of: document, in: shoots) {
        case let .success(decoded): images = decoded
        case let .failure(unusable): return CollageSaveResult(written: [], problems: unusable.lines)
        }
        guard let rendered = document.recipe.render(images), let jpeg = jpeg(rendered), let recipe = try? document.encoded() else {
            return CollageSaveResult(written: [], problems: plan.skipped + ["The collage could not be rendered."])
        }
        return write(plan, jpeg: jpeg, recipe: recipe)
    }
}
