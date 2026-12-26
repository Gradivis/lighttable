//
//  ArtemisStorageActions.swift
//  LightTable
//
//  Combined pass, phase D2: the changes Artemis may ask for to where things are kept
//  and what is registered. Every one answers needs_confirmation and changes nothing: the request waits in the window
//  (ArtemisRequest, one at a time) until the user chooses Do It or Don't there, and Do It runs the window's own code with
//  every check it makes. A folder must be an absolute path to a folder that is there. Nothing here moves, copies,
//  renames or deletes a file; removing a destination or forgetting a registration only stops it being listed.
//

import Foundation

extension ArtemisTools {
    static let storageActionTools = ["set_storage_place", "set_persona_folder", "set_clients_folder", "add_backup_destination",
                                     "remove_backup_destination", "register_photoshoot", "forget_photoshoot", "forget_gallery", "repoint"]

    var storageActions: [Tool] {
        let folder: JSON = ["type": "string", "description": "An absolute path to a folder that is there now."]
        func schema(_ properties: [String: JSON]) -> JSON {
            ["type": "object", "properties": .object(properties), "required": .array(properties.keys.sorted().map(JSON.string)), "additionalProperties": false]
        }
        func ask(_ name: String, _ description: String, _ properties: [String: JSON],
                 _ make: @escaping @MainActor (ArtemisTools, [String: JSON]) async throws -> (ask: ArtemisAsk, action: ArtemisRequest.Action)) -> Tool {
            Tool(name: name, description: description + " Needs confirmation: nothing changes until the user chooses Do It in LightTable. " + ArtemisRequest.untouched,
                 inputSchema: schema(properties), mayNeedConfirmation: true) { [self] a in
                try only(a, Set(properties.keys))
                var (question, action) = try await make(self, a)
                if question.footer.isEmpty { question.footer = "Only the setting changes. " + ArtemisRequest.untouched }
                return try self.ask(question, action)
            }
        }
        func choice<T: RawRepresentable & CaseIterable>(_ type: T.Type, _ text: String) -> JSON where T.RawValue == String {
            ["type": "string", "enum": .array(T.allCases.map { .string($0.rawValue) }), "description": .string(text)]
        }
        return [
            ask("set_storage_place", "Set the RAW Workbench location or the Photography Vault's folder, as Settings › Photoshoots does (a Vault on another drive than the recorded one is refused; its backup destination follows it).",
                ["place": choice(ArtemisRequest.Place.self, "Which place."), "folder": folder]) { t, a in
                let place = try t.pick(ArtemisRequest.Place.self, a, "place")
                let url = try t.folder(a)
                switch place {
                case .rawWorkbench:
                    if let refusal = RawWorkbench.refusal(url) { throw ToolError(refusal + " Nothing was asked.") }
                case .photographyVault:
                    let guarding = PhotographyVault.guarding(t.library.volumeProbe)
                    if guarding.state(of: url.path, recorded: nil) == .wrongVolume, let refusal = guarding.refusal(url.path, recorded: nil) {
                        throw ToolError(refusal + " Nothing was asked.")
                    }
                }
                let what = place == .rawWorkbench ? "the \(RawWorkbench.name) location" : "the \(PhotographyVault.name)"
                // Review fix: the side effect is said: the Vault's backup destination follows it, switched on.
                let also = place == .photographyVault ? " Backing up originals to the \(PhotographyVault.name) is switched on with it." : ""
                var facts: [ArtemisAsk.Fact] = [.init("Folder", PhotoshootPlan.shown(url))]
                if !also.isEmpty { facts.append(.init("Also", also.trimmingCharacters(in: .whitespaces))) }
                return (ArtemisAsk(title: "Change \(what)?", facts: facts), .storagePlace(place, url))
            },
            ask("set_persona_folder", "Set one of a persona's folders (Clients, Templates, Finals or RAW Workbench), as Settings › Personas does.",
                ["persona": ["type": "string", "description": "A persona id from list_personas."],
                 "kind": choice(ArtemisRequest.PersonaFolder.self, "Which folder."), "folder": folder]) { t, a in
                guard let id = try t.optionalString(a, "persona"), let persona = t.library.visiblePersonas.first(where: { $0.id == id }), !persona.isExample else {
                    throw ToolError("No persona with that id (examples can't be changed). list_personas gives the ids.")
                }
                let kind = try t.pick(ArtemisRequest.PersonaFolder.self, a, "kind")
                let url = try t.folder(a)
                if kind == .rawWorkbench, let refusal = RawWorkbench.refusal(url) { throw ToolError(refusal + " Nothing was asked.") }
                let label = kind == .rawWorkbench ? RawWorkbench.name : kind.rawValue.capitalized
                return (ArtemisAsk(title: "Change \(persona.name)'s \(label) folder?",
                                   facts: [.init("Persona", persona.name), .init("Folder", PhotoshootPlan.shown(url))]), .personaFolder(persona: persona.id, kind, url))
            },
            ask("set_clients_folder", "Set the Clients folder client photoshoots go in, for Finals or for the RAW Workbench, as Settings › Photoshoots does.",
                ["place": choice(ArtemisRequest.ClientsPlace.self, "Which Clients folder."), "folder": folder]) { t, a in
                let place = try t.pick(ArtemisRequest.ClientsPlace.self, a, "place")
                let url = try t.folder(a)
                let what = place == .finals ? "Finals" : RawWorkbench.name
                return (ArtemisAsk(title: "Change the \(what) Clients folder?", facts: [.init("Folder", PhotoshootPlan.shown(url))]), .clientsFolder(place, url))
            },
            ask("add_backup_destination", "Add a backup destination, as Add Backup Destination does. It starts with backing up switched off; the user switches it on in Settings.",
                ["destination_name": ["type": "string", "description": "The name it is shown by; \"\" for the folder's own name."], "folder": folder]) { t, a in
                let url = try t.folder(a)
                let typed = (try t.optionalString(a, "destination_name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = typed.isEmpty ? url.lastPathComponent : PhotoBomb.plain(typed)
                guard name.count <= 80, !name.contains(where: \.isNewline) else { throw ToolError("The name must be one line of at most 80 characters.") }
                guard !t.library.places.backups.contains(where: { $0.root.map { Library.pathKey(URL(fileURLWithPath: $0.path)) == Library.pathKey(url) } ?? false }) else {
                    throw ToolError("That folder is a backup destination already. Nothing was asked.")
                }
                return (ArtemisAsk(title: "Add the backup destination \u{201C}\(name)\u{201D}?",
                                   facts: [.init("Name", name), .init("Folder", PhotoshootPlan.shown(url)), .init("Backing up", "switched off")]),
                        .addBackupDestination(name: name, url))
            },
            ask("remove_backup_destination", "Stop listing a backup destination, as Remove Destination does: nothing on it is touched. The Photography Vault is set in its own row and can't be removed this way.",
                ["destination": ["type": "string", "description": "A destination id from get_storage_places."]]) { t, a in
                guard let id = try t.optionalString(a, "destination"), let d = t.library.places.backups.first(where: { $0.id == id }) else {
                    throw ToolError("No backup destination with that id. get_storage_places gives the ids.")
                }
                guard d.id != PhotographyVault.destinationID else { throw ToolError("The Photography Vault is set in its own row in Settings › Photoshoots; it is not removed this way. Nothing was asked.") }
                return (ArtemisAsk(title: "Stop listing the backup destination \u{201C}\(d.name)\u{201D}?", facts: [.init("Destination", d.name)],
                                   footer: "Only the listing changes. Nothing on it is touched. " + ArtemisRequest.untouched), .removeBackupDestination(id: d.id))
            },
            ask("register_photoshoot", "List a photoshoot folder that is not listed now (one with a photoshoot.json: forgotten here, or made on another Mac), as Add an Existing Photoshoot does; it is listed as it is and nothing is written.",
                ["folder": folder]) { t, a in
                let url = try t.folder(a)
                guard let plan = t.library.registrationPlan(url), plan.relists else {
                    throw ToolError((t.library.registrationPlan(url)?.problem ?? Library.notAPhotoshoot) + " Nothing was asked.")
                }
                return (ArtemisAsk(title: "List this photoshoot again?", facts: [.init("Folder", PhotoshootPlan.shown(url))],
                                   footer: "It is listed as it is. " + ArtemisRequest.untouched), .registerPhotoshoot(url))
            },
            ask("forget_photoshoot", "Stop listing a photoshoot, as Remove This Photoshoot does. Its photos are not touched; its records stay on this Mac, and their copies in its iCloud folder are taken away until it is listed again with register_photoshoot or Add an Existing Photoshoot.",
                ["path": ["type": "string", "description": "The photoshoot's path, as list_registrations gives it."]]) { t, a in
                let r = try t.registration(a, .photoshoot)
                if t.library.photoshootBusy(r.folder) { throw ToolError(RegistrationWords.busy(r.name)) }
                return (ArtemisAsk(title: "Stop listing the photoshoot \u{201C}\(r.name)\u{201D}?", facts: [.init("Photoshoot", r.name)],
                                   footer: "Only the listing changes; its photos are not touched. " + ArtemisRequest.untouched), .forget(r))
            },
            ask("forget_gallery", "Stop listing a gallery, as Remove Gallery does. Nothing on disk is touched.",
                ["path": ["type": "string", "description": "The gallery's path, as list_registrations gives it."]]) { t, a in
                let r = try t.registration(a, .gallery)
                return (ArtemisAsk(title: "Stop listing the gallery \u{201C}\(r.name)\u{201D}?", facts: [.init("Gallery", r.name)],
                                   footer: "Only the listing changes; its photos are not touched. " + ArtemisRequest.untouched), .forget(r))
            },
            ask("repoint", "Point a photoshoot's or gallery's listing at the folder it is in now (moved or renamed), as Re-point does: the folder must hold the same photoshoot.json or gallery.json id. Only the listing changes.",
                ["kind": ["type": "string", "enum": ["photoshoot", "gallery"]], "path": ["type": "string", "description": "The path list_registrations gives."], "folder": folder]) { t, a in
                guard let kind = Registration.Kind(rawValue: try t.optionalString(a, "kind") ?? "") else { throw ToolError("kind must be photoshoot or gallery.") }
                let r = try t.registration(a, kind)
                let url = try t.folder(a)
                let check = await t.library.repointCheck(r, to: url)
                guard check.canApply else { throw ToolError((check.problem ?? RegistrationWords.notListed) + " Nothing was asked.") }
                // Review fix: a gallery's saved PINs and links (in the Keychain) move with its listing; said in the question.
                let also = kind == .gallery ? " The gallery's PINs and links saved in the Keychain move with it." : ""
                var facts: [ArtemisAsk.Fact] = [.init(kind == .gallery ? "Gallery" : "Photoshoot", r.name), .init("New folder", PhotoshootPlan.shown(url))]
                if !also.isEmpty { facts.append(.init("Also", also.trimmingCharacters(in: .whitespaces))) }
                return (ArtemisAsk(title: "Point the \(kind.rawValue) \u{201C}\(r.name)\u{201D} at its new folder?", facts: facts,
                                   footer: "Only the listing changes. " + ArtemisRequest.untouched), .repoint(r, to: url))
            },
        ]
    }

    // MARK: Arguments

    /// Review fix: control or format characters (a bidi override could make a path read as another) in a path are refused.
    nonisolated static func hasHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) }
    }

    func only(_ a: [String: JSON], _ allowed: Set<String>) throws {
        let extra = Set(a.keys).subtracting(allowed)
        guard extra.isEmpty else { throw ToolError("This tool takes only \(allowed.sorted().joined(separator: ", ")); not \(extra.sorted().joined(separator: ", ")).") }
    }

    func pick<T: RawRepresentable & CaseIterable>(_ type: T.Type, _ a: [String: JSON], _ key: String) throws -> T where T.RawValue == String {
        guard let raw = try optionalString(a, key), let value = T(rawValue: raw) else {
            throw ToolError("\(key) must be one of \(T.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return value
    }

    /// An absolute path to a folder that is there now, used as given (as the window's folder picker gives one): no "."
    /// or ".." parts, so the path said in the question is the folder that is set.
    func folder(_ a: [String: JSON], _ key: String = "folder") throws -> URL {
        let url = try absolutePath(a, key)
        guard PhotoshootPlan.isFolder(url) else { throw ToolError("There is no folder at \(PhotoshootPlan.shown(url)) now. Nothing was asked.") }
        return url
    }

    /// MCP slice 1: the same rules for a folder that need not be there yet (create_photoshoot's originals_folder).
    func absolutePath(_ a: [String: JSON], _ key: String) throws -> URL {
        guard let path = try optionalString(a, key), path.hasPrefix("/"), !path.contains(where: \.isNewline), !Self.hasHiddenCharacters(path),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw ToolError("\(key) must be an absolute path, with no . or .. in it and no control or formatting characters.")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    fileprivate func registration(_ a: [String: JSON], _ kind: Registration.Kind) throws -> Registration {
        guard let path = try optionalString(a, "path"), !Self.hasHiddenCharacters(path),
              let r = library.registrations.first(where: { $0.kind == kind && $0.path == path }) else {
            throw ToolError("No \(kind.rawValue) is listed at that path. list_registrations gives the paths.")
        }
        return r
    }
}
