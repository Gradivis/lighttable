//
//  MobileMirror.swift
//  LightTable
//
//  MOBILE-SHOOTS (Mac half): a one-way, read-only copy of every photoshoot's previews to
//  `<iCloud Drive>/Photography/.MobileMirror/` for LightTable on iPhone to browse. The Mac never reads anything back
//  from it except its own index.json (for the stamps).
//
//  Layout (the iPhone half reads exactly this):
//    index.json                             {"version":1,"generated","personas":[{"id","name"}],
//                                            "photoshoots":[{"id","name","persona","created","kind","cover","originals","finals","stamp"}]}
//    <persona>/<photoshoot>/manifest.json   {"version":1,"id","name","persona","created","cover",
//                                            "originals":[{"name","file","edited"}],"finals":[{"name","file"}]}
//    <persona>/<photoshoot>/originals/…, finals/…   the previews, flat.
//  Paths in a manifest are relative to its photoshoot's folder; index.json's cover is relative to `.MobileMirror/`.
//
//  The previews come from PreviewCache (the 1600 px WebP each grid shows). Gaps are filled the way the grid fills them
//  (PreviewCache.plan, then make: the embedded JPEG first), for files that can be reached; an original whose drive is
//  offline is mirrored from the cache's manifest when it has a preview there, else skipped and counted. An original
//  with a developed preview already in the cache is mirrored from that one (`edited`); none is rendered here.
//
//  Incremental per photoshoot: a stamp over its record, both sides' listings (names, sizes, dates) and the names in
//  its cache folder; an unchanged stamp skips the photoshoot. Files are copied by coordinated replace, JSON is written
//  atomically, a photoshoot's manifest after its files, index.json last. Only `.MobileMirror` itself is ever written
//  or pruned, never through a link, and never the Photography folder above it (a pass without it does nothing). A pass
//  makes at most `makeLimit` previews and stops making them while memory is short; the passes after it go on. A Library
//  with no photoshoots writes nothing; photoshoots it remembers but can't read now keep their mirror as it was.
//

import CryptoKit
import Foundation
import OSLog

enum MobileMirror {
    static let folderName = ".MobileMirror"
    static let indexName = "index.json"
    static let manifestName = "manifest.json"
    static let version = 1
    static let unassigned = "unassigned"
    static let defaultRoot = RecordMirror.defaultICloudDrive.appending(path: "Photography/\(folderName)", directoryHint: .isDirectory)
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.hyperhumans.lighttable", category: "MobileMirror")

    struct Outcome: Equatable, Sendable {
        var exported = 0
        var skipped = 0
        var copied = 0
        var removed = 0
        var removedPhotoshoots = 0
        /// Originals on a drive that is offline, with no preview in the cache to mirror.
        var unreachable = 0
        /// Files iCloud has not downloaded yet, so no preview could be made; their photoshoot is looked at again next time.
        var notDownloaded = 0
        /// Previews were left to make (the pass's limit, or memory short): another pass should follow soon.
        var capped = false
        var refusal: String?

        var line: String {
            if let refusal { return refusal }
            return "\(exported) photoshoots updated, \(skipped) unchanged; \(copied) files copied, \(removed) removed, "
                + "\(removedPhotoshoots) photoshoots removed; \(unreachable) offline, \(notDownloaded) not downloaded"
        }
    }

    private struct Item {
        var name: String
        var file: String
        var source: URL
        var edited: Bool
    }

    // MARK: The whole mirror

    /// How many previews one pass may make; the rest are made by the passes after it (already cached ones are mirrored
    /// without limit).
    static let makeLimit = 300

    /// MM-FLAKE: the system's memory pressure, swapped out by the tests (a warning during the full suite capped their passes).
    nonisolated(unsafe) static var memoryShort: () -> Bool = { MemoryPressure.shared.isShort }

    /// `photoshoots` with their `persona` already resolved (aliases followed). Example personas and their photoshoots
    /// are left out. Ordered as Home orders them. `unreadable`: ids of photoshoots the Library remembers but can't read
    /// now, whose mirror is kept as it is; `holdRemovals`: no photoshoot's mirror is removed (a remembered folder can't
    /// be found at all, so its id is unknown).
    static func export(personas: [Persona], photoshoots: [Photoshoot], sort: PhotoshootSort, pins: [String], to root: URL,
                       unreadable: Set<String> = [], holdRemovals: Bool = false, makeLimit: Int = MobileMirror.makeLimit, now: Date = .now) -> Outcome {
        var outcome = Outcome()
        guard root.lastPathComponent == folderName else {
            outcome.refusal = "The mobile mirror is only ever written to a folder named \(folderName)."
            return outcome
        }
        // The Photography folder is never made here: without it (iCloud Drive not there yet) the pass is skipped quietly.
        let parent = root.deletingLastPathComponent()
        guard let realParent = PreviewCache.real(parent.path) else { return outcome }
        guard realParent == parent.path, !isLink(root) else {
            outcome.refusal = "The mobile mirror's folder is reached through a link, so nothing was written."
            return outcome
        }
        let examples = Set(personas.filter(\.isExample).map(\.id))
        let real = personas.filter { !$0.isExample }
        let shoots = PhotoshootPins.ordered(sort.sorted(photoshoots.filter { !examples.contains($0.record.persona) }, updated: updated), pins: pins)
        // A Library with no photoshoots has not been read yet (or lost its list): it never writes or empties the mirror.
        guard !shoots.isEmpty else { return outcome }
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) {
            do { try fm.createDirectory(at: root, withIntermediateDirectories: false) } catch {
                outcome.refusal = "The mobile mirror's folder couldn't be made: \(error.localizedDescription)"
                return outcome
            }
        }
        let previousList = (JSONFile.read(root.appending(path: indexName))?["photoshoots"] as? [[String: Any]]) ?? []
        let previous = previousList.reduce(into: [String: [String: Any]]()) { map, entry in if let id = entry["id"] as? String { map[id] = entry } }

        var entries: [[String: Any]] = []
        var kept: Set<String> = []
        var budget = makeLimit
        for shoot in shoots {
            let persona = folder(for: shoot.record.persona)
            let id = PreviewCache.key(for: shoot)
            guard !kept.contains("\(persona)/\(id)") else { continue }
            kept.insert("\(persona)/\(id)")
            let dir = root.appending(path: persona, directoryHint: .isDirectory).appending(path: id, directoryHint: .isDirectory)
            // A link anywhere in the photoshoot's mirror is never written through; its last entry stays as it was.
            if linked(dir, below: root) {
                if let old = previous[id] { entries.append(old) }
                outcome.skipped += 1
                log.error("Mobile mirror: photoshoot \(id, privacy: .public) skipped, its mirror folder holds a link")
                continue
            }
            let before = stamp(shoot, persona: persona)
            if let old = previous[id], old["stamp"] as? String == before, old["persona"] as? String == persona,
               fm.fileExists(atPath: dir.appending(path: manifestName).path) {
                entries.append(old)
                outcome.skipped += 1
                continue
            }
            entries.append(exportPhotoshoot(shoot, id: id, persona: persona, into: dir, budget: &budget, outcome: &outcome))
            outcome.exported += 1
        }
        let mirrored = Set(entries.compactMap { $0["id"] as? String })
        for old in previousList {
            guard let id = old["id"] as? String, unreadable.contains(id), !mirrored.contains(id), let persona = old["persona"] as? String else { continue }
            entries.append(old)
            kept.insert("\(persona)/\(id)")
        }
        if !holdRemovals { prune(root, keeping: kept, outcome: &outcome) }
        let known = Set(real.map(\.id))
        var used: [String] = []
        for persona in entries.compactMap({ $0["persona"] as? String }) where !known.contains(persona) && !used.contains(persona) { used.append(persona) }
        let personaList = real.map { ["id": $0.id, "name": $0.name] }
            + used.map { ["id": $0, "name": $0 == unassigned ? "Unassigned" : $0] }
        let index: [String: Any] = [
            "version": version, "generated": now.formatted(.iso8601),
            "personas": personaList, "photoshoots": entries,
        ]
        do { try write(index, to: root.appending(path: indexName)) } catch {
            outcome.refusal = "The mobile mirror's \(indexName) couldn't be written: \(error.localizedDescription)"
        }
        return outcome
    }

    /// When the photoshoot.json last changed, as Home reads it; its created date when that can't be read.
    private static func updated(_ shoot: Photoshoot) -> Date {
        let file = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? shoot.record.created
    }

    /// A persona id is a folder name only when it is one (letters, digits, hyphens); else the photoshoot goes under `unassigned`.
    static func folder(for persona: String) -> String {
        let usable = !persona.isEmpty && persona != "." && persona != ".." && persona.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
        return usable ? persona : unassigned
    }

    // MARK: One photoshoot

    private static func exportPhotoshoot(_ shoot: Photoshoot, id: String, persona: String, into dir: URL, budget: inout Int,
                                         outcome: inout Outcome) -> [String: Any] {
        var incomplete = false
        let originals = items(.originals, of: shoot, budget: &budget, outcome: &outcome, incomplete: &incomplete)
        let finals = items(.finals, of: shoot, budget: &budget, outcome: &outcome, incomplete: &incomplete)
        for (side, list) in [(PhotoshootSide.originals, originals), (.finals, finals)] {
            sync(list, into: dir.appending(path: side.rawValue, directoryHint: .isDirectory), outcome: &outcome)
        }

        let editing = PhotoshootPicks.read(in: shoot.folder).names(.editing)
        let choices = FeaturedImage.candidates(featured: FeaturedImage.parse(shoot.record.featured), finals: finals.map(\.name),
                                               editing: originals.map(\.name).filter(editing.contains), originals: originals.map(\.name))
        let cover = choices.lazy.compactMap { choice -> String? in
            switch choice {
            case let .finals(name): finals.first { $0.name == name }?.file
            case let .originals(name): originals.first { $0.name == name }?.file
            }
        }.first
        let created = shoot.record.created.formatted(.iso8601)
        let manifest: [String: Any] = [
            "version": version, "id": id, "name": shoot.record.name, "persona": persona, "created": created,
            "cover": cover ?? NSNull(),
            "originals": originals.map { ["name": $0.name, "file": $0.file, "edited": $0.edited] as [String: Any] },
            "finals": finals.map { ["name": $0.name, "file": $0.file] },
        ]
        do { try write(manifest, to: dir.appending(path: manifestName)) } catch {
            log.error("Mobile mirror: \(manifestName, privacy: .public) of photoshoot \(id, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
            incomplete = true
        }
        // Stamped after the gaps were filled, so the previews made here count as seen; one left to make (a file still in
        // iCloud, or past this pass's limit) keeps the photoshoot from matching next time.
        let after = stamp(shoot, persona: persona) + (incomplete ? "+incomplete" : "")
        return [
            "id": id, "name": shoot.record.name, "persona": persona, "created": created, "kind": shoot.record.kind.rawValue,
            "cover": cover.map { "\(persona)/\(id)/\($0)" } ?? NSNull(), "originals": originals.count, "finals": finals.count, "stamp": after,
        ]
    }

    /// The side's files in the grid's order, each with the preview to mirror. Previews missing from the cache are made
    /// first, as the grid makes them, and the cache's manifest is brought up to date as the grid does.
    private static func items(_ side: PhotoshootSide, of shoot: Photoshoot, budget: inout Int, outcome: inout Outcome,
                              incomplete: inout Bool) -> [Item] {
        let dir = PreviewCache.folder(for: shoot)
        let sideFolder = PreviewCache.sideFolder(side, in: dir)
        func item(_ key: String, _ file: URL, shown: URL?) -> Item? {
            if side == .originals, let developed = DevelopedOriginals.cached(file, key: key, in: dir) {
                return Item(name: key, file: "\(side.rawValue)/\(flat(developed, in: DevelopedPreviews.folder(in: dir)))", source: developed, edited: true)
            }
            return shown.map { Item(name: key, file: "\(side.rawValue)/\(flat($0, in: sideFolder))", source: $0, edited: false) }
        }
        switch side.listing(of: shoot.record) {
        case let .files(folder, files):
            var plan = PreviewCache.plan(side, files: files, listed: folder, shoot: shoot)
            for work in plan.work {
                // A file still in iCloud (with no old preview to copy) is never read, so it takes nothing from the limit.
                if work.seed == nil, !PreviewCache.isDownloaded(work.source) {
                    outcome.notDownloaded += 1
                    incomplete = true
                    continue
                }
                // A pass makes at most `makeLimit` previews, and none while memory is short; the next pass goes on.
                guard budget > 0, !memoryShort() else {
                    outcome.capped = true
                    incomplete = true
                    break
                }
                budget -= 1
                if let made = PreviewCache.make(work) {
                    plan.shown[work.key] = made
                    plan.entries[work.key]?.preview = Ingest.relative(made, in: sideFolder)
                }
            }
            try? PreviewManifest.record(side, plan.entries, shoot: shoot)
            return files.compactMap { file in
                let key = Originals.key(file, in: folder)
                return item(key, file, shown: plan.shown[key])
            }
        case .unreachable:
            let offline = PreviewCache.offline(side, shoot: shoot)
            let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
            return offline.files.compactMap { file in
                let key = Originals.key(file, in: folder)
                guard let found = item(key, file, shown: offline.previews[key]) else {
                    outcome.unreachable += 1
                    return nil
                }
                return found
            }
        case .notRecorded, .empty:
            return []
        }
    }

    /// The cache's name for a preview, its subfolders folded into the name (`2026-11-15/IMG.CR3-ab12.webp` becomes
    /// `2026-11-15__IMG.CR3-ab12.webp`). It carries the preview's digest, so a changed photo gets a new name.
    private static func flat(_ preview: URL, in base: URL) -> String {
        Ingest.relative(preview, in: base).replacingOccurrences(of: "/", with: "__")
    }

    /// Copies what is missing or of another size, then removes every other file in the side's folder.
    private static func sync(_ items: [Item], into folder: URL, outcome: inout Outcome) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var wanted: Set<String> = []
        for item in items {
            let name = String(item.file.drop { $0 != "/" }.dropFirst())
            wanted.insert(name)
            let target = folder.appending(path: name)
            let size = { (url: URL) in (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
            if let have = size(target), have == size(item.source) { continue }
            guard let data = try? Data(contentsOf: item.source) else { continue }
            if (try? coordinated(target, options: .forReplacing, { try data.write(to: $0, options: .atomic) })) != nil { outcome.copied += 1 }
        }
        let present = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        for file in present where !wanted.contains(file.lastPathComponent) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            if (try? coordinated(file, options: .forDeleting, { try FileManager.default.removeItem(at: $0) })) != nil { outcome.removed += 1 }
        }
    }

    /// Removes each `<persona>/<photoshoot>` folder not kept, then persona folders left empty. Never follows a link,
    /// never leaves the mirror's own folder.
    private static func prune(_ root: URL, keeping kept: Set<String>, outcome: inout Outcome) {
        let fm = FileManager.default
        guard let realRoot = PreviewCache.real(root.path) else { return }
        func folders(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []).filter { child in
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true && !DotNamed.matches(child)
                    && PreviewCache.real(child.path)?.hasPrefix(realRoot + "/") == true
            }
        }
        for persona in folders(root) {
            for shoot in folders(persona) where !kept.contains("\(persona.lastPathComponent)/\(shoot.lastPathComponent)") {
                if (try? coordinated(shoot, options: .forDeleting, { try FileManager.default.removeItem(at: $0) })) != nil { outcome.removedPhotoshoots += 1 }
            }
            if (try? fm.contentsOfDirectory(atPath: persona.path))?.isEmpty == true { try? fm.removeItem(at: persona) }
        }
    }

    static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// Whether the photoshoot's mirror folder, its persona folder or either side's folder is a link, or not inside `root`
    /// by its real path.
    private static func linked(_ dir: URL, below root: URL) -> Bool {
        let checked = [dir.deletingLastPathComponent(), dir] + PhotoshootSide.allCases.map { dir.appending(path: $0.rawValue, directoryHint: .isDirectory) }
        if checked.contains(where: isLink) { return true }
        guard let realRoot = PreviewCache.real(root.path) else { return true }
        return checked.contains { url in PreviewCache.real(url.path).map { !$0.hasPrefix(realRoot + "/") } ?? false }
    }

    // MARK: Stamps and writing

    /// Changes whenever what the photoshoot's mirror would hold could change: its record's shown fields, either side's
    /// files (names, sizes, dates; or that the side can't be reached), the originals selected for editing (the cover)
    /// and every preview name in its cache folder (made, developed, gone).
    static func stamp(_ shoot: Photoshoot, persona: String) -> String {
        var lines = ["v\(version)", shoot.record.name, persona, shoot.record.kind.rawValue, shoot.record.created.formatted(.iso8601),
                     shoot.record.featured ?? "", PhotoshootPicks.read(in: shoot.folder).names(.editing).sorted().joined(separator: "|")]
        for side in PhotoshootSide.allCases {
            switch side.listing(of: shoot.record) {
            case let .files(folder, files):
                lines.append("\(side.rawValue): \(files.count)")
                for file in files {
                    let stamp = PreviewCache.stamp(file)
                    lines.append("\(Originals.key(file, in: folder))\t\(stamp?.size ?? -1)\t\(stamp?.modified ?? 0)")
                }
            case .unreachable: lines.append("\(side.rawValue): unreachable")
            case .notRecorded, .empty: lines.append("\(side.rawValue): none")
            }
        }
        let cache = PreviewCache.folder(for: shoot)
        for sub in [PhotoshootSide.originals.rawValue, PhotoshootSide.finals.rawValue, DevelopedPreviews.folderName] {
            let folder = cache.appending(path: sub, directoryHint: .isDirectory)
            let names = (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String]) ?? []
            lines.append("\(sub): " + names.sorted().joined(separator: "|"))
        }
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ json: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinated(url, options: .forReplacing) { try data.write(to: $0, options: .atomic) }
    }

    private static func coordinated(_ url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
        var error: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &error) { url in
            do { try body(url) } catch { failure = error }
        }
        if let failure = error ?? failure { throw failure }
    }
}

/// When the mirror runs: once a while after launch, about 30 s after a photoshoot's previews were made or its records
/// changed, 60 s after a pass that stopped at its limit of previews to make, and at once from File › Update Mobile
/// Mirror Now. One pass at a time, off the main thread at utility
/// priority; a request during a pass runs one more pass after it. Never in a test, a harness launch or an isolated run.
@MainActor
final class MobileMirrorJob {
    static let shared = MobileMirrorJob()
    static let menuItem = "Update Mobile Mirror Now"
    static let launchDelay: Duration = .seconds(90)
    static let debounce: Duration = .seconds(30)
    /// After a pass that stopped at its limit of previews to make.
    static let followUp: Duration = .seconds(60)

    private weak var library: Library?
    private var scheduled: Task<Void, Never>?
    private var busy = false
    private var again = false

    var isOn: Bool { library != nil }
    /// LT-PHOTOSHOOT-RENAME: a pass is running now, so a rename waits.
    var isBusy: Bool { busy }

    func start(library: Library) {
        guard library !== self.library, !ArtemisBridge.isHarnessLaunch, !IsolatedRun.isActive else { return }
        self.library = library
        schedule(after: Self.launchDelay)
    }

    /// Previews made, or a photoshoot's records changed.
    func changed() {
        guard isOn else { return }
        schedule(after: Self.debounce)
    }

    func updateNow() {
        guard isOn else { return }
        schedule(after: .zero)
    }

    private func schedule(after delay: Duration) {
        if busy { again = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    private func run() async {
        guard let library, !busy else { return }
        guard !library.launching else { return schedule(after: Self.debounce) }
        busy = true
        let registry = library.personas
        let personas = registry.personas
        let shoots = library.photoshoots.map { shoot in
            var resolved = shoot
            resolved.record.persona = registry.resolve(shoot.record.persona)
            return resolved
        }
        let (sort, pins) = (UISettings.shared.photoshootSort, UISettings.shared.pinnedPhotoshoots)
        let unreadable = library.unreadablePhotoshoots
        let outcome = await Task.detached(priority: .utility) {
            MobileMirror.export(personas: personas, photoshoots: shoots, sort: sort, pins: pins, to: MobileMirror.defaultRoot,
                                unreadable: unreadable.ids, holdRemovals: unreadable.unresolved)
        }.value
        MobileMirror.log.info("Mobile mirror: \(outcome.line, privacy: .public)")
        busy = false
        if again || outcome.capped {
            again = false
            // While memory is short the follow-up waits longer, so it doesn't stop again at once.
            let followUp = MemoryPressure.shared.isShort ? Self.debounce * 2 : Self.followUp
            schedule(after: outcome.capped ? followUp : Self.debounce)
        }
    }
}
