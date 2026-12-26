//
//  ArtemisRenameTool.swift
//  LightTable
//
//  LT-PHOTOSHOOT-RENAME: rename_photoshoot. Its dry run (the default) is the rename's own plan, written nowhere: the
//  checks, each final's old and new name with its hash, the folders that move and what is skipped. Without dry_run it
//  always asks, orange, whatever the switches: nothing happens until the user chooses Do It in LightTable, which starts
//  the background job (ShootRenameJob) and returns; list_photoshoots then shows the new name and its aliases.
//

import Foundation

extension ArtemisTools {
    static let renameToolNames = ["rename_photoshoot"]

    var renameTools: [Tool] {
        [Tool(name: "rename_photoshoot",
              description: "Rename a photoshoot everywhere, in the background in LightTable: its name (the old one kept as an alias: list_photoshoots, the search and finals-meta.json's aliases still find it), its finals' file prefix (each final copied to its new name, hashed against the original before the original is set aside, never moved in place), its records (picks, stars, flags, words, gallery order, licences, featured image), its folder on disk in iCloud, on the RAW Workbench and on the Photography Vault (renamed in place, the same folder), the Vault's finals, and the Finals to Photos sync's record (Photos keeps its old titles). A journal lets it carry on after a quit or crash (the user chooses Resume or Roll Back on the photoshoot's banner); any failed check puts everything back. Once every check holds (each set-aside original matches its renamed copy in Finals and on the Vault, the Photos record confirmed, no old folder left, rename-map-<date>.json beside the photoshoot and on the Vault) the set-aside originals go to the Trash, never deleted. A photoshoot with no Finals folder renames no finals, and a new name whose folder name stays the same (or differs only in case) moves no folder; the rest still runs. Settings › About's name field starts this same job after its own confirmation, and set_photoshoot_about no longer renames. dry_run (true by default) returns the plan: planned (each {from, to, bytes, sha256}), skipped (with why: a sidecar beside it, or the new name taken), folders ({step, from, to}, none when the folder name stays), prefix {old, new}, folder_name, slug and notes, and nothing is written. dry_run false always needs confirmation: nothing happens until the user chooses Do It in LightTable; it then starts and returns, and the photoshoot's banner shows how far it has got. Refused while an ingest, backup, Clean Up, Vault copy, publish, Mobile Mirror pass, export or Finals to Photos sync runs, while it is checked out to the Local RAW Workbench, when the RAW Workbench or Vault drive isn't connected, when a file is still in iCloud, when the name is (or was) another photoshoot's, or when a folder of the new name is there already. Without new_name it answers how the last rename of the photoshoot went (read only): state (running, stopped, rolling_back, rolled_back, done), step, renamed, planned, hashes_ok, aliases_written, skipped, trashed (each Trash path), map, folders, notes and problem, for the ledger row.",
              inputSchema: ["type": "object", "properties": [
                "photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."],
                "new_name": ["type": "string", "description": "The new name as shown, e.g. Forest Cabin (Elba). Left out: the last rename's report."],
                "folder_name": ["type": "string", "description": "The folder name on disk (optional; by default the new name without brackets, e.g. Forest Cabin Elba)."],
                "dry_run": ["type": "boolean", "description": "true (the default): only the plan; false: ask the user, then rename."]],
                "required": ["photoshoot"], "additionalProperties": false],
              mayNeedConfirmation: true) { [self] a in try await renamePhotoshoot(a) }]
    }

    private func renamePhotoshoot(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "new_name", "folder_name", "dry_run"])
        let shoot = try photoshootArgument(a)
        guard a["new_name"] != nil else {
            // No new name: how the last rename of this photoshoot went (read only).
            guard let journal = library.renameJob(for: shoot)?.journal ?? Library.renameJournalURL(id: shoot.record.id).flatMap(ShootRename.read) else {
                throw ToolError("No rename of this photoshoot is recorded. Give new_name to plan one.")
            }
            return .ok(Self.renameJSON(ShootRename.report(journal)))
        }
        guard let newName = try optionalString(a, "new_name")?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty, !Self.hasHiddenCharacters(newName) else {
            throw ToolError("new_name is the new name as shown, plain text with no control characters.")
        }
        let folderName = try optionalString(a, "folder_name")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dryRun: Bool
        switch a["dry_run"] {
        case nil, .null?: dryRun = true
        case let .bool(value)?: dryRun = value
        default: throw ToolError("dry_run must be true or false.")
        }
        let plan = await library.planRename(shoot, newName: newName, folderName: folderName)
        if let refusal = plan.refusal { throw ToolError(refusal) }
        guard let journal = plan.journal else { throw ToolError("Nothing would be renamed.") }
        if dryRun { return .ok(Self.renamePlanJSON(journal)) }
        return try ask(ArtemisAsk(title: "Rename the photoshoot \u{201C}\(shoot.record.name)\u{201D} to \u{201C}\(journal.to)\u{201D}?",
                                  facts: [.init("Photoshoot", shoot.record.name), .init("New name", journal.to), .init("Folder on disk", journal.folderName),
                                          .init("Finals renamed", "\(journal.files.count), each copied and checked first" + (journal.skipped.isEmpty ? "" : "; \(journal.skipped.count) left as they are")),
                                          .init("Folders", "\(journal.folders.count) renamed in place (iCloud, RAW Workbench, Vault)")],
                                  footer: "The old name is kept as an alias. The old finals go to the Trash only once every check holds."),
                       .renamePhotoshoot(shoot: shoot.id, newName: journal.to, folderName: journal.folderName))
    }

    /// The report's plain values as JSON.
    static func renameJSON(_ value: Any) -> JSON {
        switch value {
        case let b as Bool: return .bool(b)
        case let n as Int: return .number(Double(n))
        case let n as Int64: return .number(Double(n))
        case let s as String: return .string(s)
        case let list as [Any]: return .array(list.map(renameJSON))
        case let dict as [String: Any]: return .object(dict.mapValues(renameJSON))
        default: return .null
        }
    }

    static func renamePlanJSON(_ j: ShootRename.Journal) -> JSON {
        ["dry_run": true, "from": .string(j.from), "to": .string(j.to), "folder_name": .string(j.folderName), "slug": .string(j.slug),
         "prefix": ["old": .array(j.prefix.old.map(JSON.string)), "new": .string(j.prefix.new)],
         "planned": .array(j.files.map { ["from": .string($0.from), "to": .string($0.to), "bytes": .number(Double($0.bytes)), "sha256": .string($0.sha256Before)] }),
         "skipped": .array(j.skipped.map(JSON.string)), "notes": .array(j.notes.map(JSON.string)),
         "folders": .array(j.folders.keys.sorted().compactMap { key in j.folders[key].map { ["step": .string(key), "from": .string($0.from), "to": .string($0.to)] } })]
    }
}

extension Library {
    /// rename_photoshoot's Do It: the same checks again, then the job starts. Nil when started, else why not.
    func artemisRename(_ id: Photoshoot.ID, newName: String, folderName: String) async -> String? {
        guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was renamed." }
        return await startRename(shoot, newName: newName, folderName: folderName)
    }
}
