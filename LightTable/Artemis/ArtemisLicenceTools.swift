//
//  ArtemisLicenceTools.swift
//  LightTable
//
//  MCP-LICENCE: licensing through the bridge. Two reads (list_buyers, list_licences) and two writes that always ask
//  (ensure_buyer, grant_licence), run on the user's Do It through Library.changeLicences, the photo panel's own writer
//  (coordinated replace of licences.json, mirrored like every record, exclusivity checked against memory and again
//  inside the write). A licence follows the photo by its ORIGINAL's content hash, so
//  grant_licence resolves each final back to its original as the photo panel does: finals.json's record for a final in
//  a Finals folder, else FinalsSync.matcher by name (the raw's stem as a token of the final's, so a shoot prefix and a
//  _V1 suffix both fall away), over the originals in originals.json and the RAW Workbench folder. A final that matches
//  no original, more than one, or one without a hash is reported and never written. Granting again for the same photo,
//  buyer and kind updates that licence (its start date when it has none, a published link it lacks); nothing removes a
//  buyer or a licence. LIC-RENEW: once that licence has ended, granting again records a new one and
//  the ended one stays as history; only amend_ended changes an ended licence.
//

import Foundation

extension ArtemisTools {
    static let licenceToolNames = ["list_buyers", "list_licences", "ensure_buyer", "grant_licence"]

    var licenceTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id from list_photoshoots, or its exact name."]
        let categories = CustomerCategory.withoutFolder.map(\.rawValue)
        let always = " Always needs confirmation: nothing is written until the user chooses Do It in LightTable, which works it out again and writes nothing if anything it named has changed since."
        return [
            Tool(name: "list_buyers",
                 description: "The buyers in LightTable's customers (licences.json): id, name and category (buyer, agency, exclusive-agency, free-site). Clients with a folder are not listed. Read only.",
                 inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]) { [self] a in
                try only(a, [])
                return .ok(try await listBuyers())
            },
            Tool(name: "list_licences",
                 description: "Licences recorded in licences.json, for a photoshoot (its originals' photos), for a buyer, or both. Each: licence_id, buyer (id, name, category; or a client), kind, date (its start date), end_date (else empty), ended (true once that has passed: history, kept beside the licence that renewed it), published_at (the newest link or ID typed or set, else empty), the photo (file: the newest file it was seen as; original: its original's name when a photoshoot is given; original_hash), granted_on (the file it was granted on, or null), linked (false for an unlinked final's licence), group (the files it covers, when a photoshoot is given). Read only.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "buyer": ["type": "string", "description": "A buyer's name (any case) or id, from list_buyers."]],
                    "additionalProperties": false]) { [self] a in
                try only(a, ["photoshoot", "buyer"])
                return .ok(try await listLicences(a))
            },
            Tool(name: "ensure_buyer",
                 description: "Make sure a buyer of this name is in LightTable's customers. A client or buyer already there (name matched in any case; a client first) is returned as it is (created false, with its kind) and never edited, whatever category is given; otherwise it asks to add it with that category, writing only licences.json. Nothing removes a buyer." + always,
                 inputSchema: ["type": "object", "properties": [
                    "name": ["type": "string", "description": "The buyer's name, e.g. Pexels."],
                    "category": ["type": "string", "enum": .array(categories.map(JSON.string)), "description": "For a new buyer: free-site for a site that gives photos away (Pexels)."]],
                    "required": ["name", "category"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await ensureBuyer(a) },
            Tool(name: "grant_licence",
                 description: "Record one licence per final, in one confirmation for the whole batch: a backfill of many photos, photoshoots, buyers and licence kinds is one Do It. Each item is a final's name or path (using the top-level photoshoot, buyer, kind, date and published_at), or an object with its own: {\"item\": \"5DM02552\", \"photoshoot\": \"Winter Walk\", \"published_at\": \"https://www.pexels.com/photo/10000023/\", \"date\": \"2026-11-25\"}, and buyer, kind, create_buyer_if_missing, exclusivity, territory or amend_ended when they differ. Each final is resolved back to its original (licences follow the original's content hash): by finals.json's record, else by the raw's name inside the final's (\"Hills---North-DSCF0766.png\" or \"..._V1.png\" is DSCF0766). A final found nowhere, matching no original or more than one, the same photo twice for the same buyer and kind, or an original with no content hash yet is reported by name and left out; the others go ahead on Do It. Granting again for the same photo, buyer and kind updates that licence (sets published_at when it lacks it; a start date only when it has none), never a second one; with nothing to change it answers at once (unchanged) without asking. When that licence has ended, granting again records a new one (created, with renews naming the ended one, which is kept as it is): it carries over the ended one's exclusivity and territory unless given here, never its fee or end date. A date on or before the day the ended licence ended is an old grant run again: unchanged, or refused when it has a link that licence lacks, never a new licence. To add a link to the ended one instead, say amend_ended. Nothing is deleted. Exclusivity rules apply as in the photo panel, over the whole group. The buyer may be a client of that name, and the licence then names the client. With one photoshoot, buyer, kind, date and link the answer is as before; otherwise it is {written, groups: [one such answer per photoshoot, buyer, kind, date and link]}." + always,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "items": ["type": "array", "minItems": 1, "maxItems": .number(Double(Self.maxPhotos)),
                              "items": ["oneOf": [["type": "string"],
                                                  ["type": "object", "properties": [
                                                    "item": ["type": "string", "description": "The final or original, as a string item is given."],
                                                    "photoshoot": photoshoot,
                                                    "buyer": ["type": "string"], "kind": ["type": "string"],
                                                    "create_buyer_if_missing": ["type": "string", "enum": .array(categories.map(JSON.string))],
                                                    "date": ["type": "string"], "published_at": ["type": "string"], "amend_ended": ["type": "boolean"],
                                                    "exclusivity": ["type": "string", "enum": [.string(Licence.exclusive), .string(Licence.nonExclusive)]],
                                                    "territory": ["type": "string"]],
                                                   "required": ["item"], "additionalProperties": false]]],
                              "description": "Finals by absolute path, or by file name (with or without extension) found in the photoshoot's folder (one level of subfolders, e.g. Stock) or its Finals folders; an original (RAW Workbench) by path or name too, finals tried first. A licence covers the whole group: the RAW, its camera JPEG and every final made from it. An object gives that item its own photoshoot, buyer, kind, create_buyer_if_missing, date, published_at, exclusivity, territory or amend_ended; anything it leaves out is the top-level value."],
                    "buyer": ["type": "string", "description": "The buyer's name (any case) or id, from list_buyers; the default for every item."],
                    "create_buyer_if_missing": ["type": "string", "enum": .array(categories.map(JSON.string)),
                                                "description": "Add the buyer with this category if there is none of that name (in the same confirmation). Without it an unknown buyer is refused."],
                    "kind": ["type": "string", "description": .string("The licence type, free text; the usual ones: \(LicenceWords.types.joined(separator: ", ")). Free/CC License for a free-site standard licence (free to use, no attribution required, e.g. Pexels).")],
                    "date": ["type": "string", "description": "yyyy-MM-dd, the licence's start date; today when left out."],
                    "published_at": ["type": "string", "description": "Where it was published: a URL or an ID. Optional; can be set later by granting again."],
                    "exclusivity": ["type": "string", "enum": [.string(Licence.exclusive), .string(Licence.nonExclusive)],
                                    "description": "Optional: whether the licence is exclusive. Set on a licence that says neither; refused where one already says otherwise (it is changed in LightTable)."],
                    "territory": ["type": "string", "description": "Optional: where the licence holds, free text (e.g. Worldwide). As exclusivity, never changed once said."],
                    "amend_ended": ["type": "boolean", "description": "Change the licence that has ended (the latest to end, if several) instead of recording a new one: adds published_at to it. Its end date stays. Refused for a photo with no ended licence of that buyer and kind."],
                    "allow_unlinked": ["type": "boolean", "description": "Record a licence on a final that matches no original (a composite, a stock-only file) or more than one, keyed by the final itself and shown as Unlinked; without it such finals are refused."]],
                    "required": ["items"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await grantLicence(a) },
        ]
    }

    // MARK: Reads

    func freshLicences() async -> LicenceFile.Contents {
        let settings = library.personas.folder
        return await Task.detached(priority: .userInitiated) { LicenceFile.read(in: settings) }.value
    }

    private func buyerJSON(_ buyer: LicenceFile.Buyer) -> JSON {
        ["id": .string(buyer.id), "name": .string(buyer.name), "category": .string(buyer.category.rawValue)]
    }

    private func listBuyers() async throws -> JSON {
        let contents = await freshLicences()
        return ["buyers": .array(contents.buyers.map(buyerJSON)), "problem": contents.problem.map(JSON.string) ?? .null]
    }

    private func listLicences(_ a: [String: JSON]) async throws -> JSON {
        let contents = await freshLicences()
        let shoot = try a["photoshoot"] == nil ? nil : photoshootByIDOrName(a)
        var buyer: Library.NamedCustomer?
        if let text = try optionalString(a, "buyer") {
            guard let found = library.customer(named: text, in: contents) else { throw ToolError("No buyer \"\(text)\". list_buyers gives them.") }
            buyer = found
        }
        guard shoot != nil || buyer != nil else { throw ToolError("Say a photoshoot, a buyer, or both.") }
        var names: [String: String] = [:]
        var folders: [String] = []
        // LNK5: each original's group, by its hash (the files that share its licences).
        var groups: [String: [String]] = [:]
        if let shoot {
            let input = LicenceLink.Shoot(folder: shoot.folder, workingCopy: library.originalsFolder(of: shoot), finalsFolders: FinalsVersions.folders(of: shoot.record))
            let read = await Task.detached(priority: .userInitiated) { () -> ([String: OriginalEntry], [String: [String]])? in
                guard let index = OriginalsIndex.readChecked(in: input.folder) else { return nil }
                let resolver = LicenceLink.Resolver(input, index: index)
                var groups: [String: [String]] = [:]
                for entry in index.values where !entry.sha256.isEmpty && groups[entry.sha256] == nil {
                    guard let bench = input.workingCopy else { break }
                    let group = resolver.group(bench.appending(path: entry.path))
                    if let hash = group.photo.hash { groups[hash] = LicenceLink.names(group, in: resolver) }
                }
                return (index, groups)
            }.value
            guard let (index, found) = read else { throw ToolError(OriginalsIndex.notReady("its licences can't be listed")) }
            groups = found
            for entry in index.values where !entry.sha256.isEmpty { names[entry.sha256] = entry.path }
            folders = ([shoot.folder] + FinalsVersions.folders(of: shoot.record) + [library.originalsFolder(of: shoot)].compactMap { $0 }).map { Library.pathKey($0) + "/" }
        }
        let clients = library.allClients
        let aliases = CustomerEntry.aliases(clients: clients)
        let today = Exclusivity.today()
        var rows: [(sort: String, json: JSON)] = []
        for (key, photo) in contents.photos {
            let hash = key.hasPrefix(LicencePhoto.provisionalPrefix) ? nil : key
            if shoot != nil {
                let mine = hash.map { names[$0] != nil } ?? photo.paths.contains { path in folders.contains { path.hasPrefix($0) } }
                guard mine else { continue }
            }
            for licence in photo.licences {
                if let buyer, (aliases[licence.customer] ?? licence.customer) != buyer.customer { continue }
                let customer: JSON
                if licence.customer.kind == LicenceCustomer.buyer, let b = contents.buyer(licence.customer.id) {
                    customer = buyerJSON(b)
                } else {
                    customer = ["kind": .string(licence.customer.kind), "id": .string(licence.customer.id),
                                "name": .string(LicenceWords.customerName(licence.customer, clients: clients, buyers: contents.buyers))]
                }
                let file = photo.paths.first.map { ($0 as NSString).lastPathComponent }
                let original = hash.flatMap { names[$0] }
                // LIC-RENEW: a photo's licences in the order they started, the ended one before its renewal.
                rows.append((sort: [original ?? file ?? key, licence.startDate, licence.id].joined(separator: " "), json: [
                    "licence_id": .string(licence.id), "buyer": customer, "kind": .string(licence.type), "date": .string(licence.startDate),
                    "end_date": .string(licence.endDate), "ended": .bool(licence.hasEnded(today: today)),
                    "published_at": .string(licence.published.last { !$0.delivered && !$0.url.isEmpty }?.url ?? ""),
                    "photo": ["file": file.map(JSON.string) ?? .null, "original": original.map(JSON.string) ?? .null,
                              "original_hash": hash.map(JSON.string) ?? .null],
                    // LNK5: the file it was granted on, whether it is keyed by an original, and the files it covers.
                    "granted_on": licence.grantedOn.map(LicenceGrant.json) ?? .null, "linked": .bool(hash != nil),
                    "group": hash.flatMap { groups[$0] }.map { .array($0.map(JSON.string)) } ?? .null]))
            }
        }
        let sorted = rows.sorted { $0.sort.localizedStandardCompare($1.sort) == .orderedAscending }
        return ["count": .number(Double(sorted.count)), "licences": .array(sorted.map(\.json)), "problem": contents.problem.map(JSON.string) ?? .null]
    }

    // MARK: Writes

    private func ensureBuyer(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["name", "category"])
        let name = (try optionalString(a, "name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError("Give the buyer's name.") }
        guard let category = try buyerCategory(a, "category") else { throw ToolError("Give the category.") }
        let contents = await freshLicences()
        if let found = library.customer(named: name, in: contents) {
            return .ok(["id": .string(found.customer.id), "name": .string(found.name), "category": .string(found.category.rawValue),
                        "kind": .string(found.customer.kind), "created": false])
        }
        if let refusal = Library.writableRefusal(contents) { throw ToolError(refusal) }
        return try ask(ArtemisAsk(title: "Add the buyer \u{201C}\(name)\u{201D}?", facts: [.init("Buyer", name), .init("Category", category.label)],
                                  footer: "Only the customers list in licences.json changes. Nothing is removed or deleted."),
                       .ensureBuyer(name: name, category: category))
    }

    private func grantLicence(_ a: [String: JSON]) async throws -> ToolResult {
        let keys: Set<String> = ["photoshoot", "buyer", "create_buyer_if_missing", "kind", "date", "published_at", "amend_ended", "exclusivity", "territory"]
        try only(a, keys.union(["items", "allow_unlinked"]))
        guard let values = a["items"]?.arrayValue, !values.isEmpty else { throw ToolError("items must list at least one final.") }
        guard values.count <= Self.maxPhotos else { throw ToolError("At most \(Self.maxPhotos) finals at a time.") }
        let allowUnlinked = try unlinkedAllowed(a)
        // ASK-UX-c: an item is a string with the top-level values, or an object with its own; one group per photoshoot,
        // buyer, kind, date and link, in the order first asked.
        var asks: [LicenceGrant.Ask] = []
        var index: [String: Int] = [:]
        for value in values {
            var fields = a.filter { keys.contains($0.key) }
            let item: String?
            if let object = value.objectValue {
                try only(object, keys.union(["item"]))
                item = object["item"]?.stringValue
                for (key, field) in object where key != "item" { fields[key] = field }
            } else {
                item = value.stringValue
            }
            guard let item = item?.trimmingCharacters(in: .whitespacesAndNewlines), !item.isEmpty else {
                throw ToolError("Each item must be a final's path or file name, or an object with item set to one.")
            }
            guard fields["photoshoot"] != nil else { throw ToolError("Say the photoshoot for \(item): photoshoot at the top, or in its item.") }
            let shoot = try photoshootByIDOrName(fields)
            let buyer = (try optionalString(fields, "buyer") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !buyer.isEmpty else { throw ToolError("Say the buyer for \(item): buyer at the top, or in its item.") }
            let kind = (try optionalString(fields, "kind") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kind.isEmpty else { throw ToolError("Say the licence kind for \(item) (e.g. Free/CC License).") }
            let date = try optionalString(fields, "date")?.trimmingCharacters(in: .whitespaces) ?? LicenceFile.day(.now)
            guard LicenceFile.day(date).map(LicenceFile.day) == date else { throw ToolError("date must be yyyy-MM-dd (\(item)).") }
            let published = try optionalString(fields, "published_at")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let exclusivity = try optionalString(fields, "exclusivity") ?? ""
            guard ["", Licence.exclusive, Licence.nonExclusive].contains(exclusivity) else { throw ToolError("exclusivity must be \(Licence.exclusive) or \(Licence.nonExclusive) (\(item)).") }
            var ask = LicenceGrant.Ask(shoot: shoot.id, items: [], buyer: buyer, createCategory: try buyerCategory(fields, "create_buyer_if_missing"),
                                       kind: LicenceWords.types.first { $0.caseInsensitiveCompare(kind) == .orderedSame } ?? kind,
                                       date: date, publishedAt: published?.isEmpty == false ? published : nil, allowUnlinked: allowUnlinked,
                                       amendEnded: try boolean(fields, "amend_ended") ?? false, exclusivity: exclusivity,
                                       territory: (try optionalString(fields, "territory") ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            let key = [Self.id(of: shoot), buyer.lowercased(), ask.createCategory?.rawValue ?? "", ask.kind.lowercased(), date, ask.publishedAt ?? "", "\(ask.amendEnded)",
                       ask.exclusivity, ask.territory]
                .joined(separator: "\u{1F}")
            if let at = index[key] {
                asks[at].items.append(item)
            } else {
                ask.items = [item]
                index[key] = asks.count
                asks.append(ask)
            }
        }
        let batch = try await library.licenceBatchPlan(asks)
        guard batch.writes else { return .ok(batch.result(written: false)) }
        return try self.ask(library.licenceGrantQuestion(batch), .grantLicences(batch))
    }

    private func unlinkedAllowed(_ a: [String: JSON]) throws -> Bool {
        switch a["allow_unlinked"] {
        case nil, .null?: return false
        case let .bool(on)?: return on
        default: throw ToolError("allow_unlinked must be true or false.")
        }
    }

    func buyerCategory(_ a: [String: JSON], _ key: String) throws -> CustomerCategory? {
        guard let raw = try optionalString(a, key) else { return nil }
        guard let category = CustomerCategory(rawValue: raw), CustomerCategory.withoutFolder.contains(category) else {
            throw ToolError("\(key) must be one of \(CustomerCategory.withoutFolder.map(\.rawValue).joined(separator: ", ")).")
        }
        return category
    }

    /// A photoshoot by its id, else by its exact name (any case) when exactly one has it.
    func photoshootByIDOrName(_ a: [String: JSON]) throws -> Photoshoot {
        guard let text = try optionalString(a, "photoshoot")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw ToolError("Say which photoshoot, by its id from list_photoshoots or its name.")
        }
        let shoots = library.allPhotoshoots.filter { !$0.isDemo }
        if let shoot = shoots.first(where: { Self.id(of: $0) == text }) { return shoot }
        let named = shoots.filter { $0.record.name.caseInsensitiveCompare(text) == .orderedSame }
        guard named.count == 1, let shoot = named.first else {
            throw ToolError(named.isEmpty ? "No photoshoot \"\(text)\" (examples can't be used). list_photoshoots gives the ids."
                                          : "More than one photoshoot is called \"\(text)\"; give its id from list_photoshoots.")
        }
        return shoot
    }
}

/// MCP-LICENCE: what grant_licence was asked, and what it comes to. Worked out again on Do It, and written only when
/// that comes to the same.
struct LicenceGrant: Equatable, Sendable {
    struct Ask: Equatable, Sendable {
        var shoot: Photoshoot.ID
        var items: [String]
        var buyer: String
        var createCategory: CustomerCategory?
        var kind: String
        var date: String
        var publishedAt: String?
        /// LNK5: finals with no original are licensed by themselves (Unlinked) instead of refused.
        var allowUnlinked = false
        /// LIC-RENEW: change the licence that has ended instead of recording a new one.
        var amendEnded = false
        /// Empty: not said.
        var exclusivity = ""
        var territory = ""
    }

    enum Step: String, Sendable { case created, updated, unchanged }

    /// LNK5: a photo's linked files as the result names them.
    struct Linked: Equatable, Sendable {
        /// `linked`, `unlinked` or `ambiguous`.
        var state: String
        var files: [String]
    }

    struct Item: Equatable, Sendable {
        /// As asked.
        var final: String
        var original: String?
        var hash: String?
        var photo: LicencePhoto?
        /// LNK3: the file it is granted on, its sha256 filled in on Do It.
        var grantedOn: GrantedOn?
        /// LNK5: the files that share the licence, and whether they are linked to an original.
        var group: Linked?
        var step: Step?
        /// The licence an update changes, as it is now.
        var existing: Licence?
        /// LIC-RENEW: the ended licence a new one follows, left as it is.
        var renews: Licence?
        /// EX1: the original's channel records, from the finals picks.json keeps them under.
        var channels: [ChannelRecord] = []
        var refused: String?
    }

    var ask: Ask
    /// Nil: the buyer is added on Do It.
    var buyerID: String?
    var buyerName: String
    var buyerCategory: CustomerCategory
    var items: [Item]
    /// The ensure_buyer fix: `client` when the name is a client's, so the licence names the client.
    var buyerKind = LicenceCustomer.buyer

    var writes: Bool { items.contains { $0.step == .created || $0.step == .updated } }

    /// The ask's fields as they go into a licence: a new one, or the one it updates.
    func licence(for item: Item, buyer id: String) -> Licence {
        let place = ask.publishedAt.map { Licence.Published(channel: buyerName, url: $0, date: ask.date) }
        guard var out = item.existing else {
            return Licence(customer: LicenceCustomer(kind: buyerKind, id: id), type: ask.kind, startDate: ask.date, territory: ask.territory,
                           exclusivity: ask.exclusivity, published: place.map { [$0] } ?? [], grantedOn: item.grantedOn).carrying(from: item.renews)
        }
        if out.exclusivity.isEmpty { out.exclusivity = ask.exclusivity }
        if out.territory.isEmpty { out.territory = ask.territory }
        // An ended licence with no start date is never said to start after it ended.
        if out.startDate.isEmpty, !ask.amendEnded || ask.date <= out.endDate { out.startDate = ask.date }
        // LNK3: a licence granted before LNK3 gains the file it is granted on, once.
        if out.grantedOn == nil { out.grantedOn = item.grantedOn }
        if let place, !out.published.contains(where: { $0.url == place.url }) { out.published.append(place) }
        return out
    }

    /// LIC-RENEW: what a renewal takes from the ended licence, as the question says it; nil when nothing.
    func carried(_ item: Item) -> String? {
        guard let ended = item.renews else { return nil }
        let terms = [ask.exclusivity.isEmpty ? ended.exclusivity : "", ask.territory.isEmpty ? ended.territory : ""].filter { !$0.isEmpty }
        return terms.isEmpty ? nil : terms.joined(separator: ", ")
    }

    /// Why the ask can't be made of a licence already there: it says other terms, which only LightTable's window changes.
    func conflict(with licence: Licence) -> String? {
        for (name, asked, has) in [("exclusivity", ask.exclusivity, licence.exclusivity), ("territory", ask.territory, licence.territory)]
        where !asked.isEmpty && !has.isEmpty && asked.caseInsensitiveCompare(has) != .orderedSame {
            return "Its \(ask.kind) licence to \(buyerName) already has the \(name) \u{201C}\(has)\u{201D}; change that in LightTable."
        }
        return nil
    }

    static let footer = "Only the licence record changes. Nothing is deleted."

    /// ASK-UX-a: a photo as the question names it: its original's name without the extension, else the file asked for.
    static func label(_ item: Item) -> String {
        guard let original = item.original else { return "\(item.final) (\(LicenceLinkWords.unlinked), keyed by the final itself)" }
        return ((original as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Under Details: the file asked for, its original and the original's hash prefix.
    static func detail(_ item: Item) -> String {
        guard let original = item.original else { return "\(item.final): \(LicenceLinkWords.unlinked)" }
        return "\(item.final) from \((original as NSString).lastPathComponent) \(String((item.hash ?? "").prefix(8)))"
    }

    /// LNK5: `grantedOn` as Artemis reads it.
    static func json(_ granted: GrantedOn) -> JSON {
        var out: [String: JSON] = ["photoshoot": .string(granted.photoshoot), "side": .string(granted.side), "path": .string(granted.path)]
        if let round = granted.round { out["round"] = .string(round) }
        if let size = granted.size { out["size"] = .number(Double(size)) }
        if let sha = granted.sha256 { out["sha256"] = .string(sha) }
        return .object(out)
    }

    func result(written: Bool) -> JSON {
        ["written": .bool(written),
         "buyer": ["id": buyerID.map(JSON.string) ?? .null, "name": .string(buyerName), "category": .string(buyerCategory.rawValue), "kind": .string(buyerKind)],
         "items": .array(items.map { item in
             var out: [String: JSON] = ["final": .string(item.final)]
             if let original = item.original, let hash = item.hash {
                 out["original"] = ["name": .string(original), "hash_prefix": .string(String(hash.prefix(8)))]
             }
             if let granted = item.grantedOn { out["granted_on"] = LicenceGrant.json(granted) }
             if let group = item.group { out["group"] = ["state": .string(group.state), "files": .array(group.files.map(JSON.string))] }
             if let step = item.step { out["action"] = .string(step.rawValue) }
             if item.step == .created, let ended = item.renews { out["renews"] = ["licence_id": .string(ended.id), "end_date": .string(ended.endDate)] }
             if let refused = item.refused { out["refused"] = .string(refused) }
             return .object(out)
         })]
    }
}

/// ASK-UX-c: one grant_licence call: a LicenceGrant per photoshoot, buyer, kind, date and link, done with one Do It.
struct LicenceBatch: Equatable, Sendable {
    var groups: [LicenceGrant]

    var writes: Bool { groups.contains(where: \.writes) }

    /// One group answers as grant_licence always has; several answer as {written, groups}.
    func result(written: Bool) -> JSON {
        guard groups.count != 1 else { return groups[0].result(written: written) }
        return ["written": .bool(written), "groups": .array(groups.map { $0.result(written: written) })]
    }
}

/// MCP-LICENCE: a final back to its original, as the photo panel and the delivery log find it (LNK1: through the
/// shared LicenceLink resolver; the item lookup and the refusals are this tool's).
enum FinalOriginal {
    typealias Shoot = LicenceLink.Shoot

    enum Found: Equatable, Sendable {
        /// `key` and `hash` are the group's anchor (the RAW of a RAW+JPEG pair); `final` is the file asked for (LNK5:
        /// an original too). `files`: the group's files as named in results.
        case original(final: URL, key: String, hash: String, group: LicenceLink.Group, files: [String])
        /// LNK5: a final with no original, or more than one: keyed by the final itself, only with allow_unlinked.
        case unlinked(final: URL, group: LicenceLink.Group)
        case refused(String)
    }

    /// Off the main thread: each item (an absolute path, or a file name with or without its extension) as the final it
    /// names and the original it was made from, or why not. LNK5: a name no final has is looked for among the originals
    /// (a RAW and its camera JPEG are one); an unlinked final is refused unless `allowUnlinked`. Nothing is hashed or written.
    /// LNK6: `linked`, licences.json's finals linked to an original by hand (path to the original's hash), are linked.
    static func resolve(_ items: [String], in shoot: Shoot, allowUnlinked: Bool = false, linked: [String: String] = [:]) -> [Found] {
        guard shoot.workingCopy != nil else { return items.map { _ in .refused("The photoshoot has no RAW Workbench folder, so its originals can't be found.") } }
        guard let index = OriginalsIndex.readChecked(in: shoot.folder) else { return items.map { _ in .refused(OriginalsIndex.notReady("finals can't be matched to originals")) } }
        let resolver = LicenceLink.Resolver(shoot, index: index)
        return items.map { item in
            let file: URL
            if item.hasPrefix("/") {
                file = URL(fileURLWithPath: item)
                guard FileManager.default.fileExists(atPath: file.path) else { return .refused("No file at that path.") }
            } else {
                let finals = named(item, among: resolver.finals)
                if let first = finals.first {
                    guard finals.count == 1 else {
                        return .refused("More than one file has that name (\(finals.map { relative($0, shoot) }.joined(separator: ", "))); give its path.")
                    }
                    file = first
                } else {
                    // LNK5: finals first, so a name both have means the final, as before.
                    let originals = named(item, among: resolver.originals)
                    let anchors = Set(originals.map { Library.pathKey(resolver.anchor(of: $0)) })
                    guard let first = originals.first else { return .refused("No final of that name in the photoshoot's folder or its Finals folders, and no original.") }
                    guard anchors.count == 1 else {
                        return .refused("More than one original has that name (\(originals.map { resolver.key(of: $0) }.sorted().joined(separator: ", "))); give its path.")
                    }
                    file = resolver.anchor(of: first)
                }
            }
            var group = resolver.group(file)
            if !group.isLinked, let hash = linked[group.photo.path], let bench = resolver.workingCopy,
               let entry = index.values.first(where: { $0.sha256 == hash }) {
                // LNK6: linked by hand to that original: its group, with this final in it.
                let original = resolver.group(bench.appending(path: entry.path))
                group = original
                group.photo = LicencePhoto(hash: hash, path: Library.pathKey(file), alsoKeys: [LicencePhoto.provisionalPrefix + Library.pathKey(file)] + original.photo.alsoKeys)
                group.members.append(file)
            }
            guard group.isLinked, let key = group.originalKey else {
                return allowUnlinked && !resolver.isOriginal(file) ? .unlinked(final: file, group: group) : .refused(group.reason ?? LicenceLinkWords.noOriginal)
            }
            guard let hash = group.photo.hash else {
                return .refused("Its original \(key) has no content hash yet (not in originals.json), so it can't be licensed.")
            }
            return .original(final: file, key: key, hash: hash, group: group, files: LicenceLink.names(group, in: resolver))
        }
    }

    /// The photo files in the photoshoot's folder and its Finals folders, each with one level of subfolders (Stock), once
    /// each, the RAW Workbench's left out. Hidden-flagged files are listed; dot-named ones are not (Originals.list).
    static func listedFinals(folder: URL, finalsFolders: [URL], workingCopy: URL?) -> [URL] {
        var listed = Set<String>()
        let bench = workingCopy.map { Library.pathKey($0) + "/" }
        return ([folder] + finalsFolders).flatMap { Originals.list($0.path).files }
            .filter { file in !(bench.map { Library.pathKey(file).hasPrefix($0) } ?? false) && listed.insert(Library.pathKey(file)).inserted }
    }

    /// The files named `item`, in any case, with or without its extension.
    static func named(_ item: String, among finals: [URL]) -> [URL] {
        let bare = (item as NSString).pathExtension.isEmpty
        return finals.filter { file in
            file.lastPathComponent.caseInsensitiveCompare(item) == .orderedSame
                || (bare && file.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(item) == .orderedSame)
        }
    }

    private static func relative(_ file: URL, _ shoot: Shoot) -> String {
        let path = Library.pathKey(file), top = Library.pathKey(shoot.folder) + "/"
        return path.hasPrefix(top) ? String(path.dropFirst(top.count)) : path
    }
}

extension Library {
    /// A buyer in licences.json by its id, else its name in any case.
    nonisolated static func buyer(named text: String, in contents: LicenceFile.Contents) -> LicenceFile.Buyer? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return contents.buyer(text) ?? contents.buyers.first { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(text) == .orderedSame }
    }

    /// The ensure_buyer fix (2026-12-09): an existing customer by name (any case) or id: a client (a folder with
    /// client.json, a buyer it was made from folded into it) before a buyer, so a name a client has never gets a buyer.
    struct NamedCustomer: Equatable {
        var customer: LicenceCustomer
        var name: String
        var category: CustomerCategory
    }

    func customer(named text: String, in contents: LicenceFile.Contents) -> NamedCustomer? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = CustomerEntry.all(clients: allClients, buyers: contents.buyers)
        func named(_ entry: CustomerEntry) -> Bool {
            entry.customer.id == text || entry.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(text) == .orderedSame
        }
        let found = entries.first { $0.customer.kind == LicenceCustomer.client && named($0) } ?? entries.first(where: named)
        return found.map { NamedCustomer(customer: $0.customer, name: $0.name, category: $0.category) }
    }

    nonisolated static func writableRefusal(_ contents: LicenceFile.Contents) -> String? {
        guard !contents.writable || contents.problem != nil else { return nil }
        return (contents.problem ?? LicenceWords.unreadable) + " Nothing was changed."
    }

    /// What grant_licence comes to now: the buyer, and each item resolved and checked as the photo panel would save it.
    /// Throws why none of it can be done. `checking` (check_licence): each final is answered, a second one of the same
    /// photo too, which a grant leaves out.
    func licenceGrantPlan(_ ask: LicenceGrant.Ask, checking: Bool = false) async throws -> LicenceGrant {
        if personas.paused { throw ToolError(SettingsLocation.paused) }
        guard let shoot = photoshoot(ask.shoot), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more, so nothing was changed.") }
        // The channel records come from memory, which is empty until picks.json is read: read it now, so an exclusive licence
        // is never allowed only because this photoshoot's screen was not opened yet.
        guard currentPicks(of: shoot) != nil else { throw ToolError(picksReadProblem(of: shoot) ?? Self.unreadablePicksNotice) }
        let settings = personas.folder
        let input = FinalOriginal.Shoot(folder: shoot.folder, workingCopy: originalsFolder(of: shoot), finalsFolders: FinalsVersions.folders(of: shoot.record))
        let records = channels(of: shoot)
        let channelNames = Array(records.keys)
        let finalsFolder = shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let channelPaths = channelNames.map { finalsFolder?.appending(path: $0).path ?? "" }
        let items = ask.items
        let id = shoot.record.id
        let allowUnlinked = ask.allowUnlinked
        let (contents, found, channelFound, granted) = await Task.detached(priority: .userInitiated) {
            let contents = LicenceFile.read(in: settings)
            let found = FinalOriginal.resolve(items, in: input, allowUnlinked: allowUnlinked, linked: contents.linkedKeys)
            // LNK3: the file each licence is granted on, as it is now; a final is hashed only on Do It.
            let granted = found.map { found -> GrantedOn? in
                switch found {
                case let .original(file, _, _, _, _), let .unlinked(file, _): GrantedOn.of(file, photoshoot: id, in: input, hash: false)
                case .refused: nil
                }
            }
            return (contents, found, FinalOriginal.resolve(channelPaths, in: input, allowUnlinked: true, linked: contents.linkedKeys), granted)
        }.value
        if let refusal = Self.writableRefusal(contents) { throw ToolError(refusal) }
        // The ensure_buyer fix: an existing client or buyer of that name (any case), never a second one.
        let existing = customer(named: ask.buyer, in: contents)
        guard existing != nil || ask.createCategory != nil else {
            throw ToolError("No buyer \"\(ask.buyer)\". ensure_buyer adds one, or say create_buyer_if_missing with its category. Nothing was changed.")
        }
        var plan = LicenceGrant(ask: ask, buyerID: existing?.customer.id, buyerName: existing?.name ?? ask.buyer,
                                buyerCategory: existing?.category ?? ask.createCategory ?? .buyer, items: [])
        plan.buyerKind = existing?.customer.kind ?? LicenceCustomer.buyer
        let customer = LicenceCustomer(kind: plan.buyerKind, id: plan.buyerID ?? "")
        // EX1: each photo's channel records, from the finals picks.json keeps them under (LNK2: the group's).
        var channelsByKey: [String: [ChannelRecord]] = [:]
        for (name, found) in zip(channelNames, channelFound) {
            switch found {
            case let .original(_, _, _, group, _), let .unlinked(_, group): channelsByKey[group.photo.key, default: []] += records[name] ?? []
            case .refused: break
            }
        }
        let aliases = CustomerEntry.aliases(clients: allClients)
        var taken: [String: String] = [:]
        for ((asked, found), grantedOn) in zip(zip(ask.items, found), granted) {
            var item: LicenceGrant.Item
            switch found {
            case let .refused(reason):
                plan.items.append(.init(final: asked, refused: reason))
                continue
            case let .original(_, key, hash, group, files):
                item = LicenceGrant.Item(final: asked, original: key, hash: hash, photo: group.photo, grantedOn: grantedOn,
                                         group: .init(state: group.state.rawValue, files: files))
            case let .unlinked(file, group):
                item = LicenceGrant.Item(final: asked, photo: group.photo, grantedOn: grantedOn,
                                         group: .init(state: group.state.rawValue, files: [grantedOn?.path ?? Library.pathKey(file)]))
            }
            guard let photo = item.photo else { continue }
            if !checking, let first = taken[photo.key] {
                item.refused = "The same photo as \(first), earlier in this batch."
                plan.items.append(item)
                continue
            }
            taken[photo.key] = asked
            let held = contents.licences(for: photo)
            item.channels = channelsByKey[photo.key] ?? []
            let standing = plan.buyerID == nil ? Licence.Standing(ended: [])
                : Licence.standing(in: held, customer: customer, type: ask.kind, today: Exclusivity.today(), aliases: aliases)
            if ask.amendEnded, standing.ended.isEmpty {
                item.refused = "It has no ended \(ask.kind) licence to \(plan.buyerName) to change."
                plan.items.append(item)
                continue
            }
            // An old grant run again belongs to the licence that has ended: never a renewal, nor a change to the one running now.
            if !ask.amendEnded, let old = standing.covering(ask.date) {
                item.existing = old
                if old.startDate <= ask.date, ask.publishedAt.map({ url in old.published.contains { $0.url == url } }) ?? true, plan.conflict(with: old) == nil {
                    item.step = .unchanged
                } else {
                    item.refused = "Its \(ask.kind) licence to \(plan.buyerName) ended \(ArtemisAsk.day(old.endDate)), after the date given (\(ArtemisAsk.day(ask.date))). Give a later date to record a new licence, or amend_ended to change the ended one."
                }
                plan.items.append(item)
                continue
            }
            item.existing = ask.amendEnded ? standing.ended.last : standing.current
            item.renews = item.existing == nil ? standing.ended.last : nil
            if !checking, let existing = item.existing, let reason = plan.conflict(with: existing) {
                item.refused = reason
                plan.items.append(item)
                continue
            }
            let licence = plan.licence(for: item, buyer: customer.id)
            item.step = item.existing == nil ? .created : (licence == item.existing ? .unchanged : .updated)
            if item.step != .unchanged, let reason = Exclusivity.blocker(for: .licence(licence), in: grantContext(plan, held: held, channels: item.channels, contents: contents, buyer: customer)) {
                (item.step, item.refused) = (nil, reason)
            }
            plan.items.append(item)
        }
        return plan
    }

    /// EX1, as the photo panel builds it: the photo's licences and channel records, with every customer's name and category.
    func grantContext(_ plan: LicenceGrant, held: [Licence], channels: [ChannelRecord], contents: LicenceFile.Contents, buyer: LicenceCustomer) -> Exclusivity.Photo {
        let clients = allClients
        let entries = CustomerEntry.all(clients: clients, buyers: contents.buyers)
        func of(_ category: CustomerCategory) -> Set<LicenceCustomer> { Set(entries.filter { $0.category == category }.map(\.customer)) }
        var names = Dictionary(held.map { ($0.customer, LicenceWords.customerName($0.customer, clients: clients, buyers: contents.buyers)) }, uniquingKeysWith: { a, _ in a })
        names[buyer] = plan.buyerName
        var licensed = Exclusivity.Licensed(licences: held, names: names, agencies: of(.exclusiveAgency), freeSites: of(.freeSite), aliases: CustomerEntry.aliases(clients: clients))
        licensed.rfExcludesFreeSites = Set(entries.filter(\.rfExcludesFreeSites).map(\.customer))
        if plan.buyerID == nil { licensed.include(newBuyer: LicenceFile.Buyer(id: buyer.id, name: plan.buyerName, category: plan.buyerCategory), as: buyer) }
        return Exclusivity.Photo(channels: channels, licensed: licensed, list: SalesChannel.list())
    }

    /// ASK-UX-c: what a batch comes to now: each group (one photoshoot, buyer, kind, date and link) planned as one
    /// grant was, then the same photo asked twice for the same buyer and kind, across groups, left out the second time.
    func licenceBatchPlan(_ asks: [LicenceGrant.Ask]) async throws -> LicenceBatch {
        var groups: [LicenceGrant] = []
        for ask in asks { groups.append(try await licenceGrantPlan(ask)) }
        var taken: [String: String] = [:]
        for g in groups.indices {
            for i in groups[g].items.indices where groups[g].items[i].step != nil {
                guard let key = groups[g].items[i].photo?.key else { continue }
                let slot = [key, groups[g].buyerName.lowercased(), groups[g].ask.kind.lowercased()].joined(separator: "\u{1F}")
                if let first = taken[slot] {
                    (groups[g].items[i].step, groups[g].items[i].refused) = (nil, "The same photo, buyer and licence as \(first), earlier in this batch.")
                } else {
                    taken[slot] = groups[g].items[i].final
                }
            }
        }
        return LicenceBatch(groups: groups)
    }

    /// ASK-UX-a, -c: the question: what every photo shares once (buyer, licence, date, link, photoshoot), then one
    /// photo per line, by buyer when there are several, with only what differs on its line; which original each came
    /// from and its hash only under Details.
    func licenceGrantQuestion(_ batch: LicenceBatch) -> ArtemisAsk {
        struct Entry {
            var group: LicenceGrant
            var item: LicenceGrant.Item
            var updates: Bool { item.step == .updated }
        }
        enum Key: CaseIterable { case buyer, licence, date, published, photoshoot }
        let shootNames = Dictionary(batch.groups.map { ($0.ask.shoot, photoshoot($0.ask.shoot)?.record.name ?? "?") }, uniquingKeysWith: { a, _ in a })
        func value(_ key: Key, _ g: LicenceGrant) -> String {
            switch key {
            case .buyer: "\(g.buyerName) (\(g.buyerCategory.label.lowercased())\(g.buyerID == nil ? ", added first" : ""))"
            case .licence: [g.ask.kind, g.ask.exclusivity, g.ask.territory].filter { !$0.isEmpty }.joined(separator: ", ")
            case .date: ArtemisAsk.day(g.ask.date)
            case .published: g.ask.publishedAt.map(ArtemisAsk.link) ?? "no link yet"
            case .photoshoot: shootNames[g.ask.shoot] ?? "?"
            }
        }
        func label(_ key: Key) -> String {
            switch key {
            case .buyer: "Buyer"
            case .licence: "Licence"
            case .date: "Date"
            case .published: "Published"
            case .photoshoot: "Photoshoot"
            }
        }
        func shared(_ entries: [Entry]) -> Set<Key> {
            Set(Key.allCases.filter { key in Set(entries.map { value(key, $0.group) }).count == 1 })
        }
        let all = batch.groups.flatMap { g in g.items.map { Entry(group: g, item: $0) } }
        let writing = all.filter { $0.item.step == .created || $0.item.step == .updated }
        let top = shared(writing)
        func line(_ e: Entry, known: Set<Key>) -> String {
            var out = LicenceGrant.label(e.item)
            if !known.contains(.photoshoot) { out += " (\(value(.photoshoot, e.group)))" }
            for key in [Key.licence, .date, .published] where !known.contains(key) { out += " · " + value(key, e.group) }
            if let ended = e.item.renews { out += " (new; the licence that ended \(ArtemisAsk.day(ended.endDate)) is kept\(e.group.carried(e.item).map { ", carrying over: " + $0 } ?? ""))" }
            if e.group.ask.amendEnded, let ended = e.item.existing { out += " (ended \(ArtemisAsk.day(ended.endDate)))" }
            return out
        }
        let buyers = writing.reduce(into: [String]()) { if !$0.contains($1.group.buyerName) { $0.append($1.group.buyerName) } }
        var question = ArtemisAsk(title: writing.count == 1 ? "Record a \(buyers.first ?? "") licence?"
                                      : buyers.count == 1 ? "Record \(writing.count) \(buyers[0]) licences?"
                                      : "Record \(writing.count) licences for \(buyers.count) buyers?",
                                  facts: Key.allCases.filter(top.contains).compactMap { key in writing.first.map { .init(label(key), value(key, $0.group)) } },
                                  footer: LicenceGrant.footer)
        if all.count == 1, let only = writing.first, only.item.step == .created {
            question.facts.insert(.init("Photo", LicenceGrant.label(only.item)), at: 0)
            if let ended = only.item.renews { question.facts.append(.init("Before", "ended \(ArtemisAsk.day(ended.endDate)), kept as it is")) }
            if let carried = only.group.carried(only.item) { question.facts.append(.init("Carried over", carried)) }
        } else if buyers.count == 1 {
            let created = writing.filter { !$0.updates }, updated = writing.filter(\.updates)
            if !created.isEmpty { question.sections.append(.init("New (\(created.count))", created.map { line($0, known: top) })) }
            if !updated.isEmpty { question.sections.append(.init("Updated (\(updated.count))", updated.map { line($0, known: top) })) }
        } else {
            for buyer in buyers {
                let mine = writing.filter { $0.group.buyerName == buyer }
                let known = shared(mine)
                let facts = [Key.licence, .date, .published, .photoshoot].filter { known.contains($0) && !top.contains($0) }
                    .map { ArtemisAsk.Fact(label($0), value($0, mine[0].group)) }
                question.sections.append(.init("\(value(.buyer, mine[0].group)): \(ArtemisAsk.count(mine.count, "licence"))", facts: facts,
                                               mine.map { line($0, known: known) + ($0.updates ? " (updates its licence)" : "") }))
            }
        }
        let unchanged = all.filter { $0.item.step == .unchanged }
        if !unchanged.isEmpty { question.sections.append(.init("Already recorded (\(unchanged.count))", unchanged.map(\.item.final))) }
        let refused = all.filter { $0.item.refused != nil }
        if !refused.isEmpty { question.sections.append(.init("Left out (\(refused.count))", refused.map { "\($0.item.final): \($0.item.refused ?? "")" })) }
        let links = writing.compactMap(\.group.ask.publishedAt).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        question.details = writing.map { LicenceGrant.detail($0.item) } + links
        return question
    }

    /// Do It on ensure_buyer: adds the buyer unless one of that name is there now.
    func artemisEnsureBuyer(name: String, category: CustomerCategory, now: Date = .now) async -> String? {
        if personas.paused { return SettingsLocation.paused }
        let settings = personas.folder
        let contents = await Task.detached(priority: .userInitiated) { LicenceFile.read(in: settings) }.value
        if let refusal = Self.writableRefusal(contents) { return refusal }
        if customer(named: name, in: contents) != nil { return nil }
        return await changeLicences(.saveBuyer(LicenceFile.Buyer(name: name, created: now, category: category)), now: now)
    }

    /// Do It on grant_licence: worked out again, refused when any of it is not what was asked; then, group by group, the
    /// buyer (when new, once for the batch) and each licence, one coordinated write each, exclusivity checked again inside
    /// it. Nil when all were written.
    func artemisGrant(_ asked: LicenceBatch, now: Date = .now) async -> String? {
        let fresh: LicenceBatch
        do { fresh = try await licenceBatchPlan(asked.groups.map(\.ask)) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        func outline(_ plan: LicenceGrant) -> [String] {
            plan.items.map { "\($0.final)|\($0.photo?.key ?? "")|\($0.step?.rawValue ?? "")|\($0.existing?.id ?? "")|\($0.renews?.id ?? "")|\(plan.carried($0) ?? "")|\($0.refused ?? "")" } + [plan.buyerKind + ":" + (plan.buyerID ?? "new")]
        }
        guard fresh.groups.map(outline) == asked.groups.map(outline) else {
            return "The licences, buyers or finals have changed since the assistant asked, so nothing was changed. Ask the assistant again."
        }
        var made: [String: String] = [:]
        var problems: [String] = []
        for group in fresh.groups where group.writes {
            var buyerID = group.buyerID ?? made[group.buyerName.lowercased()] ?? ""
            if buyerID.isEmpty {
                let buyer = LicenceFile.Buyer(name: group.buyerName, created: now, category: group.buyerCategory)
                if let problem = await changeLicences(.saveBuyer(buyer), now: now) { problems.append(problem); continue }
                buyerID = buyer.id
                made[group.buyerName.lowercased()] = buyerID
            }
            let customer = LicenceCustomer(kind: group.buyerKind, id: buyerID)
            var written = group
            written.buyerID = buyerID
            for item in group.items where item.step == .created || item.step == .updated {
                guard let photo = item.photo else { continue }
                let contents = licences
                let context = grantContext(written, held: contents.licences(for: photo), channels: item.channels, contents: contents, buyer: customer)
                var licence = written.licence(for: item, buyer: buyerID)
                if var granted = licence.grantedOn, granted.isFinal, granted.sha256 == nil, item.existing?.grantedOn == nil {
                    // LNK3: the final is hashed once, here, off the main thread.
                    let file = URL(fileURLWithPath: photo.path)
                    granted.sha256 = await Task.detached(priority: .userInitiated) { GrantedOn.sha256(of: file) }.value
                    licence.grantedOn = granted
                }
                if let problem = await changeLicences(.save(licence, photo: photo), exclusivity: context, now: now) {
                    problems.append("\(item.final): \(problem)")
                }
            }
        }
        return problems.isEmpty ? nil : "Some licences were not recorded. " + problems.joined(separator: " ")
    }
}
