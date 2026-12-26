//
//  ArtemisIngestTools.swift
//  LightTable
//
//  MCP slice 1 (lt-mcp1): Artemis makes a photoshoot (create_photoshoot), copies a card or folder into it (ingest) and
//  follows the copy (get_job). Behind Settings › Artemis › "Allow Artemis to ingest and back up", read on every call
//  and off until the user turns it on: off, the two writes only ask (needs_confirmation, ArtemisRequest) and Do It runs
//  them; on, they run at once. Both go through the window's own code: New Photoshoot's plan and Library.createPhotoshoot,
//  and Library.startIngest with Ingest.run's checks and dedupe, so nothing is ever replaced or deleted.
//

import Foundation

extension ArtemisTools {
    static let ingestToolNames = ["create_photoshoot", "ingest", "get_job", "set_photoshoot_about", "set_raw_workbench", "migrate_originals",
                                  "add_existing_photoshoot", "copy_originals_named"]

    var ingestTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]
        let allow = " Runs at once when Allow the assistant to ingest and back up is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        return [
            Tool(name: "create_photoshoot",
                 description: "Make a new photoshoot as New Photoshoot does: its folder with Finals, Collages and Videos, photoshoot.json, and its RAW Workbench folder (its Originals), set at creation: originals_folder, or by default the persona's RAW Workbench folder for that name. No gallery is made or linked: only the user sends the whole Finals folder to a gallery (Send finals to gallery in the Finals view). Refused when a folder it would make is there already, or when there is no RAW Workbench folder for it." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "persona": ["type": "string", "description": "A persona id from list_personas."],
                    "name": ["type": "string", "description": "The photoshoot's name, which is also its folders' name."],
                    "kind": ["type": "string", "enum": .array(GalleryType.allCases.map { .string($0.rawValue) })],
                    "client": ["type": "string", "description": "A client id, for a client photoshoot (optional)."],
                    "originals_folder": ["type": "string", "description": "Optional: an absolute path, not there yet, for its own RAW Workbench folder, inside a folder that is there."],
                    "source_path": ["type": "string", "description": "Optional: an absolute path to a card or folder, there now, whose photos and clips are then copied in as ingest does (follow it with get_job). The source is only read."]],
                    "required": ["persona", "name", "kind"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await createPhotoshoot(a) },
            Tool(name: "ingest",
                 description: "Copy the photos and video clips in a card or folder into a photoshoot's RAW Workbench folder, as Ingest Another Card does: each copy is checked by reading it back; a file already there with the same name and bytes is skipped (already_there); a file with the same name and other bytes is a conflict: the one there is never replaced. The source is only read and must be outside the photoshoot's RAW Workbench folder. A photoshoot with no RAW Workbench folder gets one made and recorded first, where New Photoshoot would put it (<persona's RAW Workbench folder>/<photoshoot name>), with no question; refused when its drive is not attached or a folder of that name is already there. One run per photoshoot. Returns at once with files_planned; follow it with get_job." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "source_path": ["type": "string", "description": "An absolute path to the card or folder, there now."]],
                    "required": ["photoshoot", "source_path"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await ingest(a) },
            Tool(name: "get_job",
                 description: "How a photoshoot's ingest is going: running, stopping, files and bytes done of the total, eta, current_file, the journal's status and whether it can be resumed; once it has ended, result: copied, already_there (count and the first 20 names), deleted_earlier, conflicts (same name, other bytes: names, each with kept_as, where the card's file was copied beside the one there, which is unchanged), failed (with reasons) and not_reached. Once its summary is closed in LightTable, the last result is still given until LightTable quits (job: finished_earlier_this_session). Read only; poll it.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                .ok(try await getJob(a))
            },
            Tool(name: "set_raw_workbench",
                 description: "Give an existing photoshoot that has no RAW Workbench folder one, so ingest can copy into it: folder, an absolute path to a folder that is there now (it may already hold the photoshoot's originals; they are read where they are). A record only edit: photoshoot.json's RAW Workbench folder is set, a copy of photoshoot.json is kept beside it first, and no file or folder is made, moved, copied or deleted. Refused for a photoshoot that has one already (Relocate Originals in LightTable changes it), a relinked or example photoshoot, and a folder a RAW Workbench folder can't be: in iCloud or a cloud folder, on a network drive, a card or other removable disk, inside a photoshoot's folder or a Finals folder, inside or holding another photoshoot's RAW Workbench folder, or in the Photography Vault or a backup destination." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "folder": ["type": "string", "description": "An absolute path to the folder, there now."]],
                    "required": ["photoshoot", "folder"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try setRawWorkbench(a) },
            Tool(name: "migrate_originals",
                 description: "Copy a photoshoot's originals onto the RAW Workbench when it reads them in place from somewhere else (a network share, another disk), as Copy Originals to RAW Workbench in its Settings does. dry_run (default true) only lists what it would do: originals and sidecars, bytes, the destination (where New Photoshoot would put its RAW Workbench folder) and the space free there; nothing is written. With dry_run false it always needs confirmation in LightTable: each file is copied keeping its path inside the folder (so picks and edits keep their keys), with its XMP and other sidecars, each checked by SHA-256 read back; only when every file checks out are originals.json and then photoshoot.json changed (a copy of each kept beside it). The source is only read, never changed or deleted; the copy is never removed. Refused for a relinked or example photoshoot, one on the RAW Workbench already, while an ingest, backup, clean-up or export runs, or when the Workbench drive is not attached or a folder of that name is there.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "dry_run": ["type": "boolean", "description": "true (the default) lists only; false asks the user to copy."]],
                    "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await migrateOriginals(a) },
        ] + aboutTools + addExistingTools + namedCopyTools
    }

    // MARK: The tools

    private func createPhotoshoot(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["persona", "name", "kind", "client", "originals_folder", "source_path"])
        guard let name = try optionalString(a, "name"), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError("Say the photoshoot's name.") }
        let kind = try pick(GalleryType.self, a, "kind")
        var workbench: URL?
        if try optionalString(a, "originals_folder") != nil { workbench = try absolutePath(a, "originals_folder") }
        var asked = ArtemisRequest.NewPhotoshoot(persona: try optionalString(a, "persona") ?? "", name: name, kind: kind,
                                                 client: try optionalString(a, "client"), workbench: workbench)
        if try optionalString(a, "source_path") != nil { asked.source = try folder(a, "source_path") }
        // Checked now, so a request that can't be done is never asked; worked out again on Do It.
        let plan = try await library.artemisPlan(asked)
        if let source = asked.source, let dump = plan.photoDump.folder,
           let refusal = library.originalsSourceRefusal(source, shootFolder: plan.finals.folder ?? dump, into: dump) {
            throw ToolError("source_path: " + refusal.replacingOccurrences(of: "Nothing was copied.", with: "Nothing was made."))
        }
        let copying = asked.source.map { " Then the photos and clips in \(PhotoshootPlan.shown($0)) are copied in, each checked; the source is not changed." } ?? ""
        guard switches.ingest else {
            var asked = asked
            (asked.shownFolder, asked.shownWorkbench) = (plan.finals.folder, plan.photoDump.folder)
            let finals = plan.finals.folder.map(PhotoshootPlan.shown) ?? ""
            let dump = plan.photoDump.folder.map(PhotoshootPlan.shown) ?? ""
            return try ask(ArtemisAsk(title: "Make the photoshoot \u{201C}\(plan.name)\u{201D}?",
                                      facts: [.init("Kind", kind.label), .init("Persona", plan.persona.name), .init("Folder", finals),
                                              .init("\(RawWorkbench.name) folder", dump)],
                                      footer: "Makes these folders and photoshoot.json. Nothing there now is changed." + copying),
                           .createPhotoshoot(asked))
        }
        let (made, planned) = try await library.artemisCreateCopying(asked)
        let shoot = library.photoshoot(made.id) ?? made
        var out: [String: JSON] = ["photoshoot": .string(Self.id(of: shoot)), "name": .string(shoot.record.name), "kind": .string(shoot.record.kind.rawValue),
                                   "persona": .string(shoot.record.persona), "finals_folder": .string(shoot.record.finalsPath),
                                   "originals_folder": .string(shoot.record.photoDumpPath)]
        if let planned { out["files_planned"] = .number(Double(planned)) }
        return .ok(.object(out))
    }

    private func ingest(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "source_path"])
        let shoot = try photoshootArgument(a)
        let source = try folder(a, "source_path")
        try library.artemisIngestCheck(shoot, from: source)
        guard switches.ingest else {
            return try ask(ArtemisAsk(title: "Copy a card into \u{201C}\(shoot.record.name)\u{201D}?",
                                      facts: [.init("Photoshoot", shoot.record.name), .init("From", PhotoshootPlan.shown(source)),
                                              .init("Into", "its \(RawWorkbench.name) folder"), .init("What", "the photos and video clips")],
                                      footer: "Each copy is checked. Nothing on the card or in the photoshoot is replaced or deleted."),
                           .ingest(shoot: shoot.id, source: source))
        }
        let planned = try await library.artemisIngest(shoot, from: source)
        return .ok(["photoshoot": .string(Self.id(of: shoot)), "files_planned": .number(Double(planned)), "started": true])
    }

    private func migrateOriginals(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "dry_run"])
        let shoot = try photoshootArgument(a)
        let dryRun: Bool
        switch a["dry_run"] {
        case nil, .null?: dryRun = true
        case let .bool(on)?: dryRun = on
        default: throw ToolError("dry_run must be true or false.")
        }
        let plan = try await library.originalsMigrationPlan(shoot)
        guard dryRun else {
            let size = ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
            return try ask(ArtemisAsk(title: "Copy \u{201C}\(shoot.record.name)\u{201D}'s originals onto the \(RawWorkbench.name)?",
                                      facts: [.init("From", PhotoshootPlan.shown(plan.source)), .init("Into", PhotoshootPlan.shown(plan.destination)),
                                              .init("What", "\(plan.originals) originals and \(plan.sidecars) sidecars (\(size))")],
                                      footer: plan.lines.dropFirst().joined(separator: " ")),
                           .migrateOriginals(shoot: shoot.id, destination: plan.destination))
        }
        return .ok(["photoshoot": .string(Self.id(of: shoot)), "dry_run": true, "source": .string(plan.source.path),
                    "destination": .string(plan.destination.path), "originals": .number(Double(plan.originals)),
                    "sidecars": .number(Double(plan.sidecars)), "bytes": .number(Double(plan.bytes)),
                    "free_bytes": plan.freeSpace.map { .number(Double($0)) } ?? .null,
                    "files": .array(plan.files.prefix(50).map(JSON.string)), "lines": .array(plan.lines.map(JSON.string))])
    }

    private func setRawWorkbench(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "folder"])
        let shoot = try photoshootArgument(a)
        let folder = try self.folder(a)
        try library.artemisWorkbenchCheck(shoot, folder)
        guard switches.ingest else {
            return try ask(ArtemisAsk(title: "Set \u{201C}\(shoot.record.name)\u{201D}'s \(RawWorkbench.name) folder?",
                                      facts: [.init("Photoshoot", shoot.record.name), .init("Folder", PhotoshootPlan.shown(folder))],
                                      footer: "Only photoshoot.json changes (a copy of it is kept beside it first). No file or folder is made, moved, copied or deleted."),
                           .setRawWorkbench(shoot: shoot.id, folder))
        }
        let after = try library.artemisSetWorkbench(shoot, folder)
        return .ok(["photoshoot": .string(Self.id(of: after)), "originals_folder": .string(after.record.photoDumpPath), "record_only": true])
    }

    private func getJob(_ a: [String: JSON]) async throws -> JSON {
        try only(a, ["photoshoot"])
        let shoot = try photoshootArgument(a)
        let job = library.ingestJob(for: shoot)
        var status: JSON = .null
        var resumable = false
        if job?.running == true {
            status = "running"
        } else {
            // Off the main thread: the journal of a large card is a big file.
            let folder = shoot.folder
            let read = await Task.detached(priority: .userInitiated) { () -> (String, Bool, Int, Int)? in
                guard let run = IngestJournal.read(in: folder) else { return nil }
                return (run.status.rawValue, !run.newer && run.status.resumable && run.verified < run.rows.count, run.verified, run.rows.count)
            }.value
            if let read { (status, resumable) = (.string(read.0), read.1) }
            // Review fix: after a relaunch there is no job, only the journal; said as that, never as zeroed counters.
            if job == nil {
                let kept = library.finishedIngests[shoot.id]
                let note = kept == nil
                    ? "No ingest has run into this photoshoot since LightTable opened. journal_status and the journal_ counts are the last run's, from its ingest-run.json; null when there is none."
                    : "This photoshoot's last ingest finished earlier this session and its summary was closed in LightTable; result is that run's. journal_status and the journal_ counts are from its ingest-run.json."
                return ["photoshoot": .string(Self.id(of: shoot)), "running": false,
                        "job": kept == nil ? "none_since_launch" : "finished_earlier_this_session", "note": .string(note),
                        "journal_status": status, "resumable": .bool(resumable),
                        "journal_files_verified": read.map { .number(Double($0.2)) } ?? .null,
                        "journal_files_total": read.map { .number(Double($0.3)) } ?? .null, "result": kept.map { self.result(of: $0) } ?? .null]
            }
        }
        var result: JSON = .null
        if let finished = job?.result { result = self.result(of: finished) }
        return ["photoshoot": .string(Self.id(of: shoot)), "job": "since_launch", "running": .bool(job?.running == true), "stopping": .bool(job?.stopping == true),
                "files_done": .number(Double(job?.filesDone ?? 0)), "files_total": .number(Double(job?.filesTotal ?? 0)),
                "bytes_done": .number(Double(job?.bytesDone ?? 0)), "bytes_total": .number(Double(job?.bytesTotal ?? 0)),
                "eta": job?.eta.map(JSON.string) ?? .null, "current_file": job.map { .string($0.name) } ?? .null,
                "journal_status": status, "resumable": .bool(resumable), "result": result]
    }

    // MARK: Helpers

    func photoshootArgument(_ a: [String: JSON]) throws -> Photoshoot {
        guard let id = try optionalString(a, "photoshoot") else { throw ToolError("Say which photoshoot, by its id from list_photoshoots.") }
        guard let shoot = library.allPhotoshoots.first(where: { Self.id(of: $0) == id }), !shoot.isDemo else {
            throw ToolError("No photoshoot with id \"\(id)\" (examples can't be used). list_photoshoots gives the ids.")
        }
        return shoot
    }

    /// Holds the request for the window's question: every confirmed tool asks through here. ASK-UX-b: under a sheet or
    /// alert, or behind another request, it is queued, never refused; the same request twice is one request. `then` is
    /// added to Artemis's answer only.
    func ask(_ question: ArtemisAsk, _ action: ArtemisRequest.Action, then: String? = nil) throws -> ToolResult {
        let after = then.map { "\n" + $0 } ?? ""
        if let waiting = library.waitingArtemisRequest(for: action) {
            let approved = library.artemisRunner?.row(waiting.id) != nil
            return .needsConfirmation(PendingItem(id: waiting.id, summary: waiting.summary + "\n" + (approved ? ArtemisRequest.alreadyApproved : ArtemisRequest.alreadyWaiting) + after))
        }
        let request = ArtemisRequest(id: UUID().uuidString, ask: question, action: action)
        if let refusal = library.ask(request, holdBack: underSheet()) { throw ToolError(refusal) }
        let ahead = library.artemisPosition(request.id) ?? 0
        let queued = ahead > 0 || library.artemisRequest?.id != request.id ? "\n" + ArtemisRequest.queued(ahead) : ""
        return .needsConfirmation(PendingItem(id: request.id, summary: request.summary + queued + after))
    }

    /// ASK-UX-d: get_request, so Artemis can learn what became of a request it made (the pending id it was answered with).
    var requestTools: [Tool] {
        [Tool(name: "get_request",
              description: "What became of a request that answered needs_confirmation, by its pending id: state shown (first in the approvals list) or queued (with ahead, how many are before it), with list_open (true while the approvals list is up in LightTable, false when the user closed it with Later or it waits behind another sheet), approved (the user chose Do It; it waits for its turn: backups and Send Finals to Vault one after another, ingest and named copy one after another per photoshoot, the request before it on the same photoshoot, every licence change before it, and a listing or settings change waits for every request before it and holds every one after it; stop_backup and the gallery edit grant never wait), running (started; note says how far a batch of backups has got), done (the user chose Do It and it worked), failed (Do It, with note: what went wrong), declined (Don't in the approvals list), expired (it waited more than \(Int(ArtemisRequest.lifetime / 3600)) hours and was never done), dropped (worked out again when shown, it would change nothing; or not started because an earlier request in its chain, of the same photoshoot or of the same buyer failed, or LightTable quit before it started; note says why) or unknown (never asked, LightTable restarted since, or one of the oldest of the last \(ArtemisRequest.outcomesKept) that ended). Waiting ones give question (its text), asked_at and expires_at; ended ones give at. Read only.",
              inputSchema: ["type": "object", "properties": ["id": ["type": "string", "description": "The pending id from the needs_confirmation answer."]],
                            "required": ["id"], "additionalProperties": false]) { [self] a in
            try only(a, ["id"])
            guard let id = try optionalString(a, "id")?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { throw ToolError("Give the request's id.") }
            return .ok(requestAnswer(id))
        }]
    }

    func requestAnswer(_ id: String, now: Date = .now) -> JSON {
        library.dropExpiredArtemisRequests(now: now)
        // MULTI-c: ticked and Do It clicked: approved while it waits for its chain, running once started.
        if let row = library.artemisRunner?.row(id), row.state == .waiting || row.state == .running {
            let note = library.artemisExportProgress[id] ?? library.artemisOutcomes[id]?.note
            return ["id": .string(id), "state": .string(row.state == .waiting ? "approved" : "running"),
                    "list_open": .bool((library.artemisRequest != nil || library.artemisBatchRunning) && !library.artemisLater),
                    "question": .string(row.request.summary), "note": note.map(JSON.string) ?? .null]
        }
        // MCP-EDIT: an export under way (run at once, or by a single Do It).
        if let progress = library.artemisExportProgress[id] {
            return ["id": .string(id), "state": "running", "note": .string(progress)]
        }
        if let ahead = library.artemisPosition(id), let request = library.artemisWaiting.first(where: { $0.id == id }) {
            let shown = library.artemisRequest?.id == id
            return ["id": .string(id), "state": .string(shown ? "shown" : "queued"), "ahead": .number(Double(ahead)),
                    "list_open": .bool(library.artemisRequest != nil && !library.artemisLater),
                    "question": .string(request.summary), "asked_at": .string(request.asked.ISO8601Format()),
                    "expires_at": .string(request.asked.addingTimeInterval(ArtemisRequest.lifetime).ISO8601Format())]
        }
        guard let outcome = library.artemisOutcomes[id] else { return ["id": .string(id), "state": "unknown"] }
        return ["id": .string(id), "state": .string(outcome.state.rawValue), "note": outcome.note.map(JSON.string) ?? .null,
                "at": .string(outcome.at.ISO8601Format())]
    }

    /// A finished run's counts, from its IngestResult. A conflict is a copy Ingest.run made beside a file of the same
    /// name and other bytes (IngestResult.conflicts, recorded as it copied): the file there was left as it was. Read
    /// from the job's own result, or the Library's kept one once Done put the job away, never from anything kept here.
    private func result(of result: IngestResult) -> JSON {
        let conflicts = result.conflicts
        let there = result.skipped.filter { $0.reason == PhotoshootIngestWords.alreadyHere }
        return [
            "copied": .number(Double(result.copied.count - conflicts.count)),
            "already_there": ["count": .number(Double(there.count)), "names": .array(there.prefix(20).map { .string($0.name) })],
            "deleted_earlier": ["count": .number(Double(result.skipped.count - there.count))],
            "conflicts": ["count": .number(Double(conflicts.count)),
                          "names": .array(conflicts.map { ["name": .string($0.name), "kept_as": .string($0.keptAs)] })],
            "failed": ["count": .number(Double(result.failed.count)),
                       "reasons": .array(result.failed.prefix(50).map { ["name": .string($0.name), "reason": .string(PhotoBomb.plain($0.reason))] })],
            "not_reached": .number(Double(result.notReached)), "stopped": .bool(result.stopped), "card_removed": .bool(result.cardRemoved),
            "no_space": result.noSpace.map(JSON.string) ?? .null, "index_problem": result.indexProblem.map(JSON.string) ?? .null]
    }
}

extension Library {
    /// Whether `path` is `root` or inside it, each spelt as the working-copy checks spell a folder.
    nonisolated static func isInside(_ path: String, _ root: String) -> Bool {
        URL(fileURLWithPath: workingCopyKey(path)).pathComponents.starts(with: URL(fileURLWithPath: workingCopyKey(root)).pathComponents)
    }

    /// Whether the nearest folder that is there, at or above `url`, is on a card or other removable disk.
    nonisolated static func removableVolume(_ url: URL) -> Bool {
        var folder = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder = folder.deletingLastPathComponent() }
        return (try? folder.resourceValues(forKeys: [.volumeIsRemovableKey]).volumeIsRemovable) == true
    }

    /// The Photography Vault and every backup destination's folder, each with what it is called.
    private var vaultAndBackupRoots: [(path: String, what: String)] {
        var out = places.backups.compactMap { d in
            d.root.map { (path: $0.path, what: d.id == PhotographyVault.destinationID ? "the \(PhotographyVault.name)" : "the backup destination \u{201C}\(d.name)\u{201D}") }
        }
        if let vault = places.photographyVault?.path { out.append((path: vault, what: "the \(PhotographyVault.name)")) }
        return out
    }

    /// Review fix (item 3): why a new photoshoot's own RAW Workbench folder may not be at `url`, or nil: never on a card
    /// or other removable disk, inside a photoshoot's folder or a Finals folder, inside another photoshoot's working
    /// copy, or inside the Photography Vault or a backup destination.
    func artemisWorkbenchRefusal(_ url: URL) -> String? {
        if artemisIsRemovable(url) { return "That folder is on a card or other removable disk; a \(RawWorkbench.name) folder can't be there." }
        if let s = photoshoots.first(where: { Self.isInside(url.path, $0.folder.path) }) {
            return "That folder is inside the photoshoot \u{201C}\(s.record.name)\u{201D}'s own folder, with its Finals."
        }
        let finals = visiblePersonas.compactMap(\.finalsFolder?.path) + [places.finalsClientsFolder?.path].compactMap { $0 }
        if finals.contains(where: { Self.isInside(url.path, $0) }) { return "That folder is inside a Finals folder." }
        if let s = photoshoots.first(where: { !$0.record.photoDumpPath.isEmpty && Self.isInside(url.path, $0.record.photoDumpPath) }) {
            return "That folder is inside the photoshoot \u{201C}\(s.record.name)\u{201D}'s \(RawWorkbench.name) folder."
        }
        if let place = vaultAndBackupRoots.first(where: { Self.isInside(url.path, $0.path) }) { return "That folder is inside \(place.what)." }
        return nil
    }

    /// New Photoshoot's own plan for what Artemis asked, worked out as the sheet works it out (the destinations off the
    /// main thread). Throws why it can't be made; a plan without a RAW Workbench folder is always refused.
    func artemisPlan(_ asked: ArtemisRequest.NewPhotoshoot) async throws -> PhotoshootPlan {
        guard let persona = visiblePersonas.first(where: { $0.id == asked.persona }), !persona.isExample else {
            throw ToolError("No persona with that id (examples can't be used). list_personas gives the ids.")
        }
        var client: Client?
        if let id = asked.client {
            guard let found = allClients.first(where: { $0.id == id }) else { throw ToolError("No client with that id. Nothing was made.") }
            client = found
        }
        // Review fix (item 9): in the plan, so it is asked when Artemis asks and again on Do It.
        if let workbench = asked.workbench,
           let refusal = artemisWorkbenchPlace(workbench.deletingLastPathComponent()) ?? artemisWorkbenchRefusal(workbench) {
            throw ToolError(refusal + " Nothing was made.")
        }
        let destinations = await PhotoshootPlan.checkDestinations(name: asked.name, persona: persona, client: client, destinations: places.backups)
        let plan = PhotoshootPlan.make(name: asked.name, kind: asked.kind, persona: persona, client: client, places: places,
                                       destinations: destinations, workbench: asked.workbench)
        if let problem = plan.problem { throw ToolError(problem + " Nothing was made.") }
        guard plan.photoDump.folder != nil else { throw ToolError("There is no \(RawWorkbench.name) folder for it. Nothing was made.") }
        return plan
    }

    func artemisCreate(_ asked: ArtemisRequest.NewPhotoshoot) async throws -> Photoshoot {
        let plan = try await artemisPlan(asked)
        func same(_ a: URL?, _ b: URL?) -> Bool { a?.standardizedFileURL.path == b?.standardizedFileURL.path }
        if asked.shownFolder != nil || asked.shownWorkbench != nil,
           !same(asked.shownFolder, plan.finals.folder) || !same(asked.shownWorkbench, plan.photoDump.folder) {
            throw ToolError("The folders it would be made in have changed since the assistant asked (a persona's or client's folder was changed), so nothing was made. Ask the assistant again.")
        }
        let record: PhotoshootRecord
        do { record = try createPhotoshoot(plan) } catch { throw ToolError(error.localizedDescription) }
        guard let shoot = photoshoots.first(where: { $0.record.id == record.id }) else { throw ToolError("The photoshoot was made but is not listed.") }
        return shoot
    }

    /// IMPORT-WB: create_photoshoot, then the copy of its source_path in, when it has one. The count is nil without one.
    /// The source is checked first (where it is, what it holds), so one that can't be copied leaves no photoshoot behind.
    func artemisCreateCopying(_ asked: ArtemisRequest.NewPhotoshoot) async throws -> (Photoshoot, Int?) {
        if let source = asked.source {
            let plan = try await artemisPlan(asked)
            guard let folder = plan.finals.folder, let dump = plan.photoDump.folder else { throw ToolError("There is no folder for it. Nothing was made.") }
            if let refusal = originalsSourceRefusal(source, shootFolder: folder, into: dump) {
                throw ToolError(refusal.replacingOccurrences(of: "Nothing was copied.", with: "Nothing was made."))
            }
            do { _ = try await originalsToCopy(in: source) } catch {
                throw ToolError(((error as? ToolError)?.message ?? error.localizedDescription).replacingOccurrences(of: "Nothing was copied.", with: "Nothing was made."))
            }
        }
        let shoot = try await artemisCreate(asked)
        guard let source = asked.source else { return (shoot, nil) }
        do { return (shoot, try await copyIntoWorkbench(shoot, from: source)) } catch {
            throw ToolError("The photoshoot \u{201C}\(shoot.record.name)\u{201D} was made, but nothing was copied: \((error as? ToolError)?.message ?? error.localizedDescription)")
        }
    }

    /// MCP-RAWWB: why `folder` can't become the RAW Workbench folder of `shoot`, which has none, thrown. The same rules
    /// as create_photoshoot's originals_folder, and the folder must be there and hold no other photoshoot's.
    func artemisWorkbenchCheck(_ shoot: Photoshoot, _ folder: URL) throws {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more (examples can't be changed). Nothing was changed.") }
        if shoot.record.originalsRelinked { throw ToolError(RelocateOriginals.relinked) }
        guard shoot.record.photoDumpPath.isEmpty else {
            throw ToolError("This photoshoot has a \(RawWorkbench.name) folder already (\(PhotoshootPlan.shown(URL(fileURLWithPath: shoot.record.photoDumpPath)))); Relocate Originals in its Settings in LightTable changes it. Nothing was changed.")
        }
        guard PhotoshootPlan.isFolder(folder) else { throw ToolError("There is no folder at \(PhotoshootPlan.shown(folder)) now. Nothing was changed.") }
        if let refusal = artemisWorkbenchPlace(folder) ?? artemisWorkbenchRefusal(folder) { throw ToolError(refusal + " Nothing was changed.") }
        if let other = allPhotoshoots.first(where: { $0.id != shoot.id && !$0.record.photoDumpPath.isEmpty && Self.isInside($0.record.photoDumpPath, folder.path) }) {
            throw ToolError("That folder holds the photoshoot \u{201C}\(other.record.name)\u{201D}'s \(RawWorkbench.name) folder. Nothing was changed.")
        }
        if allPhotoshoots.contains(where: { Self.isInside($0.folder.path, folder.path) }) {
            throw ToolError("That folder holds a photoshoot's own folder. Nothing was changed.")
        }
    }

    /// Sets it, checked again first: only photoDumpPath in photoshoot.json, after a copy of the record beside it.
    @discardableResult
    func artemisSetWorkbench(_ shoot: Photoshoot, _ folder: URL, now: Date = .now) throws -> Photoshoot {
        try artemisWorkbenchCheck(shoot, folder)
        guard let shoot = photoshoot(shoot.id) else { throw ToolError("That photoshoot is not listed any more, so nothing was changed.") }
        let url = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        guard let old = JSONFile.read(url) else { throw ToolError("photoshoot.json can't be read now, so nothing was changed.") }
        if let refusal = JSONFile.refusal(old, name: PhotoshootRecord.fileName, current: PhotoshootRecord.currentVersion) {
            throw ToolError("\(refusal.localizedDescription). Nothing was changed.")
        }
        guard (old["photoDumpPath"] as? String ?? "").isEmpty else { throw ToolError("photoshoot.json has a \(RawWorkbench.name) folder already, so nothing was changed.") }
        do {
            try Relink.keepCopy(of: shoot.folder, before: "raw-workbench", now: now)
            try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = folder.standardizedFileURL.path
                return out
            }
        } catch {
            throw ToolError("The \(RawWorkbench.name) folder couldn't be set: \(error.localizedDescription)")
        }
        reloadPhotoshoots()
        return photoshoot(shoot.id) ?? shoot
    }

    // MARK: AUTO-RAWWB

    /// AUTO-RAWWB (replacing "offer, then ingest"): the RAW Workbench folder an ingest makes for a
    /// photoshoot that has none, where New Photoshoot would put it (the persona's RAW Workbench folder, or
    /// <location>/<persona>, or the Clients one, then the photoshoot's name), and the one folder above it to make first.
    /// Thrown: why it can't be made now. Nothing is made here.
    func workbenchToMake(for shoot: Photoshoot) throws -> (folder: URL, parentToMake: URL?) {
        let shoot = photoshoot(shoot.id) ?? shoot
        let nothing = " Nothing was copied."
        guard !shoot.isDemo else { throw ToolError("The example photoshoot can't be given a \(RawWorkbench.name) folder." + nothing) }
        if shoot.record.originalsRelinked { throw ToolError(RelinkWords.ingestRefused) }
        guard let persona = personas.persona(shoot.record.persona) else {
            throw ToolError("This photoshoot's persona is not known, so its \(RawWorkbench.name) folder can't be placed." + nothing)
        }
        let client = shoot.record.client.flatMap { id in allClients.first { $0.id == id } }
        let place = PhotoshootPlan.make(name: shoot.record.name, kind: shoot.record.kind, persona: persona, client: client,
                                        places: places, destinations: []).photoDump
        func driveMissing(_ root: URL) -> ToolError {
            let parts = root.standardizedFileURL.pathComponents
            let drive = parts.count > 2 && parts[1] == "Volumes" ? "The drive \u{201C}\(parts[2])\u{201D} is not attached" : "\(PhotoshootPlan.shown(root)) can't be reached"
            return ToolError("\(drive), so this photoshoot's \(RawWorkbench.name) folder can't be made. Attach it and try again." + nothing)
        }
        switch place.state {
        case .willCreate, .offline: break
        case .notSet:
            // A location that is set but not there leaves a persona without a folder of its own "not set" in the plan.
            if client == nil, persona.photoDumpFolder == nil, let location = places.rawWorkbench, !location.exists { throw driveMissing(location.url) }
            throw ToolError("No \(RawWorkbench.name) location is set for \(persona.name), so this photoshoot's \(RawWorkbench.name) folder can't be made. Set it in Settings." + nothing)
        case .unreachable: throw driveMissing(place.blocker ?? place.folder ?? URL(fileURLWithPath: "/"))
        case .missingParent:
            throw ToolError("\(PhotoshootPlan.shown(place.blocker ?? URL(fileURLWithPath: "/"))) is not there, so this photoshoot's \(RawWorkbench.name) folder can't be made." + nothing)
        case .exists:
            let path = place.folder.map { Self.workingCopyKey($0.path) }
            if let other = allPhotoshoots.first(where: { $0.id != shoot.id && !$0.record.photoDumpPath.isEmpty && Self.workingCopyKey($0.record.photoDumpPath) == path }) {
                throw ToolError("\(PhotoshootPlan.shown(place.folder!)) is the photoshoot \u{201C}\(other.record.name)\u{201D}'s \(RawWorkbench.name) folder, so it can't be this one's too. Rename one of the photoshoots, or give this one its own folder with set_raw_workbench." + nothing)
            }
            throw ToolError("A folder \(PhotoshootPlan.shown(place.folder!)) is already there; LightTable never takes over a folder it didn't make for this photoshoot. If it holds this photoshoot's originals, set it as its \(RawWorkbench.name) folder (set_raw_workbench); otherwise rename it." + nothing)
        }
        guard let folder = place.folder else {
            throw ToolError("This photoshoot's name can't be a folder's, so its \(RawWorkbench.name) folder can't be made." + nothing)
        }
        let above = (place.clientFolderToMake ?? folder).deletingLastPathComponent()
        if let refusal = workbenchRefusal(above.path) ?? artemisWorkbenchPlace(folder.deletingLastPathComponent()) ?? artemisWorkbenchRefusal(folder) {
            throw ToolError(refusal + nothing)
        }
        return (folder, place.clientFolderToMake)
    }

    /// AUTO-RAWWB: makes the folder `workbenchToMake` names (and the one above it when missing) and records it as
    /// set_raw_workbench does, with no question. What it made is taken away again (empty, just made) if recording fails.
    @discardableResult
    func makeWorkbench(for shoot: Photoshoot, now: Date = .now) throws -> Photoshoot {
        let (folder, parent) = try workbenchToMake(for: shoot)
        var made: [URL] = []
        do {
            for dir in [parent, folder].compactMap({ $0 }) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                made.append(dir)
            }
            return try artemisSetWorkbench(shoot, folder, now: now)
        } catch {
            for dir in made.reversed() { rmdir(dir.path) }
            throw error as? ToolError ?? ToolError("The \(RawWorkbench.name) folder \(PhotoshootPlan.shown(folder)) couldn't be made: \(error.localizedDescription) Nothing was copied.")
        }
    }

    /// Why Artemis may not ingest from `source` into the photoshoot now, thrown; nothing is read. AUTO-RAWWB: a
    /// photoshoot with no RAW Workbench folder is checked against the one the ingest will make.
    func artemisIngestCheck(_ shoot: Photoshoot, from source: URL, ownFolderAllowed: Bool = false, otherWorkbenchAllowed: Bool = false) throws {
        if ingestJob(for: shoot)?.running == true {
            throw ToolError("An ingest into this photoshoot is running; get_job shows how far it has got. Ask again once it has ended.")
        }
        let recorded = (photoshoot(shoot.id) ?? shoot).record.photoDumpPath
        let dump = recorded.isEmpty ? try workbenchToMake(for: shoot).folder : URL(fileURLWithPath: recorded)
        if let refusal = originalsSourceRefusal(source, shootFolder: shoot.folder, into: dump, insideOwnFolderAllowed: ownFolderAllowed,
                                                otherWorkbenchAllowed: otherWorkbenchAllowed) {
            throw ToolError(refusal)
        }
    }

    /// Why originals may not be copied from `source` into `workingCopy` for the photoshoot in `shootFolder` (made or
    /// still to be made), or nil. Never the working copy itself, the photoshoot's own folder (its Finals), another
    /// photoshoot's working copy, the Vault or a backup destination, inside or holding. `insideOwnFolderAllowed`: a folder
    /// strictly inside the photoshoot's own folder may be (Add an Existing Photoshoot's Originals often is), never the
    /// folder itself or one holding it. `otherWorkbenchAllowed` (MCP-MOVE, copy_originals_named only): another
    /// photoshoot's working copy may be read from (copy only); every other rule stays.
    func originalsSourceRefusal(_ source: URL, shootFolder: URL, into workingCopy: URL, insideOwnFolderAllowed: Bool = false,
                                otherWorkbenchAllowed: Bool = false) -> String? {
        let overlaps = { (root: String) in Self.isInside(source.path, root) || Self.isInside(root, source.path) }
        if overlaps(workingCopy.path) {
            return "That folder is inside the photoshoot's \(RawWorkbench.name) folder, or holds it. Choose a card or a folder outside it. Nothing was copied."
        }
        let strictlyInside = Self.isInside(source.path, shootFolder.path) && !Self.isInside(shootFolder.path, source.path)
        if overlaps(shootFolder.path), !(insideOwnFolderAllowed && strictlyInside) {
            return "That folder is the photoshoot's own folder (with its Finals), inside it, or holds it. Nothing was copied."
        }
        let id = shootFolder.standardizedFileURL
        if !otherWorkbenchAllowed, let other = photoshoots.first(where: { $0.id != id && !$0.record.photoDumpPath.isEmpty && overlaps($0.record.photoDumpPath) }) {
            return "That folder is the photoshoot \u{201C}\(other.record.name)\u{201D}'s \(RawWorkbench.name) folder, inside it, or holds it. Nothing was copied."
        }
        if let place = vaultAndBackupRoots.first(where: { overlaps($0.path) }) {
            return "That folder is \(place.what), inside it, or holds it. Nothing was copied."
        }
        return nil
    }

    /// All the photos and clips in `source`, listed off the main thread; thrown when it holds too many entries or none.
    func originalsToCopy(in source: URL) async throws -> [URL] {
        let limit = artemisSourceLimit
        guard let files = await Task.detached(priority: .userInitiated, operation: { Library.candidates(in: source, limit: limit) }).value else {
            throw ToolError("That folder holds more than \(limit.formatted()) files and folders. Choose the card, or the folder of one shoot. Nothing was copied.")
        }
        guard !files.isEmpty else { throw ToolError(OriginalsCopyWords.noneThere) }
        return files
    }

    /// Review fix (item 4): the most files and folders a source may hold, so listing it can't outlast the bridge call
    /// (a card of a few thousand photos is far below it; a whole disk is far above).
    static let maxSourceEntries = 50_000

    /// The card's photos and clips (Ingest.candidates), or nil when the folder holds more than `limit` entries. Off the
    /// main thread. `unreadable` is told each folder inside that could not be listed (verify_photoshoot refuses then);
    /// the listing itself skips it, as ingest always has.
    nonisolated static func candidates(in source: URL, limit: Int, unreadable: ((URL) -> Void)? = nil) -> [URL]? {
        let errorHandler = unreadable.map { tell in { (url: URL, _: any Error) -> Bool in tell(url); return true } }
        guard let walk = FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil,
                                                        options: [.skipsPackageDescendants],
                                                        errorHandler: errorHandler) else { return [] }
        var seen = 0
        for _ in DotNamed.visible(walk) {
            seen += 1
            if seen > limit { return nil }
        }
        return Ingest.candidates(in: source)
    }

    /// Lists the card's photos and clips off the main thread and starts the photoshoot's ingest with them. Returns how
    /// many files it plans; the copy carries on as the window's does.
    func artemisIngest(_ shoot: Photoshoot, from source: URL) async throws -> Int {
        try await copyIntoWorkbench(shoot, from: source)
    }
}
