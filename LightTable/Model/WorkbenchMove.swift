//
//  WorkbenchMove.swift
//  LightTable
//
//  Alpha 63: the RAW Workbench's drive, from the Library's side (the status, the refusal
//  every write to a RAW Workbench folder checks first), and Move RAW Workbench to…: after the user has moved his files
//  himself, every record that names a folder under the old location is pointed at the same folder under the new one.
//  Nothing is moved, copied or deleted; each photoshoot is checked as Relocate Originals checks it, and one that fails
//  the check keeps its record exactly as it was.
//

import Foundation

/// What Move RAW Workbench to… would change, worked out before anything is.
struct WorkbenchMovePlan {
    struct PhotoshootRow: Identifiable {
        let shoot: Photoshoot
        let name: String
        let check: RelocateCheck
        var id: URL { shoot.folder }
        var newPath: String { check.newFolder.path }
    }

    struct FolderRow: Identifiable, Equatable {
        /// A persona's id, or nil for the Clients folder for the RAW Workbench.
        let persona: String?
        let label: String
        let old: String
        let new: URL
        var id: String { persona ?? "clients" }
    }

    let oldRoot: String
    let newRoot: URL
    var photoshoots: [PhotoshootRow] = []
    var folders: [FolderRow] = []
    /// Why the move can't be made at all, or nil.
    var refusal: String?

    var passing: [PhotoshootRow] { photoshoots.filter(\.check.canApply) }
    var skipped: [PhotoshootRow] { photoshoots.filter { !$0.check.canApply } }

    /// `path` moved from under `oldRoot` to under `newRoot`, or nil when it is not under `oldRoot`.
    static func moved(_ path: String, from oldRoot: String, to newRoot: URL) -> URL? {
        let p = VolumeGuard.clean(path), base = VolumeGuard.clean(oldRoot)
        if p == base { return newRoot }
        guard p.hasPrefix(base + "/") else { return nil }
        return newRoot.appending(path: String(p.dropFirst(base.count + 1)), directoryHint: .isDirectory)
    }

    /// The dry run, off the main thread: reads records and lists folders, writes nothing.
    static func make(oldRoot: String, newRoot: URL, shoots: [(Photoshoot, String)], personas: [Persona], clientsFolder: FolderRef?) -> WorkbenchMovePlan {
        var plan = WorkbenchMovePlan(oldRoot: oldRoot, newRoot: newRoot)
        for (shoot, name) in shoots where !shoot.isDemo {
            guard let new = moved(shoot.record.photoDumpPath, from: oldRoot, to: newRoot) else { continue }
            plan.photoshoots.append(PhotoshootRow(shoot: shoot, name: name, check: RelocateOriginals.check(shoot, newFolder: new)))
        }
        for p in personas {
            guard let old = p.photoDumpFolder?.path, let new = moved(old, from: oldRoot, to: newRoot) else { continue }
            plan.folders.append(FolderRow(persona: p.id, label: "\(p.name): \(RawWorkbench.personaRow)", old: old, new: new))
        }
        if let old = clientsFolder?.path, let new = moved(old, from: oldRoot, to: newRoot) {
            plan.folders.append(FolderRow(persona: nil, label: "Clients folder for the \(RawWorkbench.name)", old: old, new: new))
        }
        return plan
    }

    /// The lines the confirmation shows, one per record.
    var lines: [String] {
        photoshoots.map { row in
            row.check.canApply ? "\(row.name): \(row.check.oldPath) → \(row.newPath) (\(row.check.found) of \(row.check.recorded) originals found)"
                : "\(row.name): skipped, stays as it is. \(row.check.problem ?? "")"
        } + folders.map { "\($0.label): \($0.old) → \($0.new.path)" }
    }
}

enum WorkbenchMoveWords {
    static let action = "Move RAW Workbench to…"
    static let busy = "Something is running (an import, a backup, a clean up or a batch delete), so nothing was changed. Try again when it has finished."
    static let same = "That is the RAW Workbench location already, so nothing was changed."
    static let notSet = "No RAW Workbench location is set, so there is nothing to move."
    static let note = "Only LightTable's records change: no file is moved, copied, renamed or deleted. Move the files yourself first."
}

extension Library {
    var workbenchGuard: VolumeGuard { VolumeGuard(name: RawWorkbench.name, probe: volumeProbe) }

    /// The recorded UUID that applies to `path`: the location's, when `path` is on the same drive.
    private func recordedUUID(for path: String) -> String? {
        guard let location = places.rawWorkbench?.path, let root = workbenchGuard.volumeRoot(of: path),
              workbenchGuard.volumeRoot(of: location) == root else { return nil }
        return places.rawWorkbenchVolumeUUID
    }

    /// Why nothing may be written to this RAW Workbench folder now, or nil.
    func workbenchRefusal(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        return workbenchGuard.refusal(path, recorded: recordedUUID(for: path))
    }

    /// The state of the RAW Workbench location (or of `path`, a photoshoot's folder), nil when there is none.
    func workbenchState(_ path: String? = nil) -> VolumeState? {
        guard let path = path ?? places.rawWorkbench?.path, !path.isEmpty else { return nil }
        return workbenchGuard.state(of: path, recorded: recordedUUID(for: path))
    }

    var anyJobRunning: Bool {
        batchDeleteRunning || photoshoots.contains { photoshootBusy($0.folder) }
            || ingestJobs.values.contains(where: \.running) || cleanupJobs.values.contains(where: \.active)
            || backupJobs.values.contains(where: \.running) || anyAlternateBackupRunning
    }

    /// The dry run for Move RAW Workbench to…; nothing is written.
    func workbenchMovePlan(to newRoot: URL) async -> WorkbenchMovePlan {
        guard let old = places.rawWorkbench?.path else { return WorkbenchMovePlan(oldRoot: "", newRoot: newRoot, refusal: WorkbenchMoveWords.notSet) }
        if let refusal = moveRefusal(old: old, new: newRoot) { return WorkbenchMovePlan(oldRoot: old, newRoot: newRoot, refusal: refusal) }
        let shoots = photoshoots.map { ($0, summary(of: $0).name) }
        let (personas, clients) = (personas.personas, places.photoDumpClientsFolder)
        return await Task.detached(priority: .userInitiated) {
            WorkbenchMovePlan.make(oldRoot: old, newRoot: newRoot, shoots: shoots, personas: personas, clientsFolder: clients)
        }.value
    }

    private func moveRefusal(old: String, new: URL) -> String? {
        if anyJobRunning { return WorkbenchMoveWords.busy }
        if VolumeGuard.clean(old) == VolumeGuard.clean(new.path) { return WorkbenchMoveWords.same }
        if let refusal = RawWorkbench.refusal(new) { return refusal }
        if workbenchGuard.state(of: new.path, recorded: nil) == .notConnected || !PhotoshootPlan.isFolder(new) {
            return "The new place isn't there or its drive is not connected, so nothing was changed."
        }
        return workbenchGuard.refusal(new.path, recorded: nil)
    }

    /// Applies a checked plan: each passing photoshoot (after a copy of its photoshoot.json), the personas' and the
    /// Clients folder, then the location and its drive's UUID. Returns the lines to show; nil entries mean done.
    func applyWorkbenchMove(_ plan: WorkbenchMovePlan) -> [String] {
        if let refusal = plan.refusal { return [refusal] }
        if let refusal = moveRefusal(old: plan.oldRoot, new: plan.newRoot) { return [refusal] }
        guard places.rawWorkbench.map({ VolumeGuard.clean($0.path) }) == VolumeGuard.clean(plan.oldRoot) else {
            return ["The RAW Workbench location changed since the check, so nothing was changed. Check again."]
        }
        var out: [String] = []
        for row in plan.photoshoots {
            guard row.check.canApply else { out.append("\(row.name): skipped. \(row.check.problem ?? "")"); continue }
            if let problem = RelocateOriginals.apply(row.check, to: row.shoot) { out.append("\(row.name): not changed. \(problem)") }
        }
        for row in plan.folders {
            if let id = row.persona {
                guard var p = personas.persona(id), p.photoDumpFolder?.path == row.old else { continue }
                p.photoDumpFolder = FolderRef(row.new)
                personas.update(p)
            } else if places.photoDumpClientsFolder?.path == row.old, let problem = places.setPhotoDumpClientsFolder(row.new) {
                out.append("Clients folder for the \(RawWorkbench.name): not changed. \(problem)")
            }
        }
        if let problem = places.setRawWorkbench(plan.newRoot, probe: volumeProbe) { out.append(problem) }
        reloadPhotoshoots()
        return out
    }
}

/// Slice H: the Photography Vault, the long-term backup drive. Any folder or drive can be it (a stand-in under another
/// name while testing); "Photography Vault" is only its name in the wording.
enum PhotographyVault {
    static let name = "Photography Vault"
    static let destinationID = "photography-vault"
    /// Where a connected drive of that name is mounted; nil when none is.
    static var mounted: URL? {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: .skipHiddenVolumes)?
            .first { (try? $0.resourceValues(forKeys: [.volumeNameKey]).volumeName) == name }
    }
    static func guarding(_ probe: VolumeProbe) -> VolumeGuard { VolumeGuard(name: name, probe: probe) }
}

extension Library {
    /// Why nothing may be written to backup destination `d` now, or nil. Only the Vault is checked; the backup drive and
    /// every other destination behave exactly as before. `recording` false (verify_photoshoot, which only reads): the
    /// same answer, but a drive seen at the Vault's path with no UUID recorded yet is not recorded as the Vault.
    func destinationRefusal(_ d: BackupDestination, recording: Bool = true) -> String? {
        guard d.id == PhotographyVault.destinationID, let path = d.root?.path else { return nil }
        if recording { places.confirmPhotographyVault(probe: volumeProbe) }
        return PhotographyVault.guarding(volumeProbe).refusal(path, recorded: places.photographyVaultVolumeUUID)
    }

    /// The Vault's state, nil while none is set.
    var vaultState: VolumeState? {
        places.photographyVault.map { PhotographyVault.guarding(volumeProbe).state(of: $0.path, recorded: places.photographyVaultVolumeUUID) }
    }

    /// For a destination's row where a backup is offered: the Vault's line while it can't be written to, else nil.
    func destinationLine(_ d: BackupDestination) -> String? {
        guard d.id == PhotographyVault.destinationID, let state = vaultState, !state.allowsWriting else { return nil }
        return PhotographyVault.guarding(volumeProbe).line(state)
    }
}

extension Library {
    /// Review fix: why Clean Up may not verify against `d` now, or nil. The Vault: the full check. Any other
    /// destination (Backup Drive may be a network drive): only that a plain folder is not standing in for its drive; an
    /// absent one is left to Clean Up's own offline sentence.
    func cleanupDestinationRefusal(_ d: BackupDestination, recording: Bool = true) -> String? {
        if d.id == PhotographyVault.destinationID { return destinationRefusal(d, recording: recording) }
        guard let path = d.root?.path else { return nil }
        let guarding = VolumeGuard(name: d.name, probe: volumeProbe, requireLocal: false)
        return guarding.state(of: path, recorded: nil) == .wrongVolume ? guarding.refusal(path, recorded: nil) : nil
    }

    func cleanupDriveOK(_ id: String) -> Bool {
        places.backups.first { $0.id == id }.map { cleanupDestinationRefusal($0) == nil } ?? false
    }

    /// Alpha 64: with a Photography Vault set up, only the Vault (its refusal is said when it can't be used; Backup Drive is
    /// neither checked nor written). Otherwise, as before: the first switched-on destination that is connected (and
    /// passes its drive check), else the first switched on, whose refusal is then said.
    func cleanupDestination(seams: CleanupSeams = CleanupSeams()) -> BackupDestination? {
        if places.photographyVault != nil, let vault = places.backups.first(where: { $0.id == PhotographyVault.destinationID }) { return vault }
        let enabled = places.backups.filter(\.enabled)
        return enabled.first { d in
            cleanupDestinationRefusal(d) == nil && (d.root.map { seams.destinationPresent($0.url) } ?? false)
                && (d.id != PhotographyVault.destinationID || vaultState?.allowsWriting == true)
        } ?? enabled.first
    }
}
