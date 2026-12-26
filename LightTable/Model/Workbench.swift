//
//  Workbench.swift
//  LightTable
//
//  Alpha 52: the RAW Workbench, the local folder each photoshoot's originals are copied
//  into and edited from (called Photo Dump, and the working copy, until alpha 51; the stored keys `photoDumpPath` and
//  `photoDumpFolder` keep their names). Its location is a setting (places.json `rawWorkbenchLocation`), on this Mac
//  only: never iCloud Drive, never a network volume. A persona with no RAW Workbench folder of its own uses
//  `<location>/<persona name>`; one he set by hand is never changed.
//

import Foundation

enum RawWorkbench {
    static let name = "RAW Workbench"
    static let locationRow = "RAW Workbench location"
    static let personaRow = "RAW Workbench folder"
    static let explainer = "RAW Workbench: where this photoshoot's photos are edited from. The originals are backed up to the Photography Vault, and a copy is only ever removed by a command you choose to run, such as Delete, Batch delete, Clean Up or Remove the Files Too."
    static let iCloudRefusal = "That folder is synced to iCloud or another cloud service, and the RAW Workbench has to be on this Mac only, so choose a folder outside it."
    static let networkRefusal = "That folder is on a network drive, and the RAW Workbench has to be on this Mac, so choose a folder on this Mac."
    static let setUpLine = "No RAW Workbench location is set yet: each persona gets a folder of its own inside it."
    static let useDefault = "Use Pictures/RAW Workbench"

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static func defaultLocation(home: URL = home) -> URL { home.appending(path: "Pictures/RAW Workbench", directoryHint: .isDirectory) }

    /// Why `folder` can't be the RAW Workbench, or nil when it can.
    /// Whether macOS syncs the folder with iCloud (Desktop & Documents in iCloud makes ~/Desktop and ~/Documents so).
    static func isUbiquitous(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
    }

    /// Why `folder` can't be a RAW Workbench folder (the location, a persona's own, the Clients one), or nil. Review fix 5:
    /// iCloud Drive, any File Provider folder (`~/Library/CloudStorage`: Dropbox, Google Drive, OneDrive), a folder
    /// iCloud syncs (itself or a folder above it, up to the home folder) and a network volume are refused.
    static func refusal(_ folder: URL, home: URL = home, isNetwork: (URL) -> Bool = isNetwork, isUbiquitous: (URL) -> Bool = isUbiquitous) -> String? {
        let path = folder.standardizedFileURL.path
        let resolved = OriginalPath.real(folder.path) ?? path
        for cloudPart in ["Library/Mobile Documents", "Library/CloudStorage"] {
            let cloud = home.appending(path: cloudPart).standardizedFileURL.path
            let resolvedCloud = OriginalPath.real(cloud) ?? cloud
            if [path, resolved].contains(where: { $0 == cloud || $0.hasPrefix(cloud + "/") || $0 == resolvedCloud || $0.hasPrefix(resolvedCloud + "/") }) {
                return iCloudRefusal
            }
        }
        if isUbiquitous(folder) { return iCloudRefusal }
        let base = home.standardizedFileURL.path
        var step = folder.standardizedFileURL.deletingLastPathComponent()
        while step.path.hasPrefix(base + "/") {
            if isUbiquitous(step) { return iCloudRefusal }
            step = step.deletingLastPathComponent()
        }
        return isNetwork(folder) ? networkRefusal : nil
    }

    static func isNetwork(_ folder: URL) -> Bool { OriginalsSource.isNetwork(folder) }

    static func personaFolder(_ persona: Persona, in location: URL) -> URL {
        let name = PhotoshootName.clean(persona.name)
        return location.appending(path: name.isEmpty ? persona.id : name, directoryHint: .isDirectory)
    }

    /// No location and no folder of the persona's own: New Photoshoot and the persona's settings offer to set it.
    static func needsSetUp(_ persona: Persona, places: StoragePlaces) -> Bool {
        persona.photoDumpFolder == nil && places.rawWorkbench == nil
    }

    /// `Pictures/RAW Workbench` for a folder in the home folder, else the whole path.
    static func shortPath(_ folder: URL, home: URL = home) -> String {
        let path = folder.standardizedFileURL.path, base = home.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
    }

    /// The folder the line under the progress reveals: the location once set, else the folder above this photoshoot's.
    static func folderToReveal(_ shoot: Photoshoot?, places: StoragePlaces) -> URL? {
        if let location = places.rawWorkbench { return location.url }
        guard let path = shoot?.record.photoDumpPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
    }
}
