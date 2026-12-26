//
//  VersionStrip.swift
//  LightTable
//
//  VC1c: the loupe's version strip. One chip per version of the photo on screen, in the stored
//  order, the selected chip being its current version (the one edited, shown, exported and pasted onto), and a "+" for
//  New Version. Each change goes through VersionStore; before the version on screen changes, the editing panel saves
//  and lets go of it, then opens the new current one. Ratings and picks stay one per image and are not touched here.
//  Also the grid's per-image lookup (`VersionLookup`): which version each card shows, and how many it has.
//

import Foundation
import LightTableKit
import Observation
import SwiftUI

/// PLACEHOLDER WORDING: The user to change.
enum VersionStripWords {
    static let newVersion = "New Version"
    static let newVersionHelp = "New Version from this one"
    static let newVersionMenu = "New Version"
    static let newFromOriginal = "New Version from Original"
    static let duplicate = "Duplicate"
    static let rename = "Rename"
    static let delete = "Delete"
    static let deletedVersions = "Deleted Versions"
    static let noneDeleted = "None"
    static func restore(_ name: String) -> String { "Restore \(name)" }
    static func chipHelp(_ name: String) -> String { "Edit and show \(name)" }
    static let chipMenuHelp = "Duplicate, rename or delete this version"
    static func badge(_ count: Int) -> String { "\(count) versions" }
    static func badgeHelp(_ names: [String], current: String?) -> String {
        (names.map { $0 == current ? "\($0) (shown)" : $0 } + ["Click to show the next version"]).joined(separator: "\n")
    }
    /// ALT-TILE-NAME: the word on a grid card's and a filmstrip tile's badge: nothing while main is shown, else the shown
    /// version's short name, so main and alternates tell apart in a mixed set without hovering.
    /// VERSIONS-VIEW-MODE: the version the mode shows.
    static func shownName(_ image: ImageVersions?, mode: VersionMode? = nil) -> String? {
        guard let image else { return nil }
        let shown = image.effectiveID(mode)
        guard shown != VersionFile.mainID, let name = image.name(of: shown) else { return nil }
        return shortName(name)
    }
    /// "Version 3" reads "V3"; a name longer than 8 characters keeps its first 7 and an ellipsis.
    static func shortName(_ name: String) -> String {
        let defaultPrefix = "Version "
        if name.hasPrefix(defaultPrefix), let number = Int(name.dropFirst(defaultPrefix.count)) { return "V\(number)" }
        return name.count > 8 ? "\(name.prefix(7))…" : name
    }
    static func finalLabel(_ name: String) -> String { "\(name) version" }
    static let duplicatePhoto = "Duplicate Photo"
    static let duplicatePhotoShowHelp = "Show this photo's main and copies"
    static let duplicatePhotoHideHelp = "Hide the main and copies bar"
    static let duplicatePhotoUnavailableHelp = "Copies aren't offered here"
    static let stackSymbol = "square.3.layers.3d.down.right"
    static let held = "Save or resolve this photo's edits first: they couldn't be saved."
    static let previousVersion = "Previous Version"
    static let nextVersion = "Next Version"
}

/// ALT-SWITCH-KEY: Photo › Version's Previous Version and Next Version. Option with the brackets: ⌘[ ⌘] are Back and Forward,
/// ⌥⌘[ ⌥⌘] the galleries, ⇧⌘[ ⇧⌘] the sets, and the bare brackets size a brush (zoom is ⌘+ and ⌘-).
enum VersionSwitchKey {
    static let previous = KeyboardShortcut("[", modifiers: .option)
    static let next = KeyboardShortcut("]", modifiers: .option)
}

/// VC1c: where a photo's versions are kept, and which photo it is there.
struct VersionPlace: Equatable, Sendable {
    var store: VersionStore
    var photo: LicencePhoto

    func target(_ id: String) -> VersionTarget { VersionTarget(store: store, photo: photo, id: id) }
}

/// VC1c: a photoshoot's versions, looked up per original off the main thread (the strip, the grid, the exports, the
/// editing panel's current version). Nil `store`: versions can't be kept here, and `refusal` says why.
struct VersionLookup: Sendable {
    var store: VersionStore?
    var refusal: String?
    var identify: @Sendable (URL) -> LicencePhoto
    /// VERSIONS-VIEW-MODE: the photoshoot screen's Main / Alt mode, read at each resolve; nil (Artemis, Export, finals)
    /// is the stored current version.
    var viewMode: VersionModeHolder?

    /// For a photoshoot's originals: by each one's hash in originals.json (`index` when already read).
    static func photoshoot(_ shootFolder: URL, workingCopy: URL, index: [String: OriginalEntry]? = nil,
                           viewMode: VersionModeHolder? = nil) -> VersionLookup {
        let identify: @Sendable (URL) -> LicencePhoto = { file in
            LicencePhoto.identify(file, original: file, workingCopy: workingCopy, shootFolder: shootFolder, index: index)
        }
        do {
            return VersionLookup(store: try VersionStore.forPhotoshoot(shootFolder), identify: identify, viewMode: viewMode)
        } catch {
            return VersionLookup(store: nil, refusal: error.localizedDescription, identify: identify, viewMode: viewMode)
        }
    }

    var mode: VersionMode? { viewMode?.mode }

    func place(_ file: URL) -> VersionPlace? { store.map { VersionPlace(store: $0, photo: identify(file)) } }

    /// The photo's version on screen as a target (version 1's too): the stored current one, or the view mode's; nil
    /// where versions can't be kept.
    func current(_ file: URL) -> VersionTarget? {
        guard let place = place(file) else { return nil }
        return place.target(place.store.image(place.photo).effectiveID(mode))
    }

    /// Each file's versions, read once: only those with a version 2+ are listed.
    func images(_ files: [URL]) -> [URL: ImageVersions] {
        guard let store else { return [:] }
        let contents = store.read()
        var out: [URL: ImageVersions] = [:]
        for file in files {
            let image = contents.image(identify(file))
            if image.hasVersions { out[file] = image }
        }
        return out
    }

    /// Each file whose current version is a version 2+, with that version.
    func currentVersions(_ files: [URL]) -> [URL: PhotoVersion] {
        images(files).compactMapValues { $0.versions[$0.currentID] }
    }

    /// The editing panel's, Paste's and Reset's question: the current version, off the caller's actor.
    var resolver: @Sendable (URL) async -> VersionTarget? {
        let lookup = self
        return { file in await Task.detached(priority: .userInitiated) { lookup.current(file) }.value }
    }
}

extension VersionStore.Contents {
    /// The name of a version anywhere in the file (live or deleted), by its id: for a final that records only the id.
    func name(ofVersion id: String) -> String? {
        if id == VersionFile.mainID { return nil }
        for image in images.values {
            if let found = image.versions[id] ?? image.deleted[id] { return found.name }
        }
        return nil
    }
}

@MainActor
@Observable
final class VersionStrip {
    struct Chip: Equatable, Identifiable {
        var id: String
        var name: String
        var isCurrent: Bool
        var canDelete: Bool
    }

    private(set) var original: URL?
    private(set) var place: VersionPlace?
    private(set) var image: ImageVersions?
    /// Why versions can't be made for this photo (the store's refusal), or what the last change refused; one sentence.
    private(set) var problem: String?
    /// The chip being renamed inline.
    var renaming: String?
    /// The strip is hidden until Duplicate Photo asks for it, or (ALT-SWITCH-KEY) a photo with two or more versions comes on
    /// screen; showing or hiding it changes no version.
    var barShown = false
    /// A change is under way: the strip takes no other.
    private(set) var busy = false
    /// VERSIONS-VIEW-MODE: the photoshoot's Main / Alt mode (nil is off), set by the loupe from the photoshoot screen and
    /// changed here by the bar's switch and by a pick the mode would hide; `modeChanged` hands each change back.
    var mode: VersionMode?
    /// The switch is offered (the photoshoot screen holds a mode; not on a temporary copy or offline).
    var modeOffered = false
    @ObservationIgnored var modeChanged: ((VersionMode?) -> Void)?

    /// The untouched RAW's document, for New Version from Original (the linked-in engine in the app).
    @ObservationIgnored var untouched: @Sendable (URL) async throws -> String = { original in
        guard let engine = EmbeddedRenderEngine.shared else { throw RenderEngineError.other(VersionWords.needsEngine) }
        return try await engine.untouchedSettings(of: original)
    }
    /// After any change: the grid's cards follow.
    @ObservationIgnored var changed: (() async -> Void)?

    /// The photo on screen, and where its versions are kept (nil with the sentence why not).
    func show(_ original: URL, place: VersionPlace?, refusal: String? = nil) {
        let arriving = self.original != original
        if arriving { renaming = nil }
        (self.original, self.place) = (original, place)
        problem = place == nil ? refusal : nil
        reload()
        if arriving, image?.hasVersions == true { barShown = true }
    }

    func reload() {
        guard let place else { image = nil; return }
        let contents = place.store.read()
        image = contents.image(place.photo)
        if let refusal = contents.problem { problem = refusal }
    }

    /// Versions can be made and changed here.
    var offered: Bool { place != nil && image != nil }

    /// The version on screen: the stored current one, or the view mode's.
    var currentID: String { image?.effectiveID(mode) ?? VersionFile.mainID }

    var chips: [Chip] {
        guard let image else { return [] }
        let shown = image.effectiveID(mode)
        return image.ids.map { id in
            Chip(id: id, name: image.name(of: id) ?? id, isCurrent: id == shown, canDelete: canDelete(id))
        }
    }

    /// Alt is on and the photo has no alternate, so Main is shown: the bar says so.
    var altFallsBack: Bool { mode == .alt && image?.firstAlternate == nil }

    /// Delete is never offered on version 1 (it is the photo's own sidecar).
    func canDelete(_ id: String) -> Bool { id != VersionFile.mainID && image?.versions[id] != nil }

    /// The deleted versions, newest deletion first, for the Restore list.
    var deleted: [PhotoVersion] {
        (image?.deleted.values.map { $0 } ?? []).sorted { ($0.deletedAt ?? "", $0.id) > ($1.deletedAt ?? "", $1.id) }
    }

    // MARK: Changes

    /// ALT-SWITCH-KEY: the version `by` places from the current one in the strip's order, wrapping as the grid's badge does;
    /// nil with one version.
    func neighbour(_ by: Int) -> String? {
        guard let ids = image?.ids, ids.count > 1, let at = ids.firstIndex(of: currentID) else { return nil }
        return ids[((at + by) % ids.count + ids.count) % ids.count]
    }

    /// The chip clicked: that version becomes the current one, and the panel opens it. A pick the view mode would hide
    /// turns the mode off, so the pick is shown.
    func select(_ id: String, editor: LoupeEditor?) async {
        guard id != currentID else { return }
        await changing(editor, { place in try place.store.setCurrent(place.photo, id) },
                       then: { $0.setMode(VersionMode.after(picking: id, in: $0.mode)) })
    }

    /// VERSIONS-VIEW-MODE: the bar's Main / Alt switch. Nothing is written; when the version on screen changes, the panel
    /// saves and lets go of it, then opens the mode's.
    func flip(to next: VersionMode?, editor: LoupeEditor?) async {
        guard next != mode, !busy else { return }
        guard let image, image.effectiveID(next) != currentID else {
            setMode(next)
            return
        }
        await changing(editor, nil, then: { $0.setMode(next) })
    }

    private func setMode(_ next: VersionMode?) {
        guard next != mode else { return }
        mode = next
        modeChanged?(next)
    }

    /// A new version becomes the stored current one: in Main mode it would be hidden, so the mode goes off.
    private func showNewCurrent() { setMode(VersionMode.after(picking: image?.currentID ?? VersionFile.mainID, in: mode)) }

    /// The Develop menu's New Version and "+": a duplicate of the current version (its edit as a save would write it now, saved first), named
    /// "Version N", which becomes current.
    func newVersion(editor: LoupeEditor?, mainLastPreset: LastPreset? = nil) async {
        guard let original, let place, !busy else { return }
        barShown = true
        let source = currentID
        var edit: VersionEdit?
        do {
            if let editor {
                edit = try await editor.currentEdit(of: original)
            } else if source == VersionFile.mainID {
                throw RenderEngineError.other(VersionWords.needsEngine)
            }
        } catch {
            problem = LoupeEditor.words(error)
            return
        }
        let mainEdit = source == VersionFile.mainID ? edit : nil
        await changing(editor, { _ in try place.store.duplicate(place.photo, of: source, mainEdit: mainEdit, mainLastPreset: mainLastPreset) },
                       then: { $0.showNewCurrent() })
    }

    /// Duplicate Photo on a photo that is not the one on screen: its copy is made, and this strip shows from now on.
    /// False when it was refused (this strip then says why).
    func duplicatePhoto(_ file: URL, place: VersionPlace?, editor: LoupeEditor?, mainLastPreset: LastPreset?) async -> Bool {
        let other = VersionStrip()
        other.changed = changed
        (other.mode, other.modeChanged) = (mode, modeChanged)
        other.show(file, place: place)
        await other.newVersion(editor: editor, mainLastPreset: mainLastPreset)
        mode = other.mode
        barShown = true
        problem = other.problem
        return other.offered && other.problem == nil
    }

    /// The chip menu's Duplicate: that version is selected first, then duplicated as New Version does.
    func duplicate(_ id: String, editor: LoupeEditor?, mainLastPreset: LastPreset? = nil) async {
        if id != currentID { await select(id, editor: editor) }
        guard id == currentID else { return }
        await newVersion(editor: editor, mainLastPreset: mainLastPreset)
    }

    /// A version with no edits (the untouched RAW), which becomes current.
    func newFromOriginal(editor: LoupeEditor?) async {
        guard let original, place != nil, !busy else { return }
        let document: String
        do { document = try await untouched(original) } catch {
            problem = LoupeEditor.words(error)
            return
        }
        await changing(editor, { place in try place.store.newFromOriginal(place.photo, document: document) },
                       then: { $0.showNewCurrent() })
    }

    func rename(_ id: String, to name: String) async {
        renaming = nil
        await changing(nil) { place in try place.store.rename(place.photo, id, to: name) }
    }

    /// Soft delete; the current one going makes version 1 current, so the panel leaves it first.
    func delete(_ id: String, editor: LoupeEditor?) async {
        guard canDelete(id) else { return }
        await changing(id == currentID ? editor : nil) { place in try place.store.delete(place.photo, id) }
    }

    func restore(_ id: String) async {
        await changing(nil) { place in try place.store.restore(place.photo, id) }
    }

    /// One change: with `editor`, the version on screen is saved and let go first (held by a conflict: nothing changes),
    /// and the panel opens the new current version after. No `body` writes nothing (a view mode flip); `then` runs once
    /// the change has gone through, before the panel opens the version now on screen.
    private func changing(_ editor: LoupeEditor?, _ body: (@Sendable (VersionPlace) throws -> Void)?,
                          then: ((VersionStrip) -> Void)? = nil) async {
        guard let original, let place, !busy else { return }
        busy = true
        defer { busy = false }
        if let editor, !(await editor.leaveVersion(of: original)) {
            problem = VersionStripWords.held
            return
        }
        var done = true
        if let body {
            do {
                try await Task.detached(priority: .userInitiated) { try body(place) }.value
                problem = nil
            } catch {
                problem = error.localizedDescription
                done = false
            }
        }
        reload()
        if done { then?(self) }
        if let editor { await editor.followVersion(of: original) }
        await changed?()
    }
}

/// VC1e: the Develop menu's New Version (no key, VC1d) for the photo in the loupe, whether the strip is on screen or not; nil
/// while versions can't be made for it (no panel, no photoshoot, a change under way).
struct NewVersionCommand {
    /// VC1d: no key (the user: he wants none; ⌘+ and ⌘- stay zoom's). The menu item reads it, so a test can hold it.
    static let key: KeyboardShortcut? = nil

    var run: @MainActor () async -> Void

    @MainActor
    static func make(strip: VersionStrip, file: URL, editor: LoupeEditor?, mainLastPreset: LastPreset?) -> NewVersionCommand? {
        guard let editor, strip.original == file, strip.offered, !strip.busy else { return nil }
        return NewVersionCommand { await strip.newVersion(editor: editor, mainLastPreset: mainLastPreset) }
    }
}

struct NewVersionCommandKey: FocusedValueKey { typealias Value = NewVersionCommand }

extension FocusedValues {
    var newVersionCommand: NewVersionCommand? {
        get { self[NewVersionCommandKey.self] }
        set { self[NewVersionCommandKey.self] = newValue }
    }
}
