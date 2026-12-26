//
//  FullSizePictures.swift
//  LightTable
//
//  Click to zoom: the picture at its own size for the originals loupe, asked for only when a
//  click wants it. An unedited camera file gives the JPEG it carries (or, when that is smaller than the sensor, what
//  ImageIO develops); an edited original gives lightcraft-cli's full-size render. Memory only: at most two pictures are
//  kept (a 22 MP one is about 88 MB), nothing is written to the preview cache, and the wait is capped.
//

import AppKit
import ImageIO
import LightTableKit

@MainActor
final class FullSizePictures {
    static let timeout: Duration = .seconds(30)
    private var kept: [(key: String, image: NSImage)] = []

    func cached(_ key: String) -> NSImage? { kept.first { $0.key == key }?.image }

    func keep(_ image: NSImage, for key: String) {
        kept.removeAll { $0.key == key }
        kept.append((key, image))
        if kept.count > 2 { kept.removeFirst() }
    }

    /// The picture's size from the file's header, cheap, so the zoom can be worked out before the pixels are decoded.
    nonisolated static func pixelSize(of file: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        // Turned as the picture is shown (the thumbnail routes apply the orientation).
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The first of `work` and the time limit to finish, returned at once: nil when the limit comes first. Not a task
    /// group (which would wait for the slow child to end): the work, which cannot be stopped half way, is left to
    /// finish on its own and its result dropped.
    nonisolated static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await Deadline.within(limit, work)
    }

    /// An unedited file: ImageIO's route as the loupe's own (embedded JPEG first), with no size cap.
    nonisolated static func camera(_ file: URL) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { Thumbnails.makeThumbnailRoute(file, size: 100_000)?.image }.value
    }

    /// The picture at its own size for `file`: the developed look when `engine` is given (the file has edits), else the
    /// file's own. Nil when it can't be had in `limit`; the loupe then stays on the preview and says so.
    /// VC1e: `document`, a version 2+'s own edit, is drawn in place of the sidecar's.
    /// G1d: with its Film Grain (`grain`, the version's stored text), never the sidecar's.
    nonisolated static func load(_ file: URL, engine: (any EditorEngine)?, document: String? = nil, grain: String? = nil,
                                 limit: Duration = timeout) async -> NSImage? {
        if let engine, let document {
            return await loadEdited(file, arguments: [EditSession.documentFlag, document] + EditSession.versionGrainArguments(grain),
                                    engine: engine, limit: limit)
        }
        let image: CGImage? = await within(limit) {
            if let engine { return try? await engine.fullSize(file) }
            return await camera(file)
        }
        return image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    /// F on an original with saved edits: the engine's render of them fitted to `box` (the screen's pixels), not the file's
    /// own unedited decode. Nil when it can't be had in `limit`; the caller's stand-in stays.
    /// VC1e: `document`, a version 2+'s own edit, is drawn in place of the sidecar's.
    nonisolated static func screenSized(_ file: URL, engine: any EditorEngine, box: FitRenderSize.Box, document: String? = nil,
                                        grain: String? = nil, limit: Duration = timeout) async -> NSImage? {
        let rendered: RenderedImage? = await within(limit) {
            guard let photo = try? await engine.open(file) else { return nil }
            defer { Task { await engine.closePhoto(photo) } }
            if let document, (try? await engine.setEdits([EditSession.documentFlag, document] + EditSession.versionGrainArguments(grain),
                                                         of: photo)) == nil { return nil }
            return try? await engine.render(RenderRequest(photo: photo, width: box.width, height: box.height, requestID: 1), priority: .editor)
        }
        guard let rendered, let image = EditPanel.image(rendered) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: rendered.width, height: rendered.height))
    }

    /// The edited picture at its own size, from the engine, with the same time limit as `load`: nil when it can't be had.
    /// `cropTool` (neural slice 3c): the picture with the crop off, flips kept, as the crop and heal tools draw it.
    /// `neural` (slice 3d): the saved neural patches drawn over it; the engine's own picture is let go once drawn over.
    nonisolated static func loadEdited(_ file: URL, arguments: [String], engine: any EditorEngine, cropTool: Bool = false,
                                       neural: NeuralComposite.Layer? = nil, blend: PictureBlend? = nil,
                                       limit: Duration = timeout) async -> NSImage? {
        var plain = await editedImage(file, arguments: arguments, engine: engine, cropTool: cropTool, limit: limit)
        // RF2: the Super Denoise file with the same edits on the same document, mixed in before the strokes are laid on.
        if let blend, blend.amount > 0, let a = plain {
            var document = EmbeddedRenderEngine.document(arguments)
            if document == nil { document = await baseSettings(file, engine: engine) }
            if let b = await editedImage(blend.source, arguments: PixelBlend.arguments(arguments, document: document), engine: engine,
                                         cropTool: cropTool, limit: limit) {
                plain = PixelBlend.lerp(a, b, t: blend.amount)
            }
        }
        let image = plain.map { NeuralComposite.apply(neural, to: $0, cropOff: cropTool).image }
        return image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    /// The settings the engine opens the original with, before any edits (the document the blend's picture is given).
    nonisolated static func baseSettings(_ file: URL, engine: any EditorEngine) async -> String? {
        guard let photo = try? await engine.open(file) else { return nil }
        let text = try? await engine.settings(of: photo)
        await engine.closePhoto(photo)
        return text
    }

    /// HEAL-UX-i2: the part of `editedImage(cropTool: true)` that `area` names on its whole frame's size.
    nonisolated static func editedRegion(_ file: URL, arguments: [String], engine: EmbeddedRenderEngine,
                                         area: @escaping @Sendable (NeuralStroke.Size) -> FillRect?, limit: Duration = timeout) async -> NeuralRegion? {
        await within(limit) {
            guard let photo = try? await engine.open(file) else { return nil }
            defer { Task { await engine.closePhoto(photo) } }
            guard (try? await engine.setEdits(arguments, of: photo)) != nil else { return nil }
            return try? await engine.region(of: photo, area: area)
        }
    }

    /// The same picture as `loadEdited`, as the engine made it (the neural brush reads its pixels).
    nonisolated static func editedImage(_ file: URL, arguments: [String], engine: any EditorEngine, cropTool: Bool = false,
                                        limit: Duration = timeout) async -> CGImage? {
        await within(limit) {
            guard let photo = try? await engine.open(file) else { return nil }
            defer { Task { await engine.closePhoto(photo) } }
            guard (try? await engine.setEdits(arguments, of: photo)) != nil else { return nil }
            return try? await engine.fullSize(of: photo, cropTool: cropTool)
        }
    }
}
