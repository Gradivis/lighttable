//
//  FolderDrive.swift
//  LightTable
//
//  B13: which drive a chosen folder is on, named beside its full path in the Add sheet: iCloud Drive, the internal
//  drive, an external drive by its name, or offline when the folder can't be found. Read off the main thread (an
//  unmounted network volume can take a while to answer).
//

import Foundation

enum FolderDrive: Equatable, Sendable {
    case iCloud
    case internalDrive
    case external(String)
    /// The folder can't be found; the drive's name when the path is on /Volumes.
    case offline(String?)

    static func of(_ folder: URL, home: URL = URL.homeDirectory) -> FolderDrive {
        let path = folder.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return .offline(volumeName(inPath: path)) }
        let cloud = home.appending(path: "Library/Mobile Documents").standardizedFileURL.path
        if path == cloud || path.hasPrefix(cloud + "/") || RawWorkbench.isUbiquitous(folder) { return .iCloud }
        let values = try? folder.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeLocalizedNameKey])
        if values?.volumeIsRootFileSystem == true || values?.volumeIsInternal == true { return .internalDrive }
        return .external(values?.volumeLocalizedName ?? volumeName(inPath: path) ?? FolderDriveWords.externalDrive)
    }

    private static func volumeName(inPath path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return String(parts[1])
    }

    var label: String {
        switch self {
        case .iCloud: FolderDriveWords.iCloud
        case .internalDrive: FolderDriveWords.internalDrive
        case let .external(name): name
        case let .offline(name): FolderDriveWords.offline(name)
        }
    }

    var symbol: String {
        switch self {
        case .iCloud: "icloud"
        case .internalDrive: "internaldrive"
        case .external: "externaldrive"
        case .offline: "externaldrive.badge.xmark"
        }
    }
}

/// B13: PLACEHOLDER wording until the user supplies it.
enum FolderDriveWords {
    static let iCloud = "iCloud Drive"
    static let internalDrive = "Internal drive"
    static let externalDrive = "External drive"
    static func offline(_ name: String?) -> String { name.map { "\($0), offline" } ?? "Offline" }
    static func help(_ path: String, drive: String) -> String { "\(path)\nOn: \(drive)" }

    /// Every fixed line above, for the vocabulary check.
    static var all: [String] { [iCloud, internalDrive, externalDrive, offline("Backup Drive"), offline(nil), help("/Volumes/Backup Drive/Photos", drive: "Backup Drive")] }
}
