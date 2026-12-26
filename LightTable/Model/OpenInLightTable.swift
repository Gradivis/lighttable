//
//  OpenInLightTable.swift
//  LightTable
//
//  The PhotoBomb return path, part 2 (alpha 22): LightTable is an Alternate viewer for JPEG, PNG, TIFF, HEIC, WebP and
//  (RAF1) camera RAW (QUICK-RAW: the default editor for RAW only), so Finder's or PhotoBomb's Open With can hand it a photo. A
//  RAW in no gallery opens in a Quick RAW window (QuickRaw.swift, routed by the app delegate). A photo inside a gallery's folder
//  opens that gallery with the photo selected; anything else (no such gallery, a folder, a link that leads outside
//  every gallery, another kind of file) is ignored without a word, and nothing is ever added, copied or changed.
//  OPEN1: Finder's right-click Services item "Open in LightTable" copies a photo in no gallery
//  into the Randoms photoshoot of one persona (Library.randomsPersona; made the way New Photoshoot makes one when it is
//  missing) through IMPORT-WB's verified copy, so it is on the RAW Workbench and in that photoshoot's next Back Up Now.
//  The file opened is only read. Open With (and PhotoBomb's return path) copies nothing, as before; in a selection that
//  is partly in a gallery the rest is named in an alert rather than dropped without a word.
//

import Foundation
import UniformTypeIdentifiers

enum OpenInLightTable {
    static let types: [UTType] = [.jpeg, .png, .tiff, .heic, .webP, .rawImage]

    /// The gallery holding this file and the photo's id in it (its path within the folder, as FolderScan names it),
    /// or nil. The file's real path is used, so a link counts only when it leads into a gallery folder; the innermost
    /// folder wins when galleries nest.
    static func locate(_ url: URL, in galleries: [Gallery]) -> (gallery: Gallery, photo: Photo.ID)? {
        guard url.isFileURL, let real = PhotoBombStatus.realPath(url.path) else { return nil }
        var info = stat()
        guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let type = UTType(filenameExtension: (real as NSString).pathExtension),
              types.contains(where: type.conforms(to:)) else { return nil }
        let candidates = galleries.compactMap { g -> (Gallery, String)? in
            guard let root = PhotoBombStatus.realPath(g.folder.path) else { return nil }
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return real.hasPrefix(prefix) ? (g, String(real.dropFirst(prefix.count))) : nil
        }
        guard let (gallery, id) = candidates.max(by: { $0.1.count > $1.1.count }) else { return nil }
        return (gallery, id)
    }

    /// Opens the first gallery any of the files is in, on its Photos section, with those of the files it lists selected
    /// (as Artemis's navigate and select_photos do). False, with nothing moved, when none is or a sheet is open.
    @MainActor static func open(_ urls: [URL], galleries: [Gallery], scope: (Gallery) -> PersonaScope,
                                navigator: Navigator, underSheet: Bool, show: () -> Void = {}) async -> Bool {
        guard !underSheet else { return false }
        let found = urls.compactMap { locate($0, in: galleries) }
        guard let gallery = found.first?.gallery else { return false }
        if !gallery.scanned { await gallery.refresh() }
        let wanted = Set(found.filter { $0.gallery == gallery }.map(\.photo))
        let ids = Set(gallery.photos.map(\.id).filter(wanted.contains))
        guard !ids.isEmpty else { return false }
        show()
        navigator.go(.gallery(gallery.id, .photos), scope: scope(gallery))
        gallery.selectionRequest = ids
        return true
    }
}


@MainActor
enum OpenInRandoms {
    static let photoshootName = "Randoms"
    static let kind = GalleryType.portfolio
    static let title = "Open in LightTable"

    static func noPersona() -> String {
        "There is no persona to put the Randoms photoshoot under, so nothing was copied. Make a persona first."
    }
    static let noPhotos = "None of those files is a photo LightTable can open (JPEG, PNG, TIFF, HEIC or a camera raw). Nothing was copied."
    static func refused(_ why: String, made: Bool) -> String {
        made ? why : why.replacingOccurrences(of: "Nothing was copied.", with: "Nothing was copied, and no Randoms photoshoot was made.")
    }
    /// Open With on a selection partly in a gallery: the rest is said, not dropped.
    static func notInGallery(_ count: Int) -> String {
        (count == 1 ? "1 of those photos is" : "\(count.formatted()) of those photos are")
            + " in no gallery, so LightTable did not open \(count == 1 ? "it" : "them"). Finder's right-click Services › Open in LightTable copies photos like these into Randoms."
    }

    /// The last request's work: each request waits for the one before, so quick opens land in one Randoms, one copy
    /// after another.
    private static var tail: Task<Void, Never>?

    /// Copies the photos into Randoms after every earlier request has finished copying.
    static func copy(_ urls: [URL], into library: Library) async throws -> (Photoshoot, Int) {
        let previous = tail
        let work = Task { @MainActor () throws -> (Photoshoot, Int) in
            await previous?.value
            return try await library.addToRandoms(urls)
        }
        tail = Task { @MainActor in _ = try? await work.value }
        return try await work.value
    }
}

extension Library {
    /// The persona Randoms belongs to, never an example: Intrepid Libertine where there is one, else the persona
    /// LightTable opens with, else the first.
    var randomsPersona: Persona? {
        let real = visiblePersonas.filter { !$0.isExample }
        let opensWith = preferences.flatMap { UISettings.string(DefaultPersona.key, in: $0) }
        return real.first(where: { PhotoshootCategories.isLibertine($0) }) ?? real.first(where: { $0.id == opensWith }) ?? real.first
    }

    /// That persona's Randoms photoshoot, if it has one (the name in any case).
    func randomsPhotoshoot(of persona: Persona) -> Photoshoot? {
        photoshoots.first { $0.record.persona == persona.id && $0.record.name.caseInsensitiveCompare(OpenInRandoms.photoshootName) == .orderedSame }
    }

    /// The photos grouped by the folder holding them, in the order first named: each folder is copied on its own.
    nonisolated static func byFolder(_ files: [URL]) -> [(folder: URL, files: [URL])] {
        var order: [URL] = []
        var groups: [URL: [URL]] = [:]
        for file in files {
            let folder = file.deletingLastPathComponent().standardizedFileURL
            if groups[folder] == nil { order.append(folder) }
            groups[folder, default: []].append(file)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    /// OPEN1 (3): copies the photos into Randoms, folder by folder, each copy after any copy already running into it
    /// has ended. Every folder is checked before anything is made, so a refused copy leaves no empty Randoms behind.
    /// Returns Randoms and how many files are copied. Callers go through OpenInRandoms.copy, which runs one at a time.
    func addToRandoms(_ urls: [URL]) async throws -> (Photoshoot, Int) {
        let files = urls.filter { url in
            url.isFileURL && UTType(filenameExtension: url.pathExtension).map { type in OpenInLightTable.types.contains { type.conforms(to: $0) } } == true
                && Originals.isImage(url) && FileManager.default.fileExists(atPath: url.path)
        }
        guard !files.isEmpty else { throw ToolError(OpenInRandoms.noPhotos) }
        guard let persona = randomsPersona else { throw ToolError(OpenInRandoms.noPersona()) }
        let groups = Self.byFolder(files)
        let found = randomsPhotoshoot(of: persona)
        let asked = ArtemisRequest.NewPhotoshoot(persona: persona.id, name: OpenInRandoms.photoshootName, kind: OpenInRandoms.kind,
                                                 client: nil, workbench: nil)
        let (shootFolder, dump): (URL, URL)
        if let found {
            let recorded = found.record.photoDumpPath
            (shootFolder, dump) = (found.folder, recorded.isEmpty ? try workbenchToMake(for: found).folder : URL(fileURLWithPath: recorded))
        } else {
            let plan = try await artemisPlan(asked)
            guard let folder = plan.finals.folder, let made = plan.photoDump.folder else { throw ToolError("There is no folder for Randoms. Nothing was copied.") }
            (shootFolder, dump) = (folder, made)
        }
        for group in groups {
            if let refusal = originalsSourceRefusal(group.folder, shootFolder: shootFolder, into: dump) {
                throw ToolError(OpenInRandoms.refused(refusal, made: found != nil))
            }
        }
        var shoot: Photoshoot
        if let found { shoot = found } else { shoot = try await artemisCreate(asked) }
        var total = 0
        for group in groups {
            await ingestJob(for: shoot)?.finished()
            shoot = photoshoot(shoot.id) ?? shoot
            total += try await copyIntoWorkbench(shoot, from: group.folder, files: group.files)
        }
        return (photoshoot(shoot.id) ?? shoot, total)
    }
}
