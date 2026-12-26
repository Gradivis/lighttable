//
//  SettingsRetirement.swift
//  LightTable
//
//  ST1d (plan section 6, steps 5 and 6): presets and settings come home to this Mac. While `presetsFolderPath` names a
//  folder its presets are copied into Application Support's
//  Presets folder; while `settingsICloudPath` (alpha 59) names one, its personas.json, archive.json and Personas/
//  images are copied into Application Support. Then each key is unset, its last value kept as `...BeforeST1`.
//
//  Never loses a file: one only in the old folder is copied in; the same bytes in both are left; when both differ the
//  newer (modification time) wins and the other is kept beside it in Application Support as
//  `<name>.before-st1.bak` (`-2`, `-3` if taken). Nothing in the old folder is ever written, moved or deleted. A file
//  there still downloading from iCloud is asked for and the key stays set, so the copy-in runs again at next launch.
//

import Foundation

enum SettingsRetirement {
    static let settingsBeforeST1Key = "settingsICloudPathBeforeST1"
    static let bakSuffix = ".before-st1.bak"

    struct Outcome: Equatable {
        /// Presets whose bytes are now the same in Application Support and the old folder: the mirror's first copies.
        var presetSeeds: [Seed] = []
        var log: [String] = []
    }

    struct Seed: Equatable {
        var canonical: URL
        var copy: URL
    }

    /// The app's own library only, once per launch, before the settings location or the mirror are read.
    static func run(preferences: PreferencesStore, home: URL, iCloudRoot: URL) -> Outcome {
        var outcome = Outcome()
        retirePresets(preferences: preferences, home: home, outcome: &outcome)
        retireSettings(preferences: preferences, home: home, iCloudRoot: iCloudRoot, outcome: &outcome)
        return outcome
    }

    static func retirePresets(preferences: PreferencesStore, home: URL, outcome: inout Outcome) {
        guard let path = PresetsFolderSetting.chosenPath(preferences) else { return }
        let source = URL(fileURLWithPath: path, isDirectory: true)
        let target = PresetsFolderSetting.defaultFolder(in: home)
        if Library.pathKey(source) != Library.pathKey(target) {
            guard isFolder(source) else {
                outcome.log.append("Presets: \(path) not found; the setting is kept and tried again at next launch.")
                return
            }
            // A folder iCloud has evicted, or one listing no preset at all, is not trusted as "nothing to copy in".
            if JSONFile.datalessProbe.isDataless(source) {
                DatalessProbe.askICloud(source)
                outcome.log.append("Presets: \(path) is still downloading from iCloud; the setting is kept and tried again at next launch.")
                return
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
            let presets = names.filter { $0.hasSuffix(".lcpreset") && !$0.hasPrefix(".") }.sorted()
            // `.<name>.lcpreset.icloud`: a preset not downloaded yet.
            let placeholders = names.filter { $0.hasPrefix(".") && $0.hasSuffix(".lcpreset.icloud") }
            for name in placeholders {
                let real = String(name.dropFirst().dropLast(".icloud".count))
                try? FileManager.default.startDownloadingUbiquitousItem(at: source.appending(path: real))
                outcome.log.append("\(real): still downloading from iCloud; copied in at a later launch.")
            }
            guard !presets.isEmpty || !placeholders.isEmpty else {
                outcome.log.append("Presets: \(path) lists no presets; the setting is kept and tried again at next launch.")
                return
            }
            let result = copyIn(presets, from: source, to: target, log: &outcome.log)
            outcome.presetSeeds = result.same.map { Seed(canonical: target.appending(path: $0), copy: source.appending(path: $0)) }
            guard result.complete, placeholders.isEmpty else { return }
        }
        preferences.set(path, forKey: PresetsFolderSetting.beforeST1Key)
        preferences.set(nil, forKey: PresetsFolderSetting.preferencesKey)
        outcome.log.append("Presets: now kept in \(target.path); \(path) is the iCloud copy only.")
    }

    static func retireSettings(preferences: PreferencesStore, home: URL, iCloudRoot: URL, outcome: inout Outcome) {
        guard let relative = preferences.string(SettingsPointer.defaultsKey) else { return }
        let source = relative.isEmpty ? iCloudRoot : iCloudRoot.appending(path: relative, directoryHint: .isDirectory)
        guard !relative.split(separator: "/").contains(".."), isFolder(source) else {
            outcome.log.append("Settings: iCloud Drive/\(relative) not found; the setting is kept and tried again at next launch.")
            return
        }
        var names = [SettingsLocation.fileName, PhotoshootArchive.fileName].filter { exists(source.appending(path: $0)) }
        let images = source.appending(path: SettingsLocation.imagesFolder, directoryHint: .isDirectory)
        if let walk = FileManager.default.enumerator(at: images, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                if let inside = SettingsLocation.relativePath(of: url, under: source) { names.append(inside) }
            }
        }
        guard copyIn(names, from: source, to: home, log: &outcome.log).complete else { return }
        preferences.set(relative, forKey: settingsBeforeST1Key)
        preferences.set(nil, forKey: SettingsPointer.defaultsKey)
        outcome.log.append("Settings: now kept in \(home.path); iCloud Drive/\(relative) is left as it is.")
    }

    /// Copies each of `names` (paths inside `source`) into `target` by the rules above. `same`: the names whose bytes
    /// match in both places afterwards. `complete`: every name was settled (none still downloading or failed).
    static func copyIn(_ names: [String], from source: URL, to target: URL, log: inout [String]) -> (same: [String], complete: Bool) {
        var same: [String] = []
        var complete = true
        for name in names {
            let from = source.appending(path: name), to = target.appending(path: name)
            if JSONFile.stillDownloading(from) {
                log.append("\(name): still downloading from iCloud; copied in at a later launch.")
                complete = false
                continue
            }
            guard let incoming = RecordStore.coordinatedData(from) else {
                log.append("\(name): could not be read in \(source.path); left there.")
                complete = false
                continue
            }
            do {
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard let here = try? Data(contentsOf: to) else {
                    try place(incoming, at: to, modified: modified(from))
                    same.append(name)
                    log.append("\(name): copied in.")
                    continue
                }
                if here == incoming {
                    same.append(name)
                    continue
                }
                if (modified(from) ?? .distantPast) > (modified(to) ?? .distantPast) {
                    let bak = try keep(here, besides: to, modified: modified(to))
                    try place(incoming, at: to, modified: modified(from))
                    same.append(name)
                    log.append("\(name): the newer copy came in; this Mac's older one is kept as \(bak.lastPathComponent).")
                } else {
                    let bak = try keep(incoming, besides: to, modified: modified(from))
                    log.append("\(name): this Mac's copy is newer and kept; the older one is kept as \(bak.lastPathComponent).")
                }
            } catch {
                log.append("\(name): could not be copied in (\(error.localizedDescription)).")
                complete = false
            }
        }
        return (same, complete)
    }

    /// Temporary file and rename, then read back: the bytes must be the ones given.
    private static func place(_ data: Data, at url: URL, modified: Date?) throws {
        try data.write(to: url, options: .atomic)
        if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        guard (try? Data(contentsOf: url)) == data else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func keep(_ data: Data, besides url: URL, modified: Date?) throws -> URL {
        var n = 1
        var bak: URL
        repeat {
            bak = url.deletingLastPathComponent().appending(path: url.lastPathComponent + (n == 1 ? "" : "-\(n)") + bakSuffix)
            n += 1
            // A run waiting for a download comes back at every launch: the same loser is kept once.
            if (try? Data(contentsOf: bak)) == data { return bak }
        } while exists(bak)
        try data.write(to: bak, options: .withoutOverwriting)
        if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: bak.path) }
        return bak
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
