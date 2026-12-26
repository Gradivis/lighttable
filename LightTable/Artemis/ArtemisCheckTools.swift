//
//  ArtemisCheckTools.swift
//  LightTable
//
//  TOOLS2, group 3, read only: check_licence says whether finals could be licensed to a buyer, or put
//  on a sales channel, and why not, by the same rules the window and grant_licence refuse with (`Exclusivity.blocker`,
//  through `licenceGrantPlan` and `WebshopRules`). get_culling_hints gives what Culling Hints already found about a
//  photoshoot's originals and how far the cull has got. Neither writes, asks or starts an analysis.
//

import Foundation

extension ArtemisTools {
    static let checkToolNames = ["check_licence", "get_culling_hints"]

    var checkTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id from list_photoshoots, or its exact name."]
        return [
            Tool(name: "check_licence",
                 description: "Would LightTable let these finals be licensed to a buyer, or put on a sales channel? Give buyer with kind, or channel, not both. Each final: allowed (true, false, or null when it can't be checked: not found, no original or more than one, or no hash yet), reason (why not, in the window's own words), original, already_recorded (the buyer has this licence on it, not ended, or the channel has a record of it) and held_by (who holds the photo exclusively now, or null). The rules look at the whole photo: its RAW and every final made from it. For a buyer it checks a licence starting today with no end date: an exclusive one with exclusive true, for the kind Exclusive buyout or for an exclusive agency, else an ordinary one; with exclusive left out, a renewal of a licence that has ended is checked with the exclusivity it would carry over. Each final's exclusive says which was checked. Records nothing: grant_licence is the write, and checks again. It knows LightTable's own licences and channel records only, not a contract kept elsewhere.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "finals": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.maxPhotos)), "items": ["type": "string"],
                               "description": "Finals by file name (with or without extension) or absolute path, as grant_licence takes them."],
                    "buyer": ["type": "string", "description": "A buyer's or client's name (any case) or id."],
                    "kind": ["type": "string", "description": .string("With buyer: the licence type, e.g. \(LicenceWords.types.joined(separator: ", ")).")],
                    "exclusive": ["type": "boolean", "description": "With buyer: check an exclusive licence (true) or one that is not (false). Left out: as the kind, or the ended licence it renews, says."],
                    "buyer_category": ["type": "string", "enum": .array(CustomerCategory.withoutFolder.map { .string($0.rawValue) }),
                                       "description": "For a buyer LightTable doesn't have yet: what it would be added as."],
                    "channel": ["type": "string", "description": "A sales channel's name or id from Settings, e.g. Marketplace, Pexels."]],
                    "required": ["photoshoot", "finals"], "additionalProperties": false]) { [self] a in .ok(try await checkLicence(a)) },
            Tool(name: "get_culling_hints",
                 description: "Culling hints for a photoshoot's originals, advisory only: guesses by Apple Vision that can be wrong and never a reason to reject a photo by themselves. soft (may be out of focus), eyes_maybe_closed and similar_groups (near-duplicates, two or more each), by path; originals (how many), analysed (how many the hints have been read for; the rest are not known to be fine), and the cull so far: left_to_review, culled (picked or 3 stars and above), rejected. Rejected originals are left out of the lists. Read only: starts no analysis (LightTable does that itself after an import) and changes no mark.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                try only(a, ["photoshoot"])
                return .ok(try await cullingHints(photoshootByIDOrName(a)))
            },
        ]
    }

    // MARK: check_licence

    private func checkLicence(_ a: [String: JSON]) async throws -> JSON {
        try only(a, ["photoshoot", "finals", "buyer", "kind", "exclusive", "buyer_category", "channel"])
        let shoot = try photoshootByIDOrName(a)
        guard let values = a["finals"]?.arrayValue, !values.isEmpty, values.count <= Self.maxPhotos else { throw ToolError("finals must list 1 to \(Self.maxPhotos) finals.") }
        let finals = try values.map { value -> String in
            guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw ToolError("Each final is a file name or path.") }
            return text
        }
        func text(_ key: String) throws -> String? { try optionalString(a, key)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        let buyer = try text("buyer") ?? "", kind = try text("kind") ?? "", channelText = try text("channel") ?? ""
        guard buyer.isEmpty != channelText.isEmpty else { throw ToolError("Say a buyer or a channel, one of the two.") }
        // A final with no original, or more than one, is never answered as allowed: what else that photo is licensed as is not known.
        var ask = LicenceGrant.Ask(shoot: shoot.id, items: finals, buyer: buyer, createCategory: nil, kind: "", date: LicenceFile.day(.now), publishedAt: nil)
        var channel: SalesChannel?
        if buyer.isEmpty {
            guard kind.isEmpty, a["buyer_category"] == nil, a["exclusive"] == nil else { throw ToolError("kind, exclusive and buyer_category go with buyer.") }
            let list = SalesChannel.list()
            channel = list.first { $0.id == channelText } ?? list.first { $0.name.caseInsensitiveCompare(channelText) == .orderedSame }
            guard channel != nil else { throw ToolError("No sales channel \"\(channelText)\". Channels: \(list.map(\.name).joined(separator: ", ")).") }
            // The plan needs a buyer; a plain new one changes nothing the channel's rules read.
            ask.createCategory = .buyer
        } else {
            guard !kind.isEmpty else { throw ToolError("Say the licence kind, e.g. \(LicenceWords.types.joined(separator: ", ")).") }
            ask.kind = LicenceWords.types.first { $0.caseInsensitiveCompare(kind) == .orderedSame } ?? kind
            ask.createCategory = try buyerCategory(a, "buyer_category")
        }
        let said = try boolean(a, "exclusive")
        let exclusive = said ?? (ask.kind == "Exclusive buyout")
        if exclusive { ask.exclusivity = Licence.exclusive } else if said == false { ask.exclusivity = Licence.nonExclusive }
        let plan = try await library.licenceGrantPlan(ask, checking: true)
        let contents = await freshLicences()
        let customer = LicenceCustomer(kind: plan.buyerKind, id: plan.buyerID ?? "")
        let webshop = library.currentPicks(of: shoot)?.webshop ?? [:]
        let rows = plan.items.map { item -> JSON in
            var row: [String: JSON] = ["final": .string(item.final), "original": item.original.map(JSON.string) ?? .null, "allowed": .null,
                                       "already_recorded": false, "held_by": .null, "reason": item.refused.map(JSON.string) ?? .null]
            guard let photo = item.photo else { return .object(row) }
            let context = library.grantContext(plan, held: contents.licences(for: photo), channels: item.channels, contents: contents, buyer: customer)
            row["held_by"] = Exclusivity.holder(of: context).map(JSON.string) ?? .null
            var refusal = item.refused
            if let channel {
                let key = item.grantedOn.flatMap { Library.key(shoot.folder.appending(path: $0.path), in: shoot.record.finalsPath) }
                refusal = WebshopRules.check(.add(channel: channel.id), webshop: key.flatMap { webshop[$0] }, channels: item.channels, list: context.list,
                                             licensed: context.licensed).reason
                row["already_recorded"] = .bool(item.channels.contains { $0.channel == channel.id })
            } else {
                // Always a new licence with no end date: checked as an edit of one already there, it would
                // never be refused, whoever holds the photo now.
                var fresh = item
                fresh.existing = nil
                let licence = plan.licence(for: fresh, buyer: customer.id)
                row["exclusive"] = .bool(context.licensed.isExclusive(licence))
                refusal = Exclusivity.blocker(for: .licence(licence), in: context)
                row["already_recorded"] = .bool(item.existing != nil)
            }
            row["allowed"] = .bool(refusal == nil)
            row["reason"] = refusal.map(JSON.string) ?? .null
            return .object(row)
        }
        let target: JSON = if let channel { ["channel": .string(channel.id), "name": .string(channel.name)] } else {
            ["buyer": plan.buyerID.map(JSON.string) ?? .null, "name": .string(plan.buyerName), "category": .string(plan.buyerCategory.rawValue), "kind": .string(ask.kind),
             "exclusive": .bool(exclusive)]
        }
        return ["photoshoot": .string(shoot.record.name), "for": target, "finals": .array(rows)]
    }

    // MARK: get_culling_hints

    private func cullingHints(_ shoot: Photoshoot) async throws -> JSON {
        guard let cull = CullShoot(shoot) else { throw ToolError("\(shoot.record.name) has no RAW Workbench folder, so it has no culling hints.") }
        guard library.currentPicks(of: shoot) != nil else { throw ToolError(library.picksReadProblem(of: shoot) ?? Library.unreadablePicksNotice) }
        let cache = cullCache
        let read = await Task.detached(priority: .userInitiated) { () -> (marks: CullMarks, keys: [String], analysed: Int)? in
            guard let index = OriginalsIndex.readChecked(in: cull.folder), let stored = ShootAnalysis.load(cull.analysisFile) else { return nil }
            let rows = index.values.filter { $0.removed == nil }
            return (CullMarks.read(cull, cache: cache), rows.map(\.path).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                    rows.count { stored.original(RawIdentity(name: $0.name, captured: $0.captured)) != nil })
        }.value
        guard let read else { throw ToolError(OriginalsIndex.notReady("its culling hints can't be read")) }
        let ratings = library.ratings(.originals, of: shoot), rejected = library.flags(of: shoot), picked = library.picks(.picked, of: shoot)
        let kept = read.keys.filter { !rejected.contains($0) }
        func listed(_ hint: (CullHints) -> Bool) -> JSON { .array(kept.filter { read.marks.hints[$0].map(hint) ?? false }.map(JSON.string)) }
        let groups = Dictionary(grouping: kept.filter { read.marks.similar[$0] != nil }) { read.marks.similar[$0] ?? 0 }
            .filter { $0.value.count > 1 }.sorted { $0.key < $1.key }
        return ["photoshoot": .string(shoot.record.name), "advisory": true,
                "note": "Hints only: guesses by Apple Vision, not checked against the user's own culls. The user decides.",
                "originals": .number(Double(read.keys.count)), "analysed": .number(Double(read.analysed)),
                "left_to_review": .number(Double(PhotoshootStages.undecided(read.keys, ratings: ratings, rejected: rejected, picked: picked))),
                "culled": .number(Double(PhotoshootStages.culled(read.keys, ratings: ratings, rejected: rejected, picked: picked))),
                "rejected": .number(Double(read.keys.count - kept.count)),
                "soft": listed(\.soft), "eyes_maybe_closed": listed(\.eyesMaybeClosed),
                "similar_groups": .array(groups.map { .array($0.value.map(JSON.string)) })]
    }
}
