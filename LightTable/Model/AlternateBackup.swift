//
//  AlternateBackup.swift
//  LightTable
//
//  Slice 3 (data safety, alpha 99): while the Photography Vault is not connected, or the drive at its place is not the
//  Vault, the photoshoot says so at its top and offers "Select a different backup location". The chosen folder backs
//  up this photoshoot's originals only, through the same BackupJob (each file copied, read back and checked against its
//  recorded checksum; nothing there replaced or deleted; what is verified there not copied again). The choice is kept in
//  the photoshoot's backups.json as its own destination, marked `alternateFor`, so it can be reconciled with the Vault
//  later. The Vault setting, the destinations in Settings and every other photoshoot are left as they are. Clean Up never
//  counts it: it looks only at the destinations set up in Settings.
//

import Foundation

enum AlternateBackupWords {
    static let button = "Select a different backup location"
    static let help = "Back up this photoshoot's originals to another folder for now, each copy read back and checked. The Photography Vault setting and other photoshoots are not changed."
    static let name = "The chosen backup location"
    static let pickerMessage = "Choose a folder to back up this photoshoot's originals to while the Photography Vault can't be used. Nothing already there is replaced or deleted."
    static let prompt = "Back Up Here"
    static let backingUp = "Backing up this photoshoot to the chosen location"
    static let ownFolder = "That folder is this photoshoot's own folder or its originals' folder (or inside or around one), so it can't hold their backup; nothing was done."
    static let notConnected = "That folder is on a drive that is not connected, so nothing was done."
    static let standIn = "That folder is not on a drive of its own, though its path says it should be, so nothing was done."
    static let isVault = "That folder is the Photography Vault's own place, so nothing was done; choose a folder somewhere else."
    static let notFolder = "That folder can't be found, so nothing was done."
    static let notWritable = "That folder can't be written to, so nothing was done."
    static let otherShoot = "That folder is another photoshoot's folder or its originals' folder (or inside or around one), so it can't hold this backup; nothing was done."
    static let workbench = "That folder is the RAW Workbench (or inside or around it), so nothing was done; choose a folder somewhere else."
    static let otherDestination = "That folder is a backup destination set up in Settings (or inside or around one), so nothing was done; choose a folder somewhere else."
    static func unrecorded(_ why: String) -> String { "The choice couldn't be recorded in backups.json (\(why)), so nothing was backed up." }
}

enum AlternateBackup {
    static let idPrefix = "alternate:"
    static func destinationID(for folder: URL) -> String { idPrefix + folder.standardizedFileURL.path }

    /// A folder chosen for one photoshoot while the Vault couldn't be used. It is recorded in backups.json only, never in
    /// photoshoot.json, and never counts as the photoshoot being backed up or as a place to relink to (older builds and
    /// hand-written entries included).
    static func isAlternate(_ destinationID: String) -> Bool { destinationID.hasPrefix(idPrefix) }

    /// What the chosen folder must keep clear of, gathered on the main actor and checked off it.
    struct Guarded: @unchecked Sendable {
        var own: [String]
        var otherShoots: [String]
        var vault: String?
        var workbench: String?
        var destinations: [String]
        var probe: VolumeProbe

        func refusal(_ folder: URL) -> String? {
            let chosen = folder.path
            func hits(_ paths: [String]) -> Bool { paths.contains { !$0.isEmpty && AlternateBackup.overlaps(chosen, $0) } }
            if hits(own) { return AlternateBackupWords.ownFolder }
            switch VolumeGuard(name: AlternateBackupWords.name, probe: probe, requireLocal: false).state(of: chosen, recorded: nil) {
            case .notConnected: return AlternateBackupWords.notConnected
            case .wrongVolume: return AlternateBackupWords.standIn
            default: break
            }
            if hits([vault].compactMap { $0 }) { return AlternateBackupWords.isVault }
            if hits(otherShoots) { return AlternateBackupWords.otherShoot }
            if hits([workbench].compactMap { $0 }) { return AlternateBackupWords.workbench }
            if hits(destinations) { return AlternateBackupWords.otherDestination }
            guard PhotoshootPlan.isFolder(folder) else { return AlternateBackupWords.notFolder }
            guard FileManager.default.isWritableFile(atPath: chosen) else { return AlternateBackupWords.notWritable }
            return nil
        }
    }

    /// Kept to this one photoshoot and never saved in Settings: `<chosen>/<photoshoot>/Originals`, through Backup.target
    /// with the chosen folder standing as the persona folder (so it must be there already; only the photoshoot's own
    /// folder and its Originals are made).
    static func destination(for folder: URL) -> BackupDestination {
        BackupDestination(id: destinationID(for: folder), name: AlternateBackupWords.name,
                          root: FolderRef(folder.deletingLastPathComponent()), enabled: true)
    }

    /// The same folder, one inside the other, or one around the other (links resolved).
    static func overlaps(_ a: String, _ b: String) -> Bool {
        func real(_ p: String) -> String {
            // Links are resolved on the deepest folder that exists and what is not there yet is added as written, so a path
            // that exists and one beneath it that does not are written the same way (a bare resolve treats them differently).
            var url = URL(fileURLWithPath: p).standardizedFileURL
            var tail: [String] = []
            while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
                tail.insert(url.lastPathComponent, at: 0)
                url = url.deletingLastPathComponent()
            }
            var s = url.resolvingSymlinksInPath().path
            for part in tail { s += (s.hasSuffix("/") ? "" : "/") + part }
            return s.hasSuffix("/") ? s : s + "/"
        }
        let (x, y) = (real(a), real(b))
        return x.hasPrefix(y) || y.hasPrefix(x)
    }
}

extension Library {
    /// The line at the top of the photoshoot while the Vault is set up but can't be written to, else nil.
    func vaultBanner(for shoot: Photoshoot) -> String? {
        guard !shoot.isDemo, let state = vaultState, !state.allowsWriting else { return nil }
        return PhotographyVault.guarding(volumeProbe).line(state)
    }

    /// A backup to a chosen folder running on this photoshoot, or being checked and recorded before it starts. Every
    /// busy check that looks at `backupJobs` also asks this, since the alternate job is kept apart from them.
    func alternateBackupRunning(for id: Photoshoot.ID) -> Bool {
        alternateBackupJobs[id]?.running == true || alternateBackupStarting.contains(id)
    }

    var anyAlternateBackupRunning: Bool {
        alternateBackupJobs.values.contains(where: \.running) || !alternateBackupStarting.isEmpty
    }

    /// Why this photoshoot can't be backed up to `folder` now, in one sentence, or nil.
    func alternateBackupRefusal(_ shoot: Photoshoot, folder: URL) -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        return alternateStateRefusal(shoot) ?? alternateGuarded(shoot).refusal(folder)
    }

    /// The refusals that come from LightTable's own state, said before the folder is looked at.
    private func alternateStateRefusal(_ shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        if shoot.record.originalsRelinked { return BackupWords.relinked }
        if let refusal = workbenchRefusal(shoot.record.photoDumpPath) { return refusal }
        if ingestJobs[shoot.id]?.running == true { return VaultBackupWords.ingesting }
        if cleanupActive(for: shoot) { return CleanupWords.inProgress }
        // An ordinary backup (running or queued), a Resume, a Vault copy, or another alternate run.
        if photoshootBusy(shoot.folder) { return VaultBackupWords.running }
        return nil
    }

    private func alternateGuarded(_ shoot: Photoshoot) -> AlternateBackup.Guarded {
        let others = photoshoots.filter { $0.id != shoot.id }
        return AlternateBackup.Guarded(
            own: [shoot.folder.path, shoot.record.photoDumpPath],
            otherShoots: others.flatMap { [$0.folder.path, $0.record.photoDumpPath] },
            vault: places.photographyVault?.path,
            workbench: places.rawWorkbench?.path,
            destinations: places.backups.compactMap { $0.root?.url.path },
            probe: volumeProbe)
    }

    /// Starts backing this photoshoot up to `folder`. The folder checks and the backups.json write run off the main
    /// thread; nil when started, else the one sentence why not, which is also kept as its notice. The choice is recorded
    /// in backups.json before anything is copied.
    @discardableResult
    func backUpElsewhere(_ shoot: Photoshoot, to folder: URL, seams: BackupSeams = BackupSeams()) async -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        func say(_ sentence: String) -> String {
            alternateBackupNotices[shoot.id] = sentence
            return sentence
        }
        if let refusal = alternateStateRefusal(shoot) { return say(refusal) }
        let guarded = alternateGuarded(shoot)
        let d = AlternateBackup.destination(for: folder)
        let persona = folder.lastPathComponent
        alternateBackupStarting.insert(shoot.id)
        let problem = await Task.detached(priority: .userInitiated) { () -> String? in
            if let refusal = guarded.refusal(folder) { return refusal }
            // Checked before the choice is recorded, so a same-named folder that is not this photoshoot's is never adopted.
            let target = Backup.target(for: shoot, destination: d, personaFolder: persona, clientFolder: nil, seams: seams)
            if let problem = target.problem { return problem }
            let file = BackupIndex.read(in: shoot.folder)
            if file.newer { return BackupWords.newerIndex }
            guard file.destinations[d.id]?.alternateFor == nil else { return nil }
            do {
                try BackupIndex.write(BackupIndex.Destination(path: target.originals.path, alternateFor: PhotographyVault.destinationID),
                                      id: d.id, in: shoot.folder, photoshoot: shoot.record.id)
            } catch { return AlternateBackupWords.unrecorded(error.localizedDescription) }
            return nil
        }.value
        alternateBackupStarting.remove(shoot.id)
        if let problem { return say(problem) }
        // Whatever started while the folder was checked goes first; the recorded choice on its own copies nothing.
        if let refusal = alternateStateRefusal(photoshoot(shoot.id) ?? shoot) { return say(refusal) }
        let job = BackupJob(shoot: shoot, destination: d)
        job.seams = seams
        job.onEnd = { [weak self] job in self?.alternateBackupNotices[job.shoot.id] = job.result?.lines.joined(separator: " ") }
        alternateBackupJobs[shoot.id] = job
        alternateBackupNotices[shoot.id] = nil
        job.start(personaFolder: persona, clientFolder: nil)
        return nil
    }

    func alternateBackupJob(for shoot: Photoshoot) -> BackupJob? { alternateBackupJobs[shoot.id] }
    func alternateBackupNotice(for shoot: Photoshoot) -> String? { alternateBackupNotices[shoot.id] }
    /// Stop keeps every file already verified; the next run carries on from there.
    func stopAlternateBackup(_ shoot: Photoshoot) { alternateBackupJobs[shoot.id]?.stop() }
}
