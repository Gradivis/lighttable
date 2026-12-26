//
//  ExportPreview.swift
//  LightTable
//
//  EXPORT-SCREEN: the Export sheet's preview of the photo selected in its list, made as the export makes it: the saved
//  edit (the sidecar's, or a version 2+'s own) with its crop, neural heals, Film Grain and Neural Denoise mix, through
//  the loupe's own queue (`EditRenderQueue.editorBlending`) and drawn by PhotoOnlyView. The engine can't be stopped inside
//  a step, so one photo's pictures are made at a time, and another photo or a closed sheet stops the one before at its next
//  step (`StoppableEngine`). A Neural Denoise is never started from here: without its file the photo shows plain, and says so.
//

import AppKit
import LightTableKit
import Observation

/// PLACEHOLDER WORDING: The user to change.
enum ExportPreviewWords {
    static let title = "Preview"
    static let fit = "Fit"
    static let oneToOne = "100%"
    static let zoomIn = "Zoom in"
    static let zoomOut = "Zoom out"
    static let failed = "The preview couldn't be made. The export isn't affected."
    static let print = "Shown before the printer profile. Soft Proof shows the photo as the print would."
    static func notDenoised(_ why: String) -> String { "Shown without Neural Denoise: \(why). Export makes it first." }
    static func healsNotShown(_ why: String) -> String { "Shown without its neural heals: \(why)" }
}

@MainActor
@Observable
final class ExportPreviewModel {
    /// What a photo's pictures are made with.
    struct Recipe: Equatable, Sendable {
        /// The edit as `EditorEngine.setEdits` takes it; empty for the one the sidecar holds.
        var arguments: [String] = []
        var heals: NeuralComposite.Layer?
        var blend: PictureBlend?
        /// Neural Denoise is on and its file is not ready.
        var waitsForDenoise = false
        var notes: [String] = []
    }

    typealias Read = @Sendable (_ item: ExportItem, _ layer: PrintLayer?) async -> Recipe

    struct Shown {
        var item: ExportItem
        /// The view's zoom and pictures: new with each photo, so one photo's picture never shows under another's name.
        var held = PhotoOnlyHeld()
    }

    private(set) var shown: Shown?
    private(set) var notes: [String] = []
    private(set) var rendering = false

    @ObservationIgnored private let engine: (any EditorEngine)?
    @ObservationIgnored private let layers: [URL: PrintLayer]
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let rest: Duration
    @ObservationIgnored private var work: Work?
    /// The picture being made: the next one waits for it, whichever photo it is for.
    @ObservationIgnored private var busy: Task<Void, Never>?
    @ObservationIgnored private var closed = false

    /// `layers`: for print, each original's print adjustments. `rest`: how long a photo stays selected before it is rendered.
    init(engine: (any EditorEngine)?, layers: [URL: PrintLayer] = [:], rest: Duration = .milliseconds(120),
         read: @escaping Read = ExportPreviewModel.live) {
        (self.engine, self.layers, self.rest, self.read) = (engine, layers, rest, read)
    }

    /// One photo's pictures, from its selection until another is selected or the sheet closes.
    private final class Work {
        let item: ExportItem
        let engine: StoppableEngine
        let queue: EditRenderQueue
        var recipe: Recipe?

        init(_ item: ExportItem, engine: any EditorEngine) {
            self.item = item
            self.engine = StoppableEngine(engine)
            queue = EditRenderQueue.editorBlending(for: item.original, engine: self.engine)
        }
    }

    func show(_ item: ExportItem?) {
        guard !closed, item?.key != shown?.item.key else { return }
        begin(item)
    }

    /// The export has ended, so a Neural Denoise file that was missing may be there now.
    func refreshDenoise() {
        guard !closed, let work, work.recipe?.waitsForDenoise == true else { return }
        begin(work.item)
    }

    /// The sheet closed: nothing more is rendered.
    func close() {
        closed = true
        stop()
    }

    private func begin(_ item: ExportItem?) {
        stop()
        shown = item.map { Shown(item: $0) }
        work = if let item, let engine { Work(item, engine: engine) } else { nil }
    }

    private func stop() {
        work?.engine.stop()
        work = nil
        (notes, rendering) = ([], false)
    }

    // MARK: The pictures PhotoOnlyView asks for

    /// The picture fitted to `box`; nil when it was not wanted any more or could not be made (`notes` says so).
    func picture(of item: ExportItem, box: FitRenderSize.Box) async -> NSImage? {
        try? await Task.sleep(for: rest)
        return await make(item) { work, recipe in
            var job = EditRenderQueue.Job(arguments: recipe.arguments, fitBox: box, overlay: recipe.heals)
            job.blend = recipe.blend
            guard case let .picture(made) = await work.queue.submit(job), let image = EditPanel.image(made) else { return nil }
            return NSImage(cgImage: image, size: NSSize(width: made.width, height: made.height))
        }
    }

    /// The picture at its own size, for the zoom.
    func fullSize(of item: ExportItem) async -> NSImage? {
        await make(item) { work, recipe in
            await FullSizePictures.loadEdited(work.item.original, arguments: recipe.arguments, engine: work.engine,
                                              neural: recipe.heals, blend: recipe.blend)
        }
    }

    private func make(_ item: ExportItem, _ render: @escaping @MainActor (Work, Recipe) async -> NSImage?) async -> NSImage? {
        guard let work, work.item.key == item.key, !Task.isCancelled else { return nil }
        while let ahead = busy {
            await ahead.value
            guard work === self.work, !Task.isCancelled else { return nil }
        }
        let turn = Task { @MainActor [weak self, read, layer = layers[item.original]] () -> NSImage? in
            // Cleared before this task ends, so whoever waited for it never meets it again.
            defer { self?.busy = nil }
            let recipe: Recipe
            if let known = work.recipe { recipe = known } else {
                recipe = await read(work.item, layer)
                work.recipe = recipe
            }
            guard let self, work === self.work else { return nil }
            (notes, rendering) = (recipe.notes, true)
            let image = await render(work, recipe)
            guard work === self.work else { return nil }
            rendering = false
            if image == nil { notes = [ExportPreviewWords.failed] + recipe.notes }
            return image
        }
        busy = Task { _ = await turn.value }
        return await turn.value
    }

    // MARK: Read as the export reads it

    static let live: Read = { item, layer in
        guard let engine = EmbeddedRenderEngine.shared else { return Recipe() }
        let (original, edit) = (item.original, item.version?.edit)
        var recipe = Recipe()
        if let edit { recipe.arguments = [EditSession.documentFlag, edit.document] + EditSession.versionGrainArguments(edit.grain) }

        switch await SuperDenoiseExportPlan.live(item) {
        case .plain, .without: break
        case let .blend(derived, t):
            recipe.blend = PictureBlend(source: derived, stamp: await SuperDenoiseRow.freshStamp(original), amount: t)
        case let .make(why):
            recipe.waitsForDenoise = true
            recipe.notes.append(ExportPreviewWords.notDenoised(why))
        }

        let heals = if let edit { await NeuralExportCheck.version(original, edit: edit, engine: engine) } else { await NeuralExportCheck.live(original) }
        switch heals {
        case .none: break
        case let .current(layer): recipe.heals = layer
        case let .blocked(block): recipe.notes.append(ExportPreviewWords.healsNotShown(ExportWords.neural(block)))
        }

        if let layer {
            recipe.notes.append(ExportPreviewWords.print)
            if !layer.isEmpty { recipe.arguments += await ExportPreviewModel.printArguments(layer, original: original, edit: edit, engine: engine) }
        }
        return recipe
    }

    /// The print adjustments over the saved edit's values, as Export for Print sets them.
    private nonisolated static func printArguments(_ layer: PrintLayer, original: URL, edit: VersionEdit?, engine: EmbeddedRenderEngine) async -> [String] {
        guard let catalogue = try? await engine.catalogue(), let photo = try? await engine.open(original, document: edit?.document) else { return [] }
        let values = try? await engine.controlValues(of: photo)
        await engine.closePhoto(photo)
        guard let values else { return [] }
        return layer.values(over: values, in: catalogue).sorted { $0.key < $1.key }.flatMap { id, value in
            catalogue[id].map { ["--set", "\(id)=\($0.text(value))"] } ?? []
        }
    }
}

/// An engine that can be told to stop: the step under way ends by itself, and every later one throws. Closing a photo
/// always goes through, so nothing stays open.
final class StoppableEngine: EditorEngine, @unchecked Sendable {
    private let engine: any EditorEngine
    private let lock = NSLock()
    private var stopped = false

    init(_ engine: any EditorEngine) { self.engine = engine }

    func stop() { lock.withLock { stopped = true } }

    private func going() throws {
        if lock.withLock({ stopped }) { throw RenderEngineError.cancelled }
    }

    var info: LightTableKit.EngineInfo { engine.info }
    var key: String { engine.key }
    var draftsAndRegions: Bool { engine.draftsAndRegions }

    func open(_ original: URL) async throws -> PhotoID {
        try going()
        return try await engine.open(original)
    }

    func settings(of photo: PhotoID) async throws -> String {
        try going()
        return try await engine.settings(of: photo)
    }

    func setSettings(_ json: String, of photo: PhotoID) async throws {
        try going()
        try await engine.setSettings(json, of: photo)
    }

    func setEdits(_ arguments: [String], of photo: PhotoID) async throws {
        try going()
        try await engine.setEdits(arguments, of: photo)
    }

    func closePhoto(_ photo: PhotoID) async { await engine.closePhoto(photo) }

    func render(_ request: RenderRequest) async throws -> RenderedImage {
        try going()
        return try await engine.render(request)
    }

    func render(_ request: RenderRequest, priority: RenderPriority) async throws -> RenderedImage {
        try going()
        return try await engine.render(request, priority: priority)
    }

    func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {
        try going()
        try await engine.develop(original, to: target, maxPixelSize: maxPixelSize)
    }

    func fullSize(_ original: URL) async throws -> CGImage {
        try going()
        return try await engine.fullSize(original)
    }

    func fullSize(of photo: PhotoID) async throws -> CGImage {
        try going()
        return try await engine.fullSize(of: photo)
    }

    func fullSize(of photo: PhotoID, cropTool: Bool) async throws -> CGImage {
        try going()
        return try await engine.fullSize(of: photo, cropTool: cropTool)
    }
}
