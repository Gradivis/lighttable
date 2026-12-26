//
//  PresetsFolderSetting.swift
//  LightTable
//
//  Where the Mac keeps its presets: Application Support/LightTable/Presets, always. ST1d retired the chosen folder
//  (`presetsFolderPath`): the Mac is the only editor of presets and the shared iCloud Recipes folder is only its
//  one-way copy for the iPhone (RecordMirror). `SettingsRetirement` copies in what was only in a chosen folder and
//  unsets the key once, keeping its value as `presetsFolderPathBeforeST1`, which tells the mirror where Recipes is.
//
//  Slice UI-6: the default folder used to be called Recipes. It is renamed to Presets once (a move, never a copy and
//  delete), only when Presets does not exist yet and no folder was chosen; a chosen folder is never moved. While a
//  readable Recipes folder is still there (both exist, or the move failed) it stays the default, so nothing is merged,
//  overwritten or lost.
//

import Foundation

enum PresetsFolderSetting {
    static let preferencesKey = "presetsFolderPath"
    /// ST1d: the retired key's last value, kept so the mirror still finds the shared Recipes folder.
    static let beforeST1Key = "presetsFolderPathBeforeST1"

    static let folderName = "Presets"
    static let legacyFolderName = "Recipes"

    static var defaultFolder: URL { defaultFolder(in: AppSettings.defaultFolder) }

    /// Presets in `base`, unless the old Recipes folder is still there and readable: then that, as before the rename.
    static func defaultFolder(in base: URL) -> URL {
        let legacy = base.appending(path: legacyFolderName, directoryHint: .isDirectory)
        return isReadableFolder(legacy) ? legacy : base.appending(path: folderName, directoryHint: .isDirectory)
    }

    enum Migration: Equatable {
        case moved, nothingToMove, bothExist, customFolderChosen, failed
    }

    /// The one-time rename of `base/Recipes` to `base/Presets`. Skipped while a folder is chosen (that folder is never
    /// touched) and whenever anything named Presets already exists; nothing is ever merged, copied or deleted.
    @discardableResult
    static func migrateLegacyFolder(in base: URL, chosenPath: String?) -> Migration {
        guard chosenPath == nil else { return .customFolderChosen }
        let fm = FileManager.default
        let legacy = base.appending(path: legacyFolderName, directoryHint: .isDirectory)
        let current = base.appending(path: folderName, directoryHint: .isDirectory)
        // attributesOfItem does not follow links, so even a dangling Presets link counts as existing.
        guard (try? fm.attributesOfItem(atPath: legacy.path)) != nil else { return .nothingToMove }
        guard (try? fm.attributesOfItem(atPath: current.path)) == nil else { return .bothExist }
        do {
            try fm.moveItem(at: legacy, to: current)
            return .moved
        } catch {
            return .failed
        }
    }

    private static func isReadableFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    static func chosenPath(_ settings: PreferencesStore) -> String? {
        guard let path = settings.string(preferencesKey), !path.isEmpty else { return nil }
        return path
    }

    /// The chosen folder, or the one it was before ST1d retired it: the mirror's way to the shared Recipes folder.
    static func iCloudRecipesPath(_ settings: PreferencesStore) -> String? {
        chosenPath(settings) ?? settings.string(beforeST1Key).flatMap { $0.isEmpty ? nil : $0 }
    }
}
