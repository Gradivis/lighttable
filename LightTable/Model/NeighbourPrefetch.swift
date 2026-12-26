//
//  NeighbourPrefetch.swift
//  LightTable
//
//  PERF2, Mac only: once the photo on screen has its own full picture and the loupe has been
//  quiet for `dwell`, the next and then the previous photo in the loupe's order are rendered with their saved edits at
//  the engine's background turn (the loupe and its hold-off first) into LastRenders, so a step to either paints at once.
//  Any change (an edit, a drag, a step, zoom) drops what has not started; a render already running finishes, as the
//  engine has no cancel. Never in Low Power Mode or while memory is short. Only photos whose picture is exactly the
//  engine's render of their sidecar: none with an unsaved edit kept, a version 2+ shown, or saved neural strokes or
//  Super Denoise (the app draws or mixes those in), and none whose kept picture still applies.
//

import AppKit
import LightTableKit

enum NeighbourPrefetch {
    /// A step sooner than this after the picture lands never meets a render made ahead.
    static let dwell: Duration = .milliseconds(500)

    enum Skip: String, Equatable {
        case lowPower, memoryShort, painted, unsaved, version, layered
    }

    /// The loupe's next photo, then its previous one. REJ-2: a `skipping` one (Rejected since the loupe opened) is passed
    /// over for the next one along.
    static func neighbours(of index: Int, count: Int, skipping: (Int) -> Bool = { _ in false }) -> [Int] {
        let next = (index + 1 ..< max(index + 1, count)).first { !skipping($0) }
        let previous = (0 ..< max(0, min(index, count))).reversed().first { !skipping($0) }
        return [next, previous].compactMap { $0 }
    }

    /// Why the Mac renders nothing ahead now, or nil.
    static func machine(lowPower: Bool, memoryShort: Bool) -> Skip? {
        if lowPower { return .lowPower }
        return memoryShort ? .memoryShort : nil
    }

    /// Why this photo is not rendered ahead, or nil.
    static func photo(painted: Bool, unsaved: Bool, version: String?, layered: Bool) -> Skip? {
        if painted { return .painted }
        if unsaved { return .unsaved }
        if version != nil { return .version }
        return layered ? .layered : nil
    }

    /// Saved neural strokes or Super Denoise on (or a sidecar that cannot be read): more than the engine draws.
    static func layered(_ sidecar: URL?) -> Bool {
        guard let sidecar else { return false }
        guard let read = SidecarReader.read(sidecar) else { return true }
        return NeuralStrokesFile.read(read.ltNeural) != .strokes([]) || SuperDenoiseSettings.read(read.ltSuperDenoise).settings.on
    }

    /// What a picture made ahead is kept under: the saved edits alone, the loupe's fit box, crop on.
    static func job(box: FitRenderSize.Box) -> EditRenderQueue.Job { EditRenderQueue.Job(arguments: [], fitBox: box) }

    struct Made {
        var picture: NSImage
        var cost: Int
        var job: EditRenderQueue.Job
        var stamp: LastRenders<NSImage>.Stamp
    }

    /// The picture of `file` with its saved edits, or nil (dropped, failed). Stamped before the engine reads the sidecar,
    /// so a write meanwhile misses.
    @MainActor
    static func make(_ file: URL, box: FitRenderSize.Box, engine: EmbeddedRenderEngine,
                     ifStillWanted wanted: @escaping @Sendable () -> Bool) async -> Made? {
        let stamp = LastRenders<NSImage>.Stamp.of(file, version: nil)
        guard let rendered = try? await engine.prefetch(file, width: box.width, height: box.height, ifStillWanted: wanted),
              let image = EditPanel.image(rendered) else { return nil }
        return Made(picture: NSImage(cgImage: image, size: NSSize(width: rendered.width, height: rendered.height)),
                    cost: image.bytesPerRow * image.height, job: job(box: box), stamp: stamp)
    }
}
