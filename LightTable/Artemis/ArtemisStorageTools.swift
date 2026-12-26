//
//  ArtemisStorageTools.swift
//  LightTable
//
//  Combined pass, phase D1: what Artemis can read of where things are kept, so she
//  can help with drives, backups and registrations: the storage places (the RAW Workbench, the Photography Vault and
//  its drive, every backup destination, the Clients folders), each persona's folders, and a photoshoot's backup state
//  per destination. Read only: paths, names, switches and drive states, never a bookmark, PIN, link or Keychain value.
//  Nothing here writes; Settings › Photoshoots is where they change.
//

import Foundation

extension ArtemisTools {
    var storageTools: [Tool] {
        func tool(_ name: String, _ description: String, _ inputSchema: JSON = ["type": "object", "properties": [:], "additionalProperties": false],
                  _ body: @escaping @MainActor (ArtemisTools, [String: JSON]) throws -> JSON) -> Tool {
            Tool(name: name, description: description, inputSchema: inputSchema) { [self] arguments in .ok(try body(self, arguments)) }
        }
        let photoshoot: JSON = ["type": "object", "properties": ["photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]],
                                "required": ["photoshoot"], "additionalProperties": false]
        return [
            tool("get_storage_places", "Where LightTable keeps things, as Settings › Photoshoots shows them: the RAW Workbench location and whether its drive is connected; the Photography Vault's folder, whether it is connected and whether the drive there is the recorded one (volume_uuid_matches); every backup destination (name, whether backing up originals to it is on, its folder and whether its drive is there); and the two Clients folders (Finals and RAW Workbench). Read only.") { t, _ in t.storagePlaces() },
            tool("get_persona_folders", "Each persona's folders: Clients, Templates, Finals and RAW Workbench (null when not set), and whether a blank release form is set. Read only.") { t, _ in t.personaFolders() },
            tool("get_backup_status", "A photoshoot's backup state per destination: how many originals its index holds (and how many are video clips), how many are verified on each destination with the same checksum (and of those, how many clips), how many failed, and how many are not backed up yet; and the videos in its Videos folder (videos_folder, with videos_folder_verified and videos_folder_failed per destination), which are kept apart from the originals. MCP-BACKUP: per destination also whether it can be written to now (reachable, with unreachable_reason), whether this photoshoot's backup runs there (running, with progress in files and bytes) or waits in its queue (waiting), and the last run's result lines there since LightTable opened (last_result); for the photoshoot the last notice, the Photography Vault (set_up, writable), complete, vault_catalog_pending, and vault_copy (Send Finals to Vault: running, with its progress line, and last_result for one the assistant started); and batch (MULTI-a: for a photoshoot in the last back_up_now with items, {total, done, running, finished, failed, not_run: [{photoshoot, reason}]}, else null). Read only: a backup is started by the user, after an ingest, or by the assistant with start_backup, back_up_now or complete_to_vault.",
                 photoshoot) { t, a in try t.backupStatus(a) },
        ]
    }

    /// A drive's state, as the window's status line names it.
    nonisolated static func stateName(_ state: VolumeState) -> String {
        switch state {
        case .onThisMac: "on_this_mac"
        case .connected: "connected"
        case .notRecorded: "connected_not_recorded"
        case .notConnected: "not_connected"
        case .wrongVolume: "wrong_volume"
        }
    }

    /// `/Volumes/<name>`'s name for a path on a drive, "This Mac" otherwise.
    nonisolated static func volumeName(_ path: String) -> String {
        let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        return parts.count > 2 && parts[1] == "Volumes" ? parts[2] : "This Mac"
    }

    private func path(_ ref: FolderRef?) -> JSON { ref.map { .string($0.path) } ?? .null }

    private func storagePlaces() -> JSON {
        let places = library.places
        let probe = library.volumeProbe
        var workbench: [String: JSON] = ["path": path(places.rawWorkbench)]
        if let p = places.rawWorkbench?.path {
            let state = VolumeGuard(name: RawWorkbench.name, probe: probe).state(of: p, recorded: places.rawWorkbenchVolumeUUID)
            workbench["state"] = .string(Self.stateName(state))
            workbench["line"] = .string(VolumeGuard(name: RawWorkbench.name, probe: probe).line(state))
        }
        var vault: [String: JSON] = ["path": path(places.photographyVault), "volume_uuid_recorded": .bool(places.photographyVaultVolumeUUID != nil)]
        if let state = library.vaultState {
            vault["state"] = .string(Self.stateName(state))
            vault["line"] = .string(PhotographyVault.guarding(probe).line(state))
            vault["volume_uuid_matches"] = switch state {
            case .connected: .bool(true)
            case .wrongVolume: .bool(false)
            case .onThisMac, .notConnected, .notRecorded: .null
            }
        }
        let destinations: [JSON] = places.backups.map { d in
            ["id": .string(d.id), "name": .string(d.name), "back_up_originals": .bool(d.enabled),
             "folder": path(d.root), "drive_connected": d.root.map { .bool(Registration.volumeMounted($0.path)) } ?? .null,
             "clients_folder": path(d.clientsFolder), "photography_vault": .bool(d.id == PhotographyVault.destinationID)]
        }
        return ["raw_workbench": .object(workbench), "photography_vault": .object(vault), "backup_destinations": .array(destinations),
                "clients_folders": ["finals": path(places.finalsClientsFolder), "raw_workbench": path(places.photoDumpClientsFolder)]]
    }

    private func personaFolders() -> JSON {
        ["personas": .array(library.visiblePersonas.map { p in
            ["id": .string(p.id), "name": .string(p.name), "clients_folder": path(p.clientsFolder), "templates_folder": path(p.templatesFolder),
             "finals_folder": path(p.finalsFolder), "raw_workbench_folder": path(p.photoDumpFolder),
             "blank_release_form_set": .bool(!p.releaseFormFile.isEmpty), "example": .bool(p.isExample)]
        })]
    }

    private func backupStatus(_ a: [String: JSON]) throws -> JSON {
        guard let id = try optionalString(a, "photoshoot") else { throw ToolError("Say which photoshoot, by its id from list_photoshoots.") }
        guard let shoot = library.allPhotoshoots.first(where: { Self.id(of: $0) == id }) else {
            throw ToolError("No photoshoot with id \"\(id)\". list_photoshoots gives the ids.")
        }
        guard let index = shoot.isDemo ? [:] : OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else {
            throw ToolError(OriginalsIndex.notReady("its backup state can't be read"))
        }
        let originals = index.values.filter { $0.removed == nil }
        let isClip = { (e: OriginalEntry) in Originals.isVideo(URL(fileURLWithPath: e.path)) }
        let recorded = BackupIndex.read(in: shoot.folder)
        // The Videos folder (videos.json): card clips since the Videos folder, and files added there by hand.
        // REEL-1: a reel no backup has begun to copy has no row yet, and is not backed up.
        let folderVideos = shoot.isDemo ? [] : VideosIndex.read(in: shoot.folder).values.filter { $0.removed == nil } + VideosIndex.unlistedReels(in: shoot.folder)
        let destinations: [JSON] = library.places.backups.map { d in
            let rows = recorded.destinations[d.id]?.rows ?? [:]
            let verified = originals.filter { rows[$0.path]?.state == .verified && rows[$0.path]?.sha256 == $0.sha256 }
            let failed = originals.filter { rows[$0.path]?.state == .failed }
            let videoRows = recorded.destinations[d.id]?.videos?.rows ?? [:]
            let videosVerified = folderVideos.filter { videoRows[$0.path]?.state == .verified && videoRows[$0.path]?.sha256 == $0.sha256 }.count
            // MCP-BACKUP: whether it can be written to now (read only: no drive is recorded), and this photoshoot's run on it.
            let job = library.backupJobs[d.id].flatMap { $0.shoot.id == shoot.id ? $0 : nil }
            let refusal = library.destinationRefusal(d, recording: false)
            let progress: JSON = job?.running == true ? ["files_done": .number(Double(job?.filesDone ?? 0)), "files_total": .number(Double(job?.filesTotal ?? 0)),
                                                          "bytes_done": .number(Double(job?.bytesDone ?? 0)), "bytes_total": .number(Double(job?.bytesTotal ?? 0))] : .null
            return ["id": .string(d.id), "name": .string(d.name), "back_up_originals": .bool(d.enabled),
                    "reachable": .bool(refusal == nil), "unreachable_reason": refusal.map(JSON.string) ?? .null,
                    "running": .bool(job?.running == true), "waiting": .bool(library.backupQueued(shoot, on: d)), "progress": progress,
                    "last_result": job?.result.map { .array($0.lines.map(JSON.string)) } ?? .null,
                    "verified": .number(Double(verified.count)), "verified_videos": .number(Double(verified.filter(isClip).count)),
                    "failed": .number(Double(failed.count)), "not_backed_up": .number(Double(originals.count - verified.count)),
                    "videos_folder_verified": .number(Double(videosVerified)),
                    "videos_folder_failed": .number(Double(folderVideos.filter { videoRows[$0.path]?.state == .failed }.count))]
        }
        return ["photoshoot": .string(library.summary(of: shoot).name), "originals": .number(Double(originals.count)),
                "videos": .number(Double(originals.filter(isClip).count)), "videos_folder": .number(Double(folderVideos.count)),
                "destinations": .array(destinations),
                "backup_running": .bool(library.backupJob(for: shoot)?.running == true),
                "notice": library.backupNotice(for: shoot).map(JSON.string) ?? .null,
                "vault": ["set_up": .bool(library.places.photographyVault != nil), "writable": .bool(library.vaultState?.allowsWriting == true)],
                "complete": .bool(shoot.record.completedAt != nil), "vault_catalog_pending": .bool(shoot.record.vaultCatalogPending),
                "vault_copy": ["running": library.vaultProgress[shoot.id].map(JSON.string) ?? .null,
                               "last_result": library.artemisVaultCopyResults[shoot.id].map { .string($0.line) } ?? .null],
                "batch": library.artemisBackupBatchStatus(shoot.id),
                "no_originals": !shoot.isDemo && Backup.noOriginals(shoot) ? .string(BackupWords.noOriginalsWhat) : .null,
                "record_verified_on": .array(shoot.record.backups.filter(shoot.record.counts).map { .string($0.destination) })]
    }
}
