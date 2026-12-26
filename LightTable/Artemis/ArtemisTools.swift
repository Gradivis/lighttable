//
//  ArtemisTools.swift
//  LightTable
//
//  What Artemis can do in LightTable through the bridge : read personas, galleries, photos and
//  where the window is, and make the same small, reversible edits the window makes (ratings, flags, tags, order,
//  cover, originals link, name and client, selection, moving along NavigationMap's edges). Each handler calls the
//  model method the window calls and saves through the gallery's own save, so the change shows in the window and in
//  gallery.json at once. The gallery edits run only inside the user's 10-minute edit grant for that gallery
//  (ArtemisRequest.allowGalleryEdits); without one they ask for it and change nothing.
//
//  Slice 3 (ArtemisPublishAndSend.swift): publish_dev, a DEV publish behind its own switch, and send_to_photobomb,
//  which only asks and waits for the user's click.
//
//  Combined pass (ArtemisStorageTools.swift, ArtemisStorageActions.swift): reads of the storage places, and changes to
//  them and to registrations that only ever ask (needs_confirmation) and run on the user's Do It in the window.
//
//  Never here, by design: publishing LIVE, deleting anything, anything that reads or sets PINs, visitor links or
//  Keychain values, and the Artemis switches or any other safety setting. Results name a gallery by an id made from its folder and its display name, and photos by their names
//  within the folder, never by a full path on this Mac.
//

import CryptoKit
import Foundation

/// What the bridge's tools may do. In this version always off in the app (`init(preferences:)`); the tests hold them in `Values`.
struct ArtemisSwitches {
    static let enabledKey = "artemisEnabled"
    static let devPublishKey = "artemisDevPublish"

    private let value: (String) -> Any?
    /// A Settings › Modules switch, by its key in the `ui` map; nil while never set.
    private let module: (String) -> Bool?

    /// Combined pass A: the app's switches, in preferences.json, the same for a Debug and a Release build.
    init(preferences: PreferencesStore) {
        // The bridge is dormant: whatever an existing settings file says, nothing is on. The keys stay in the file as they are.
        value = { _ in false }
        module = { (preferences.object(forKey: UISettings.preferencesKey) as? [String: Any])?[$0] as? Bool }
    }

    /// Switches held in `values`, for the tests, which must never write a preferences file.
    init(values: Values) {
        value = { values.set[$0] }
        module = { values.set[$0] }
    }

    final class Values {
        var set: [String: Bool] = [:]
    }

    var enabled: Bool { value(Self.enabledKey) as? Bool ?? true }
    /// Whether publish_dev may publish; read again before the engine is asked and before anything is uploaded.
    var devPublish: Bool { value(Self.devPublishKey) as? Bool ?? true }
    /// MCP slice 1: whether create_photoshoot and ingest run without asking. Unlike the two above, off until he turns it on.
    var ingest: Bool { value(Self.ingestKey) as? Bool ?? false }
    static let ingestKey = "artemisIngest"
    /// MCP-EDIT: whether set_edit_settings and export_photos run without asking (never an export over finals). Off
    /// until he turns it on.
    var editExport: Bool { value(Self.editExportKey) as? Bool ?? false }
    static let editExportKey = "artemisEditExport"
    /// LOCAL-WB: whether checkout_photoshoot runs without asking (sync_back always asks). Off until he turns it on.
    var localWorkbench: Bool { value(Self.localWorkbenchKey) as? Bool ?? false }
    static let localWorkbenchKey = "artemisLocalWorkbench"
    /// ASK-UX-f: Settings › Modules › PhotoBomb, read live; off, send_to_photobomb refuses without asking.
    var photoBomb: Bool { module(ModuleSwitch.photoBomb.key) ?? ModuleSwitch.photoBomb.defaultOn }
}

@MainActor
final class ArtemisTools {
    let library: Library
    let navigator: Navigator
    let switches: ArtemisSwitches
    /// True while a sheet or alert is over the main window, where nothing moves until it closes (GoCommands).
    let underSheet: @MainActor () -> Bool
    /// Finds PhotoBomb; send_to_photobomb never opens it (the user's Send in the window does).
    let photoBomb: PhotoBombOpener
    /// Where a persona's DEV publish goes: its web server's DEV target.
    let devTarget: @MainActor (WebServer) -> Result<PublishTarget, PublishFailure>
    /// Runs one DEV publish: the Publish sheet's own PublishJob.run, asking `stopReason` before the engine and the upload.
    let publisher: DevPublisher
    /// How long publish_dev waits for the publish to finish before answering that it is still running.
    let publishWait: Duration
    /// The bridge's audit log, which the bridge hands over when it starts: publish_dev adds a line when its publish
    /// finishes, long after the call's own line.
    var audit: AuditLog?
    /// MEM1: get_engine_memory's stage reading (nil: the develop engine could not start). A test gives its own.
    var engineMemory: @MainActor () async -> EngineMemoryReading? = { await EmbeddedRenderEngine.shared?.memoryReading() }
    /// TOOLS2: the window set_presentation changes, and how it was before the first change (for its restore).
    var presentation: PresentationHost = AppPresentation()
    var presentationBefore: PresentationSnapshot?
    /// A restore waits for Do It on Public Mode; `presentationBefore` is kept until it is off, so Don't loses nothing.
    var restoreWaits = false
    /// TOOLS2: where get_culling_hints finds the feature prints Culling Hints keeps; a test gives its own folder.
    var cullCache = AppSettings.defaultFolder
    static let readTools = ["list_personas", "list_galleries", "get_gallery", "list_photos", "get_requirements",
                            "get_publish_status", "get_navigation_state", "get_settings_summary",
                            "list_photoshoots", "list_picks", "list_originals", "list_flags", "list_registrations", "list_finals_matching",
                            // Combined pass D1 (ArtemisStorageTools.swift).
                            "get_storage_places", "get_persona_folders", "get_backup_status",
                            // MCP-COUNTS (ArtemisCountsTool.swift).
                            "get_library_counts",
                            // MEM1, MCP-MEMORY (ArtemisMemoryTool.swift).
                            "get_engine_memory",
                            // MCP-PREVIEWS (ArtemisPreviewsTool.swift).
                            "get_previews",
                            // ASK-UX-d (ArtemisIngestTools.swift).
                            "get_request"]
    static let actionTools = ["set_rating", "set_flag", "set_tags", "reorder", "set_cover", "set_originals_url",
                              "set_gallery_field", "select_photos", "navigate"]
    static let sliceThreeTools = ["publish_dev", "send_to_photobomb"]
    /// The most photos one request may name.
    static let maxPhotos = 1000

    init(library: Library, navigator: Navigator, switches: ArtemisSwitches, underSheet: @escaping @MainActor () -> Bool = { false },
         photoBomb: PhotoBombOpener = WorkspaceOpener(),
         devTarget: @escaping @MainActor (WebServer) -> Result<PublishTarget, PublishFailure> = { $0.target(.dev) },
         publisher: @escaping DevPublisher = ArtemisTools.realPublisher, publishWait: Duration = .seconds(90)) {
        self.library = library
        self.navigator = navigator
        self.switches = switches
        self.underSheet = underSheet
        self.photoBomb = photoBomb
        self.devTarget = devTarget
        self.publisher = publisher
        self.publishWait = publishWait
    }

    /// Every tool, registered without `allowSensitiveName`, so a name reading like publish-live, approve, post or
    /// delete could never be added here by accident. Each tool holds this object strongly: the registry is all the
    /// server keeps.
    func makeRegistry() throws -> ToolRegistry {
        let registry = ToolRegistry()
        for tool in tools + sliceThree + storageTools + storageActions + ingestTools + backupTools + countTools + licenceTools + memoryTools + previewTools + requestTools + editExportTools + localWorkbenchTools + presetImportTools + finalMetaTools { try registry.register(tool) }
        // LT-PHOTOSHOOT-RENAME: its own line, so the long sum above is not made longer for the type checker.
        for tool in renameTools { try registry.register(tool) }
        // TOOLS2, a line per group.
        for tool in viewTools { try registry.register(tool) }
        for tool in marksTools { try registry.register(tool) }
        for tool in checkTools { try registry.register(tool) }
        for tool in collageClientTools { try registry.register(tool) }
        return registry
    }

    /// A gallery's id for Artemis: stable across launches, and not a path.
    nonisolated static func id(of gallery: Gallery) -> String {
        let digest = SHA256.hash(data: Data(gallery.folder.standardizedFileURL.path.utf8))
        return "g" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// A photoshoot's id for Artemis, made from its folder as a gallery's is.
    nonisolated static func id(of shoot: Photoshoot) -> String {
        let digest = SHA256.hash(data: Data(shoot.folder.standardizedFileURL.path.utf8))
        return "s" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The catalogue

    private var tools: [Tool] {
        let gallery: JSON = ["type": "string", "description": "The gallery's id, from list_galleries."]
        let photos: JSON = ["type": "array", "items": ["type": "string"], "minItems": 1,
                            "description": "Photos by name within the gallery, as list_photos gives them (\"Ceremony/IMG_0142.jpg\")."]
        func schema(_ properties: [String: JSON], required: [String] = []) -> JSON {
            ["type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string)), "additionalProperties": false]
        }
        func tool(_ name: String, _ description: String, _ inputSchema: JSON? = nil,
                  _ body: @escaping @MainActor (ArtemisTools, [String: JSON]) throws -> JSON) -> Tool {
            Tool(name: name, description: description, inputSchema: inputSchema ?? schema([:])) { arguments in .ok(try body(self, arguments)) }
        }
        /// A gallery edit: runs only inside a live edit grant for its gallery, else asks for one and changes nothing.
        func edit(_ name: String, _ description: String, _ inputSchema: JSON,
                  _ body: @escaping @MainActor (ArtemisTools, [String: JSON]) throws -> JSON) -> Tool {
            Tool(name: name, description: description + " " + Self.grantNote, inputSchema: inputSchema, mayNeedConfirmation: true) { [self] arguments in
                let g = try self.gallery(arguments)
                guard library.artemisMayEdit(g.id) else { return try askToEdit(g) }
                return .ok(try body(self, arguments))
            }
        }
        return [
            tool("list_personas", "List the personas (business identities) with how many galleries each has, and the unassigned count.") { t, _ in t.listPersonas() },
            tool("list_galleries", "List galleries with id, name, persona, tags, client, state and photo count. Filter by persona id, or \"unassigned\".",
                 schema(["persona": ["type": "string", "description": "A persona id from list_personas, or \"unassigned\"."]])) { t, a in try t.listGalleries(a) },
            tool("get_gallery", "One gallery's details: sets, cover, downloads, documents needed, client, web address. No PINs or links.",
                 schema(["gallery": gallery], required: ["gallery"])) { t, a in try t.getGallery(a) },
            tool("list_photos", "A gallery's photos in order, with set, rating and flag. Filter by set, minimum rating or flag; page with offset and limit.",
                 schema(["gallery": gallery, "set": ["type": "string", "description": "A set's key from get_gallery; \"\" for loose photos."],
                         "min_rating": ["type": "integer", "minimum": 0, "maximum": 5],
                         "flag": ["type": "string", "enum": ["any", "pick", "reject", "none"]],
                         "offset": ["type": "integer", "minimum": 0], "limit": ["type": "integer", "minimum": 1, "maximum": 1000]],
                        required: ["gallery"])) { t, a in try t.listPhotos(a) },
            tool("get_requirements", "The documents a gallery needs from its client (release, consent, contract...) and how far each has got.",
                 schema(["gallery": gallery], required: ["gallery"])) { t, a in try t.getRequirements(a) },
            tool("get_publish_status", "Where a gallery is published (state: draft, dev or live; draft only means not published, a normal state: say it is local, never \"draft\", and use state_label), whether its originals link is set, and whether DEV and LIVE are set up for its persona.",
                 schema(["gallery": gallery], required: ["gallery"])) { t, a in try t.getPublishStatus(a) },
            tool("get_navigation_state", "What LightTable's window shows now (screen, persona, gallery and section) and where navigate can go from here.") { t, _ in t.navigationState() },
            tool("list_photoshoots", "List photoshoots with id, name, persona, kind, client, their galleries' ids and whether each is archived (hidden in LightTable, nothing deleted), and aliases (its earlier names, from rename_photoshoot or a rename in LightTable). Filter by persona id, or \"unassigned\".",
                 schema(["persona": ["type": "string", "description": "A persona id from list_personas, or \"unassigned\"."]])) { t, a in try t.listPhotoshoots(a) },
            tool("list_picks", "A photoshoot's picks for a stage, by path. Stage editing (the default) is the originals selected for editing; stage finals is the files in its Finals folder selected as final, the ones galleries can be made from. Also marks: that side's quality stars (0 to 5, image quality only) and content flags (nudity, sexual, explicit; none means no flag set), by path. Read only: picks and marks are made in LightTable.",
                 schema(["photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."],
                         "stage": ["type": "string", "enum": .array(PickStage.allCases.map { .string($0.rawValue) })]],
                        required: ["photoshoot"])) { t, a in try t.listPicks(a) },
            tool("list_originals", "A photoshoot's originals index (originals.json): each original copied and verified into its RAW Workbench folder, by its path there, with size, capture time, camera serial, file number and SHA-256, and any file-numbering warnings. Read only: originals are added in LightTable.",
                 schema(["photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]],
                        required: ["photoshoot"])) { t, a in try t.listOriginals(a) },
            tool("list_flags", "A photoshoot's Rejected originals (in the next Batch delete run), by their path in its RAW Workbench folder, and those Rejected whose file is not there now. Read only: rejecting and the run are only ever done by the user in LightTable.",
                 schema(["photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]],
                        required: ["photoshoot"])) { t, a in try t.listFlags(a) },
            tool("list_finals_matching", "How many of a photoshoot's originals have been exported (have a final directly in its Finals folder, matched by the raw's name, also inside a Lightroom export name) out of how many; the finals that match no original; and the files in its Collages folder (diptychs, composites), which are never matched or counted (null when it has no Collages folder). from_record is true when its originals can't be reached now and the last recorded matching is given instead. Read only: nothing is written.",
                 schema(["photoshoot": ["type": "string", "description": "The photoshoot's id, from list_photoshoots."]],
                        required: ["photoshoot"])) { t, a in try t.listFinalsMatching(a) },
            tool("get_settings_summary", "The assistant's switches, the stores LightTable can't save now (read_only_stores: changes to them are lost when LightTable quits; tell the user), and, per persona, whether a DEV and a LIVE server are set up (host names only).") { t, _ in t.settingsSummary() },
            tool("list_registrations", "Every photoshoot and gallery LightTable lists, with its folder's path, the drive it is on (volume: the drive's name, or This Mac) and state: listed, downloading (from iCloud), offline (its drive isn't connected) or dead_bookmark (it can't be found: moved, renamed, or its bookmark no longer resolves), with a reason for the last two. Read only: forgetting and re-pointing are done by the user in LightTable.") { t, _ in t.listRegistrations() },

            edit("set_rating", "Give photos a star rating from 0 (none) to 5, as the 0 to 5 keys do. Saved to gallery.json.",
                 schema(["gallery": gallery, "photos": photos, "rating": ["type": "integer", "minimum": 0, "maximum": 5]],
                        required: ["gallery", "photos", "rating"])) { t, a in try t.setRating(a) },
            edit("set_flag", "Flag photos as pick or reject, or clear the flag (none). Sets it whatever it was; never toggles.",
                 schema(["gallery": gallery, "photos": photos, "flag": ["type": "string", "enum": ["pick", "reject", "none"]]],
                        required: ["gallery", "photos", "flag"])) { t, a in try t.setFlag(a) },
            edit("set_tags", "Replace a gallery's tags (kinds of photoshoot, such as Wedding or Portrait). Repeats that differ only in case are dropped.",
                 schema(["gallery": gallery, "tags": ["type": "array", "items": ["type": "string"]]], required: ["gallery", "tags"])) { t, a in try t.setTags(a) },
            edit("reorder", "Move photos, keeping their order, to just before another photo of the same set, or to the end of their set. Like dragging in the grid.",
                 schema(["gallery": gallery, "photos": photos,
                         "before": ["type": ["string", "null"], "description": "The photo to put them before; null or absent for the end of the set."]],
                        required: ["gallery", "photos"])) { t, a in try t.reorder(a) },
            edit("set_cover", "Choose the photo shown on the gallery's card, or null for the first photo.",
                 schema(["gallery": gallery, "photo": ["type": ["string", "null"]]], required: ["gallery", "photo"])) { t, a in try t.setCover(a) },
            edit("set_originals_url", "Set the gallery's originals link (an https address on proton.me), or \"\" to remove it. Checked exactly as the Settings field checks it.",
                 schema(["gallery": gallery, "url": ["type": "string"]], required: ["gallery", "url"])) { t, a in try t.setOriginalsURL(a) },
            edit("set_gallery_field", "Change one plain field: \"name\" (the gallery's name) or \"client\" (a client id of the gallery's persona, or null for none).",
                 schema(["gallery": gallery, "field": ["type": "string", "enum": ["name", "client"]], "value": ["type": ["string", "null"]]],
                        required: ["gallery", "field", "value"])) { t, a in try t.setGalleryField(a) },
            tool("select_photos", "Select photos in the grid of the gallery on screen (its Photos section must be showing; use navigate first).",
                 schema(["gallery": gallery, "photos": photos], required: ["gallery", "photos"])) { t, a in try t.selectPhotos(a) },
            tool("navigate", "Move LightTable's window one step, only along its own navigation (docs/NAVIGATION.md). get_navigation_state lists where it can go from here. Returns the new screen.",
                 schema(["to": ["type": "string", "enum": ["back", "forward", "personas", "home", "galleries", "clients", "collages", "vault", "client", "gallery", "previous_gallery", "next_gallery"]],
                         "persona": ["type": "string", "description": "For home from Personas: a persona id, or \"unassigned\"."],
                         "client": ["type": "string", "description": "For client: the client's id."],
                         "gallery": gallery,
                         "section": ["type": "string", "enum": ["photos", "profiles", "settings"], "description": "For gallery; photos when absent."]],
                        required: ["to"])) { t, a in try t.navigate(a) },
        ]
    }

    // MARK: Reading

    /// Alpha 56: paths are given here, as the brief asked, since a registration is its folder.
    private func listRegistrations() -> JSON {
        ["registrations": .array(library.registrations.map { r in
            // Combined pass D1: the drive and, for a folder that can't be found, why.
            let volume = Self.volumeName(r.path)
            let reason: JSON = switch r.state {
            case .offline: .string("its drive (\(volume)) is not connected")
            case .dead: .string("the folder can't be found though its drive is there: moved, renamed, or its bookmark no longer resolves")
            case .listed, .downloading: .null
            }
            return ["kind": .string(r.kind.rawValue), "name": .string(r.name), "path": .string(r.path), "state": .string(r.state.rawValue),
                    "volume": .string(volume), "reason": reason]
        })]
    }

    private func listPersonas() -> JSON {
        var out: [String: JSON] = ["personas": .array(library.visiblePersonas.map { persona in
            ["id": .string(persona.id), "name": .string(persona.name), "business_name": .string(persona.businessName),
             "example": .bool(persona.isExample), "galleries": .number(Double(library.galleries(in: .persona(persona.id)).count))]
        })]
        out["unassigned_galleries"] = .number(Double(library.galleries(in: .unassigned).count))
        return .object(out)
    }

    private func listGalleries(_ a: [String: JSON]) throws -> JSON {
        var list = library.all
        if let persona = try optionalString(a, "persona") {
            list = library.galleries(in: try scope(persona))
        }
        return ["galleries": .array(list.map(summary))]
    }

    private func listPhotoshoots(_ a: [String: JSON]) throws -> JSON {
        var list = library.allPhotoshoots
        if let persona = try optionalString(a, "persona") {
            let chosen = try scope(persona)
            list = list.filter { library.scope(of: $0) == chosen }
        }
        return ["photoshoots": .array(list.map { shoot in
            let summary = library.summary(of: shoot)
            return ["id": .string(Self.id(of: shoot)), "name": .string(summary.name), "persona": .string(shoot.record.persona),
                    "kind": .string(shoot.record.kind.rawValue), "client": shoot.record.client.map(JSON.string) ?? .null,
                    "galleries": .array(library.galleries(of: shoot).map { .string(Self.id(of: $0)) }), "example": .bool(shoot.isDemo),
                    "archived": .bool(library.isArchived(shoot)), "aliases": .array(shoot.record.aliases.map(JSON.string))]
        })]
    }

    /// Names only, never a path; the count of originals is of image files in the one recorded folder, as the screen shows.
    private func photoshoot(_ a: [String: JSON]) throws -> Photoshoot {
        guard let id = try optionalString(a, "photoshoot") else { throw ToolError("Say which photoshoot, by its id from list_photoshoots.") }
        guard let shoot = library.allPhotoshoots.first(where: { Self.id(of: $0) == id }) else {
            throw ToolError("No photoshoot with id \"\(id)\". list_photoshoots gives the ids.")
        }
        return shoot
    }

    /// Alpha 53 review fix 2.3: an unreadable picks.json is said, never answered as "no picks".
    private func readPicks(_ shoot: Photoshoot) throws -> PhotoshootPicks {
        guard let picks = library.currentPicks(of: shoot) else { throw ToolError(Library.unreadablePicksNotice) }
        return picks
    }

    private func listFlags(_ a: [String: JSON]) throws -> JSON {
        let shoot = try photoshoot(a)
        let folder = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let present = Set(Originals.list(shoot.record.photoDumpPath).files.map { Originals.key($0, in: folder) })
        let flags = try readPicks(shoot).flagged.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return ["photoshoot": .string(library.summary(of: shoot).name), "label": .string(PhotoshootPicks.rejectedLabel),
                "files": .array(flags.filter(present.contains).map(JSON.string)),
                "missing": .array(flags.filter { !present.contains($0) }.map(JSON.string))]
    }

    /// Alpha 61: never records the matching (record: false), so the tool writes nothing.
    private func listFinalsMatching(_ a: [String: JSON]) throws -> JSON {
        let shoot = try photoshoot(a)
        let seen = shoot.isDemo ? FinalsWatch.Seen()
            : FinalsWatch.read(finalsPath: shoot.record.finalsPath, photoDumpPath: shoot.record.photoDumpPath,
                               shootFolder: shoot.folder, photoshoot: shoot.record.id, record: false)
        // DK3: a Rejected original is in no count.
        guard let m = try seen.matching?.withoutRejected(Set(readPicks(shoot).flagged.keys)) else { throw ToolError(FinalsMatchWords.unknown) }
        return ["photoshoot": .string(library.summary(of: shoot).name), "from_record": .bool(seen.fromRecord),
                "updated": m.updated.map { .string($0.ISO8601Format()) } ?? .null,
                // Alpha 62: simplified to the screen's numbers, the finals no original matched, and the Collages folder's files.
                "originals_exported": .number(Double(m.photosExported)), "originals": .number(Double(m.photosExported + m.photosWithoutFinal)),
                "finals_not_matched": .array(m.finalsWithoutOriginal.map(JSON.string)),
                "collages": seen.collages.map { .array($0.map(JSON.string)) } ?? .null]
    }

    private func listOriginals(_ a: [String: JSON]) throws -> JSON {
        let shoot = try photoshoot(a)
        guard let index = shoot.isDemo ? [:] : OriginalsIndex.readChecked(in: shoot.folder) else {
            throw ToolError(OriginalsIndex.notReady("its originals can't be listed"))
        }
        let entries = index.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return ["photoshoot": .string(library.summary(of: shoot).name), "count": .number(Double(entries.count)),
                "warnings": .array(OriginalsIndex.numberingWarnings(entries).map(JSON.string)),
                "originals": .array(entries.prefix(Self.maxPhotos).map { e in
                    ["path": .string(e.path), "size": .number(Double(e.size)), "captured": e.captured.map(JSON.string) ?? .null,
                     "camera_serial": e.bodySerial.map(JSON.string) ?? .null, "file_number": e.fileNumber.map { .number(Double($0)) } ?? .null,
                     "sha256": .string(e.sha256), "source": .string(e.source)]
                })]
    }

    private func listPicks(_ a: [String: JSON]) throws -> JSON {
        let shoot = try photoshoot(a)
        let name = try optionalString(a, "stage") ?? PickStage.editing.rawValue
        guard let stage = PickStage(rawValue: name) else { throw ToolError("stage must be one of \(PickStage.allCases.map(\.rawValue).joined(separator: ", ")).") }
        let files = Originals.list(stage.folder(of: shoot.record)).files
        let picks = try readPicks(shoot)
        // Alpha 60: the side's quality stars and content flags, by the same keys.
        let side: PhotoshootSide = stage == .finals ? .finals : .originals
        let (ratings, content) = (picks.ratings[side] ?? [:], picks.content[side] ?? [:])
        var marks: [String: JSON] = [:]
        for key in Set(ratings.keys).union(content.keys) {
            marks[key] = ["stars": .number(Double(ratings[key] ?? 0)), "content": .array((content[key] ?? []).sorted().map(JSON.string))]
        }
        return ["photoshoot": .string(library.summary(of: shoot).name), "stage": .string(stage.rawValue), "label": .string(stage.label),
                "files": .array(picks.names(stage).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(JSON.string)),
                stage == .finals ? "finals" : "originals": .number(Double(files.count)), "marks": .object(marks)]
    }

    private func getGallery(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        var out = summary(g).objectValue ?? [:]
        out["slug"] = .string(g.slug)
        out["site"] = .string(Self.host(g.site))
        out["code"] = .string(g.proofCode)
        out["sets"] = .array(g.sets.map { set in
            ["key": set.key.map(JSON.string) ?? .null, "label": .string(set.label), "photos": .number(Double(g.photos.filter(set.contains).count))]
        })
        out["downloads"] = ["visitors": .string(g.downloads.rawValue), "master_pin": .string(g.masterDownloads.rawValue)]
        out["master_pin_on"] = .bool(g.master.enabled)
        out["open_without_pin"] = .bool(g.master.enabled && g.master.open)
        out["visitor_profiles"] = .number(Double(g.profiles.count))
        out["release_required"] = .bool(g.releaseRequired)
        out["consent"] = .bool(g.consent)
        out["documents_needed"] = .array(g.requiredDocuments.map(JSON.string))
        out["expires"] = g.expires.map { .string(Gallery.day.string(from: $0)) } ?? .null
        return .object(out)
    }

    private func listPhotos(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        var photos = g.photos
        if let set = try optionalString(a, "set") {
            guard set.isEmpty || g.photos.contains(where: { $0.set == set }) else { throw ToolError("This gallery has no set \"\(set)\". get_gallery lists its sets.") }
            photos = photos.filter { $0.set == set }
        }
        let minRating = try optionalInt(a, "min_rating", in: 0...5) ?? 0
        let flag = try optionalString(a, "flag") ?? "any"
        guard ["any", "pick", "reject", "none"].contains(flag) else { throw ToolError("flag must be any, pick, reject or none.") }
        photos = photos.filter { photo in
            let mark = g.mark(photo.id)
            let flagPasses = flag == "any" || (flag == "none" ? mark.flag == nil : mark.flag?.rawValue == flag)
            return mark.rating >= minRating && flagPasses
        }
        let offset = try optionalInt(a, "offset", in: 0...Int.max) ?? 0
        let limit = try optionalInt(a, "limit", in: 1...Self.maxPhotos) ?? 200
        let page = photos.dropFirst(offset).prefix(limit)
        return ["gallery": .string(g.name), "total": .number(Double(photos.count)), "offset": .number(Double(offset)),
                "photos": .array(page.map { photo in
                    let mark = g.mark(photo.id)
                    var row: [String: JSON] = ["photo": .string(photo.id), "set": .string(photo.set), "rating": .number(Double(mark.rating)),
                                               "flag": .string(mark.flag?.rawValue ?? "none"), "cover": .bool(g.cover?.id == photo.id)]
                    // PhotoBomb's status as the window last showed it; never a link or a reason.
                    if let item = g.photoBombStatus[photo.id] {
                        row["photobomb"] = ["state": .string(item.reported),
                                            "channels": .array(item.channels.map { ["name": .string($0.name.artemisName), "state": .string($0.reported)] })]
                    }
                    return .object(row)
                })]
    }

    private func getRequirements(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        return ["gallery": .string(g.name), "client": g.client.map { .string($0.name) } ?? .null,
                "requirements": .array(library.requirements(for: g).map { item in
                    ["requirement": .string(item.requirement), "label": .string(item.label), "status": .string(item.status.label.lowercased())]
                })]
    }

    private func getPublishStatus(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let server = library.personas.persona(library.shownPersona(of: g))?.server
        return ["gallery": .string(g.name), "state": .string(g.state.rawValue), "state_label": .string(g.state.label),
                "originals_link_set": .bool(OriginalsLink.isValid(g.originalsURL)),
                "dev_configured": .bool(server.map(Self.devConfigured) ?? false),
                "live_configured": .bool(server.map(Self.liveConfigured) ?? false),
                "publish_record_readable": .bool(g.masterRevProblem == nil),
                "artemis_publish": g.artemisPublish.map { publishSummary($0, gallery: g) } ?? .null]
    }

    private func settingsSummary() -> JSON {
        ["artemis_enabled": .bool(switches.enabled), "dev_publish_enabled": .bool(switches.devPublish), "ingest_enabled": .bool(switches.ingest),
         "edit_export_enabled": .bool(switches.editExport),
         "show_example_galleries": .bool(library.showDemo),
         // Combined pass A: stores whose changes are only in memory now and will be lost at quit.
         "read_only_stores": .array(library.readOnlyStores.map(JSON.string)),
         "personas": .array(library.visiblePersonas.map { persona in
             let server = persona.server
             return ["id": .string(persona.id), "name": .string(persona.name),
                     "dev_configured": .bool(Self.devConfigured(server)), "dev_address": .string(Self.host(server.devAddress)),
                     "live_configured": .bool(Self.liveConfigured(server)), "site_address": .string(Self.host(server.siteAddress)),
                     "clients_folder_set": .bool(persona.clientsFolder != nil)]
         })]
    }

    // MARK: Safe actions

    static let grantNote = "Needs the user's edit grant for the gallery: without one, nothing changes and the user is asked once to let the assistant edit that gallery for 10 minutes (needs_confirmation); after the user's Do It, call again."

    /// Asks for the gallery's edit grant, as the other confirmed tools ask: one request at a time, none under a sheet.
    private func askToEdit(_ g: Gallery) throws -> ToolResult {
        let persona = library.shownPersona(of: g).map { library.personas.persona($0)?.name ?? $0 }
        // The bridge's own message says only that the user confirms in LightTable; what to do next goes in the summary.
        return try ask(ArtemisRequest.galleryEditsQuestion(g.name, persona: persona), .allowGalleryEdits(g.id), then: ArtemisRequest.galleryEditsThen)
    }

    private func setRating(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let ids = try photoIDs(a, in: g)
        guard let rating = try optionalInt(a, "rating", in: 0...5) else { throw ToolError("rating must be a whole number from 0 to 5.") }
        let before = ids.map { g.mark($0).rating }
        g.setRating(rating, for: ids)
        let changed = zip(ids, before).filter { $0.1 != rating }.map { id, old -> JSON in
            ["photo": .string(id), "from": .number(Double(old)), "to": .number(Double(rating))]
        }
        if !changed.isEmpty { g.save() }
        return ["gallery": .string(g.name), "changed": .array(changed), "unchanged": .number(Double(ids.count - changed.count))]
    }

    private func setFlag(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let ids = try photoIDs(a, in: g)
        let name = try optionalString(a, "flag")
        guard let name, name == "none" || Flag(rawValue: name) != nil else { throw ToolError("flag must be pick, reject or none.") }
        let flag = Flag(rawValue: name)
        let before = ids.map { g.mark($0).flag }
        g.setFlag(flag, for: ids)
        let changed = zip(ids, before).filter { $0.1 != flag }.map { id, old -> JSON in
            ["photo": .string(id), "from": .string(old?.rawValue ?? "none"), "to": .string(name)]
        }
        if !changed.isEmpty { g.save() }
        return ["gallery": .string(g.name), "changed": .array(changed), "unchanged": .number(Double(ids.count - changed.count))]
    }

    private func setTags(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        guard case .array(let values)? = a["tags"] else { throw ToolError("tags must be a list of words.") }
        let typed = try values.map { value -> String in
            guard let text = value.stringValue, text.count <= 60 else { throw ToolError("Each tag must be text of 60 characters or fewer.") }
            return text
        }
        let before = g.tags
        let after = Tags.cleaned(typed)
        guard after.count <= 30 else { throw ToolError("A gallery can have at most 30 tags.") }
        if after != before {
            g.tags = after
            g.save()
        }
        return ["gallery": .string(g.name), "from": .array(before.map(JSON.string)), "to": .array(after.map(JSON.string)), "changed": .bool(after != before)]
    }

    private func reorder(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let ids = try photoIDs(a, in: g)
        let set = (ids[0] as NSString).deletingLastPathComponent
        guard ids.allSatisfy({ ($0 as NSString).deletingLastPathComponent == set }) else {
            throw ToolError("Reorder photos of one set at a time; these are from more than one.")
        }
        let moving = Set(ids)
        var target: Photo.ID?
        if let before = try optionalString(a, "before") {
            guard let photo = g.photos.first(where: { $0.id == before }) else { throw ToolError("No photo named \"\(before)\" in this gallery.") }
            guard photo.set == set else { throw ToolError("\"\(before)\" is in another set; photos only move within their own set.") }
            guard !moving.contains(before) else { throw ToolError("\"before\" can't be one of the photos being moved.") }
            target = before
        } else if let last = g.photos.lastIndex(where: { $0.set == set && !moving.contains($0.id) })
                    ?? g.photos.lastIndex(where: { moving.contains($0.id) }) {
            // The end of the set: before whatever follows its last photo, so other sets keep their places.
            target = g.photos[(last + 1)...].first { !moving.contains($0.id) }?.id
        }
        let before = g.photos.filter { $0.set == set }.map(\.id)
        g.move(moving, before: target)
        let after = g.photos.filter { $0.set == set }.map(\.id)
        if after != before { g.save() }
        return ["gallery": .string(g.name), "set": .string(set), "changed": .bool(after != before), "order": .array(after.map(JSON.string))]
    }

    private func setCover(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let photo = try optionalString(a, "photo")
        if let photo, !g.photos.contains(where: { $0.id == photo }) { throw ToolError("No photo named \"\(photo)\" in this gallery.") }
        let before = g.cover?.id
        if g.coverKey != photo {
            g.coverKey = photo
            g.save()
        }
        return ["gallery": .string(g.name), "from": before.map(JSON.string) ?? .null, "to": g.cover.map { .string($0.id) } ?? .null,
                "chosen": .bool(photo != nil)]
    }

    private func setOriginalsURL(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        guard let typed = try optionalString(a, "url") else { throw ToolError("url must be text; \"\" removes the link.") }
        // As the Settings field: trimmed, checked, and saved only when there is no problem.
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = OriginalsLink.problem(trimmed) { throw ToolError(problem + " Not saved.") }
        let wasSet = OriginalsLink.isValid(g.originalsURL)
        let changed = g.originalsURL != trimmed
        if changed {
            g.originalsURL = trimmed
            g.save()
        }
        // The link itself is not echoed: a Proton share link can carry its key in the address.
        return ["gallery": .string(g.name), "changed": .bool(changed), "was_set": .bool(wasSet), "is_set": .bool(!trimmed.isEmpty),
                "host": trimmed.isEmpty ? .null : .string(URLComponents(string: trimmed)?.host ?? "")]
    }

    private func setGalleryField(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let field = try optionalString(a, "field")
        let value = try optionalString(a, "value")
        switch field {
        case "name":
            let raw = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.contains(where: \.isNewline) else { throw ToolError("A gallery name must be one line of 1 to 200 characters.") }
            // Control and format characters (bidi overrides among them) are taken out, so a name reads as it is.
            let name = PhotoBomb.plain(raw).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.count <= 200 else {
                throw ToolError("A gallery name must be one line of 1 to 200 characters, not counting control or formatting characters.")
            }
            let before = g.name
            if name != before {
                g.name = name
                g.save()
            }
            return ["gallery": .string(g.name), "field": "name", "from": .string(before), "to": .string(name), "changed": .bool(name != before)]
        case "client":
            // The same choices as the gallery's Settings picker: the persona's clients, or the one it names now.
            var choices = library.clients(in: library.scope(of: g))
            if let current = g.client, !choices.contains(where: { $0.id == current.id }) { choices.append(current) }
            let chosen: Client?
            if let value {
                guard let match = choices.first(where: { $0.id == value }) else {
                    throw ToolError("No client \"\(value)\" for this gallery's persona. Clients: \(choices.map(\.id).joined(separator: ", ")).")
                }
                chosen = match
            } else {
                chosen = nil
            }
            let before = g.client
            if before?.id != chosen?.id {
                g.client = chosen
                g.save()
            }
            return ["gallery": .string(g.name), "field": "client", "from": before.map { .string($0.name) } ?? .null,
                    "to": chosen.map { .string($0.name) } ?? .null, "changed": .bool(before?.id != chosen?.id)]
        default:
            throw ToolError("Only \"name\" and \"client\" can be changed this way.")
        }
    }

    private func selectPhotos(_ a: [String: JSON]) throws -> JSON {
        let g = try gallery(a)
        let ids = try photoIDs(a, in: g)
        guard navigator.current == .gallery(g.id, .photos) else {
            throw ToolError("Select works on the gallery whose Photos section is on screen. Use navigate to open it first.")
        }
        guard !underSheet() else { throw ToolError("A sheet or alert is open in LightTable; nothing changes under it until the user closes it.") }
        g.selectionRequest = Set(ids)
        return ["gallery": .string(g.name), "selected": .array(ids.map(JSON.string))]
    }

    // MARK: Navigation

    /// The NavigationMap place the window is on, as far as the model can tell. Search, the selection, the loupe and
    /// sheets live in the views; this is the screen under them.
    var place: NavigationMap.Place {
        switch navigator.current {
        case .personas: navigator.canGoHome ? .personas : .start
        case .home: .home
        case .galleries: .galleries
        case .clients: .clients
        case .collages: .collages
        case .vault: .vault
        case .client: .client
        case .photoshoot: .photoshoot
        case let .gallery(_, tab):
            switch tab {
            case .photos: .photos
            case .profiles: .profiles
            case .settings: .gallerySettings
            }
        }
    }

    func navigationState() -> JSON {
        var out: [String: JSON] = ["place": .string(place.rawValue), "can_go_back": .bool(navigator.canGoBack),
                                   "can_go_forward": .bool(navigator.canGoForward), "sheet_open": .bool(underSheet()),
                                   "can_navigate_to": .array(destinations.map(JSON.string))]
        switch navigator.scope {
        case let .persona(id): out["persona"] = ["id": .string(id), "name": .string(library.personas.persona(id)?.name ?? "")]
        case .unassigned: out["persona"] = navigator.canGoHome ? JSON.string("unassigned") : JSON.null
        }
        switch navigator.current {
        case .personas: out["screen"] = "personas"
        case .home: out["screen"] = "home"
        case .galleries: out["screen"] = "galleries"
        case .clients: out["screen"] = "clients"
        case .collages: out["screen"] = "collages"
        case .vault: out["screen"] = "vault"
        case let .photoshoot(id):
            out["screen"] = "photoshoot"
            if let shoot = library.photoshoot(id) {
                out["photoshoot"] = ["id": .string(Self.id(of: shoot)), "name": .string(library.summary(of: shoot).name)]
            }
        case let .client(id):
            out["screen"] = "client"
            out["client"] = ["id": .string(id), "name": .string(library.client(id, in: navigator.scope)?.name ?? "")]
        case let .gallery(url, tab):
            out["screen"] = "gallery"
            if let g = library.all.first(where: { $0.id == url }) {
                out["gallery"] = ["id": .string(Self.id(of: g)), "name": .string(g.name), "section": .string(Self.section(tab))]
            }
        }
        return .object(out)
    }

    /// The `to` values navigate accepts from here.
    private var destinations: [String] {
        let outcomes = NavigationMap.edges(from: place).map(\.outcome)
        var list: [String] = []
        if outcomes.contains(.back), navigator.canGoBack { list.append("back") }
        if outcomes.contains(.forward), navigator.canGoForward { list.append("forward") }
        if outcomes.contains(.to(.personas)), place != .personas { list.append("personas") }
        if outcomes.contains(.to(.home)), place != .home { list.append("home") }
        if outcomes.contains(.to(.galleries)), place != .galleries { list.append("galleries") }
        if outcomes.contains(.to(.clients)), place != .clients { list.append("clients") }
        if outcomes.contains(.to(.collages)), place != .collages { list.append("collages") }
        if outcomes.contains(.to(.vault)), place != .vault { list.append("vault") }
        if outcomes.contains(.to(.client)) { list.append("client") }
        if outcomes.contains(.to(.photos)) || place.isGallery { list.append("gallery") }
        if place.isGallery {
            if library.neighbour(of: currentGalleryID!, by: -1) != nil { list.append("previous_gallery") }
            if library.neighbour(of: currentGalleryID!, by: 1) != nil { list.append("next_gallery") }
        }
        return list
    }

    private var currentGalleryID: URL? { navigator.current.galleryID }

    private func navigate(_ a: [String: JSON]) throws -> JSON {
        guard !underSheet() else { throw ToolError("A sheet or alert is open in LightTable; nothing moves until the user closes it.") }
        let here = place
        let edges = NavigationMap.edges(from: here)
        func require(_ outcome: NavigationMap.Outcome) throws {
            guard edges.contains(where: { $0.outcome == outcome }) else {
                throw ToolError("There is no way from \(here.rawValue) to there. From here: \(destinations.joined(separator: ", ")).")
            }
        }
        let to = try optionalString(a, "to") ?? ""
        switch to {
        case "back":
            try require(.back)
            guard navigator.canGoBack else { throw ToolError("There is nothing to go back to.") }
            navigator.back()
        case "forward":
            try require(.forward)
            guard navigator.canGoForward else { throw ToolError("There is nothing to go forward to.") }
            navigator.forward()
        case "personas":
            try require(.to(.personas))
            navigator.go(.personas)
        case "home":
            try require(.to(.home))
            let persona = try optionalString(a, "persona")
            if here == .start || here == .personas {
                // A persona's card.
                guard let persona else { throw ToolError("From Personas, say which persona's Home: a persona id or \"unassigned\".") }
                let chosen = try scope(persona)
                if chosen == .unassigned, !library.showsUnassigned { throw ToolError("There is no Unassigned card: every gallery has a persona.") }
                navigator.choose(chosen)
            } else {
                if let persona, try scope(persona) != navigator.scope {
                    throw ToolError("Home is the current persona's. To change persona, navigate to personas first.")
                }
                navigator.go(.home)
            }
        case "galleries":
            try require(.to(.galleries))
            navigator.go(.galleries)
        case "clients":
            try require(.to(.clients))
            navigator.go(.clients)
        case "collages":
            try require(.to(.collages))
            navigator.go(.collages)
        case "vault":
            try require(.to(.vault))
            navigator.go(.vault)
        case "client":
            try require(.to(.client))
            guard let id = try optionalString(a, "client") else { throw ToolError("Say which client, by id.") }
            if here == .clients {
                guard library.clients(in: navigator.scope).contains(where: { $0.id == id }) else { throw ToolError("This persona has no client \"\(id)\".") }
            } else {
                // From a gallery, only its own client's name is in the bar.
                guard let g = currentGallery, g.client?.id == id else { throw ToolError("From a gallery, only its own client's page is one step away.") }
            }
            navigator.go(.client(id))
        case "gallery":
            let g = try gallery(a)
            let section = try optionalString(a, "section") ?? "photos"
            guard let tab = GalleryTab.allCases.first(where: { Self.section($0) == section }) else { throw ToolError("section must be photos, profiles or settings.") }
            if here.isGallery {
                guard g.id == currentGalleryID else { throw ToolError("Another gallery is not one step away from this one, except previous_gallery or next_gallery.") }
                try require(.to(tab == .photos ? .photos : tab == .profiles ? .profiles : .gallerySettings))
            } else {
                try require(.to(.photos))
                guard tab == .photos else { throw ToolError("A gallery opens on its Photos section; navigate again for \(section).") }
                let listed = library.galleries(in: navigator.scope)
                if here == .client {
                    guard case let .client(clientID) = navigator.current, listed.contains(where: { $0 == g && $0.client?.id == clientID }) else {
                        throw ToolError("That gallery is not on this client's page.")
                    }
                } else {
                    guard listed.contains(g) else { throw ToolError("That gallery is not on this persona's Home.") }
                }
            }
            navigator.go(.gallery(g.id, tab))
        case "previous_gallery", "next_gallery":
            guard here.isGallery, let id = currentGalleryID, case let .gallery(_, tab) = navigator.current else {
                throw ToolError("Previous and next gallery work from a gallery.")
            }
            try require(.otherGallery(here))
            guard let other = library.neighbour(of: id, by: to == "next_gallery" ? 1 : -1) else {
                throw ToolError("There is no \(to == "next_gallery" ? "next" : "previous") gallery for this persona.")
            }
            navigator.go(.gallery(other.id, tab))
        default:
            throw ToolError("to must be one of back, forward, personas, home, galleries, clients, collages, vault, client, gallery, previous_gallery, next_gallery.")
        }
        return navigationState()
    }

    private var currentGallery: Gallery? { currentGalleryID.flatMap { id in library.all.first { $0.id == id } } }

    // MARK: Helpers

    func summary(_ g: Gallery) -> JSON {
        ["id": .string(Self.id(of: g)), "name": .string(g.name), "persona": library.shownPersona(of: g).map(JSON.string) ?? .null,
         "type": .string(g.type.rawValue), "state": .string(g.state.rawValue), "tags": .array(g.tags.map(JSON.string)),
         "client": g.client.map { ["id": .string($0.id), "name": .string($0.name)] } ?? .null,
         "photos": .number(Double(g.photos.count)), "cover": g.cover.map { .string($0.id) } ?? .null, "example": .bool(g.isDemo)]
    }

    func gallery(_ a: [String: JSON]) throws -> Gallery {
        guard let id = try optionalString(a, "gallery") else { throw ToolError("Say which gallery, by its id from list_galleries.") }
        guard let g = library.all.first(where: { Self.id(of: $0) == id }) else { throw ToolError("No gallery with id \"\(id)\". list_galleries gives the ids.") }
        return g
    }

    func photoIDs(_ a: [String: JSON], in g: Gallery) throws -> [Photo.ID] {
        guard case .array(let values)? = a["photos"], !values.isEmpty else { throw ToolError("photos must be a list of one or more photo names.") }
        guard values.count <= Self.maxPhotos else { throw ToolError("At most \(Self.maxPhotos) photos at a time.") }
        let known = Set(g.photos.map(\.id))
        var seen = Set<String>()
        return try values.compactMap { value in
            guard let id = value.stringValue else { throw ToolError("Each photo must be a name, as list_photos gives it.") }
            guard known.contains(id) else { throw ToolError("No photo named \"\(id)\" in this gallery.") }
            return seen.insert(id).inserted ? id : nil
        }
    }

    func scope(_ persona: String) throws -> PersonaScope {
        if persona == "unassigned" { return .unassigned }
        guard let found = library.visiblePersonas.first(where: { $0.id == persona }) else {
            throw ToolError("No persona \"\(persona)\". list_personas gives the ids.")
        }
        return .persona(found.id)
    }

    func optionalString(_ a: [String: JSON], _ key: String) throws -> String? {
        switch a[key] {
        case nil, .null?: return nil
        case let .string(text)?: return text
        default: throw ToolError("\(key) must be text.")
        }
    }

    func optionalInt(_ a: [String: JSON], _ key: String, in range: ClosedRange<Int>) throws -> Int? {
        switch a[key] {
        case nil, .null?: return nil
        case let .number(value)?:
            guard value.rounded() == value, value >= Double(range.lowerBound), value <= Double(min(range.upperBound, 1 << 40)) else {
                throw ToolError("\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound == Int.max ? "any" : String(range.upperBound)).")
            }
            return Int(value)
        default: throw ToolError("\(key) must be a number.")
        }
    }

    nonisolated static func section(_ tab: GalleryTab) -> String {
        switch tab {
        case .photos: "photos"
        case .profiles: "profiles"
        case .settings: "settings"
        }
    }

    nonisolated static func devConfigured(_ server: WebServer) -> Bool { !server.devPath.trimmingCharacters(in: .whitespaces).isEmpty }

    nonisolated static func liveConfigured(_ server: WebServer) -> Bool {
        !server.livePath.trimmingCharacters(in: .whitespaces).isEmpty && !server.host.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Only the host name of an address someone typed, with any scheme, path, port or user dropped.
    nonisolated static func host(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        return URLComponents(string: withScheme)?.host ?? ""
    }
}

extension JSON {
    var arrayValue: [JSON]? {
        if case .array(let value) = self { return value }
        return nil
    }
}
