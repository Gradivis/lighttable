//
//  ArtemisLocalWorkbenchTools.swift
//  LightTable
//
//  LOCAL-WB: Artemis checks a photoshoot out to the Local RAW Workbench card (checkout_photoshoot, a dry run by default
//  with the size against the card's free space), syncs it back (sync_back, always asked: it writes into the master) and
//  reads where it stands (get_checkout_status). Behind Settings › Artemis › "Allow Artemis to check out to the Local
//  RAW Workbench", off until the user turns it on; off, checkout only asks. Library's own code does the work
//  (LocalWorkbench.swift); nothing is ever deleted.
//

import Foundation

extension ArtemisTools {
    static let localWorkbenchToolNames = ["checkout_photoshoot", "sync_back", "get_checkout_status", "compare_workbench"]

    var localWorkbenchTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]
        let dryRun: JSON = ["type": "boolean", "description": "true (the default) reports only; false does it."]
        return [
            Tool(name: "checkout_photoshoot",
                 description: "Check a photoshoot out to the \(LocalWorkbench.name) card, as Check Out in its Settings does. dry_run (default true) reports only: files and bytes to copy, the card's free space and size, a nearly-full warning; nothing is written. Refused when it will not fit (1 GB is kept free), when the photoshoot has no \(RawWorkbench.name) folder or its originals are not on the \(RawWorkbench.name), when either drive is not plugged in, while the editor holds one of its photos or another job runs on it. With dry_run false: every file in its \(RawWorkbench.name) folder (originals, XMP and other sidecars) is copied to the card at the same path, each checked by SHA-256 read back, then photoshoot.json points at the card (a copy kept beside it first) and checkout.json records it. The \(RawWorkbench.name) is never changed. Runs at once when Allow the assistant to check out to the \(LocalWorkbench.name) is on in Settings › Assistant; otherwise it needs confirmation.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot, "dry_run": dryRun],
                               "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await checkoutPhotoshoot(a) },
            Tool(name: "sync_back",
                 description: "Sync a checked-out photoshoot back to the \(RawWorkbench.name), as Sync Back in its Settings does; both drives must be plugged in. dry_run (default true) lists by modification time only: new files on the card, newer ones, and ones newer on the \(RawWorkbench.name) (those are kept). With dry_run false it always needs confirmation in LightTable: the newest copy of each file wins, each checked; every replaced \(RawWorkbench.name) file is kept in Previous Edits/Sync <time>; nothing is deleted. Only when every file is across is it edited on the \(RawWorkbench.name) again. The copy on the \(LocalWorkbench.name) stays until the user removes it in LightTable.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot, "dry_run": dryRun],
                               "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await syncBackTool(a) },
            Tool(name: "get_checkout_status",
                 description: "Where a photoshoot stands with the \(LocalWorkbench.name): state (not_checked_out, out, returned, removed), master and local folders, whether each drive is plugged in, locked and why, when it was checked out and synced back. Read only.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                .ok(try checkoutStatus(a))
            },
            // LOCAL-WB-MCP: the report before sync_back. sync_back stays the one write.
            Tool(name: "compare_workbench",
                 description: "Compare a checked-out photoshoot's copy on the \(LocalWorkbench.name) card with the master on the \(RawWorkbench.name), file by file: originals, sidecars (XMP, ACR, .bak, Super Denoise) and anything else in the folder (exports, finals, a catalog). Each file's status by size and modification time only (nothing is hashed): only_on_card, newer_on_card, newer_on_raw_workbench, empty_on_card, same, only_on_raw_workbench; and what sync_back would do with it: copied, replaced (the \(RawWorkbench.name)'s copy kept in Previous Edits/Sync <time>), kept (the \(RawWorkbench.name)'s newer or non-empty copy stays) or unchanged. A newer file of the same size has may_be_unchanged true: sync_back hashes both first and leaves equal bytes alone. Counts per status and per kind. Works while it is checked out, and after a sync back until the local copy is removed (sync_back_applies is then false; anything still newer on the card is what keeps Remove the Local Copy refused). Refused while either drive is away. Read only: nothing is written; sync_back (dry_run false, always asked) is the write.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "kind": ["type": "string", "enum": ["original", "sidecar", "other"], "description": "Only files of this kind (optional)."],
                    "include_same": ["type": "boolean", "description": "true lists files that are the same on both too (default false; they are always counted)."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": .number(Double(Self.maxCompareRows)), "description": "At most this many files listed (default 100); the counts cover every file."]],
                    "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                .ok(try await compareWorkbench(a))
            },
        ]
    }

    private func dryRunArgument(_ a: [String: JSON]) throws -> Bool {
        switch a["dry_run"] {
        case nil, .null?: return true
        case let .bool(on)?: return on
        default: throw ToolError("dry_run must be true or false.")
        }
    }

    private func checkoutPhotoshoot(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "dry_run"])
        let shoot = try photoshootArgument(a)
        let dryRun = try dryRunArgument(a)
        let plan = try await library.checkoutPlan(shoot)
        if dryRun {
            return .ok(["photoshoot": .string(Self.id(of: shoot)), "dry_run": true, "master": .string(plan.master.path), "local": .string(plan.local.path),
                        "files": .number(Double(plan.files.count)), "total_files": .number(Double(plan.total)), "bytes": .number(Double(plan.bytes)),
                        "free_bytes": plan.freeSpace.map { .number(Double($0)) } ?? .null, "card_bytes": plan.capacity.map { .number(Double($0)) } ?? .null,
                        "fits": true, "warning": plan.warning.map(JSON.string) ?? .null, "lines": .array(plan.lines.map(JSON.string))])
        }
        guard switches.localWorkbench else {
            let size = ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
            return try ask(ArtemisAsk(title: "Check \u{201C}\(shoot.record.name)\u{201D} out to the \(LocalWorkbench.name)?",
                                      facts: [.init("Photoshoot", shoot.record.name), .init("From", PhotoshootPlan.shown(plan.master)),
                                              .init("To", PhotoshootPlan.shown(plan.local)), .init("What", "\(plan.files.count) files (\(size))")],
                                      footer: plan.lines.dropFirst().joined(separator: " ")),
                           .checkOut(shoot: shoot.id, local: plan.local))
        }
        let done = try await library.checkOutToLocal(shoot, dryRun: false, expecting: plan.local)
        return .ok(["photoshoot": .string(Self.id(of: shoot)), "checked_out": true, "local": .string(done.local.path),
                    "files": .number(Double(done.files.count)), "bytes": .number(Double(done.bytes))])
    }

    private func syncBackTool(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "dry_run"])
        let shoot = try photoshootArgument(a)
        let dryRun = try dryRunArgument(a)
        let plan = try library.syncBackPlan(shoot)
        if dryRun {
            return .ok(["photoshoot": .string(Self.id(of: shoot)), "dry_run": true,
                        "new": .array(plan.new.prefix(50).map(JSON.string)), "newer": .array(plan.newer.prefix(50).map(JSON.string)),
                        "newer_on_raw_workbench": .array(plan.masterNewer.prefix(50).map(JSON.string)),
                        "counts": ["new": .number(Double(plan.new.count)), "newer": .number(Double(plan.newer.count)),
                                   "newer_on_raw_workbench": .number(Double(plan.masterNewer.count))]])
        }
        return try ask(ArtemisAsk(title: "Sync \u{201C}\(shoot.record.name)\u{201D} back to the \(RawWorkbench.name)?",
                                  facts: [.init("Photoshoot", shoot.record.name), .init("New", "\(plan.new.count) files"),
                                          .init("Newer", "\(plan.newer.count) files")],
                                  footer: "The newest copy of each file wins, each checked; every replaced \(RawWorkbench.name) file is kept in Previous Edits. Nothing is deleted. Then it is edited on the \(RawWorkbench.name) again."),
                       .syncBack(shoot: shoot.id))
    }

    static let maxCompareRows = 500

    private func compareWorkbench(_ a: [String: JSON]) async throws -> JSON {
        try only(a, ["photoshoot", "kind", "include_same", "limit"])
        let shoot = try photoshootArgument(a)
        let kind = try optionalString(a, "kind").map { text -> WorkbenchComparison.Kind in
            guard let k = WorkbenchComparison.Kind(rawValue: text) else { throw ToolError("kind must be original, sidecar or other.") }
            return k
        }
        let includeSame: Bool
        switch a["include_same"] {
        case nil, .null?: includeSame = false
        case let .bool(on)?: includeSame = on
        default: throw ToolError("include_same must be true or false.")
        }
        let limit = try optionalInt(a, "limit", in: 1...Self.maxCompareRows) ?? 100
        let compared = try await library.workbenchCompare(shoot)
        let chosen = compared.entries.filter { kind == nil || $0.kind == kind }
        let listed = chosen.filter { includeSame || $0.row.status != .same }
        func stamp(_ s: Cleanup.Stamp?) -> JSON {
            s.map { ["size": .number(Double($0.size)), "modified": .string(Date(timeIntervalSince1970: $0.mtime).formatted(.iso8601))] } ?? .null
        }
        func counts(_ entries: [WorkbenchComparison.Entry]) -> JSON {
            .object(Dictionary(uniqueKeysWithValues: MirrorCompare.Status.allCases.map { st in
                (Self.workbenchStatus(st), JSON.number(Double(entries.filter { $0.row.status == st }.count)))
            }))
        }
        return ["photoshoot": .string(Self.id(of: shoot)), "state": .string(compared.state.rawValue),
                "sync_back_applies": .bool(compared.state == .out),
                "local": .string(compared.local.path), "master": .string(compared.master.path),
                "total": .number(Double(chosen.count)), "counts": counts(chosen),
                "by_kind": .object(Dictionary(uniqueKeysWithValues: WorkbenchComparison.Kind.allCases.map { k in (k.rawValue, counts(chosen.filter { $0.kind == k })) })),
                "files": .array(listed.prefix(limit).map { e in
                    ["path": .string(e.row.path), "kind": .string(e.kind.rawValue), "status": .string(Self.workbenchStatus(e.row.status)),
                     "sync_back": .string(Self.syncBackAction(e.row.status)), "may_be_unchanged": .bool(e.row.mayBeUnchanged),
                     "card": stamp(e.row.here), "raw_workbench": stamp(e.row.there)]
                }),
                "truncated": .bool(listed.count > limit),
                "unreadable": .array(compared.unreadable.prefix(20).map(JSON.string))]
    }

    nonisolated static func workbenchStatus(_ s: MirrorCompare.Status) -> String {
        switch s {
        case .new: "only_on_card"
        case .newer: "newer_on_card"
        case .newerThere: "newer_on_raw_workbench"
        case .emptyHere: "empty_on_card"
        case .same: "same"
        case .onlyThere: "only_on_raw_workbench"
        }
    }

    /// What sync_back (VaultMirror.place, card into master) does with a file in that state.
    nonisolated static func syncBackAction(_ s: MirrorCompare.Status) -> String {
        switch s {
        case .new: "copied"
        case .newer: "replaced"
        case .newerThere, .emptyHere: "kept"
        case .same, .onlyThere: "unchanged"
        }
    }

    private func checkoutStatus(_ a: [String: JSON]) throws -> JSON {
        try only(a, ["photoshoot"])
        let shoot = try photoshootArgument(a)
        guard let c = library.checkouts[shoot.id] else {
            return ["photoshoot": .string(Self.id(of: shoot)), "state": "not_checked_out", "card_inserted": .bool(library.localWorkbenchInserted)]
        }
        let lock = library.checkoutLock(shoot)
        return ["photoshoot": .string(Self.id(of: shoot)), "state": .string(c.state == .out ? "out" : c.state.rawValue),
                "master": .string(c.master.path), "local": .string(c.local.path),
                "raw_workbench_attached": .bool(library.masterPresent(c.master)), "card_inserted": .bool(library.localWorkbenchInserted),
                "locked": .bool(lock != nil), "reason": lock.map(JSON.string) ?? .null,
                "checked_out_at": .string(c.checkedOut.formatted(.iso8601)), "synced_back_at": c.syncedBack.map { .string($0.formatted(.iso8601)) } ?? .null]
    }
}
