//
//  ArtemisMarksTools.swift
//  LightTable
//
//  TOOLS2, group 2: set_original_marks sets the quality stars, pick, reject and content flags of a
//  photoshoot's originals, in bulk, with the grid's own rules (P raises to 3 stars, X takes the stars off, 3 stars and
//  above selects for editing) worked out before anything is asked, so the question and a dry run say exactly what each
//  photo becomes. send_finals_to_gallery is the Finals view's Send finals to gallery (`Library.sendFinalsToGallery`): a
//  local gallery of the whole Finals folder, never published. Both always ask, whatever the switches; neither touches a
//  photo file.
//

import Foundation

/// The marks set_original_marks was given; one left out is nil and never touched.
struct MarksChange: Equatable, Sendable {
    var stars: Int?
    var pick: Bool?
    var reject: Bool?
    var content: [ContentFlag: Bool] = [:]

    var isEmpty: Bool { stars == nil && pick == nil && reject == nil && content.isEmpty }

    /// Why the marks can't be set together, or nil: two of them would undo each other by the grid's own rules.
    var contradiction: String? {
        if reject == true, pick == true { return "A photo can't be picked and Rejected together." }
        if reject == true, (stars ?? 0) > 0 { return "A Rejected photo has no stars: rejecting takes them off." }
        if pick == true, let stars, stars < Keepers.stars.lowerBound { return "A pick has at least \(Keepers.stars.lowerBound) stars." }
        if pick == false, let stars, stars >= Keepers.stars.lowerBound { return "\(stars) stars is a keeper, so it can't be unpicked together with them." }
        return nil
    }

    /// What the grid's X, P, U, star and content controls would leave, in that order. `selectsRated`: Settings' own
    /// switch for a new 3 to 5 star rating selecting the photo for editing.
    func applied(to before: OriginalMarks, selectsRated: Bool) -> OriginalMarks {
        var out = before
        if let reject {
            if reject { out.state.marks = .flaggedForDeletion } else { out.state.marks.flagged = false }
        }
        if let pick { out.state = DecisionAction.selectForEditing(pick).outcome(from: out.state) }
        if let stars {
            out.state.marks = DecisionMarks(stars: stars, flagged: stars > 0 ? false : out.state.marks.flagged)
            if selectsRated, RatedForEditing.newRatingStars.contains(stars) { out.state.editing = true }
        }
        for (flag, on) in content {
            if on { out.content.insert(flag.rawValue) } else { out.content.remove(flag.rawValue) }
        }
        return out
    }
}

/// An original's marks as the grid reads them.
struct OriginalMarks: Equatable, Sendable {
    var state = DecisionState()
    var content: Set<String> = []

    var json: JSON {
        ["stars": .number(Double(state.marks.stars)), "picked": .bool(state.editing), "rejected": .bool(state.marks.flagged),
         "content": .array(content.sorted().map(JSON.string))]
    }

    var words: String {
        var out = [state.marks.flagged ? PhotoshootPicks.rejectedLabel : state.marks.stars == 0 ? "no stars" : "\(state.marks.stars)\u{2605}"]
        if state.editing { out.append("picked") }
        return (out + content.sorted()).joined(separator: ", ")
    }
}

/// One set_original_marks call, worked out; Do It works it out again and refuses when any photo is not as it was.
struct MarksBatch: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        var key: String
        var before: OriginalMarks
        var after: OriginalMarks
        var changed: Bool { before != after }
    }

    var shoot: Photoshoot.ID
    var change: MarksChange
    var rows: [Row]
    var changing: [Row] { rows.filter(\.changed) }

    func json(dryRun: Bool, photoshoot: String) -> JSON {
        ["photoshoot": .string(photoshoot), "dry_run": .bool(dryRun), "changed": .number(Double(changing.count)),
         "photos": .array(rows.map { ["photo": .string($0.key), "from": $0.before.json, "to": $0.after.json, "changed": .bool($0.changed)] })]
    }
}

extension ArtemisTools {
    static let marksToolNames = ["set_original_marks", "send_finals_to_gallery"]

    var marksTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id from list_photoshoots, or its exact name."]
        let always = " Always needs confirmation: nothing is written until the user chooses Do It in LightTable, which works it out again and writes nothing if anything has changed since."
        return [
            Tool(name: "set_original_marks",
                 description: "Set marks on a photoshoot's originals, many at once, as the grid's keys do: stars (0 to 5, quality only), pick (true is P: selected for editing and raised to at least 3 stars; false is U: 3 stars and above go down to 2), reject (true is X: into the next Batch Delete run, stars taken off; false takes that off) and content (nudity, sexual, explicit: true sets, false clears). A mark left out is never touched. Stars above 0 take Rejected off, and 3 or more also pick the photo while that switch is on in Settings. Marks that undo each other are refused. Nothing is deleted or moved. dry_run answers each photo's marks from and to and asks nothing; with nothing to change it answers at once." + always,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "photos": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.maxPhotos)), "items": ["type": "string"],
                               "description": "Originals by path in the RAW Workbench folder, file name, or name without extension (a RAW with a camera JPEG beside it needs the extension)."],
                    "stars": ["type": "integer", "minimum": 0, "maximum": 5],
                    "pick": ["type": "boolean"], "reject": ["type": "boolean"],
                    "content": ["type": "object", "properties": .object(Dictionary(uniqueKeysWithValues: ContentFlag.allCases.map { ($0.rawValue, ["type": "boolean"]) })),
                                "additionalProperties": false],
                    "dry_run": ["type": "boolean"]],
                    "required": ["photoshoot", "photos"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try setOriginalMarks(a) },
            Tool(name: "send_finals_to_gallery",
                 description: "Make a local gallery of a photoshoot's whole Finals folder and link it, as Send finals to gallery in the Finals view does. client: one of its persona's clients, by id or name; left out, the photoshoot's own client. It is only on this Mac: nothing is published, uploaded or sent to anyone. Nothing in Finals is copied, moved or changed. A photoshoot that already has a gallery is answered at once with that gallery (created false), nothing written." + always,
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot, "client": ["type": "string"]],
                               "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try sendFinalsToGallery(a) },
        ]
    }

    // MARK: set_original_marks

    private func setOriginalMarks(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "photos", "stars", "pick", "reject", "content", "dry_run"])
        let shoot = try photoshootByIDOrName(a)
        guard let values = a["photos"]?.arrayValue, !values.isEmpty, values.count <= Self.maxPhotos else {
            throw ToolError("photos must list 1 to \(Self.maxPhotos) originals.")
        }
        let names = try values.map { value -> String in
            guard let text = value.stringValue, !text.isEmpty else { throw ToolError("Each photo is a name or path in the RAW Workbench folder.") }
            return text
        }
        var change = MarksChange(stars: try optionalInt(a, "stars", in: 0...5), pick: try boolean(a, "pick"), reject: try boolean(a, "reject"))
        if let given = a["content"], given != .null {
            guard let flags = given.objectValue else { throw ToolError("content is an object of nudity, sexual and explicit, each true or false.") }
            try only(flags, Set(ContentFlag.allCases.map(\.rawValue)))
            for flag in ContentFlag.allCases { change.content[flag] = try boolean(flags, flag.rawValue) }
        }
        guard !change.isEmpty else { throw ToolError("Say what to set: stars, pick, reject or content.") }
        if let contradiction = change.contradiction { throw ToolError(contradiction + " Nothing was asked.") }
        var seen = Set<String>()
        let keys = try sideKeys(names, .originals, of: shoot).filter { seen.insert($0).inserted }
        let batch = try library.artemisMarks(shoot, keys, change)
        let dryRun = try boolean(a, "dry_run") ?? false
        guard !dryRun, !batch.changing.isEmpty else { return .ok(batch.json(dryRun: dryRun, photoshoot: shoot.record.name)) }
        return try ask(library.artemisMarksQuestion(shoot, batch), .setOriginalMarks(batch))
    }

    // MARK: send_finals_to_gallery

    private func sendFinalsToGallery(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "client"])
        let shoot = try photoshootByIDOrName(a)
        if let linked = library.galleries(of: shoot).first {
            return .ok(["created": false, "gallery": summary(linked)])
        }
        var client: Client?
        if let text = try optionalString(a, "client")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let clients = library.clients(in: library.scope(of: shoot))
            let named = clients.filter { $0.id == text }.first.map { [$0] } ?? clients.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
            guard named.count == 1 else {
                throw ToolError("\(named.isEmpty ? "No client" : "More than one client is called") \"\(text)\" for this photoshoot's persona. list_clients gives the ids.")
            }
            client = named[0]
        }
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        guard !shoot.record.finalsPath.isEmpty, PhotoshootPlan.isFolder(finals) else { throw ToolError(FinalsGalleryPlan.noFolder) }
        guard PhotoshootRecord.GalleryLink.relative(finals, in: shoot.folder) != nil else { throw ToolError(FinalsGalleryPlan.outside) }
        let plan = library.finalsGalleryPlan(shoot, finals: Originals.list(finals.path).files.count)
        if let refusal = plan.refusal(isDemo: shoot.isDemo) { throw ToolError(refusal + ".") }
        let kept = FileManager.default.fileExists(atPath: finals.appending(path: Gallery.sidecarName).path)
        if kept, client != nil {
            throw ToolError("Its Finals folder has a \(Gallery.sidecarName) already, which is kept as it is, so the client can't be set here. Ask without client, then use set_gallery_field.")
        }
        return try ask(library.artemisFinalsGalleryQuestion(shoot, plan, client: client, kept: kept), .sendFinalsToGallery(shoot: shoot.id, client: client?.id, kept: kept))
    }
}

extension Library {
    func artemisMarks(_ shoot: Photoshoot, _ keys: [String], _ change: MarksChange, selectsRated: Bool = UISettings.shared.isOn(.selectRatedForEditing)) throws -> MarksBatch {
        guard currentPicks(of: shoot) != nil else { throw ToolError(picksReadProblem(of: shoot) ?? Self.unreadablePicksNotice) }
        if renaming(shoot.folder) { throw ToolError("\(shoot.record.name) is being renamed; set its marks once that has ended.") }
        let content = content(.originals, of: shoot)
        return MarksBatch(shoot: shoot.id, change: change, rows: keys.map { key in
            let before = OriginalMarks(state: decisionState(key, of: shoot), content: content[key] ?? [])
            return MarksBatch.Row(key: key, before: before, after: change.applied(to: before, selectsRated: selectsRated))
        })
    }

    func artemisMarksQuestion(_ shoot: Photoshoot, _ batch: MarksBatch) -> ArtemisAsk {
        let changing = batch.changing, same = batch.rows.count - changing.count
        let rejects = changing.contains { $0.after.state.marks.flagged && !$0.before.state.marks.flagged }
        return ArtemisAsk(title: "Change the marks of \(ArtemisAsk.count(changing.count, "original")) in \u{201C}\(shoot.record.name)\u{201D}?",
                          facts: [.init("Photoshoot", shoot.record.name)] + (same > 0 ? [.init("Already so", ArtemisAsk.count(same, "original"))] : []),
                          sections: [.init("Originals", changing.map { "\($0.key): \($0.before.words) \u{2192} \($0.after.words)" })],
                          footer: "Only marks in picks.json change; no photo file is touched." + (rejects ? " Rejected originals wait for the next Batch Delete, which only you run." : ""))
    }

    /// Do It on set_original_marks: one write per mark and value for the whole batch, by the grid's own calls.
    func artemisSetMarks(_ asked: MarksBatch) async -> String? {
        guard let shoot = photoshoot(asked.shoot) else { return "That photoshoot is not listed any more, so nothing was changed." }
        let fresh: MarksBatch
        do { fresh = try artemisMarks(shoot, asked.rows.map(\.key), asked.change) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        let there = Set(PhotoshootSide.originals.listing(of: shoot.record).files.map { Originals.key($0, in: URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)) })
        guard fresh == asked, asked.rows.allSatisfy({ there.contains($0.key) }) else {
            return "The originals or their marks have changed since the assistant asked, so nothing was changed. Ask the assistant again."
        }
        let rows = fresh.changing
        func names(_ matches: (MarksBatch.Row) -> Bool) -> Set<String> { Set(rows.filter(matches).map(\.key)) }
        var writes: [Task<Void, Error>] = []
        for stars in 0...5 {
            let rated = names { $0.after.state.marks.stars == stars && $0.before.state.marks.stars != stars }
            if !rated.isEmpty { writes.append(mark(rated, .rating(stars), side: .originals, in: shoot, selectRated: false, exclusive: false)) }
        }
        for on in [true, false] {
            let flagged = names { $0.after.state.marks.flagged == on && $0.before.state.marks.flagged != on }
            if !flagged.isEmpty { writes.append(queueFlagged(flagged, on, in: shoot, exclusive: false)) }
            let editing = names { $0.after.state.editing == on && $0.before.state.editing != on }
            if !editing.isEmpty { writes.append(queuePicked(editing, on, stage: .editing, in: shoot, taste: false)) }
            let picked = names { $0.after.state.picked == on && $0.before.state.picked != on }
            if !picked.isEmpty { writes.append(queuePicked(picked, on, stage: .picked, in: shoot, taste: false)) }
        }
        for (flag, on) in fresh.change.content {
            let flagged = names { $0.before.content.contains(flag.rawValue) != on }
            if !flagged.isEmpty { writes.append(mark(flagged, .content(flag, on), side: .originals, in: shoot)) }
        }
        var problems: [String] = []
        for write in writes {
            do { try await write.value } catch { problems.append(error.localizedDescription) }
        }
        return problems.isEmpty ? nil : "Some marks couldn't be saved: \(Set(problems).sorted().joined(separator: "; "))."
    }

    func artemisFinalsGalleryQuestion(_ shoot: Photoshoot, _ plan: FinalsGalleryPlan, client: Client?, kept: Bool) -> ArtemisAsk {
        let shown = client?.name ?? summary(of: shoot).client ?? "none"
        return ArtemisAsk(title: "Make a local gallery of \u{201C}\(shoot.record.name)\u{201D}'s finals?",
                          facts: [.init("Photoshoot", shoot.record.name), .init("Finals", "the whole Finals folder, \(plan.finals) now"),
                                  .init("Client", kept ? "as the \(Gallery.sidecarName) already there says" : shown)],
                          footer: "Only on this Mac: nothing is published or sent. Nothing in Finals is copied, moved or changed.")
    }

    /// Do It on send_finals_to_gallery: the button's own call. Leaves the new gallery's id for get_request's note.
    func artemisSendFinalsToGallery(_ id: Photoshoot.ID, client clientID: String?, kept: Bool, request: String) -> String? {
        guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so no gallery was made." }
        // Either would be used as it is, whatever client the question named.
        let sidecar = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true).appending(path: Gallery.sidecarName)
        guard galleries(of: shoot).isEmpty, FileManager.default.fileExists(atPath: sidecar.path) == kept else {
            return "Its gallery or \(Gallery.sidecarName) has changed since the assistant asked, so nothing was made. Ask the assistant again."
        }
        let client = clientID.flatMap { self.client($0, in: scope(of: shoot)) }
        guard clientID == nil || client != nil else { return "That client is not listed any more, so no gallery was made." }
        do {
            let gallery = try sendFinalsToGallery(shoot, client: client)
            artemisExportNotes[request] = "Gallery \(gallery.name) (id \(ArtemisTools.id(of: gallery)))"
            return nil
        } catch { return error.localizedDescription }
    }
}
