//
//  PublicMode.swift
//  LightTable
//
//  PUBLIC-BLUR: Public mode, for showing the screen in public. While it is on, every photo carrying
//  a content flag (any flag at all, including names this version does not know) is drawn blurred past recognising, in
//  this app's display only: nothing is written, exported or published differently. Flags are per image only: the
//  photoshoot's picks.json `content` (a final with none of its own takes its original's, as on the photoshoot's screen:
//  FinalMarks; an original is blurred while a final made from it has a flag of its own, but that final's flag never
//  reaches its other finals) and a gallery's own marks. Unflagged photos stay clear; the exceptions are photos
//  whose flags are unknown and so blurred: a photoshoot's whose picks have not been read yet, a Historical Edits file
//  whose original is not found (or not looked for yet), a final not matched to its original yet, or that can't be
//  told from one a flagged original made, an original while the photoshoot's flagged finals are not matched yet, and any other file in a photoshoot's folder that is in none of the
//  folders its flags are kept for (Stock, say)
//

import CoreGraphics
import Foundation
import Observation

enum PublicMode {
    /// The switch's key in preferences.json's `ui` map (UISettings.publicMode).
    static let preferencesKey = "publicMode"
    static let menuItem = "Public Mode"
    static let badge = "Public Mode"
    static let badgeHelp = "Public Mode is on: photos with a content flag are blurred on this screen only. Click or press ⌥⌘P to turn it off."

    /// Whether a photo is blurred: only while on, and then when it carries any flag or its flags are not known yet.
    static func hides(flags: some Collection<String>, flagsKnown: Bool, on: Bool) -> Bool {
        on && (!flagsKnown || !flags.isEmpty)
    }

    /// Strong enough that nothing in the photo can be made out, at whatever size it is drawn.
    static func blurRadius(for size: CGSize) -> CGFloat { max(12, max(size.width, size.height) * 0.1) }

    /// A saved collage's finals, from the recipe saved beside it (`<name>.collage.json`); nil when there is no recipe to
    /// read (not there, not downloaded, or naming none). Reads the disk: off the main thread.
    static func collageSources(of collage: URL) -> [CollageSource]? {
        let recipe = CollageReopen.recipeURL(of: collage)
        guard !JSONFile.stillDownloading(recipe), let json = JSONFile.read(recipe), let list = json["sources"] as? [Any] else { return nil }
        let sources = list.compactMap { entry -> CollageSource? in
            guard let entry = entry as? [String: Any], let shoot = entry["photoshoot"] as? String, let final = entry["final"] as? String else { return nil }
            return CollageSource(photoshoot: shoot, final: final)
        }
        return sources.isEmpty ? nil : sources
    }

    /// `collageSources` off the main thread, only while Public mode is on.
    static func readCollageSources(of collage: URL) async -> [CollageSource]? {
        guard UISettings.shared.publicMode else { return nil }
        return await Task.detached(priority: .utility) { PublicMode.collageSources(of: collage) }.value
    }

    /// Each Historical Edits file's original, both by their keys (nil: it has none to be found). Reads the disk: off the
    /// main thread.
    static func historicalOriginals(in shootFolder: URL, workingCopy: URL?) -> [String: String?] {
        let items = HistoricalEdits.items(in: shootFolder)
        guard !items.isEmpty else { return [:] }
        let found = workingCopy.map { copy in
            HistoricalEdits.originals(in: shootFolder, workingCopy: copy).mapValues { Originals.key($0, in: copy) }
        } ?? [:]
        return Dictionary(items.map { ($0.key, found[$0.key]) }, uniquingKeysWith: { first, _ in first })
    }

    /// Each final's original as FinalMarks reads through it (`FinalMeta`), and why one without may have one after all.
    /// Reads the disk: off the main thread.
    static func finalsMatch(of record: PhotoshootRecord, shoot: URL) -> PublicModeFlags.Match {
        let originals = record.photoDumpPath.isEmpty ? [] : Originals.list(record.photoDumpPath).files
        let workingCopy = URL(fileURLWithPath: record.photoDumpPath, isDirectory: true)
        let byName = FinalNameMatch(shoot: shoot, workingCopy: record.photoDumpPath)
        let downloading = Set(FinalsVersions.folders(of: record).filter { JSONFile.stillDownloading(FinalsRecord.url(in: shoot, finals: $0)) })
        var match = PublicModeFlags.Match()
        for final in FinalMeta.finals(of: record, shoot: shoot) {
            // One in a subfolder also by its file name alone, as a Historical Edits file is.
            let original = final.original ?? (final.name.contains("/")
                ? byName.original(of: final.url.lastPathComponent, in: final.url.deletingLastPathComponent()) : nil)
            match.originals.updateValue(original, forKey: final.name)
            match.names.insert(final.url.lastPathComponent)
            guard original == nil else { continue }
            let candidates = byName.candidates(of: final.url.lastPathComponent)
            if !candidates.isEmpty { match.candidates[final.name] = candidates }
            if !candidates.isEmpty || downloading.contains(final.folder) { match.doubtful.insert(final.name) }
        }
        match.listed = Set(originals.map { PublicModeFlags.outsideRejected(Originals.key($0, in: workingCopy)) })
        // The originals' names on record too, for while the RAW Workbench is not connected.
        match.names.formUnion(originals.map(\.lastPathComponent))
        match.names.formUnion(OriginalsIndex.read(in: shoot).keys.map { ($0 as NSString).lastPathComponent })
        if !record.finalsPath.isEmpty, case .unreachable = Originals.list(record.finalsPath) { match.incomplete = true }
        return match
    }

    /// The name a preview or a featured snapshot was made from: `<name>-<digest>.<ext>` gives `<name>`.
    static func sourceName(of previewName: String) -> String? {
        previewName.lastIndex(of: "-").map { String(previewName[..<$0]) }
    }
}

/// PUBLIC-BLUR: one photoshoot's content flags (non-empty sets only) and whether its picks are read, as Public mode reads
/// them. Observed on its own, so a flag changed in one photoshoot redraws only that photoshoot's photos, and a change of
/// stars or picks redraws none.
@Observable
final class PublicModeFlags {
    /// Which finals there are, each with its original (nil: none found), and the file names of both sides.
    struct Match: Equatable, Sendable {
        var originals: [String: String?] = [:]
        var names: Set<String> = []
        /// The originals there now.
        var listed: Set<String> = []
        /// Finals whose original can't be told: more than one has its name (`candidates`), or finals.json is still
        /// downloading.
        var doubtful: Set<String> = []
        var candidates: [String: [String]] = [:]
        /// The Finals folder can't be reached, so there may be finals not in `originals`.
        var incomplete = false
    }

    var content: [PhotoshootSide: [String: Set<String>]] = [:] { didSet { readThrough() } }
    var loaded = false
    /// As last read; nil until then. Read only while a photo is flagged, as nothing else needs it.
    var match: Match? { didSet { readThrough() } }
    /// The finals' flags, one with none of its own showing its original's (FinalMarks).
    private(set) var finals: [String: Set<String>] = [:]
    /// The originals a final with a flag of its own was made from (every one it may be, when that can't be told).
    private(set) var flaggedByFinal: Set<String> = []
    /// Matched finals with no original found, that may still be a flagged original's.
    private(set) var unsure: Set<String> = []
    /// `PublicMode.historicalOriginals` as last read; a file not in it has not been looked for yet.
    private(set) var historical: [String: String?] = [:] { didSet { readThrough() } }
    private(set) var historicalRead = false
    private var (historicalStarts, historicalLanded, landing) = (0, 0, false)

    /// Numbers the reads of Historical Edits as they begin.
    func beginHistorical() -> Int {
        historicalStarts += 1
        return historicalStarts
    }

    /// An older read that ends after a newer one is dropped. `matched`: the finals as read in the same job, so a final
    /// moved in or out of Historical Edits is never in neither.
    func land(historical found: [String: String?], read number: Int, matched: Match? = nil) {
        landing = true
        if number > historicalLanded {
            historicalLanded = number
            if !historicalRead { historicalRead = true }
            if historical != found { historical = found }
        }
        if let matched, match != matched { match = matched }
        landing = false
        readThrough()
    }

    /// Whether a photo carries a flag, by its key on a side. REJ-3: a Rejected original keeps the name it had outside the
    /// Rejected folder.
    func flagged(_ key: String, _ side: PhotoshootSide) -> Bool {
        side == .originals ? marked(key) || flaggedByFinal.contains(Self.outsideRejected(key)) : finals[key] != nil
    }

    /// Whether an original has a flag of its own.
    func marked(_ original: String) -> Bool { content[.originals]?[markName(original)] != nil }

    var hasFlaggedOriginals: Bool { content[.originals]?.isEmpty == false }
    var hasFlaggedFinals: Bool { content[.finals]?.isEmpty == false }

    /// A final met before it was matched: not one of those last read.
    func unmatched(_ final: String) -> Bool { match?.originals.index(forKey: final) == nil }

    /// A final that may take an original's flag: not matched yet, or its original can't be told.
    func unknownFinal(_ key: String) -> Bool {
        finals[key] == nil && hasFlaggedOriginals && (unmatched(key) || unsure.contains(key))
    }

    /// Whether any final may be one of those.
    var hasUnknownFinals: Bool { hasFlaggedOriginals && (match.map { $0.incomplete || !unsure.isEmpty } ?? true) }

    /// Which original a flagged final was made from is not known: not matched yet, or it can't be looked for now (the RAW
    /// Workbench or the Finals folder not connected, finals.json still downloading). It may be any of them.
    var originalsUnknown: Bool {
        guard hasFlaggedFinals else { return false }
        guard let match else { return true }
        return content[.finals]?.keys.contains { key in
            let found: String?? = match.originals[key] ?? historical[key]
            // In neither folder: a mark whose final is gone, once both have been read.
            guard let original = found else { return match.incomplete || !historicalRead }
            return original == nil && match.candidates[key] == nil && (match.listed.isEmpty || match.doubtful.contains(key))
        } == true
    }

    /// A file name that may be a flagged original's final.
    func unknownName(_ name: String) -> Bool {
        guard hasFlaggedOriginals else { return false }
        return match?.names.contains(name) != true || unsure.contains { ($0 as NSString).lastPathComponent == name }
    }

    /// REJ-3: an original's path outside the Rejected folder.
    nonisolated static func outsideRejected(_ key: String) -> String {
        guard let slash = key.firstIndex(of: "/"), Rejects.isFolder(String(key[..<slash])) else { return key }
        return String(key[key.index(after: slash)...])
    }

    /// An original's name in picks.json.
    private func markName(_ key: String) -> String {
        content[.originals]?[key] != nil ? key : Self.outsideRejected(key)
    }

    private func readThrough() {
        guard !landing else { return }
        let originalOf = (match?.originals ?? [:]).compactMapValues { $0.map(markName) }
        let read = FinalMarks.content(content[.finals] ?? [:], originals: content[.originals] ?? [:], originalOf: originalOf)
        if finals != read { finals = read }

        var made = Set<String>()
        for key in content[.finals]?.keys.map({ $0 }) ?? [] {
            if let original = match?.originals[key] ?? historical[key] ?? nil { made.insert(Self.outsideRejected(original)) }
            made.formUnion(match?.candidates[key]?.map(Self.outsideRejected) ?? [])
        }
        if flaggedByFinal != made { flaggedByFinal = made }

        // A flagged original that is not there now may be any unmatched final's.
        var unsure = Set<String>()
        if let match, let flagged = content[.originals]?.keys, !flagged.isEmpty {
            let gone = flagged.contains { !match.listed.contains(Self.outsideRejected($0)) }
            for (key, original) in match.originals where original == nil && finals[key] == nil && (gone || match.doubtful.contains(key)) { unsure.insert(key) }
        }
        if self.unsure != unsure { self.unsure = unsure }
    }
}

/// PUBLIC-BLUR: the lookups behind Public mode, never observed: each photoshoot's flags (kept by the Library as its picks
/// change) and the folders a file is looked up in, built again only when the photoshoots or galleries change.
final class PublicModeIndex {
    enum Owner {
        case shoot(Photoshoot)
        case gallery(Gallery)
    }

    struct Folder {
        var prefix: String
        var side: PhotoshootSide
        var shoot: Photoshoot
    }

    private var boxes: [Photoshoot.ID: PublicModeFlags] = [:]
    private var built: (shoots: [[Photoshoot]], galleries: [[Gallery]], temporary: [Photoshoot.ID: URL])?
    /// How many times the folders were worked out (for the tests).
    private(set) var builds = 0
    private(set) var byID: [String: [Photoshoot]] = [:]
    private(set) var folders: [Folder] = []
    private(set) var collages: [(prefix: String, shoot: Photoshoot)] = []
    private(set) var historical: [(prefix: String, shoot: Photoshoot)] = []
    /// Each photoshoot's own folder. Not the examples': one's is the folder all the examples are in.
    private(set) var shootFolders: [String] = []
    /// The reads of Historical Edits under way, so many tiles asking at once share one.
    var historicalReads: [Photoshoot.ID: Task<Void, Never>] = [:]
    /// The finals' matching under way, and the finals already asked about, so a view drawn again asks once.
    var finalsReads: [Photoshoot.ID: Task<Void, Never>] = [:]
    var finalsAsked: [Photoshoot.ID: Set<String>] = [:]
    /// Whether an ask may read the disk now (the tests set their own).
    var readsWhenAsked: () -> Bool = { UISettings.shared.publicMode }
    private(set) var galleries: [(prefix: String, gallery: Gallery)] = []
    /// By the photoshoot's folder name in the preview cache (PreviewCache.key(for:)).
    private(set) var previews: [String: [Photoshoot]] = [:]
    /// By the owner's folder name among the featured snapshots (FeaturedSnapshot.folder(for:)).
    private(set) var snapshots: [String: [Owner]] = [:]
    /// A gallery that is (or is inside) a photoshoot's Finals: that photoshoot, and the gallery's path inside Finals
    /// (nil when it is named by the photoshoot but not found inside its Finals, as through a link).
    private(set) var bridges: [URL: (shoot: Photoshoot, offset: String?)] = [:]
    private var roots: (preview: URL, prefix: String, snapshot: String)?

    func flags(_ id: Photoshoot.ID) -> PublicModeFlags {
        if let box = boxes[id] { return box }
        let box = PublicModeFlags()
        boxes[id] = box
        return box
    }

    /// The Library's call after every change to a photoshoot's picks or read state.
    func update(_ id: Photoshoot.ID, content: [PhotoshootSide: [String: Set<String>]], loaded: Bool) {
        let flagged = content.mapValues { $0.filter { !$0.value.isEmpty } }.filter { !$0.value.isEmpty }
        let box = flags(id)
        if box.content != flagged { box.content = flagged }
        if box.loaded != loaded { box.loaded = loaded }
    }

    /// The preview cache's and the featured snapshots' folders, as path prefixes.
    func rootPrefixes() -> (preview: String, snapshot: String) {
        if let roots, roots.preview == PreviewCache.root { return (roots.prefix, roots.snapshot) }
        let made = (PreviewCache.root, Self.prefix(PreviewCache.root), Self.prefix(FeaturedSnapshot.root))
        roots = made
        return (made.1, made.2)
    }

    /// Works the folders out again only when the lists differ (an unchanged array compares by its storage at once).
    /// `temporary`: the folder of each photoshoot's temporary copy, where one is chosen.
    func refresh(shoots: [[Photoshoot]], galleries: [[Gallery]], temporary: [Photoshoot.ID: URL] = [:]) {
        if let built, built.shoots == shoots, built.galleries == galleries, built.temporary == temporary { return }
        built = (shoots, galleries, temporary)
        builds += 1
        let allShoots = shoots.flatMap { $0 }
        byID = Dictionary(grouping: allShoots) { $0.record.id }
        folders = []
        collages = []
        historical = []
        shootFolders = []
        previews = [:]
        snapshots = [:]
        bridges = [:]
        self.galleries = []
        for shoot in allShoots {
            var sides: [(PhotoshootSide, URL)] = FinalsVersions.folders(of: shoot.record).map { (PhotoshootSide.finals, $0) }
            if !shoot.record.photoDumpPath.isEmpty {
                sides.insert((.originals, URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)), at: 0)
            }
            for (side, folder) in sides {
                for prefix in Self.prefixes(folder) { folders.append(Folder(prefix: prefix, side: side, shoot: shoot)) }
            }
            for prefix in Self.prefixes(Collages.folder(in: shoot.folder)) { collages.append((prefix, shoot)) }
            for prefix in Self.prefixes(HistoricalEdits.folder(in: shoot.folder)) { historical.append((prefix, shoot)) }
            if !shoot.isDemo { shootFolders += Self.prefixes(shoot.folder) }
            if let copy = temporary[shoot.id] {
                shootFolders += Self.prefixes(copy)
                for prefix in Self.prefixes(copy.appending(path: "Originals", directoryHint: .isDirectory)) {
                    folders.append(Folder(prefix: prefix, side: .originals, shoot: shoot))
                }
            }
            if !shoot.isDemo { previews[PreviewCache.key(for: shoot), default: []].append(shoot) }
            snapshots[FeaturedSnapshot.folder(for: shoot.folder).lastPathComponent, default: []].append(.shoot(shoot))
        }
        for gallery in galleries.flatMap({ $0 }) {
            for prefix in Self.prefixes(gallery.folder) { self.galleries.append((prefix, gallery)) }
            snapshots[FeaturedSnapshot.folder(for: gallery.folder).lastPathComponent, default: []].append(.gallery(gallery))
            bridges[gallery.id] = bridge(gallery, among: allShoots)
        }
    }

    private func bridge(_ gallery: Gallery, among shoots: [Photoshoot]) -> (shoot: Photoshoot, offset: String?)? {
        let inside = Self.prefixes(gallery.folder)
        for folder in folders where folder.side == .finals {
            if let path = inside.first(where: { $0.hasPrefix(folder.prefix) }) {
                return (folder.shoot, String(path.dropFirst(folder.prefix.count).dropLast()))
            }
        }
        let own = Library.pathKey(gallery.folder)
        return shoots.first { shoot in shoot.record.galleries.contains { Library.pathKey(shoot.folder.appending(path: $0.folder)) == own } }
            .map { ($0, nil) }
    }

    static func prefix(_ folder: URL) -> String {
        let base = Library.pathKey(folder)
        return base.hasSuffix("/") ? base : base + "/"
    }

    /// The folder's path, and where it really is when that differs (a linked folder); the second only while it is there.
    static func prefixes(_ folder: URL) -> [String] {
        let own = prefix(folder)
        guard let real = realpath(folder.path, nil) else { return [own] }
        defer { free(real) }
        let resolved = prefix(URL(fileURLWithPath: String(cString: real), isDirectory: true))
        return resolved == own ? [own] : [own, resolved]
    }
}

extension Library {
    /// PUBLIC-BLUR: whether the photo at `url` (an original, a final, a cache preview, a featured snapshot, a gallery's
    /// photo or a collage, by its own file) is blurred now. Returns at once while Public mode is off. Read inside a view's
    /// body: only the matched photoshoot's flags, the matched gallery's marks and the lists of photoshoots and galleries
    /// are observed.
    func hidesInPublicMode(_ url: URL, on: Bool = UISettings.shared.publicMode) -> Bool {
        guard on else { return false }
        return publicModeHides(url, shoots: publicModeShoots, galleries: publicModeGalleries)
    }

    /// A photoshoot's photo on its own screen, by its key on a side.
    func hidesInPublicMode(_ key: String, _ side: PhotoshootSide, of shoot: Photoshoot, on: Bool = UISettings.shared.publicMode) -> Bool {
        on && publicModeHides(key, side, in: shoot)
    }

    /// A gallery's photo, by its own marks (not its path, so a linked gallery folder is the same), and by the flags of
    /// the photoshoot whose Finals the gallery is.
    func hidesInPublicMode(_ photo: Photo, in gallery: Gallery, on: Bool = UISettings.shared.publicMode) -> Bool {
        guard on else { return false }
        return publicModeHides(photo, in: gallery, shoots: publicModeShoots, galleries: publicModeGalleries)
    }

    /// A view that still holds the picture of the photo it showed before (`drawn`) while it shows another (`file`, blurred
    /// or not by `hidden`): a picture is blurred by the photo it is of.
    func hidesPicture(of drawn: URL, on file: URL, hidden: Bool, on: Bool = UISettings.shared.publicMode) -> Bool {
        hidden || (drawn != file && hidesInPublicMode(drawn, on: on))
    }

    /// A saved collage: blurred while any of its finals is (`sources`, from its recipe). Without them (no recipe, not
    /// read yet, or a photoshoot no longer listed), while any final of its photoshoot is flagged or its picks are not read.
    func hidesCollageInPublicMode(_ collage: URL, sources: [CollageSource]?, on: Bool = UISettings.shared.publicMode) -> Bool {
        guard on else { return false }
        return publicModeHidesCollage(collage, sources: sources, shoots: publicModeShoots, galleries: publicModeGalleries)
    }

    /// A finished video's poster: a video carries no flags and does not say which photos are in it, so it is blurred by
    /// the rule of a collage without a recipe: while any final of its photoshoot is flagged or its picks are not read.
    func hidesVideosInPublicMode(of shoot: Photoshoot, on: Bool = UISettings.shared.publicMode) -> Bool {
        on && publicModeHidesAnyFinal(of: shoot)
    }

    /// The collage being made: blurred while any final placed in it is (a photoshoot no longer listed counts as flagged).
    func hidesCollageSourcesInPublicMode(_ sources: [CollageSource], on: Bool = UISettings.shared.publicMode) -> Bool {
        guard on, !sources.isEmpty else { return false }
        refreshPublicIndex(shoots: publicModeShoots, galleries: publicModeGalleries)
        return publicModeHides(sources: sources) ?? true
    }

    /// Asks for every photoshoot's picks not read yet, read together and landed in one pass, so a cover or a search hit
    /// whose screen was never opened shows on its own flags rather than as not known; then for the originals of the
    /// finals and of every Historical Edits file, for the same reason.
    func loadPicksForPublicMode(on: Bool = UISettings.shared.publicMode) async {
        await reloadPicks(of: photoshoots.filter { !picksReady($0) })
        await readFinalsForPublicMode(on: on)
        for shoot in photoshoots where !Task.isCancelled { await readHistoricalForPublicMode(of: shoot, on: on) }
    }

    /// Matches every photoshoot's finals to their originals again: when Public mode comes on, and when the app comes to
    /// the front.
    func readFinalsForPublicMode(on: Bool = UISettings.shared.publicMode) async {
        for shoot in photoshoots where on && !Task.isCancelled { await readFinalsForPublicMode(of: shoot, on: on) }
    }

    /// One photoshoot's, also whenever its screen has read its finals again. Nothing is read while none of its photos
    /// is flagged. A read already under way may have begun before the change, so it is waited for and another follows.
    func readFinalsForPublicMode(of shoot: Photoshoot, on: Bool = UISettings.shared.publicMode) async {
        guard on else { return }
        publicIndex.finalsAsked[shoot.id] = nil
        await matchFinals(of: shoot)
    }

    private func matchFinals(of shoot: Photoshoot) async {
        guard !shoot.isDemo else { return }
        let (index, id, folder, record) = (publicIndex, shoot.id, shoot.folder, shoot.record)
        if let running = index.finalsReads[id] { await running.value }
        // Of several that waited, the first starts the next read and the others share it.
        if let running = index.finalsReads[id] { return await running.value }
        let box = index.flags(id)
        guard box.hasFlaggedOriginals || box.hasFlaggedFinals else {
            if box.match != nil { box.match = nil }
            return
        }
        let (workingCopy, number) = (originalsFolder(of: shoot), box.beginHistorical())
        let read = Task {
            let (found, historical) = await Task.detached(priority: .utility) {
                (PublicMode.finalsMatch(of: record, shoot: folder), PublicMode.historicalOriginals(in: folder, workingCopy: workingCopy))
            }.value
            box.land(historical: historical, read: number, matched: found)
            index.finalsReads[id] = nil
        }
        index.finalsReads[id] = read
        await read.value
    }

    /// A final met on screen before it was matched (just exported, or its photoshoot's first original just flagged):
    /// matched once, off the main thread, and drawn again when that lands.
    private func askForFinal(_ name: String, of shoot: Photoshoot) {
        let index = publicIndex
        guard index.readsWhenAsked(), index.finalsAsked[shoot.id, default: []].insert(name).inserted else { return }
        Task { if index.readsWhenAsked() { await matchFinals(of: shoot) } }
    }

    /// A Historical Edits tile's ask: reads its photoshoot's folder when the file has not been looked for (moved there
    /// since the last read). Twice at most: a read already under way may have listed the folder before the file was in it.
    func readHistoricalForPublicMode(holding url: URL, on: Bool = UISettings.shared.publicMode) async {
        guard on, let shoot = photoshoot(holdingHistorical: url) else { return }
        let key = Originals.key(url, in: HistoricalEdits.folder(in: shoot.folder)), box = publicIndex.flags(shoot.id)
        for _ in 0..<2 where !box.historical.keys.contains(key) { await readHistoricalForPublicMode(of: shoot, on: on) }
    }

    /// Finds the originals of a photoshoot's Historical Edits off the main thread, only while Public mode is on.
    func readHistoricalForPublicMode(of shoot: Photoshoot, on: Bool = UISettings.shared.publicMode) async {
        guard on, !shoot.isDemo else { return }
        if let running = publicIndex.historicalReads[shoot.id] { return await running.value }
        let (index, id, folder, workingCopy) = (publicIndex, shoot.id, shoot.folder, originalsFolder(of: shoot))
        let box = index.flags(id), number = box.beginHistorical()
        let read = Task {
            let found = await Task.detached(priority: .utility) { PublicMode.historicalOriginals(in: folder, workingCopy: workingCopy) }.value
            box.land(historical: found, read: number)
            index.historicalReads[id] = nil
        }
        index.historicalReads[id] = read
        await read.value
    }

    // MARK: The lookups (the tests pass the lists themselves)

    func publicModeHides(_ url: URL, shoots: [[Photoshoot]], galleries: [[Gallery]]) -> Bool {
        let index = publicIndex
        refreshPublicIndex(shoots: shoots, galleries: galleries)
        let path = Self.pathKey(url)
        let roots = index.rootPrefixes()
        if path.hasPrefix(roots.preview) {
            // `<photoshoot>/<side>/<key>-<digest>.<ext>`
            let parts = path.dropFirst(roots.preview.count).split(separator: "/", maxSplits: 2).map(String.init)
            guard parts.count == 3, let side = PhotoshootSide(rawValue: parts[1]), let key = PublicMode.sourceName(of: parts[2]) else { return false }
            return (index.previews[parts[0]] ?? []).contains { publicModeHides(key, side, in: $0) }
        }
        if path.hasPrefix(roots.snapshot) {
            // `<owner's folder hash>/<name>-<digest>.<ext>`
            let parts = path.dropFirst(roots.snapshot.count).split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return false }
            let name = PublicMode.sourceName(of: parts[1])
            return (index.snapshots[parts[0]] ?? []).contains { owner in
                switch owner {
                case let .shoot(shoot): publicModeHidesFeatured(named: name, of: shoot)
                case let .gallery(gallery): publicModeHidesCover(named: name, of: gallery)
                }
            }
        }
        // Before the finals folders: a photoshoot's finals folder can be recorded as the photoshoot folder itself.
        if let entry = index.historical.first(where: { path.hasPrefix($0.prefix) }) {
            return publicModeHides(historical: String(path.dropFirst(entry.prefix.count)), in: entry.shoot)
        }
        let holding = index.folders.filter { path.hasPrefix($0.prefix) }
        let original = holding.contains { $0.side == .originals }
        for folder in holding {
            let key = String(path.dropFirst(folder.prefix.count))
            // An original inside a finals folder recorded as the photoshoot's own is not a final waiting to be matched.
            if original, folder.side == .finals, !publicIndex.flags(folder.shoot.id).flagged(key, .finals) { continue }
            if publicModeHides(key, folder.side, in: folder.shoot) { return true }
        }
        var known = !holding.isEmpty
        if let collage = index.collages.first(where: { path.hasPrefix($0.prefix) }) {
            return publicModeHidesAnyFinal(of: collage.shoot)
        }
        for entry in index.galleries where path.hasPrefix(entry.prefix) {
            known = true
            if publicModeHides(photo: String(path.dropFirst(entry.prefix.count)), in: entry.gallery) { return true }
        }
        // Anywhere else in a photoshoot's folder (Stock, say) no flags are kept: unknown.
        return !known && index.shootFolders.contains { path.hasPrefix($0) }
    }

    func publicModeHides(_ photo: Photo, in gallery: Gallery, shoots: [[Photoshoot]], galleries: [[Gallery]]) -> Bool {
        refreshPublicIndex(shoots: shoots, galleries: galleries)
        return publicModeHides(photo: photo.id, in: gallery)
    }

    func publicModeHidesCollage(_ collage: URL, sources: [CollageSource]?, shoots: [[Photoshoot]], galleries: [[Gallery]]) -> Bool {
        refreshPublicIndex(shoots: shoots, galleries: galleries)
        if let sources, let answer = publicModeHides(sources: sources) { return answer }
        let path = Self.pathKey(collage)
        guard let owner = publicIndex.collages.first(where: { path.hasPrefix($0.prefix) }) else { return false }
        return publicModeHidesAnyFinal(of: owner.shoot)
    }

    private var publicModeShoots: [[Photoshoot]] { [photoshoots, showDemo ? demoPhotoshoots : []] }
    private var publicModeGalleries: [[Gallery]] { [galleries, showDemo ? demos : []] }

    private func refreshPublicIndex(shoots: [[Photoshoot]], galleries: [[Gallery]]) {
        var temporary: [Photoshoot.ID: URL] = [:]
        if !temporaryWorkingFolders.all.isEmpty {
            for shoot in shoots.joined() where !shoot.isDemo { temporary[shoot.id] = temporaryShootFolder(for: shoot) }
        }
        publicIndex.refresh(shoots: shoots, galleries: galleries, temporary: temporary)
    }

    /// One photo of a photoshoot, by its key on a side: flagged (a final by its original too), or its flags not known yet.
    private func publicModeHides(_ key: String, _ side: PhotoshootSide, in shoot: Photoshoot) -> Bool {
        let box = publicIndex.flags(shoot.id)
        if !(shoot.isDemo || box.loaded) || box.flagged(key, side) { return true }
        guard !shoot.isDemo else { return false }
        if side == .finals {
            guard box.unknownFinal(key) else { return false }
            if box.unmatched(key) { askForFinal(key, of: shoot) }
        } else {
            guard box.originalsUnknown else { return false }
            if box.match == nil { askForFinal("", of: shoot) }
        }
        return true
    }

    /// A Historical Edits file, by its path in that folder, which is the one it had in Finals: flagged there (its marks
    /// stay when it is moved), or its original flagged (itself, not by another final), or no original known.
    private func publicModeHides(historical key: String, in shoot: Photoshoot) -> Bool {
        let box = publicIndex.flags(shoot.id)
        if !(shoot.isDemo || box.loaded) || box.content[.finals]?[key] != nil { return true }
        guard let original = box.historical[key] ?? nil else { return true }
        return box.marked(original)
    }

    private func publicModeHidesAnyFinal(of shoot: Photoshoot) -> Bool {
        let box = publicIndex.flags(shoot.id)
        if !(shoot.isDemo || box.loaded) || !box.finals.isEmpty { return true }
        guard !shoot.isDemo, box.hasUnknownFinals else { return false }
        if box.match == nil { askForFinal("", of: shoot) }
        return true
    }

    /// Nil when a source's photoshoot is not listed, so its flags can't be known.
    private func publicModeHides(sources: [CollageSource]) -> Bool? {
        var hides = false
        for source in sources {
            guard let shoots = publicIndex.byID[source.photoshoot], !shoots.isEmpty else { return nil }
            if shoots.contains(where: { publicModeHides(source.final, .finals, in: $0) }) { hides = true }
        }
        return hides
    }

    private func publicModeHides(photo id: String, in gallery: Gallery) -> Bool {
        if !gallery.mark(id).contentFlags.isEmpty { return true }
        guard let bridge = publicIndex.bridges[gallery.id] else { return false }
        let key = bridge.offset.map { $0.isEmpty ? id : $0 + "/" + id } ?? id
        // Named by the photoshoot but not found in its Finals: a photo that is none of them has only the gallery's marks.
        if bridge.offset == nil {
            let box = publicIndex.flags(bridge.shoot.id)
            if box.loaded, box.match != nil, !box.hasUnknownFinals, box.unmatched(key), !box.flagged(key, .finals) { return false }
        }
        return publicModeHides(key, .finals, in: bridge.shoot)
    }

    /// A photoshoot's featured snapshot (FX1), kept under the preview's file name only: blurred while its featured
    /// choice, or any flagged photo of that name, is flagged, or its flags are not read. No name: while any photo is.
    private func publicModeHidesFeatured(named name: String?, of shoot: Photoshoot) -> Bool {
        let box = publicIndex.flags(shoot.id)
        guard shoot.isDemo || box.loaded else { return true }
        switch FeaturedImage.parse(shoot.record.featured) {
        case let .finals(key)?: if publicModeHides(key, .finals, in: shoot) { return true }
        case let .originals(key)?: if publicModeHides(key, .originals, in: shoot) { return true }
        case nil: break
        }
        guard let name else { return !box.flaggedByFinal.isEmpty || box.content[.originals]?.isEmpty == false || !box.finals.isEmpty }
        let named = { (key: String) in (key as NSString).lastPathComponent == name }
        if box.content[.originals]?.keys.contains(where: named) == true || box.finals.keys.contains(where: named) || box.flaggedByFinal.contains(where: named) { return true }
        // It may be an original's as well as a final's.
        if !shoot.isDemo, box.originalsUnknown {
            if box.match == nil { askForFinal("", of: shoot) }
            return true
        }
        return publicModeUnknown(named: name, of: shoot)
    }

    /// A file name that is none of the photoshoot's files as last matched, or a final's whose original can't be told, so it
    /// may be a final made from a flagged original.
    private func publicModeUnknown(named name: String, of shoot: Photoshoot) -> Bool {
        let box = publicIndex.flags(shoot.id)
        guard !shoot.isDemo, box.unknownName(name) else { return false }
        if box.match?.names.contains(name) != true { askForFinal(name, of: shoot) }
        return true
    }

    /// A gallery's cover snapshot (FX1), kept under the cover's file name: blurred while a photo of that name is flagged
    /// in the gallery's marks or its photoshoot's Finals (or those flags are not read). No name: while any photo is.
    private func publicModeHidesCover(named name: String?, of gallery: Gallery) -> Bool {
        let named = { (key: String) in name.map { ($0 == (key as NSString).lastPathComponent) } ?? true }
        if gallery.marks.contains(where: { named($0.key) && !$0.value.contentFlags.isEmpty }) { return true }
        guard let bridge = publicIndex.bridges[gallery.id] else { return false }
        let box = publicIndex.flags(bridge.shoot.id)
        if !(bridge.shoot.isDemo || box.loaded) || box.finals.keys.contains(where: named) { return true }
        // As for its photos: one not found in Finals has only the gallery's marks once the finals are matched.
        guard let name else { return publicModeHidesAnyFinal(of: bridge.shoot) }
        if bridge.offset == nil, box.match != nil, !box.hasUnknownFinals { return false }
        return publicModeUnknown(named: name, of: bridge.shoot)
    }
}
