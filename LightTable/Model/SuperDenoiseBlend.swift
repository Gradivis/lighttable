//
//  SuperDenoiseBlend.swift
//  LightTable
//
//  Slice RF2: the Super Denoise row's model (runs the RF1 runner for the photo on screen, behind a protocol for tests)
//  and the blended editor pictures. Picture A is the original with the edits, picture B the derived DNG with the same
//  edits on the same settings document; the two are kept, so a new Amount mixes again without rendering. Export is RF2b.
//

import AppKit
import Foundation
import LightTableKit

/// What the row needs of SuperDenoiseRunner.
protocol SuperDenoiseRunning: Sendable {
    var isSetUp: Bool { get async }
    func setUp(progress: @escaping SuperDenoiseRunner.Progress) async throws
    func run(raw: URL, quality: SuperDenoiseQuality, size: (width: Int, height: Int)?,
             progress: @escaping SuperDenoiseRunner.Progress) async throws -> URL
}

extension SuperDenoiseRunner: SuperDenoiseRunning {}

@MainActor
@Observable
final class SuperDenoiseRow {
    private(set) var state: SuperDenoiseRowState = .idle
    /// The photo the state is for.
    private(set) var photo: URL?
    /// The derived file's modification date once it is ready.
    private(set) var stamp: Date?

    @ObservationIgnored private let runner: any SuperDenoiseRunning
    @ObservationIgnored private let fresh: @Sendable (URL) async -> Date?
    @ObservationIgnored private let size: @Sendable (URL) async -> (width: Int, height: Int)?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// The exports' too (SuperDenoiseExport.make), so there is one denoise at a time in the app.
    nonisolated static let sharedRunner = SuperDenoiseRunner()

    init(runner: any SuperDenoiseRunning = SuperDenoiseRow.sharedRunner,
         fresh: @escaping @Sendable (URL) async -> Date? = SuperDenoiseRow.freshStamp,
         size: @escaping @Sendable (URL) async -> (width: Int, height: Int)? = SuperDenoiseRow.sensorSize) {
        self.runner = runner
        self.fresh = fresh
        self.size = size
    }

    /// The derived file's date when it is newer than the RAW, read off the main actor.
    nonisolated static func freshStamp(_ raw: URL) async -> Date? {
        await Task.detached {
            let derived = SuperDenoisePaths.derived(for: raw)
            guard SuperDenoiseRunner.isFresh(derived, for: raw) else { return nil }
            return try? derived.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.value
    }

    nonisolated static func sensorSize(_ raw: URL) async -> (width: Int, height: Int)? {
        await Task.detached { FullSizePictures.pixelSize(of: raw).map { (width: Int($0.width), height: Int($0.height)) } }.value
    }

    /// The photo on screen and whether its pill is on. Another photo stops any job and starts again; on, a fresh derived
    /// file is ready at once and a missing or stale one is made; off stops a job under way. A failure stays until the
    /// pill is turned off and on again.
    func show(_ raw: URL?, on: Bool) async {
        if raw != photo {
            stop()
            photo = raw
            stamp = nil
            state.reset()
        }
        guard let raw, on else {
            if state.isRunning { stop() }
            if case .failed = state { state.reset() }
            return
        }
        guard state == .idle else { return }
        generation += 1
        let mine = generation
        if let made = await fresh(raw) {
            guard mine == generation, photo == raw else { return }
            stamp = made
            state.finished()
            return
        }
        guard mine == generation, photo == raw, state == .idle else { return }
        let setUp = await runner.isSetUp
        guard mine == generation, photo == raw, state == .idle else { return }
        state.start(isSetUp: setUp)
        let (runner, fresh, size) = (runner, fresh, size)
        let heard: SuperDenoiseRunner.Progress = { [weak self] progress in
            Task { @MainActor in self?.heard(progress, mine) }
        }
        job = Task { [weak self] in
            do {
                if !setUp { try await runner.setUp(progress: heard) }
                let picture = await size(raw)
                _ = try await runner.run(raw: raw, quality: .light, size: picture, progress: heard)
                let made = await fresh(raw)
                self?.finished(made, mine)
            } catch {
                self?.failed(error, mine)
            }
        }
    }

    /// The Cancel button: the job stops, its partial files go to the Trash, and the row is back to idle.
    func cancel() {
        guard state.isRunning else { return }
        stop()
    }

    /// For tests: waits for the job under way.
    func settled() async { await job?.value }

    /// What the editor's picture mixes in for this photo now, or nil for today's picture alone.
    func blend(for raw: URL, settings: SuperDenoiseSettings) -> PictureBlend? {
        guard settings.blends, photo == raw, state == .ready else { return nil }
        return PictureBlend(source: SuperDenoisePaths.derived(for: raw), stamp: stamp, amount: settings.t)
    }

    /// Cancels this row's own wait: the runner stops the denoise unless an export wants the same photo.
    private func stop() {
        generation += 1
        job?.cancel()
        job = nil
        if state.isRunning { state.reset() }
    }

    private func heard(_ progress: SuperDenoiseProgress, _ mine: Int) {
        guard mine == generation else { return }
        state.heard(progress)
    }

    private func finished(_ made: Date?, _ mine: Int) {
        guard mine == generation else { return }
        job = nil
        stamp = made
        state.finished()
    }

    private func failed(_ error: Error, _ mine: Int) {
        guard mine == generation else { return }
        job = nil
        state.failed(error)
    }
}

extension EditRenderQueue {
    /// Picture A and picture B take one render each, so the blended wait is longer than the plain one.
    static let blendedTimeout: Duration = .seconds(60)

    /// The loupe's queue: as `editor(for:engine:)` for a job without a blend; with one, A and B are rendered (B from the
    /// blend's file with A's settings document), kept for the next job that differs only in Amount, and mixed.
    static func editorBlending(for file: URL, engine: any EditorEngine) -> EditRenderQueue {
        let kept = BlendPair()
        return EditRenderQueue(limit: blendedTimeout) { job, requestID in
            guard let blend = job.blend, blend.amount > 0 else {
                return try await render(file, arguments: job.arguments, job: job, requestID: requestID, engine: engine).picture
            }
            var key = job
            key.blend?.amount = 0
            key.overlay = nil
            if let pair = kept.pair(for: key) {
                var mixed = PixelBlend.lerp(a: pair.a, b: pair.b, t: blend.amount)
                mixed.requestID = requestID
                return mixed
            }
            let a = try await render(file, arguments: job.arguments, job: job, requestID: requestID, engine: engine, readBase: true)
            let document = EmbeddedRenderEngine.document(job.arguments) ?? a.base
            let b = try await render(blend.source, arguments: PixelBlend.arguments(job.arguments, document: document), job: job,
                                     requestID: requestID, engine: engine).picture
            kept.keep(key, a.picture, b)
            return PixelBlend.lerp(a: a.picture, b: b, t: blend.amount)
        }
    }

    /// One picture of `file` for the job. `readBase`: also the settings the engine opened it with, before the edits (the
    /// document picture B is given when the edits name none).
    private static func render(_ file: URL, arguments: [String], job: Job, requestID: UInt64, engine: any EditorEngine,
                               readBase: Bool = false) async throws -> (picture: RenderedImage, base: String?) {
        let photo = try await engine.open(file)
        do {
            let base: String? = readBase ? (try? await engine.settings(of: photo)) : nil
            try await engine.setEdits(arguments, of: photo)
            let request = RenderRequest(photo: photo, width: job.region?.frameWidth ?? job.fitBox.width,
                                        height: job.region?.frameHeight ?? job.fitBox.height,
                                        flags: job.flags, requestID: requestID, region: job.region?.window)
            let picture = if let mask = job.shownMask, let embedded = engine as? EmbeddedRenderEngine {
                try await embedded.renderShowingMask(mask, request)
            } else { try await engine.render(request, priority: .editor) }
            await engine.closePhoto(photo)
            return (picture, base)
        } catch {
            await engine.closePhoto(photo)
            throw error
        }
    }
}

/// The last A and B pictures and the job (Amount left out) they were made for.
private final class BlendPair: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: (key: EditRenderQueue.Job, a: RenderedImage, b: RenderedImage)?

    func pair(for key: EditRenderQueue.Job) -> (a: RenderedImage, b: RenderedImage)? {
        lock.withLock { kept.flatMap { $0.key == key ? ($0.a, $0.b) : nil } }
    }

    func keep(_ key: EditRenderQueue.Job, _ a: RenderedImage, _ b: RenderedImage) { lock.withLock { kept = (key, a, b) } }
}

extension PixelBlend {
    /// The 100% view: the two full-size pictures mixed, drawn into sRGB RGBA8 first. Nil when either cannot be drawn.
    nonisolated static func lerp(_ a: CGImage, _ b: CGImage, t: Double) -> CGImage? {
        guard a.width == b.width, a.height == b.height, let one = rendered(a), let other = rendered(b) else { return t >= 1 ? b : a }
        return EditPanel.image(lerp(a: one, b: other, t: t))
    }

    private nonisolated static func rendered(_ image: CGImage) -> RenderedImage? {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = Data(count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? RenderedImage(width: width, height: height, stride: width * 4, rgba: data, requestID: 0) : nil
    }
}
