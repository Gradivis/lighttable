//
//  ArtemisCollageClientTools.swift
//  LightTable
//
//  TOOLS2, group 4: make_collage makes and saves a collage of finals from one or more photoshoots as
//  the Collages page's Save does (`CollageFiles.save`: a new JPEG and its recipe in each photoshoot's Collages folder,
//  never over a file there); list_clients reads the clients the personas have; create_client makes a client's folder and
//  client.json as Customers' New Client does (`Library.createClient`). The two writes always ask. Contact details are never
//  answered, only whether there are any.
//

import CollageKit
import Foundation

/// A collage make_collage was asked for, and how its question names each cell's final.
struct CollageOrder: Equatable {
    var document: CollageDocument
    var names: [String]
}

/// A client create_client was asked for; its id is made on Do It.
struct NewClientOrder: Equatable {
    var name: String
    var persona: String
    var category: CustomerCategory
    var email: String
}

extension ArtemisTools {
    static let collageClientToolNames = ["make_collage", "list_clients", "create_client"]
    static let collagePercent = 0.0...10.0

    var collageClientTools: [Tool] {
        let always = " Always needs confirmation: nothing is written until the user chooses Do It in LightTable."
        return [
            Tool(name: "make_collage",
                 description: "Make a collage of finals and save it as a new JPEG (with its recipe) in the Collages folder of every photoshoot it uses, as the Collages page's Save does; it never replaces a file and changes no final. finals fill the cells in order, left to right then down, each centred and filling its cell: exactly as many as the layout has cells. layout left out: the portrait layout with that many cells. canvas is the shape (the layout's own when left out), long_edge its size in pixels, border and gutter percentages of the width, background black, white or #RRGGBB." + always,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": ["type": "string", "description": "The photoshoot (id or exact name) for finals given as plain names."],
                    "finals": ["type": "array", "minItems": 2, "maxItems": 12,
                               "items": ["oneOf": [["type": "string"],
                                                   ["type": "object", "properties": ["photoshoot": ["type": "string"], "final": ["type": "string"]],
                                                    "required": ["photoshoot", "final"], "additionalProperties": false]]],
                               "description": "JPEG finals by file name, or {photoshoot, final} for one of another photoshoot."],
                    "layout": ["type": "string", "enum": .array(CollageLayout.all.map { .string($0.id) })],
                    "canvas": ["type": "string", "enum": .array(CollageEditing.aspects.map { .string($0.name) })],
                    "long_edge": ["type": "integer", "minimum": 1000, "maximum": 6000, "description": .string("\(CollageCanvas.defaultLongEdge) when left out.")],
                    "border": ["type": "number", "minimum": 0, "maximum": .number(Self.collagePercent.upperBound), "description": "1 when left out."],
                    "gutter": ["type": "number", "minimum": 0, "maximum": .number(Self.collagePercent.upperBound), "description": "1 when left out."],
                    "background": ["type": "string", "description": "black (when left out), white or #RRGGBB."]],
                    "required": ["finals"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try makeCollage(a) },
            Tool(name: "list_clients",
                 description: "The clients of a persona, or of every persona: id, name, persona, category, has_folder (false for one only named in a gallery), has_email, galleries and photoshoots (how many name them). Also downloading: client folders whose record is still coming from iCloud. Buyers without a folder are in list_buyers. Never a contact detail. Read only.",
                 inputSchema: ["type": "object", "properties": ["persona": ["type": "string", "description": "A persona id from list_personas, or \"unassigned\"; every persona when left out."]],
                               "additionalProperties": false]) { [self] a in .ok(try listClients(a)) },
            Tool(name: "create_client",
                 description: "Make a client: a folder in the persona's Clients folder with its client.json, as New Client on the Customers page does. A client of that name (any case) in that persona is answered as it is (created false) and never edited. Refused when a buyer in licences.json has the name (Make Folder on the Customers page turns a buyer into a client, keeping its licences) or the persona has no Clients folder. Contacts nobody." + always,
                 inputSchema: ["type": "object", "properties": [
                    "name": ["type": "string"], "persona": ["type": "string", "description": "A persona id from list_personas."],
                    "category": ["type": "string", "enum": .array(CustomerCategory.allCases.map { .string($0.rawValue) }), "description": "client when left out."],
                    "email": ["type": "string", "description": "Kept in the client's record only."]],
                    "required": ["name", "persona"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try createClient(a) },
        ]
    }

    // MARK: make_collage

    private func makeCollage(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["photoshoot", "finals", "layout", "canvas", "long_edge", "border", "gutter", "background"])
        guard let values = a["finals"]?.arrayValue, !values.isEmpty else { throw ToolError("finals must list the finals to use.") }
        let layout: CollageLayout
        if let id = try optionalString(a, "layout") {
            guard let named = CollageLayout.named(id) else { throw ToolError("layout must be one of \(CollageLayout.all.map(\.id).joined(separator: ", ")).") }
            layout = named
        } else {
            guard let fitting = CollageLayout.all.first(where: { $0.cells.count == values.count }) else {
                throw ToolError("No layout has \(values.count) cells; they have \(Set(CollageLayout.all.map(\.cells.count)).sorted().map(String.init).joined(separator: ", ")).")
            }
            layout = fitting
        }
        guard layout.cells.count == values.count else { throw ToolError("\(layout.id) has \(layout.cells.count) cells and \(values.count) finals were given; give one for each cell.") }
        var order = CollageOrder(document: CollageDocument(layout: layout), names: [])
        if let name = try optionalString(a, "canvas") {
            guard let aspect = CollageEditing.aspects.first(where: { $0.name == name })?.aspect else {
                throw ToolError("canvas must be one of \(CollageEditing.aspects.map(\.name).joined(separator: ", ")).")
            }
            order.document.recipe.canvas.aspect = aspect
        }
        if let edge = try optionalInt(a, "long_edge", in: 1000...6000) { order.document.recipe.canvas.longEdge = edge }
        if let border = try percent(a, "border") { order.document.recipe.borderPercent = border }
        if let gutter = try percent(a, "gutter") { order.document.recipe.gutterPercent = gutter }
        if let colour = try optionalString(a, "background") { order.document.recipe.background = try Self.colour(colour) }

        var listed: [Photoshoot.ID: [FinalMetaFinal]] = [:]
        for (index, value) in values.enumerated() {
            var place = a.filter { $0.key == "photoshoot" }
            var name = value.stringValue
            if let object = value.objectValue {
                try only(object, ["photoshoot", "final"])
                place = object
                name = try optionalString(object, "final")
            }
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { throw ToolError("Each final is a file name, or {photoshoot, final}.") }
            let shoot = try photoshootByIDOrName(place)
            let finals = listed[shoot.id] ?? FinalMeta.finals(of: shoot.record, shoot: shoot.folder)
            listed[shoot.id] = finals
            let stems = finals.filter { $0.url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
            guard let final = Self.finalNamed(name, in: finals) ?? (stems.count == 1 ? stems[0] : nil) else {
                throw ToolError(stems.isEmpty ? "No final \u{201C}\(name)\u{201D} in \(shoot.record.name)." : "\u{201C}\(name)\u{201D} names more than one final of \(shoot.record.name); give its extension.")
            }
            guard CollageFiles.isFinal(final.url) else { throw ToolError("\(final.name) is not a JPEG; a collage takes JPEG finals only.") }
            order.document.place(CollageSource(photoshoot: shoot.record.id, final: final.name), at: index)
            order.names.append("\(shoot.record.name): \(final.name)")
        }
        let plan = CollageFiles.plan(order.document, shoots: library.allPhotoshoots, at: .now)
        guard !plan.targets.isEmpty else { throw ToolError("It can't be saved: " + plan.skipped.joined(separator: " ")) }
        if let unread = library.artemisUnreadableSource(order) { throw ToolError(unread) }
        return try ask(Self.collageQuestion(order, layout: layout, plan: plan), .makeCollage(order))
    }

    private func percent(_ a: [String: JSON], _ key: String) throws -> Double? {
        switch a[key] {
        case nil, .null?: return nil
        case let .number(value)? where Self.collagePercent.contains(value): return value
        default: throw ToolError("\(key) must be a number from 0 to \(Int(Self.collagePercent.upperBound)), a percentage of the width.")
        }
    }

    nonisolated static func colour(_ text: String) throws -> CollageColor {
        switch text.lowercased() {
        case "black": return .black
        case "white": return .white
        default:
            let digits = text.dropFirst()
            guard text.hasPrefix("#"), digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = Int(digits, radix: 16) else {
                throw ToolError("background must be black, white or #RRGGBB.")
            }
            return CollageColor(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
        }
    }

    private static func collageQuestion(_ order: CollageOrder, layout: CollageLayout, plan: CollagePlan) -> ArtemisAsk {
        let recipe = order.document.recipe, size = recipe.canvas.pixelSize
        let colour = [recipe.background.red, recipe.background.green, recipe.background.blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        let edges = "\(Library.plain(recipe.borderPercent))% and \(Library.plain(recipe.gutterPercent))%"
        let folders = "the Collages folder of " + plan.targets.map(\.name).joined(separator: ", ")
        var sections = [ArtemisAsk.Section("Finals, cell by cell", order.names)]
        if !plan.skipped.isEmpty { sections.append(.init("Not saved in", plan.skipped)) }
        return ArtemisAsk(title: "Make a collage of \(ArtemisAsk.count(order.names.count, "final"))?",
                          facts: [.init("Layout", CollageEditing.name(of: layout)), .init("Canvas", "\(size.width) by \(size.height) pixels"),
                                  .init("Border and gutter", edges), .init("Background", "#" + colour),
                                  .init("Saved in", folders)],
                          sections: sections, footer: "A new JPEG and its recipe; no file is replaced and no final is changed.")
    }

    // MARK: Clients

    private func listClients(_ a: [String: JSON]) throws -> JSON {
        try only(a, ["persona"])
        let scopes = try optionalString(a, "persona").map { [try scope($0)] } ?? library.visiblePersonas.map { PersonaScope.persona($0.id) } + [.unassigned]
        let rows = scopes.flatMap { scope -> [JSON] in
            let persona: JSON = if case let .persona(id) = scope { .string(id) } else { "unassigned" }
            let galleries = library.galleries(in: scope), shoots = library.allPhotoshoots.filter { library.scope(of: $0) == scope }
            return library.clients(in: scope).map { client in
                ["id": .string(client.id), "name": .string(client.name), "persona": persona, "category": .string(client.category.rawValue),
                 "has_folder": .bool(client.folder != nil), "has_email": .bool(!client.email.isEmpty),
                 "galleries": .number(Double(galleries.count { $0.client?.id == client.id })),
                 "photoshoots": .number(Double(shoots.count { $0.record.client == client.id }))]
            }
        }
        return ["clients": .array(rows), "downloading": .array(library.downloadingClients.map { .string($0.lastPathComponent) })]
    }

    private func createClient(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["name", "persona", "category", "email"])
        let name = (try optionalString(a, "name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200, !Self.hasHiddenCharacters(name) else { throw ToolError("Give the client's name: 1 to 200 characters on one line.") }
        guard let persona = library.visiblePersonas.first(where: { a["persona"]?.stringValue == $0.id }), !persona.isExample else {
            throw ToolError("Say whose client it is: a persona id from list_personas (not an example).")
        }
        let email = (try optionalString(a, "email") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.count <= 254, !Self.hasHiddenCharacters(email), email.isEmpty || email.contains("@") else { throw ToolError("email must be an address.") }
        guard let category = CustomerCategory(rawValue: try optionalString(a, "category") ?? CustomerCategory.client.rawValue) else {
            throw ToolError("category must be one of \(CustomerCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let order = NewClientOrder(name: name, persona: persona.id, category: category, email: email)
        if let there = library.artemisClient(named: name, persona: persona.id) {
            return .ok(["created": false, "id": .string(there.id), "name": .string(there.name), "category": .string(there.category.rawValue), "has_folder": .bool(there.folder != nil)])
        }
        if let refusal = library.artemisNewClientRefusal(order) { throw ToolError(refusal) }
        return try ask(ArtemisAsk(title: "Make a client folder for \u{201C}\(name)\u{201D}?",
                                  facts: [.init("Client", name), .init("Persona", persona.name), .init("Category", category.label)]
                                      + (email.isEmpty ? [] : [.init("Email", email)]),
                                  footer: "A new folder with its client.json in the persona's Clients folder. Nobody is contacted; nothing there is changed."),
                       .createClient(order))
    }
}

extension Library {
    /// Why one of the collage's finals can't be drawn now (gone, or still in iCloud), or nil: a cell is never saved empty.
    func artemisUnreadableSource(_ order: CollageOrder) -> String? {
        for case let source? in order.document.sources {
            guard let url = CollageFiles.url(of: source, in: allPhotoshoots), FileManager.default.fileExists(atPath: url.path) else {
                return "\(source.final) is not in its Finals folder now, so no collage was made."
            }
            if JSONFile.isEvicted(url) { return "\(source.final) is still in iCloud; open its folder in Finder to download it, then ask again. No collage was made." }
        }
        return nil
    }

    /// Do It on make_collage: rendered and saved off the main thread as the Collages page saves it. A final that is there but
    /// can't be decoded stops it, so no cell is saved empty.
    func artemisMakeCollage(_ order: CollageOrder, request: String) async -> String? {
        if let unread = artemisUnreadableSource(order) { return unread }
        let (document, shoots) = (order.document, allPhotoshoots)
        let (result, undecoded) = await Task.detached(priority: .userInitiated) { () -> (CollageSaveResult, String?) in
            for case let source? in document.sources {
                if CollageFiles.url(of: source, in: shoots).flatMap({ CollageFiles.decode($0, longEdge: 16) }) == nil { return (CollageSaveResult(written: [], problems: []), source.final) }
            }
            return (CollageFiles.save(document, shoots: shoots), nil)
        }.value
        if let undecoded { return "\(undecoded) can't be read as a picture, so no collage was made." }
        guard !result.written.isEmpty else { return result.lines.joined(separator: " ") }
        artemisExportNotes[request] = result.lines.joined(separator: " ")
        return nil
    }

    /// A client of the persona by its name, in any case.
    func artemisClient(named name: String, persona: String) -> Client? {
        clients(in: .persona(persona)).first { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame }
    }

    func artemisNewClientRefusal(_ order: NewClientOrder) -> String? {
        if personas.paused { return SettingsLocation.paused }
        if let refusal = personas.refusal(for: order.persona) { return refusal.localizedDescription }
        if licences.buyers.contains(where: { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(order.name) == .orderedSame }) {
            return "\(order.name) is a buyer in licences.json. Give it a folder with Make Folder on the Customers page, which keeps its licences. Nothing was made."
        }
        guard let folder = clientsFolder(for: .persona(order.persona)), PhotoshootPlan.isFolder(folder) else {
            return "That persona has no Clients folder that can be reached; set one in Settings \u{203A} Personas first. Nothing was made."
        }
        return nil
    }

    /// Do It on create_client: checked again, then New Client's own call. Leaves the new id for get_request's note.
    func artemisCreateClient(_ order: NewClientOrder, request: String) -> String? {
        if artemisClient(named: order.name, persona: order.persona) != nil { return "\(order.name) is a client already, so nothing was made." }
        if let refusal = artemisNewClientRefusal(order) { return refusal }
        guard let folder = clientsFolder(for: .persona(order.persona)) else { return "That persona is not there any more, so nothing was made." }
        var record = Client(id: newClientID(for: order.name), name: order.name, email: order.email)
        record.category = order.category
        do {
            let made = try createClient(record, persona: order.persona, in: folder)
            artemisExportNotes[request] = "Client \(made.name) (id \(made.id))"
            return nil
        } catch { return error.localizedDescription }
    }
}
