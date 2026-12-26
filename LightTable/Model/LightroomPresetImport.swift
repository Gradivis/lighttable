//
//  LightroomPresetImport.swift
//  LightTable
//
//  MCP-LRPRESET (2026-12-18): Lightroom presets in bulk, from folders (recursive), files, .lrtemplate or zipped packs,
//  each into the group "<source>/<its Lightroom group>" (its folder when it names none; nested under <source> in the
//  Presets panel). The engine reads the files
//  as File › Import Lightroom Preset… has it read them (PresetImport.preview, then a headless real run whose Presets
//  come back through `preset.export`), each converted as the menu converts it (PresetImport.converted, with
//  LightroomPresetFixes) and written by EditPresetWriter. Repeatable: each preset is new, unchanged (its file there
//  holds the same name, group and settings) or changed, and a changed one is replaced only when asked. Each run that
//  writes leaves a markdown report in the Presets folder's Preset Notes, never over an earlier one.
//  docs/LIGHTROOM-PRESET-IMPORT.md is the procedure.
//

import Foundation
import LightTableKit

enum LightroomPresetImport {
    static let defaultSource = "Lightroom"
    static let reportsFolder = "Preset Notes"

    /// The one group rule: a parent per source, the preset's folder under it. The panel nests on the "/".
    static func group(source: String, folder: String) -> String { "\(source)/\(folder)" }

    /// The preset's sub-group: its own Lightroom Group (`crs:Group`, as the engine reads it; in a zip the folder inside
    /// it when the preset names none), a "/" in it made "-" so it nests one level only. With no Group: the first folder
    /// under the chosen folder it was found in, the chosen folder itself when it sits directly in it, its own folder
    /// when the file itself was chosen, or a zip's name.
    static func folderName(of file: URL, engineGroup: String, roots: [URL]) -> String {
        let named = engineGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        if !["", "Imported Presets", EditPresetLibrary.defaultGroup].contains(named) {
            return named.replacingOccurrences(of: "/", with: "-")
        }
        if file.pathExtension.lowercased() == "zip" { return file.deletingPathExtension().lastPathComponent }
        let parts = file.standardizedFileURL.pathComponents
        for root in roots {
            let base = root.standardizedFileURL.pathComponents
            guard parts.count > base.count, Array(parts.prefix(base.count)) == base else { continue }
            return parts.count == base.count + 1 ? root.lastPathComponent : parts[base.count]
        }
        return file.deletingLastPathComponent().lastPathComponent
    }

    /// The file a preset goes to, named with its group so one name in two groups is two files.
    static func fileName(group: String, name: String) -> String {
        "\(group.replacingOccurrences(of: "/", with: " - ")) - \(name)"
    }

    enum State: String { case new, unchanged, changed, repeats }

    struct Item {
        var name: String
        var group: String
        /// The Lightroom file it came from (its last path component).
        var source: String
        var dropped: [String]
        var approximate: [String]
        var state: State
        /// The `.lcpreset` it is (or would be) written to, its last path component.
        var file: String
        /// The converted settings; nil when the engine did not give it back.
        var settings: [String: Any]?
        var clean: Bool { dropped.isEmpty }
    }

    struct Plan {
        var source: String
        var paths: [URL]
        var items: [Item]
        var failed: [PresetImportFailure]
        /// Brush (local adjustment) presets: not presets, never imported.
        var brushes: [String]

        func count(_ state: State) -> Int { items.filter { $0.state == state }.count }
        /// What an import would write: each new one, and each changed one only with `replace`.
        func writing(replace: Bool) -> [Item] { items.filter { $0.state == .new || (replace && $0.state == .changed) } }
    }

    struct Outcome: Equatable {
        var written: [String] = []
        var replaced: [String] = []
        var skipped: [PresetImportFailure] = []
        var report: URL?
    }

    /// Reads `paths` and says what each preset would be. Writes nothing in `folder`; the engine's export goes to a file
    /// in `scratch`, removed after.
    static func plan(_ paths: [URL], source: String, bridge: EditCLIBridge, folder: URL,
                     scratch: URL = FileManager.default.temporaryDirectory) async throws -> Plan {
        let preview = try await PresetImport.preview(paths, bridge: bridge, folder: folder)
        var plan = Plan(source: source, paths: paths, items: [], failed: preview.failed, brushes: preview.localPresets)
        guard !preview.items.isEmpty else { return plan }
        let export = scratch.appending(path: "lighttable-lrpreset-\(UUID().uuidString).lcpreset")
        defer { try? FileManager.default.removeItem(at: export) }
        _ = try await bridge.importPresets(paths, dryRun: false, exportTo: export)
        let returned = (try? Data(contentsOf: export))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["presets"] as? [[String: Any]] ?? []
        var files = Set<String>()
        for item in preview.items {
            let match = returned.first { $0["id"] as? String == item.id }
                ?? returned.first { $0["name"] as? String == item.name && ($0["group"] as? String ?? EditPresetLibrary.defaultGroup) == item.group }
            let group = Self.group(source: source, folder: folderName(of: item.sourceFile ?? URL(fileURLWithPath: item.source), engineGroup: item.group, roots: paths))
            let name = fileName(group: group, name: item.name)
            let target = EditPresetWriter.file(named: name, in: folder)
            let settings = (match?["settings"] as? [String: Any]).map { PresetImport.converted($0, for: item) }
            var state = State.new
            if target == nil || !files.insert(target!.lastPathComponent.lowercased()).inserted {
                state = .repeats
            } else if let target, FileManager.default.fileExists(atPath: target.path) {
                state = same(target, name: item.name, group: group, settings: settings) ? .unchanged : .changed
            }
            plan.items.append(Item(name: item.name, group: group, source: item.source, dropped: item.unmapped, approximate: item.approximate,
                                   state: state, file: target?.lastPathComponent ?? name, settings: settings))
        }
        return plan
    }

    /// Whether the preset file there already holds this preset: the same name, group and settings.
    static func same(_ file: URL, name: String, group: String, settings: [String: Any]?) -> Bool {
        guard let settings, let data = try? Data(contentsOf: file),
              let preset = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["presets"] as? [[String: Any]],
              preset.count == 1, let there = preset[0]["settings"] as? [String: Any] else { return false }
        return preset[0]["name"] as? String == name && preset[0]["group"] as? String == group
            && EditState.canonical(there) != nil && EditState.canonical(there) == EditState.canonical(settings)
    }

    /// Writes what `plan` would write, the ones named in `only` (file names; nil: all), a changed one only with `replace`;
    /// never over a file that appeared since the plan. Then the report.
    static func run(_ plan: Plan, replace: Bool, only: Set<String>? = nil, folder: URL, now: Date = .now) -> Outcome {
        var outcome = Outcome()
        for item in plan.writing(replace: replace) where only?.contains(item.file) ?? true {
            guard let settings = item.settings else {
                outcome.skipped.append(.init(file: item.name, reason: PresetImportWords.notReturned))
                continue
            }
            do {
                try EditPresetWriter.write(name: item.name, group: item.group, settings: settings, to: folder,
                                           replacing: item.state == .changed, fileName: (item.file as NSString).deletingPathExtension)
                if item.state == .changed { outcome.replaced.append(item.name) } else { outcome.written.append(item.name) }
            } catch EditPresetWriter.Failure.exists {
                outcome.skipped.append(.init(file: item.name, reason: PresetImportWords.appeared))
            } catch {
                outcome.skipped.append(.init(file: item.name, reason: error.localizedDescription))
            }
        }
        outcome.report = try? saveReport(report(plan, outcome, replace: replace, now: now), in: folder, source: plan.source, now: now)
        return outcome
    }

    // MARK: The report

    static func report(_ plan: Plan, _ outcome: Outcome?, replace: Bool, now: Date = .now) -> String {
        let clean = plan.items.filter(\.clean)
        var lines = ["# \(plan.source) presets, \(stamp(now, "yyyy-MM-dd HH:mm"))", "",
                     "From: " + plan.paths.map(\.lastPathComponent).joined(separator: ", "), "",
                     "- Presets found: \(plan.items.count)",
                     "- New: \(plan.count(.new)), unchanged: \(plan.count(.unchanged)), changed: \(plan.count(.changed))"
                        + (replace ? " (replaced)" : " (left as they were)") + ", same name twice: \(plan.count(.repeats))",
                     "- Converted cleanly: \(clean.count), with settings dropped: \(plan.items.count - clean.count)",
                     "- Could not be read: \(plan.failed.count)"]
        if !plan.brushes.isEmpty { lines.append("- Brush presets, not imported: \(plan.brushes.count)") }
        if let outcome {
            lines.append("- Written: \(outcome.written.count), replaced: \(outcome.replaced.count), left out: \(outcome.skipped.count)")
        }
        for group in Set(plan.items.map(\.group)).sorted() {
            lines += ["", "## \(group)", ""]
            for item in plan.items where item.group == group {
                var line = "- \(item.name) (\(item.source)): \(item.state.rawValue), "
                line += item.clean ? "converted cleanly" : "dropped " + item.dropped.joined(separator: ", ")
                if !item.approximate.isEmpty { line += "; approximately: " + item.approximate.joined(separator: "; ") }
                lines.append(line)
            }
        }
        if !plan.failed.isEmpty { lines += ["", "## Could not be read", ""] + plan.failed.map { "- \($0.file): \($0.reason)" } }
        if let skipped = outcome?.skipped, !skipped.isEmpty { lines += ["", "## Left out", ""] + skipped.map { "- \($0.file): \($0.reason)" } }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A new file in `<folder>/Preset Notes`, numbered when the name is taken; never over another.
    static func saveReport(_ text: String, in folder: URL, source: String, now: Date) throws -> URL {
        let reports = folder.appending(path: reportsFolder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let stem = "\(source.replacingOccurrences(of: ":", with: "-")) presets \(stamp(now, "yyyy-MM-dd HHmm"))"
        for number in 1...999 {
            let target = reports.appending(path: (number == 1 ? stem : "\(stem) \(number)") + ".md")
            do {
                try Data(text.utf8).write(to: target, options: .withoutOverwriting)
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func stamp(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
