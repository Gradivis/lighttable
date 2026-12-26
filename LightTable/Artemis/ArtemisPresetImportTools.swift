//
//  ArtemisPresetImportTools.swift
//  LightTable
//
//  MCP-LRPRESET (2026-12-18): preview_lightroom_presets (read only) and import_lightroom_presets (always one question
//  for the whole batch, orange; red when it replaces changed presets). Both read the files through the engine as
//  File › Import Lightroom Preset… does and write through the same code (LightroomPresetImport.swift). No switch of
//  its own: the import asks whatever the other switches say, as export_photos over finals does.
//

import Foundation
import LightTableKit

/// What import_lightroom_presets asked: Do It works the plan out again and writes only the files the question counted.
struct LightroomPresetOrder: Equatable {
    var paths: [URL]
    var source: String
    var replace: Bool
    /// The `.lcpreset` file names the question counted.
    var files: [String]
    /// How many of them replace a changed preset.
    var replaces: Int

    static func note(_ o: LightroomPresetImport.Outcome) -> String {
        var parts = ["\(o.written.count) imported"]
        if !o.replaced.isEmpty { parts.append("\(o.replaced.count) replaced") }
        if !o.skipped.isEmpty { parts.append("\(o.skipped.count) left out (" + o.skipped.map { "\($0.file): \($0.reason)" }.joined(separator: "; ") + ")") }
        if let report = o.report { parts.append("report: \(LightroomPresetImport.reportsFolder)/\(report.lastPathComponent)") }
        return parts.joined(separator: ", ")
    }
}

extension ArtemisTools {
    static let presetImportToolNames = ["preview_lightroom_presets", "import_lightroom_presets"]

    var presetImportTools: [Tool] {
        let properties: [String: JSON] = [
            "paths": ["type": "array", "minItems": 1, "maxItems": 100, "items": ["type": "string"],
                      "description": "Absolute paths of folders (read with every folder inside), .xmp or .lrtemplate files, or .zip preset packs."],
            "source": ["type": "string", "description": "The parent group in the Presets panel, default \"Lightroom\"; each preset goes in \"<source>/<its Lightroom group>\" (its folder when it names none)."],
        ]
        return [
            Tool(name: "preview_lightroom_presets",
                 description: "What importing Lightroom presets would do, per preset: converts cleanly or with settings dropped (each named), the group it lands in (\"<source>/<group>\": the preset's own Lightroom group, e.g. \"Lightroom/Style: Cinematic\"; with none, the first folder under the chosen one, or the chosen folder; in a zip, the folder inside it), and state: new, unchanged (already imported, same name, group and settings), changed (imported before, settings differ: replaced only with replace_changed) or repeats (same name twice in one group: left out). Also the files that could not be read, with why, brush presets (never imported) and the counts. Read only: nothing is written.",
                 inputSchema: ["type": "object", "properties": .object(properties), "required": ["paths"], "additionalProperties": false]) { [self] a in
                try only(a, ["paths", "source"])
                let plan = try await presetPlan(a)
                return .ok(Self.answer(plan))
            },
            Tool(name: "import_lightroom_presets",
                 description: "Import Lightroom presets into the Presets panel, the same reading and conversion as File › Import Lightroom Preset…: each new preset is added, unchanged ones are skipped, changed ones are replaced only when replace_changed is true. Always asks the user once for the whole batch; nothing happens until they choose Do It in LightTable, then get_request (its id) says done, with how many were imported and the report's name (a markdown report in the Presets folder's Preset Notes). Run preview_lightroom_presets first. Refused when nothing would be written.",
                 inputSchema: ["type": "object", "properties": .object(properties.merging([
                    "replace_changed": ["type": "boolean", "description": "Replace presets imported before whose settings differ now. Default false."]]) { a, _ in a }),
                               "required": ["paths"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in
                try only(a, ["paths", "source", "replace_changed"])
                let replace: Bool
                switch a["replace_changed"] {
                case nil, .null?: replace = false
                case let .bool(b)?: replace = b
                default: throw ToolError("replace_changed must be true or false.")
                }
                let plan = try await presetPlan(a)
                let writing = plan.writing(replace: replace)
                guard !writing.isEmpty else {
                    throw ToolError("Nothing to import: \(plan.count(.unchanged)) unchanged, \(plan.count(.changed)) changed"
                                    + (plan.count(.changed) > 0 ? " (replace_changed true replaces them)" : "") + ", \(plan.failed.count) could not be read. Nothing was asked.")
                }
                let order = LightroomPresetOrder(paths: plan.paths, source: plan.source, replace: replace, files: writing.map(\.file),
                                                 replaces: writing.filter { $0.state == .changed }.count)
                return try ask(Self.question(plan, order), .importLightroomPresets(order),
                               then: "After the user's Do It, get_request with this id says how many were imported.")
            },
        ]
    }

    private func presetPlan(_ a: [String: JSON]) async throws -> LightroomPresetImport.Plan {
        guard let list = a["paths"]?.arrayValue, !list.isEmpty, list.count <= 100 else { throw ToolError("paths must list 1 to 100 paths.") }
        let paths = try list.map { value -> URL in
            guard let path = value.stringValue else { throw ToolError("Each path is text.") }
            let url = try absolutePath(["path": .string(path)], "path")
            guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError("Nothing is at \(PhotoshootPlan.shown(url)) now. Nothing was read.") }
            return URL(fileURLWithPath: path)
        }
        let source = (try optionalString(a, "source") ?? LightroomPresetImport.defaultSource).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, source.count <= 60, !source.contains("/"), !Self.hasHiddenCharacters(source) else {
            throw ToolError("source is a plain name of 1 to 60 characters, with no \"/\".")
        }
        let (bridge, folder) = library.artemisPresetPlace()
        do {
            return try await LightroomPresetImport.plan(paths, source: source, bridge: bridge, folder: folder)
        } catch {
            throw ToolError("The engine could not read the presets: \(error.localizedDescription)")
        }
    }

    static func answer(_ plan: LightroomPresetImport.Plan) -> JSON {
        var groups: [String: JSON] = [:]
        for group in Set(plan.items.map(\.group)) { groups[group] = .number(Double(plan.items.filter { $0.group == group }.count)) }
        return [
            "source": .string(plan.source),
            "counts": ["presets": .number(Double(plan.items.count)), "clean": .number(Double(plan.items.filter(\.clean).count)),
                       "with_drops": .number(Double(plan.items.filter { !$0.clean }.count)), "failed": .number(Double(plan.failed.count)),
                       "new": .number(Double(plan.count(.new))), "unchanged": .number(Double(plan.count(.unchanged))),
                       "changed": .number(Double(plan.count(.changed))), "repeats": .number(Double(plan.count(.repeats))),
                       "brushes": .number(Double(plan.brushes.count))],
            "groups": .object(groups),
            "presets": .array(plan.items.map { item -> JSON in
                ["name": .string(item.name), "group": .string(item.group), "file": .string(item.source),
                 "result": .string(item.clean ? "clean" : "with_drops"), "dropped": .array(item.dropped.map(JSON.string)),
                 "approximate": .array(item.approximate.map(JSON.string)), "state": .string(item.state.rawValue)]
            }),
            "failed": .array(plan.failed.map { f -> JSON in ["file": .string(f.file), "reason": .string(f.reason)] }),
            "brushes": .array(plan.brushes.map(JSON.string)),
        ]
    }

    static func question(_ plan: LightroomPresetImport.Plan, _ order: LightroomPresetOrder) -> ArtemisAsk {
        let groups = Set(plan.items.filter { order.files.contains($0.file) }.map(\.group)).sorted()
        var facts = [ArtemisAsk.Fact("Source", plan.source),
                     ArtemisAsk.Fact("Adds", ArtemisAsk.count(order.files.count - order.replaces, "new preset"))]
        if order.replaces > 0 { facts.append(.init("Replaces", ArtemisAsk.count(order.replaces, "changed preset"))) }
        facts.append(.init("Groups", groups.prefix(12).joined(separator: ", ") + (groups.count > 12 ? " and \(groups.count - 12) more" : "")))
        facts.append(.init("Skipped", "\(plan.count(.unchanged)) unchanged, \(plan.failed.count) unreadable"))
        return ArtemisAsk(title: "Import \(ArtemisAsk.count(order.files.count, "Lightroom preset")) into Presets?", facts: facts,
                          footer: order.replaces > 0 ? "Do It writes the new presets and replaces the changed ones." : "Do It writes the new presets; nothing there is replaced.")
    }
}
