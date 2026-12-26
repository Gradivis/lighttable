//
//  SkinLibrary.swift
//  LightTable
//
//  SK2: the Mac's folder of skins, `Application Support/LightTable/Skins`, as the Presets folder is: seeded once from
//  the app's bundled Skins (one sample) when it is missing, read on demand (no file watcher), copied one way to iCloud
//  Drive by `RecordMirror` (`<iCloud>/Photos/LightTable/Skins/`). Import copies a file in, never over another.
//

import Foundation
import LightTableKit

struct SkinLibrary {
    static let folderName = "Skins"

    struct Entry: Identifiable {
        let fileName: String
        let file: SkinFile
        var id: String { fileName }
        /// The manifest's name, else the file's.
        var name: String { file.manifest.name.isEmpty ? (fileName as NSString).deletingPathExtension : file.manifest.name }
    }

    struct Unreadable: Equatable {
        let fileName: String
        let reason: String
    }

    struct Listing {
        var skins: [Entry] = []
        var unreadable: [Unreadable] = []
    }

    struct ImportResult: Equatable {
        var imported: [String] = []
        var refused: [Unreadable] = []
    }

    let folder: URL
    let bundled: URL?

    /// Tests, snapshots and the checks get a throwaway folder, never the user's own (as EditPresetFolder does).
    private static let offlineFolder: URL? = {
        #if DEBUG
        let offline = NSClassFromString("XCTestCase") != nil
            || CommandLine.arguments.contains { ["--snapshot", "--check-top-bar", "--check-navigation", "--publish-dev-test"].contains($0) }
        if offline { return FileManager.default.runTemporaryDirectory.appending(path: "LightTableSkins-\(UUID().uuidString)") }
        #endif
        return nil
    }()

    static var defaultFolder: URL { AppSettings.defaultFolder.appending(path: folderName, directoryHint: .isDirectory) }

    static var app: SkinLibrary {
        SkinLibrary(folder: offlineFolder ?? defaultFolder, bundled: Bundle.main.url(forResource: folderName, withExtension: nil))
    }

    /// Every `.ltskin` in the folder, by name; seeds the folder first if it is missing.
    func list() -> Listing {
        seedIfMissing()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var out = Listing()
        for name in names where Self.isSkinName(name) {
            do {
                out.skins.append(Entry(fileName: name, file: try read(name)))
            } catch {
                out.unreadable.append(Unreadable(fileName: name, reason: error.localizedDescription))
            }
        }
        out.skins.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        out.unreadable.sort { $0.fileName < $1.fileName }
        RecordMirror.current?.skinsChanged()
        return out
    }

    func file(_ fileName: String) -> SkinFile? {
        guard Self.isSkinName(fileName) else { return nil }
        seedIfMissing()
        return try? read(fileName)
    }

    func load(_ fileName: String) -> Skin? { file(fileName)?.skin }

    /// Each file that reads as a skin is copied in under its own name, or `<name> 2.ltskin` and on if that is taken.
    func importSkins(_ urls: [URL]) -> ImportResult {
        seedIfMissing()
        var result = ImportResult()
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                _ = try SkinFile(data: data)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let stem = url.deletingPathExtension().lastPathComponent
                var name = "\(stem).\(SkinFile.fileExtension)"
                var n = 2
                while FileManager.default.fileExists(atPath: folder.appending(path: name).path) {
                    name = "\(stem) \(n).\(SkinFile.fileExtension)"
                    n += 1
                }
                try data.write(to: folder.appending(path: name), options: .withoutOverwriting)
                result.imported.append(name)
            } catch {
                result.refused.append(Unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription))
            }
        }
        if !result.imported.isEmpty { RecordMirror.current?.skinsChanged() }
        return result
    }

    /// Copies the bundled skins in only when the folder does not exist yet.
    @discardableResult
    func seedIfMissing() -> Bool {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: folder.path)) == nil, let bundled else { return false }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: bundled.path)) ?? [] where Self.isSkinName(name) {
                try? fm.copyItem(at: bundled.appending(path: name), to: folder.appending(path: name))
            }
            return true
        } catch {
            return false
        }
    }

    private func read(_ fileName: String) throws -> SkinFile {
        try SkinFile(data: Data(contentsOf: folder.appending(path: fileName)))
    }

    /// A plain file name ending `.ltskin`, never a path or a hidden file.
    static func isSkinName(_ name: String) -> Bool {
        !name.hasPrefix(".") && !name.contains("/") && (name as NSString).pathExtension.lowercased() == SkinFile.fileExtension
    }
}
