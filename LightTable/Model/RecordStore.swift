//
//  RecordStore.swift
//  LightTable
//
//  ST1 : LightTable's own records live on this Mac, in
//  `<App Support>/LightTable/Records/`, keyed by id, never by path: `Photoshoots/<id>/`, `Galleries/<id>/` (a gallery's
//  analysis.json with no photoshoot) and `Clients/<id>/`. `records.json` (version 1) lists each one with the folder
//  paths it has had. The folders in iCloud Drive hold a copy (RecordMirror) under the same names as before, so an older
//  build still reads them. A folder that has not been moved in yet (RecordMigration) keeps its records where they are:
//  `RecordStore.url` answers the old place for it, so the app works throughout.
//

import CryptoKit
import Foundation
import LightTableKit

final class RecordStore: @unchecked Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case photoshoot, gallery, client

        var folderName: String {
            switch self {
            case .photoshoot: "Photoshoots"
            case .gallery: "Galleries"
            case .client: "Clients"
            }
        }

        var listKey: String { folderName.lowercased() }

        /// The record files kept for this kind, with the version this LightTable writes. Anything else in the folder
        /// (photos, `.bak` copies, a Lightroom note, the client's documents/) stays where it is.
        var records: [String: Int] {
            switch self {
            case .photoshoot:
                [PhotoshootRecord.fileName: PhotoshootRecord.currentVersion, PhotoshootPicks.fileName: PhotoshootPicks.version,
                 OriginalsIndex.fileName: OriginalsIndex.version, FinalsRecord.fileName: FinalsRecord.version,
                 // FV2: V2 Finals' own record of finals, beside finals.json.
                 FinalsVersions.v2RecordsFileName: FinalsRecord.version,
                 ShootAnalysis.fileName: ShootAnalysis.version, IngestJournal.fileName: IngestJournal.version,
                 BackupIndex.fileName: BackupIndex.version, VideosIndex.fileName: VideosIndex.version,
                 CleanupJournal.fileName: CleanupJournal.version,
                 // VC1a: born here (never in the shoot folder), mirrored to it like the rest.
                 VersionFile.fileName: VersionFile.version]
            case .gallery:
                [ShootAnalysis.fileName: ShootAnalysis.version]
            case .client:
                [ClientStore.fileName: ClientStore.version, DocumentStore.registryName: DocumentStore.version]
            }
        }

        /// The record in the folder that names its id, if the kind has one.
        var idRecord: String? {
            switch self {
            case .photoshoot: PhotoshootRecord.fileName
            case .gallery: nil
            case .client: ClientStore.fileName
            }
        }
    }

    struct Entry: Equatable, Sendable {
        var kind: Kind
        var id: String
        /// Every path the folder has been found at, the latest last (`Library.pathKey`).
        var folders: [String]
        var migrated: String
        var source: String
        /// Q5: forgotten in LightTable on this date: its records stay here, and its copies in iCloud are taken away.
        var forgotten: String?

        var folder: String { folders.last ?? source }
    }

    static let fileName = "records.json"
    static let version = 1

    /// `<App Support>/LightTable/Records`.
    let root: URL
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var byPath: [String: String] = [:]

    var url: URL { root.appending(path: Self.fileName) }

    struct Refused: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Reads records.json; a missing one is an empty store. One from a newer LightTable, or unreadable, is refused, and
    /// nothing is then read from or written to the store (every record stays at its old place).
    init(root: URL) throws {
        self.root = root
        let url = root.appending(path: Self.fileName)
        guard let json = JSONFile.read(url) else {
            if JSONFile.isBlank(url) { return }
            throw Refused(reason: "records.json can't be read, so LightTable's own copy of its records was left as it is and the records are read from their folders.")
        }
        if let refusal = JSONFile.refusal(json, name: Self.fileName, current: Self.version) {
            throw Refused(reason: "\(refusal.localizedDescription), so the records are read from their folders.")
        }
        for kind in Kind.allCases {
            for (id, value) in json[kind.listKey] as? [String: Any] ?? [:] {
                guard let value = value as? [String: Any] else { continue }
                let folders = (value["folders"] as? [Any] ?? []).compactMap { $0 as? String }
                let entry = Entry(kind: kind, id: id, folders: folders, migrated: value["migrated"] as? String ?? "",
                                  source: value["source"] as? String ?? folders.first ?? "", forgotten: value["forgotten"] as? String)
                insert(entry)
            }
        }
    }

    // MARK: The store in use

    private static let currentLock = NSLock()
    private static var _current: RecordStore?
    /// Nil until the app turns it on (a persisting Library), so a test or a harness run never reads or writes the
    /// user's store. Tests set their own.
    static var current: RecordStore? {
        get { currentLock.withLock { _current } }
        set { currentLock.withLock { _current = newValue } }
    }

    /// Where `name` is kept for the folder: in the store once the folder has been moved in, else in the folder itself.
    static func url(_ name: String, in folder: URL) -> URL {
        current?.canonical(name, in: folder) ?? folder.appending(path: name)
    }

    /// Whether the folder's records are in the store, so the copies in the folder are only the mirror.
    static func isMigrated(_ folder: URL) -> Bool { current?.entry(forFolder: folder) != nil }

    // MARK: Lookups

    static func key(_ kind: Kind, _ id: String) -> String { "\(kind.rawValue)/\(id)" }

    func directory(_ kind: Kind, _ id: String) -> URL {
        root.appending(path: kind.folderName, directoryHint: .isDirectory).appending(path: id, directoryHint: .isDirectory)
    }

    func canonical(_ name: String, in folder: URL) -> URL? {
        guard let entry = entry(forFolder: folder), entry.kind.records[name] != nil else { return nil }
        return directory(entry.kind, entry.id).appending(path: name)
    }

    func entry(forFolder folder: URL) -> Entry? {
        let path = Library.pathKey(folder)
        return lock.withLock { byPath[path].flatMap { entries[$0] } }
    }

    func entry(_ kind: Kind, _ id: String) -> Entry? { lock.withLock { entries[Self.key(kind, id)] } }

    var allEntries: [Entry] { lock.withLock { Array(entries.values) } }

    /// The entry and record name a file in the store belongs to, or nil for anything else.
    func owner(of url: URL) -> (entry: Entry, name: String)? {
        let parts = URL(fileURLWithPath: Library.pathKey(url)).pathComponents, base = URL(fileURLWithPath: Library.pathKey(root)).pathComponents
        guard parts.count == base.count + 3, parts.starts(with: base),
              let kind = Kind.allCases.first(where: { $0.folderName == parts[base.count] }) else { return nil }
        let name = parts[base.count + 2]
        guard kind.records[name] != nil, let entry = entry(kind, parts[base.count + 1]) else { return nil }
        return (entry, name)
    }

    /// Every record file in the store, with its entry.
    func files() -> [(url: URL, entry: Entry, name: String)] {
        allEntries.sorted { ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id) }.flatMap { entry in
            entry.kind.records.keys.sorted().compactMap { name in
                let url = directory(entry.kind, entry.id).appending(path: name)
                return FileManager.default.fileExists(atPath: url.path) ? (url, entry, name) : nil
            }
        }
    }

    // MARK: Changes (each saved to records.json at once)

    private func insert(_ entry: Entry) {
        let key = Self.key(entry.kind, entry.id)
        entries[key] = entry
        // A path already taken by another entry keeps its owner: a photoshoot comes first.
        for path in entry.folders where byPath[path] == nil || byPath[path] == key { byPath[path] = key }
    }

    func register(_ entry: Entry) throws {
        lock.withLock { insert(entry) }
        try save()
    }

    /// A known folder found at a new path (renamed or moved in Finder, or re-pointed): the path is added to its entry.
    func addPath(_ folder: URL, to entry: Entry) throws {
        var entry = entry
        let path = Library.pathKey(folder)
        guard entry.folders.last != path else { return }
        entry.folders.removeAll { $0 == path }
        entry.folders.append(path)
        try register(entry)
    }

    /// Q5: the photoshoot is forgotten: its records stay in the store, its iCloud copies are taken away by the mirror.
    @discardableResult
    func setForgotten(_ folder: URL, on date: String?) throws -> Entry? {
        guard var entry = entry(forFolder: folder), entry.forgotten != date else { return nil }
        entry.forgotten = date
        try register(entry)
        return entry
    }

    /// records.json by coordinated replace; keys this version doesn't know are kept, in each entry too.
    func save() throws {
        let snapshot = lock.withLock { entries.values.sorted { $0.id < $1.id } }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONFile.write(url, version: Self.version) { old in
            var out = old
            for kind in Kind.allCases {
                let before = old[kind.listKey] as? [String: Any] ?? [:]
                var list: [String: Any] = [:]
                for entry in snapshot where entry.kind == kind {
                    var value = before[entry.id] as? [String: Any] ?? [:]
                    value["folders"] = entry.folders
                    value["migrated"] = entry.migrated
                    value["source"] = entry.source
                    value["forgotten"] = entry.forgotten
                    list[entry.id] = value
                }
                out[kind.listKey] = list
            }
            out["generation"] = (old["generation"] as? Int ?? 0) + 1
            return out
        }
    }

    // MARK: Helpers shared with the migration and the mirror

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// The file's bytes through a coordinated read, or nil when it is not there or can't be read.
    static func coordinatedData(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data
    }

    static let dayStamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f
    }()

    static let timeStamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

extension RecordStore {
    /// The app's store and its mirror, turned on once by a persisting Library. A store that can't be opened leaves every
    /// record at its old place, said once.
    @MainActor
    static func activate(home: URL, presetsFolderPath: String?, presetSeeds: [SettingsRetirement.Seed] = []) {
        // Never inside a test run, whatever library a test makes: the store would be the user's own folder.
        guard current == nil, NSClassFromString("XCTestCase") == nil else { return }
        let store: RecordStore
        do {
            store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        } catch {
            MirrorStatus.shared.refusal = error.localizedDescription
            SaveNotice.shared.say(error.localizedDescription, title: "LightTable's records")
            return
        }
        current = store
        let mirror = RecordMirror(store: store, home: home, iCloudFolder: RecordMirror.iCloudFolder(presetsFolderPath: presetsFolderPath),
                                  iCloudDrive: RecordMirror.defaultICloudDrive, presets: PresetsFolderSetting.defaultFolder(in: home),
                                  bundledPresetNames: RecordMirror.presetNames(in: EditPresetFolder.bundledPresets(in: .main)),
                                  skins: home.appending(path: SkinLibrary.folderName, directoryHint: .isDirectory),
                                  bundledSkinNames: RecordMirror.presetNames(in: SkinLibrary.app.bundled, fileExtension: SkinFile.fileExtension))
        if let refusal = mirror.refusal {
            MirrorStatus.shared.refusal = refusal
            return
        }
        // ST1d: presets the same in both places are the mirror's first copies, so its first pass writes nothing for them.
        for seed in presetSeeds { mirror.seed(canonical: seed.canonical, destination: seed.copy) }
        mirror.saveSeeds()
        mirror.onWaiting = { count in MainActor.assumeIsolated { MirrorStatus.shared.waiting = count } }
        RecordMirror.current = mirror
    }
}
