//
//  SettingsLocation.swift
//  LightTable
//
//  Alpha 59: where the settings that describe the work live: personas.json (personas,
//  their categories, branding and web servers) and each persona's images in Personas/<id>/. On this Mac (Application
//  Support, as every alpha before) until he chooses a folder in iCloud Drive; that choice is this Mac's own, kept in its
//  preferences (preferences.json since the combined pass) as a path relative to iCloud Drive's root, so it survives a
//  different home folder. places.json (backup
//  destinations, the RAW Workbench, LightCraft), the registered folders, window state and caches stay on this Mac.
//  Copying is copy-only: nothing on this Mac is changed or removed, and nothing already in the iCloud folder is
//  written over.
//

import Foundation

/// This Mac's choice of iCloud folder, relative to iCloud Drive's root; nil while the settings are on this Mac.
struct SettingsPointer {
    var get: () -> String?
    var set: (String) -> Void

    static let defaultsKey = "settingsICloudPath"

    /// Combined pass A: in preferences.json, so a Debug and a Release build read the same choice.
    static let standard = store(.shared)

    static func store(_ preferences: PreferencesStore) -> SettingsPointer {
        SettingsPointer(get: { preferences.string(defaultsKey) }, set: { preferences.set($0, forKey: defaultsKey) })
    }

    /// Held in memory only, for tests, which must never touch the preferences.
    static func memory(_ initial: String? = nil) -> SettingsPointer {
        final class Box { var value: String? }
        let box = Box()
        box.value = initial
        return SettingsPointer(get: { box.value }, set: { box.value = $0 })
    }
}

struct SettingsLocation {
    /// iCloud Drive's root on this Mac.
    static let standardICloudRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)

    static let noticeTitle = "Your settings"

    let local: URL
    var iCloudRoot = SettingsLocation.standardICloudRoot
    var pointer = SettingsPointer.standard

    /// Where the settings are read from at launch, whether that is the iCloud folder, and the one notice to show.
    struct Start: Equatable {
        let folder: URL
        let iCloud: Bool
        let notice: String?
        /// Review fix: the chosen iCloud folder while its personas.json can't be found; this Mac's copy is then only
        /// read, never written, until it appears.
        var pending: URL? = nil
    }

    static let paused = "Your settings are in iCloud Drive, which isn't available right now. Changes are paused until it is."

    enum CopyOutcome: Equatable {
        case copied
        /// The iCloud folder already held the same settings: used as they are, nothing written.
        case alreadyThere
        case refused(String)
    }

    static let fileName = "personas.json"
    static let imagesFolder = "Personas"

    func folder(for relative: String) -> URL {
        relative.isEmpty ? iCloudRoot : iCloudRoot.appending(path: relative, directoryHint: .isDirectory)
    }

    /// The iCloud folder once chosen, while its personas.json is there (or evicted, and so waited for as alpha 55
    /// does); otherwise this Mac's, with one notice when a chosen folder has no settings in it, and nothing written.
    func start() -> Start {
        guard let relative = pointer.get() else { return Start(folder: local, iCloud: false, notice: nil) }
        let folder = folder(for: relative)
        let file = folder.appending(path: Self.fileName)
        if Self.isUsable(relative), JSONFile.isEvicted(file) || FileManager.default.fileExists(atPath: file.path) {
            return Start(folder: folder, iCloud: true, notice: nil)
        }
        return Start(folder: local, iCloud: false, notice: Self.missing(relative), pending: Self.isUsable(relative) ? folder : nil)
    }

    static func missing(_ relative: String) -> String {
        "Your settings were not found in \u{201C}\(relative.isEmpty ? "iCloud Drive" : "iCloud Drive/" + relative)\u{201D}, so LightTable is showing the copy on this Mac and changes are paused until it is back."
    }

    /// A relative path that stays inside iCloud Drive (a hand edit could name `..`).
    private static func isUsable(_ relative: String) -> Bool {
        !relative.hasPrefix("/") && !relative.split(separator: "/").contains("..")
    }

    /// `url`'s path inside `root`, or nil when it is not inside it. "" is the root itself.
    static func relativePath(of url: URL, under root: URL) -> String? {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        if path == base { return "" }
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    struct Exists: Error {}

    /// Copies personas.json, every image in Personas/ and (alpha 60) archive.json from this Mac into `destination`, a folder in iCloud Drive,
    /// and records the choice. Copy-only: this Mac's files are only read; a file already in `destination` is never
    /// written over (the same one is used as it is, a different one, or one still downloading, refuses the whole copy
    /// before anything is copied). The images go first and personas.json last, so a copy cut short never counts as
    /// settings at launch.
    func copy(to destination: URL) -> CopyOutcome {
        let fm = FileManager.default
        guard let relative = Self.relativePath(of: destination, under: iCloudRoot) else {
            return .refused("Choose a folder inside iCloud Drive; nothing was copied.")
        }
        let target = folder(for: relative)
        let source = local.appending(path: Self.fileName)
        if JSONFile.isBlank(source) { return .refused("There are no settings on this Mac to copy yet, so nothing was copied.") }
        guard let settings = JSONFile.read(source), JSONFile.storeWritable(source, current: PersonaRegistry.version) else {
            return .refused("The settings on this Mac can't be read, or a newer LightTable wrote them, so nothing was copied.")
        }

        var images: [String] = []
        let imagesRoot = local.appending(path: Self.imagesFolder, directoryHint: .isDirectory)
        if let walk = fm.enumerator(at: imagesRoot, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                guard let inside = Self.relativePath(of: url, under: local) else { continue }
                images.append(inside)
            }
        }

        // Alpha 60 review fix: archive.json (what Archive hides) goes with the settings, under personas.json's rules.
        let archiveName = PhotoshootArchive.fileName
        var archive: [String: Any]?
        if !JSONFile.isBlank(local.appending(path: archiveName)) {
            guard let read = JSONFile.read(local.appending(path: archiveName)),
                  JSONFile.refusal(read, name: archiveName, current: PhotoshootArchive.version) == nil else {
                return .refused("The list of archived photoshoots on this Mac (archive.json) can't be read, or a newer LightTable wrote it, so nothing was copied.")
            }
            archive = read
        }

        var toCopy: [String] = []
        for name in images + (archive == nil ? [] : [archiveName]) + [Self.fileName] {
            let there = target.appending(path: name)
            if JSONFile.stillDownloading(there) {
                return .refused(Self.refusal(name, "is still downloading from iCloud, so nothing was copied; try again in a moment"))
            }
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: there.path, isDirectory: &isFolder) else { toCopy.append(name); continue }
            let same: Bool
            if isFolder.boolValue {
                same = false
            } else if name == Self.fileName {
                same = JSONFile.read(there).map { NSDictionary(dictionary: $0).isEqual(to: settings) } ?? false
            } else if name == archiveName, let archive {
                same = JSONFile.read(there).map { NSDictionary(dictionary: $0).isEqual(to: archive) } ?? false
            } else {
                same = (try? Data(contentsOf: there)) == (try? Data(contentsOf: local.appending(path: name)))
            }
            if !same {
                return .refused(Self.refusal(name, "in that iCloud Drive folder is different from the one on this Mac, so nothing was copied and LightTable keeps using the settings on this Mac"))
            }
        }

        do {
            for name in toCopy where name != Self.fileName && name != archiveName {
                let there = target.appending(path: name)
                try fm.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
                // copyItem never replaces a file that is there.
                try fm.copyItem(at: local.appending(path: name), to: there)
            }
            // Before personas.json, so a copy cut short never counts as settings without it.
            if toCopy.contains(archiveName), let archive {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try JSONFile.write(target.appending(path: archiveName), version: PhotoshootArchive.version) { old in
                    guard old.isEmpty else { throw Exists() }
                    return archive
                }
            }
            if toCopy.contains(Self.fileName) {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try JSONFile.write(target.appending(path: Self.fileName), version: PersonaRegistry.version) { old in
                    // Something arrived after the check: never merged into or written over.
                    guard old.isEmpty else { throw Exists() }
                    return settings
                }
            }
        } catch {
            return .refused("The settings could not be copied to iCloud Drive (\(error.localizedDescription)), so LightTable keeps using the settings on this Mac.")
        }
        pointer.set(relative)
        return toCopy.contains(Self.fileName) ? .copied : .alreadyThere
    }

    /// One sentence naming the file.
    private static func refusal(_ name: String, _ rest: String) -> String { "\(name) \(rest)." }
}
