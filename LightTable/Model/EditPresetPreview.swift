//
//  EditPresetPreview.swift
//  LightTable
//
//  Slice 2b: the Presets list's hover preview. While the pointer rests on a row the loupe
//  draws that preset at the current Amount, rendered through the editor's own queue and engine. It is a pure overlay of
//  the loupe's picture: nothing is written, no history step, no autosave, no change to the session's edits.
//
//  Every ask carries a token. Moving to another row, leaving the list, an edit, a drag, a click or closing the panel
//  bumps the token, so a render that lands afterwards is dropped and never shown. The CLI cannot be stopped once it
//  runs, so one render is in flight and only the newest row waits behind it. Renders already made are kept for flicking
//  between rows in a small in-memory cache (EditPresetPreviewCache).
//

import AppKit
import Foundation
import LightTableKit
import Observation
import os

/// Pictures already rendered, bounded by count and by bytes, the least recently used going first. Keyed by photo, preset,
/// Amount and the photo's edit revision, so a picture is only ever used for the very edits it was made from.
struct EditPresetPreviewCache {
    struct Key: Hashable {
        var original: String
        var preset: String
        var amount: Int
        var revision: Int
        /// The preset file's modification time (seconds), so a preset edited in place is never answered from the old picture.
        var presetStamp: Double = 0
        /// The profile picked over the photo (nil: its own), so a picture is never shown over another profile.
        var profile: String?
        /// Q1b2: the box it was made for (the loupe's), so a picture from before a resize is made again at the new size.
        var box: FitRenderSize.Box?
    }

    /// Six pictures at the loupe's fitted size and 80 MiB held: whichever is reached first (Q1b2: the loupe's exact box, about
    /// 7 MB on a laptop, up to 40 MB on a 4K display, where the bytes bound it to two). True memory is about 90 to 100 MiB: the picture being stored sits beside the full cache until the
    /// oldest goes, and the loupe draws one more copy as an NSImage. It sits beside the engine's own budget (1 GiB), not inside it.
    static let maxEntries = 6
    static let maxBytes = 80 * 1024 * 1024

    let maxEntries: Int
    let maxBytes: Int
    /// Least recently used first.
    private var entries: [(key: Key, image: RenderedImage)] = []

    init(maxEntries: Int = EditPresetPreviewCache.maxEntries, maxBytes: Int = EditPresetPreviewCache.maxBytes) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    var count: Int { entries.count }
    var bytes: Int { entries.reduce(0) { $0 + $1.image.rgba.count } }

    mutating func store(_ image: RenderedImage, for key: Key) {
        entries.removeAll { $0.key == key }
        guard image.rgba.count <= maxBytes else { return }
        entries.append((key, image))
        while entries.count > maxEntries || bytes > maxBytes { entries.removeFirst() }
    }

    mutating func lookup(_ key: Key) -> RenderedImage? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let found = entries.remove(at: index)
        entries.append(found)
        return found.image
    }

    /// The photo or its edits changed: anything made for another photo or other edits goes.
    mutating func retain(original: String, revision: Int) {
        entries.removeAll { $0.key.original != original || $0.key.revision != revision }
    }

    mutating func clear() { entries = [] }
}

/// Makes the picture for one preset at one Amount: the preset's values over the session's edits (the same start Apply
/// uses), then one render through the same EditRenderQueue type and engine the editor draws with, at the loupe's own
/// fitted size and never as a rough pass. One queue per original, kept only for the latest one.
@MainActor
final class EditPresetPreviewRenderer {
    private let makeQueue: (URL) -> EditRenderQueue
    private var queue: (original: URL, queue: EditRenderQueue)?

    init(makeQueue: @escaping (URL) -> EditRenderQueue) { self.makeQueue = makeQueue }

    convenience init(engine: any EditorEngine) {
        self.init(makeQueue: { EditRenderQueue.editor(for: $0, engine: engine) })
    }

    /// nil when anything goes wrong or is superseded: the loupe then simply keeps its picture.
    /// `fitBox` (Q1b2): the loupe's own box, so the hover preview is drawn 1:1 as the loupe's picture is; else a `fitEdge` square.
    func render(_ session: EditSession, _ preset: EditPreset, amount: Int, fitEdge: Int = FitRenderSize.floor,
                fitBox: FitRenderSize.Box? = nil) async -> RenderedImage? {
        guard let arguments = try? await session.presetPreviewArguments(preset, amount: amount) else { return nil }
        let queue: EditRenderQueue
        if let kept = self.queue, kept.original == session.original { queue = kept.queue } else {
            queue = makeQueue(session.original)
            self.queue = (session.original, queue)
        }
        guard case let .picture(image) = await queue.submit(EditRenderQueue.Job(arguments: arguments, fitEdge: fitEdge, fitBox: fitBox)) else { return nil }
        return image
    }
}

@MainActor
@Observable
final class EditPresetPreview {
    typealias Sleep = @Sendable (Duration) async throws -> Void
    typealias Produce = @MainActor (_ session: EditSession, _ preset: EditPreset, _ amount: Int) async -> RenderedImage?

    /// How long the pointer rests on a row before a render is asked for.
    static let rest: Duration = .milliseconds(120)

    /// The picture to draw over the loupe's own, and the row, photo and edits it is for; nil when nothing is previewed.
    private(set) var image: RenderedImage?
    /// `image` as the loupe draws it, made once when it lands.
    private(set) var picture: NSImage?
    private(set) var presetID: String?
    private(set) var original: URL?
    private(set) var revision = 0

    /// How a picture is made (set when the loupe has its engine); nothing is asked while it is nil.
    @ObservationIgnored var produce: Produce?
    /// Q1b2: the box the loupe's pictures are made for now (the loupe keeps it current); the preview is made for it too.
    @ObservationIgnored var box: FitRenderSize.Box?
    /// True while the Presets asks to the session are out: the preview stands back.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    @ObservationIgnored var cache = EditPresetPreviewCache()

    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var hovered: String?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var wanted: Ask?

    private struct Ask {
        var token: Int
        var session: EditSession
        var preset: EditPreset
        var amount: Int
        var revision: Int
        var key: EditPresetPreviewCache.Key
    }

    init(sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) { self.sleep = sleep }

    /// The same, as the loupe draws it.
    func drawn(for original: URL, revision: Int) -> NSImage? {
        self.original == original && self.revision == revision ? picture : nil
    }

    // MARK: From the list

    /// The pointer is on a row (or the Amount moved while it rests there).
    func hover(_ preset: EditPreset, amount: Int, session: EditSession) {
        bump()
        if let reason = Self.refusal(hasProducer: produce != nil, interacting: session.interacting, stepHeld: session.stepHeld, busy: isBusy()) {
            Self.log.notice("hover refused for \(preset.id, privacy: .public): \(reason, privacy: .public)")
            return
        }
        hovered = preset.id
        cache.retain(original: session.original.path, revision: session.revision)
        let stamp = (try? preset.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = EditPresetPreviewCache.Key(original: session.original.path, preset: preset.id, amount: amount, revision: session.revision, presetStamp: stamp, profile: session.previewProfile, box: box)
        if let hit = cache.lookup(key) {
            show(hit, preset: preset.id, session: session)
            return
        }
        let ask = Ask(token: token, session: session, preset: preset, amount: amount, revision: session.revision, key: key)
        debounce = Task { [sleep] in
            do { try await sleep(Self.rest) } catch { return }
            guard !Task.isCancelled, ask.token == self.token else { return }
            self.want(ask)
        }
    }

    /// The pointer left the row or the list, the list scrolled, or the panel closed: the loupe reverts at once.
    func leave() {
        bump()
        hovered = nil
    }

    /// The photo's edits changed (a slider, a click, an undo): what was shown or kept was for older edits.
    func editsChanged() {
        leave()
        cache.clear()
    }

    /// The panel left the photo or closed.
    func reset() { editsChanged() }

    /// Waits for the rest and for every render already asked (tests).
    func settle() async {
        await debounce?.value
        await pump?.value
    }

    // MARK: Asking

    private func bump() {
        token &+= 1
        debounce?.cancel()
        debounce = nil
        wanted = nil
        if image != nil { image = nil; picture = nil }
        presetID = nil
    }

    private func show(_ picture: RenderedImage, preset: String, session: EditSession) {
        image = picture
        self.picture = EditPanel.image(picture).map { NSImage(cgImage: $0, size: NSSize(width: picture.width, height: picture.height)) }
        presetID = preset
        original = session.original
        revision = session.revision
    }

    private func want(_ ask: Ask) {
        wanted = ask
        if pump == nil { pump = Task { await drain() } }
    }

    /// One render at a time; only the newest ask waits behind it.
    private func drain() async {
        while let ask = wanted {
            wanted = nil
            guard ask.token == token else { continue }
            if let reason = refusal(for: ask) {
                Self.log.notice("render refused for \(ask.preset.id, privacy: .public): \(reason, privacy: .public)")
                continue
            }
            guard let produce else { continue }
            let made = await produce(ask.session, ask.preset, ask.amount)
            // The answer counts only for the very row, photo and edits it was asked for, with the pointer still there.
            guard let made, ask.token == token, hovered == ask.preset.id, ready(for: ask) else { continue }
            cache.store(made, for: ask.key)
            show(made, preset: ask.preset.id, session: ask.session)
        }
        pump = nil
    }

    private func ready(for ask: Ask) -> Bool { refusal(for: ask) == nil }

    private func refusal(for ask: Ask) -> String? {
        Self.refusal(hasProducer: produce != nil, interacting: ask.session.interacting, stepHeld: ask.session.stepHeld,
                     busy: isBusy(), revisionMoved: ask.session.revision != ask.revision)
    }

    // MARK: PERF-C diagnostics

    /// PERF-C: hover previews were seen refused for a whole session. Each refusal is logged with its reasons, so
    /// `log stream --predicate 'subsystem BEGINSWITH "com.hyperhumans.lighttable" AND category == "PresetPreview"'`
    /// shows which one holds (the suspect: `interacting` left true after a cancelled slider drag).
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.hyperhumans.lighttable", category: "PresetPreview")

    /// Every reason a preview is refused right now, with the `interacting` flag always named; nil when none.
    nonisolated static func refusal(hasProducer: Bool, interacting: Bool, stepHeld: Bool, busy: Bool, revisionMoved: Bool = false) -> String? {
        var reasons: [String] = []
        if !hasProducer { reasons.append("no engine") }
        if stepHeld { reasons.append("step held") }
        if busy { reasons.append("presets busy") }
        if revisionMoved { reasons.append("edits changed") }
        guard interacting || !reasons.isEmpty else { return nil }
        return (reasons + ["interacting=\(interacting)"]).joined(separator: ", ")
    }
}
