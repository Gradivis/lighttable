//
//  LutImport.swift
//  LightTable
//
//  PRE1b: File › Import LUT Profile… Each `.cube` is first read by the engine's own
//  `profile.import` (lightcraft-cli, headless, keeps nothing), which names it and gives the id it will have
//  (`lut:imported-<title>`). One that reads, whose id no LUT already in LightTable's folder has and whose file name is
//  free there, is copied in unchanged (never over a file); the linked-in engine then imports the folder's new files
//  (`lt.importLutProfiles`, again at every launch), so it shows in the Profile picker under Imported, with Amount.
//

import Foundation
import LightTableKit

struct LutImportCheck: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var file: URL
        var name: String
        var id: String
    }

    var ready: [Item]
    var skipped: [PresetImportFailure]
}

enum LutImport {
    static let fileExtension = "cube"

    /// The `.cube` files directly in `folder`, as the engine wrapper reads them (hidden files left out), sorted by name.
    static func files(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && ($0 as NSString).pathExtension.lowercased() == fileExtension }.sorted()
            .map { folder.appending(path: $0) }
    }

    /// Reads each file with the engine, one run per file so every answer is known to be that file's. Nothing is written.
    static func check(_ picked: [URL], folder: URL, bridge: EditCLIBridge) async throws -> LutImportCheck {
        let present = files(in: folder)
        var taken = Set<String>()
        if !present.isEmpty {
            let answer = try await bridge.importProfiles(present)
            for row in answer["imported"] as? [[String: Any]] ?? [] { if let id = row["id"] as? String { taken.insert(id) } }
        }
        let presentNames = Set(present.map { $0.lastPathComponent.lowercased() })
        var check = LutImportCheck(ready: [], skipped: [])
        var names = Set<String>()
        for file in picked {
            let label = file.lastPathComponent
            guard file.pathExtension.lowercased() == fileExtension else {
                check.skipped.append(.init(file: label, reason: LutImportWords.notCube)); continue
            }
            guard !presentNames.contains(label.lowercased()), names.insert(label.lowercased()).inserted else {
                check.skipped.append(.init(file: label, reason: LutImportWords.fileTaken)); continue
            }
            let answer = try await bridge.importProfiles([file])
            if let failure = (answer["failed"] as? [[Any]])?.first {
                check.skipped.append(.init(file: label, reason: failure.dropFirst().first as? String ?? LutImportWords.unreadable)); continue
            }
            guard let row = (answer["imported"] as? [[String: Any]])?.first, let id = row["id"] as? String else {
                check.skipped.append(.init(file: label, reason: LutImportWords.unreadable)); continue
            }
            let name = row["name"] as? String ?? file.deletingPathExtension().lastPathComponent
            guard taken.insert(id).inserted else {
                check.skipped.append(.init(file: label, reason: LutImportWords.nameTaken(name))); continue
            }
            check.ready.append(.init(file: file, name: name, id: id))
        }
        return check
    }

    /// Copies the ready files into `folder` (made if missing), never over a file there. Answers the names copied and the
    /// files left with why.
    static func install(_ check: LutImportCheck, into folder: URL) -> (copied: [String], skipped: [PresetImportFailure]) {
        var copied: [String] = []
        var skipped = check.skipped
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return ([], skipped + check.ready.map { .init(file: $0.file.lastPathComponent, reason: error.localizedDescription) })
        }
        for item in check.ready {
            do {
                try FileManager.default.copyItem(at: item.file, to: folder.appending(path: item.file.lastPathComponent))
                copied.append(item.name)
            } catch {
                skipped.append(.init(file: item.file.lastPathComponent, reason: LutImportWords.fileTaken))
            }
        }
        return (copied, skipped)
    }

    /// Posted once LUTs were copied and the engine has read them, so an open Profile picker lists them at once.
    static let didImport = Notification.Name("LutImportDidImport")
}

/// All wording is PLACEHOLDER for the user.
enum LutImportWords {
    static let menuItem = "Import LUT Profile…"
    static let title = "LUT Profiles"
    static let explainer = "Each LUT shows in the Profile menu under Imported, with Amount."
    static let notCube = "not a .cube LUT"
    static let unreadable = "the engine could not read it"
    static let fileTaken = "a LUT of that file name is already in LightTable"
    static let cliEngine = "LUT profiles work with the linked-in engine only (Settings › Test Features)."
    static let reading = "Reading the LUTs…"
    static let importButton = "Add to Profiles"
    static let nothing = "Nothing can be imported."

    static func nameTaken(_ name: String) -> String { "a LUT profile named \(name) is already in LightTable" }

    static func outcome(_ copied: Int, _ skipped: Int) -> String {
        "\(copied) imported" + (skipped > 0 ? ", \(skipped) left out" : "")
    }
}
