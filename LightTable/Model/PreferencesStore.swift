//
//  PreferencesStore.swift
//  LightTable
//
//  Combined pass, phase A: the settings that must outlive a rebuild and read the
//  same in a Debug and a Release build (the Artemis switches, where the personas are kept, the example galleries
//  switch, and the registered photoshoots and galleries with the folders forgotten by hand and their ids), in
//  preferences.json in Application Support/LightTable beside places.json, written by every JSONFile rule
//  (docs/DATA-COMPATIBILITY.md). Before, they were in the build's own UserDefaults suite, so a Debug build (alpha 65's
//  own bundle id) never saw what the installed app had.
//
//  The file is the one read. Each write is also made to this build's own UserDefaults, under the same key, so an older
//  LightTable installed again still finds its settings (not while the file can't be written: then the store may hold
//  less than the file, and the old copy is left as it was). The first time there is no preferences.json, or one
//  without `migratedFromDefaults`, every key it lacks is taken from the installed app's preferences, or, only when
//  this Mac has none at all, from a Debug build's; the file is written once with the marker, and nothing is imported
//  again.
//
//  Review fix (combined pass): two LightTables may run at once (the installed app and a Debug build), so a write never
//  puts this store's whole memory over the file. A change writes its one key; a list or map is merged with what the
//  file holds now: what this LightTable added or removed since it last read or wrote that key is applied, and what
//  the other one added is kept. `reload()` (on coming to the front) reads the file into memory again. Harness runs and
//  the unit tests never open the real file: `shared` is in memory only there.
//
//  SET1 (every user setting in JSON, surviving updates): the export credits and destinations, the
//  favourite tools, the profile Favourites and Recent lists, and the view state in one `ui` map (`UISettings`) moved
//  here from UserDefaults. File only, like the keys of slice C1a, and imported once from UserDefaults under their own
//  marker (`set1MigratedKey`), so a file the first import already marked still takes them. A value of another shape
//  reads as absent and stays in the file; the first write of that key keeps it beside, as `<key>.unreadable`. At
//  launch, when the app version differs from the one recorded, a copy `preferences.json.pre-update-<version>.bak` is
//  made first (the last five kept, older ones moved to the Trash); an unreadable file is copied once to
//  `preferences.json.bad-<date>` and, as before, never written.
//

import Foundation

final class PreferencesStore: @unchecked Sendable {
    static let version = 1
    static let fileName = "preferences.json"
    static let migratedKey = "migratedFromDefaults"
    static let set1MigratedKey = "migratedSettingsFromDefaults"
    /// The app version (short version and build) that last opened the file.
    static let lastAppVersionKey = "lastAppVersion"
    static let unreadableSuffix = ".unreadable"
    static let preUpdatePrefix = fileName + ".pre-update-"
    static let preUpdateKept = 5
    static let badPrefix = fileName + ".bad-"
    /// SET1: the keys taken from UserDefaults once by the second import.
    static let set1Keys: Set<String> = [ExportCredits.key, ExportDestinations.key, FavouritesStore.preferencesKey,
                                        ProfileShortlists.favouritesKey, ProfileShortlists.recentKey, UISettings.preferencesKey]
    /// Maps merged entry by entry with the file: what this store changed since it last read or wrote the key is applied,
    /// the rest of the file's entries (another LightTable's, or a newer one's) are kept.
    static let mapKeys: Set<String> = [ExportCredits.key, ExportDestinations.key, ExportDestinations.printKey, UISettings.preferencesKey, OwnExportPreset.key]
    /// The registrations: lists of bookmarks, kept in the file as `{"path", "bookmark"}` (base64), so the folder each
    /// names can be read without resolving it.
    static let bookmarkKeys: Set<String> = ["galleryBookmarks", "photoshootBookmarks"]
    static let keys: Set<String> = bookmarkKeys.union(["forgottenPhotoshoots", "registrationIDs", "showDemo", "settingsICloudPath",
                                                       "artemisEnabled", "artemisDevPublish", "artemisIngest", "artemisEditExport",
                                                       ArtemisSwitches.localWorkbenchKey]).union(fileOnlyKeys)
    /// Slice C1a: kept in the file only, never imported from or copied to UserDefaults (no older LightTable reads them,
    /// and a JSON null in an entry would not go into UserDefaults). `channels`: the sales channel list (Webshop.swift).
    /// `brushLastEngine`: the brush engine the last stroke used (BrushStrokeCapture.swift).
    /// `panelOrder`: the edit panel's own order of sections and controls (PanelOrder.swift).
    /// `panelLayout`: PNL1, which sidebar each loupe panel is docked in, its order, height and fold (PanelLayout.swift).
    /// `exportSubfolder`: SM1, the Export sheet's last subfolder, tokens and all (ExportJob.swift).
    /// `exportFileName`: FNAME1, the Export sheet's last prefix and suffix (ExportFileName.swift).
    /// `printDestinations`: SP4, Export for Print's last folder per persona, as `exportDestinations` (ExportJob.swift).
    /// `exportPresets`: EXP1, the export presets with no customer (ExportPresets.swift).
    /// `collageTray`: COL-M3, the finals put aside for a collage (CollageTray.swift).
    /// `resumePlace`: RESUME1, where the window was left, restored at launch (ResumePlace.swift).
    /// `setup`: W1, whether Setup was finished, put off or its Home line hidden (Setup.swift).
    static let fileOnlyKeys: Set<String> = Set([SalesChannel.preferencesKey, BrushEngine.preferencesKey, PanelOrder.preferencesKey, PanelLayout.preferencesKey,
                                                AppearanceSettings.preferencesKey, PresetsFolderSetting.preferencesKey,
                                                PresetsFolderSetting.beforeST1Key, SettingsRetirement.settingsBeforeST1Key,
                                                ExportSubfolder.key, ExportFileName.key, ExportDestinations.printKey, OwnExportPreset.key,
                                                CollageTray.preferencesKey, ResumePlace.preferencesKey, SetupRecord.preferencesKey]).union(set1Keys)
    static let releaseDomain = "com.hyperhumans.lighttable"
    static let debugDomain = "com.hyperhumans.lighttable.debug"

    /// The one domain imported from: the installed app's when this Mac has one at all, else a Debug build's. Never a
    /// Debug build's beside an installed app's (its registrations, switches and settings location are a test's).
    static func migrationSource(release: [String: Any]?, debug: [String: Any]?) -> [String: Any]? {
        if let release, !release.isEmpty { return release }
        return debug
    }

    /// Isolated runs: the file in the data root only; never imported from or mirrored to any UserDefaults domain
    /// (cfprefsd serves the real user's domains whatever HOME says).
    static let shared: PreferencesStore = ArtemisBridge.isHarnessLaunch ? PreferencesStore(folder: nil)
        : IsolatedRun.isActive ? PreferencesStore(folder: AppSettings.defaultFolder, appVersion: appVersion())
        : PreferencesStore(folder: AppSettings.defaultFolder, mirror: .standard,
                           source: migrationSource(release: UserDefaults.standard.persistentDomain(forName: releaseDomain),
                                                   debug: UserDefaults.standard.persistentDomain(forName: debugDomain)),
                           appVersion: appVersion())

    /// "<CFBundleShortVersionString>-<CFBundleVersion>" of the running app.
    static func appVersion(_ bundle: Bundle = .main) -> String {
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short)-\(build)"
    }

    /// Nil: held in memory only (the tests, harness runs, and libraries that keep no settings).
    let url: URL?
    private let mirror: UserDefaults?
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    /// Per key, what the caller last saw: the value read at launch, then the value it last set (never a reload's, as
    /// the Library does not take in another LightTable's registrations until it is next opened). A change is measured
    /// against it, so a list never loses what another LightTable added since.
    private var base: [String: Any] = [:]
    private var canWrite = true
    /// Keys the file holds in a shape this version can't read (they read as absent).
    private var unreadable: Set<String> = []

    /// False when preferences.json is unreadable or from a newer LightTable: it is read as well as it can be, never
    /// written, and changes last until LightTable quits.
    var writable: Bool { lock.withLock { canWrite } }

    /// `source`: a UserDefaults domain to import from once. `appVersion`: the running app's (`appVersion()`); nil makes
    /// no pre-update copy. `discard`: where a pre-update copy past the last five goes (the Trash).
    init(folder: URL?, mirror: UserDefaults? = nil, source: [String: Any]? = nil, appVersion: String? = nil,
         today: Date = Date(), discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        url = folder?.appending(path: Self.fileName)
        self.mirror = mirror
        guard let url else { return }
        canWrite = JSONFile.storeWritable(url, current: Self.version)
        let file = JSONFile.read(url) ?? [:]
        values = Self.decodedAll(file)
        unreadable = Self.unreadableKeys(file)
        base = values
        guard canWrite else {
            Self.keepBadCopy(url, today: today)
            return
        }
        if let appVersion { recordVersion(appVersion, file: file, discard: discard) }
        let first = file[Self.migratedKey] as? Bool != true
        let second = file[Self.set1MigratedKey] as? Bool != true
        guard first || second, writable else { return }
        var imported: [String: Any] = [:]
        // A key the file holds in any shape is left alone, as every reader leaves another tool's value.
        if first {
            for key in Self.keys.subtracting(Self.fileOnlyKeys) where file[key] == nil {
                if let value = source?[key], Self.isValid(key, value) { imported[key] = value }
            }
        }
        if second { imported.merge(Self.set1Imports(from: source, file: file)) { $1 } }
        values = Self.adding(imported, to: values)
        migrate(imported)
    }

    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    /// Whether the file holds `key` in a shape this version can't read (`object` then gives nil).
    func holdsUnreadable(_ key: String) -> Bool { lock.withLock { unreadable.contains(key) } }

    /// One view setting in the `ui` map (UISettings), as stored; nil when absent.
    func ui(_ setting: String) -> Any? { (object(forKey: UISettings.preferencesKey) as? [String: Any])?[setting] }

    func setUI(_ value: Any?, forKey setting: String) {
        var ui = object(forKey: UISettings.preferencesKey) as? [String: Any] ?? [:]
        ui[setting] = value
        set(ui, forKey: UISettings.preferencesKey)
    }
    func bool(_ key: String) -> Bool? { object(forKey: key) as? Bool }
    func string(_ key: String) -> String? { object(forKey: key) as? String }
    func strings(_ key: String) -> [String]? { object(forKey: key) as? [String] }
    func dictionary(_ key: String) -> [String: String]? { object(forKey: key) as? [String: String] }
    func bookmarks(_ key: String) -> [Data]? { object(forKey: key) as? [Data] }

    /// `quiet` (RESUME1, a write off the main thread of a convenience): a refused or failed write raises no notice and
    /// leaves the store writable for every other key.
    func set(_ value: Any?, forKey key: String, quiet: Bool = false) {
        precondition(Self.keys.contains(key), "\(key) is not kept in preferences.json")
        lock.withLock { values[key] = value }
        guard let url else { return }
        // Review fix: the rollback copy is never written from a store that can't save (it may hold less than the file).
        guard writable else { return quiet ? () : SaveNotice.shared.refused(Self.fileName) }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let was = lock.withLock { base[key] }
            var merged: Any?
            try JSONFile.write(url, version: Self.version) { old in
                var out = old
                // SET1: a value of another shape is kept beside, once, before this write replaces it.
                let backup = key + Self.unreadableSuffix
                if Self.set1Keys.contains(key), let raw = old[key], Self.decoded(key, raw) == nil, old[backup] == nil { out[backup] = raw }
                merged = Self.merged(key, mine: value, was: was, file: old[key].flatMap { Self.decoded(key, $0) })
                out[key] = merged.map { Self.encoded(key, $0, over: old[key]) }
                return out
            }
            lock.withLock {
                values[key] = merged
                base[key] = value
                unreadable.remove(key)
            }
            if !Self.fileOnlyKeys.contains(key) { mirror?.set(value, forKey: key) }
        } catch {
            guard !quiet else { return }
            lock.withLock { canWrite = false }
            SaveNotice.shared.refused(Self.fileName)
        }
    }

    /// Reads the file into memory again (another LightTable may have changed it). True when it was read.
    @discardableResult
    func reload() -> Bool {
        guard let url, let file = JSONFile.read(url) else { return false }
        let read = Self.decodedAll(file)
        lock.withLock {
            values = read
            unreadable = Self.unreadableKeys(file)
            canWrite = JSONFile.refusal(file, name: Self.fileName, current: Self.version) == nil
        }
        return true
    }

    /// The one-off import: writes each imported key only where the file still has none, and the marker.
    private func migrate(_ imported: [String: Any]) {
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONFile.write(url, version: Self.version) { old in
                var out = old
                for (key, value) in imported {
                    if old[key] == nil {
                        out[key] = Self.encoded(key, value, over: nil)
                    } else if key == UISettings.preferencesKey, let have = old[key] as? [String: Any], let add = value as? [String: Any] {
                        out[key] = have.merging(add) { kept, _ in kept }
                    }
                }
                out[Self.migratedKey] = true
                out[Self.set1MigratedKey] = true
                return out
            }
            lock.withLock { base = Self.adding(imported, to: base) }
        } catch {
            lock.withLock { canWrite = false }
            SaveNotice.shared.refused(Self.fileName)
        }
    }

    /// `imported` put into `target`: the `ui` map's settings beside the ones it has (never over them), other keys as given.
    private static func adding(_ imported: [String: Any], to target: [String: Any]) -> [String: Any] {
        var out = target
        for (key, value) in imported {
            if key == UISettings.preferencesKey, let have = out[key] as? [String: Any], let add = value as? [String: Any] {
                out[key] = have.merging(add) { kept, _ in kept }
            } else {
                out[key] = value
            }
        }
        return out
    }

    /// SET1: what the second import takes from the old UserDefaults, in the file's own shapes, only for what the file
    /// lacks. The old keys are read, never removed.
    static func set1Imports(from source: [String: Any]?, file: [String: Any]) -> [String: Any] {
        guard let source else { return [:] }
        var out: [String: Any] = [:]
        func take(_ key: String, _ value: Any?) {
            guard file[key] == nil, let value, isValid(key, value), JSONSerialization.isValidJSONObject([value]) else { return }
            out[key] = value
        }
        take(ExportCredits.key, (source[ExportCredits.key] as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) })
        take(ExportDestinations.key, source[ExportDestinations.key])
        take(FavouritesStore.preferencesKey, (source[FavouritesStore.key] as? String).flatMap(FavouritesStore.keys(fromText:)))
        take(ProfileShortlists.favouritesKey, source[ProfileShortlists.favouritesKey])
        take(ProfileShortlists.recentKey, source[ProfileShortlists.recentKey])
        // Each view setting the file's `ui` lacks; never into a `ui` of another shape.
        let fileUI = file[UISettings.preferencesKey]
        guard fileUI == nil || fileUI is [String: Any] else { return out }
        let have = fileUI as? [String: Any] ?? [:]
        var ui: [String: Any] = [:]
        for (setting, kind) in UISettings.kinds where have[setting] == nil {
            if let value = source[setting], kind.accepts(value) { ui[setting] = value }
        }
        if !ui.isEmpty { out[UISettings.preferencesKey] = ui }
        return out
    }

    /// A new app version: the file as it was is copied to `preferences.json.pre-update-<version>.bak` (once per
    /// version), only the last five such copies are kept, and the version is recorded.
    private func recordVersion(_ appVersion: String, file: [String: Any], discard: (URL) throws -> Void) {
        guard let url, file[Self.lastAppVersionKey] as? String != appVersion else { return }
        let folder = url.deletingLastPathComponent()
        let fm = FileManager.default
        if !file.isEmpty {
            let safe = String(appVersion.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" })
            let copy = folder.appending(path: Self.preUpdatePrefix + safe + ".bak")
            if !fm.fileExists(atPath: copy.path), (try? fm.copyItem(at: url, to: copy)) != nil {
                // copyItem keeps the file's own date; the copy's date is when it was made, which the pruning sorts by.
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: copy.path)
            }
            Self.prunePreUpdateCopies(in: folder, discard: discard)
        }
        do {
            try JSONFile.write(url, version: Self.version) { old in
                var out = old
                out[Self.lastAppVersionKey] = appVersion
                return out
            }
        } catch {
            lock.withLock { canWrite = false }
            SaveNotice.shared.refused(Self.fileName)
        }
    }

    /// Keeps the newest `preUpdateKept` pre-update copies; the older ones go to `discard` (the Trash), never deleted here.
    static func prunePreUpdateCopies(in folder: URL, discard: (URL) throws -> Void) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let copies = names.filter { $0.hasPrefix(preUpdatePrefix) && $0.hasSuffix(".bak") }.map { folder.appending(path: $0) }
        func made(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        let newestFirst = copies.sorted { a, b in made(a) == made(b) ? a.lastPathComponent > b.lastPathComponent : made(a) > made(b) }
        for old in newestFirst.dropFirst(preUpdateKept) { try? discard(old) }
    }

    /// An unreadable file (not a newer one, not one still in iCloud): one copy `preferences.json.bad-<yyyy-MM-dd>`
    /// beside it, unless a copy with the same bytes is already there. The file itself is left byte for byte.
    static func keepBadCopy(_ url: URL, today: Date) {
        guard !JSONFile.isEvicted(url), !JSONFile.isBlank(url), JSONFile.read(url) == nil,
              let bytes = try? Data(contentsOf: url) else { return }
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        if names.contains(where: { $0.hasPrefix(badPrefix) && (try? Data(contentsOf: folder.appending(path: $0))) == bytes }) { return }
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: today)
        let copy = folder.appending(path: badPrefix + String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0))
        guard !fm.fileExists(atPath: copy.path) else { return }
        try? fm.copyItem(at: url, to: copy)
    }

    /// What to write for `key`: this store's value, with the file's own changes kept. For a list or map: what this
    /// store removed since `was` is removed, what it has is put first, and whatever else the file holds (another
    /// LightTable's additions) is kept. Plain values: this store's.
    static func merged(_ key: String, mine: Any?, was: Any?, file: Any?) -> Any? {
        if bookmarkKeys.contains(key) {
            guard let mine = mine as? [Data] else { return nil }
            let identity: (Data) -> String = { data in
                recordedPath(data).map { Library.pathKey(URL(fileURLWithPath: $0)) } ?? data.base64EncodedString()
            }
            let have = Set(mine.map(identity))
            let removed = Set((was as? [Data] ?? []).map(identity)).subtracting(have)
            let others = (file as? [Data] ?? []).filter { !have.contains(identity($0)) && !removed.contains(identity($0)) }
            return mine + others
        }
        if key == "forgottenPhotoshoots" {
            guard let mine = mine as? [String] else { return nil }
            let removed = Set(was as? [String] ?? []).subtracting(mine)
            return Set(mine).union((file as? [String] ?? []).filter { !removed.contains($0) }).sorted()
        }
        if key == "registrationIDs" {
            guard let mine = mine as? [String: String] else { return nil }
            let removed = Set((was as? [String: String] ?? [:]).keys).subtracting(mine.keys)
            return (file as? [String: String] ?? [:]).filter { !removed.contains($0.key) }.merging(mine) { $1 }
        }
        if mapKeys.contains(key) {
            guard let mine = mine as? [String: Any] else { return nil }
            let was = was as? [String: Any] ?? [:]
            var out = file as? [String: Any] ?? [:]
            for gone in was.keys where mine[gone] == nil { out[gone] = nil }
            for (entry, value) in mine where !same(value, was[entry]) {
                // An entry that is itself an object keeps the fields this version doesn't write (a newer one's).
                if let new = value as? [String: Any], let old = out[entry] as? [String: Any] {
                    out[entry] = old.merging(new) { $1 }
                } else {
                    out[entry] = value
                }
            }
            return out
        }
        return mine
    }

    private static func same(_ a: Any, _ b: Any?) -> Bool {
        guard let b else { return false }
        return NSArray(object: a).isEqual(to: [b])
    }

    private static func decodedAll(_ file: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in keys { if let value = file[key].flatMap({ decoded(key, $0) }) { out[key] = value } }
        return out
    }

    private static func unreadableKeys(_ file: [String: Any]) -> Set<String> {
        Set(keys.filter { key in file[key].map { decoded(key, $0) == nil } ?? false })
    }

    private static func isValid(_ key: String, _ value: Any) -> Bool {
        if bookmarkKeys.contains(key) { return value is [Data] }
        switch key {
        case "forgottenPhotoshoots": return value is [String]
        case "registrationIDs": return value is [String: String]
        case "settingsICloudPath", BrushEngine.preferencesKey, PresetsFolderSetting.preferencesKey, PresetsFolderSetting.beforeST1Key,
             SettingsRetirement.settingsBeforeST1Key, ExportSubfolder.key: return value is String
        case SalesChannel.preferencesKey: return value is [Any]
        case PanelOrder.preferencesKey, PanelLayout.preferencesKey, AppearanceSettings.preferencesKey, ExportCredits.key, ExportDestinations.key,
             ExportDestinations.printKey, UISettings.preferencesKey, OwnExportPreset.key, CollageTray.preferencesKey,
             ExportFileName.key, ResumePlace.preferencesKey, SetupRecord.preferencesKey: return value is [String: Any]
        case FavouritesStore.preferencesKey, ProfileShortlists.favouritesKey, ProfileShortlists.recentKey: return value is [String]
        default:
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
    }

    /// What the file holds, as the app uses it: nil for a value of another shape, which is then left in the file.
    private static func decoded(_ key: String, _ value: Any) -> Any? {
        if bookmarkKeys.contains(key) {
            guard let list = value as? [Any] else { return nil }
            return list.compactMap(bookmark).filter { IsolatedRun.allows(recordedPath($0)) }
        }
        return isValid(key, value) ? value : nil
    }

    private static func bookmark(_ entry: Any) -> Data? {
        ((entry as? [String: Any])?["bookmark"] as? String).flatMap { Data(base64Encoded: $0) }
    }

    private static func encoded(_ key: String, _ value: Any, over old: Any?) -> Any {
        if key == SalesChannel.preferencesKey { return SalesChannel.encoded(value, over: old) }
        guard bookmarkKeys.contains(key), let list = value as? [Data] else { return value }
        let entries: [[String: Any]] = list.map { data in
            var entry: [String: Any] = ["bookmark": data.base64EncodedString()]
            entry["path"] = recordedPath(data)
            return entry
        }
        // Unknown keys in an entry follow its folder (a new bookmark for the same folder keeps them); an old entry this
        // version can't read (no bookmark it can decode) is put back as it was, never dropped.
        let oldEntries = (old as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let unread = (old as? [Any] ?? []).filter { bookmark($0) == nil }
        return entries.map { entry -> [String: Any] in
            let match = oldEntries.first { o in
                (o["path"] as? String).map { $0 == entry["path"] as? String } ?? false || o["bookmark"] as? String == entry["bookmark"] as? String
            }
            return match.map { $0.merging(entry) { $1 } } ?? entry
        } + unread
    }

    /// The path a bookmark was made for, read from the bookmark itself (it may not resolve now).
    static func recordedPath(_ data: Data) -> String? {
        URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path
    }
}
