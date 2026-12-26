//
//  EditPresetFolder.swift
//  LightTableKit
//
//  Presets slice: the folder of `.lcpreset` presets. Seeded from the app's bundled Presets the first time the folder is
//  missing; after that this type only reads it (the person drops their own in, like contract templates; Save as Preset
//  adds files through EditPresetWriter). Kit seam S4: the folder and the bundled source are injected (the Mac's
//  `Application Support/LightTable/Presets` and its bundle, the phone's own), so the kit knows neither.
//

import Foundation

public struct EditPresetFolder: Sendable {
    /// Where the presets are read from.
    public var folder: URL
    /// The app's bundled presets, copied in once when `folder` is missing; nil seeds nothing.
    public var bundled: URL?

    public init(folder: URL, bundled: URL?) {
        self.folder = folder
        self.bundled = bundled
    }

    @discardableResult
    public func seedIfMissing() -> Bool { Self.seedIfMissing(folder, from: bundled) }

    public func list() -> EditPresetListing { Self.list(in: folder, seeding: bundled) }

    /// Copies the bundled presets into `folder` only when `folder` does not exist yet. Returns whether it seeded.
    @discardableResult
    public static func seedIfMissing(_ folder: URL, from source: URL?) -> Bool {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: folder.path)) == nil, let source else { return false }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let files = (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for file in files where file.pathExtension.lowercased() == EditPresetLibrary.fileExtension {
                try fm.copyItem(at: file, to: folder.appending(path: file.lastPathComponent))
            }
            return true
        } catch {
            return false
        }
    }

    /// The presets in `folder`, after seeding it if it is missing. Read only.
    public static func list(in folder: URL, seeding source: URL?) -> EditPresetListing {
        seedIfMissing(folder, from: source)
        return EditPresetLibrary.read(folder: folder)
    }
}
