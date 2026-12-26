//
//  CollageReopen.swift
//  LightTable
//
//  COL-M4: a saved collage opened again from the recipe beside it. Reading only: the JPEG
//  and the recipe it came from are never written, and Save always makes the next free name (CollageFiles.names).
//

import CollageKit
import Foundation

enum CollageReopen {
    /// A recipe is a few KB; anything this large is not one of ours and is not read.
    static let fileSizeLimit: Int64 = 1 << 20

    /// The recipe of a saved collage: same folder, same stem.
    static func recipeURL(of collage: URL) -> URL {
        collage.deletingLastPathComponent().appending(path: collage.deletingPathExtension().lastPathComponent + CollageFiles.recipeSuffix)
    }

    /// Whether a recipe is there, on this Mac or still in iCloud. A link or a folder of that name is none.
    static func hasRecipe(_ collage: URL) -> Bool {
        let recipe = recipeURL(of: collage)
        var info = stat()
        if lstat(recipe.path, &info) == 0 { return info.st_mode & S_IFMT == S_IFREG }
        return JSONFile.isEvicted(recipe)
    }

    /// The collage as saved, or why it can't be opened. Reads the disk: off the main thread.
    static func read(_ collage: URL) -> Result<CollageDocument, CollageFiles.Refusal> {
        let recipe = recipeURL(of: collage)
        guard hasRecipe(collage) else { return .failure(.init(reason: "it has no recipe beside it")) }
        if JSONFile.stillDownloading(recipe) {
            return .failure(.init(reason: "its recipe is still being downloaded from iCloud. Try again in a moment"))
        }
        var info = stat()
        guard lstat(recipe.path, &info) == 0, Int64(info.st_size) <= fileSizeLimit, let object = JSONFile.read(recipe) else {
            return .failure(.init(reason: "its recipe can't be read"))
        }
        return document(from: object)
    }

    /// A recipe's contents, checked: the version first, then that the cells and sources are the layout's and the numbers
    /// ones LightTable makes. Pan and zoom are brought within the Kit's limits, as its render does.
    static func document(from object: [String: Any]) -> Result<CollageDocument, CollageFiles.Refusal> {
        switch JSONFile.version(of: object) {
        case let .number(version) where version > CollageDocument.currentVersion:
            return .failure(.init(reason: "its recipe was written by a newer LightTable"))
        case .unknown:
            return .failure(.init(reason: "its recipe has a version this LightTable doesn't know"))
        default: break
        }
        // A record without a version reads as version 1 (docs/DATA-COMPATIBILITY.md).
        let whole = object.merging(["version": CollageDocument.currentVersion]) { old, _ in old }
        guard let data = try? JSONSerialization.data(withJSONObject: whole),
              var document = try? JSONDecoder().decode(CollageDocument.self, from: data) else {
            return .failure(.init(reason: "its recipe is damaged or incomplete"))
        }
        guard let layout = document.recipe.layout else { return .failure(.init(reason: "its recipe names a layout this LightTable doesn't have")) }
        guard document.recipe.cells.count == layout.cells.count, document.sources.count == layout.cells.count else {
            return .failure(.init(reason: "its recipe's cells do not match its layout"))
        }
        guard CollageEditing.isSensible(document.recipe.canvas) else { return .failure(.init(reason: "its recipe's canvas size is not one LightTable can use")) }
        let percent = 0.0...10.0
        guard percent.contains(document.recipe.borderPercent), percent.contains(document.recipe.gutterPercent),
              document.sources.allSatisfy({ $0.map(staysInFinals) ?? true }) else {
            return .failure(.init(reason: "its recipe is damaged or incomplete"))
        }
        document.version = CollageDocument.currentVersion
        document.recipe.cells = document.recipe.cells.map(\.clamped)
        return .success(document)
    }

    /// A final's path stays inside its Finals folder.
    private static func staysInFinals(_ source: CollageSource) -> Bool {
        !source.photoshoot.isEmpty && !source.final.isEmpty && !source.final.hasPrefix("/")
            && !source.final.split(separator: "/").contains("..")
    }

    /// The document with every final that can't be used here taken out of its cell, and a note naming each. The others
    /// keep their pan and zoom, with a note where V1 and V2 Finals both hold the name. `whyNot` says why a photoshoot is
    /// not offered.
    static func usable(_ document: CollageDocument, in shoots: [Photoshoot], whyNot: (String) -> String) -> (document: CollageDocument, notes: [CollageNote]) {
        var document = document, notes: [CollageNote] = []
        for (index, source) in document.sources.enumerated() {
            guard let source else { continue }
            let reason = CollageFiles.url(of: source, in: shoots) == nil ? whyNot(source.photoshoot) : CollageFiles.trouble(with: source, in: shoots)
            guard let reason else {
                if CollageFiles.isInBothVersions(source, in: shoots) { notes.append(.bothVersions(cell: index, source: source)) }
                continue
            }
            document.sources[index] = nil
            document.recipe.cells[index] = CollageCell()
            notes.append(.leftEmpty(cell: index, text: "Cell \(index + 1) was left empty: \(source.final) can't be used, \(reason)."))
        }
        return (document, notes)
    }
}

/// What the page says of one cell of an opened collage, for as long as it is true of that cell.
enum CollageNote: Equatable {
    case leftEmpty(cell: Int, text: String)
    case bothVersions(cell: Int, source: CollageSource)

    var text: String {
        switch self {
        case let .leftEmpty(_, text): text
        case let .bothVersions(cell, source):
            "Cell \(cell + 1) shows \(source.final) from V2 Finals. V1 Finals has one of the same name too, and the recipe does not say which it was made from."
        }
    }

    func holds(in document: CollageDocument) -> Bool {
        switch self {
        case let .leftEmpty(cell, _): document.sources.indices.contains(cell) && document.sources[cell] == nil
        case let .bothVersions(cell, source): document.sources.indices.contains(cell) && document.sources[cell] == source
        }
    }
}

enum CollageReopenWords {
    static let edit = "Edit Collage"
    static let help = "Open this collage again on the Collages page. Saving makes a new collage and leaves this one as it is."
    static let noRecipe = "This file has no recipe beside it, so it can't be edited. Collages saved on the Collages page have one."

    static func refused(_ name: String, reason: String) -> String { "\(name) could not be opened: \(reason)." }
}

/// What outlasts the Collages page, which is made afresh each time it is shown: the saved collage it is to open, and the
/// work left on it unsaved, per persona, so opening a collage can be undone back to that work. In memory only.
@MainActor @Observable final class CollageDesk {
    static let shared = CollageDesk()

    /// The saved collage (its JPEG) the page is to open next.
    var request: URL?
    /// The eyedropper is waiting for a click. Here because Esc is taken by the window's key monitor (BackKeyMonitor).
    var pickingColour = false
    private(set) var left: [PersonaScope: CollageDocument] = [:]

    /// The page is going: keeps a collage with finals in it that differs from `clean` (as started, opened or last saved).
    /// One with nothing to lose leaves the earlier work kept.
    func leave(_ document: CollageDocument, clean: CollageDocument?, scope: PersonaScope) {
        guard document != clean, !document.photoshoots.isEmpty else { return }
        left[scope] = document
    }

    /// Saved, so no longer unsaved work.
    func saved(_ document: CollageDocument, scope: PersonaScope) {
        if left[scope] == document { left[scope] = nil }
    }
}

extension Library {
    /// Why the Collages page does not offer a photoshoot, for the persona on screen.
    func whyNotOfferedForCollages(_ id: String, in scope: PersonaScope) -> String {
        guard let shoot = allPhotoshoots.first(where: { $0.record.id == id }) else { return "its photoshoot is no longer listed" }
        let summary = summary(of: shoot)
        if shoot.isDemo { return "its photoshoot \(summary.name) is an example" }
        if isArchived(shoot) { return "its photoshoot \(summary.name) is archived" }
        if self.scope(of: shoot) != scope { return "its photoshoot \(summary.name) belongs to another persona (\(summary.persona))" }
        return "its photoshoot \(summary.name) has no Finals folder"
    }
}
