//
//  FolderScan.swift
//  LightTable
//
//  Reads a Finals folder's tree, never writing to it. Every subfolder that holds photos becomes a set (a tab in the
//  gallery), labelled by its path within the folder, so the folder tree maps straight to the tab structure. Photos
//  directly in the folder are loose; when there are both loose photos and sets, an "All" tab shows everything.
//

import Foundation
import UniformTypeIdentifiers

/// A photo in a Finals folder. Its path within the folder is its identity and its key in the sidecar.
struct Photo: Identifiable, Hashable {
    let url: URL
    /// "Ceremony/IMG_0142.jpg", or just the file name for a loose photo.
    let id: String

    var name: String { url.lastPathComponent }
    /// The set it belongs to: its folder's path within the Finals folder, "" when loose.
    var set: String { (id as NSString).deletingLastPathComponent }
}

/// A tab in the gallery. `key` nil is the "All" tab.
struct PhotoSet: Identifiable, Hashable {
    let key: String?
    let label: String
    var id: String { key ?? "\u{0}all" }

    static let all = PhotoSet(key: nil, label: "All")

    func contains(_ photo: Photo) -> Bool { key.map { photo.set == $0 } ?? true }
}

enum FolderScan {
    /// RAF1: camera RAW too (`.rawImage`: RAF, CR2, CR3, NEF, ARW, DNG, …).
    static let types: [UTType] = [.jpeg, .png, .heic, .heif, .tiff, .webP, .rawImage]

    /// Every photo under `folder`, loose ones first, then set by set, each by name as Finder sorts it.
    static func photos(in folder: URL) -> [Photo] {
        let keys: [URLResourceKey] = [.contentTypeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                          options: [.skipsPackageDescendants]) else { return [] }
        // The walker may hand back paths with symlinks resolved (/var → /private/var), so either spelling can prefix them.
        var resolved = folder.path
        if let real = realpath(folder.path, nil) {
            resolved = String(cString: real)
            free(real)
        }
        let bases = Set([folder.path, resolved]).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        var found: [Photo] = []
        for url in DotNamed.visible(walker) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let type = values.contentType, types.contains(where: type.conforms(to:)),
                  !LightCraft.isSuperDenoiseDerived(url),
                  let base = bases.first(where: url.path.hasPrefix) else { continue }
            found.append(Photo(url: url, id: String(url.path.dropFirst(base.count))))
        }
        // A RAW beside a non-RAW of the same name is that photo's source (RAW+JPEG, or the final made from it, alpha 45):
        // the gallery shows the one photo once, as the non-RAW.
        let stem = { (photo: Photo) in (photo.id as NSString).deletingPathExtension.lowercased() }
        let made = Set(found.filter { !LightCraft.isRaw($0.url) }.map(stem))
        found.removeAll { LightCraft.isRaw($0.url) && made.contains(stem($0)) }
        return found.sorted { a, b in
            if a.set != b.set {
                if a.set.isEmpty || b.set.isEmpty { return a.set.isEmpty }
                return a.set.localizedStandardCompare(b.set) == .orderedAscending
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The tabs for these photos: one per subfolder holding photos, plus "All" first when some photos are loose.
    /// A folder with no subfolders has a single unnamed set and shows no tabs.
    static func sets(of photos: [Photo]) -> [PhotoSet] {
        var keys: [String] = []
        var seen = Set<String>()
        var loose = false
        for photo in photos {
            if photo.set.isEmpty { loose = true } else if seen.insert(photo.set).inserted { keys.append(photo.set) }
        }
        keys.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        let sets = keys.map { PhotoSet(key: $0, label: $0.replacingOccurrences(of: "/", with: " / ")) }
        if sets.isEmpty { return [.all] }
        return loose ? [.all] + sets : sets
    }
}
