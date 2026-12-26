//
//  QuickRaw.swift
//  LightTable
//
//  QUICK-RAW: a RAW opened from Finder (double-click, Open With, the Dock)
//  opens straight in its own small editor window, for a one-off edit and export: no photoshoot, ingest,
//  copy or catalogue. The edit is the RAW's own `<stem>.xmp` beside it (FIRST-SIDECAR, SidecarWriter). A RAW that is a
//  photoshoot's original opens that photoshoot's edit: the same sidecar and session (EditSessions is keyed by the
//  file), its history and its current version. The window and its Export button are QuickRawView.
//

import Foundation
import UniformTypeIdentifiers

@MainActor
enum QuickRaw {
    static let windowID = "quick-raw"
    static let title = "Quick RAW"
    /// The Export sheet's last format, size and quality for a loose RAW (in preferences.json's `ui` map: a loose RAW has
    /// no photoshoot.json to keep them in).
    static let lastExportSetting = "quickRawLastExport"

    /// A camera RAW file (a plain file, by its extension).
    nonisolated static func isRaw(_ url: URL) -> Bool {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .rawImage) else { return false }
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Open With's files (Finder, a double-click, the Dock icon): every RAW opens in a Quick RAW window, even one in a
    /// gallery (the main window only when he asks for it); the rest go the way they always went.
    static func split(_ urls: [URL]) -> (quick: [URL], rest: [URL]) {
        (urls.filter(isRaw), urls.filter { !isRaw($0) })
    }

    /// Files dropped on a Quick RAW window: each RAW opens in its own Quick RAW window; anything else is not taken.
    nonisolated static func dropped(_ urls: [URL]) -> [URL] { urls.filter(isRaw) }

    static let openMainMenuItem = "Open LightTable"
    static let openMainHelp = "Open the main LightTable window"

    /// Cold launch: the opens that arrived before the main window was up are all Open With (not the Services item) of
    /// RAWs, so the main window is kept hidden from its first frame and closed once a Quick RAW window is up.
    nonisolated static func hidesMainAtLaunch(_ waiting: [(urls: [URL], copyLoose: Bool)]) -> Bool {
        !waiting.isEmpty && waiting.allSatisfy { !$0.copyLoose && !$0.urls.isEmpty && $0.urls.allSatisfy(isRaw) }
    }

    /// The photoshoot whose RAW Workbench originals hold this file (never an example one).
    static func photoshoot(holding file: URL, in library: Library) -> Photoshoot? {
        library.allPhotoshoots.first { shoot in
            !shoot.isDemo && library.originalsFolder(of: shoot).map { Library.isInside(file.path, $0.path) } == true
        }
    }

    /// PUBLIC-BLUR: whether a photo of the strip (by its key) is blurred on screen, by the library's own look-up of its
    /// file; one in no photoshoot has no flags. The switch and the flags are read at every ask, inside the loupe's body,
    /// so turning Public mode on blurs a window already open.
    static func publicHidden(in library: Library, ui: UISettings = .shared) -> (String) -> Bool {
        { key in library.hidesInPublicMode(QuickRawQueue.root.appending(path: key), on: ui.publicMode) }
    }

    /// Where the edit's history is kept and which version is edited: the photoshoot's, or History/Loose and version 1.
    struct Binding {
        var history: @Sendable (URL) async -> EditHistoryLocation?
        var version: (@Sendable (URL) async -> VersionTarget?)?
        var photoshoot: Photoshoot?
    }

    static func binding(for file: URL, in library: Library) -> Binding {
        guard let shoot = photoshoot(holding: file, in: library), let workingCopy = library.originalsFolder(of: shoot) else {
            return Binding(history: { EditHistoryLocation.loose($0) }, version: nil, photoshoot: nil)
        }
        let index = OriginalsIndex.read(in: shoot.folder)
        let (id, folder) = (shoot.record.id, shoot.folder)
        return Binding(history: { original in
            EditHistoryLocation.photoshoot(id, photo: LicencePhoto.identify(original, original: original, workingCopy: workingCopy,
                                                                             shootFolder: folder, index: index))
        }, version: VersionLookup.photoshoot(folder, workingCopy: workingCopy, index: index).resolver, photoshoot: shoot)
    }

    /// The editor's context for the strip's photos, on the engine the main window uses: each photo keeps its own binding.
    static func editorContext(for files: [URL], in library: Library, confirmLightroom: @escaping () async -> Bool) -> LoupeEditor.Context {
        var histories: [String: @Sendable (URL) async -> EditHistoryLocation?] = [:]
        var versions: [String: @Sendable (URL) async -> VersionTarget?] = [:]
        for file in files {
            let bound = binding(for: file, in: library)
            histories[file.standardizedFileURL.path] = bound.history
            versions[file.standardizedFileURL.path] = bound.version
        }
        let (h, v) = (histories, versions)
        return .chosen(cli: library.places.lightCraft.cli,
                       history: { file in await (h[file.standardizedFileURL.path] ?? { EditHistoryLocation.loose($0) })(file) },
                       version: { file in await v[file.standardizedFileURL.path]?(file) }, confirmLightroom: confirmLightroom)
    }

    /// The Export sheet's request for the photo on screen or the whole strip (Export All). Loose RAWs: the folder last
    /// chosen, else the picker opens beside the first; the export write guard never writes into a RAW's own folder (or
    /// one inside it), so that is never preset (guard kept); a name that exists gets a number. One
    /// photoshoot original on its own: the photoshoot's own export, as its window asks it.
    static func exportAsk(for files: [URL], in library: Library) -> ExportAsk {
        if files.count == 1, let file = files.first, let shoot = photoshoot(holding: file, in: library) {
            return library.makeExportRequest(files: [file], of: shoot)
        }
        return ExportAsk(files: files, persona: nil, startFolder: files.first?.deletingLastPathComponent(),
                         protectedFolders: library.protectedOriginalsFolders, quickRaw: true)
    }

    /// Closing the window with edits made in it and not exported since: one question.
    static let closeTitle = "Close Quick RAW?"
    static func closeMessage(_ count: Int) -> String {
        (count == 1 ? "1 photo has" : "\(count.formatted()) photos have")
            + " edits made here that were not exported. The edits are kept in each RAW's sidecar."
    }
    static let closeAnyway = "Close"
    static let exportAll = "Export All"
    static let exportAllHelp = "Export every photo in the strip"
}

/// QUICK-RAW: the one Quick RAW window's strip, for this session only: nothing is stored, and
/// closing the window clears it. Each photo's edit lives in its own sidecar.
@MainActor
@Observable
final class QuickRawQueue {
    static let shared = QuickRawQueue()

    private(set) var files: [URL] = []
    /// The photo to show: the last one added (an existing one is selected again, never added twice).
    private(set) var selected: URL?
    /// Bumped at every add, so the window's editor is made again over the new strip.
    private(set) var revision = 0
    /// Photos edited in the window and not exported since.
    private(set) var unexported: Set<URL> = []

    /// Adds the RAWs among `urls` at the end of the strip and selects the last; false when there was none.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        let raws = QuickRaw.dropped(urls).map(\.standardizedFileURL)
        guard let last = raws.last else { return false }
        for raw in raws where !files.contains(raw) { files.append(raw) }
        selected = last
        revision += 1
        return true
    }

    func edited(_ file: URL) {
        let file = file.standardizedFileURL
        if files.contains(file) { unexported.insert(file) }
    }

    /// The folder the strip's keys are relative to (its photos come from anywhere).
    static let root = URL(fileURLWithPath: "/", isDirectory: true)

    /// The strip's edited mark, by the loupe's key for a photo.
    func isUnexported(key: String) -> Bool { unexported.contains { Originals.key($0, in: Self.root) == key } }

    func exported(_ originals: [URL]) { unexported.subtract(originals.map(\.standardizedFileURL)) }

    /// The window closed: the strip is gone.
    func clear() {
        files = []
        selected = nil
        unexported = []
        revision += 1
    }
}
