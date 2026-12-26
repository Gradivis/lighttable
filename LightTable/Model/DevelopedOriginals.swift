//
//  DevelopedOriginals.swift
//  LightTable
//
//  S1: the Originals grid shows an original with edits developed, once its developed preview is
//  in the cache (DevelopedPreviews), its own preview standing in until then and after any failure; and who made the
//  edits, for the tile's marker. Renders go through the engine (CLIRenderEngine, or EmbeddedRenderEngine when
//  EngineChoice says so), one at a time, asked for by the tiles on screen.
//  Read only: nothing here writes a sidecar.
//

import Foundation
import ImageIO
import LightTableKit
import Observation

@MainActor
@Observable
final class DevelopedOriginals {
    enum State: Equatable {
        case cached(URL)
        case needsRender(URL)
    }

    struct Entry: Equatable {
        var owner: EditApp
        /// Nil when it can't be given a developed preview (a link): the marker still shows, the preview stays.
        var state: State?
    }

    /// Who made the edits, by original key; an original with none is not here.
    private(set) var owners: [String: EditApp] = [:]
    /// The developed preview to draw, by key, once it is ready.
    private(set) var images: [String: URL] = [:]
    /// The developed preview still to render, by key: the tile on screen asks for it (its task id).
    private(set) var wanted: [String: URL] = [:]

    /// VC1c: the originals with a version 2+, by key: their versions (the card's badge counts and lists them).
    private(set) var versions: [String: ImageVersions] = [:]
    /// VERSIONS-VIEW-MODE: the view mode the last refresh drew with (its lookup's); nil is off.
    private(set) var mode: VersionMode?

    /// The version a card shows: the stored current one, or the view mode's.
    func shownID(_ key: String) -> String? { versions[key]?.effectiveID(mode) }

    /// EDITED1: the keys with a non-default edit in the sidecar or in any version. Unlike `owners` (whose marker stays after
    /// a reset), it empties when the edits go. Rebuilt by every refresh, which every save, undo, reset and paste ends in;
    /// the filmstrip's icon reads only this set, never a file.
    private(set) var edited: Set<String> = []
    /// The keys whose sidecar holds an edit, as the last refresh read them.
    @ObservationIgnored private var sidecarEdited: Set<String> = []
    @ObservationIgnored private var originalURLs: [String: URL] = [:]
    /// The untouched RAW's document of an original, by file: what a version's document is compared with. Asked once each.
    @ObservationIgnored private var untouchedDocuments: [URL: String] = [:]
    /// Asks the engine for an original's untouched document; nil on the CLI (it holds no document, nor versions).
    @ObservationIgnored private var untouchedTask: Task<Void, Never>?
    /// Returns once the untouched documents the last refresh asked for have been compared (the tests' wait).
    func untouchedSettled() async { await untouchedTask?.value }
    @ObservationIgnored var untouchedDocument: (@Sendable (_ original: URL) async -> String?)?

    /// VC1e: the document of the version 2+ a card shows (F and click-to-zoom draw it); nil for version 1, the sidecar's.
    func shownDocument(_ key: String) -> String? {
        versions[key].flatMap { $0.versions[$0.effectiveID(mode)]?.edit.document }
    }

    /// G1d: that version's Film Grain (its stored text), drawn with its document; nil for version 1 or none.
    func shownGrain(_ key: String) -> String? {
        versions[key].flatMap { $0.versions[$0.effectiveID(mode)]?.edit.grain }
    }

    /// S3b-1: the CLI, or the linked-in engine when EngineChoice says so.
    let engine: any EditorEngine
    /// VC1c: draws a version 2+'s preview from its own document (the linked-in engine's `develop(_:document:...)`); nil on
    /// the CLI, which holds no document, and then a version's card keeps its own preview.
    @ObservationIgnored var developDocument: (@Sendable (_ original: URL, _ document: String, _ grain: String?, _ target: URL) async throws -> Void)?
    /// The document (G1d: and Film Grain) each version preview still to render is drawn from, by its target.
    @ObservationIgnored private var documents: [URL: (document: String, grain: String?)] = [:]
    /// The request each key last made: a result for any other is late and dropped.
    @ObservationIgnored private var latest: [String: UInt64] = [:]
    @ObservationIgnored private var nextRequest: UInt64 = 0
    /// Refreshes started so far: a refresh that is not the newest when it finishes is dropped.
    @ObservationIgnored private var refreshes = 0
    /// Review fix: previews that failed to render, by target (an edit makes a new target): not tried again on every scroll-by.
    @ObservationIgnored private var failedTargets: Set<URL> = []

    init(engine: any EditorEngine) {
        self.engine = engine
        if let embedded = engine as? EmbeddedRenderEngine {
            developDocument = { original, document, grain, target in
                try await embedded.develop(original, document: document, grain: grain, to: target, maxPixelSize: Thumbnails.loupePixelSize)
            }
            untouchedDocument = { original in try? await embedded.untouchedSettings(of: original) }
        }
    }

    nonisolated static func help(_ owner: EditApp) -> String {
        owner == .lightroom ? "Edited in Lightroom" : "Edited"
    }

    /// Nil: no edits. Else who made them, and whether their developed preview is cached or still to render.
    nonisolated static func entry(of original: URL, key: String, in dir: URL, engine: String = "cli") -> Entry? {
        guard let edits = DevelopedPreviews.edits(of: original) else { return nil }
        guard let target = DevelopedPreviews.url(of: original, sidecar: edits.sidecar, key: key, in: dir, engine: engine, owner: edits.owner) else { return Entry(owner: edits.owner) }
        return Entry(owner: edits.owner, state: decodes(target) ? .cached(target) : .needsRender(target))
    }

    /// EDITED1: the sidecar holds an edit of LightTable's (settings, strokes, Neural Denoise or Film Grain that are not the
    /// defaults) or Lightroom's. The owner marker is no answer: it stays after a reset, which takes the edits off.
    nonisolated static func sidecarHasEdits(of original: URL) -> Bool {
        guard let sidecar = LightCraft.sidecar(of: original), let reader = SidecarReader.read(sidecar) else { return false }
        if reader.lcSettings != nil
            || hasPayloads(neural: reader.ltNeural, superDenoise: reader.ltSuperDenoise, grain: reader.ltGrain) { return true }
        return EditOwner.owner(sidecar) == .lightroom
    }

    nonisolated static func hasPayloads(neural: String?, superDenoise: String?, grain: String?) -> Bool {
        if neural != nil, !NeuralStrokesFile.read(neural).strokes.isEmpty { return true }
        if superDenoise != nil, SuperDenoiseSettings.read(superDenoise).settings != SuperDenoiseSettings() { return true }
        return grain != nil && GrainSettings.read(grain).grain != nil
    }

    /// EDITED1: a version 2+ is edited when it holds strokes, Neural Denoise or Film Grain, or its document is not the
    /// untouched RAW's. With no untouched document to compare (not asked yet, or the engine could not say) the document
    /// is not counted: never an icon on a guess.
    nonisolated static func isEdited(_ version: PhotoVersion, untouched: String?) -> Bool {
        if hasPayloads(neural: version.edit.neuralStrokes, superDenoise: version.edit.superDenoise, grain: version.edit.grain) { return true }
        guard let untouched, let a = EditState.canonical(version.edit.document), let b = EditState.canonical(untouched) else { return false }
        return a != b
    }

    /// Review fix: a cached file counts only if it is a non-empty picture ImageIO can open, so a leftover from a crash,
    /// a full disk or an iCloud placeholder is rendered again instead of blanking the tile.
    nonisolated static func decodes(_ url: URL) -> Bool {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return false }
        return true
    }

    /// The developed preview already in the cache (either engine's) for an original with edits, or for its version 2+; nil
    /// when there is none. Never renders one.
    nonisolated static func cached(_ original: URL, version: PhotoVersion? = nil, key: String, in dir: URL) -> URL? {
        if let version {
            return DevelopedPreviews.url(of: original, version: version, key: key, in: dir).flatMap { decodes($0) ? $0 : nil }
        }
        guard let edits = DevelopedPreviews.edits(of: original) else { return nil }
        return ["embedded", "cli"].lazy
            .compactMap { DevelopedPreviews.url(of: original, sidecar: edits.sidecar, key: key, in: dir, engine: $0, owner: edits.owner) }
            .first(where: decodes)
    }

    /// VC1c: a version 2+'s entry: always LightTable's edit, its preview keyed by its own document. Nil target: nothing
    /// can draw it (the CLI), and the card keeps its own preview.
    nonisolated static func entry(of original: URL, version: PhotoVersion, key: String, in dir: URL, engine: String, draws: Bool) -> Entry {
        guard draws, let target = DevelopedPreviews.url(of: original, version: version, key: key, in: dir, engine: engine) else {
            return Entry(owner: .lightCraft)
        }
        return Entry(owner: .lightCraft, state: decodes(target) ? .cached(target) : .needsRender(target))
    }

    /// Reads every original's sidecar off the main thread, then shows the cached developed previews and lists the rest.
    /// VC1c: with `versions`, an original whose current version is a version 2+ shows that version's preview instead.
    /// VERSIONS-VIEW-MODE: the lookup's view mode picks that version; nothing is written.
    func refresh(_ files: [(key: String, url: URL)], in dir: URL, versions lookup: VersionLookup? = nil) async {
        refreshes += 1
        let ticket = refreshes
        let engineKey = engine.key
        let draws = developDocument != nil
        let mode = lookup?.mode
        let (entries, found, sidecars) = await Task.detached(priority: .utility) {
            let images = lookup?.images(files.map(\.url)) ?? [:]
            var out: [String: Entry] = [:]
            var kept: [String: ImageVersions] = [:]
            var sidecars: Set<String> = []
            for file in files {
                if Self.sidecarHasEdits(of: file.url) { sidecars.insert(file.key) }
                if let image = images[file.url] {
                    kept[file.key] = image
                    if let version = image.versions[image.effectiveID(mode)] {
                        out[file.key] = Self.entry(of: file.url, version: version, key: file.key, in: dir, engine: engineKey, draws: draws)
                        continue
                    }
                }
                out[file.key] = Self.entry(of: file.url, key: file.key, in: dir, engine: engineKey)
            }
            return (out, kept, sidecars)
        }.value
        // Review fix: only the newest refresh lands, and a render that landed while this one read the disk is kept.
        guard ticket == refreshes else { return }
        versions = found
        self.mode = mode
        sidecarEdited = sidecars
        originalURLs = Dictionary(files.map { ($0.key, $0.url) }, uniquingKeysWith: { first, _ in first })
        rebuildEdited()
        askForUntouched(ticket)
        documents = [:]
        for (key, image) in found {
            if let version = image.versions[image.effectiveID(mode)], case let .needsRender(target)? = entries[key]?.state {
                documents[target] = (version.edit.document, version.edit.grain)
            }
        }
        owners = entries.mapValues(\.owner)
        let landed = images
        var shown = entries.compactMapValues { if case let .cached(url)? = $0.state { url } else { nil } }
        var pending = entries.compactMapValues { if case let .needsRender(url)? = $0.state { url } else { nil } }
        for (key, target) in pending where landed[key] == target {
            shown[key] = target
            pending[key] = nil
        }
        images = shown
        wanted = pending
    }

    /// FILTER1: the overview grid's pencil: the owner while an edit stands, nil once a reset took the edits off (`owners`
    /// alone would keep the pencil, as its marker outlives a reset).
    func editMarker(_ key: String) -> EditApp? { edited.contains(key) ? owners[key] ?? .lightCraft : nil }

    private func rebuildEdited() {
        edited = sidecarEdited.union(versions.compactMap { key, image in
            let untouched = originalURLs[key].flatMap { untouchedDocuments[$0] }
            return image.versions.values.contains { Self.isEdited($0, untouched: untouched) } ? key : nil
        })
    }

    /// The untouched documents of the originals with versions not asked yet, once each (the engine, off this refresh so a
    /// save never waits for it); the icons then count their versions' documents.
    private func askForUntouched(_ ticket: Int) {
        guard let untouchedDocument else { return }
        let wanted = versions.keys.compactMap { originalURLs[$0] }.filter { untouchedDocuments[$0] == nil }
        guard !wanted.isEmpty else { return }
        untouchedTask = Task { [weak self] in
            for url in wanted {
                guard let text = await untouchedDocument(url), let self, self.refreshes == ticket else { continue }
                self.untouchedDocuments[url] = text
            }
            guard let self, self.refreshes == ticket else { return }
            self.rebuildEdited()
        }
    }

    /// Renders one original's developed preview into the cache and shows it, unless it is no longer the one wanted by
    /// the time it lands. A failure, or an original that can't be reached, leaves its own preview showing.
    func render(_ key: String, original: URL, to target: URL) async {
        guard !failedTargets.contains(target), images[key] != target else { return }
        nextRequest += 1
        let request = nextRequest
        latest[key] = request
        do {
            if let version = documents[target], let developDocument {
                try await developDocument(original, version.document, version.grain, target)
            } else {
                try await engine.develop(original, to: target)
            }
        } catch RenderEngineError.cancelled {
            // PERF3: a newer ask for the same original took its place; not a failure.
            return
        } catch {
            if !Task.isCancelled { failedTargets.insert(target) }
            return
        }
        guard latest[key] == request, wanted[key] == target else { return }
        images[key] = target
        wanted[key] = nil
    }
}

/// PV1 (lighttable-feedback-1130): where the camera's preview of a photo gives way to LightTable's render of the same
/// photo, a short crossfade instead of a hard swap. Another photo (navigation), a return to the preview, and Reduce Motion
/// are hard swaps. Nothing is cached or rendered for it: the two pictures are the ones already on screen.
enum RenderFade {
    static let seconds = 0.4

    /// The loupe: its picture's identity is whether the render is shown, never the photo, so only a stand-in turning into
    /// its own render fades.
    static func loupe(toRender rendered: Bool, reduceMotion: Bool) -> Bool { rendered && !reduceMotion }

    /// The grid: an edited tile's picture changing from one decoded url to another (its preview to its developed render);
    /// a first picture, or a tile without edits, appears as before.
    static func grid(keepsShown: Bool, shown: URL?, next: URL, reduceMotion: Bool) -> Bool {
        keepsShown && !reduceMotion && shown != nil && shown != next
    }
}
