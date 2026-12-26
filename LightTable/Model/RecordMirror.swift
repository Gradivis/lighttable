//
//  RecordMirror.swift
//  LightTable
//
//  ST1c (plan section 3): a one-way copy of the RecordStore into iCloud Drive. Each record goes back into its folder
//  under the name it always had (Q1), and licences, editions (EDN1a), personas, places and the archive go to `<iCloud>/Settings/`. A
//  write to the store (`JSONFile.write`) queues its file; a serial job, 2 s later, copies each queued file by coordinated
//  replace (temporary file and rename, never delete then create), then writes mirror-state.json, then index.json last.
//  At launch and every 10 minutes the store is compared with mirror-state.json and anything that differs is queued.
//
//  The mirror never reads a copy to decide anything: it compares the store with mirror-state only, and a copy's size
//  and time (never its bytes, never a dataless one opened) tell it the copy was changed by someone else. Such a copy is
//  kept once as `<name>.icloud-edit-<date>.bak` beside it before it is replaced (Q4). It deletes only copies listed in
//  mirror-state, and only for a photoshoot forgotten in LightTable (Q5); a missing file or folder never deletes anything.
//
//  ST1d: the presets too. Each `.lcpreset` in this Mac's Presets folder goes to `<iCloud>/Recipes/` under its own name,
//  and `Recipes/index.json` lists them alone for LightTable on iPhone (whose folder access is to Recipes only). The Mac
//  is the only editor of presets, so here a deletion does carry through: a preset gone from the Presets folder has its
//  copy taken away, but only while that folder itself is there (a missing folder never deletes), and only a copy
//  listed in mirror-state. Never deleted outright: the copy is moved to `Recipes/.removed/<name>.<time>.lcpreset`. A
//  pass that would take away every copy that is not a bundled example (a Presets folder lost and seeded again with the
//  examples) is refused and said in Records/migration.log.
//
//  SK2: the skins the same way, from this Mac's Skins folder to `<iCloud>/Skins/` (set aside in `Skins/.removed/`);
//  they are listed in index.json as kind "skin" and never in Recipes/index.json.
//

import Foundation
import Observation

final class RecordMirror: @unchecked Sendable {
    struct Copy: Equatable, Sendable {
        var destination: String
        var sha256: String
        var size: Int64
        var modified: Double

        var stamp: FileStamp { FileStamp(size: size, modified: modified) }
    }

    struct State: Equatable, Sendable {
        var generation = 0
        /// By path relative to the LightTable folder (`Records/Photoshoots/<id>/picks.json`, `licences.json`).
        var files: [String: Copy] = [:]
        var pending: Set<String> = []
        var removals: Set<String> = []
    }

    static let stateName = "mirror-state.json"
    static let stateVersion = 1
    static let indexName = "index.json"
    static let indexVersion = 1
    static let settingsFolderName = "Settings"
    /// Central records copied to `<iCloud>/Settings/`. preferences.json is not: its folder bookmarks belong to this Mac.
    static let settingsFiles: Set<String> = [LicenceFile.fileName, EditionFile.fileName, "personas.json", "places.json", PhotoshootArchive.fileName]
    static let recipesFolderName = "Recipes"
    static let skinsFolderName = "Skins"
    static let removedFolderName = ".removed"
    /// EDN1e-Mobile: also copied to `<iCloud>/Recipes/`, the only folder LightTable on iPhone can read. Never a preset:
    /// not `.lcpreset`, never in Recipes/index.json, never set aside.
    static let recipesSettingsFiles: Set<String> = [EditionFile.fileName]

    let store: RecordStore
    /// The LightTable folder in Application Support (holds Records/, the settings and mirror-state.json).
    let home: URL
    /// `<iCloud Drive>/Photos/LightTable`: index.json and Settings/. Nil: neither is written.
    let iCloudFolder: URL?
    /// iCloud Drive itself, which index.json's paths are relative to.
    let iCloudDrive: URL?
    let debounce: TimeInterval
    let probe: DatalessProbe
    /// Why the mirror is not running (mirror-state.json from a newer LightTable or unreadable), else nil.
    let refusal: String?
    /// This Mac's Presets folder (inside `home`); nil: presets are not copied.
    let presets: URL?
    /// The file names of the bundled example presets, which seed a Presets folder that is missing.
    let bundledPresetNames: Set<String>
    /// SK2: this Mac's Skins folder (inside `home`); nil: skins are not copied.
    let skins: URL?

    /// A folder of this Mac's own files copied whole, one way, to a folder of the same kind in iCloud.
    private struct Shelf {
        let folder: URL
        let iCloudName: String
        let fileExtension: String
        let bundled: Set<String>
        let kind: String
        let label: String
    }

    private let shelves: [Shelf]
    private var refusedRemovalSaid: Set<String> = []

    private let queue = DispatchQueue(label: "LightTable.RecordMirror", qos: .utility)
    private var state = State()
    private var scheduled: DispatchWorkItem?
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var seeds: [String: Copy] = [:]
    private var waitingCount = 0
    /// Called on the main queue with the number of files waiting, after each change.
    var onWaiting: ((Int) -> Void)?

    init(store: RecordStore, home: URL, iCloudFolder: URL?, iCloudDrive: URL?, debounce: TimeInterval = 2,
         probe: DatalessProbe = JSONFile.datalessProbe, presets: URL? = nil, bundledPresetNames: Set<String> = [],
         skins: URL? = nil, bundledSkinNames: Set<String> = []) {
        self.store = store
        self.presets = presets
        self.bundledPresetNames = bundledPresetNames
        self.skins = skins
        shelves = [
            presets.map { Shelf(folder: $0, iCloudName: Self.recipesFolderName, fileExtension: "lcpreset", bundled: bundledPresetNames, kind: "preset", label: "ST1d Presets: refused to take away all %d of your presets' iCloud copies (the Presets folder has none of them); nothing was removed.") },
            skins.map { Shelf(folder: $0, iCloudName: Self.skinsFolderName, fileExtension: "ltskin", bundled: bundledSkinNames, kind: "skin", label: "SK2 Skins: refused to take away all %d of your skins' iCloud copies (the Skins folder has none of them); nothing was removed.") },
        ].compactMap { $0 }
        self.home = home
        self.iCloudFolder = iCloudFolder
        self.iCloudDrive = iCloudDrive
        self.debounce = debounce
        self.probe = probe
        let url = home.appending(path: Self.stateName)
        if let json = JSONFile.read(url) {
            if let refusal = JSONFile.refusal(json, name: Self.stateName, current: Self.stateVersion) {
                self.refusal = "\(refusal.localizedDescription), so nothing is copied to iCloud Drive."
            } else {
                refusal = nil
                state = Self.state(from: json)
            }
        } else {
            refusal = JSONFile.isBlank(url) ? nil : "\(Self.stateName) can't be read, so nothing is copied to iCloud Drive."
        }
    }

    // MARK: The mirror in use

    private static let currentLock = NSLock()
    private static var _current: RecordMirror?
    /// Nil until the app turns it on, as `RecordStore.current`.
    static var current: RecordMirror? {
        get { currentLock.withLock { _current } }
        set { currentLock.withLock { _current = newValue } }
    }

    /// From `JSONFile.write`, after a successful write.
    static func enqueue(_ url: URL) { current?.enqueue(url) }

    /// How many files are waiting to be copied or taken away.
    var waiting: Int { lock.withLock { waitingCount } }

    /// The default iCloud Drive and LightTable's folder in it: the parent of the presets folder when that is the
    /// shared `Recipes` folder (`Photos/LightTable/Recipes`), else none.
    static func iCloudFolder(presetsFolderPath: String?) -> URL? {
        guard let path = presetsFolderPath, !path.isEmpty else { return nil }
        let recipes = URL(fileURLWithPath: path, isDirectory: true)
        return recipes.lastPathComponent == "Recipes" ? recipes.deletingLastPathComponent() : nil
    }

    /// The `.lcpreset` file names in `folder` (the bundled examples).
    static func presetNames(in folder: URL?, fileExtension: String = "lcpreset") -> Set<String> {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return Set(names.filter { $0.hasSuffix(".\(fileExtension)") })
    }

    static let defaultICloudDrive = URL.homeDirectory.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)

    // MARK: Queueing

    func relative(_ url: URL) -> String? {
        let path = Library.pathKey(url), base = Library.pathKey(home) + "/"
        guard path.hasPrefix(base) else { return nil }
        let rest = String(path.dropFirst(base.count))
        if Self.settingsFiles.contains(rest) || shelf(rest) != nil { return rest }
        return store.owner(of: home.appending(path: rest)) != nil ? rest : nil
    }

    func enqueue(_ url: URL) {
        guard refusal == nil, let rel = relative(url) else { return }
        queue.async { [self] in
            state.pending.insert(rel)
            if let extra = recipesSettingsKey(rel) { state.pending.insert(extra) }
            publish()
            schedule()
        }
    }

    /// The forgotten photoshoot's copies are queued for removal (they are found by its `forgotten` flag).
    func forgotten() { queue.async { [self] in reconcileNow() } }

    /// ST1d: the presets list was read again (a save, an import, Show Presets Folder): only the presets (and skins) are compared.
    func presetsChanged() {
        guard refusal == nil, !shelves.isEmpty else { return }
        queue.async { [self] in
            queueShelves()
            pass()
        }
    }

    /// SK2: the skins list was read again or a skin imported.
    func skinsChanged() { presetsChanged() }

    /// The shelf a key is a file of (`Presets/<name>.lcpreset`, `Skins/<name>.ltskin`), with the file's name.
    private func shelf(_ rel: String) -> (shelf: Shelf, name: String)? {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].hasPrefix(".") else { return nil }
        guard let shelf = shelves.first(where: { $0.folder.lastPathComponent == parts[0] && parts[1].hasSuffix(".\($0.fileExtension)") }) else { return nil }
        return (shelf, String(parts[1]))
    }

    /// `Recipes/editions.json`: the second copy of a settings file, made only while presets are mirrored.
    private func recipesSettingsKey(_ rel: String) -> String? {
        presets != nil && Self.recipesSettingsFiles.contains(rel) ? "\(Self.recipesFolderName)/\(rel)" : nil
    }

    /// The settings file a `Recipes/<name>` key copies, else nil.
    private func recipesSettingsName(_ rel: String) -> String? {
        let prefix = "\(Self.recipesFolderName)/"
        guard presets != nil, rel.hasPrefix(prefix) else { return nil }
        let name = String(rel.dropFirst(prefix.count))
        return Self.recipesSettingsFiles.contains(name) ? name : nil
    }

    /// The file in the store a key copies.
    private func source(_ rel: String) -> URL { home.appending(path: recipesSettingsName(rel) ?? rel) }

    private func queueShelves() {
        for shelf in shelves { queue(shelf) }
    }

    /// Every file that differs from its copy is queued; a copy whose file is gone is queued for removal, only while
    /// the shelf's folder is there.
    private func queue(_ shelf: Shelf) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: shelf.folder.path) else { return }
        func on(_ rel: String) -> Bool { self.shelf(rel)?.shelf.kind == shelf.kind }
        let here = Set(names.map { "\(shelf.folder.lastPathComponent)/\($0)" }.filter(on))
        for rel in here where differs(rel) { state.pending.insert(rel) }
        let gone = state.files.keys.filter { on($0) && !here.contains($0) }
        guard !gone.isEmpty else { return }
        let own = state.files.keys.filter { on($0) && !shelf.bundled.contains(self.shelf($0)?.name ?? "") }
        // Every one of the user's own copies at once is never a deletion he made one by one: refused, said once a launch.
        if !own.isEmpty, Set(own).isSubset(of: gone) {
            if !refusedRemovalSaid.contains(shelf.kind) {
                refusedRemovalSaid.insert(shelf.kind)
                RecordMigration.append(["\(RecordStore.timeStamp.string(from: .now)) \(String(format: shelf.label, own.count))"],
                                       to: home.appending(path: "Records/\(RecordMigration.logName)"))
            }
            return
        }
        state.removals.formUnion(gone)
    }

    private func differs(_ rel: String) -> Bool {
        guard let data = try? Data(contentsOf: source(rel)) else { return false }
        let copy = state.files[rel]
        return copy?.sha256 != RecordStore.sha256(data) || copy?.destination != destination(rel).map(Library.pathKey)
            || !(copy.map { $0.stamp.same(FileStamp.of(URL(fileURLWithPath: $0.destination))) } ?? false)
    }

    private func schedule() {
        guard scheduled == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.scheduled = nil
            self?.pass()
        }
        scheduled = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    /// Runs a pass now and returns once it is done, or after `timeout` (iCloud stuck): what is left is found again by
    /// the next reconcile.
    @discardableResult
    func flush(timeout: TimeInterval = 30) -> Bool {
        guard refusal == nil else { return true }
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            scheduled?.cancel()
            scheduled = nil
            pass()
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success
    }

    /// At launch and every 10 minutes.
    func start(interval: TimeInterval = 600) {
        guard refusal == nil, timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.reconcileNow() }
        self.timer = timer
        timer.resume()
        queue.async { [self] in reconcileNow() }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func reconcile() {
        guard refusal == nil else { return }
        queue.sync { reconcileNow() }
    }

    // MARK: The migration's seeds

    /// The record copied in by the migration, whose source now is its first copy: nothing is written for it.
    func seed(canonical: URL, destination: URL) {
        guard let rel = relative(canonical), let data = try? Data(contentsOf: canonical), let stamp = FileStamp.of(destination) else { return }
        let copy = Copy(destination: Library.pathKey(destination), sha256: RecordStore.sha256(data), size: stamp.size, modified: stamp.modified)
        lock.withLock { seeds[rel] = copy }
    }

    func saveSeeds() {
        guard refusal == nil else { return }
        queue.sync {
            let taken = lock.withLock { () -> [String: Copy] in
                defer { seeds = [:] }
                return seeds
            }
            guard !taken.isEmpty else { return }
            state.files.merge(taken) { $1 }
            saveState()
        }
    }

    var snapshot: State { queue.sync { state } }

    // MARK: On the queue

    private func publish() {
        let count = state.pending.count + state.removals.count
        lock.withLock { waitingCount = count }
        if let onWaiting { DispatchQueue.main.async { onWaiting(count) } }
    }

    private func destination(_ rel: String) -> URL? {
        if Self.settingsFiles.contains(rel) {
            return iCloudFolder?.appending(path: Self.settingsFolderName, directoryHint: .isDirectory).appending(path: rel)
        }
        if let (shelf, name) = shelf(rel) {
            return iCloudFolder?.appending(path: shelf.iCloudName, directoryHint: .isDirectory).appending(path: name)
        }
        if let name = recipesSettingsName(rel) {
            return iCloudFolder?.appending(path: Self.recipesFolderName, directoryHint: .isDirectory).appending(path: name)
        }
        guard let (entry, name) = store.owner(of: home.appending(path: rel)), entry.forgotten == nil else { return nil }
        return URL(fileURLWithPath: entry.folder, isDirectory: true).appending(path: name)
    }

    private func reconcileNow() {
        var all = store.files().map { (rel: relative($0.url), entry: $0.entry) }.compactMap { item in item.rel.map { ($0, item.entry.forgotten != nil) } }
        let settings = Self.settingsFiles.sorted().filter { FileManager.default.fileExists(atPath: home.appending(path: $0).path) }
        all += (settings + settings.compactMap(recipesSettingsKey)).map { ($0, false) }
        for (rel, forgotten) in all {
            if forgotten {
                if state.files[rel] != nil { state.removals.insert(rel) }
                continue
            }
            if differs(rel) { state.pending.insert(rel) }
        }
        queueShelves()
        pass()
    }

    private func pass() {
        var changed = false
        for rel in state.removals.sorted() {
            switch remove(rel) {
            case .done: changed = true; state.removals.remove(rel); state.pending.remove(rel)
            case .dropped: state.removals.remove(rel)
            case .later: break
            }
        }
        for rel in state.pending.sorted() where !state.removals.contains(rel) {
            switch copy(rel) {
            case .done: changed = true; state.pending.remove(rel)
            case .dropped: state.pending.remove(rel)
            case .later: break
            }
        }
        if changed {
            state.generation += 1
            saveState()
            writeIndex()
        } else if state.generation == 0 || indexMissing {
            writeIndex()
        }
        publish()
    }

    private enum Result { case done, dropped, later }

    private func copy(_ rel: String) -> Result {
        guard let dest = destination(rel) else { return .dropped }
        let canonical = source(rel)
        // The store is on this Mac: a plain read. A file not there now (never written) has nothing to copy.
        guard let data = try? Data(contentsOf: canonical) else { return .dropped }
        let sha = RecordStore.sha256(data)
        let recorded = state.files[rel].flatMap { $0.destination == Library.pathKey(dest) ? $0 : nil }
        let now = FileStamp.of(dest) ?? (probe.isDataless(dest) ? FileStamp(size: -1, modified: 0) : nil)
        if let recorded, recorded.sha256 == sha, recorded.stamp.same(now) { return .done }
        let folder = dest.deletingLastPathComponent()
        if Self.settingsFiles.contains(rel) || shelf(rel) != nil || recipesSettingsName(rel) != nil, let iCloudFolder, FileManager.default.fileExists(atPath: iCloudFolder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Never makes a photoshoot's or client's folder: one not there now (a drive, a move) is waited for.
        guard FileManager.default.fileExists(atPath: folder.path) else { return .later }
        if now != nil, !(recorded?.stamp.same(now) ?? false) {
            // Someone else's copy (Finder, another build): kept once before it is replaced, never opened while dataless.
            if probe.isDataless(dest) {
                DatalessProbe.askICloud(dest)
                return .later
            }
            guard keepEdit(dest) else { return .later }
        }
        do {
            try coordinated(dest, options: .forReplacing) { try data.write(to: $0, options: .atomic) }
        } catch {
            return .later
        }
        guard let written = FileStamp.of(dest) else { return .later }
        state.files[rel] = Copy(destination: Library.pathKey(dest), sha256: sha, size: written.size, modified: written.modified)
        return .done
    }

    private func remove(_ rel: String) -> Result {
        guard let copy = state.files[rel] else { return .dropped }
        // Taken back (Add an Existing Photoshoot) before the removal ran: its copies stay.
        if let (entry, _) = store.owner(of: home.appending(path: rel)), entry.forgotten == nil { return .dropped }
        // A preset back in the Presets folder (saved again under its name) keeps its copy; a skin the same.
        let onShelf = shelf(rel)
        if onShelf != nil, FileManager.default.fileExists(atPath: home.appending(path: rel).path) { return .dropped }
        let dest = URL(fileURLWithPath: copy.destination)
        if let now = FileStamp.of(dest) ?? (probe.isDataless(dest) ? FileStamp(size: -1, modified: 0) : nil) {
            if !copy.stamp.same(now) {
                if probe.isDataless(dest) {
                    DatalessProbe.askICloud(dest)
                    return .later
                }
                // A preset's copy is moved aside whole below, so it needs no second keep.
                if onShelf == nil { guard keepEdit(dest) else { return .later } }
            }
            do {
                if let onShelf {
                    try setAside(dest, fileExtension: onShelf.shelf.fileExtension)
                } else {
                    try coordinated(dest, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
                }
            } catch {
                return .later
            }
        }
        state.files[rel] = nil
        return .done
    }

    /// A preset's copy is never deleted: moved to `Recipes/.removed/<name>.<yyyy-MM-dd-HHmmss>.lcpreset` (a skin's to
    /// `Skins/.removed/…ltskin`).
    private func setAside(_ dest: URL, fileExtension: String) throws {
        let removed = dest.deletingLastPathComponent().appending(path: Self.removedFolderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: true)
        let stem = dest.deletingPathExtension().lastPathComponent
        var target = removed.appending(path: "\(stem).\(Self.removedStamp.string(from: .now)).\(fileExtension)")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = removed.appending(path: "\(stem).\(Self.removedStamp.string(from: .now))-\(n).\(fileExtension)")
            n += 1
        }
        var error: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: dest, options: .forMoving, writingItemAt: target, options: .forReplacing, error: &error) { from, to in
            do { try FileManager.default.moveItem(at: from, to: to) } catch { failure = error }
        }
        if let failure = error ?? failure { throw failure }
    }

    static let removedStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()

    /// `<name>.icloud-edit-<date>.bak` beside the copy (`-2`, `-3` for another the same day), never over one there.
    private func keepEdit(_ dest: URL) -> Bool {
        guard let data = RecordStore.coordinatedData(dest) else { return false }
        let day = RecordStore.dayStamp.string(from: .now)
        var n = 1
        var bak: URL
        repeat {
            bak = dest.deletingLastPathComponent().appending(path: "\(dest.lastPathComponent).icloud-edit-\(day)\(n == 1 ? "" : "-\(n)").bak")
            n += 1
        } while FileManager.default.fileExists(atPath: bak.path) || JSONFile.isEvicted(bak)
        return (try? coordinated(bak, options: .forReplacing) { try data.write(to: $0, options: .withoutOverwriting) }) != nil
    }

    private func coordinated(_ url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
        var error: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &error) { url in
            do { try body(url) } catch { failure = error }
        }
        if let failure = error ?? failure { throw failure }
    }

    private func saveState() { try? Self.write(state, to: home.appending(path: Self.stateName)) }

    /// mirror-state.json by coordinated replace; keys this version doesn't know are kept, in each entry too.
    static func write(_ state: State, to url: URL) throws {
        try JSONFile.write(url, version: stateVersion) { old in
            var out = old
            let before = old["files"] as? [String: Any] ?? [:]
            out["generation"] = state.generation
            out["files"] = state.files.reduce(into: [String: Any]()) { files, item in
                var entry = before[item.key] as? [String: Any] ?? [:]
                entry["destination"] = item.value.destination
                entry["sha256"] = item.value.sha256
                entry["size"] = item.value.size
                entry["modified"] = item.value.modified
                files[item.key] = entry
            }
            out["pending"] = state.pending.sorted()
            out["removals"] = state.removals.sorted()
            return out
        }
    }

    static func state(from json: [String: Any]) -> State {
        var state = State()
        state.generation = json["generation"] as? Int ?? 0
        for (rel, value) in json["files"] as? [String: Any] ?? [:] {
            guard let value = value as? [String: Any], let destination = value["destination"] as? String, let sha = value["sha256"] as? String else { continue }
            state.files[rel] = Copy(destination: destination, sha256: sha, size: (value["size"] as? NSNumber)?.int64Value ?? -1,
                                    modified: (value["modified"] as? NSNumber)?.doubleValue ?? 0)
        }
        state.pending = Set((json["pending"] as? [Any] ?? []).compactMap { $0 as? String })
        state.removals = Set((json["removals"] as? [Any] ?? []).compactMap { $0 as? String })
        return state
    }

    private var indexURL: URL? { iCloudFolder?.appending(path: Self.indexName) }
    private var recipesIndexURL: URL? {
        presets == nil ? nil : iCloudFolder?.appending(path: Self.recipesFolderName, directoryHint: .isDirectory).appending(path: Self.indexName)
    }

    private var indexMissing: Bool {
        [indexURL, recipesIndexURL].contains { $0.map { !FileManager.default.fileExists(atPath: $0.path) && !JSONFile.isEvicted($0) } ?? false }
    }

    /// index.json (version 1): what the mirror holds now, for LightTable on the iPhone, which reads it first.
    private func writeIndex() {
        guard let url = indexURL, let folder = iCloudFolder, FileManager.default.fileExists(atPath: folder.path) else { return }
        let drive = iCloudDrive.map { Library.pathKey($0) + "/" }
        let files: [[String: Any]] = state.files.keys.sorted().compactMap { rel in
            guard let copy = state.files[rel] else { return nil }
            let path = Library.pathKey(URL(fileURLWithPath: copy.destination))
            var entry: [String: Any] = ["path": drive.flatMap { path.hasPrefix($0) ? String(path.dropFirst($0.count)) : nil } ?? path,
                                        "sha256": copy.sha256, "size": copy.size]
            if let (shelf, _) = shelf(rel) {
                entry["kind"] = shelf.kind
            } else if let (owner, _) = store.owner(of: home.appending(path: rel)) {
                entry["kind"] = owner.kind.rawValue
                entry["id"] = owner.id
                if owner.kind == .photoshoot { entry["shootID"] = owner.id }
            } else {
                entry["kind"] = "settings"
            }
            return entry
        }
        try? Self.writeIndex(files, generation: state.generation, to: url)
        // ST1d: the presets alone, in the folder LightTable on iPhone can read; `name` is each file's name beside it.
        if let recipes = recipesIndexURL, FileManager.default.fileExists(atPath: recipes.deletingLastPathComponent().path) {
            let presets = files.filter { $0["kind"] as? String == "preset" }.map { entry in
                var entry = entry
                entry["name"] = (entry["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
                return entry
            }
            try? Self.writeIndex(presets, generation: state.generation, to: recipes)
        }
    }

    /// index.json by coordinated replace (JSONFile.write): a newer one is left as it is, and keys this version doesn't
    /// know are kept, in each file's entry too (matched by `path`).
    static func writeIndex(_ files: [[String: Any]], generation: Int, to url: URL, now: Date = .now) throws {
        try JSONFile.write(url, version: indexVersion) { old in
            var out = old
            out["generation"] = generation
            out["written"] = RecordStore.timeStamp.string(from: now)
            out["files"] = JSONFile.mergeEntries(files, over: old["files"], by: "path")
            return out
        }
    }
}

/// Settings › "iCloud copy: N waiting".
@MainActor @Observable
final class MirrorStatus {
    static let shared = MirrorStatus()
    var waiting = 0
    /// Quitting is waiting for the copy to finish.
    var finishing = false
    var refusal: String?
    /// Folders whose records are not in the store yet (still downloading, unreadable, newer): see Records/migration.log.
    var notMoved = 0

    var line: String {
        if let refusal { return refusal }
        if finishing { return "Finishing iCloud copy\u{2026}" }
        let copy = waiting == 0 ? "up to date" : "\(waiting) waiting"
        return notMoved == 0 ? "iCloud copy: \(copy)" : "iCloud copy: \(copy); \(notMoved) folder\(notMoved == 1 ? "" : "s") not moved in yet (Records/migration.log)"
    }
}
