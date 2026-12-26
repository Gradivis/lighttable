//
//  ArtemisEditExportTools.swift
//  LightTable
//
//  MCP-EDIT: get_edit_settings, set_edit_settings and export_photos, so Artemis can read and
//  change a photo's saved edits and export it without anyone clicking. Edits go through the editor's own sessions
//  (EditSessions: open, change, leave, which saves through SidecarWriter or the version store, as Paste to selection
//  does), and only what is named is touched: Film Grain fields, engine controls by id, Neural Denoise. A preset applied
//  later leaves them unless it carries them itself (EditSession.applyPreset). Exports run the Export sheet's own model
//  (ExportSheetModel, every check it makes); over finals of the same name only when asked, always confirmed, each
//  replaced final moved to the Trash first. Behind Settings › Artemis › "Allow Artemis to edit and export photos" (off
//  until the user turns it on: then they ask).
//  MCP-DUP (alpha 190): duplicate_photos makes new versions as New Version does (VersionStore.duplicate, the photo's
//  current version left as it is); set_edit_settings also takes a develop preset (EditSession.applyPreset, first) and
//  relative changes (adjust), and targets a version by id; export_photos exports one named version.
//  MCP-VERSIONS-REARRANGE (2026-12-18): arrange_versions makes a version the main (the two versions' edits swapped through
//  each one's own save, EditSession.adopt; both kept), renames versions (VersionStore.rename, as the strip does) and puts
//  them in a new order (VersionStore.reorder); set_edit_settings also picks a profile (EditSession.pickProfile, as the
//  profile menu does), by id or name from the engine's own list.
//  MATCH1 (2026-12-18): match_to_frame, Match to This Frame (MatchFrame.run): always asked, orange, whatever the switch.
//

import Foundation
import LightTableKit

/// One photo version's changes. Empty parts are left as they are.
struct EditPatch: Equatable, Sendable {
    /// Film Grain fields by name (amount, size, roughness, colour, tone, iso).
    var grain: [String: Double] = [:]
    /// Engine controls by catalogue id ("detail.nr_luminance", "enhance.denoise").
    var controls: [String: Double] = [:]
    var neuralOn: Bool?
    var neuralAmount: Int?
    /// MCP-DUP: engine controls moved by this much from their value (after the preset, when there is one).
    var adjust: [String: Double] = [:]
    /// MCP-DUP: a develop preset applied first, as the Presets panel applies it, at `presetAmount` percent.
    var preset: EditPreset?
    var presetAmount = 100
    /// MCP-VERSIONS-REARRANGE: a profile (the engine's `profile.id`), picked as the editor's profile menu picks it: the id
    /// once checked against the engine's list, as given until then.
    var profile: String?

    var isEmpty: Bool { grain.isEmpty && controls.isEmpty && neuralOn == nil && neuralAmount == nil && adjust.isEmpty && preset == nil && profile == nil }
    static let grainFields = ["amount", "size", "roughness", "colour", "tone", "iso"]
}

/// What set_edit_settings was asked: each photo version (`version` nil: version 1, the sidecar) and its changes.
struct EditBatch: Equatable {
    struct Item: Equatable {
        var file: URL
        var version: String?
        var versionName: String
        var patch: EditPatch
    }

    var shoot: Photoshoot.ID
    var items: [Item]
}

/// What export_photos was asked; Do It works the list out again and refuses when it names other files.
struct ExportOrder: Equatable {
    var shoot: Photoshoot.ID
    var files: [URL]
    /// Every live version of each original (the Export sheet's way since alpha 188), else each one's current version.
    var everyVersion: Bool
    /// The settings, or nil when a preset gives them.
    var settings: ExportSettings?
    var presetID: String?
    var credit: Bool?
    var destination: URL
    /// Over files of the same name in `destination` (the photoshoot's Finals folder only), the old ones to the Trash.
    var overwrite: Bool
    /// The file names the question listed.
    var names: [String]
    /// MCP-DUP: one version of each (main, or a version 2+ by name or id) instead of every or the current one.
    var version: String?
}

/// MCP-DUP: what duplicate_photos was asked: each new version's photo, what it copies (nil: main) and its name.
struct DuplicateBatch: Equatable {
    struct Item: Equatable {
        var file: URL
        var source: String?
        var sourceName: String
        var name: String
    }

    var shoot: Photoshoot.ID
    var items: [Item]
}

/// MCP-DUP: one new version as duplicate_photos made it (`id` nil when it was not made, and `problem` says why).
struct DuplicateOutcome {
    var file: URL
    var name: String
    var id: String?
    var problem: String?

    var json: JSON {
        ["photo": .string(file.lastPathComponent), "name": .string(name), "id": id.map(JSON.string) ?? .null, "problem": problem.map(JSON.string) ?? .null]
    }
}

/// MCP-VERSIONS-REARRANGE: what arrange_versions was asked, item by item in turn, and each photo's versions as they were
/// when asked (Do It refuses when any differs now).
struct ArrangeBatch: Equatable {
    enum Step: Equatable {
        /// The version's edits and main's swapped; names too when `swapNames`.
        case makeMain(id: String, swapNames: Bool)
        /// `id` is VersionFile.mainID for main (its name only, never the sidecar).
        case rename(id: String, to: String)
        /// Every live version 2+, in the new order.
        case reorder([String])
    }

    struct Item: Equatable {
        var file: URL
        var step: Step
        /// The change in words, for the question and the answer.
        var words: String
    }

    var shoot: Photoshoot.ID
    var items: [Item]
    var asked: [URL: ImageVersions]
}

/// MATCH1: what match_to_frame was asked: the frame and the photos matched to it (every photo in the photoshoot but the
/// frame and the Rejected ones when `whole`). Do It refuses when the frame or a photo has gone.
struct MatchOrder: Equatable {
    var shoot: Photoshoot.ID
    var reference: URL
    var files: [URL]
    var whole: Bool
}

/// MCP-VERSIONS-REARRANGE: one item as arrange_versions left it (or, for a dry run, would leave it).
struct ArrangeOutcome {
    var file: URL
    var step: String
    var before: ImageVersions
    var after: ImageVersions
    var changed: Bool
    var problem: String?

    var json: JSON {
        ["photo": .string(file.lastPathComponent), "change": .string(step), "before": Self.versionsJSON(before), "after": Self.versionsJSON(after),
         "changed": .bool(changed), "problem": problem.map(JSON.string) ?? .null]
    }

    /// Main first, then each live version in its order: name, id ("main" for main) and whether it is the current one.
    static func versionsJSON(_ image: ImageVersions) -> JSON {
        .array(image.ids.map { id in
            ["name": .string(image.name(of: id) ?? id), "id": .string(id == VersionFile.mainID ? "main" : id), "current": .bool(id == image.currentID)]
        })
    }
}

extension ArtemisTools {
    static let editExportToolNames = ["get_edit_settings", "set_edit_settings", "export_photos", "duplicate_photos", "arrange_versions", "match_to_frame"]

    var editExportTools: [Tool] {
        let photoshoot: JSON = ["type": "string", "description": "The photoshoot's id from list_photoshoots, or its exact name."]
        let photos: JSON = ["type": "array", "minItems": 1, "maxItems": 500, "items": ["type": "string"],
                            "description": "Originals in its RAW Workbench folder by file name or stem (\"5DM01010\")."]
        let allow = " Runs at once when Allow the assistant to edit and export photos is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        return [
            Tool(name: "get_edit_settings",
                 description: "A photoshoot's originals' saved edits, per version (main is version 1, the sidecar; then each version 2+ by name): film_grain (LightTable's Film Grain, lt:grain: amount, size, roughness, colour, tone, iso; null when off), neural_denoise (on, amount), and the engine settings' sections asked for (default detail, enhance and grain: noise reduction, Classic Denoise and the engine's own Classic Grain, which is not Film Grain). Read only.",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot, "photos": photos,
                    "sections": ["type": "array", "items": ["type": "string"], "description": "Top-level sections of the engine's settings document."]],
                    "required": ["photoshoot", "photos"], "additionalProperties": false]) { [self] a in .ok(try readEdits(a)) },
            Tool(name: "set_edit_settings",
                 description: "Change saved edits of photos, each version saved as the editor saves it (the sidecar with its .bak, or the version store), one undo step each in its history. Only what is named changes; every other setting is left exactly as it is, and a preset applied later leaves these unless it carries them itself. Per item: photo, versions (main, all, or a version's name; default main), and any of film_grain ({amount, size, roughness, colour, tone, iso}; Film Grain switches on only with an amount above 0, with a seed of the photo's own), controls ({control id: value}, the editor's sliders, e.g. detail.nr_luminance, enhance.denoise; clamped to each slider's range), neural_denoise ({on, amount}; turning it on sets Classic Denoise to 0 as the editor does, and does not make the denoised file: an export goes without it until it is made in LightTable), preset (a develop preset's name or id, applied first as the Presets panel applies it, at preset_amount percent, 0 to 200, default 100), adjust ({control id: change}, moved from its value after the preset, e.g. {\"light.exposure\": -0.5} for half a stop darker; clamped to the slider's range; not the same id as in controls). profile (a profile's id or name from the engine's list, e.g. lc.mono for Monochrome or lc.color for Color, picked as the editor's profile menu picks it; also accepted as controls {\"profile.id\": \"lc.mono\"}; the colour or black and white look comes with the profile as the engine sets it; point curves and the treatment can't be set on their own). versions also takes a version's id from duplicate_photos. dry_run gives each version's before and after and writes nothing. A photo with Lightroom edits LightTable has not taken over yet is left out (open it in LightTable once)." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "items": ["type": "array", "minItems": 1, "maxItems": 500, "items": ["type": "object", "properties": [
                        "photo": ["type": "string"], "versions": ["type": "string"],
                        "film_grain": ["type": "object"], "controls": ["type": "object"], "neural_denoise": ["type": "object"],
                        "preset": ["type": "string"], "preset_amount": ["type": "integer", "minimum": 0, "maximum": 200], "adjust": ["type": "object"],
                        "profile": ["type": "string"]],
                        "required": ["photo"], "additionalProperties": false]],
                    "dry_run": ["type": "boolean"]],
                    "required": ["photoshoot", "items"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await setEdits(a) },
            Tool(name: "export_photos",
                 description: "Export originals with the Export sheet's own code and checks: every version of each (versions all, the default since alpha 188, named <stem> and <stem>-<version>), each one's current version (versions current), or one version of each (versions main, or a version's name or id, which each photo must have). Settings as the sheet has them: preset (an export preset's name), or format (jpeg, png, tiff, jxl), quality, long_edge (left out: full size), colour_space (srgb, displayP3, adobeRgb), bit_depth, dither (8-bit PNG only: rounded with fine noise that keeps smooth gradients from banding even after the file is resized; a little more grain and size), credit. Files are named as the sheet names a photoshoot's (the photoshoot's name first). folder: an absolute path to a folder there now; default the photoshoot's Finals folder. It never overwrites: a name that is taken gets a number, unless overwrite_in_place is true, which exports into the Finals folder over the files of the same names, each old file moved to the Trash first; that always needs the user's Do It, whatever the switch. Answers with the files planned; follow it with get_request (its id), which says running with how far it has got, then done or failed with the export's summary." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot, "photos": photos,
                    "versions": ["type": "string", "description": "all (default), current, main, or a version's name or id."],
                    "preset": ["type": "string"],
                    "format": ["type": "string", "enum": .array(ExportSettings.Format.allCases.map { .string($0.rawValue) })],
                    "quality": ["type": "integer", "minimum": 50, "maximum": 100],
                    "long_edge": ["type": "integer", "minimum": 1, "maximum": 65535],
                    "colour_space": ["type": "string", "enum": .array(ExportSettings.ColourSpace.allCases.map { .string($0.rawValue) })],
                    "bit_depth": ["type": "integer", "enum": [8, 16]],
                    "dither": ["type": "boolean"],
                    "credit": ["type": "boolean"],
                    "folder": ["type": "string"],
                    "overwrite_in_place": ["type": "boolean"]],
                    "required": ["photoshoot", "photos"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await exportPhotos(a) },
            Tool(name: "duplicate_photos",
                 description: "Make new versions of photos, as the Develop menu's New Version does: each a copy of a version's saved edits (from: main, the default, or a version's name or id), named as asked or \"Version N\" (the next free number). The photo's current version stays as it is. Nothing is removed or changed. Per item: photo, from, name (not one of the photo's live versions' names; each item is a new version, so a photo may be named more than once). Answers with each new version's photo, name and id, for set_edit_settings and export_photos (versions: the name or id). Asked, Do It makes them and get_request's note lists them with their ids." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "items": ["type": "array", "minItems": 1, "maxItems": 500, "items": ["type": "object", "properties": [
                        "photo": ["type": "string"], "from": ["type": "string"], "name": ["type": "string"]],
                        "required": ["photo"], "additionalProperties": false]]],
                    "required": ["photoshoot", "items"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await duplicatePhotos(a) },
            Tool(name: "arrange_versions",
                 description: "Switch and rearrange a photo's versions; nothing is removed. Each item is one photo and one of: make_main (a version's name or id: its edits and main's are swapped, each saved as the editor saves it, one undo step in each one's history, so main has that version's edits and that version has main's; both are kept; names stay where they are unless swap_names is true; the last Preset each records goes with its edits; the photo's current version stays the same one), rename (main or a version's name or id) with to (the new name, not one of the photo's other live versions' names), or order (every version 2+ by name or id, in the new order; main is always first, since it is the photo's own sidecar: use make_main to put another version's edits there). Items run in turn, so a photo may have several. dry_run gives each item's versions before and after (name, id, current) and writes nothing. Answers per item: photo, change, before, after, changed and problem. Do It refuses when a photo's versions have changed since it was asked." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "items": ["type": "array", "minItems": 1, "maxItems": 500, "items": ["type": "object", "properties": [
                        "photo": ["type": "string"], "make_main": ["type": "string"], "swap_names": ["type": "boolean"],
                        "rename": ["type": "string"], "to": ["type": "string"],
                        "order": ["type": "array", "minItems": 1, "items": ["type": "string"]]],
                        "required": ["photo"], "additionalProperties": false]],
                    "dry_run": ["type": "boolean"]],
                    "required": ["photoshoot", "items"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await arrangeVersions(a) },
            Tool(name: "match_to_frame",
                 description: "Match to This Frame: a reference photo's colour and tone (profile and treatment, white balance and colour, basic tone, presence, tone curve, colour mixer, black and white mix, colour grading, calibration) laid onto other photos of its photoshoot, each photo's current version, each saved as the editor saves it. Exposure is matched to the frame's look, not copied: moved by the difference in shutter, aperture and ISO between the frame and each photo (copied as it is when either lacks them). Classic Denoise is carried too, except onto a photo with Neural Denoise on. Never carried: crop and geometry, spots and red eye, masks, lens corrections, lens blur, sharpening and the Detail noise reduction sliders, Neural Denoise, vignette and grain, brush strokes. The frame itself is never changed. photos: the photos to match (Rejected ones are refused); left out, every photo in the photoshoot but the frame and the Rejected ones. Always needs confirmation, whatever Settings › Assistant says: nothing happens until the user chooses Do It in LightTable; it is then one Undo in LightTable (Edit › Undo Paste to Selection, or Undo Match on its sheet).",
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": photoshoot,
                    "reference": ["type": "string", "description": "The frame: an original by file name or stem."],
                    "photos": photos],
                    "required": ["photoshoot", "reference"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await matchToFrame(a) },
        ]
    }

    // MARK: Arguments

    /// The originals named, each found once in the photoshoot's RAW Workbench folder by name or stem.
    private func originals(_ shoot: Photoshoot, _ names: [String]) throws -> [URL] {
        guard let folder = library.originalsFolder(of: shoot) else { throw ToolError("\(shoot.record.name) has no RAW Workbench folder that can be reached now.") }
        let all = Originals.list(folder.path, skipRejected: true).files
        return try names.map { name in
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let found = all.filter { $0.lastPathComponent.lowercased() == key || $0.deletingPathExtension().lastPathComponent.lowercased() == key }
            guard found.count == 1, let file = found.first else {
                throw ToolError(found.isEmpty ? "No original \u{201C}\(name)\u{201D} in \(shoot.record.name)'s RAW Workbench folder. Nothing was done."
                                              : "\u{201C}\(name)\u{201D} names more than one original; give the file name with its extension. Nothing was done.")
            }
            return file
        }
    }

    private func names(_ a: [String: JSON], _ key: String) throws -> [String] {
        guard let values = a[key]?.arrayValue, !values.isEmpty else { throw ToolError("\(key) must list at least one photo.") }
        return try values.map { value in
            guard let text = value.stringValue, !text.isEmpty, !text.contains("/"), !Self.hasHiddenCharacters(text) else {
                throw ToolError("Each photo is a file name or stem, with no path or control characters.")
            }
            return text
        }
    }

    private static func number(_ value: JSON?, _ key: String) throws -> Double? {
        switch value {
        case nil, .null?: return nil
        case let .number(n)?: return n
        default: throw ToolError("\(key) must be a number.")
        }
    }

    private static func flag(_ value: JSON?, _ key: String) throws -> Bool? {
        switch value {
        case nil, .null?: return nil
        case let .bool(b)?: return b
        default: throw ToolError("\(key) must be true or false.")
        }
    }

    private func patch(_ item: [String: JSON]) throws -> EditPatch {
        var patch = EditPatch()
        if let grain = item["film_grain"] {
            guard let fields = grain.objectValue else { throw ToolError("film_grain must be an object.") }
            for (key, value) in fields {
                guard EditPatch.grainFields.contains(key), let n = try Self.number(value, "film_grain.\(key)") else {
                    throw ToolError("film_grain takes \(EditPatch.grainFields.joined(separator: ", ")), each a number.")
                }
                patch.grain[key] = n
            }
        }
        if let controls = item["controls"] {
            guard let fields = controls.objectValue else { throw ToolError("controls must be an object of control id to value.") }
            for (id, value) in fields {
                if id == "profile.id" {
                    guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                        throw ToolError("controls.profile.id is a profile's id or name as text, e.g. \"lc.mono\".")
                    }
                    patch.profile = text
                    continue
                }
                guard let n = try Self.number(value, id) else { throw ToolError("controls.\(id) must be a number.") }
                patch.controls[id] = n
            }
        }
        if let profile = item["profile"] {
            guard let text = profile.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw ToolError("profile is a profile's id or name, e.g. \"lc.mono\".")
            }
            guard patch.profile == nil else { throw ToolError("Give the profile once: profile or controls.profile.id.") }
            patch.profile = text
        }
        if let neural = item["neural_denoise"] {
            guard let fields = neural.objectValue, Set(fields.keys).isSubset(of: ["on", "amount"]) else { throw ToolError("neural_denoise takes on and amount.") }
            patch.neuralOn = try Self.flag(fields["on"], "neural_denoise.on")
            patch.neuralAmount = try Self.number(fields["amount"], "neural_denoise.amount").map { Int($0.rounded()) }
        }
        if let adjust = item["adjust"] {
            guard let fields = adjust.objectValue else { throw ToolError("adjust must be an object of control id to change.") }
            for (id, value) in fields {
                guard let n = try Self.number(value, id) else { throw ToolError("adjust.\(id) must be a number.") }
                guard patch.controls[id] == nil else { throw ToolError("\(id) is in both controls and adjust; give one.") }
                patch.adjust[id] = n
            }
        }
        if let name = item["preset"] {
            guard let text = name.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw ToolError("preset must be a preset's name or id.") }
            let presets: [EditPreset] = library.artemisEditPresets()
            let byID = presets.filter { $0.id == text }
            let found = byID.isEmpty ? presets.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame } : byID
            guard found.count == 1 else {
                let names = presets.map { $0.name }.joined(separator: ", ")
                let ids = found.map { $0.id }.joined(separator: ", ")
                throw ToolError(found.isEmpty ? "No develop preset \u{201C}\(text)\u{201D}; the presets: \(names)."
                                              : "\u{201C}\(text)\u{201D} names more than one preset; give its id: \(ids).")
            }
            patch.preset = found[0]
        }
        if let amount = try Self.number(item["preset_amount"], "preset_amount") {
            guard patch.preset != nil else { throw ToolError("preset_amount goes with a preset.") }
            guard EditPresetPanel.amountRange.contains(Int(amount.rounded())) else { throw ToolError("preset_amount is 0 to 200.") }
            patch.presetAmount = Int(amount.rounded())
        }
        return patch
    }

    /// Each version an item names: main (nil), every live one, or one by name (any case).
    private func versions(_ text: String?, of file: URL, in shoot: Photoshoot) throws -> [(id: String?, name: String)] {
        let wanted = (text ?? "main").trimmingCharacters(in: .whitespacesAndNewlines)
        let image = library.artemisVersions(shoot, [file])[file]
        let named = image.map { image in image.ids.dropFirst().compactMap { id in image.versions[id].map { (id: Optional(id), name: $0.name) } } } ?? []
        switch wanted.lowercased() {
        case "main": return [(nil, image?.mainName ?? VersionFile.defaultMainName)]
        case "all": return [(nil, image?.mainName ?? VersionFile.defaultMainName)] + named
        default:
            guard let one = named.first(where: { $0.id == wanted.lowercased() }) ?? named.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
                throw ToolError("\(file.lastPathComponent) has no version \u{201C}\(wanted)\u{201D}; give main, all or one of its versions' names.")
            }
            return [one]
        }
    }

    // MARK: get_edit_settings

    private func readEdits(_ a: [String: JSON]) throws -> JSON {
        try only(a, ["photoshoot", "photos", "sections"])
        let shoot = try photoshootByIDOrName(a)
        let files = try originals(shoot, try names(a, "photos"))
        let sections = try a["sections"].map { value -> [String] in
            guard let list = value.arrayValue?.compactMap(\.stringValue) else { throw ToolError("sections must list section names.") }
            return list
        } ?? ["detail", "enhance", "grain"]
        let images = library.artemisVersions(shoot, files)
        return ["photoshoot": .string(Self.id(of: shoot)), "photos": .array(files.map { file in
            let read = LightCraft.sidecar(of: file).flatMap { SidecarReader.read($0) }
            var versions: [JSON] = [Self.editJSON(name: images[file]?.mainName ?? VersionFile.defaultMainName, id: "main", document: read?.lcSettings,
                                                  grain: read?.ltGrain, denoise: read?.ltSuperDenoise, sections: sections)]
            if let image = images[file] {
                for id in image.ids.dropFirst() {
                    guard let v = image.versions[id] else { continue }
                    versions.append(Self.editJSON(name: v.name, id: id, document: v.edit.document, grain: v.edit.grain, denoise: v.edit.superDenoise, sections: sections))
                }
            }
            return ["photo": .string(file.lastPathComponent), "versions": .array(versions)]
        })]
    }

    private static func editJSON(name: String, id: String, document: String?, grain: String?, denoise: String?, sections: [String]) -> JSON {
        let object = document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        var picked: [String: JSON] = [:]
        for section in sections { picked[section] = object?[section].map(Self.json) ?? .null }
        return ["version": .string(name), "id": .string(id), "film_grain": grainJSON(GrainSettings.read(grain).grain),
                "neural_denoise": denoiseJSON(SuperDenoiseSettings.read(denoise).settings), "settings": .object(picked)]
    }

    nonisolated static func grainJSON(_ grain: GrainSettings?) -> JSON {
        guard let g = grain else { return .null }
        return ["amount": .number(g.amount), "size": .number(g.size), "roughness": .number(g.roughness), "colour": .number(g.colour),
                "tone": .number(g.tone), "iso": .number(Double(g.iso))]
    }

    nonisolated static func denoiseJSON(_ s: SuperDenoiseSettings) -> JSON { ["on": .bool(s.on), "amount": .number(Double(s.amount))] }

    nonisolated static func json(_ value: Any) -> JSON {
        switch value {
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): .bool(n.boolValue)
        case let n as NSNumber: .number(n.doubleValue)
        case let s as String: .string(s)
        case let a as [Any]: .array(a.map(json))
        case let o as [String: Any]: .object(o.mapValues(json))
        default: .null
        }
    }

    // MARK: set_edit_settings

    private func setEdits(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "items", "dry_run"])
        let shoot = try photoshootByIDOrName(a)
        guard let list = a["items"]?.arrayValue, !list.isEmpty, list.count <= 500 else { throw ToolError("items must list 1 to 500 photos.") }
        var batch = EditBatch(shoot: shoot.id, items: [])
        for value in list {
            guard let item = value.objectValue, let photo = item["photo"]?.stringValue else { throw ToolError("Each item is an object with photo.") }
            try only(item, ["photo", "versions", "film_grain", "controls", "neural_denoise", "preset", "preset_amount", "adjust", "profile"])
            let file = try originals(shoot, [photo])[0]
            let patch = try patch(item)
            guard !patch.isEmpty else { throw ToolError("\(photo): say what to change (film_grain, controls, adjust, preset, profile or neural_denoise).") }
            for version in try versions(item["versions"]?.stringValue, of: file, in: shoot) {
                guard !batch.items.contains(where: { $0.file == file && $0.version == version.id }) else {
                    throw ToolError("\(photo) \(version.name) is named twice. Nothing was done.")
                }
                batch.items.append(.init(file: file, version: version.id, versionName: version.name, patch: patch))
            }
        }
        batch = try await library.artemisCheckControls(batch)
        if try Self.flag(a["dry_run"], "dry_run") == true {
            return .ok(["dry_run": true, "items": .array(try await library.artemisApplyEdits(batch, dryRun: true).map(\.json))])
        }
        guard switches.editExport else { return try ask(library.artemisEditQuestion(shoot, batch), .setEditSettings(batch)) }
        let done = try await library.artemisApplyEdits(batch)
        return .ok(["items": .array(done.map(\.json))])
    }

    // MARK: export_photos

    private func exportPhotos(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "photos", "versions", "preset", "format", "quality", "long_edge", "colour_space", "bit_depth", "dither",
                     "credit", "folder", "overwrite_in_place"])
        let shoot = try photoshootByIDOrName(a)
        let files = try originals(shoot, try names(a, "photos"))
        let overwrite = try Self.flag(a["overwrite_in_place"], "overwrite_in_place") ?? false
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let destination = a["folder"] == nil ? finals : try folder(a)
        guard PhotoshootPlan.isFolder(destination) else { throw ToolError("There is no folder at \(PhotoshootPlan.shown(destination)) now. Nothing was asked.") }
        if overwrite, destination.standardizedFileURL.path != finals.standardizedFileURL.path {
            throw ToolError("overwrite_in_place is for the photoshoot's Finals folder only. Nothing was asked.")
        }
        let which = try optionalString(a, "versions") ?? "all"
        var order = ExportOrder(shoot: shoot.id, files: files, everyVersion: which == "all",
                                settings: nil, presetID: nil, credit: try Self.flag(a["credit"], "credit"), destination: destination,
                                overwrite: overwrite, names: [])
        if !["all", "current"].contains(which) {
            for file in files { _ = try versions(which, of: file, in: shoot) }
            order.version = which
        }
        if let name = try optionalString(a, "preset") {
            let presets = library.exportPresets()
            guard let preset = presets.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id == name }) else {
                throw ToolError("No export preset \u{201C}\(name)\u{201D}; the presets: \(presets.map(\.name).joined(separator: ", ")).")
            }
            guard ["format", "quality", "long_edge", "colour_space", "bit_depth", "dither"].allSatisfy({ a[$0] == nil }) else {
                throw ToolError("Give a preset or the settings, not both.")
            }
            order.presetID = preset.id
        } else {
            let format = try optionalString(a, "format").map { raw -> ExportSettings.Format in
                guard let f = ExportSettings.Format(rawValue: raw) else { throw ToolError("format must be jpeg, png, tiff or jxl.") }
                return f
            } ?? .jpeg
            let space = try optionalString(a, "colour_space").map { raw -> ExportSettings.ColourSpace in
                guard let s = ExportSettings.ColourSpace(rawValue: raw) else { throw ToolError("colour_space must be srgb, displayP3 or adobeRgb.") }
                return s
            } ?? .sRGB
            let settings = ExportSettings(format: format, quality: try optionalInt(a, "quality", in: 50...100) ?? ExportSettings.defaultQuality,
                                          longEdge: try optionalInt(a, "long_edge", in: 1...65_535), colourSpace: space,
                                          bitDepth: try optionalInt(a, "bit_depth", in: 8...16) ?? ExportSheetModel.sheetBitDepth(for: format),
                                          pngDither: try Self.flag(a["dither"], "dither") ?? false)
            if let problem = settings.problem { throw ToolError(problem + " Nothing was asked.") }
            order.settings = settings
        }
        let (names, replaces) = try await library.artemisExportPlan(order)
        order.names = names
        let answer: [String: JSON] = ["files_planned": .number(Double(names.count)), "files": .array(names.map(JSON.string)),
                                      "replaces": .array(replaces.map(JSON.string))]
        guard switches.editExport, !overwrite else {
            return try ask(library.artemisExportQuestion(shoot, order, replaces: replaces), .exportPhotos(order))
        }
        let id = UUID().uuidString
        library.artemisExportProgress[id] = ExportWords.running(0, of: names.count)
        Task { [library] in
            let problem = await library.artemisExport(order, request: id)
            library.finishArtemisRequest(id, problem == nil ? .done : .failed, problem ?? library.artemisExportNotes.removeValue(forKey: id))
        }
        var started = answer
        started["started"] = true
        started["id"] = .string(id)
        return .ok(.object(started))
    }

    // MARK: duplicate_photos

    private func duplicatePhotos(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "items"])
        let shoot = try photoshootByIDOrName(a)
        guard let list = a["items"]?.arrayValue, !list.isEmpty, list.count <= 500 else { throw ToolError("items must list 1 to 500 photos.") }
        guard let workingCopy = library.originalsFolder(of: shoot) else { throw ToolError("\(shoot.record.name) has no RAW Workbench folder that can be reached now.") }
        let lookup = VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy)
        var batch = DuplicateBatch(shoot: shoot.id, items: [])
        for value in list {
            guard let item = value.objectValue, let photo = item["photo"]?.stringValue else { throw ToolError("Each item is an object with photo.") }
            try only(item, ["photo", "from", "name"])
            let file = try originals(shoot, [photo])[0]
            guard let place = lookup.place(file) else { throw ToolError((lookup.refusal ?? VersionWords.noPhotoshoot) + " Nothing was asked.") }
            let from = item["from"]?.stringValue
            guard from?.lowercased() != "all", let source = try versions(from, of: file, in: shoot).first else { throw ToolError("from is main or one version's name or id.") }
            let image = place.store.image(place.photo)
            let used = Set(([image.mainName] + image.versions.values.map(\.name)).map { $0.lowercased() }
                           + batch.items.filter { $0.file == file }.map { $0.name.lowercased() })
            let name: String
            if let asked = item["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) {
                guard !asked.isEmpty, !Self.hasHiddenCharacters(asked) else { throw ToolError("A version's name is plain text, not empty.") }
                guard !used.contains(asked.lowercased()) else { throw ToolError("\(file.lastPathComponent) has a version \u{201C}\(asked)\u{201D} already. Nothing was asked.") }
                name = asked
            } else {
                let avoid = used.union(image.deleted.values.map { $0.name.lowercased() })
                var number = 2
                while avoid.contains(VersionWords.defaultName(number).lowercased()) { number += 1 }
                name = VersionWords.defaultName(number)
            }
            batch.items.append(.init(file: file, source: source.id, sourceName: source.name, name: name))
        }
        guard switches.editExport else { return try ask(library.artemisDuplicateQuestion(shoot, batch), .duplicatePhotos(batch)) }
        return .ok(["items": .array(try await library.artemisDuplicate(batch).map(\.json))])
    }

    // MARK: match_to_frame

    private func matchToFrame(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "reference", "photos"])
        let shoot = try photoshootByIDOrName(a)
        guard let name = a["reference"]?.stringValue, !name.isEmpty, !name.contains("/"), !Self.hasHiddenCharacters(name) else {
            throw ToolError("reference is one original's file name or stem.")
        }
        let reference = try originals(shoot, [name])[0]
        guard let folder = library.originalsFolder(of: shoot), let picks = library.currentPicks(of: shoot) else {
            throw ToolError("\(shoot.record.name)'s picks can't be read now, so which photos are Rejected can't be told. Nothing was asked.")
        }
        let rejected = Set(picks.flagged.keys)
        let isRejected = { (file: URL) in rejected.contains(Originals.key(file, in: folder)) }
        let whole = a["photos"] == nil
        let files: [URL]
        if whole {
            files = Originals.list(folder.path, skipRejected: true).files.filter { $0 != reference && !isRejected($0) }
        } else {
            let named = try originals(shoot, try names(a, "photos"))
            if let gone = named.first(where: isRejected) { throw ToolError("\(gone.lastPathComponent) is Rejected; Rejected photos are never matched. Nothing was asked.") }
            files = named.reduce(into: [URL]()) { if $1 != reference, !$0.contains($1) { $0.append($1) } }
        }
        guard !files.isEmpty else { throw ToolError(MatchFrameWords.nothingToMatch + " Nothing was asked.") }
        _ = try library.artemisMatchContext(shoot)
        let order = MatchOrder(shoot: shoot.id, reference: reference, files: files, whole: whole)
        return try ask(library.artemisMatchQuestion(shoot, order), .matchToFrame(order))
    }

    // MARK: arrange_versions

    /// A live version of `image` by id or name (any case); main (by "main" or its name) only where `main` allows it.
    private static func liveVersionID(_ text: String, in image: ImageVersions, file: URL, main: Bool) throws -> String {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if main, wanted.lowercased() == "main" || image.mainName.caseInsensitiveCompare(wanted) == .orderedSame { return VersionFile.mainID }
        let live = image.ids.dropFirst()
        if let id = live.first(where: { $0 == wanted.lowercased() })
            ?? live.first(where: { image.versions[$0]?.name.caseInsensitiveCompare(wanted) == .orderedSame }) { return id }
        throw ToolError(main ? "\(file.lastPathComponent) has no version \u{201C}\(wanted)\u{201D}; give main or one of its versions' names or ids. Nothing was asked."
                             : "\(file.lastPathComponent) has no version 2 or later \u{201C}\(wanted)\u{201D}; give one of its versions' names or ids. Nothing was asked.")
    }

    private func arrangeVersions(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "items", "dry_run"])
        let shoot = try photoshootByIDOrName(a)
        guard let list = a["items"]?.arrayValue, !list.isEmpty, list.count <= 500 else { throw ToolError("items must list 1 to 500 changes.") }
        guard let workingCopy = library.originalsFolder(of: shoot) else { throw ToolError("\(shoot.record.name) has no RAW Workbench folder that can be reached now.") }
        let lookup = VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy)
        var batch = ArrangeBatch(shoot: shoot.id, items: [], asked: [:])
        var planned: [URL: ImageVersions] = [:]
        var outcomes: [ArrangeOutcome] = []
        for value in list {
            guard let item = value.objectValue, let photo = item["photo"]?.stringValue else { throw ToolError("Each item is an object with photo.") }
            try only(item, ["photo", "make_main", "swap_names", "rename", "to", "order"])
            let given = ["make_main", "rename", "order"].filter { item[$0] != nil }
            guard given.count == 1 else { throw ToolError("\(photo): give one of make_main, rename or order in each item.") }
            guard item["to"] == nil || given == ["rename"] else { throw ToolError("to goes with rename.") }
            guard item["swap_names"] == nil || given == ["make_main"] else { throw ToolError("swap_names goes with make_main.") }
            let file = try originals(shoot, [photo])[0]
            guard let place = lookup.place(file) else { throw ToolError((lookup.refusal ?? VersionWords.noPhotoshoot) + " Nothing was asked.") }
            if batch.asked[file] == nil {
                let contents = place.store.read()
                if !contents.writable { throw ToolError((contents.problem ?? VersionWords.changed) + " Nothing was asked.") }
                batch.asked[file] = contents.image(place.photo)
            }
            guard let before = planned[file] ?? batch.asked[file] else { continue }
            var after = before
            let step: ArrangeBatch.Step
            let words: String
            switch given[0] {
            case "make_main":
                guard let text = item["make_main"]?.stringValue else { throw ToolError("make_main is a version's name or id.") }
                let id = try Self.liveVersionID(text, in: before, file: file, main: false)
                let swap = try Self.flag(item["swap_names"], "swap_names") ?? false
                let name = before.versions[id]?.name ?? id
                if swap {
                    after.mainName = name
                    after.versions[id]?.name = before.mainName
                }
                step = .makeMain(id: id, swapNames: swap)
                words = "make \(name) the main (its edits and \(before.mainName)'s swapped\(swap ? ", names swapped too" : ""))"
            case "rename":
                guard let text = item["rename"]?.stringValue else { throw ToolError("rename is main or a version's name or id.") }
                let id = try Self.liveVersionID(text, in: before, file: file, main: true)
                guard let name = item["to"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !Self.hasHiddenCharacters(name) else {
                    throw ToolError("rename needs to: the new name, plain text, not empty.")
                }
                let others = before.ids.filter { $0 != id }.compactMap { before.name(of: $0)?.lowercased() }
                guard !others.contains(name.lowercased()) else { throw ToolError("\(file.lastPathComponent) has a version \u{201C}\(name)\u{201D} already. Nothing was asked.") }
                if id == VersionFile.mainID { after.mainName = name } else { after.versions[id]?.name = name }
                step = .rename(id: id, to: name)
                words = "rename \(before.name(of: id) ?? id) to \(name)"
            default:
                guard let values = item["order"]?.arrayValue, !values.isEmpty else { throw ToolError("order lists the versions 2 and later by name or id.") }
                let ids = try values.map { value -> String in
                    guard let text = value.stringValue else { throw ToolError("order lists the versions by name or id, as text.") }
                    return try Self.liveVersionID(text, in: before, file: file, main: false)
                }
                guard Set(ids).count == ids.count, Set(ids) == Set(before.versions.keys) else {
                    let names = before.ids.dropFirst().compactMap { before.name(of: $0) }.joined(separator: ", ")
                    throw ToolError("order must name each of \(file.lastPathComponent)'s versions 2 and later once: \(names). Nothing was asked.")
                }
                after.order = [VersionFile.mainID] + ids
                step = .reorder(ids)
                words = "order " + after.ids.compactMap { after.name(of: $0) }.joined(separator: ", ")
            }
            planned[file] = after
            batch.items.append(.init(file: file, step: step, words: words))
            var outcome = ArrangeOutcome(file: file, step: words, before: before, after: after, changed: before != after)
            if case .makeMain = step { outcome.changed = true }
            outcomes.append(outcome)
        }
        try library.artemisArrangeCheck(shoot, batch)
        if try Self.flag(a["dry_run"], "dry_run") == true { return .ok(["dry_run": true, "items": .array(outcomes.map(\.json))]) }
        guard switches.editExport else { return try ask(library.artemisArrangeQuestion(shoot, batch), .arrangeVersions(batch)) }
        return .ok(["items": .array(try await library.artemisArrange(batch).map(\.json))])
    }
}

/// One photo version as set_edit_settings left it (or, for a dry run, would leave it).
struct EditOutcome {
    var file: URL
    var version: String
    var before: JSON
    var after: JSON
    var changed: Bool
    var problem: String?

    var json: JSON {
        ["photo": .string(file.lastPathComponent), "version": .string(version), "before": before, "after": after,
         "changed": .bool(changed), "problem": problem.map(JSON.string) ?? .null]
    }
}

extension Library {
    /// Each original's versions as the store has them (only those with a version 2+).
    func artemisVersions(_ shoot: Photoshoot, _ files: [URL]) -> [URL: ImageVersions] {
        guard let workingCopy = originalsFolder(of: shoot) else { return [:] }
        return VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy).images(files)
    }

    /// The linked-in engine's editor context for this photoshoot's originals, as its own window opens them, except that
    /// a photo with Lightroom edits is never taken over without the user (left out).
    func artemisEditorContext(_ shoot: Photoshoot) -> LoupeEditor.Context? {
        if let seam = artemisEditorContextSeam { return seam(shoot) }
        guard EngineChoice.embedded, let engine = EmbeddedRenderEngine.shared, let workingCopy = originalsFolder(of: shoot) else { return nil }
        let index = OriginalsIndex.read(in: shoot.folder)
        let (id, folder) = (shoot.record.id, shoot.folder)
        let history: @Sendable (URL) async -> EditHistoryLocation? = { original in
            EditHistoryLocation.photoshoot(id, photo: LicencePhoto.identify(original, original: original, workingCopy: workingCopy, shootFolder: folder, index: index))
        }
        return .embedded(engine, history: history, version: VersionLookup.photoshoot(folder, workingCopy: workingCopy, index: index).resolver,
                         confirmLightroom: { false })
    }

    private func editorContextOrRefusal(_ shoot: Photoshoot) throws -> LoupeEditor.Context {
        guard let context = artemisEditorContext(shoot) else {
            throw ToolError("Edits need LightTable's linked-in engine and the photoshoot's RAW Workbench folder; one of them can't be reached now. Nothing was changed.")
        }
        return context
    }

    /// Refuses a control id the editor does not have, and a profile the engine does not list, before anything is asked;
    /// each profile given by name comes back as its id.
    func artemisCheckControls(_ batch: EditBatch) async throws -> EditBatch {
        let ids = Set(batch.items.flatMap { Array($0.patch.controls.keys) + Array($0.patch.adjust.keys) })
        let wanted = Set(batch.items.compactMap(\.patch.profile))
        guard !ids.isEmpty || !wanted.isEmpty, let shoot = photoshoot(batch.shoot) else { return batch }
        let context = try editorContextOrRefusal(shoot)
        let catalogue = try await context.catalogue()
        let unknown = ids.filter { catalogue[$0] == nil }.sorted()
        guard unknown.isEmpty else { throw ToolError("No such slider: \(unknown.joined(separator: ", ")). Nothing was asked.") }
        guard !wanted.isEmpty else { return batch }
        let profiles = (try? await context.environment(catalogue).profiles()) ?? []
        guard !profiles.isEmpty else { throw ToolError("The engine's profiles can't be listed now, so no profile can be picked. Nothing was asked.") }
        var resolved: [String: String] = [:]
        for text in wanted { resolved[text] = try Self.profileID(text, in: profiles) }
        var out = batch
        for index in out.items.indices { if let text = out.items[index].patch.profile { out.items[index].patch.profile = resolved[text] } }
        return out
    }

    /// A profile by its id, else by its name (any case); refused with the list when none or more than one fits.
    nonisolated static func profileID(_ text: String, in profiles: [ProfileChoice]) throws -> String {
        if profiles.contains(where: { $0.id == text }) { return text }
        let named = profiles.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        guard named.count == 1 else {
            let list = (named.isEmpty ? profiles : named).map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
            throw ToolError(named.isEmpty ? "No profile \u{201C}\(text)\u{201D}; the profiles: \(list). Nothing was asked."
                                          : "\u{201C}\(text)\u{201D} names more than one profile; give its id: \(list). Nothing was asked.")
        }
        return named[0].id
    }

    func artemisEditQuestion(_ shoot: Photoshoot, _ batch: EditBatch) -> ArtemisAsk {
        var question = ArtemisAsk(title: "Change the saved edits of \(ArtemisAsk.count(batch.items.count, "photo version")) in \u{201C}\(shoot.record.name)\u{201D}?",
                                  facts: [.init("Photoshoot", shoot.record.name)],
                                  footer: "Only what is listed changes, each version saved as the editor saves it (one undo step in its history). Nothing else in the edits is touched.")
        question.sections.append(.init("Changes", batch.items.map { "\($0.file.lastPathComponent), \($0.versionName): \(Self.words($0.patch))" }))
        return question
    }

    nonisolated static func words(_ patch: EditPatch) -> String {
        var parts: [String] = []
        if let preset = patch.preset { parts.append("Preset \(preset.name)" + (patch.presetAmount == 100 ? "" : " at \(patch.presetAmount)%")) }
        if let profile = patch.profile { parts.append("Profile \(profile)") }
        if !patch.grain.isEmpty { parts.append("Film Grain " + patch.grain.sorted { $0.key < $1.key }.map { "\($0.key) \(Self.plain($0.value))" }.joined(separator: ", ")) }
        parts += patch.controls.sorted { $0.key < $1.key }.map { "\($0.key) \(Self.plain($0.value))" }
        parts += patch.adjust.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value < 0 ? "" : "+")\(Self.plain($0.value)) from its value" }
        if let on = patch.neuralOn { parts.append("Neural Denoise \(on ? "on" : "off")") }
        if let amount = patch.neuralAmount { parts.append("Neural Denoise amount \(amount)") }
        return parts.joined(separator: "; ")
    }

    nonisolated static func plain(_ value: Double) -> String { value.rounded() == value ? String(Int(value)) : String(value) }

    /// Each version opened as the editor opens it (EditSessions.shared), changed as asked, saved and let go; with
    /// `dryRun` only read. A version that can't be opened or saved is reported, the rest go on.
    func artemisApplyEdits(_ batch: EditBatch, dryRun: Bool = false) async throws -> [EditOutcome] {
        guard let shoot = photoshoot(batch.shoot) else { throw ToolError("That photoshoot is not listed any more, so nothing was changed.") }
        let context = try editorContextOrRefusal(shoot)
        let catalogue = try await context.catalogue()
        let sessions = EditSessions.shared
        var out: [EditOutcome] = []
        for item in batch.items {
            var outcome = EditOutcome(file: item.file, version: item.versionName, before: .null, after: .null, changed: false)
            let target: VersionTarget? = if let id = item.version {
                VersionLookup.photoshoot(shoot.folder, workingCopy: originalsFolder(of: shoot) ?? item.file.deletingLastPathComponent()).place(item.file)?.target(id)
            } else { nil }
            if item.version != nil, target == nil {
                outcome.problem = "that version can't be found now"
                out.append(outcome)
                continue
            }
            do {
                guard let session = try await sessions.open(item.file, catalogue: catalogue, environment: context.environment(catalogue),
                                                            engine: context.engine, version: target, confirmLightroom: context.confirmLightroom) else {
                    outcome.problem = "it has Lightroom edits LightTable has not taken over yet; open it in LightTable once"
                    out.append(outcome)
                    continue
                }
                outcome.before = Self.reading(session, item.patch)
                if dryRun {
                    outcome.after = Self.reading(grain: Self.grain(session.grain, item.patch.grain), controls: Self.controls(session, item.patch),
                                                 denoise: Self.denoise(session.superDenoise, item.patch), patch: item.patch, preset: item.patch.preset?.name,
                                                 profile: item.patch.profile)
                } else {
                    let (problem, landed) = try await Self.apply(item.patch, to: session)
                    outcome.problem = problem
                    outcome.after = Self.reading(session, item.patch, preset: landed?.name)
                    if let landed { recordLastPreset(landed, session: session, file: item.file, in: shoot) }
                }
                outcome.changed = outcome.before != outcome.after
                let saved = await sessions.leave(item.file, version: target?.id)
                if !saved, !dryRun { outcome.problem = outcome.problem ?? "it could not be saved now (the sidecar changed on disk); nothing of it was written" }
            } catch {
                await sessions.leave(item.file, version: target?.id)
                outcome.problem = BatchPaste.words(error)
            }
            out.append(outcome)
        }
        return out
    }

    func artemisDuplicateQuestion(_ shoot: Photoshoot, _ batch: DuplicateBatch) -> ArtemisAsk {
        var question = ArtemisAsk(title: "Make \(ArtemisAsk.count(batch.items.count, "new version")) of photos in \u{201C}\(shoot.record.name)\u{201D}?",
                                  facts: [.init("Photoshoot", shoot.record.name)],
                                  footer: "Each is a copy of the version's saved edits, as New Version makes it. Nothing is removed or changed, and each photo's current version stays.")
        question.sections.append(.init("New versions", batch.items.map { "\($0.file.lastPathComponent): \($0.name) (from \($0.sourceName))" }))
        return question
    }

    /// Each new version made as New Version makes it (VersionStore.duplicate), main's edit read through the editor's own
    /// session as the strip reads it; a name taken since it was asked, or a version gone, is reported and the rest go on.
    func artemisDuplicate(_ batch: DuplicateBatch) async throws -> [DuplicateOutcome] {
        guard let shoot = photoshoot(batch.shoot), let workingCopy = originalsFolder(of: shoot) else {
            throw ToolError("That photoshoot or its RAW Workbench folder can't be reached now, so nothing was made.")
        }
        let lookup = VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy)
        let marks = presets(.originals, of: shoot)
        var context: LoupeEditor.Context?
        var out: [DuplicateOutcome] = []
        for item in batch.items {
            var outcome = DuplicateOutcome(file: item.file, name: item.name)
            guard let place = lookup.place(item.file) else {
                outcome.problem = lookup.refusal ?? VersionWords.noPhotoshoot
                out.append(outcome)
                continue
            }
            let image = place.store.image(place.photo)
            if ([image.mainName] + image.versions.values.map(\.name)).contains(where: { $0.caseInsensitiveCompare(item.name) == .orderedSame }) {
                outcome.problem = "a version of that name was made since it was asked"
                out.append(outcome)
                continue
            }
            do {
                var mainEdit: VersionEdit?
                if item.source == nil {
                    if context == nil { context = try editorContextOrRefusal(shoot) }
                    mainEdit = try await Self.mainEdit(item.file, context!)
                }
                let made = try place.store.duplicate(place.photo, of: item.source ?? VersionFile.mainID, mainEdit: mainEdit,
                                                     mainLastPreset: marks[Originals.key(item.file, in: workingCopy)], name: item.name, makeCurrent: false)
                outcome.id = made.id
            } catch {
                outcome.problem = (error as? ToolError)?.message ?? BatchPaste.words(error)
            }
            out.append(outcome)
        }
        return out
    }

    /// Version 1's edit as a save would write it now, through the shared session (EditPanel.currentEdit's way).
    private static func mainEdit(_ file: URL, _ context: LoupeEditor.Context) async throws -> VersionEdit {
        let catalogue = try await context.catalogue()
        let sessions = EditSessions.shared
        guard let session = try await sessions.open(file, catalogue: catalogue, environment: context.environment(catalogue), engine: context.engine,
                                                    version: nil, confirmLightroom: context.confirmLightroom) else {
            throw ToolError("it has Lightroom edits LightTable has not taken over yet; open it in LightTable once")
        }
        do {
            session.endGesture()
            _ = await session.flush()
            let edit = try await session.currentEdit()
            await sessions.leave(file, version: nil)
            return edit
        } catch {
            await sessions.leave(file, version: nil)
            throw error
        }
    }

    // MARK: match_to_frame

    func artemisMatchContext(_ shoot: Photoshoot) throws -> LoupeEditor.Context { try editorContextOrRefusal(shoot) }

    func artemisMatchQuestion(_ shoot: Photoshoot, _ order: MatchOrder) -> ArtemisAsk {
        let frame = order.reference.lastPathComponent
        var question = ArtemisAsk(title: order.whole ? MatchFrameWords.wholeQuestion
                                                     : "Match \(ArtemisAsk.count(order.files.count, "photo")) in \u{201C}\(shoot.record.name)\u{201D} to \(frame)'s editing?",
                                  facts: [.init("Photoshoot", shoot.record.name), .init("Frame", frame)],
                                  footer: MatchFrameWords.wholeMessage(frame))
        question.sections.append(.init("Photos", order.files.map(\.lastPathComponent)))
        return question
    }

    /// Match to This Frame as the menu runs it, on BatchPaste.shared (so its sheet and its one Undo are the window's).
    func artemisMatch(_ order: MatchOrder) async -> String? {
        guard let shoot = photoshoot(order.shoot) else { return "That photoshoot is not listed any more, so nothing was matched." }
        let gone = ([order.reference] + order.files).filter { !FileManager.default.fileExists(atPath: $0.path) }
        if order.whole ? gone.contains(order.reference) : !gone.isEmpty {
            return "\(gone.map(\.lastPathComponent).joined(separator: ", ")) can't be found now, so nothing was matched. Ask the assistant again."
        }
        do {
            let context = try artemisMatchContext(shoot)
            if let problem = await MatchFrame.run(reference: order.reference, targets: order.files, context: context) { return problem }
        } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        let skipped = BatchPaste.shared.run?.skipped ?? []
        return skipped.isEmpty ? nil : skipped.map { "\($0.file.lastPathComponent): \($0.reason)" }.joined(separator: "; ")
    }

    // MARK: arrange_versions

    /// Make main needs the linked-in engine (both versions are opened as the editor opens them): refused before anything is asked.
    func artemisArrangeCheck(_ shoot: Photoshoot, _ batch: ArrangeBatch) throws {
        let swaps = batch.items.contains { item in
            if case .makeMain = item.step { return true }
            return false
        }
        if swaps { _ = try editorContextOrRefusal(shoot) }
    }

    func artemisArrangeQuestion(_ shoot: Photoshoot, _ batch: ArrangeBatch) -> ArtemisAsk {
        var question = ArtemisAsk(title: "Change the versions of \(ArtemisAsk.count(Set(batch.items.map(\.file)).count, "photo")) in \u{201C}\(shoot.record.name)\u{201D}?",
                                  facts: [.init("Photoshoot", shoot.record.name)],
                                  footer: "Nothing is removed. Make main swaps the two versions' edits, each saved as the editor saves it (one undo step in each one's history), and keeps both.")
        question.sections.append(.init("Changes", batch.items.map { "\($0.file.lastPathComponent): \($0.words)" }))
        return question
    }

    /// Each item in turn, after checking every photo's versions are as they were when asked (else nothing is changed): a
    /// rename as the strip renames (VersionStore.rename), a new order (VersionStore.reorder), Make main through both
    /// versions' own sessions. An item that can't be done is reported and the rest go on.
    func artemisArrange(_ batch: ArrangeBatch) async throws -> [ArrangeOutcome] {
        guard let shoot = photoshoot(batch.shoot), let workingCopy = originalsFolder(of: shoot) else {
            throw ToolError("That photoshoot or its RAW Workbench folder can't be reached now, so nothing was changed.")
        }
        let lookup = VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy)
        for (file, asked) in batch.asked.sorted(by: { $0.key.path < $1.key.path }) {
            guard let place = lookup.place(file), place.store.image(place.photo) == asked else {
                throw ToolError("The versions of \(file.lastPathComponent) have changed since the assistant asked, so nothing was changed. Ask the assistant again.")
            }
        }
        var context: LoupeEditor.Context?
        var out: [ArrangeOutcome] = []
        for item in batch.items {
            guard let place = lookup.place(item.file) else { continue }
            let before = place.store.image(place.photo)
            var outcome = ArrangeOutcome(file: item.file, step: item.words, before: before, after: before, changed: false)
            do {
                switch item.step {
                case let .makeMain(id, swapNames):
                    let editor = try context ?? editorContextOrRefusal(shoot)
                    context = editor
                    try await artemisMakeMain(item.file, id, swapNames: swapNames, place: place, shoot: shoot, workingCopy: workingCopy, context: editor)
                case let .rename(id, name):
                    try place.store.rename(place.photo, id, to: name)
                case let .reorder(ids):
                    try place.store.reorder(place.photo, ids)
                }
            } catch {
                outcome.problem = (error as? ToolError)?.message ?? BatchPaste.words(error)
            }
            outcome.after = place.store.image(place.photo)
            outcome.changed = outcome.after != before
            out.append(outcome)
        }
        return out
    }

    /// Make main: main's edits and the version's swapped, each taken whole (EditSession.adopt) and saved by its own
    /// session (the sidecar's writer with its .bak; the version store), one undo step in each one's history. Each one's
    /// last Preset goes with its edits; the names only when asked; the current version is left as it is. When main can't
    /// be saved, the version is put back.
    private func artemisMakeMain(_ file: URL, _ id: String, swapNames: Bool, place: VersionPlace, shoot: Photoshoot, workingCopy: URL,
                                 context: LoupeEditor.Context) async throws {
        let catalogue = try await context.catalogue()
        let sessions = EditSessions.shared
        let target = place.target(id)
        let image = place.store.image(place.photo)
        guard let version = image.versions[id] else { throw VersionStore.Refusal.missing }
        let key = Originals.key(file, in: workingCopy)
        let mainPreset = presets(.originals, of: shoot)[key]
        func opened(_ version: VersionTarget?) async throws -> EditSession {
            guard let session = try await sessions.open(file, catalogue: catalogue, environment: context.environment(catalogue), engine: context.engine,
                                                        version: version, confirmLightroom: context.confirmLightroom) else {
                throw ToolError("it has Lightroom edits LightTable has not taken over yet; open it in LightTable once")
            }
            return session
        }
        func saved(_ session: EditSession, _ version: String?) async -> Bool {
            let free = await sessions.leave(file, version: version)
            return free && !session.hasUnsavedEdits
        }
        func leaveBoth() async {
            await sessions.leave(file, version: id)
            await sessions.leave(file, version: nil)
        }

        let main = try await opened(nil)
        let other: EditSession
        do { other = try await opened(target) } catch {
            await sessions.leave(file, version: nil)
            throw error
        }
        let otherEdit: VersionEdit
        do {
            guard !main.holdsUnwritablePart, !other.holdsUnwritablePart else { throw ToolError(VersionWords.partsTooNew) }
            for session in [main, other] {
                session.endGesture()
                _ = await session.flush()
            }
            guard !main.hasUnsavedEdits, !other.hasUnsavedEdits else { throw ToolError("its edits could not be saved first, so nothing was swapped") }
            let mainEdit = try await main.currentEdit()
            otherEdit = try await other.currentEdit()
            try await other.adopt(mainEdit)
        } catch {
            await leaveBoth()
            throw error
        }
        guard await saved(other, id) else {
            other.undo()
            await leaveBoth()
            throw ToolError("\(version.name) could not be saved now (it was changed elsewhere), so nothing was swapped")
        }
        func putBack() async -> Bool {
            guard let again = try? await opened(target) else { return false }
            guard (try? await again.adopt(otherEdit)) != nil else {
                await sessions.leave(file, version: id)
                return false
            }
            return await saved(again, id)
        }
        do { try await main.adopt(otherEdit) } catch {
            await sessions.leave(file, version: nil)
            let back = await putBack()
            throw ToolError(BatchPaste.words(error) + (back ? "; nothing was swapped" : "; \(version.name) now holds main's edits too, its own one undo step back in its history"))
        }
        guard await saved(main, nil) else {
            main.undo()
            await sessions.leave(file, version: nil)
            let back = await putBack()
            throw ToolError("main could not be saved now (its sidecar changed on disk)"
                            + (back ? ", so nothing was swapped" : "; \(version.name) now holds main's edits too, its own one undo step back in its history"))
        }
        try? place.store.setLastPreset(place.photo, id, mainPreset)
        mark([key], .preset(version.lastPreset), side: .originals, in: shoot)
        if swapNames {
            try place.store.rename(place.photo, VersionFile.mainID, to: version.name)
            try place.store.rename(place.photo, id, to: image.mainName)
        }
    }

    /// The Film Grain after these fields, as the row's sliders would leave it.
    nonisolated static func grain(_ start: GrainSettings?, _ fields: [String: Double]) -> GrainSettings? {
        var g = start
        for key in EditPatch.grainFields {
            guard let value = fields[key] else { continue }
            g = key == "iso" ? FilmGrainControls.setISO(Int(value.rounded()), in: g) : FilmGrainControls.set("lt.grain.\(key)", to: value, in: g)
        }
        return g
    }

    /// Each control's value to set: as given in `controls`, or its value now moved by `adjust`; clamped to its range.
    private static func controls(_ session: EditSession, _ patch: EditPatch) -> [String: Double] {
        var out: [String: Double] = [:]
        for (id, value) in patch.controls {
            guard let control = session.catalogue[id] else { continue }
            out[id] = min(control.max, max(control.min, value))
        }
        for (id, change) in patch.adjust {
            guard let control = session.catalogue[id] else { continue }
            out[id] = min(control.max, max(control.min, session.edits.value(control) + change))
        }
        return out
    }

    /// ED1's record of the last Preset, as the loupe keeps it: a version 2+'s in versions.json, version 1's in picks.json.
    private func recordLastPreset(_ preset: EditPreset, session: EditSession, file: URL, in shoot: Photoshoot) {
        let last = LastPreset(id: preset.id, name: preset.name)
        if let version = session.version {
            try? version.store.setLastPreset(version.photo, version.id, last)
        } else if let workingCopy = originalsFolder(of: shoot) {
            mark([Originals.key(file, in: workingCopy)], .preset(last), side: .originals, in: shoot)
        }
    }

    private static func denoise(_ start: SuperDenoiseSettings, _ patch: EditPatch) -> SuperDenoiseSettings {
        var s = start
        if let on = patch.neuralOn { s.on = on }
        if let amount = patch.neuralAmount { s.amount = amount }
        return s
    }

    /// The parts a patch names, as the session holds them now.
    private static func reading(_ session: EditSession, _ patch: EditPatch, preset: String? = nil) -> JSON {
        var values: [String: Double] = [:]
        for id in Array(patch.controls.keys) + Array(patch.adjust.keys) { if let control = session.catalogue[id] { values[id] = session.edits.value(control) } }
        return reading(grain: session.grain, controls: values, denoise: session.superDenoise, patch: patch, preset: preset,
                       profile: patch.profile == nil ? nil : session.edits.profile)
    }

    /// `preset`: the preset applied (after only; a dry run's after leaves out what the preset itself would change).
    private static func reading(grain: GrainSettings?, controls: [String: Double], denoise: SuperDenoiseSettings, patch: EditPatch,
                                preset: String? = nil, profile: String? = nil) -> JSON {
        var out: [String: JSON] = [:]
        if let preset { out["preset"] = .string(preset) }
        if let profile { out["profile"] = .string(profile) }
        if !patch.grain.isEmpty { out["film_grain"] = ArtemisTools.grainJSON(grain) }
        if !patch.controls.isEmpty || !patch.adjust.isEmpty { out["controls"] = .object(controls.mapValues { .number($0) }) }
        if patch.neuralOn != nil || patch.neuralAmount != nil { out["neural_denoise"] = ArtemisTools.denoiseJSON(denoise) }
        return .object(out)
    }

    /// The patch through the editor's own setters, the preset first (as the Presets panel applies it); why a part could
    /// not be changed, or nil, and the preset when it landed.
    private static func apply(_ patch: EditPatch, to session: EditSession) async throws -> (String?, EditPreset?) {
        var problems: [String] = []
        var landed: EditPreset?
        if let preset = patch.preset {
            if try await session.applyPreset(preset, amount: patch.presetAmount) { landed = preset }
            if let drop = session.lastPresetDrop { problems.append("the preset was not applied: \(drop)") }
            session.endGesture()
        }
        if let profile = patch.profile, profile != session.edits.profile {
            if !session.profiles.isEmpty, !session.profiles.contains(where: { $0.id == profile }) {
                problems.append("the engine does not offer the profile \(profile) for it; its profile is left as it is")
            } else if !session.pickProfile(profile) {
                problems.append("its own profile can't be read, so no profile can be picked; its profile is left as it is")
            }
            session.endGesture()
        }
        if !patch.grain.isEmpty {
            if session.grainLocked { problems.append("its Film Grain was written by a newer LightTable and is left as it is") } else {
                session.setGrain(grain(session.grain, patch.grain))
                session.endGesture()
            }
        }
        let values = controls(session, patch)
        if !values.isEmpty {
            session.edit { settings in
                for (id, value) in values { if let control = session.catalogue[id] { _ = settings.set(control, to: value) } }
            }
            session.endGesture()
        }
        if patch.neuralOn != nil || patch.neuralAmount != nil {
            if session.superDenoiseLocked { problems.append("its Neural Denoise can't be read and is left as it is") } else {
                session.setNeuralDenoise(denoise(session.superDenoise, patch))
                session.endGesture()
            }
        }
        return (problems.isEmpty ? nil : problems.joined(separator: "; "), landed)
    }

    // MARK: Export

    /// The Export sheet's request for the order: every version of each original, or each one's current version.
    private func artemisExportAsk(_ order: ExportOrder, _ shoot: Photoshoot) -> ExportAsk {
        var ask = makeExportRequest(files: order.files, of: shoot)
        if let wanted = order.version {
            ask.everyVersion = [:]
            ask.versions = [:]
            guard wanted.lowercased() != "main" else { return ask }
            for (file, image) in artemisVersions(shoot, order.files) {
                let live = image.ids.dropFirst().compactMap { image.versions[$0] }
                ask.versions[file] = live.first { $0.id == wanted.lowercased() } ?? live.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
            }
        } else if !order.everyVersion {
            ask.everyVersion = [:]
            if let workingCopy = originalsFolder(of: shoot) {
                ask.versions = VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy).currentVersions(order.files)
            }
        }
        return ask
    }

    /// The sheet's model, set as the order says, its list made for `folder` (which it never writes into yet).
    private func artemisExportModel(_ order: ExportOrder, _ shoot: Photoshoot, into folder: URL,
                                    delivered: @escaping ExportSheetModel.Delivered = { _, _ in }) async -> ExportSheetModel {
        let ask = artemisExportAsk(order, shoot)
        // A preferences store of its own: the sheet's remembered folder, subfolder, prefix and suffix are never changed.
        let store = PreferencesStore(folder: nil)
        let model = artemisExportModelSeam?(ask, store, delivered)
            ?? ExportSheetModel(request: ask, preferences: store, records: ExportCredits.records(in: .shared), delivered: delivered,
                                presets: exportPresets())
        if let preset = order.presetID { model.presetID = preset }
        if let s = order.settings {
            model.format = s.format
            model.bitDepth = s.bitDepth
            model.pngDither = s.pngDither
            model.compression = s.compression
            model.quality = Double(s.quality)
            model.colourSpace = s.colourSpace
            model.fullSize = s.longEdge == nil
            if let edge = s.longEdge { model.longEdgeText = String(edge) }
        }
        (model.subfolder, model.namePrefix, model.nameSuffix) = ("", "", "")
        if let credit = order.credit { model.addCredit = credit && model.creditAvailable }
        model.chooseDestination(folder)
        await model.settled()
        return model
    }

    /// What the export would make (file names) and, over finals, which existing files it would replace.
    func artemisExportPlan(_ order: ExportOrder) async throws -> (names: [String], replaces: [String]) {
        guard let shoot = photoshoot(order.shoot) else { throw ToolError("That photoshoot is not listed any more, so nothing was asked.") }
        let staging = try Self.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let model = await artemisExportModel(order, shoot, into: order.overwrite ? staging : order.destination)
        defer { model.close() }
        if let problem = model.problem ?? model.printProblem { throw ToolError(problem + " Nothing was asked.") }
        let refused = model.plan.filter { $0.target == nil }
        guard refused.isEmpty else {
            throw ToolError("Refused: " + refused.map { "\($0.original.lastPathComponent): \($0.refusal ?? "not exported")" }.joined(separator: "; ") + ". Nothing was asked.")
        }
        let names = model.plan.compactMap { $0.target?.lastPathComponent }
        let replaces = order.overwrite ? names.filter { FileManager.default.fileExists(atPath: order.destination.appending(path: $0).path) } : []
        return (names, replaces)
    }

    private static func settingsLine(_ s: ExportSettings) -> String {
        var parts = [ExportWords.formatName(s.format), "\(s.bitDepth)-bit"]
        if s.pngDither { parts.append("dithered") }
        parts.append(ExportWords.colour(s.colourSpace))
        parts.append(s.longEdge.map { "\($0) px" } ?? ExportWords.fullSize)
        return parts.joined(separator: ", ")
    }

    func artemisExportQuestion(_ shoot: Photoshoot, _ order: ExportOrder, replaces: [String]) -> ArtemisAsk {
        let how = order.presetID.flatMap { id in exportPresets().first { $0.id == id }?.name }.map { "Preset \($0)" }
            ?? order.settings.map(Self.settingsLine) ?? ""
        var question = ArtemisAsk(title: order.overwrite ? "Export \(ArtemisAsk.count(order.names.count, "file")) over the finals of \u{201C}\(shoot.record.name)\u{201D}?"
                                                        : "Export \(ArtemisAsk.count(order.names.count, "file")) from \u{201C}\(shoot.record.name)\u{201D}?",
                                  facts: [.init("Photoshoot", shoot.record.name), .init("Into", PhotoshootPlan.shown(order.destination)),
                                          .init("As", how), .init("Versions", order.version.map { "version \u{201C}\($0)\u{201D}" } ?? (order.everyVersion ? "every version" : "each one's current version"))],
                                  footer: order.overwrite ? "Each file of the same name is moved to the Trash first, then the new one takes its place."
                                                          : ExportWords.neverOverwrites)
        question.sections.append(.init("Files (\(order.names.count))", order.names))
        if !replaces.isEmpty { question.sections.append(.init("Replaces (\(replaces.count))", replaces)) }
        return question
    }

    /// Runs the export as asked, the progress in `artemisExportProgress` while it runs and its summary in
    /// `artemisExportNotes`; nil when done, else why not (or what failed).
    func artemisExport(_ order: ExportOrder, request id: String) async -> String? {
        defer { artemisExportProgress[id] = nil }
        guard let shoot = photoshoot(order.shoot) else { return "That photoshoot is not listed any more, so nothing was exported." }
        if let lock = checkoutLock(shoot) { return lock }
        let staging: URL?
        do { staging = order.overwrite ? try Self.stagingFolder() : nil } catch { return error.localizedDescription }
        let folder = staging ?? order.destination
        let finalPath = { (path: String) in staging.map { path.replacingOccurrences(of: $0.path, with: order.destination.path) } ?? path }
        let model = await artemisExportModel(order, shoot, into: folder) { [weak self] made, forPrint in
            await self?.recordExport(made.map { ($0.file, finalPath($0.destination), $0.version) }, forPrint: forPrint)
        }
        defer { model.close() }
        if order.overwrite { model.replacesIn = order.destination }
        let names = model.plan.compactMap { $0.target?.lastPathComponent }
        guard names == order.names else {
            if let staging { try? FileManager.default.removeItem(at: staging) }
            return "The files it would make have changed since the assistant asked, so nothing was exported. Ask the assistant again."
        }
        if let blocker = model.startBlocker {
            if let staging { try? FileManager.default.removeItem(at: staging) }
            return blocker
        }
        artemisExportProgress[id] = ExportWords.running(0, of: names.count)
        let watch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if case let .running(done, total) = model.phase {
                    self?.artemisExportProgress[id] = ExportWords.running(done, of: total) + (model.stage.map { " \($0)" } ?? "")
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        await model.run()
        watch.cancel()
        guard case let .finished(summary) = model.phase else { return "The export did not start." }
        var notes = [summary.line] + summary.details
        if let staging {
            var (replaced, problems) = (0, [String]())
            var moved: [URL: FinalRecord] = [:]
            for name in names {
                let made = staging.appending(path: name), into = order.destination.appending(path: name)
                guard FileManager.default.fileExists(atPath: made.path) else { continue }
                do {
                    if FileManager.default.fileExists(atPath: into.path) {
                        try artemisTrash(into)
                        replaced += 1
                    }
                    try FileManager.default.moveItem(at: made, to: into)
                    if let entry = model.recordable.first(where: { $0.key.lastPathComponent == name })?.value { moved[into] = entry }
                } catch {
                    problems.append("\(name): \(error.localizedDescription) (the new file is kept in \(staging.path))")
                }
            }
            notes.append("Replaced \(replaced) (the old ones are in the Trash).")
            // LT-EXPORT-ROWS: the moved finals' rows, stamped as they are in Finals now (the sheet's own run recorded
            // nothing: it wrote into the staging folder).
            if let place = model.request.finalsPlace {
                notes += FinalsExportRecord.write(made: moved, place: place).map { "\($0.name): \($0.words)" }
            }
            notes += problems
            if (try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.isEmpty == true { try? FileManager.default.removeItem(at: staging) }
            if !problems.isEmpty { return notes.joined(separator: " ") }
        }
        if !summary.failed.isEmpty || summary.notStarted > 0 { return notes.joined(separator: " ") }
        artemisExportNotes[id] = notes.joined(separator: " ")
        return nil
    }

    /// A new empty folder of LightTable's own in the temporary folder, for an export over finals.
    nonisolated static func stagingFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "LightTableArtemisExport-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
