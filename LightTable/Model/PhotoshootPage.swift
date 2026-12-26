//
//  PhotoshootPage.swift
//  LightTable
//
//  Alpha 48: what the reworked photoshoot screens say and do, kept here so the tests can
//  hold them: the words the user chose, a photoshoot's featured image, the New Photoshoot sheet's two ways in, Delete on
//  the checked originals, and the photoshoot's settings panel.
//

import CryptoKit
import Foundation

/// The words of the alpha 48 controls, exactly as the user chose them.
enum PhotoshootWords {
    static let typeLabel = "Type"
    static let namePlaceholder = "Give this photoshoot a name\u{2026}"
    /// His word for the Galleries page's button; the vocabulary guard allows it as this exact label only.
    static let importGallery = "Import Gallery"
    /// FBB1: the photoshoot header's link to its gallery (not the name again).
    static let openLinkedGallery = "Open Linked Gallery"
    /// FBB1: the Galleries page's quiet menu holding Import Gallery.
    static let galleryActions = "More"
    static let delete = "Delete"
    static let useAsFeatured = "Use as Featured Image"
    /// Alpha 53: the Settings tab's picker, as a gallery's "Choose cover…", in the photoshoot's own word.
    static let chooseFeatured = "Choose Featured Image\u{2026}"
    /// Alpha 53: the picks count's slot while picks.json is still being read; the tiles show no marks meanwhile.
    static let readingPicks = "Reading picks\u{2026}"
    /// Review fix 2.3: the count's slot when picks.json is there but can't be read.
    static let picksUnreadable = "Picks can't be read"
    /// Alpha 55: the count's slot while picks.json is still downloading from iCloud.
    static let picksDownloading = "Downloading picks from iCloud\u{2026}"
    /// Alpha 55: Home's line for a photoshoot whose photoshoot.json is still downloading.
    static let photoshootDownloading = "Downloading from iCloud\u{2026}"
    /// Alpha 53: Home's line while the remembered photoshoots are still being read at launch.
    static let readingPhotoshoots = "Reading your photoshoots\u{2026}"
    static let defaultFeatured = "Use the Default Featured Image"
}

/// Alpha 48 (moved here from PhotoshootView for RESUME1, so the model can name it): a photoshoot's two tabs, drawn as a gallery's are (PillTabs).
enum PhotoshootTab: String, CaseIterable, Hashable {
    case photos = "Photos", settings = "Settings"

    /// 207-B: the Photos tab is the storage stack icon of his mock-up (`server.rack`, the nearest SF Symbol: a
    /// rounded box of three drive rows), no longer the highlighted images icon.
    var symbol: String { self == .photos ? "server.rack" : GalleryTab.settings.symbol }
}

/// The New Photoshoot sheet's two ways in: new folders, or a photoshoot that already exists on disk (alpha 40's Add an
/// existing photoshoot, with its rules unchanged).
enum NewPhotoshootMode: String, CaseIterable, Hashable {
    case newFolders, existingFolder

    var label: String {
        switch self {
        case .newFolders: "New folders"
        case .existingFolder: "Use an existing folder"
        }
    }
}

/// A photoshoot's featured image: the picture on its card, always one of its own previews. By default the first final,
/// else the first original selected for editing, else the first original; the user's own choice (`featured` in
/// photoshoot.json) comes before them. A candidate with no preview on disk yet is passed over, so a card never decodes
/// a full-size file; with none, the card shows a placeholder.
enum FeaturedImage {
    enum Choice: Equatable, Hashable {
        /// A path inside the photoshoot's Finals folder.
        case finals(String)
        /// A path inside its Originals folder (the working copy), as picks.json keys it.
        case originals(String)
    }

    static let key = "featured"

    /// Alpha 53: one image the featured image can be chosen from, with the preview the card would show.
    struct Option: Identifiable, Equatable {
        let choice: Choice
        let side: PhotoshootSide
        let name: String
        let preview: URL
        /// The one the card shows now: the recorded choice, else the default.
        let isCurrent: Bool
        var id: String { FeaturedImage.stored(choice) }
    }

    /// Every image with a preview, as the picker lists them: finals, then originals selected for editing, then the
    /// other originals. From the preview cache, and from its manifest while a folder is offline. Reads folder listings,
    /// picks.json and the previews' names only; for any thread.
    static func options(of shoot: Photoshoot) -> [Option] {
        let (originals, finals) = (sides(of: shoot, .originals), sides(of: shoot, .finals))
        let editing = shoot.isDemo ? [] : PhotoshootPicks.read(in: shoot.folder).names(.editing)
        let ordered = finals.keys.map(Choice.finals) + originals.keys.filter(editing.contains).map(Choice.originals)
            + originals.keys.filter { !editing.contains($0) }.map(Choice.originals)
        let options = ordered.compactMap { choice -> (Choice, PhotoshootSide, URL)? in
            switch choice {
            case let .finals(path): finals.find(path).map { (choice, .finals, $0) }
            case let .originals(path): originals.find(path).map { (choice, .originals, $0) }
            }
        }
        let current = parse(shoot.record.featured).flatMap { chosen in options.contains { $0.0 == chosen } ? chosen : nil } ?? options.first?.0
        return options.map { Option(choice: $0.0, side: $0.1, name: URL(fileURLWithPath: path(of: $0.0)).lastPathComponent, preview: $0.2,
                                    isCurrent: $0.0 == current) }
    }

    private static func path(of choice: Choice) -> String {
        switch choice {
        case let .finals(path), let .originals(path): path
        }
    }

    /// A side's files by key, and how to find each one's preview: the cache, or the manifest while the folder is offline.
    private static func sides(of shoot: Photoshoot, _ side: PhotoshootSide) -> (keys: [String], find: (String) -> URL?, folder: URL?) {
        let index = shoot.isDemo ? [:] : OriginalsIndex.read(in: shoot.folder)
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        let listing = side.listing(of: shoot.record)
        if case .unreachable = listing, !shoot.isDemo {
            let offline = PreviewCache.offline(side, shoot: shoot)
            return (offline.files.map { Originals.key($0, in: folder) }, { offline.previews[$0] }, nil)
        }
        // The examples' files are small placeholders made for them, shown as they are, as on their screen.
        return (listing.files.map { Originals.key($0, in: folder) },
                { shoot.isDemo ? folder.appending(path: $0) : PreviewCache.cached(side, $0, file: folder.appending(path: $0), shoot: shoot, index: index) },
                folder)
    }

    /// As photoshoot.json keeps it: the folder's name, then the path inside it (`Originals/2026-11-14/IMG_0001.JPG`).
    static func stored(_ choice: Choice) -> String {
        switch choice {
        case let .finals(path): "Finals/" + path
        case let .originals(path): "Originals/" + path
        }
    }

    static func parse(_ stored: String?) -> Choice? {
        guard let stored else { return nil }
        for (prefix, make) in [("Finals/", Choice.finals), ("Originals/", Choice.originals)] where stored.hasPrefix(prefix) {
            let path = String(stored.dropFirst(prefix.count))
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
            return make(path)
        }
        return nil
    }

    /// In order of preference, without repeats.
    static func candidates(featured: Choice?, finals: [String], editing: [String], originals: [String]) -> [Choice] {
        var out: [Choice] = []
        for choice in [featured, finals.first.map(Choice.finals), editing.first.map(Choice.originals), originals.first.map(Choice.originals)] {
            if let choice, !out.contains(choice) { out.append(choice) }
        }
        return out
    }

    /// The preview the card shows, or nil for the placeholder. Reads folder listings and the previews' names only; alpha
    /// 49: from the preview cache (or an old downloaded preview), and from the cache's manifest while a folder is offline.
    static func preview(of shoot: Photoshoot) -> URL? {
        let originals = sides(of: shoot, .originals), finals = sides(of: shoot, .finals)
        let editing = shoot.isDemo ? [] : PhotoshootPicks.read(in: shoot.folder).names(.editing)
        let choices = candidates(featured: parse(shoot.record.featured), finals: finals.keys, editing: originals.keys.filter(editing.contains),
                                 originals: originals.keys)
        for choice in choices {
            switch choice {
            case let .finals(path):
                guard finals.keys.contains(path) else { continue }
                if let preview = finals.find(path) { return preview }
            case let .originals(path):
                guard originals.keys.contains(path) else { continue }
                if let preview = originals.find(path) { return preview }
            }
        }
        return nil
    }

    /// FX1: what Home's card shows: the preview, kept in the featured snapshot as it goes, else the snapshot (the drive
    /// unplugged, or no preview in the cache now).
    static func card(of shoot: Photoshoot) -> URL? {
        guard !shoot.isDemo else { return preview(of: shoot) }
        guard let preview = preview(of: shoot) else { return FeaturedSnapshot.pinned(for: shoot.folder) }
        FeaturedSnapshot.pin(preview.lastPathComponent, for: shoot.folder) { try? Data(contentsOf: preview) }
        return preview
    }

    /// FX1: makes the preview of the card's first choice when it has none and its folder is online (the preview job's
    /// own way: never an iCloud placeholder). True when one was made.
    static func makeMissing(of shoot: Photoshoot) -> Bool {
        guard !shoot.isDemo else { return false }
        let originals = sides(of: shoot, .originals), finals = sides(of: shoot, .finals)
        let editing = PhotoshootPicks.read(in: shoot.folder).names(.editing)
        let first = candidates(featured: parse(shoot.record.featured), finals: finals.keys, editing: originals.keys.filter(editing.contains),
                               originals: originals.keys).first
        let side: PhotoshootSide, path: String
        switch first {
        case let .finals(p): (side, path) = (.finals, p)
        case let .originals(p): (side, path) = (.originals, p)
        case nil: return false
        }
        let found = side == .finals ? finals : originals
        guard let folder = found.folder, found.keys.contains(path), found.find(path) == nil else { return false }
        return PreviewCache.make(side, key: path, source: folder.appending(path: path), shoot: shoot) != nil
    }

    /// Records (or, with nil, removes) the choice in the photoshoot's photoshoot.json, keeping every other key. Nil when
    /// done, else one sentence and nothing written.
    static func set(_ choice: Choice?, in folder: URL) -> String? {
        do {
            try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: folder), version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out[key] = choice.map(stored)
                return out
            }
            return nil
        } catch {
            return "The featured image couldn't be recorded: \(error.localizedDescription)"
        }
    }
}

/// FX1: each photoshoot's featured image and each gallery's cover, kept on this Mac apart from the
/// preview cache, at `LightTable/Featured/<16 hex of the folder's path>/<name>`, so Home's cards show them with the drive
/// unplugged, whatever the engine version and after Clear previews. One file per folder: a new name is a new version,
/// and the one before it goes once the new one is in place.
enum FeaturedSnapshot {
    static var root: URL { PreviewCache.root.deletingLastPathComponent().appending(path: "Featured", directoryHint: .isDirectory) }

    static func folder(for owner: URL) -> URL {
        // `standardized`, not `standardizedFileURL`: that drops /private only while the folder exists, so an unplugged
        // folder would hash to another name.
        let digest = SHA256.hash(data: Data(owner.standardized.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: digest, directoryHint: .isDirectory)
    }

    static func pinned(for owner: URL) -> URL? {
        let folder = folder(for: owner)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().first.map { folder.appending(path: $0) }
    }

    /// Keeps `data()` as the owner's image under `name`, unless it already is; nil when there was nothing to keep.
    @discardableResult
    static func pin(_ name: String, for owner: URL, data: () -> Data?) -> URL? {
        let fm = FileManager.default
        let folder = folder(for: owner), target = folder.appending(path: name)
        if fm.fileExists(atPath: target.path) { return target }
        guard !name.hasPrefix("."), !name.contains("/"), let data = data(), !data.isEmpty else { return nil }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appending(path: ".\(name).partial")
        do {
            try data.write(to: partial)
            try fm.moveItem(at: partial, to: target)
        } catch {
            try? fm.removeItem(at: partial)
            return nil
        }
        for old in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where old != name && !old.hasPrefix(".") {
            try? fm.removeItem(at: folder.appending(path: old))
        }
        return target
    }

    /// A gallery's card: its cover while the file can be read (kept here as a preview as it goes), else the snapshot.
    static func cover(_ cover: URL?, of gallery: URL) -> URL? {
        // A fresh URL: the gallery's own may still hold resource values read before its folder went away.
        let fresh = cover.map { URL(fileURLWithPath: $0.path) }
        guard let cover, let fresh, let stamp = PreviewCache.stamp(fresh), PreviewCache.isDownloaded(fresh) else { return pinned(for: gallery) }
        pin(PreviewCache.name(cover.lastPathComponent, stamp: stamp), for: gallery) { Previews.image(cover).flatMap(Previews.webp) }
        return cover
    }
}

/// Delete in a photoshoot's action bar: the checked originals to the Trash, after one confirmation, under exactly Batch
/// delete's rules (working copy only; never a link, a card, a removable volume or a backup destination).
enum CheckedDelete {
    struct Question: Equatable {
        var title: String
        var message: String
        var button: String
        /// B5: false when every checked original is refused or gone, so the alert offers only Cancel.
        var canMove = true
    }

    static func available(side: PhotoshootSide, checked: Int, isExample: Bool) -> Bool {
        side == .originals && checked > 0 && !isExample
    }

    static func plan(_ keys: Set<String>, in shoot: Photoshoot, picks: Set<String>, protected: [URL]) -> BatchDelete.Group? {
        guard !keys.isEmpty else { return nil }
        return BatchDelete.plan([shoot], flags: { _ in keys }, picks: { _ in picks }, protected: protected).first
    }

    /// `hidden`: how many of the checked originals the current filter hides (review fix, alpha 48b).
    static func question(_ group: BatchDelete.Group, hidden: Int = 0) -> Question {
        let movable = group.items.filter { $0.refusal == nil }
        let refused = group.items.filter { $0.refusal != nil }
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        var parts = ["Only the RAW Workbench's files, with their sidecars, go to the Trash; nothing on a card or in a backup is touched."]
        let picked = movable.filter { $0.warnings.contains { $0.hasPrefix("Also selected for editing") } }.count
        let withFinal = movable.filter { $0.warnings.contains { $0.hasPrefix("Finals has") } }.count
        if picked > 0 { parts.append("\(picked) \(picked == 1 ? "is" : "are") selected for editing.") }
        if withFinal > 0 { parts.append("\(count(withFinal, "has", "have")) a final in Finals.") }
        if !refused.isEmpty {
            parts.append("\(refused.count) won't be moved: " + refused.map { "\(($0.key as NSString).lastPathComponent) (\($0.refusal!))" }.joined(separator: ", ") + ".")
        }
        if !group.missing.isEmpty { parts.append("\(group.missing.count) not in the RAW Workbench now.") }
        if hidden > 0 { parts.append("\(hidden) of these \(hidden == 1 ? "is" : "are") hidden by the filter.") }
        guard !movable.isEmpty else {
            return Question(title: DeleteWords.nothingMovable, message: parts.joined(separator: " "), button: "Move to the Trash", canMove: false)
        }
        return Question(title: "Move \(count(movable.count, "original", "originals")) to the Trash?",
                        message: parts.joined(separator: " "), button: "Move to the Trash")
    }
}

/// B5: PLACEHOLDER wording until the user supplies it.
enum DeleteWords {
    static let moved = "Moved to the Trash"
    static let nothingMoved = "Nothing was moved to the Trash"
    static let nothingMovable = "None of these can be moved to the Trash"

    /// Every fixed line above, for the vocabulary check.
    static var all: [String] { [moved, nothingMoved, nothingMovable] }
}

/// A photoshoot's settings panel (alpha 48, in place of alpha 45's Photoshoot Settings menu): its cards, the actions it
/// offers, and what it shows read only.
enum PhotoshootSettingsContent {
    struct Counts: Equatable {
        var originals: Int
        var editing: Int
        var flagged: Int
        var finals: Int
    }

    /// Alpha 51: Backup added after Folders.
    static let cards = ["About this photoshoot", "Folders", "Backup", "Lightroom catalog", "Finals", "Galleries"]
    static let linkCatalog = "Link a Lightroom catalog\u{2026}"
    static let unlinkCatalog = "Unlink the Lightroom catalog"
    static let adoptFinals = "Adopt existing finals\u{2026}"
    static let actions = [linkCatalog, unlinkCatalog, adoptFinals, PhotoshootWords.chooseFeatured, PhotoshootWords.defaultFeatured,
                          RelinkWords.button, RelinkWords.undo, BackupWords.backUpNow, LightroomCatalogue.makeButton, CleanupWords.menuItem]
    /// Alpha 51: the record's `photoDumpPath`, named for what it now is (a working copy, or a relinked folder).
    static let originalsLocation = "Originals location"

    static func info(_ shoot: Photoshoot, summary: PhotoshootSummary, counts: Counts?) -> [(label: String, value: String)] {
        func path(_ value: String) -> String { value.isEmpty ? "None" : PhotoshootPlan.shown(URL(fileURLWithPath: value)) }
        func n(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        let tally = counts.map {
            [n($0.originals, "original", "originals"), "\($0.editing) selected for editing", "\($0.flagged) rejected",
             n($0.finals, "final", "finals")].joined(separator: " · ")
        } ?? "Counting\u{2026}"
        return [("Name", summary.name), ("Persona", summary.persona), ("Type", summary.kind), ("Client", summary.client ?? "No client"),
                ("Photoshoot folder", PhotoshootPlan.shown(shoot.folder)), (originalsLocation, path(shoot.record.photoDumpPath) + (shoot.record.originalsRelinked ? " (relinked, read only)" : "")),
                ("Finals", path(shoot.record.finalsPath)), ("Counts", tally)]
    }
}
