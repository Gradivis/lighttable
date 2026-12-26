//
//  EditRenderQueue.swift
//  LightTableKit
//
//  S3a step 2: the editor's pictures, one at a time. The CLI cannot be stopped once it runs, so a fast drag must not
//  pile up renders: one is in flight, the newest request waits behind it, and an older one still waiting is dropped
//  (its caller is told it was superseded). A picture that arrives after a newer request was made is dropped too, so a
//  late render can never land on a newer edit (or, since each photo has its own queue, on another original). SPEED-DRAG:
//  except a draft while the same drag goes on, or a control slower than the drag would show nothing until it stops. The wait
//  is capped (30 s, as click to zoom); the render itself is left to finish by itself, its result ignored.
//

import Foundation
import CoreGraphics
import os

public actor EditRenderQueue {
    public enum Outcome: Equatable, Sendable {
        case picture(RenderedImage)
        /// A newer request was made first: draw nothing for this one.
        case superseded
        case failed(String)
        case timedOut
    }

    /// What one picture is asked for with: the edits as `--set` arguments, and (S3b-2, engines that take them) whether a
    /// control is moving (a draft) and the window of a zoomed view.
    public struct Job: Equatable, Sendable {
        public var arguments: [String]
        public var draft = false
        public var region: LoupeZoom.Region?
        /// Crop slice: the crop tool is open, so the picture is the whole oriented photo, unturned (the engine's
        /// `applyCrop` off; flips kept). Part of the job's equality, so the two pictures are never taken for each other.
        public var cropTool = false
        /// The box the fit picture is made to fit (FitRenderSize): Q1b, the loupe's own pixels, so it is drawn 1:1.
        public var fitBox = FitRenderSize.Box(square: FitRenderSize.floor)
        /// A square box of this long edge (full screen and the preset previews, which know no view).
        public var fitEdge: Int {
            get { fitBox.longEdge }
            set { fitBox = FitRenderSize.Box(square: newValue) }
        }
        /// Neural slice 3d: drawn over the picture (the Mac's saved neural strokes). Part of the job's equality, so adding
        /// or undoing a stroke asks for a new picture.
        public var overlay: (any RenderOverlay)?
        /// RF2: a second picture of the same edits blended over this one (Super Denoise). Part of the job's equality, so a
        /// new Amount or a newer derived file asks for a new picture; nil is the plain picture.
        public var blend: PictureBlend?
        /// Masks step 2B: this mask (its id) tinted red over the picture, for the Masks panel. Part of the job's equality, so a
        /// tinted picture is never taken for the plain one. Only the Mac's loupe asks for it and draws it (`editorBlending`).
        public var shownMask: UInt32?

        public init(arguments: [String], draft: Bool = false, region: LoupeZoom.Region? = nil, cropTool: Bool = false,
                    fitEdge: Int = FitRenderSize.floor, fitBox: FitRenderSize.Box? = nil, overlay: (any RenderOverlay)? = nil) {
            self.arguments = arguments
            self.draft = draft
            self.region = region
            self.cropTool = cropTool
            self.fitBox = fitBox ?? FitRenderSize.Box(square: fitEdge)
            self.overlay = overlay
        }

        public static func == (a: Job, b: Job) -> Bool {
            guard a.arguments == b.arguments, a.draft == b.draft, a.region == b.region, a.cropTool == b.cropTool, a.fitBox == b.fitBox,
                  a.blend == b.blend, a.shownMask == b.shownMask else { return false }
            switch (a.overlay, b.overlay) {
            case (nil, nil): return true
            case let (one?, other?): return one.isSame(as: other)
            default: return false
            }
        }

        /// The session's edits as they are now: a draft while one of its controls moves, if the engine `drafts`.
        @MainActor
        public static func of(_ session: any EditSessioning, drafts: Bool, region: LoupeZoom.Region? = nil, cropTool: Bool = false,
                              fitEdge: Int = FitRenderSize.floor, fitBox: FitRenderSize.Box? = nil, overlay: (any RenderOverlay)?) -> Job {
            Job(arguments: session.renderArguments, draft: drafts && session.interacting, region: region, cropTool: cropTool, fitEdge: fitEdge,
                fitBox: fitBox, overlay: overlay)
        }

        /// What a picture rendered for this job is, for the overlay: a window of the frame when zoomed.
        /// A picture that is not the window's size (the engine drew the whole frame instead) is the frame itself.
        public func target(for picture: RenderedImage) -> RenderTarget {
            if let region, picture.width == region.window.width, picture.height == region.window.height {
                return RenderTarget(frame: CGSize(width: region.frameWidth, height: region.frameHeight), window: region.window, cropOff: cropTool)
            }
            return RenderTarget(frame: CGSize(width: picture.width, height: picture.height), window: nil, cropOff: cropTool)
        }

        public var flags: RenderFlags {
            var flags: RenderFlags = cropTool ? [] : [.applyCrop]
            if draft { flags.insert(.draft) }
            return flags
        }
    }

    /// Renders for the given job, tagged with the request id; may take as long as the CLI takes.
    public typealias Render = @Sendable (_ job: Job, _ requestID: UInt64) async throws -> RenderedImage

    private struct Pending {
        var id: UInt64
        var job: Job
        var continuation: CheckedContinuation<Outcome, Never>
        var submitted = ContinuousClock.now
    }

    public static let timeout: Duration = .seconds(30)

    private let render: Render
    private let limit: Duration
    private var latest: UInt64 = 0
    private var inFlight = false
    private var pending: Pending?
    /// The request whose render passed its deadline and still runs: nothing else starts until it ends (the engine cannot
    /// stop it), so abandoned renders never pile up. `endedWork` is the newest request whose work has ended.
    private var abandoned: UInt64?
    /// P0-FIX: when the abandoned render passed its deadline, for the log of how long the queue was held after it.
    private var abandonedAt: ContinuousClock.Instant?
    private var endedWork: UInt64 = 0

    public init(limit: Duration = EditRenderQueue.timeout, render: @escaping Render) {
        self.limit = limit
        self.render = render
    }

    /// Asks for a picture of the photo with these edits. Returns when it is drawn, superseded, failed or out of time.
    public func submit(_ arguments: [String]) async -> Outcome { await submit(Job(arguments: arguments)) }

    public func submit(_ job: Job) async -> Outcome {
        latest &+= 1
        let id = latest
        return await withCheckedContinuation { continuation in
            if pending != nil { Perf.event("queue.superseded", note: "waiting") }
            pending?.continuation.resume(returning: .superseded)
            pending = Pending(id: id, job: job, continuation: continuation)
            if !inFlight { startNext() }
        }
    }

    /// The id the next request will carry minus one: what a late result is compared with.
    public var newestRequest: UInt64 { latest }

    private func startNext() {
        guard let next = pending else { return }
        pending = nil
        inFlight = true
        Task { await run(next) }
    }

    private func run(_ request: Pending) async {
        let (render, limit) = (self.render, self.limit)
        Perf.span("queue.wait", since: request.submitted, note: request.job.draft ? "draft" : "full")
        let result: Result<RenderedImage, FailureText>? = await Deadline.within(limit) { [self] in
            let result: Result<RenderedImage, FailureText>
            do {
                // Drawn over while this is the picture's only owner, so the pixels are changed in place, never copied.
                var picture = try await Perf.measure("queue.render", note: request.job.draft ? "draft" : "full") {
                    try await render(request.job, request.id)
                }
                request.job.overlay?.draw(on: &picture, target: request.job.target(for: picture))
                result = .success(picture)
            } catch { result = .failure(FailureText(text: Self.describe(error))) }
            await workEnded(request.id)
            return result
        }
        let outcome: Outcome
        switch result {
        case nil: outcome = .timedOut
        case let .failure(failure)?: outcome = request.id == latest ? .failed(failure.text) : .superseded
        case let .success(image)?:
            outcome = (request.id == latest || stillDragging(request.job)) && image.requestID == request.id ? .picture(image) : .superseded
        }
        if outcome == .superseded { Perf.event("queue.superseded", note: "late") }
        request.continuation.resume(returning: outcome)
        if outcome == .timedOut {
            let (after, id, kind) = (EditFlowLog.seconds(limit), request.id, request.job.draft ? "draft" : "full")
            EditFlowLog.log.error("render timed out after \(after, privacy: .public) s (request \(id, privacy: .public), \(kind, privacy: .public))")
        }
        if outcome == .timedOut, endedWork != request.id {
            abandoned = request.id
            abandonedAt = .now
            return
        }
        inFlight = false
        startNext()
    }

    /// SPEED-DRAG: whether `job` is a draft and what is asked for since is another draft of the same frame: the drag goes on,
    /// so this picture shows until the next one, a render away. Pictures end in the order they were asked for.
    private func stillDragging(_ job: Job) -> Bool {
        guard job.draft, let next = pending?.job, next.draft else { return false }
        return next.region == job.region && next.cropTool == job.cropTool && next.fitBox == job.fitBox && next.shownMask == job.shownMask
    }

    private func workEnded(_ id: UInt64) {
        endedWork = id
        guard abandoned == id else { return }
        if let abandonedAt {
            let held = EditFlowLog.seconds(.now - abandonedAt)
            EditFlowLog.log.error("queue held \(held, privacy: .public) s after a timed-out render (request \(id, privacy: .public)) before the next")
        }
        abandoned = nil
        abandonedAt = nil
        inFlight = false
        startNext()
    }

    /// The loupe's queue for one original: each picture opens it in `engine`, sets the edits, renders at editor priority
    /// (fit to the job's `fitBox`, or the job's window of its frame) and closes it again.
    public static func editor(for file: URL, engine: any EditorEngine) -> EditRenderQueue {
        EditRenderQueue { job, requestID in
            let photo = try await engine.open(file)
            do {
                try await engine.setEdits(job.arguments, of: photo)
                let request = RenderRequest(photo: photo, width: job.region?.frameWidth ?? job.fitBox.width,
                                            height: job.region?.frameHeight ?? job.fitBox.height,
                                            flags: job.flags, requestID: requestID,
                                            region: job.region?.window)
                let picture = try await engine.render(request, priority: .editor)
                await engine.closePhoto(photo)
                return picture
            } catch {
                await engine.closePhoto(photo)
                throw error
            }
        }
    }

    private struct FailureText: Error, Sendable { var text: String }

    private static func describe(_ error: Error) -> String {
        if case let RenderEngineError.other(text) = error { return text }
        return String(describing: error)
    }
}

/// RF2: another file of the same photo (a Super Denoise DNG) rendered with the same edits and mixed in by `amount`
/// (0...1). `stamp` is the file's modification date, so a remade file is never taken for the old one.
public struct PictureBlend: Equatable, Sendable {
    public var source: URL
    public var stamp: Date?
    public var amount: Double

    public init(source: URL, stamp: Date?, amount: Double) {
        self.source = source
        self.stamp = stamp
        self.amount = amount
    }
}

/// What is drawn over an editor picture after the engine's render (the Mac's neural strokes).
public protocol RenderOverlay: Sendable {
    /// The same overlay: a job with it needs no new picture.
    func isSame(as other: any RenderOverlay) -> Bool
    /// Draws itself, in place, over a picture rendered for `target`.
    func draw(on picture: inout RenderedImage, target: RenderTarget)
}

public extension RenderOverlay where Self: Equatable {
    func isSame(as other: any RenderOverlay) -> Bool { (other as? Self) == self }
}

/// What a rendered picture is: the whole frame, or a window of it when zoomed, with the crop on or off.
public struct RenderTarget: Equatable, Sendable {
    public var frame: CGSize
    public var window: PixelRect?
    public var cropOff: Bool

    public init(frame: CGSize, window: PixelRect? = nil, cropOff: Bool) {
        self.frame = frame
        self.window = window
        self.cropOff = cropOff
    }
}

public enum Deadline {
    /// The first of `work` and the time limit to finish, returned at once: nil when the limit comes first. Not a task
    /// group (which would wait for the slow child to end): the work, which cannot be stopped half way, is left to
    /// finish on its own and its result dropped.
    public static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let race = Race<T>()
        return await withCheckedContinuation { continuation in
            race.install(continuation)
            Task.detached { race.finish(await work()) }
            race.timer(Task.detached {
                try? await Task.sleep(for: limit)
                race.finish(nil)
            })
        }
    }

    /// One answer, once: whoever finishes first resumes the waiter, the other is ignored.
    private final class Race<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        private var timerTask: Task<Void, Never>?
        private var done = false

        func install(_ continuation: CheckedContinuation<T?, Never>) { lock.withLock { self.continuation = continuation } }

        func timer(_ task: Task<Void, Never>) {
            let stop = lock.withLock { () -> Bool in
                timerTask = task
                return done
            }
            if stop { task.cancel() }
        }

        func finish(_ value: T?) {
            let (resume, timer) = lock.withLock { () -> (CheckedContinuation<T?, Never>?, Task<Void, Never>?) in
                guard !done else { return (nil, nil) }
                done = true
                return (continuation, timerTask)
            }
            timer?.cancel()
            resume?.resume(returning: value)
        }
    }
}
