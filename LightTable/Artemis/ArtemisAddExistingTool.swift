//
//  ArtemisAddExistingTool.swift
//  LightTable
//
//  MCP-ADD (2026-12-12): add_existing_photoshoot, Add an Existing Photoshoot for a batch of folders through the sheet's
//  own code (ExistingPhotoshootPlan.make, Library.withOriginalsCopy, addExistingPhotoshoot, copyIntoWorkbench), so every
//  rule the sheet has applies and its refusals read the same. Writes photoshoot.json in each folder (and gallery.json
//  in its Finals only when a gallery is added); the folder, its Finals and an Originals folder are only read. Originals
//  off the RAW Workbench are copied in (IMPORT-WB), one ingest run per photoshoot. Behind the same switch as
//  set_photoshoot_about: off, one question and one Do It for the batch, which works every item out again first.
//

import Foundation

extension ArtemisTools {
    /// The most folders one add_existing_photoshoot may name.
    static let maxAddExisting = 60

    var addExistingTools: [Tool] {
        let allow = " Runs at once when Allow the assistant to ingest and back up is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        let path: (String) -> JSON = { ["type": "string", "description": .string($0)] }
        return [
            Tool(name: "add_existing_photoshoot",
                 description: "Add folders that are not photoshoots yet as photoshoots, as Add an Existing Photoshoot does: photoshoot.json is written in each folder, and gallery.json in its Finals folder only with add_gallery; nothing is moved, renamed or deleted, and the folder, its Finals and its Originals are only read. Originals not on the RAW Workbench are copied onto it (a RAW Workbench folder made where New Photoshoot would put it, then the checked ingest; one run per photoshoot, follow with get_job); originals on the RAW Workbench are read in place. category and sub_group, when given, are set after it is added, as set_photoshoot_about does; if that is refused the photoshoot is still added and about says why. Each item is refused on its own, with the sheet's words, and the others go ahead: folder missing, a photoshoot.json there already (listed, offline, still downloading, unreadable; register_photoshoot lists a forgotten one again), a name a folder can't take, Finals outside the folder, Originals and Finals inside each other, Originals missing, an Originals folder that is or overlaps a RAW Workbench folder, the photoshoot's own folder (a folder inside it is fine), the Vault or a backup destination, no RAW Workbench folder that can be made, or the same folder or name earlier in the batch. One question and one Do It for the batch; Do It works every item out again and adds nothing if any differs from what was asked. Answer {added: [{photoshoot, name, copying (files_planned, or null), copy_not_started (why, when the copy could not start), about (ok, {refused}, or null)}], left_out: [{folder, reason}]}." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "items": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.maxAddExisting)),
                              "items": ["type": "object", "properties": [
                                "folder": path("An absolute path to the photoshoot's folder, there now."),
                                "name": ["type": "string", "description": "The photoshoot's name (the record's; the folder keeps its own)."],
                                "persona": ["type": "string", "description": "A persona id from list_personas."],
                                "kind": ["type": "string", "enum": .array(GalleryType.allCases.map { .string($0.rawValue) }), "description": "Default portfolio."],
                                "finals": path("Optional: the Finals folder, the folder itself or a folder inside it. Left out: none."),
                                "originals": path("Optional: the Originals folder. Off the RAW Workbench it is copied in and only read."),
                                "add_gallery": ["type": "boolean", "description": "Add the Finals folder as a gallery (needs finals). Default false."],
                                "category": ["type": ["string", "null"], "description": "Optional: a category, set after it is added."],
                                "sub_group": ["type": ["string", "null"], "description": "Optional: a sub-group inside the category."]],
                                "required": ["folder", "name", "persona"], "additionalProperties": false]]],
                    "required": ["items"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await addExistingPhotoshoot(a) },
        ]
    }

    private func addExistingPhotoshoot(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["items"])
        guard let values = a["items"]?.arrayValue, !values.isEmpty else { throw ToolError("items must list at least one folder.") }
        guard values.count <= Self.maxAddExisting else { throw ToolError("At most \(Self.maxAddExisting) folders at a time.") }
        let asks = try values.map { value -> AddExistingBatch.Ask in
            guard let item = value.objectValue else { throw ToolError("Each item is an object: {\"folder\", \"name\", \"persona\", …}.") }
            return try addExistingAsk(item)
        }
        let (batch, _) = await library.artemisAddExistingPlan(asks)
        guard !batch.adds.isEmpty else { return .ok(.object(addExistingAnswer(nil, batch))) }
        guard switches.ingest else { return try ask(library.artemisAddExistingQuestion(batch), .addExistingPhotoshoots(batch)) }
        let (result, _) = await library.artemisAddExisting(asks, expecting: nil)
        return .ok(.object(addExistingAnswer(result, batch)))
    }

    private func addExistingAsk(_ item: [String: JSON]) throws -> AddExistingBatch.Ask {
        try only(item, ["folder", "name", "persona", "kind", "finals", "originals", "add_gallery", "category", "sub_group"])
        guard let name = try optionalString(item, "name"), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError("Each item needs a name.") }
        guard let persona = try optionalString(item, "persona"), !persona.isEmpty else { throw ToolError("Each item needs a persona, by its id from list_personas.") }
        let kind = try (optionalString(item, "kind") == nil ? GalleryType.portfolio : pick(GalleryType.self, item, "kind"))
        func path(_ key: String) throws -> URL? { try (optionalString(item, key) == nil ? nil : absolutePath(item, key)) }
        let addGallery: Bool
        switch item["add_gallery"] {
        case nil, .null?: addGallery = false
        case let .bool(on)?: addGallery = on
        default: throw ToolError("add_gallery must be true or false.")
        }
        let finals = try path("finals")
        if addGallery, finals == nil { throw ToolError("add_gallery needs finals: the Finals folder to add as a gallery.") }
        return .init(folder: try absolutePath(item, "folder"), name: name, persona: persona, kind: kind, finals: finals, originals: try path("originals"),
                     addGallery: addGallery, category: try aboutField(item, "category"), subGroup: try aboutField(item, "sub_group"))
    }

    private func addExistingAnswer(_ result: AddExistingResult?, _ batch: AddExistingBatch) -> [String: JSON] {
        let leftOut = result?.leftOut ?? batch.entries.compactMap { e in e.refused.map { AddExistingResult.LeftOut(folder: e.ask.folder, reason: $0) } }
        var out: [String: JSON] = [
            "added": .array((result?.added ?? []).map { added in
                var about: JSON = .null
                if let refused = added.aboutRefused { about = ["refused": .string(refused)] } else if added.aboutSet { about = "ok" }
                var one: [String: JSON] = ["photoshoot": .string(library.photoshoot(added.shoot).map(Self.id(of:)) ?? added.shoot.lastPathComponent),
                                           "name": .string(added.name), "copying": added.copying.map { .number(Double($0)) } ?? .null, "about": about]
                if let why = added.copyNotStarted { one["copy_not_started"] = .string(why) }
                return .object(one)
            }),
            "left_out": .array(leftOut.map { ["folder": .string($0.folder.path), "reason": .string($0.reason)] })]
        if result?.added.contains(where: { $0.copyNotStarted != nil }) == true {
            out["note"] = "Some photoshoots were added but their originals' copy did not start (copy_not_started says why); Add Originals in the photoshoot, or ingest, copies them."
        }
        return out
    }
}

/// MCP-ADD: add_existing_photoshoot's items, what each asked and what it comes to now (or why it is left out). Worked
/// out again on Do It, and added only when that comes to the same.
struct AddExistingBatch: Equatable {
    struct Ask: Equatable {
        var folder: URL
        var name: String
        var persona: String
        var kind: GalleryType
        var finals: URL?
        var originals: URL?
        var addGallery: Bool
        var category: Library.AboutAsk.Field = .untouched
        var subGroup: Library.AboutAsk.Field = .untouched
    }

    struct Entry: Equatable {
        var ask: Ask
        var refused: String?
        /// Where originals off the RAW Workbench are copied; nil when they are read in place or there are none.
        var copyInto: URL?
    }

    var entries: [Entry]
    var asks: [Ask] { entries.map(\.ask) }
    var adds: [Entry] { entries.filter { $0.refused == nil } }
}

struct AddExistingResult: Equatable {
    struct Added: Equatable {
        var shoot: Photoshoot.ID
        var name: String
        var copying: Int?
        var copyNotStarted: String?
        var aboutSet = false
        var aboutRefused: String?
    }

    struct LeftOut: Equatable {
        var folder: URL
        var reason: String
    }

    var added: [Added] = []
    var leftOut: [LeftOut] = []
}

extension Library {
    /// Each item as Add an Existing Photoshoot's sheet works it out, with the copy of its originals; the same folder or
    /// name as an earlier item, or Originals overlapping where an earlier item is or copies to, is left out. The plans
    /// are returned beside the batch, one per entry (nil when it is left out).
    func artemisAddExistingPlan(_ asks: [AddExistingBatch.Ask]) async -> (batch: AddExistingBatch, plans: [ExistingPhotoshootPlan?]) {
        var entries: [AddExistingBatch.Entry] = []
        var plans: [ExistingPhotoshootPlan?] = []
        var taken: [(name: String, folder: String, places: [String])] = []
        for ask in asks {
            var entry = AddExistingBatch.Entry(ask: ask)
            var kept: ExistingPhotoshootPlan?
            if let first = taken.first(where: { $0.folder == Self.workingCopyKey(ask.folder.path) }) {
                entry.refused = "The same folder as \u{201C}\(first.name)\u{201D}, earlier in this batch."
            } else if let first = taken.first(where: { Self.nameKey($0.name) == Self.nameKey(ask.name) }) {
                entry.refused = "\u{201C}\(first.name)\u{201D}, earlier in this batch, has the same name."
            } else if let originals = ask.originals,
                      let first = taken.first(where: { $0.places.contains { Self.isInside(originals.path, $0) || Self.isInside($0, originals.path) } }) {
                entry.refused = "That Originals folder is \u{201C}\(first.name)\u{201D}'s folder or where its originals are copied or read, earlier in this batch, inside it, or holds it."
            } else {
                let (plan, refusal) = await artemisAddExistingOne(ask)
                entry.refused = refusal
                entry.copyInto = plan?.copyInto
                kept = plan
                // Originals read in place on the Workbench are that item's working copy: no later item may share it.
                let inPlace = plan?.copiesOriginals == false ? plan?.originals?.path : nil
                if let plan { taken.append((plan.name, Self.workingCopyKey(plan.folder.path), [plan.folder.path] + [plan.copyInto?.path, inPlace].compactMap { $0 })) }
            }
            entries.append(entry)
            plans.append(kept)
        }
        return (AddExistingBatch(entries: entries), plans)
    }

    /// One folder's plan, or why it can't be added, in the sheet's words.
    private func artemisAddExistingOne(_ ask: AddExistingBatch.Ask) async -> (ExistingPhotoshootPlan?, String?) {
        guard let persona = visiblePersonas.first(where: { $0.id == ask.persona }), !persona.isExample else {
            return (nil, "No persona with that id (examples can't be used). list_personas gives the ids.")
        }
        var plan = ExistingPhotoshootPlan.make(folder: ask.folder, name: ask.name, kind: ask.kind, persona: persona, client: nil,
                                               originals: ask.originals, finals: ask.finals, addGallery: ask.addGallery,
                                               registeredOffline: isRegisteredOffline(ask.folder), listed: isListedPhotoshoot(ask.folder))
        if let problem = plan.problem { return (nil, problem) }
        if plan.relists {
            return (nil, "This folder has a photoshoot.json already, so it is a photoshoot; register_photoshoot lists it again as it is. Nothing will be written.")
        }
        if let refusal = personas.refusal(for: persona.id) { return (nil, refusal.localizedDescription) }
        var kind: OriginalsSource.Kind?
        if let originals = plan.originals { kind = await originalsKindOffMain(originals) }
        plan = withOriginalsCopy(plan, kind: kind)
        if let problem = plan.problem { return (nil, problem) }
        // Read in place on the Workbench: never another photoshoot's working copy, which two records would then share.
        if let originals = plan.originals, !plan.copiesOriginals,
           let other = allPhotoshoots.first(where: { !$0.record.photoDumpPath.isEmpty && (Self.isInside(originals.path, $0.record.photoDumpPath) || Self.isInside($0.record.photoDumpPath, originals.path)) }) {
            return (nil, "That Originals folder is the photoshoot \u{201C}\(other.record.name)\u{201D}'s \(RawWorkbench.name) folder, inside it, or holds it. Nothing will be written.")
        }
        return (plan, nil)
    }

    func artemisAddExistingQuestion(_ batch: AddExistingBatch) -> ArtemisAsk {
        let adds = batch.adds
        func line(_ entry: AddExistingBatch.Entry) -> String {
            let ask = entry.ask
            var parts = [ask.name, "Folder \(PhotoshootPlan.shown(ask.folder))",
                         "Persona \(personas.persona(ask.persona)?.name ?? ask.persona)", "Kind \(ask.kind.label)",
                         "Finals \(ask.finals.map(PhotoshootPlan.shown) ?? "none")"]
            switch (ask.originals, entry.copyInto) {
            case let (originals?, into?): parts.append("Originals \(PhotoshootPlan.shown(originals)) copied into \(PhotoshootPlan.shown(into))")
            case let (originals?, nil): parts.append("Originals \(PhotoshootPlan.shown(originals)), on the \(RawWorkbench.name), read in place")
            default: parts.append("Originals none")
            }
            if ask.addGallery { parts.append("Finals added as a gallery") }
            func shown(_ field: Library.AboutAsk.Field) -> String? {
                switch field { case .untouched: nil; case .clear: "none"; case let .set(text): text }
            }
            if let category = shown(ask.category) { parts.append("Category \(category)") }
            if let subGroup = shown(ask.subGroup) { parts.append("Sub-group \(subGroup)") }
            return parts.joined(separator: " · ")
        }
        let gallery = adds.contains { $0.ask.addGallery }
        let copies = adds.contains { $0.copyInto != nil }
        var question = ArtemisAsk(title: adds.count == 1 ? "Add \u{201C}\(adds[0].ask.name)\u{201D} as a photoshoot?" : "Add \(adds.count) existing folders as photoshoots?",
                                  footer: "Writes photoshoot.json in each folder\(gallery ? ", and gallery.json in the Finals added as a gallery" : "")."
                                      + (copies ? " Originals not on the \(RawWorkbench.name) are copied onto it and each copy is checked; the folders they come from are only read." : "")
                                      + " Nothing is moved, renamed or deleted.")
        question.sections.append(.init("Photoshoots (\(adds.count))", adds.map(line)))
        let refused = batch.entries.filter { $0.refused != nil }
        if !refused.isEmpty {
            question.sections.append(.init("Left out (\(refused.count))", refused.map { "\(PhotoshootPlan.shown($0.ask.folder)): \($0.refused ?? "")" }))
        }
        return question
    }

    /// Adds each item that is not left out, as the sheet's Add does, then starts its originals' copy and sets its About
    /// card. `expecting`: Do It's batch; worked out again and nothing is added when it is not what was asked. The problem
    /// names what did not go as asked (an add, a copy that did not start, an About card refused), or nil.
    func artemisAddExisting(_ asks: [AddExistingBatch.Ask], expecting asked: AddExistingBatch?) async -> (result: AddExistingResult?, problem: String?) {
        let (fresh, plans) = await artemisAddExistingPlan(asks)
        if let asked, fresh != asked {
            return (nil, "A folder, its Finals or Originals, or where its originals would be copied has changed since the assistant asked (or a rule now refuses it), so nothing was added. Ask the assistant again.")
        }
        var result = AddExistingResult(leftOut: fresh.entries.compactMap { e in e.refused.map { .init(folder: e.ask.folder, reason: $0) } })
        var problems: [String] = []
        func message(_ error: Error) -> String { (error as? ToolError)?.message ?? error.localizedDescription }
        for (entry, plan) in zip(fresh.entries, plans) {
            guard entry.refused == nil, let plan else { continue }
            let record: PhotoshootRecord
            do { (record, _) = try addExistingPhotoshoot(plan) } catch {
                result.leftOut.append(.init(folder: plan.folder, reason: "Not added: \(message(error))"))
                problems.append("\(plan.name) was not added: \(message(error))")
                continue
            }
            guard let shoot = photoshoots.first(where: { $0.record.id == record.id }) else {
                problems.append("\(plan.name) was added but is not listed.")
                continue
            }
            var added = AddExistingResult.Added(shoot: shoot.id, name: record.name)
            if plan.copiesOriginals, let originals = plan.originals {
                do { added.copying = try await copyIntoWorkbench(shoot, from: originals, ownFolderAllowed: true) } catch {
                    added.copyNotStarted = message(error)
                    problems.append(OriginalsCopyWords.notCopied(message(error)))
                }
            }
            if entry.ask.category != .untouched || entry.ask.subGroup != .untouched {
                let now = photoshoot(shoot.id) ?? shoot
                do {
                    let change = try artemisAboutChange(now, AboutAsk(category: entry.ask.category, subGroup: entry.ask.subGroup))
                    if !change.isEmpty { try artemisSetAbout(now, change) }
                    added.aboutSet = true
                } catch {
                    added.aboutRefused = message(error)
                    problems.append("\(record.name) was added, but its category was not set: \(message(error))")
                }
            }
            result.added.append(added)
        }
        return (result, problems.isEmpty ? nil : problems.joined(separator: " "))
    }
}
