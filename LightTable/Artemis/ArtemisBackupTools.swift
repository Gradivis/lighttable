//
//  ArtemisBackupTools.swift
//  LightTable
//
//  MCP slice 2 (lt-mcp2): Artemis starts and stops a photoshoot's backup (start_backup, stop_backup) and checks that a
//  card or folder, the originals and every enabled backup destination agree (verify_photoshoot). The two writes sit
//  behind the same switch as slice 1's ("Allow Artemis to ingest and back up", read on every call): off, they only ask
//  (ArtemisRequest) and Do It runs them after the same checks; on, they run at once. They start and stop the window's own
//  BackupJob (Library.startBackup), so every guarantee of the backup code stays: nothing on a destination is replaced or
//  deleted. verify_photoshoot only reads, so it needs neither the switch nor a question.
//

import Foundation

extension ArtemisTools {
    static let backupToolNames = ["start_backup", "stop_backup", "verify_photoshoot", "back_up_now", "complete_to_vault", "plan_backup"]

    var backupTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]
        let allow = " Runs at once when Allow the assistant to ingest and back up is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        return [
            Tool(name: "start_backup",
                 description: "Back a photoshoot's originals up, as Back Up Now does: each file is copied, read back and checked against the checksum recorded at ingest, and put in place only when both match; nothing already on a destination is replaced or deleted, and what is verified there is not copied again. To every destination switched on in Settings, or only `destination` (its id, from get_backup_status), which must be switched on. Returns at once; follow it with get_backup_status. Refused when the photoshoot is unknown, an ingest or resume is running into it, a backup of it is running (stop_backup first), a destination is switched off or is the Photography Vault while it is not connected or not the recorded drive, or the destination is busy with another photoshoot (nothing is queued)." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "destination": ["type": "string", "description": "A backup destination's id from get_backup_status (optional: every switched-on destination by default)."]],
                    "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await startBackup(a) },
            Tool(name: "stop_backup",
                 description: "Stop a photoshoot's running backup: it ends between two pieces of a file, every file already copied and checked is kept, and Back Up Now carries on from there. Unlike Stop in the window it also drops this photoshoot's queued follow-up runs on every destination (including one the user queued by choosing Back Up Now while it ran), so none starts when it ends. Refused when none is running." + allow,
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await stopBackup(a) },
            Tool(name: "verify_photoshoot",
                 description: "One pass or fail answer on whether a photoshoot's files all agree. With source_path (a card or folder, there now; only read): its photos and clips (sidecars .xmp and .acr left out) are counted by type and hashed; files of one name and the same bytes are counted as duplicates, not as missing, so \"170 source, 168 unique, 2 duplicates, all verified\" is a pass; every unique file must have its SHA-256 in the photoshoot's originals (a file whose name is there with other bytes is listed as a conflict, one not there as missing). Two kinds are reported apart and do not fail: deleted_earlier (a card file Batch Delete took out of the originals, which ingest also skips) and in_videos_folder (a clip that ingest would not copy again because it is in the Videos folder: its videos.json row is not removed, the file is still there at its size, and it is verified in the destination's Videos folder on every destination checked; a clip that is only in videos.json but fails any of these is a failure, kind video_not_safe). Then, for every backup destination switched on: the originals verified there must equal the originals, with none failed, and backups.json's copies must be of where this photoshoot is kept on that destination now, with its folder there, each file there as a regular file of its size, and the Photography Vault's drive check passing. Destination bytes are trusted from the check made at backup time (checksum in backups.json); they are not hashed again. With no destination switched on nothing is backed up, so it is never a pass (\"not backed up anywhere\"); nor is a source with no photo or clip in it (\"no photos or clips in that folder\"), and a source with a folder inside that can't be read is refused. Originals only: the Videos folder (videos.json) is a separate index and is not checked, except that a card clip counts as in_videos_folder only while it is still in the Videos folder and verified there on every destination. Without source_path only the destination part runs. The answer is as of the start of the call: the destinations are checked before the source is hashed, so a drive disconnected while the source is being hashed is not noticed. A destination drive is checked as Clean Up checks it (a plain folder standing in for an unmounted drive is refused). Read only (nothing is written, not even the Photography Vault's drive record); hashing runs off the main thread, a source of more than 50,000 entries or 2 GiB is refused (the bridge gives up after 120 s; verify one shoot's folder at a time), and a new call for the same photoshoot cancels the one before it. Names are listed up to 20 per list. copies (WB-TOOLS): per original, on how many destinations switched on it is verified now: fewest, none and one (count and names), two_or_more, destinations_counted, and copy_rule_met with the copy_rule it is held to (at least one verified copy of every original); with source_path, a pass and copy_rule_met together say every card file is in the originals and every original has its copy. Clean Up RAW Workbench is still the step that checks before the RAW Workbench copy goes.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "source_path": ["type": "string", "description": "An absolute path to the card or folder to compare, there now (optional)."]],
                    "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                .ok(try await verifyPhotoshoot(a))
            },
            // MCP-BACKUP: both write to the Photography Vault, so both always ask, whatever the switch.
            Tool(name: "back_up_now",
                 description: "Back Up Now to the Photography Vault, as the photoshoot's Back Up Now button does: the whole photoshoot, not only its originals. The originals and videos are copied, read back and checked against their checksums; then everything else in the photoshoot's folder (Finals, V1 and V2 Finals, Collages, other folders, photoshoot.json) and the XMP and Super Denoise sidecars, where the newest file wins and the copy it replaces is kept in Previous Edits on the Vault. Nothing on the Vault is deleted. Always needs confirmation: nothing happens until the user chooses Do It in LightTable, whatever the switch. Refused as start_backup refuses for the Photography Vault (not set up, switched off, not connected or not the recorded drive, a backup or ingest of this photoshoot running, the Vault busy with another photoshoot). Follow it with get_backup_status. Several photoshoots at once (MULTI-a): items instead of photoshoot, each {\"photoshoot\": id}, up to \(Self.maxBackupBatch). That is one question and one Do It; then they run one after another, in the order given, never two at once. An item refused now (as the single call refuses, or named twice) is listed and left out, and the others go ahead; all refused is refused. Do It works every item out again and starts nothing if any differs from what was asked. Do It returns once the first has started; if one fails to start, or ends failed or stopped, the rest are not started. get_request's note and get_backup_status's batch ({total, done, running, finished, failed, not_run: [{photoshoot, reason}]}) follow it.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots. Leave it out when items is given."],
                    "items": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.maxBackupBatch)),
                              "items": ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false],
                              "description": "Several photoshoots, backed up one after another in this order."]],
                    "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try backUpNow(a) },
            Tool(name: "complete_to_vault",
                 description: "Send Finals to Photography Vault, as the photoshoot's button does: copies its finals, the XMPs and its Lightroom catalog to its folder on the Vault beside its originals, each copy read back to check it (a different copy already there is kept as .bak), then marks the photoshoot Complete; something failing leaves it not Complete. Needs its originals on the Vault first (back_up_now). Always needs confirmation: nothing happens until the user chooses Do It in LightTable, whatever the switch. Do It starts it and returns; get_backup_status gives vault_copy (running, then last_result) and complete. Refused for a photoshoot already Complete (Update Vault Copy is in LightTable), one with a Vault copy running, no Photography Vault set up or connected, and a RAW Workbench or Finals folder that can't be reached.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try completeToVault(a) },
            // WB-TOOLS: back_up_now's dry run. back_up_now stays the one write.
            Tool(name: "plan_backup",
                 description: "What back_up_now would do now, without doing it: Back Up Now to the Photography Vault for one photoshoot. Refused exactly as back_up_now is (no Vault set up or switched on, not connected or not the recorded drive, a backup, ingest or Clean Up of it running, checked out to the Local RAW Workbench, and the rest), so a plan that answers is one back_up_now can run. originals and videos: those not verified on the Vault yet, which it copies and checks against their checksums (count, bytes, names). folder: the rest of the photoshoot as Back Up Now lists it (its own folder, Finals kept elsewhere, the XMP and Super Denoise sidecars), each by size and modification time only (nothing is hashed): new, newer (replaces the Vault's copy, which moves to Previous Edits), newer_on_vault (kept), empty_here (kept), same; may_be_unchanged when a newer file has the same size (Back Up Now hashes both and leaves equal bytes alone); earlier_edits_replaced: newer files whose earlier copy already in Previous Edits would give way (one earlier edit is kept per file). waiting (still in iCloud) and failed (can't be read, links, Previous Edits named in the photoshoot). free_bytes on the Vault and fits (1 GB kept free). Read only: nothing is written, not even the Vault's drive record.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "limit": ["type": "integer", "minimum": 1, "maximum": 500, "description": "At most this many names per list (default 50); the counts cover every file."]],
                    "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                .ok(try await planBackup(a))
            },
        ]
    }

    /// MULTI-a: the most photoshoots one back_up_now may name.
    static let maxBackupBatch = 60

    private func backUpNowBatch(_ a: [String: JSON]) throws -> ToolResult {
        guard a["photoshoot"] == nil else { throw ToolError("Give photoshoot or items, not both.") }
        guard let values = a["items"]?.arrayValue, !values.isEmpty else { throw ToolError("items must list at least one photoshoot.") }
        guard values.count <= Self.maxBackupBatch else { throw ToolError("At most \(Self.maxBackupBatch) photoshoots at a time.") }
        let asked = try values.map { value -> String in
            guard let item = value.objectValue else { throw ToolError("Each item is an object: {\"photoshoot\": its id}.") }
            try only(item, ["photoshoot"])
            guard let id = try optionalString(item, "photoshoot"), !id.isEmpty else { throw ToolError("Each item needs photoshoot, its id from list_photoshoots.") }
            return id
        }
        if let running = library.artemisBackupSequence, !running.finished {
            throw ToolError("A batch of backups the assistant started is still running (get_backup_status gives batch); ask again once it has finished. Nothing was asked.")
        }
        let batch = library.artemisBackupBatch(asked)
        guard !batch.runs.isEmpty else {
            throw ToolError("None of them can be backed up now, so nothing was asked. "
                            + batch.entries.map { "\(library.artemisBackupBatchName($0)): \($0.refused ?? "")" }.joined(separator: " "))
        }
        return try ask(library.artemisBackupBatchQuestion(batch), .startBackups(batch))
    }

    private func backUpNow(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "items"])
        if a["items"] != nil { return try backUpNowBatch(a) }
        let shoot = try photoshootArgument(a)
        let vault = PhotographyVault.destinationID
        let going = try library.artemisBackupCheck(shoot, destination: vault)
        return try ask(ArtemisAsk(title: "Back Up Now \u{201C}\(shoot.record.name)\u{201D} to the \(PhotographyVault.name)?",
                                  facts: [.init("Photoshoot", shoot.record.name), .init("What", "the whole photoshoot"),
                                          .init("Originals", Backup.noOriginals(shoot) ? BackupWords.noOriginalsWhat : "each copy checked"), .init("Other files", "the newest kept; the copy it replaces moves to Previous Edits")],
                                  footer: "Nothing is deleted."),
                       .startBackup(shoot: shoot.id, destination: vault, going: going.map(\.id)))
    }

    private func completeToVault(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot"])
        let shoot = try photoshootArgument(a)
        try library.artemisVaultCopyCheck(shoot)
        // VAULT-COUNT: the files that go, alternates included, as the sheet in LightTable counts them.
        let finals = shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let photos = FinalsRecord.read(in: shoot.folder, finals: finals).matching?.photosExported
        return try ask(ArtemisAsk(title: "Send \u{201C}\(shoot.record.name)\u{201D}'s finals to the \(PhotographyVault.name) and mark it Complete?",
                                  facts: [.init("Photoshoot", shoot.record.name), .init("Copies", "its finals, XMPs and Lightroom catalog, beside its originals, each checked"),
                                          .init("Finals", VaultCopyWords.finalsCount(VaultCopy.finalsFiles(shoot.record).count, photos: photos)),
                                          .init("Then", "marked Complete")],
                                  footer: "A different copy already there is kept as .bak. Nothing is moved or deleted."),
                       .completeToVault(shoot: shoot.id))
    }

    // MARK: The tools

    private func startBackup(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "destination"])
        let shoot = try photoshootArgument(a)
        let destination = try optionalString(a, "destination")
        let going = try library.artemisBackupCheck(shoot, destination: destination)
        guard switches.ingest else {
            return try ask(ArtemisAsk(title: "Back up \u{201C}\(shoot.record.name)\u{201D}'s originals?",
                                      facts: [.init("Photoshoot", shoot.record.name), .init("To", going.map(\.name).joined(separator: " and "))],
                                      footer: "Each copy is checked. Nothing already there is replaced or deleted."),
                           .startBackup(shoot: shoot.id, destination: destination, going: going.map(\.id)))
        }
        let started = try library.artemisStartBackup(shoot, destination: destination)
        return .ok(["photoshoot": .string(Self.id(of: shoot)), "started": true,
                    "destinations": .array(started.destinations.map { .string($0) }), "notice": started.notice.map(JSON.string) ?? .null])
    }

    private func stopBackup(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot"])
        let shoot = try photoshootArgument(a)
        let running = try library.artemisRunningBackups(of: shoot)
        guard switches.ingest else {
            return try ask(ArtemisAsk(title: "Stop the backup of \u{201C}\(shoot.record.name)\u{201D}?",
                                      facts: [.init("Photoshoot", shoot.record.name),
                                              .init("Queued runs", "this photoshoot's follow-up runs are dropped, even one the user asked for")],
                                      footer: "Everything already copied and checked stays where it is; Back Up Now carries on from there."),
                           .stopBackup(shoot: shoot.id, jobs: running.map(\.id)))
        }
        let stopped = try library.artemisStopBackup(shoot)
        return .ok(["photoshoot": .string(Self.id(of: shoot)), "stopping": true, "backups_stopping": .number(Double(stopped))])
    }

    private func planBackup(_ a: [String: JSON]) async throws -> JSON {
        try only(a, ["photoshoot", "limit"])
        let shoot = try photoshootArgument(a)
        let limit = try optionalInt(a, "limit", in: 1...500) ?? 50
        let plan = try await library.backupPlan(shoot)
        func n(_ value: Int) -> JSON { .number(Double(value)) }
        func bytes(_ value: Int64) -> JSON { .number(Double(value)) }
        func entries(_ list: [OriginalEntry], verified: Int) -> JSON {
            ["to_copy": n(list.count), "already_verified": n(verified), "bytes": bytes(list.reduce(0) { $0 + $1.size }),
             "names": .array(list.prefix(limit).map { .string($0.path) })]
        }
        func status(_ s: MirrorCompare.Status) -> String {
            switch s {
            case .new: "new"
            case .newer: "newer"
            case .newerThere: "newer_on_vault"
            case .emptyHere: "empty_here"
            case .same: "same"
            case .onlyThere: "only_on_vault"
            }
        }
        let changing = plan.folder.filter { $0.status != .same }
        return ["photoshoot": .string(Self.id(of: shoot)), "dry_run": true, "destination": .string(PhotographyVault.name),
                "vault_folder": .string(plan.vaultShoot.path), "no_originals": .bool(plan.noOriginals),
                "originals": entries(plan.originals, verified: plan.originalsVerified), "videos": entries(plan.videos, verified: plan.videosVerified),
                "folder": ["counts": .object(Dictionary(uniqueKeysWithValues: [MirrorCompare.Status.new, .newer, .newerThere, .emptyHere, .same].map { st in
                                (status(st), n(plan.folder.filter { $0.status == st }.count)) })),
                           "bytes": bytes(plan.folderBytes),
                           "items": .array(changing.prefix(limit).map { r in
                               ["path": .string(r.path), "status": .string(status(r.status)), "may_be_unchanged": .bool(r.mayBeUnchanged)]
                           }),
                           "truncated": .bool(changing.count > limit),
                           "earlier_edits_replaced": .array(plan.earlierEditsReplaced.prefix(limit).map(JSON.string))],
                "waiting": .array(plan.waiting.prefix(limit).map(JSON.string)), "failed": .array(plan.failed.prefix(limit).map(JSON.string)),
                "bytes": bytes(plan.bytes), "free_bytes": plan.freeBytes.map(bytes) ?? .null, "fits": plan.fits.map(JSON.bool) ?? .null]
    }

    private func verifyPhotoshoot(_ a: [String: JSON]) async throws -> JSON {
        try only(a, ["photoshoot", "source_path"])
        let shoot = try photoshootArgument(a)
        let source = try optionalString(a, "source_path") == nil ? nil : try folder(a, "source_path")
        let outcome = try await library.artemisVerify(shoot, source: source)
        return outcome.json(id: Self.id(of: shoot))
    }
}

extension Library {
    /// MCP-BACKUP: why Send Finals to Vault may not run for the photoshoot now, thrown.
    func artemisVaultCopyCheck(_ shoot: Photoshoot) throws {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more (examples can't be sent). Nothing was sent.") }
        if shoot.record.completedAt != nil { throw ToolError("This photoshoot is Complete already; Update Vault Copy in LightTable copies what changed since. Nothing was sent.") }
        if let refusal = vaultCopyRefusal(shoot) { throw ToolError(refusal) }
    }

    /// Checked again, then started; it runs on, and its outcome is kept in `artemisVaultCopyResults` for get_backup_status.
    func artemisStartVaultCopy(_ shoot: Photoshoot) throws {
        try artemisVaultCopyCheck(shoot)
        guard let shoot = photoshoot(shoot.id) else { return }
        artemisVaultCopyResults[shoot.id] = nil
        vaultProgress[shoot.id] = "Starting…"
        let seams = artemisVaultCopySeams
        artemisVaultCopy = Task { [weak self] in
            self?.vaultProgress[shoot.id] = nil
            guard let outcome = await self?.completePhotoshoot(shoot, seams: seams) else { return }
            self?.artemisVaultCopyResults[shoot.id] = outcome
        }
    }

    /// The most bytes verify_photoshoot hashes in one call (a test's smaller one).
    /// 2 GiB: the bridge gives up on a call after 120 s, and a card reads at 30 to 60 MB/s.
    nonisolated(unsafe) static var maxVerifyBytes: Int64 = 2 << 30

    /// The backups of the photoshoot that are running now.
    func artemisRunningBackups(of shoot: Photoshoot) throws -> [BackupJob] {
        let running = backupJobs.values.filter { $0.running && $0.shoot.id == shoot.id }
        guard !running.isEmpty else { throw ToolError("No backup is running for this photoshoot. Nothing was stopped.") }
        return running
    }

    /// Stops them as Stop does; the copies already made are kept, and so that a stop is a stop, this photoshoot's queued
    /// follow-ups are dropped (the window's own queue would start one the moment the run ends). How many were told to stop.
    /// `expecting`: the jobs Artemis's question named; any other set is refused.
    func artemisStopBackup(_ shoot: Photoshoot, expecting: [UUID]? = nil) throws -> Int {
        let running = try artemisRunningBackups(of: shoot)
        if let expecting, Set(expecting) != Set(running.map(\.id)) {
            throw ToolError("The backup the assistant asked to stop has ended or changed since, so nothing was stopped. Ask the assistant again if it is still wanted.")
        }
        dropQueuedBackups(of: shoot.id)
        running.forEach { $0.stop() }
        return running.count
    }

    /// Why Artemis may not start a backup of the photoshoot now, thrown; else the destinations it would back up to.
    /// Nothing is read beyond the Vault's volume check and nothing is written. Never queues behind another photoshoot.
    /// `recording` false (plan_backup, which only reads): a drive at the Vault's path is not recorded as the Vault.
    func artemisBackupCheck(_ shoot: Photoshoot, destination id: String?, recording: Bool = true) throws -> [BackupDestination] {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo else { throw ToolError("Not for the example photoshoot.") }
        if ingestJobs[shoot.id]?.running == true || isResuming(shoot) {
            throw ToolError("Originals are being added to this photoshoot (get_job shows how far); back it up once that has finished. Nothing was backed up.")
        }
        // MULTI-c review: never while its originals are being migrated to the RAW Workbench.
        if migrating.contains(shoot.id) {
            throw ToolError("This photoshoot's originals are being copied to its RAW Workbench folder; back it up once that has finished. Nothing was backed up.")
        }
        if isCheckedOut(shoot) { throw ToolError(LocalWorkbenchWords.checkedOut(shoot.record.name) + " Nothing was backed up.") }
        if alternateBackupRunning(for: shoot.id) {
            throw ToolError("This photoshoot is being backed up to a chosen folder in LightTable; back it up once that has finished. Nothing was started.")
        }
        if backupJobs.values.contains(where: { $0.running && $0.shoot.id == shoot.id }) {
            throw ToolError("A backup of this photoshoot is already running (get_backup_status follows it; stop_backup stops it). Nothing was started.")
        }
        if cleanupActive(for: shoot) { throw ToolError(CleanupWords.inProgress + " Nothing was backed up.") }
        if shoot.record.originalsRelinked { throw ToolError(BackupWords.relinked) }
        if let refusal = workbenchRefusal(shoot.record.photoDumpPath) { throw ToolError(refusal + " Nothing was backed up.") }
        if shoot.record.client != nil, knownClient(of: shoot) == nil { throw ToolError(BackupWords.clientUnknown) }
        if JSONFile.stillDownloading(BackupIndex.url(in: shoot.folder)) { throw ToolError(Self.backupsStillDownloading + " Nothing was backed up.") }
        // MULTI-a2: no RAW Workbench folder: only a finals-only photoshoot, and only to the Vault (whole); one with
        // originals recorded but no folder for them is refused as before.
        if shoot.record.photoDumpPath.isEmpty {
            if !Backup.noOriginals(shoot) {
                throw ToolError(OriginalsIndex.readChecked(in: shoot.folder) == nil ? OriginalsIndex.notReady("nothing was backed up") : BackupWords.workingCopyGone)
            }
            if id != PhotographyVault.destinationID { throw ToolError(BackupWords.noOriginalsHere) }
        }
        let listed: [BackupDestination]
        if let id {
            guard let d = places.backups.first(where: { $0.id == id }) else {
                throw ToolError("No backup destination with id \"\(id)\". get_backup_status gives the ids. Nothing was backed up.")
            }
            guard d.enabled else {
                throw ToolError("\u{201C}\(d.name)\u{201D} is not among the backup destinations switched on in Settings, so nothing was backed up.")
            }
            listed = [d]
        } else {
            listed = places.backups.filter(\.enabled)
            guard !listed.isEmpty else {
                throw ToolError(places.backups.isEmpty ? BackupWords.noDestination : "No backup destination is switched on in Settings, so nothing was backed up.")
            }
        }
        let refusals = listed.compactMap { destinationRefusal($0, recording: recording) }
        let usable = listed.filter { destinationRefusal($0, recording: recording) == nil }
        guard !usable.isEmpty else { throw ToolError(refusals.joined(separator: " ") + " Nothing was backed up.") }
        if let busy = usable.first(where: { backupJobs[$0.id]?.running == true }) {
            throw ToolError("\u{201C}\(busy.name)\u{201D} is backing up another photoshoot; ask again once that has finished (nothing is queued, so name another destination if one is free).")
        }
        return usable
    }

    /// Starts the backup through Library.startBackup, as Back Up Now does, and returns at once. Throws when none started.
    /// `expecting`: the destinations Artemis's question named; any other set is refused.
    func artemisStartBackup(_ shoot: Photoshoot, destination: String?, expecting: [String]? = nil) throws -> (destinations: [String], notice: String?) {
        let usable = try artemisBackupCheck(shoot, destination: destination)
        if let expecting, Set(expecting) != Set(usable.map(\.id)) {
            throw ToolError("The destinations it would back up to have changed since the assistant asked, so nothing was backed up. Ask the assistant again.")
        }
        let said = startBackup(photoshoot(shoot.id) ?? shoot, only: destination, seams: artemisBackupSeams)
        guard backupJobs.values.contains(where: { $0.running && $0.shoot.id == shoot.id }) else {
            throw ToolError((said ?? "The backup could not start.") + " Nothing was backed up.")
        }
        return (usable.map(\.name), said)
    }

    // MARK: verify_photoshoot

    static let backupsStillDownloading = "backups.json is still downloading from iCloud, so what is backed up can't be read yet; try again in a moment."

    /// The answer of verify_photoshoot, read only: the indexes are read here, the source is listed and hashed off the main
    /// thread. One run per photoshoot: a new call cancels the one before it. A call the caller gave up on (the bridge waits 120 s) is not stopped by that: its hash runs on, harmless, until the next call for the photoshoot cancels it.
    func artemisVerify(_ shoot: Photoshoot, source: URL?) async throws -> PhotoshootVerify.Outcome {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo else { throw ToolError("Not for the example photoshoot.") }
        if ingestJobs[shoot.id]?.running == true || isResuming(shoot) {
            throw ToolError("Originals are being added to this photoshoot (get_job shows how far); verify it once that has finished.")
        }
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else {
            throw ToolError(OriginalsIndex.notReady("it can't be verified"))
        }
        if JSONFile.stillDownloading(BackupIndex.url(in: shoot.folder)) { throw ToolError(Self.backupsStillDownloading) }
        let backups = BackupIndex.read(in: shoot.folder)
        let videos = VideosIndex.readChecked(in: shoot.folder) ?? [:]
        let destinations = places.backups.filter(\.enabled)
        // As Clean Up checks them (a plain folder standing in for an unmounted drive is refused), recording nothing.
        let refusals = Dictionary(uniqueKeysWithValues: destinations.compactMap { d in cleanupDestinationRefusal(d, recording: false).map { (d.id, $0) } })
        let persona = personas.persona(shoot.record.persona).map(PhotoshootPlan.personaFolderName) ?? shoot.record.persona
        let clientFolder = knownClient(of: shoot).map(PhotoshootPlan.clientFolderName)
        let (entryLimit, byteLimit, seams) = (artemisSourceLimit, Self.maxVerifyBytes, artemisBackupSeams)
        artemisVerifyRuns[shoot.id]?.cancel()
        let token = IngestCancel()
        artemisVerifyRuns[shoot.id] = token
        let outcome = await Task.detached(priority: .userInitiated) {
            // Where each destination keeps this photoshoot now (nothing is made there), to hold backups.json's rows against.
            var expected: [String: BackupTarget] = [:]
            for d in destinations { expected[d.id] = Backup.target(for: shoot, destination: d, personaFolder: persona, clientFolder: clientFolder, seams: seams) }
            return PhotoshootVerify.run(index: index, videos: videos, videosFolder: VideosFolder.folder(in: shoot.folder), source: source,
                                        destinations: destinations, backups: backups, expected: expected, refusals: refusals,
                                        entryLimit: entryLimit, byteLimit: byteLimit, cancel: token)
        }.value
        if artemisVerifyRuns[shoot.id] === token { artemisVerifyRuns[shoot.id] = nil }
        if outcome.cancelled { throw ToolError("A newer verify_photoshoot call for this photoshoot replaced this one, so it was stopped. Use the newer answer.") }
        if let refusal = outcome.refusal { throw ToolError(refusal) }
        return outcome
    }
}

/// The comparison itself, on plain values, so it can run off the main actor. Nothing here writes anything.
enum PhotoshootVerify {
    struct Failure: Sendable { let name: String; let kind: String }

    struct Kinds: Sendable {
        var files = 0, unique = 0, duplicates = 0
    }

    struct Destination: Sendable {
        let id: String, name: String
        var verified = 0, failed = 0
        var notBackedUp: [String] = []
        var problem: String?
        var pass: Bool { problem == nil && failed == 0 && notBackedUp.isEmpty }
    }

    struct Outcome: Sendable {
        var refusal: String?
        var cancelled = false
        var originals = 0, originalVideos = 0
        var photos = Kinds(), videos = Kinds()
        var hadSource = false
        var failures: [Failure] = []
        /// Not failures: on the card, but taken out by Batch Delete (ingest calls it deleted earlier), or already in the
        /// Videos folder (ingest does not copy it again).
        var deletedEarlier: [String] = []
        var inVideosFolder: [String] = []
        var destinations: [Destination] = []
        /// The originals' paths, sorted (WB-TOOLS: for the copy counts).
        var paths: [String] = []

        /// WB-TOOLS: per original, on how many of the destinations checked it is verified now. A destination with a
        /// problem counts for none.
        var copies: [String: Int] {
            var out = Dictionary(uniqueKeysWithValues: paths.map { ($0, 0) })
            for d in destinations where d.problem == nil {
                let missing = Set(d.notBackedUp)
                for p in paths where !missing.contains(p) { out[p, default: 0] += 1 }
            }
            return out
        }

        /// WB-TOOLS: the copy rule now (at least one verified copy): every original
        /// verified on at least one destination switched on.
        var copyRuleMet: Bool { !paths.isEmpty && copies.values.allSatisfy { $0 >= 1 } }

        var copiesJSON: JSON {
            let counts = copies
            let sorted = paths.filter { counts[$0] != nil }
            func names(_ n: Int) -> JSON {
                let list = sorted.filter { counts[$0] == n }
                return ["count": .number(Double(list.count)), "names": .array(list.prefix(20).map { .string($0) })]
            }
            return ["destinations_counted": .number(Double(destinations.filter { $0.problem == nil }.count)),
                    "fewest": counts.values.min().map { JSON.number(Double($0)) } ?? JSON.null,
                    "none": names(0), "one": names(1),
                    "two_or_more": .number(Double(counts.values.filter { $0 >= 2 }.count)),
                    "copy_rule_met": .bool(copyRuleMet), "copy_rule": .string(PhotoshootVerify.copyRule)]
        }

        /// Nothing counts as backed up when no destination was checked: the working copy is then the only copy.
        var backupChecked: Bool { !destinations.isEmpty }
        /// Nothing was checked, which is not a pass: a source with no photo or clip in it (an empty folder, or the wrong
        /// one; a file that could not be read is a failure of its own), or no source and no originals.
        var nothingToCheck: Bool { hadSource ? photos.unique + videos.unique == 0 && failures.isEmpty : originals == 0 }
        var pass: Bool { failures.isEmpty && backupChecked && !nothingToCheck && destinations.allSatisfy(\.pass) }

        var summary: String {
            var out = hadSource ? "\(photos.files + videos.files) source, \(photos.unique + videos.unique) unique, \(photos.duplicates + videos.duplicates) duplicates, "
                                : "\(originals) originals, "
            var parts: [String] = []
            if pass {
                parts.append("all verified")
            } else {
                if !failures.isEmpty { parts.append("\(failures.count) not matched in the originals") }
                if nothingToCheck { parts.append(hadSource ? "no photos or clips in that folder" : "nothing to verify") }
                if !backupChecked { parts.append("not backed up anywhere (no backup destination is switched on)") }
                let bad = destinations.filter { !$0.pass }.count
                if bad > 0 { parts.append("\(bad) \(bad == 1 ? "destination" : "destinations") not fully backed up") }
            }
            if !deletedEarlier.isEmpty { parts.append("\(deletedEarlier.count) deleted earlier") }
            if !inVideosFolder.isEmpty { parts.append("\(inVideosFolder.count) in the Videos folder") }
            out += parts.joined(separator: ", ")
            return out
        }

        func json(id: String) -> JSON {
            func kinds(_ k: Kinds) -> JSON { ["source": .number(Double(k.files)), "unique": .number(Double(k.unique)), "duplicates": .number(Double(k.duplicates))] }
            func number(_ n: Int) -> JSON { .number(Double(n)) }
            func names(_ list: [String]) -> JSON { ["count": number(list.count), "names": .array(list.prefix(20).map { .string($0) })] }
            return ["photoshoot": .string(id), "pass": .bool(pass), "summary": .string(summary), "scope": "originals only: the Videos folder (videos.json) is a separate index and is not checked, except that a card clip counts as in_videos_folder only while it is still in the Videos folder and verified there on every destination. Destination bytes are trusted from the backup-time check (row, checksum, file present at its size) and not hashed again",
                    "originals": ["total": number(originals), "photos": number(originals - originalVideos), "videos": number(originalVideos)],
                    "source": hadSource
                        ? ["photos": kinds(photos), "videos": kinds(videos),
                           "failures": ["count": number(failures.count),
                                        "items": .array(failures.prefix(20).map { ["name": .string($0.name), "kind": .string($0.kind)] })],
                           "deleted_earlier": names(deletedEarlier), "in_videos_folder": names(inVideosFolder)] : .null,
                    "backup_checked": .bool(backupChecked),
                    "copies": copiesJSON,
                    "destinations": .array(destinations.map { d in
                        ["id": .string(d.id), "name": .string(d.name), "pass": .bool(d.pass), "verified": number(d.verified), "failed": number(d.failed),
                         "not_backed_up": names(d.notBackedUp), "problem": d.problem.map(JSON.string) ?? .null]
                    })]
        }
    }

    static let sidecarExtensions: Set<String> = ["xmp", "acr"]
    static let copyRule = "At least one verified copy of every original on a backup destination switched on, with the card kept. Clean Up RAW Workbench is still the step that checks the backup holds every RAW before the RAW Workbench copy goes to the Trash."
    static let otherFolder = "The copies backups.json records for this destination are of another folder than this photoshoot's place on it now (the destination, or a persona or client folder, was changed), so none of them is counted."
    static let folderGone = "This photoshoot's folder is not on this destination now (moved, or its drive holds something else), so none of its recorded copies is counted."

    /// A regular file of that size at `relative` under `base`, as Backup.run itself checks a copy there (lstat; nothing is read).
    static func isThere(_ relative: String, size: Int64, under base: URL) -> Bool {
        guard let url = OriginalPath.safe(relative, in: base) else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && Int64(info.st_size) == size
    }

    /// Destination bytes are trusted from the verify done at backup time (backups.json's row, its checksum and the file
    /// still there at its size); they are not hashed again here.
    static func run(index: [String: OriginalEntry], videos: [String: OriginalEntry], videosFolder: URL, source: URL?, destinations: [BackupDestination],
                    backups: BackupIndex.File, expected: [String: BackupTarget], refusals: [String: String], entryLimit: Int, byteLimit: Int64,
                    cancel: IngestCancel) -> Outcome {
        var out = Outcome()
        let originals = index.values.filter { $0.removed == nil }
        let isVideo = { (name: String) in Originals.isVideo(URL(fileURLWithPath: name)) }
        (out.originals, out.originalVideos) = (originals.count, originals.filter { isVideo($0.name) }.count)
        let names = { originals.map(\.path).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
        out.paths = names()
        var trusted: Set<String> = []
        for d in destinations {
            var result = Destination(id: d.id, name: d.name)
            let recorded = backups.destinations[d.id]
            let target = expected[d.id]
            let hasRows = !(recorded?.rows.isEmpty ?? true) || !(recorded?.videos?.rows.isEmpty ?? true)
            if backups.newer {
                result.problem = BackupWords.newerIndex
            } else if let refusal = refusals[d.id] {
                result.problem = refusal
            } else if let problem = target?.problem {
                result.problem = problem
            } else if hasRows, let recorded, let target,
                      recorded.path.isEmpty || URL(fileURLWithPath: recorded.path).standardizedFileURL.path != target.originals.standardizedFileURL.path {
                result.problem = otherFolder
            } else if hasRows, let target, !target.makes.isEmpty {
                result.problem = folderGone
            } else if let target {
                let rows = recorded?.rows ?? [:]
                let verified = originals.filter {
                    rows[$0.path]?.state == .verified && rows[$0.path]?.sha256 == $0.sha256 && isThere($0.path, size: $0.size, under: target.originals)
                }
                result.verified = verified.count
                result.failed = originals.filter { rows[$0.path]?.state == .failed }.count
                let done = Set(verified.map(\.path))
                result.notBackedUp = names().filter { !done.contains($0) }
                trusted.insert(d.id)
            } else {
                result.problem = "Where this photoshoot is kept on this destination could not be worked out."
            }
            if result.problem != nil { result.notBackedUp = names() }
            out.destinations.append(result)
        }
        // A clip already in the Videos folder is safe only while it is still there at its size and verified on every destination.
        let live = videos.values.filter { $0.removed == nil }
        let knownVideoShas = Set(videos.values.map(\.sha256))
        let safeVideoShas = Set(live.filter { e in
            guard !destinations.isEmpty, OriginalsIndex.stillThere(e, in: videosFolder) else { return false }
            return destinations.allSatisfy { d in
                guard trusted.contains(d.id), let target = expected[d.id],
                      let row = backups.destinations[d.id]?.videos?.rows[e.path], row.state == .verified, row.sha256 == e.sha256 else { return false }
                let there = target.originals.deletingLastPathComponent().appending(path: VideosFolder.folderName, directoryHint: .isDirectory)
                return isThere(e.path, size: e.size, under: there)
            }
        }.map(\.sha256))
        if let source {
            out.hadSource = true
            var unlisted: [URL] = []
            guard let listed = Library.candidates(in: source, limit: entryLimit, unreadable: { unlisted.append($0) }) else {
                out.refusal = "That folder holds more than \(entryLimit.formatted()) files and folders. Verify the card, or the folder of one shoot. Nothing was read."
                return out
            }
            if let first = unlisted.first {
                out.refusal = "A folder in that folder could not be read (\(Ingest.relative(first, in: source))), so what it holds can't be checked and the folder can't be said to be verified. Nothing was hashed."
                return out
            }
            let files = listed.filter { !sidecarExtensions.contains($0.pathExtension.lowercased()) }
            let bytes = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            guard bytes <= byteLimit else {
                out.refusal = "That folder holds \(IngestJob.bytes(bytes)) of photos and clips, more than the \(IngestJob.bytes(byteLimit)) one call verifies. Verify the folder of one shoot at a time. Nothing was read."
                return out
            }
            let known = Set(originals.map(\.sha256))
            let removed = Set(index.values.filter { $0.removed != nil }.map(\.sha256))
            let rowNames = Set(originals.map { Ingest.baseName($0.name) })
            var seen: Set<String> = []
            for url in files {
                if cancel.isCancelled { out.cancelled = true; return out }
                let name = url.lastPathComponent
                let video = isVideo(name)
                let sha: String
                do { sha = try Ingest.hash(url, cancel: cancel) } catch is CancellationError {
                    out.cancelled = true
                    return out
                } catch {
                    out.failures.append(Failure(name: name, kind: "unreadable"))
                    continue
                }
                if video { out.videos.files += 1 } else { out.photos.files += 1 }
                guard seen.insert(name + "\n" + sha).inserted else {
                    if video { out.videos.duplicates += 1 } else { out.photos.duplicates += 1 }
                    continue
                }
                if video { out.videos.unique += 1 } else { out.photos.unique += 1 }
                if known.contains(sha) { continue }
                if removed.contains(sha) { out.deletedEarlier.append(name) }
                else if safeVideoShas.contains(sha) { out.inVideosFolder.append(name) }
                else if knownVideoShas.contains(sha) { out.failures.append(Failure(name: name, kind: "video_not_safe")) }
                else { out.failures.append(Failure(name: name, kind: rowNames.contains(name) ? "conflict" : "missing")) }
            }
        }
        return out
    }
}
