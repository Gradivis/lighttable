//
//  BatchDelete.swift
//  LightTable
//
//  Alpha 37: the Batch delete run (docs/PHOTOSHOOT.md). Originals flagged for deletion on a
//  photoshoot's screen are listed across every photoshoot, with their sidecars; only once the person confirms are they
//  moved to the Trash, never removed. Only a photoshoot's own working copy (originals and sidecars) is ever touched:
//  any path outside it, a symbolic link, a card or a backup destination is refused here, whatever the list says.
//  Nothing is ever made writable to move it. Alpha 49: previews are no longer moved at all; they live in LightTable's
//  own cache (PreviewCache), and the old previews/ folders in a photoshoot's folder are never touched.
//

import Darwin
import Foundation

enum BatchDelete {
    /// Files that travel with an original of the same name or stem in its folder (an editor's settings).
    static let sidecarExtensions: Set<String> = ["xmp", "aae", "pp3", "dop", "on1"]

    struct Item: Identifiable, Equatable {
        let shoot: Photoshoot.ID
        /// The original's path in the working copy, as picks.json and originals.json key it.
        let key: String
        let original: URL
        let sidecars: [URL]
        let warnings: [String]
        /// Why the run would not move it, when one of the rules already refuses it.
        let refusal: String?
        /// Slice 3f: each XMP sidecar's hidden neural patch folder (`NeuralPatchStore.folder(for:)`), which goes to the
        /// Trash after its XMP, never before it.
        var patchFolders: [URL] = []

        var id: String { shoot.path + "\n" + key }
        var companions: [URL] { sidecars + patchFolders }
    }

    struct Group: Identifiable {
        let shoot: Photoshoot
        let items: [Item]
        /// Flagged keys whose file is not in the working copy now: nothing to move, and the flag stays.
        let missing: [String]

        var id: Photoshoot.ID { shoot.id }
        var name: String { shoot.record.name }
    }

    struct Failure: Equatable {
        let path: String
        let reason: String
    }

    struct Outcome: Equatable {
        var moved = 0
        var companions = 0
        var patchFolders = 0
        var failures: [Failure] = []

        /// B5: the result notice's title, which never says something moved when nothing did.
        var title: String { moved > 0 ? DeleteWords.moved : DeleteWords.nothingMoved }

        var summary: String {
            var text = "Moved \(moved) \(moved == 1 ? "file" : "files") to the Trash"
            if companions > 0 { text += ", with \(companions) \(companions == 1 ? "sidecar" : "sidecars")" }
            if patchFolders > 0 { text += " and \(patchFolders) neural patch \(patchFolders == 1 ? "folder" : "folders")" }
            text += "."
            if !failures.isEmpty { text += " \(failures.count) could not be moved." }
            return text
        }
    }

    struct Refused: LocalizedError {
        let errorDescription: String?
    }

    /// Moves one item to the macOS Trash. The tests and the navigation check replace it with a stand-in.
    nonisolated(unsafe) static var trash: (URL) throws -> Void = systemTrash

    static func systemTrash(_ url: URL) throws {
        // The tests must never reach the real Trash on this Mac: they pass a stand-in, and this refuses if one is forgotten.
        if NSClassFromString("XCTestCase") != nil { throw Refused(errorDescription: "the real Trash is never used under the tests") }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    // MARK: The list

    static func plan(_ shoots: [Photoshoot], flags: (Photoshoot) -> Set<String>, picks: (Photoshoot) -> Set<String>,
                     protected: [URL] = []) -> [Group] {
        shoots.compactMap { shoot in
            guard !shoot.isDemo, !shoot.record.photoDumpPath.isEmpty else { return nil }
            let flagged = flags(shoot)
            guard !flagged.isEmpty else { return nil }
            let root = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
            let picked = picks(shoot)
            var finals: [String: String] = [:]
            // FV2: V1 Finals too, and a final named with the photoshoot's name before the stem.
            let prefixes = ExportFileName.shootPrefixes(shoot.record.name).map { $0.lowercased() }.filter { !$0.isEmpty }
            for folder in FinalsVersions.folders(of: shoot.record).reversed() {
                for url in Originals.list(folder.path).files {
                    let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                    finals[stem] = url.lastPathComponent
                    if let prefix = prefixes.first(where: { stem.hasPrefix($0) }) { finals[String(stem.dropFirst(prefix.count))] = url.lastPathComponent }
                }
            }
            var listings: [URL: [String]] = [:]
            var items: [Item] = []
            var missing: [String] = []
            for key in flagged.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let original = root.appending(path: key)
                var info = stat()
                guard lstat(original.path, &info) == 0 else { missing.append(key); continue }
                let folder = original.deletingLastPathComponent()
                if listings[folder] == nil { listings[folder] = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
                let stem = original.deletingPathExtension().lastPathComponent.lowercased()
                let name = original.lastPathComponent.lowercased()
                let sidecars = listings[folder]!.filter { other in
                    let base = (other as NSString).deletingPathExtension.lowercased()
                    return sidecarExtensions.contains((other as NSString).pathExtension.lowercased()) && (base == stem || base == name)
                }.sorted().map { folder.appending(path: $0) } + Companions.derivedNames(of: original.lastPathComponent, in: listings[folder]!).map { folder.appending(path: $0) }
                let patchFolders = sidecars.filter { $0.pathExtension.lowercased() == "xmp" }.map(NeuralPatchStore.folder(for:)).filter(isPlainFolder)
                var warnings: [String] = []
                if picked.contains(key) { warnings.append("Also selected for editing.") }
                if let final = finals[stem] {
                    warnings.append("Finals has \(final), with the same file stem (matched by stem only, it may not come from this original).")
                }
                items.append(Item(shoot: shoot.id, key: key, original: original, sidecars: sidecars, warnings: warnings,
                                  refusal: shoot.record.originalsRelinked ? RelinkWords.readOnlyReason : refusal(original, inside: root, protected: protected),
                                  patchFolders: patchFolders))
            }
            return Group(shoot: shoot, items: items, missing: missing)
        }
    }

    /// The places nothing may ever be moved from: every backup destination in settings (Backup Drive first) and every
    /// backup folder a photoshoot records.
    static func protectedRoots(_ shoots: [Photoshoot], places: StoragePlaces) -> [URL] {
        let destinations = places.backups.flatMap { [$0.root, $0.clientsFolder].compactMap { $0 } }.map { URL(fileURLWithPath: $0.path) }
        // Alpha 51: and every relinked originals location, which is only ever read.
        let relinked = shoots.filter(\.record.originalsRelinked).map { URL(fileURLWithPath: $0.record.photoDumpPath) }
        return destinations + shoots.flatMap(\.record.backups).filter { !$0.path.isEmpty }.map { URL(fileURLWithPath: $0.path) } + relinked
    }

    // MARK: The rules

    private static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func within(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }

    /// A folder itself, not a link to one.
    static func isPlainFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Why `url` may not be moved, or nil when it is a plain file (`folder`: a plain folder, slice 3f's patch folders)
    /// inside `root` by its real path, reached through no link, on no card and in no backup destination.
    static func refusal(_ url: URL, inside root: URL, protected: [URL], place: String = "the photoshoot's RAW Workbench folder",
                        folder: Bool = false) -> String? {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root.standardizedFileURL.path + "/") else { return "outside \(place)" }
        if url.standardizedFileURL.pathComponents.contains(where: { $0.caseInsensitiveCompare("DCIM") == .orderedSame }) {
            return "on a card (a DCIM folder)"
        }
        var info = stat()
        guard lstat(path, &info) == 0 else { return "no longer there" }
        if info.st_mode & S_IFMT == S_IFLNK { return "a symbolic link; links are never followed" }
        guard info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG) else { return folder ? "not a folder" : "not a file" }
        guard let realRoot = real(root.path), let realFolder = real(url.deletingLastPathComponent().path) else { return "its folder can't be reached" }
        guard within(realFolder, realRoot) else { return "reached through a symbolic link that leads out of \(place)" }
        let realPath = realFolder + "/" + url.lastPathComponent
        for folder in protected where within(realPath, real(folder.path) ?? folder.standardizedFileURL.path) {
            return "in a backup destination"
        }
        if (try? URL(fileURLWithPath: realRoot).resourceValues(forKeys: [.volumeIsRemovableKey]).volumeIsRemovable) == true {
            return "on a removable volume, such as a card"
        }
        return nil
    }

    // MARK: The run

    /// Moves every listed item not in `excluding` to the Trash, each checked against the rules again first, with its
    /// sidecars; a failure is listed and the run goes on. Then, per photoshoot, the flags of what went are
    /// cleared and its rows in originals.json are marked removed.
    /// How many originals are marked removed at once, just before they are moved.
    static let markChunk = 5

    static func run(_ groups: [Group], excluding: Set<String>, protected: [URL], trash: (URL) throws -> Void, now: Date = .now,
                    interrupted: (Int) -> Bool = { _ in false }) -> Outcome {
        var outcome = Outcome()
        for group in groups where !group.shoot.isDemo {
            // Alpha 55 review: checked again just before moving: without originals.json nothing could be marked
            // removed, and the next ingest would copy the deleted originals back.
            let wanted = group.items.filter { !excluding.contains($0.id) }
            if let refused = OriginalsIndex.deleteRefusal(name: group.name, in: group.shoot.folder) {
                outcome.failures += wanted.map { Failure(path: $0.key, reason: refused.reason) }
                continue
            }
            let root = URL(fileURLWithPath: group.shoot.record.photoDumpPath, isDirectory: true)
            // Review fix 4: only the items the rules let through are tried; the rest are listed with their reason.
            var movable: [Item] = []
            for item in wanted {
                if let reason = refusal(item.original, inside: root, protected: protected) {
                    outcome.failures.append(Failure(path: item.key, reason: reason))
                } else {
                    movable.append(item)
                }
            }
            // Review fix 4: each few originals are marked removed in originals.json just before their own moves (never
            // the whole photoshoot first), and the mark is taken off at once for any that didn't move. A run ending
            // anywhere (a quit, a crash) leaves at most one chunk marked but not moved, and every reader takes a marked
            // original still in the RAW Workbench as present (OriginalsIndex.healed).
            var removed: [String] = []
            for start in stride(from: 0, to: movable.count, by: markChunk) {
                let chunk = Array(movable[start..<min(start + markChunk, movable.count)])
                do { try OriginalsIndex.markRemoved(chunk.map(\.key), in: group.shoot.folder, now: now) } catch {
                    outcome.failures += movable[start...].map {
                        Failure(path: $0.key, reason: "not moved: \(OriginalsIndex.fileName) couldn't be marked (\(error.localizedDescription))")
                    }
                    break
                }
                var unmoved: [String] = []
                for item in chunk {
                    if let reason = refusal(item.original, inside: root, protected: protected) {
                        outcome.failures.append(Failure(path: item.key, reason: reason))
                        unmoved.append(item.key)
                        continue
                    }
                    do { try trash(item.original) } catch {
                        outcome.failures.append(Failure(path: item.key, reason: error.localizedDescription))
                        unmoved.append(item.key)
                        continue
                    }
                    removed.append(item.key)
                    outcome.moved += 1
                    for url in item.sidecars {
                        let label = "\(item.key): \(url.lastPathComponent)"
                        if let reason = refusal(url, inside: root, protected: protected) {
                            outcome.failures.append(Failure(path: label, reason: reason))
                            continue
                        }
                        do {
                            try trash(url)
                            outcome.companions += 1
                        } catch {
                            outcome.failures.append(Failure(path: label, reason: error.localizedDescription))
                            continue
                        }
                        // Slice 3f: an XMP's neural patch folder follows it (as it is now), so no sidecar is ever left
                        // pointing at patches that went; when this move fails both are still in the Trash or here.
                        let patches = NeuralPatchStore.folder(for: url)
                        guard url.pathExtension.lowercased() == "xmp", isPlainFolder(patches) else { continue }
                        let patchLabel = "\(item.key): \(patches.lastPathComponent)"
                        if let reason = refusal(patches, inside: root, protected: protected, folder: true) {
                            outcome.failures.append(Failure(path: patchLabel, reason: reason))
                            continue
                        }
                        do {
                            try trash(patches)
                            outcome.patchFolders += 1
                        } catch {
                            outcome.failures.append(Failure(path: patchLabel, reason: error.localizedDescription))
                        }
                    }
                    // The tests' stand-in for the run ending here (a quit or a crash): nothing after this point runs.
                    if interrupted(outcome.moved) { return outcome }
                }
                guard !unmoved.isEmpty else { continue }
                do { try OriginalsIndex.markRemoved(unmoved, in: group.shoot.folder, now: now, removed: false) } catch {
                    outcome.failures.append(Failure(path: "\(group.name): \(OriginalsIndex.fileName)", reason: "still marked removed although not moved: \(error.localizedDescription)"))
                }
            }
            guard !removed.isEmpty else { continue }
            do {
                _ = try PhotoshootPicks.flag(Set(removed), flagged: false, in: group.shoot.folder, photoshoot: group.shoot.record.id,
                                             originals: group.shoot.record.photoDumpPath, now: now)
            } catch {
                outcome.failures.append(Failure(path: "\(group.name): \(PhotoshootPicks.fileName)", reason: "flags not cleared: \(error.localizedDescription)"))
            }
            // B5: a deleted original is no longer selected for editing, so it never shows as a missing pick.
            do {
                _ = try PhotoshootPicks.set(Set(removed), picked: false, stage: .editing, in: group.shoot.folder, photoshoot: group.shoot.record.id,
                                            originals: group.shoot.record.photoDumpPath, now: now)
            } catch {
                outcome.failures.append(Failure(path: "\(group.name): \(PhotoshootPicks.fileName)", reason: "picks not cleared: \(error.localizedDescription)"))
            }
        }
        return outcome
    }
}
