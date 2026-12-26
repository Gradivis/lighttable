//
//  TemporaryWorkingFolder.swift
//  LightTable
//
//  Slice 2a (data safety): while a photoshoot's RAW Workbench drive is not connected, a temporary working folder chosen
//  for it takes new ingests, so work can go on. The choice is kept on this Mac, in temporary-working-folders.json beside
//  preferences.json (the photoshoot's own files may be on the missing drive), keyed by the photoshoot's id and written
//  by every JSONFile rule (docs/DATA-COMPATIBILITY.md): versioned, additive, atomic; a file that can't be read or is
//  from a newer LightTable is taken as empty and never written. The temporary copy is self-contained:
//  `<chosen>/<photoshoot folder>/` holds its own originals.json and ingest-run.json, with the files under Originals, so
//  slice 2b can offer to move or merge it across. When the Workbench is back, the photoshoot works there again and the
//  choice stays recorded. Nothing on the Workbench is touched, and nothing is made under a drive that is not connected.
//

import Foundation

enum TemporaryWorkingFolderWords {
    static let name = "The temporary working folder"
    static let demo = "Not for the example photoshoot."
    static let workbenchConnected = "This photoshoot's RAW Workbench folder can be written to now, so there is nothing to stand in for; nothing was done."
    static let ownFolder = "That folder is this photoshoot's own folder or its RAW Workbench folder (or inside or around one), so nothing was done."
    static let otherShoot = "That folder is another photoshoot's folder or its RAW Workbench folder (or inside or around one), so nothing was done."
    static let otherTemporary = "That folder would put this photoshoot's temporary copy in or around another photoshoot's temporary copy, so nothing was done; choose another folder."
    static let alreadyHasCopy = "This photoshoot already has a temporary copy in another folder, which stays where it is until it is moved across, so nothing was done."
    static func unrecorded(_ why: String) -> String { "The choice couldn't be recorded (\(why)), so nothing was done." }
    static func notMade(_ why: String) -> String { "The temporary working folder couldn't be made ready (\(why)), so nothing was imported." }
}

/// The temporary working folder chosen for each photoshoot, on this Mac only. A nil `folder`: held in memory only.
final class TemporaryWorkingFolders: @unchecked Sendable {
    static let version = 1
    static let fileName = "temporary-working-folders.json"
    static let key = "folders"

    struct NotWritable: LocalizedError {
        var errorDescription: String? { "\(TemporaryWorkingFolders.fileName) can't be read or was written by a newer LightTable" }
    }

    let url: URL?
    private let lock = NSLock()
    private var paths: [String: String] = [:]
    private var canWrite = true

    /// False when the file can't be read or is from a newer LightTable: it is then taken as empty and never written.
    var writable: Bool { lock.withLock { canWrite } }

    init(folder: URL?) {
        url = folder?.appending(path: Self.fileName)
        guard let url else { return }
        canWrite = JSONFile.storeWritable(url, current: Self.version)
        guard canWrite, let file = JSONFile.read(url) else { return }
        paths = Self.paths(in: file)
    }

    func folder(for shoot: Photoshoot) -> URL? {
        lock.withLock { paths[shoot.record.id] }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Every recorded choice, by photoshoot id.
    var all: [String: URL] { lock.withLock { paths }.mapValues { URL(fileURLWithPath: $0, isDirectory: true) } }

    func set(_ shoot: Photoshoot, folder: URL) throws { try change(shoot.record.id, to: folder.standardizedFileURL.path) }
    func clear(_ shoot: Photoshoot) throws { try change(shoot.record.id, to: nil) }

    private func change(_ id: String, to path: String?) throws {
        guard writable else { throw NotWritable() }
        guard let url else { return lock.withLock { paths[id] = path } }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var written: [String: String] = [:]
        // Another LightTable may have recorded other photoshoots meanwhile: only this one's entry changes, and keys this
        // version doesn't know are kept.
        try JSONFile.write(url, version: Self.version) { old in
            var out = old
            var map = old[Self.key] as? [String: Any] ?? [:]
            if let path {
                var entry = map[id] as? [String: Any] ?? [:]
                entry["path"] = path
                entry["chosen"] = ISO8601DateFormatter().string(from: .now)
                map[id] = entry
            } else {
                map[id] = nil
            }
            out[Self.key] = map
            written = Self.paths(in: out)
            return out
        }
        lock.withLock { paths = written }
    }

    private static func paths(in file: [String: Any]) -> [String: String] {
        (file[key] as? [String: Any] ?? [:]).compactMapValues { ($0 as? [String: Any])?["path"] as? String }
    }
}

extension Library {
    /// Whether this photoshoot's RAW Workbench folder can't be written to now (its drive not connected, or not the one).
    func workbenchAway(_ shoot: Photoshoot) -> Bool {
        let path = shoot.record.photoDumpPath
        guard !shoot.isDemo, !path.isEmpty, let state = workbenchState(path) else { return false }
        return !state.allowsWriting
    }

    /// `<chosen>/<photoshoot folder>`: where this photoshoot's temporary copy is kept, whether or not it is in use now.
    func temporaryShootFolder(for shoot: Photoshoot) -> URL? {
        temporaryWorkingFolders.folder(for: shoot).map { $0.appending(path: shoot.folder.lastPathComponent, directoryHint: .isDirectory) }
    }

    /// The temporary copy's folder, only while the Workbench is away and the chosen folder is there, on a drive that is connected.
    private func usableTemporaryFolder(_ shoot: Photoshoot) -> URL? {
        guard workbenchAway(shoot), let chosen = temporaryWorkingFolders.folder(for: shoot), PhotoshootPlan.isFolder(chosen),
              VolumeGuard(name: TemporaryWorkingFolderWords.name, probe: volumeProbe, requireLocal: false)
                  .state(of: chosen.path, recorded: nil).allowsWriting else { return nil }
        return temporaryShootFolder(for: shoot)
    }

    /// Where this photoshoot's originals are worked on now: its RAW Workbench folder, or, only while that can't be
    /// written to and a temporary working folder is chosen and there, the temporary copy's Originals.
    func workingFolder(for shoot: Photoshoot) -> URL {
        if let temp = usableTemporaryFolder(shoot) { return temp.appending(path: "Originals", directoryHint: .isDirectory) }
        return shoot.record.photoDumpPath.isEmpty ? shoot.folder : URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
    }

    /// The photoshoot an ingest writes through: itself, or its temporary copy (folder and working copy both inside the
    /// chosen folder, so the copy's index files never go beside the photoshoot's own).
    func workingShoot(for shoot: Photoshoot) -> Photoshoot {
        guard let temp = usableTemporaryFolder(shoot) else { return shoot }
        var record = shoot.record
        record.photoDumpPath = workingFolder(for: shoot).path
        return Photoshoot(folder: temp, record: record)
    }

    /// An ingest job's photoshoot that is a listed photoshoot's temporary copy.
    func isTemporaryCopy(_ shoot: Photoshoot) -> Bool {
        photoshoot(shoot.id) == nil && photoshoots.contains { temporaryShootFolder(for: $0)?.standardizedFileURL == shoot.id }
    }

    /// Makes the temporary copy's folders, inside the chosen folder (which is there), before an ingest; nil when ready.
    func prepareTemporaryCopy(_ working: Photoshoot, of shoot: Photoshoot) -> String? {
        guard working.id != shoot.id else { return nil }
        do {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: working.record.photoDumpPath, isDirectory: true),
                                                    withIntermediateDirectories: true)
            return nil
        } catch { return TemporaryWorkingFolderWords.notMade(error.localizedDescription) }
    }

    /// Files or index rows in this photoshoot's temporary copy, whether or not the Workbench is back.
    func hasTemporaryCopy(for shoot: Photoshoot) -> Bool {
        guard let folder = temporaryShootFolder(for: shoot) else { return false }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Originals").path)) ?? []
        if names.contains(where: { !$0.hasPrefix(".") }) { return true }
        // An index that can't be read is not taken as empty.
        return OriginalsIndex.readChecked(in: folder).map { !$0.isEmpty } ?? true
    }

    /// Slice 2a-UI-2: the photoshoot whose originals the photoshoot screen lists. While the Workbench is away and the
    /// temporary copy has files and is there, the copy (shown read-only); otherwise the photoshoot itself, which lists its
    /// own folder or, with that unreachable, the preview cache's offline listing.
    func listedShoot(for shoot: Photoshoot) -> Photoshoot {
        guard workbenchAway(shoot), hasTemporaryCopy(for: shoot) else { return shoot }
        return workingShoot(for: shoot)
    }

    /// Whether the photoshoot screen is showing the temporary copy, read-only, in place of the photoshoot's own originals.
    func listsTemporaryCopy(_ shoot: Photoshoot) -> Bool { listedShoot(for: shoot).id != shoot.id }

    /// Why `folder` can't be this photoshoot's temporary working folder, in one sentence, or nil.
    func temporaryWorkingFolderRefusal(_ shoot: Photoshoot, folder: URL) -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo else { return TemporaryWorkingFolderWords.demo }
        guard workbenchAway(shoot) else { return TemporaryWorkingFolderWords.workbenchConnected }
        let others = photoshoots.filter { $0.id != shoot.id }
        let guarded = AlternateBackup.Guarded(
            own: [shoot.folder.path, shoot.record.photoDumpPath],
            otherShoots: others.flatMap { [$0.folder.path, $0.record.photoDumpPath] },
            vault: places.photographyVault?.path,
            workbench: places.rawWorkbench?.path,
            destinations: places.backups.compactMap { $0.root?.url.path },
            probe: volumeProbe)
        if let refusal = guarded.refusal(folder) {
            if refusal == AlternateBackupWords.ownFolder { return TemporaryWorkingFolderWords.ownFolder }
            if refusal == AlternateBackupWords.otherShoot { return TemporaryWorkingFolderWords.otherShoot }
            return refusal
        }
        let mine = folder.appending(path: shoot.folder.lastPathComponent, directoryHint: .isDirectory).path
        if others.contains(where: { o in temporaryShootFolder(for: o).map { AlternateBackup.overlaps(mine, $0.path) } ?? false }) {
            return TemporaryWorkingFolderWords.otherTemporary
        }
        if let recorded = temporaryWorkingFolders.folder(for: shoot), recorded.standardizedFileURL.path != folder.standardizedFileURL.path,
           hasTemporaryCopy(for: shoot) {
            return TemporaryWorkingFolderWords.alreadyHasCopy
        }
        return nil
    }

    /// Records `folder` as this photoshoot's temporary working folder; nil when recorded, else the one sentence why not.
    /// Nothing is made in the folder until something is ingested.
    @discardableResult
    func chooseTemporaryWorkingFolder(_ shoot: Photoshoot, folder: URL) -> String? {
        if let refusal = temporaryWorkingFolderRefusal(shoot, folder: folder) { return refusal }
        do { try temporaryWorkingFolders.set(photoshoot(shoot.id) ?? shoot, folder: folder) } catch {
            return TemporaryWorkingFolderWords.unrecorded(error.localizedDescription)
        }
        return nil
    }
}
