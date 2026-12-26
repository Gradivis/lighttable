//
//  ArtemisAboutTool.swift
//  LightTable
//
//  MCP slice 3 (lt-mcp3): set_photoshoot_about changes a photoshoot's About card (Settings › About: category and
//  sub-group) through the window's own calls (Library.setCategory, PersonaRegistry.addCategory and addSubgroup), so
//  every rule the window has applies. LT-RENAME-UI: a new name is refused (rename_photoshoot renames it everywhere);
//  the name given unchanged is accepted and changes nothing. A record only edit: photoshoot.json (and the copy of it the
//  window's rename keeps beside it), plus, only for a category or sub-group the persona's list does not have yet, that
//  list in personas.json; no folder or file is renamed, moved, made or deleted. The record is written first (name, then
//  category), the persona's list last, and a failure part way says what had already changed. Behind the same switch as
//  create_photoshoot ("Allow Artemis to ingest and back up", read on every call): off, it asks (ArtemisRequest) and
//  Do It makes the change if nothing it named has changed since; on, it runs at once.
//

import Foundation

extension ArtemisTools {
    var aboutTools: [Tool] {
        let allow = " Runs at once when Allow the assistant to ingest and back up is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        let category: JSON = ["type": ["string", "null"], "description": "A category from the persona's list, or a new one (up to 60 characters). null or empty clears it."]
        let subGroup: JSON = ["type": ["string", "null"], "description": "A sub-group inside the category (up to 60 characters). null or empty clears it."]
        return [
            Tool(name: "set_photoshoot_about",
                 description: "Change a photoshoot's About card as Settings › About does: category and sub-group. It does not rename: a name other than the photoshoot's own is refused (use rename_photoshoot, which renames its folders, finals and Photos record too); the same name is accepted and changes nothing. Only the keys given are written; one left out is never touched. category or sub_group given as null or empty clears it (No Category, No Sub-group). A category or sub-group not yet in the persona's list is added to it, as the window's New Category and New Sub-group do. A sub-group belongs to a category: give a category with it unless the photoshoot has one, and when the category changes or is cleared while the photoshoot has a sub-group, say sub_group too (null clears it). A record only edit: no folder is renamed or moved. Refused for a new name and for values the window refuses. Several photoshoots at once: items instead of photoshoot and name, each {\"photoshoot\": id, and category or sub_group}; category and sub_group at the top are the default for every item. That is one question and one Do It; a photoshoot whose change is refused (a new name, say) or named twice is listed and left out, and the others go ahead. With items the answer is {written, photoshoots: [one answer per item, or {photoshoot, refused}]}." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots. Leave it out when items is given."],
                    "name": ["type": "string", "description": "Not changed here: only the photoshoot's own name is accepted (a new one is refused; use rename_photoshoot). Not with items: give each its own."],
                    "category": category,
                    "sub_group": subGroup,
                    "items": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.maxAboutCards)),
                              "items": ["type": "object", "properties": [
                                "photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."],
                                "name": ["type": "string"], "category": category, "sub_group": subGroup],
                                "required": ["photoshoot"], "additionalProperties": false],
                              "description": "Several photoshoots' About cards in one question; each item as the single call's arguments."]],
                    "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try setPhotoshootAbout(a) },
        ]
    }

    /// ASK-UX-e: the most About cards one request may change.
    static let maxAboutCards = 200

    private func setPhotoshootAbout(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "name", "category", "sub_group", "items"])
        if a["items"] != nil { return try setPhotoshootAbouts(a) }
        let shoot = try photoshootArgument(a)
        let change = try library.artemisAboutChange(shoot, try aboutAsk(a))
        if change.isEmpty { return .ok(about(shoot, changed: [])) }
        guard switches.ingest else {
            return try self.ask(library.artemisAboutQuestion(shoot, change), .setPhotoshootAbout(shoot: shoot.id, change))
        }
        let after = try library.artemisSetAbout(shoot, change)
        return .ok(about(after, changed: library.artemisAboutKeys(change)))
    }

    private func aboutAsk(_ a: [String: JSON]) throws -> Library.AboutAsk {
        var ask = Library.AboutAsk()
        if a["name"] != nil {
            guard let name = try optionalString(a, "name") else { throw ToolError("name can't be cleared; give the new name, or leave it out.") }
            ask.name = name
        }
        (ask.category, ask.subGroup) = (try aboutField(a, "category"), try aboutField(a, "sub_group"))
        return ask
    }

    /// A category or sub-group as given: left out is untouched, null or empty clears it.
    func aboutField(_ a: [String: JSON], _ key: String) throws -> Library.AboutAsk.Field {
        guard a[key] != nil else { return .untouched }
        guard let text = try optionalString(a, key), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .clear }
        return .set(text)
    }

    /// ASK-UX-e: several About cards, as one request.
    private func setPhotoshootAbouts(_ a: [String: JSON]) throws -> ToolResult {
        guard a["photoshoot"] == nil, a["name"] == nil else {
            throw ToolError("With items, give photoshoot and name in each item; category and sub_group at the top are the default for every item.")
        }
        guard let values = a["items"]?.arrayValue, !values.isEmpty else { throw ToolError("items must list at least one photoshoot.") }
        guard values.count <= Self.maxAboutCards else { throw ToolError("At most \(Self.maxAboutCards) photoshoots at a time.") }
        var asks: [AboutBatch.Ask] = []
        for value in values {
            guard let object = value.objectValue else { throw ToolError("Each item is an object: {\"photoshoot\": its id, and name, category or sub_group}.") }
            try only(object, ["photoshoot", "name", "category", "sub_group"])
            var fields = a.filter { $0.key == "category" || $0.key == "sub_group" }
            for (key, field) in object { fields[key] = field }
            asks.append(.init(shoot: try photoshootArgument(fields).id, about: try aboutAsk(fields)))
        }
        let batch = library.artemisAboutBatch(asks)
        guard batch.writes else { return .ok(.object(aboutBatchAnswer(batch, written: false))) }
        guard switches.ingest else { return try self.ask(library.artemisAboutBatchQuestion(batch), .setPhotoshootAbouts(batch)) }
        let (problem, failed) = library.artemisSetAbouts(batch)
        var answer = aboutBatchAnswer(batch, written: true, failed: failed)
        if let problem { answer["problem"] = .string(problem) }
        return .ok(.object(answer))
    }

    private func aboutBatchAnswer(_ batch: AboutBatch, written: Bool, failed: Set<Photoshoot.ID> = []) -> [String: JSON] {
        ["written": .bool(written && failed.count < batch.entries.filter(\.writes).count),
         "photoshoots": .array(batch.entries.map { entry in
             guard let shoot = library.photoshoot(entry.shoot) else { return ["photoshoot": .string(entry.shoot.lastPathComponent), "refused": "That photoshoot is not listed any more."] }
             if let refused = entry.refused { return ["photoshoot": .string(Self.id(of: shoot)), "refused": .string(refused)] }
             let done = written && entry.writes && !failed.contains(entry.shoot)
             return about(shoot, changed: done ? library.artemisAboutKeys(entry.change ?? .init()) : [])
         })]
    }

    private func about(_ shoot: Photoshoot, changed: [String]) -> JSON {
        ["photoshoot": .string(Self.id(of: shoot)), "name": .string(shoot.record.name),
         "category": shoot.record.category.map { .string($0.name) } ?? .null,
         "sub_group": shoot.record.category?.subgroup.map { .string($0) } ?? .null,
         "changed": .array(changed.map { .string($0) }), "record_only": true]
    }
}

extension Library.AboutAsk {
    /// The ask a change was worked out from: its new values, a key it leaves out untouched.
    init(_ change: ArtemisRequest.AboutChange) {
        func field(_ edit: ArtemisRequest.AboutEdit?) -> Field { edit.map { $0.new.map(Field.set) ?? .clear } ?? .untouched }
        self.init(name: change.name?.new, category: field(change.category), subGroup: field(change.subGroup))
    }
}

extension Library {
    /// What set_photoshoot_about was given: a key left out is untouched.
    struct AboutAsk: Equatable {
        enum Field: Equatable { case untouched, clear, set(String) }
        var name: String?
        var category: Field = .untouched
        var subGroup: Field = .untouched
    }

    /// The change the ask comes to against the photoshoot as it is now, checked with the window's rules and written
    /// nowhere: names cleaned and spelt as the persona's list has them, keys that would not change left out. Throws
    /// why it can't be made.
    func artemisAboutChange(_ shoot: Photoshoot, _ ask: AboutAsk) throws -> ArtemisRequest.AboutChange {
        var change = try aboutChangeDraft(shoot, ask)
        guard !change.isEmpty, let shoot = photoshoot(shoot.id) else { return change }
        // Before anything is asked or written: photoshoot.json can be read and is not a newer LightTable's, and the
        // persona's list can take what it would gain.
        let url = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        guard let old = JSONFile.read(url) else { throw ToolError("photoshoot.json can't be read now, so nothing was changed.") }
        if let refusal = JSONFile.refusal(old, name: PhotoshootRecord.fileName, current: PhotoshootRecord.currentVersion) {
            throw ToolError("\(refusal.localizedDescription). Nothing was changed.")
        }
        (change.addCategory, change.addSubGroup) = try aboutListPlan(shoot, change)
        return change
    }

    private func aboutChangeDraft(_ shoot: Photoshoot, _ ask: AboutAsk) throws -> ArtemisRequest.AboutChange {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more (examples can't be changed). Nothing was changed.") }
        var change = ArtemisRequest.AboutChange()
        if let typed = ask.name {
            let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            if let problem = PhotoshootName.problem(name) { throw ToolError(problem + " Nothing was changed.") }
            // LT-RENAME-UI: a name changes only through the rename job (folders, finals, Photos record), never here.
            if name.precomposedStringWithCanonicalMapping != shoot.record.name.precomposedStringWithCanonicalMapping {
                throw ToolError(Self.aboutNameRefusal)
            }
        }
        guard ask.category != .untouched || ask.subGroup != .untouched else { return change }
        if shoot.record.categoryOtherShape {
            throw ToolError("photoshoot.json's category was written by another tool in another shape, so LightTable leaves it as it is. Nothing was changed.")
        }
        guard personas.persona(shoot.record.persona) != nil else { throw ToolError("This photoshoot's persona is not in LightTable, so a category can't be set. Nothing was changed.") }
        let current = shoot.record.category
        let list = categories(for: shoot)
        func cleaned(_ typed: String) throws -> String {
            switch PhotoshootCategories.cleaned(typed) {
            case let .success(name): return name
            case let .failure(refusal): throw ToolError(refusal.message + " Nothing was changed.")
            }
        }
        var category = current?.name
        switch ask.category {
        case .untouched: break
        case .clear: category = nil
        case let .set(typed):
            let name = try cleaned(typed)
            category = list.first { Tags.key($0.name) == Tags.key(name) }?.name ?? name
        }
        let categoryMoved = Tags.key(category ?? "") != Tags.key(current?.name ?? "")
        var subGroup = current?.subgroup
        switch ask.subGroup {
        case .untouched:
            if categoryMoved, current?.subgroup != nil {
                throw ToolError("The photoshoot has the sub-group \u{201C}\(current?.subgroup ?? "")\u{201D}, which belongs to \(current?.name ?? "its category"); say sub_group too (null clears it, or give the new one). Nothing was changed.")
            }
        case .clear: subGroup = nil
        case let .set(typed):
            guard let category else { throw ToolError("A sub-group needs a category: give category too. Nothing was changed.") }
            let name = try cleaned(typed)
            let known = list.first { Tags.key($0.name) == Tags.key(category) }?.subgroups.first { Tags.key($0) == Tags.key(name) }
            subGroup = known ?? name
        }
        if category == nil { subGroup = nil }
        if category != current?.name { change.category = .init(old: current?.name, new: category) }
        // A sub-group said with a category move is kept even when its name is the same: it is recorded under the new
        // category, the question says it stays, and the new category's list gains it.
        if subGroup != current?.subgroup || (categoryMoved && subGroup != nil && ask.subGroup != .untouched) {
            change.subGroup = .init(old: current?.subgroup, new: subGroup)
        }
        // A sub-group belongs to a category: one asked for on its own is for the category it has now, and Do It refuses
        // if the photoshoot has been moved since.
        if change.subGroup != nil, change.category == nil { change.categoryAtAsk = current?.name }
        return change
    }

    static let aboutNameRefusal = "set_photoshoot_about doesn't change a photoshoot's name: use rename_photoshoot, which renames its folders, finals and Photos record with it. Nothing was changed."

    func artemisAboutKeys(_ change: ArtemisRequest.AboutChange) -> [String] {
        [change.name.map { _ in "name" }, change.category.map { _ in "category" }, change.subGroup.map { _ in "sub_group" }].compactMap { $0 }
    }

    /// What the persona's list in personas.json would gain, as the window's New Category and New Sub-group add to it:
    /// only what the list does not have already. Throws what the window would refuse: a sub-group for a category the
    /// list does not have (the photoshoot's own, say), and the list being paused, still loading or not writable, which
    /// matters only when it has something to add.
    private func aboutListPlan(_ shoot: Photoshoot, _ change: ArtemisRequest.AboutChange) throws -> (category: String?, subGroup: String?) {
        let current = shoot.record.category
        let category = change.category != nil ? change.category?.new : current?.name
        guard let category, let persona = personas.persona(shoot.record.persona) else { return (nil, nil) }
        var list = persona.categoryList
        var addCategory: String?
        if let new = change.category?.new, !list.contains(where: { Tags.key($0.name) == Tags.key(new) }) {
            addCategory = new
            list.append(PersonaCategory(new))
        }
        var addSubGroup: String?
        if let new = change.subGroup?.new {
            guard let at = list.firstIndex(where: { Tags.key($0.name) == Tags.key(category) }) else {
                throw ToolError("\u{201C}\(category)\u{201D} isn't in this persona's categories, so the sub-group wasn't added. Nothing was changed.")
            }
            if !list[at].subgroups.contains(where: { Tags.key($0) == Tags.key(new) }) { addSubGroup = new }
        }
        if addCategory != nil || addSubGroup != nil, let refusal = personas.categoryRefusal(persona) { throw ToolError(refusal.message + " Nothing was changed.") }
        return (addCategory, addSubGroup)
    }

    func artemisAboutQuestion(_ shoot: Photoshoot, _ change: ArtemisRequest.AboutChange) -> ArtemisAsk {
        var ask = ArtemisAsk(title: "Change \u{201C}\(shoot.record.name)\u{201D}'s About card?", facts: aboutFacts(shoot, change),
                             footer: aboutFooter(change))
        ask.facts.insert(.init("Photoshoot", shoot.record.name), at: 0)
        return ask
    }

    /// One fact per key that changes, then what the persona's list gains.
    func aboutFacts(_ shoot: Photoshoot, _ change: ArtemisRequest.AboutChange) -> [ArtemisAsk.Fact] {
        func shown(_ edit: ArtemisRequest.AboutEdit) -> String { "\u{201C}\(edit.old ?? "none")\u{201D} to \u{201C}\(edit.new ?? "none")\u{201D}" }
        let inCategory = change.categoryAtAsk.map { " in \u{201C}\($0)\u{201D}" } ?? ""
        var facts = [change.name.map { ArtemisAsk.Fact("Name", shown($0)) }, change.category.map { ArtemisAsk.Fact("Category", shown($0)) },
                     change.subGroup.map { edit in
                         let what = edit.old == edit.new ? "stays \u{201C}\(edit.new ?? "none")\u{201D}" : shown(edit)
                         return ArtemisAsk.Fact("Sub-group", what + inCategory)
                     }].compactMap { $0 }
        let items = [change.addCategory.map { "\u{201C}\($0)\u{201D}" }, change.addSubGroup.map { "the sub-group \u{201C}\($0)\u{201D}" }].compactMap { $0 }
        if !items.isEmpty {
            facts.append(.init("Adds", "\(items.joined(separator: " and ")) to \(personas.persona(shoot.record.persona)?.name ?? "the persona")'s categories"))
        }
        return facts
    }

    func aboutFooter(_ change: ArtemisRequest.AboutChange) -> String {
        "Only its record changes\(change.name != nil ? ", and a copy of the old record is kept beside it" : ""). No folder or file is renamed, moved or deleted."
    }

    /// Makes the change, as the window's About card does. First worked out again, and refused when it is not the change
    /// that was asked (any key it names, the category a sub-group was asked for in, a rule that now refuses it), so Do It
    /// never writes over something that changed since the question. The record is written first (the name, then the
    /// category), the persona's list last and only for what it lacks; a failure part way says what had already changed.
    /// `between` is a test seam, called after each step with its name.
    @discardableResult
    func artemisSetAbout(_ shoot: Photoshoot, _ change: ArtemisRequest.AboutChange, between: (String) throws -> Void = { _ in }) throws -> Photoshoot {
        guard let shoot = photoshoot(shoot.id) else { throw ToolError("That photoshoot is not listed any more, so nothing was changed.") }
        let fresh = try artemisAboutChange(shoot, AboutAsk(change))
        guard fresh == change else {
            throw ToolError("The photoshoot's name, category or sub-group has changed since the assistant asked (or a rule now refuses it), so nothing was changed. Ask the assistant again.")
        }
        let current = shoot.record.category
        let category = change.category != nil ? change.category?.new : current?.name
        let subGroup = change.subGroup != nil ? change.subGroup?.new : current?.subgroup
        var done: [String] = []
        func stopped(_ reason: String, left: String) -> ToolError { ToolError(([reason] + done + [left]).joined(separator: " ")) }
        if change.category != nil || change.subGroup != nil {
            let kept = photoshoot(shoot.id) ?? shoot
            if let problem = setCategory(category.map { .init(name: $0, subgroup: subGroup) }, of: kept) {
                throw stopped(problem, left: "The category and sub-group were not changed.")
            }
            done.append("The category and sub-group were recorded.")
            do { try between("category") } catch { throw stopped("The change stopped part way.", left: "The persona's list was not changed.") }
        }
        let persona = shoot.record.persona
        if let added = change.addCategory {
            if case let .failure(refusal) = personas.addCategory(added, to: persona) {
                throw stopped(refusal.message, left: "The persona's list was not changed.")
            }
            done.append("\u{201C}\(added)\u{201D} was added to the persona's categories.")
            do { try between("list category") } catch {
                throw stopped("The change stopped part way.", left: change.addSubGroup == nil ? "Nothing else was left to do." : "The sub-group was not added to the persona's list.")
            }
        }
        if let category, let added = change.addSubGroup, case let .failure(refusal) = personas.addSubgroup(added, to: category, of: persona) {
            throw stopped(refusal.message, left: "The sub-group was not added to the persona's list.")
        }
        return photoshoot(shoot.id) ?? shoot
    }
}

/// ASK-UX-e: set_photoshoot_about's items: each photoshoot's ask and what it comes to now (or why it is left out).
/// Worked out again when shown and on Do It, and done only when that comes to the same.
struct AboutBatch: Equatable {
    struct Ask: Equatable {
        var shoot: Photoshoot.ID
        var about: Library.AboutAsk
    }

    struct Entry: Equatable {
        var shoot: Photoshoot.ID
        var about: Library.AboutAsk
        var change: ArtemisRequest.AboutChange?
        var refused: String?
        var writes: Bool { change?.isEmpty == false }
    }

    var entries: [Entry]
    var asks: [Ask] { entries.map { Ask(shoot: $0.shoot, about: $0.about) } }
    var writes: Bool { entries.contains(where: \.writes) }
}

extension Library {
    /// Each item's change as one set_photoshoot_about would work it out; a photoshoot named twice, or a new name an
    /// earlier item also gives, is left out the second time.
    func artemisAboutBatch(_ asks: [AboutBatch.Ask]) -> AboutBatch {
        var seen = Set<Photoshoot.ID>()
        var names: [String: String] = [:]
        return AboutBatch(entries: asks.map { asked in
            var entry = AboutBatch.Entry(shoot: asked.shoot, about: asked.about)
            guard let shoot = photoshoot(asked.shoot) else {
                entry.refused = "That photoshoot is not listed any more."
                return entry
            }
            guard seen.insert(asked.shoot).inserted else {
                entry.refused = "The same photoshoot as earlier in this batch."
                return entry
            }
            do {
                let change = try artemisAboutChange(shoot, asked.about)
                if let new = change.name?.new {
                    if let first = names[Self.nameKey(new)] {
                        entry.refused = "\u{201C}\(first)\u{201D}, earlier in this batch, is being given the same name."
                        return entry
                    }
                    names[Self.nameKey(new)] = shoot.record.name
                }
                entry.change = change
            } catch {
                entry.refused = (error as? ToolError)?.message ?? error.localizedDescription
            }
            return entry
        })
    }

    /// The question: what every change shares once (a category, what the persona's list gains), then one photoshoot per
    /// line with the rest of its changes; those already as asked, and those left out, listed after.
    func artemisAboutBatchQuestion(_ batch: AboutBatch) -> ArtemisAsk {
        let writing = batch.entries.filter(\.writes)
        let facts = writing.map { entry in photoshoot(entry.shoot).map { aboutFacts($0, entry.change ?? .init()) } ?? [] }
        let shared = writing.count < 2 ? [] : (facts.first ?? []).filter { fact in fact.label != "Name" && facts.allSatisfy { $0.contains(fact) } }
        func name(_ id: Photoshoot.ID) -> String { photoshoot(id)?.record.name ?? id.lastPathComponent }
        let renames = writing.contains { $0.change?.name != nil }
        var question = ArtemisAsk(title: writing.count == 1 ? "Change \u{201C}\(name(writing[0].shoot))\u{201D}'s About card?"
                                                            : "Change \(writing.count) photoshoots' About cards?",
                                  facts: shared,
                                  footer: "Only their records change\(renames ? ", and a copy of each renamed one's old record is kept beside it" : ""). No folder or file is renamed, moved or deleted.")
        question.sections.append(.init("Photoshoots (\(writing.count))", zip(writing, facts).map { entry, facts in
            ([name(entry.shoot)] + facts.filter { !shared.contains($0) }.map { "\($0.label) \($0.value)" }).joined(separator: " · ")
        }))
        let unchanged = batch.entries.filter { $0.change?.isEmpty == true }
        if !unchanged.isEmpty { question.sections.append(.init("Already as asked (\(unchanged.count))", unchanged.map { name($0.shoot) })) }
        let refused = batch.entries.filter { $0.refused != nil }
        if !refused.isEmpty { question.sections.append(.init("Left out (\(refused.count))", refused.map { "\(name($0.shoot)): \($0.refused ?? "")" })) }
        return question
    }

    /// Do It on a batch: worked out again and refused whole when it is not what was asked; then each card in turn, as
    /// one set_photoshoot_about does it (an earlier card may already have added a category a later one asked for, so
    /// each is worked out once more just before). Nil problem when every change was made; `failed` names the rest.
    func artemisSetAbouts(_ asked: AboutBatch) -> (problem: String?, failed: Set<Photoshoot.ID>) {
        let fresh = artemisAboutBatch(asked.asks)
        guard fresh == asked else {
            return ("A photoshoot's name, category or sub-group has changed since the assistant asked (or a rule now refuses it), so nothing was changed. Ask the assistant again.",
                    Set(asked.entries.filter(\.writes).map(\.shoot)))
        }
        var problems: [String] = []
        var failed = Set<Photoshoot.ID>()
        for entry in fresh.entries where entry.writes {
            guard let shoot = photoshoot(entry.shoot) else { continue }
            do {
                let now = try artemisAboutChange(shoot, entry.about)
                if !now.isEmpty { try artemisSetAbout(shoot, now) }
            } catch {
                failed.insert(entry.shoot)
                problems.append("\(shoot.record.name): \((error as? ToolError)?.message ?? error.localizedDescription)")
            }
        }
        return (problems.isEmpty ? nil : "Some About cards were not changed. " + problems.joined(separator: " "), failed)
    }
}
