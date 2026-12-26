//
//  EditCLIBridge.swift
//  LightTable
//
//  S3a step 3: what the editor asks lightcraft-cli besides pictures, found by measuring 0.21.1 (one headless
//  `lightcraft-cli run --import FILE ...` takes about 50 ms, decodes no pixels and writes nothing, not even a sidecar):
//  - `develop.controls` after the import gives every control's current value, read from the photo's own sidecar: the
//    editor's base values (EditSettings.base).
//  - `develop.set control=ID value=V` for each edit, then `develop.get`, gives the merged settings as `lc:settings`
//    JSON: what a save writes. Control ids are not paths into that JSON (bw.red is bw_mix.red), so LightTable never
//    builds the JSON itself; the CLI does, and SidecarWriter writes it.
//

import Foundation
import LightTableKit

struct EditCLIBridge: Sendable {
    let cli: String
    let runner: LightCraft.Runner
    /// FIN1: LightTable's own start for a photo with no `lc:settings` (CLIUntouched); nil: the CLI's own reading of the
    /// original alone.
    let start: CLIUntouched.Start?

    init(cli: String, runner: @escaping LightCraft.Runner, start: CLIUntouched.Start? = nil) {
        self.cli = cli
        self.runner = runner
        self.start = start
    }

    /// FIN1: how every run opens a photo: `--import` of the file the CLI may read (never a sidecar's `crs:`), then, for a
    /// photo with no `lc:settings`, LightTable's own start laid over it.
    /// A whole document laid over it anyway (`started` false) needs no start.
    private func opening(_ original: URL, started: Bool = true) async -> [String] {
        var arguments = ["run", "--import", CLIUntouched.path(original).path]
        if started, CLIUntouched.opensUntouched(original), let start, let document = await start(original) {
            arguments += ["develop.merge", "settings=\(document)"]
        }
        return arguments
    }

    /// S3a step 4: the controls the panel offers, as this CLI lists them (`controls --json`, read only).
    func catalogue() async throws -> ControlCatalogue {
        let output = await runner(cli, ["controls", "--json"])
        guard output.status == 0 else { throw RenderEngineError.other(LightCraft.firstLine(output)) }
        do { return try ControlCatalogue.decode(Data(output.stdout.utf8)) } catch {
            throw RenderEngineError.other("lightcraft-cli gave no control list")
        }
    }

    /// The photo's own value of every control that is not at its default.
    func baseValues(of original: URL, catalogue: ControlCatalogue) async throws -> [String: Double] {
        let lines = try await run(await opening(original) + ["develop.controls"])
        guard let list = lines.last(where: { $0.command == "develop.controls" })?.result as? [[String: Any]] else {
            throw RenderEngineError.other("lightcraft-cli gave no control values")
        }
        var base: [String: Double] = [:]
        for entry in list {
            guard let id = entry["id"] as? String, let control = catalogue[id], let value = (entry["value"] as? NSNumber)?.doubleValue else { continue }
            if value != control.defaultValue { base[id] = value }
        }
        return base
    }

    /// The profile the photo has as opened (`profile.id` of its `develop.get`, from its sidecar).
    func baseProfile(of original: URL) async throws -> String {
        let lines = try await run(await opening(original) + ["develop.get"])
        let settings = lines.last(where: { $0.command == "develop.get" })?.result as? [String: Any]
        // S-A: the engine always writes `profile.id`, so an answer without one is a failed read (never `lc.color`).
        guard let id = (settings?["profile"] as? [String: Any])?["id"] as? String else { throw RenderEngineError.other(EditWords.profileUnknown) }
        return id
    }

    /// The engine's own profile list (`profiles.list`, in its order and groups).
    func profiles() async throws -> [ProfileChoice] {
        let lines = try await run(["run", "profiles.list"])
        guard let list = lines.last(where: { $0.command == "profiles.list" })?.result as? [[String: Any]] else {
            throw RenderEngineError.other("lightcraft-cli gave no profile list")
        }
        return ProfileChoice.decode(list)
    }

    /// CURVE1: the photo's settings document as the CLI reads it from its sidecar (`develop.get`), compact with sorted keys.
    func document(of original: URL) async throws -> String {
        let lines = try await run(await opening(original) + ["develop.get"])
        return try Self.text(lines.last(where: { $0.command == "develop.get" })?.result)
    }

    /// The photo's settings with `document` laid over its own (when one is named), `profile` picked (when one was) and
    /// `overrides` applied, as `lc:settings` JSON text, compact with sorted keys. The order is the embedded engine's:
    /// document, profile, then the controls, so a Profile Amount edit lands on the picked profile.
    func settings(of original: URL, overrides: [String: Double], profile: String? = nil, document: String? = nil,
                  catalogue: ControlCatalogue) async throws -> String {
        let arguments = try await begin(original, overrides: overrides, profile: profile, document: document, catalogue: catalogue) + ["develop.get"]
        return try Self.text(try await run(arguments).last(where: { $0.command == "develop.get" })?.result)
    }

    /// CURVE1: the settings document and every control's value for these edits, as the embedded engine's `develop` gives
    /// them with no command. `develop.merge` of a whole `develop.get` document replaces every setting the CLI read from
    /// the sidecar (point curves, treatment, profile, white balance included), as the embedded engine's replace does.
    func developed(of original: URL, overrides: [String: Double], profile: String? = nil, document: String? = nil,
                   catalogue: ControlCatalogue) async throws -> EditSession.Developed {
        var arguments = try await begin(original, overrides: overrides, profile: profile, document: document, catalogue: catalogue)
        arguments += ["develop.get", "develop.controls"]
        return try developed(try await run(arguments), catalogue: catalogue)
    }

    /// Presets slice, CURVE1: the settings document and every control's value once the preset `id` in `file` is applied
    /// at `amount` percent to the photo with `document`, `profile` and `overrides` laid over its own settings. The
    /// document carries what no control does (treatment, profile, point curves, `wb.scale`). One headless run that
    /// imports the file for this run only and writes nothing (neither a sidecar nor LightCraft's library).
    func presetValues(of original: URL, overrides: [String: Double], profile: String? = nil, document: String? = nil, file: URL, id: String,
                      amount: Int, catalogue: ControlCatalogue) async throws -> EditSession.Developed {
        var arguments = try await begin(original, overrides: overrides, profile: profile, document: document, catalogue: catalogue)
        guard let paths = try? JSONSerialization.data(withJSONObject: [file.path]), let list = String(data: paths, encoding: .utf8) else {
            throw RenderEngineError.other("the preset's path can't be passed to lightcraft-cli")
        }
        arguments += ["preset.import", "paths=\(list)", "preset.apply", "id=\(id)", "amount=\(min(max(amount, 0), 200))", "develop.get", "develop.controls"]
        return try developed(try await run(arguments), catalogue: catalogue)
    }

    private func begin(_ original: URL, overrides: [String: Double], profile: String?, document: String?,
                       catalogue: ControlCatalogue) async throws -> [String] {
        var arguments = await opening(original, started: document == nil)
        if let document {
            guard (try? JSONSerialization.jsonObject(with: Data(document.utf8))) is [String: Any] else { throw RenderEngineError.badSettings(document) }
            arguments += ["develop.merge", "settings=\(document)"]
        }
        if let profile { arguments += ["develop.profile", "id=\(profile)"] }
        for id in overrides.keys.sorted() {
            guard let control = catalogue[id], let value = overrides[id] else { continue }
            arguments += ["develop.set", "control=\(id)", "value=\(control.text(value))"]
        }
        return arguments
    }

    private func developed(_ lines: [Line], catalogue: ControlCatalogue) throws -> EditSession.Developed {
        let document = try Self.text(lines.last(where: { $0.command == "develop.get" })?.result)
        guard let list = lines.last(where: { $0.command == "develop.controls" })?.result as? [[String: Any]] else {
            throw RenderEngineError.other("lightcraft-cli gave no control values")
        }
        var values: [String: Double] = [:]
        for entry in list {
            if let key = entry["id"] as? String, catalogue[key] != nil, let value = (entry["value"] as? NSNumber)?.doubleValue { values[key] = value }
        }
        return EditSession.Developed(document: document, controls: values)
    }

    private static func text(_ result: Any?) throws -> String {
        guard let object = result as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            throw RenderEngineError.other("lightcraft-cli gave no settings")
        }
        return text
    }

    /// PRE1b: the engine's `preset.import` over `paths` in one headless run, which opens no library and so keeps nothing.
    /// With `dryRun` it answers what would come in; otherwise `exportTo` is given every Preset it imported, by
    /// `preset.export`, as one `.lcpreset` file (the engine's own format, read back by `PresetImport`).
    func importPresets(_ paths: [URL], dryRun: Bool, exportTo: URL? = nil) async throws -> [String: Any] {
        var arguments = ["run", "preset.import", "paths=\(try Self.list(paths))"]
        if dryRun { arguments.append("dryRun=true") }
        if let exportTo { arguments += ["preset.export", "path=\(exportTo.path)"] }
        let lines = try await run(arguments)
        guard let result = lines.first(where: { $0.command == "preset.import" })?.result as? [String: Any] else {
            throw RenderEngineError.other("lightcraft-cli gave no answer")
        }
        return result
    }

    /// PRE1b: the engine's `profile.import` over `paths` in one headless run (no library: nothing copied or kept), so a
    /// LUT is checked and named the engine's way before LightTable copies it into its own folder.
    func importProfiles(_ paths: [URL]) async throws -> [String: Any] {
        let lines = try await run(["run", "profile.import", "paths=\(try Self.list(paths))"])
        guard let result = lines.first(where: { $0.command == "profile.import" })?.result as? [String: Any] else {
            throw RenderEngineError.other("lightcraft-cli gave no answer")
        }
        return result
    }

    private static func list(_ paths: [URL]) throws -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: paths.map(\.path), options: [.withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            throw RenderEngineError.other("the files can't be passed to lightcraft-cli")
        }
        return text
    }

    private struct Line {
        var command: String
        var result: Any?
    }

    /// One JSON line per command; a failed command, or a failing exit status, throws the CLI's own words.
    private func run(_ arguments: [String]) async throws -> [Line] {
        let output = await runner(cli, arguments)
        var lines: [Line] = []
        for text in output.stdout.split(separator: "\n") {
            guard let data = text.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let command = json["command"] as? String else { continue }
            if json["ok"] as? Bool == false {
                throw RenderEngineError.other((json["error"] as? String) ?? "lightcraft-cli: \(command) failed")
            }
            lines.append(Line(command: command, result: json["result"]))
        }
        guard output.status == 0 else { throw RenderEngineError.other(LightCraft.firstLine(output)) }
        return lines
    }
}
