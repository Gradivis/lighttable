//
//  ArtemisFinalMetaTools.swift
//  LightTable
//
//  FINAL-META: set_final_metadata writes finals' description,
//  keywords and quality stars as the user's own, through the paths the window uses (FinalsCaptions, source user, so
//  Analyse Finals never writes over them; Library.mark for picks.json's Finals stars), one coordinated write per file
//  for the whole batch. Behind Settings › Artemis › "Allow Artemis to edit and export photos" like set_edit_settings:
//  off, it asks (orange); on, it saves. export_finals_meta writes the derived finals-meta.json (FinalMeta) beside
//  analysis.json in the photoshoot's own folder, never inside a Finals folder; it changes no record or photo, so it
//  does not ask. LT-EXPORT-ROWS: record_unrecorded_finals writes finals.json rows for finals the Export sheet made before
//  it recorded them (FinalsExportRecord's backfill), behind the same switch; it never touches a final.
//

import Foundation

/// What set_final_metadata was asked: the finals by name (partners added by apply_to_variants included) and the fields
/// given; a field left out is nil and never touched.
struct FinalMetaBatch: Equatable {
    var shoot: Photoshoot.ID
    var finals: [String]
    var description: String?
    var keywords: [String]?
    var mode: FinalMeta.KeywordsMode
    var stars: Int?
    /// Each final apply_to_variants added, and the final named that brought it.
    var partners: [String: String]
}

/// One final as set_final_metadata left it (or, for a dry run, would leave it). Only the fields given are answered.
struct FinalMetaOutcome {
    var name: String
    var partnerOf: String?
    var before: (description: String, keywords: [String], stars: Int)
    var after: (description: String, keywords: [String], stars: Int)
    var fields: (description: Bool, keywords: Bool, stars: Bool)
    var problem: String?

    var changed: Bool { before.description != after.description || before.keywords != after.keywords || before.stars != after.stars }

    var json: JSON {
        var out: [String: JSON] = ["final": .string(name), "partner_of": partnerOf.map(JSON.string) ?? .null, "changed": .bool(changed),
                                   "problem": problem.map(JSON.string) ?? .null]
        if fields.description { out["description"] = ["from": .string(before.description), "to": .string(after.description)] }
        if fields.keywords {
            out["keywords"] = ["from": .array(before.keywords.map(JSON.string)), "to": .array(after.keywords.map(JSON.string))]
        }
        if fields.stars { out["stars"] = ["from": .number(Double(before.stars)), "to": .number(Double(after.stars))] }
        return .object(out)
    }
}

extension ArtemisTools {
    static let finalMetaToolNames = ["set_final_metadata", "export_finals_meta", "record_unrecorded_finals"]
    static let finalMetaMaxFinals = 1000

    var finalMetaTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id from list_photoshoots, or its exact name."]
        let allow = " Runs at once when Allow the assistant to edit and export photos is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        return [
            Tool(name: "set_final_metadata",
                 description: "Set finals' description, keywords and quality stars, saved as the user's own words (the photoshoot's analysis.json, under the RAW each final was made from, so Analyse Finals never writes over them) and the Edits side's stars (picks.json, as the Finals grid saves them). finals: file names in the photoshoot's Finals folder(s) (V2 Finals and V1 Finals; one level down as Sub/name.jpg). Any of: description (\"\" clears it), keywords (a list) with keywords_mode add (the default: after the keywords there now, each once) or replace, stars (0 to 5; 0 clears to unrated). A field left out is never touched. apply_to_variants: also each final that is a version of the same RAW (an alternate such as its black and white, as finals.json records it, else as its file name says: <photoshoot>-<RAW>-<version name>), answered with partner_of. One write per file for the whole batch. dry_run gives each final's fields from and to, and the names not found (unknown), and writes nothing; without dry_run an unknown name refuses the call." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "finals": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.finalMetaMaxFinals)), "items": ["type": "string"]],
                    "description": ["type": "string"],
                    "keywords": ["type": "array", "maxItems": 200, "items": ["type": "string"]],
                    "keywords_mode": ["type": "string", "enum": .array(FinalMeta.KeywordsMode.allCases.map { .string($0.rawValue) })],
                    "stars": ["type": "integer", "minimum": 0, "maximum": 5],
                    "apply_to_variants": ["type": "boolean"],
                    "dry_run": ["type": "boolean"]],
                    "required": ["photoshoot", "finals"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await setFinalMeta(a) },
            Tool(name: "export_finals_meta",
                 description: "Write finals-meta.json in the photoshoot's own folder (beside analysis.json, never inside a Finals folder), replacing it whole: version 1, photoshoot, generated (ISO 8601) and finals, every final in its Finals folder(s) now by file name, each with raw ({name, captured}, or null when its RAW is not known), description and keywords (accepted words only: the user's own or accepted ones, never pending suggestions or Vision's facts; \"\" and [] when none), stars (1 to 5, or null when unrated), content (content flags: nudity, sexual, explicit; [] when none; a final with no stars or flags of its own has its RAW's) and variant_of (the main final of the same RAW when this one is a version of it, else null). LT-PHOTOSHOOT-RENAME, still version 1 (added keys only): top-level aliases (the photoshoot's earlier names, oldest first, [] when none) and slug (its web name: the one a rename gave it, else made from its name), and per final formerly (its file name before the newest photoshoot rename, from rename-map-<date>.json beside the photoshoot, or null). Plain JSON with sorted keys, for scripts. Answers the file's path and counts. Changes no record and no photo.",
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot], "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
                try only(a, ["photoshoot"])
                return .ok(try exportFinalsMeta(a))
            },
            Tool(name: "record_unrecorded_finals",
                 description: "Record in finals.json the finals in the photoshoot's Finals folder(s) that have no row there yet (made with the Export sheet before it recorded them, or put there by hand), each under the RAW and version its file name gives (as set_final_metadata finds them: <photoshoot>-<RAW>-<version name>), so later tools know them for sure. Each row is marked as made with the Export sheet: Update finals never makes it again, and says only when its RAW is newer. Writes only finals.json (and finals-v2.json), never a final. dry_run lists each final it would record with its folder, RAW and version, and the finals no RAW was found for (unresolved), and writes nothing." + allow,
                 inputSchema: ["type": "object", "properties": ["photoshoot": photoshoot, "dry_run": ["type": "boolean"]],
                               "required": ["photoshoot"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try recordUnrecordedFinals(a) },
        ]
    }

    // MARK: set_final_metadata

    private func setFinalMeta(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "finals", "description", "keywords", "keywords_mode", "stars", "apply_to_variants", "dry_run"])
        let shoot = try photoshootByIDOrName(a)
        let dryRun = try boolean(a, "dry_run") ?? false
        guard let values = a["finals"]?.arrayValue, !values.isEmpty, values.count <= Self.finalMetaMaxFinals else {
            throw ToolError("finals must list 1 to \(Self.finalMetaMaxFinals) file names.")
        }
        let asked = try values.map { value -> String in
            guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, !Self.hasHiddenCharacters(text) else {
                throw ToolError("Each final is a file name in the photoshoot's Finals folder, with no control characters.")
            }
            return text
        }
        let description = try optionalString(a, "description").map { text -> String in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count <= 2000, !Self.hasHiddenCharacters(trimmed) else {
                throw ToolError("description is plain text on one line, at most 2000 characters.")
            }
            return trimmed
        }
        let keywords = try a["keywords"].flatMap { value -> [String]? in
            if value == .null { return nil }
            guard let list = value.arrayValue, list.count <= 200 else { throw ToolError("keywords is a list of at most 200 words.") }
            return try list.map { item in
                guard let word = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty, word.count <= 100,
                      !Self.hasHiddenCharacters(word) else {
                    throw ToolError("Each keyword is plain text of 1 to 100 characters.")
                }
                return word
            }
        }
        let modeText = try optionalString(a, "keywords_mode")
        if modeText != nil, keywords == nil { throw ToolError("keywords_mode goes with keywords.") }
        guard let mode = FinalMeta.KeywordsMode(rawValue: modeText ?? FinalMeta.KeywordsMode.add.rawValue) else {
            throw ToolError("keywords_mode must be add or replace.")
        }
        let stars = try optionalInt(a, "stars", in: 0...5)
        guard description != nil || keywords != nil || stars != nil else {
            throw ToolError("Say what to set: description, keywords or stars.")
        }
        let variants = try boolean(a, "apply_to_variants") ?? false
        guard PhotoshootPlan.isFolder(URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)) else {
            throw ToolError("\(shoot.record.name)'s Finals folder can't be reached now. Nothing was asked.")
        }

        let all = FinalMeta.finals(of: shoot.record, shoot: shoot.folder)
        var named: [FinalMetaFinal] = []
        var unknown: [String] = []
        for text in asked {
            guard let final = Self.finalNamed(text, in: all) else { unknown.append(text); continue }
            if !named.contains(where: { $0.name == final.name }) { named.append(final) }
        }
        if !unknown.isEmpty, !dryRun {
            throw ToolError("No final \(unknown.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")) in \(shoot.record.name)'s Finals folders. Nothing was asked.")
        }
        var partners: [String: String] = [:]
        if variants {
            for final in named {
                for partner in FinalMeta.partners(of: final, in: all) where !named.contains(where: { $0.name == partner.name }) && partners[partner.name] == nil {
                    partners[partner.name] = final.name
                }
            }
        }
        let batch = FinalMetaBatch(shoot: shoot.id, finals: named.map(\.name) + partners.keys.sorted(), description: description,
                                   keywords: keywords, mode: mode, stars: stars, partners: partners)
        let added: JSON = .array(partners.sorted { $0.key < $1.key }.map { pair -> JSON in ["final": .string(pair.key), "partner_of": .string(pair.value)] })
        if dryRun {
            var outcomes: [FinalMetaOutcome] = []
            if !batch.finals.isEmpty { outcomes = try await library.artemisSetFinalMeta(batch, dryRun: true) }
            return .ok(["dry_run": true, "photoshoot": .string(shoot.record.name), "finals": .array(outcomes.map(\.json)),
                        "variants_added": added, "unknown": .array(unknown.map(JSON.string))])
        }
        guard switches.editExport else { return try ask(library.artemisFinalMetaQuestion(shoot, batch), .setFinalMetadata(batch)) }
        let done = try await library.artemisSetFinalMeta(batch)
        return .ok(["photoshoot": .string(shoot.record.name), "finals": .array(done.map(\.json)), "variants_added": added])
    }

    /// A final by its name in its Finals folder, else by its file name in any case when only one final has it.
    nonisolated static func finalNamed(_ text: String, in all: [FinalMetaFinal]) -> FinalMetaFinal? {
        if let exact = all.first(where: { $0.name == text }) { return exact }
        let loose = all.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame || $0.url.lastPathComponent.caseInsensitiveCompare(text) == .orderedSame }
        return loose.count == 1 ? loose[0] : nil
    }

    func boolean(_ a: [String: JSON], _ key: String) throws -> Bool? {
        switch a[key] {
        case nil, .null?: return nil
        case let .bool(value)?: return value
        default: throw ToolError("\(key) must be true or false.")
        }
    }

    // MARK: record_unrecorded_finals

    private func recordUnrecordedFinals(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "dry_run"])
        let shoot = try photoshootByIDOrName(a)
        let dryRun = try boolean(a, "dry_run") ?? false
        guard PhotoshootPlan.isFolder(URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)) else {
            throw ToolError("\(shoot.record.name)'s Finals folder can't be reached now. Nothing was asked.")
        }
        let plan = FinalsExportRecord.backfillPlan(record: shoot.record, shoot: shoot.folder)
        let listed: JSON = .array(plan.items.map { item -> JSON in
            ["final": .string(item.name), "folder": .string(item.folder.lastPathComponent), "raw": .string(item.original),
             "version": item.version.map(JSON.string) ?? .null]
        })
        let answer: [String: JSON] = ["photoshoot": .string(shoot.record.name), "finals": listed,
                                      "unresolved": .array(plan.unresolved.map(JSON.string)), "refused": .array(plan.refused.map(JSON.string))]
        if dryRun { return .ok(.object(answer.merging(["dry_run": true]) { $1 })) }
        guard !plan.items.isEmpty else { throw ToolError("Every final in \(shoot.record.name)'s Finals folders is recorded already, or has no RAW to record it under. Nothing was asked.") }
        guard switches.editExport else { return try ask(library.artemisRecordFinalsQuestion(shoot, plan), .recordUnrecordedFinals(shoot.id)) }
        if let problem = library.artemisRecordUnrecordedFinals(shoot.id) { throw ToolError(problem) }
        return .ok(.object(answer))
    }

    // MARK: export_finals_meta

    private func exportFinalsMeta(_ a: [String: JSON]) throws -> JSON {
        let shoot = try photoshootByIDOrName(a)
        let (document, counts) = try library.artemisFinalsMetaDocument(shoot)
        let url = shoot.folder.appending(path: FinalMeta.fileName)
        do { try FinalMeta.write(document, to: url) } catch { throw ToolError("\(FinalMeta.fileName) couldn't be written: \(error.localizedDescription).") }
        return ["photoshoot": .string(shoot.record.name), "file": .string(url.path), "finals": .number(Double(counts.finals)),
                "with_words": .number(Double(counts.words)), "with_stars": .number(Double(counts.stars))]
    }
}

extension Library {
    /// The question set_final_metadata asks while the switch is off: what changes once, then the finals.
    func artemisFinalMetaQuestion(_ shoot: Photoshoot, _ batch: FinalMetaBatch) -> ArtemisAsk {
        var facts: [ArtemisAsk.Fact] = [.init("Photoshoot", shoot.record.name)]
        if let text = batch.description { facts.append(.init("Description", text.isEmpty ? "cleared" : "\u{201C}\(text)\u{201D}")) }
        if let words = batch.keywords {
            let list = words.isEmpty ? "none" : words.joined(separator: ", ")
            facts.append(.init(batch.mode == .add ? "Keywords added" : "Keywords set to", list))
        }
        if let stars = batch.stars { facts.append(.init("Stars", stars == 0 ? "none (unrated)" : "\(stars)")) }
        var question = ArtemisAsk(title: "Set the words and stars of \(ArtemisAsk.count(batch.finals.count, "final")) in \u{201C}\(shoot.record.name)\u{201D}?",
                                  facts: facts,
                                  footer: "Saved as the user's own words in the photoshoot's analysis.json, so Analyse Finals never writes over them, and stars in picks.json. No photo file is touched; nothing else changes.")
        question.sections.append(.init("Finals", batch.finals.map { name in batch.partners[name].map { "\(name) (a version of the same RAW as \($0))" } ?? name }))
        return question
    }

    /// The question record_unrecorded_finals asks while the switch is off.
    func artemisRecordFinalsQuestion(_ shoot: Photoshoot, _ plan: FinalsExportRecord.Backfill) -> ArtemisAsk {
        var question = ArtemisAsk(title: "Record \(ArtemisAsk.count(plan.items.count, "final")) of \u{201C}\(shoot.record.name)\u{201D} in finals.json?",
                                  facts: [.init("Photoshoot", shoot.record.name)],
                                  footer: "Each is recorded under the RAW and version its name gives, as made with the Export sheet: Update finals never makes it again. Only finals.json is written; no final is changed.")
        question.sections.append(.init("Finals", plan.items.map { item in
            "\(item.name): \(item.original)" + (item.version.map { " (version \($0))" } ?? "")
        }))
        if !plan.unresolved.isEmpty { question.sections.append(.init("Left as they are, no RAW found (\(plan.unresolved.count))", plan.unresolved)) }
        return question
    }

    /// Records the photoshoot's unrecorded finals as they are now (planned again, so a final recorded or gone since the
    /// question is left out); nil when done, else what couldn't be written.
    func artemisRecordUnrecordedFinals(_ id: Photoshoot.ID) -> String? {
        guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was recorded." }
        let plan = FinalsExportRecord.backfillPlan(record: shoot.record, shoot: shoot.folder)
        let problems = plan.refused + FinalsExportRecord.backfill(plan, record: shoot.record, shoot: shoot.folder)
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    /// Each final's fields before and after; without `dryRun`, the words saved in one write per analysis.json and the
    /// stars in one picks.json write. A final that can't be saved says why; the rest go on.
    func artemisSetFinalMeta(_ batch: FinalMetaBatch, dryRun: Bool = false) async throws -> [FinalMetaOutcome] {
        guard let shoot = photoshoot(batch.shoot) else { throw ToolError("That photoshoot is not listed any more, so nothing was changed.") }
        let all = FinalMeta.finals(of: shoot.record, shoot: shoot.folder)
        let missing = batch.finals.filter { name in !all.contains { $0.name == name } }
        guard missing.isEmpty else {
            throw ToolError("Not in \(shoot.record.name)'s Finals folders now: \(missing.joined(separator: ", ")). Nothing was changed.")
        }
        let finals = batch.finals.compactMap { name in all.first { $0.name == name } }
        guard let picks = currentPicks(of: shoot) else { throw ToolError(Library.unreadablePicksNotice) }
        let ratings = picks.ratings[.finals] ?? [:]
        let words = batch.description != nil || batch.keywords != nil
        let places = analysisPlaces
        let placed = places.places(finals.map(\.url))
        var files: [URL: ShootAnalysis?] = [:]
        var outcomes: [FinalMetaOutcome] = []
        for final in finals {
            let place = placed[final.url] ?? places.place(of: final.url)
            if files[place.file] == nil { files[place.file] = .some(ShootAnalysis.load(place.file)) }
            let file = files[place.file] ?? nil
            let stored = file?.entry(final: place.name, raw: place.raw) ?? Caption()
            let embedded = FinalAnalysis.embedded(final.url)
            let shown = FinalAnalysis.combined(stored: stored, embedded: embedded)
            let next = FinalAnalysis.combined(stored: FinalMeta.applied(stored, embedded: embedded, description: batch.description,
                                                                        keywords: batch.keywords, mode: batch.mode), embedded: embedded)
            let rating = ratings[final.name] ?? 0
            var outcome = FinalMetaOutcome(name: final.name, partnerOf: batch.partners[final.name],
                                           before: (shown.description, shown.keywords, rating),
                                           after: (next.description, next.keywords, batch.stars ?? rating),
                                           fields: (batch.description != nil, batch.keywords != nil, batch.stars != nil))
            if words, file == nil {
                outcome.problem = "its photoshoot's analysis.json can't be read now (still downloading, or from a newer LightTable), so its words were left as they are"
                outcome.after.description = shown.description
                outcome.after.keywords = shown.keywords
            }
            outcomes.append(outcome)
        }
        guard !dryRun else { return outcomes }

        if words {
            let changes: [(final: URL, description: String?, keywords: [String]?)] = zip(finals, outcomes).filter { $0.1.problem == nil }
                .map { (final: $0.0.url, description: batch.description, keywords: batch.keywords) }
            let problems = artemisCaptions().edit(changes, mode: batch.mode, places: places, update: artemisAnalysisUpdate)
            for (index, final) in finals.enumerated() {
                guard let problem = problems[final.url.standardizedFileURL.path] else { continue }
                outcomes[index].problem = "its words couldn't be saved: \(problem)"
                outcomes[index].after.description = outcomes[index].before.description
                outcomes[index].after.keywords = outcomes[index].before.keywords
            }
        }
        if let stars = batch.stars {
            let rating = Set(outcomes.filter { $0.before.stars != stars }.map(\.name))
            if !rating.isEmpty {
                do {
                    try await mark(rating, .rating(stars), side: .finals, in: shoot).value
                } catch {
                    for index in outcomes.indices where rating.contains(outcomes[index].name) {
                        let why = "its stars couldn't be saved: \(error.localizedDescription)"
                        outcomes[index].problem = outcomes[index].problem.map { $0 + "; " + why } ?? why
                        outcomes[index].after.stars = outcomes[index].before.stars
                    }
                }
            }
        }
        return outcomes
    }

    /// finals-meta.json's contents for the photoshoot now, and how many finals, with words, with stars. Refused when its
    /// Finals folder, picks.json or analysis.json can't be read, so a file is never written from half the facts.
    func artemisFinalsMetaDocument(_ shoot: Photoshoot, now: Date = .now) throws -> (document: [String: Any], counts: (finals: Int, words: Int, stars: Int)) {
        guard PhotoshootPlan.isFolder(URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)) else {
            throw ToolError("\(shoot.record.name)'s Finals folder can't be reached now. Nothing was written.")
        }
        guard let picks = currentPicks(of: shoot) else { throw ToolError(Library.unreadablePicksNotice) }
        let finals = FinalMeta.finals(of: shoot.record, shoot: shoot.folder)
        let places = analysisPlaces
        let placed = places.places(finals.map(\.url))
        var files: [URL: ShootAnalysis] = [:]
        var words: [String: Caption] = [:]
        var raws: [String: RawIdentity] = [:]
        for final in finals {
            let place = placed[final.url] ?? places.place(of: final.url)
            if files[place.file] == nil {
                guard let file = ShootAnalysis.load(place.file) else {
                    throw ToolError("\(shoot.record.name)'s analysis.json can't be read now (still downloading, or from a newer LightTable). Nothing was written.")
                }
                files[place.file] = file
            }
            let stored = files[place.file]?.entry(final: place.name, raw: place.raw) ?? Caption()
            var accepted = FinalAnalysis.combined(stored: stored, embedded: FinalAnalysis.embedded(final.url))
            accepted.suggested = nil
            accepted.vision = nil
            words[final.name] = accepted
            if let raw = place.raw { raws[final.name] = raw }
        }
        let originalOf = finals.reduce(into: [String: String]()) { out, final in out[final.name] = final.original }
        let stars = FinalMarks.ratings(picks.ratings[.finals] ?? [:], originals: picks.ratings[.originals] ?? [:], originalOf: originalOf)
        let content = FinalMarks.content(picks.content[.finals] ?? [:], originals: picks.content[.originals] ?? [:], originalOf: originalOf)
        let document = FinalMeta.document(photoshoot: shoot.record.name, finals: finals, words: words, raws: raws, stars: stars,
                                          content: content, generated: now,
                                          aliases: shoot.record.aliases, slug: shoot.record.slug ?? Gallery.slugify(shoot.record.name),
                                          formerly: ShootRename.formerly(in: shoot.folder))
        let counts = (finals.count, words.values.filter { !$0.isEmpty }.count, finals.filter { (stars[$0.name] ?? 0) > 0 }.count)
        return (document, counts)
    }
}
