//
//  EditHistoryStore.swift
//  LightTable
//
//  HIST2b: where a photo's edit history is kept on this Mac, and its reads and writes off
//  the main actor. `~/Library/Application Support/LightTable/History/<photoshoot id>/<image key>~<version>.lthistory`,
//  beside `Records/` (never inside it: ST1's migration sweeps unknown folders there aside). The image key is the
//  original's sha256 (LicencePhoto.key); a photo not yet hashed is filed under `path-<sha256 of its path>` and moved
//  under its hash once that is known. A photo outside any photoshoot: `History/Loose/<sha256 of its path>~main`.
//  Not mirrored to iCloud Drive; Time Machine covers Application Support.
//

import Foundation
import LightTableKit

struct EditHistoryLocation: Equatable, Sendable {
    /// History/<photoshoot id>, or History/Loose.
    var folder: URL
    /// The key stored in the file (`image.key`).
    var key: String
    var paths: [String]
    /// The file's name without `~<version>.lthistory`.
    var stem: String
    /// A provisional file to move under `stem` when it is there and `stem`'s is not (the hash became known).
    var provisionalStem: String?
    var versionID = EditHistoryFile.mainVersion

    var url: URL { file(stem) }
    func file(_ stem: String) -> URL { folder.appending(path: "\(stem)~\(versionID).\(EditHistoryFile.fileExtension)") }

    /// Never a real folder under the tests.
    nonisolated(unsafe) static var root: URL = NSClassFromString("XCTestCase") != nil
        ? FileManager.default.runTemporaryDirectory.appending(path: "LightTableTestHistory-\(getpid())/History", directoryHint: .isDirectory)
        : AppSettings.defaultFolder.appending(path: "History", directoryHint: .isDirectory)

    static let looseFolder = "Loose"

    /// A photo of a photoshoot, by its LicencePhoto (the hash when known, else its path).
    static func photoshoot(_ id: String, photo: LicencePhoto, root: URL = root) -> EditHistoryLocation {
        let folder = root.appending(path: safe(id), directoryHint: .isDirectory)
        let provisional = "path-" + EditHistoryFile.hex(Data(photo.path.utf8))
        return EditHistoryLocation(folder: folder, key: photo.key, paths: [photo.path], stem: photo.hash ?? provisional,
                                   provisionalStem: photo.hash == nil ? nil : provisional)
    }

    /// A photo outside any photoshoot, by its absolute path.
    static func loose(_ original: URL, root: URL = root) -> EditHistoryLocation {
        let path = Library.pathKey(original)
        return EditHistoryLocation(folder: root.appending(path: looseFolder, directoryHint: .isDirectory), key: LicencePhoto.provisionalPrefix + path,
                                   paths: [path], stem: EditHistoryFile.hex(Data(path.utf8)))
    }

    /// A folder name from an id: path separators and a leading dot are never part of it.
    private static func safe(_ id: String) -> String {
        let cleaned = id.map { $0 == "/" || $0 == ":" ? "_" : $0 }
        let name = String(cleaned).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name.hasPrefix(".") ? "_" + name : name
    }
}

enum EditHistoryStore {
    /// The history for a location, off the main actor. A provisional file is first moved (renamed, never copied and
    /// removed) under the hash when the hash's own file is not there yet.
    static func read(_ location: EditHistoryLocation) async -> EditHistoryFile.Reading {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if let provisional = location.provisionalStem, !fm.fileExists(atPath: location.url.path),
               fm.fileExists(atPath: location.file(provisional).path) {
                try? fm.moveItem(at: location.file(provisional), to: location.url)
            }
            return EditHistoryFile.read(at: location.url)
        }.value
    }

    /// Compressed and written off the main actor; the refusal (a newer or unreadable file) when it is left as it is.
    static func write(_ file: EditHistoryFile, to location: EditHistoryLocation) async -> EditHistoryFile.Refusal? {
        await Task.detached(priority: .utility) {
            do {
                try EditHistoryFile.write(file, to: location.url)
                return nil
            } catch let refusal as EditHistoryFile.Refusal {
                return refusal
            } catch {
                return .unreadable
            }
        }.value
    }

    /// The sidecar's bytes for the consistency check (a few KB), off the main actor; nil when there is none.
    static func sidecarBytes(_ sidecar: URL?) async -> Data? {
        guard let sidecar else { return nil }
        return await Task.detached { try? Data(contentsOf: sidecar) }.value
    }
}
