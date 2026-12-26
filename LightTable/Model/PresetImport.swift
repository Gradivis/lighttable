//
//  PresetImport.swift
//  LightTable
//
//  PRE1b: File › Import Lightroom Preset… The engine reads the files (`preset.import` over
//  lightcraft-cli, a headless run that keeps nothing): first a dry run, shown to the user with what will not carry over
//  (the engine's own `unmapped` field names; PP1: a `CameraProfile` gets the nearest LightCraft profile, listed as
//  approximate; PRE-FIX: LightroomPresetFixes fills in flat tone curves, invented sharpening
//  names and a relative Temperature the engine drops or misreads), then the real run, whose Presets come back
//  through `preset.export` and are written one file each into the Presets folder by EditPresetWriter (PRE1a), which
//  never replaces a file unless he ticked Replace for it.
//

import Foundation
import LightTableKit

struct PresetImportFailure: Equatable, Sendable {
    var file: String
    var reason: String
}

struct PresetImportPreview: Equatable, Sendable {
    struct Item: Equatable, Sendable, Identifiable {
        /// The engine's id for it in the dry run, used to find it again in the real run's export.
        var id: String
        var name: String
        var group: String
        /// The file it came from (its last path component).
        var source: String
        /// The same file in full, read again by `LightroomPresetFixes` on the real run.
        var sourceFile: URL?
        /// Lightroom fields the engine has no setting for, by their Lightroom name (CameraProfile, Look, ColorVariance...).
        var unmapped: [String]
        /// The profile the engine matched the preset's own to, by name, when there was one.
        var profile: String?
        /// PP1: what carries over only approximately (the profile a `CameraProfile` names, matched by
        /// `LightroomProfileMap`), one line each.
        var approximate: [String] = []
        /// PP1: the LightCraft profile written into the Preset for its `CameraProfile`; nil when the engine set one.
        var mappedProfile: String?
        /// A Preset file of that name is already in the folder: imported only when Replace is ticked.
        var exists: Bool
        /// An earlier preset in this import has the same name (so the same file): never imported.
        var repeatsName: Bool
    }

    struct Unmapped: Equatable, Sendable {
        var field: String
        var count: Int
    }

    var paths: [URL]
    var items: [Item]
    var failed: [PresetImportFailure]
    /// Local adjustment (brush) presets the engine found: not Presets, so not imported.
    var localPresets: [String]
    /// Already the same as another preset in this import, so the engine would not add it twice.
    var skipped: Int

    /// What will not carry over: each unmapped field and how many presets have it, most first.
    var unmappedCounts: [Unmapped] {
        var counts: [String: Int] = [:]
        for item in items { for field in Set(item.unmapped) { counts[field, default: 0] += 1 } }
        return counts.map { Unmapped(field: $0.key, count: $0.value) }.sorted { $0.count == $1.count ? $0.field < $1.field : $0.count > $1.count }
    }

    /// PP1: what carries over approximately, each kind and how many presets have it, most first.
    var approximateCounts: [Unmapped] {
        var counts: [String: Int] = [:]
        for item in items { for line in Set(item.approximate) { counts[line, default: 0] += 1 } }
        return counts.map { Unmapped(field: $0.key, count: $0.value) }.sorted { $0.count == $1.count ? $0.field < $1.field : $0.count > $1.count }
    }

    /// Ticked to start with: every preset that is new.
    var defaultChoice: Set<String> { Set(items.filter { !$0.exists && !$0.repeatsName }.map(\.id)) }
}

struct PresetImportOutcome: Equatable, Sendable {
    var written: [String] = []
    var replaced: [String] = []
    var skipped: [PresetImportFailure] = []
}

enum PresetImport {
    /// The extensions offered in the open panel: Lightroom's presets (and folders of them).
    static let fileExtensions = ["xmp", "lrtemplate"]

    /// The dry run: what `paths` would bring in, against the Presets already in `folder`. Nothing is written anywhere.
    static func preview(_ paths: [URL], bridge: EditCLIBridge, folder: URL) async throws -> PresetImportPreview {
        let answer = try await bridge.importPresets(paths, dryRun: true)
        var items: [PresetImportPreview.Item] = []
        var files = Set<String>()
        for row in answer["imported"] as? [[String: Any]] ?? [] {
            guard let id = row["id"] as? String, let name = row["name"] as? String else { continue }
            let target = EditPresetWriter.file(named: name, in: folder)
            let key = target?.lastPathComponent.lowercased() ?? name
            let repeats = !files.insert(key).inserted
            let source = URL(fileURLWithPath: row["file"] as? String ?? "")
            var item = PresetImportPreview.Item(
                id: id, name: name, group: (row["group"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? EditPresetLibrary.defaultGroup,
                source: source.lastPathComponent, sourceFile: source, unmapped: row["unmapped"] as? [String] ?? [],
                profile: (row["profile"] as? [String: Any])?["name"] as? String,
                exists: target.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
                repeatsName: repeats || target == nil)
            mapProfile(&item, engineProfile: (row["profile"] as? [String: Any])?["id"] as? String, file: source)
            if let text = LightroomPresetFixes.text(of: source) {
                let carried = LightroomPresetFixes.carried(unmapped: item.unmapped, xmp: text)
                item.unmapped.removeAll(where: carried.contains)
            }
            items.append(item)
        }
        let failed = (answer["failed"] as? [[Any]] ?? []).map { pair in
            PresetImportFailure(file: URL(fileURLWithPath: pair.first as? String ?? "").lastPathComponent, reason: pair.dropFirst().first as? String ?? "")
        }
        let local = (answer["effects"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        return PresetImportPreview(paths: paths, items: items, failed: failed, localPresets: local, skipped: answer["skipped"] as? Int ?? 0)
    }

    /// PP1: what the engine left of the preset's profile, made plain. A `Look` still unmapped names no profile (the engine
    /// resolves every named one, `profile_refs.rs`): Lightroom writes it empty when no creative profile is chosen, so
    /// nothing is lost and it is dropped. A `CameraProfile` in `LightroomProfileMap` gets the nearest LightCraft profile,
    /// listed as approximate; when the engine already set a profile from the preset's Look, that one is kept and the
    /// `CameraProfile` beneath it is listed as approximate too. Any other stays unmapped.
    static func mapProfile(_ item: inout PresetImportPreview.Item, engineProfile: String?, file: URL) {
        if item.profile == nil { item.unmapped.removeAll { $0 == "Look" } }
        guard item.unmapped.contains("CameraProfile"), let name = LightroomProfileMap.cameraProfile(inFile: file),
              let id = LightroomProfileMap.profileID(forCameraProfile: name) else { return }
        item.unmapped.removeAll { $0 == "CameraProfile" }
        if let engineProfile {
            item.approximate.append(PresetImportWords.underLook(name, look: item.profile ?? engineProfile))
        } else {
            item.mappedProfile = id
            item.approximate.append(PresetImportWords.approximate(name, as: LightroomProfileMap.names[id] ?? id))
        }
    }

    /// The real run for the ticked presets: the engine imports the same files again and exports its Presets to one file in
    /// `scratch` (removed after), and each ticked one is written into `folder` as its own `.lcpreset`. A preset that was
    /// already there is replaced only when it is ticked (which the sheet offers as Replace); one that appeared since the
    /// dry run is left, and listed.
    static func perform(_ preview: PresetImportPreview, chosen: Set<String>, bridge: EditCLIBridge, folder: URL,
                        scratch: URL = FileManager.default.temporaryDirectory) async throws -> PresetImportOutcome {
        let wanted = preview.items.filter { chosen.contains($0.id) && !$0.repeatsName }
        var outcome = PresetImportOutcome()
        guard !wanted.isEmpty else { return outcome }
        let export = scratch.appending(path: "lighttable-preset-copy-\(UUID().uuidString).lcpreset")
        defer { try? FileManager.default.removeItem(at: export) }
        _ = try await bridge.importPresets(preview.paths, dryRun: false, exportTo: export)
        guard let data = try? Data(contentsOf: export),
              let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let presets = file["presets"] as? [[String: Any]] else {
            throw RenderEngineError.other("lightcraft-cli gave no presets back")
        }
        for item in wanted {
            let match = presets.first { $0["id"] as? String == item.id }
                ?? presets.first { $0["name"] as? String == item.name && ($0["group"] as? String ?? EditPresetLibrary.defaultGroup) == item.group }
            guard let returned = match?["settings"] as? [String: Any] else {
                outcome.skipped.append(.init(file: item.name, reason: PresetImportWords.notReturned))
                continue
            }
            let settings = converted(returned, for: item)
            do {
                try EditPresetWriter.write(name: item.name, group: item.group, settings: settings, to: folder, replacing: item.exists)
                if item.exists { outcome.replaced.append(item.name) } else { outcome.written.append(item.name) }
            } catch EditPresetWriter.Failure.exists {
                outcome.skipped.append(.init(file: item.name, reason: PresetImportWords.appeared))
            } catch {
                outcome.skipped.append(.init(file: item.name, reason: error.localizedDescription))
            }
        }
        return outcome
    }

    /// The engine's settings for one preset as they are written: its profile mapped (PP1), the Adobe-like base (BASE1)
    /// and what the engine dropped or misread filled in from the file (PRE-FIX).
    static func converted(_ returned: [String: Any], for item: PresetImportPreview.Item) -> [String: Any] {
        var settings = returned
        var profile = settings["profile"] as? [String: Any] ?? [:]
        if let id = item.mappedProfile, profile["id"] == nil { profile["id"] = id }
        // BASE1 (temporary, see upstream #3992/#1371 area; drop when fixed upstream): a Lightroom preset was tuned on
        // Camera Raw's darker start, so it brings the Adobe-like base with it
        profile["standard_base"] = true
        settings["profile"] = profile
        if let text = item.sourceFile.flatMap(LightroomPresetFixes.text(of:)) {
            LightroomPresetFixes.amend(&settings, xmp: text)
        }
        return settings
    }
}

/// All wording is PLACEHOLDER for the user.
enum PresetImportWords {
    static let menuItem = "Import Lightroom Preset…"
    static let title = "Lightroom Presets"
    static let notCarried = "Will not carry over (Lightroom fields LightTable's engine has no setting for):"
    static let allCarried = "Everything in these presets carries over."
    static let approximately = "Carries over approximately (LightTable's nearest profile, not Lightroom's):"
    static let replace = "Replace"
    static let alreadyThere = "already in your Presets"
    static let repeatsName = "another preset here has the same name"
    static let local = "Brush presets, not imported:"
    static let failed = "Could not be read:"
    static let importButton = "Add to Presets"
    static let cancel = "Cancel"
    static let done = "Done"
    static let reading = "Reading the presets…"
    static let importing = "Importing…"
    static let notReturned = "the engine did not give it back"
    static let appeared = "a Preset of that name appeared since the check, so it was left"
    static let nothingFound = "No Lightroom presets were found in what was chosen."
    // LRPRESET-MENU
    static let sourceLabel = "Source:"
    static let badSource = "The source is a plain name of 1 to 60 characters, with no \u{201C}/\u{201D}."
    static let stale = "Press Return to read the presets again for this source."
    static let unchanged = "already imported, unchanged: skipped"
    static let changedReplace = "changed since it was imported: Replace?"

    static func summary(_ plan: LightroomPresetImport.Plan) -> String {
        "\(plan.items.count) preset\(plan.items.count == 1 ? "" : "s") found: \(plan.count(.new)) new, \(plan.count(.unchanged)) unchanged, "
            + "\(plan.count(.changed)) changed"
    }

    static func outcome(_ o: LightroomPresetImport.Outcome) -> String {
        outcome(PresetImportOutcome(written: o.written, replaced: o.replaced, skipped: o.skipped))
    }

    static func report(_ name: String) -> String { "Report: \(reportsFolder) › \(name)" }
    private static let reportsFolder = LightroomPresetImport.reportsFolder

    static func summary(_ preview: PresetImportPreview) -> String {
        "\(preview.items.count) preset\(preview.items.count == 1 ? "" : "s") found"
    }

    static func unmapped(_ entry: PresetImportPreview.Unmapped, of total: Int) -> String {
        "\(entry.field)\(reasons[entry.field].map { " (\($0))" } ?? ""): \(entry.count) of \(total)"
    }

    static func approximate(_ cameraProfile: String, as ours: String) -> String {
        "Profile “\(cameraProfile)” as LightTable's \(ours)"
    }

    static func underLook(_ cameraProfile: String, look: String) -> String {
        "Profile “\(cameraProfile)” under “\(look)”: only “\(look)” is used"
    }

    /// Why a field is not carried, where it is worth saying.
    static let reasons = [
        "ColorVariance": "Lightroom's Color Variance, new in October 2025: LightTable has no setting for it",
        "CameraProfile": "a profile LightTable has no stand-in for",
    ]

    static func outcome(_ o: PresetImportOutcome) -> String {
        var parts = ["\(o.written.count) imported"]
        if !o.replaced.isEmpty { parts.append("\(o.replaced.count) replaced") }
        if !o.skipped.isEmpty { parts.append("\(o.skipped.count) left out") }
        return parts.joined(separator: ", ")
    }
}

/// PRE-FIX: what the pinned engine's XMP import (LightCraft 6b3b7ea, `crs.rs`) drops or misreads in some third-party
/// presets, filled in from the preset file itself, so the engine stays unpatched. Each fix only fills what the engine
/// left empty or misread; an ordinary Lightroom-written preset comes through unchanged.
enum LightroomPresetFixes {
    static func text(of file: URL) -> String? {
        guard file.pathExtension.lowercased() == "xmp" else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    /// A `crs:` field's value, written as an attribute (either quote) or a plain element; nil when absent or empty.
    static func value(_ key: String, in text: String) -> String? {
        let forms = [#"crs:\#(key)\s*=\s*["']([^"']*)["']"#, "<crs:\(key)>([^<]*)</crs:\(key)>"]
        for form in forms {
            guard let regex = try? Regex(form), let match = text.firstMatch(of: regex),
                  let found = match.output[1].substring?.trimmingCharacters(in: .whitespacesAndNewlines), !found.isEmpty else { continue }
            return found
        }
        return nil
    }

    private static let channels = [("Red", "red"), ("Green", "green"), ("Blue", "blue")]

    /// Lightroom-style names some preset makers invent (Lightroom itself ignores them), each beside the real name the
    /// engine maps, with the control's range.
    private static let sharpening = [("SharpeningRadius", "SharpenRadius", "sharpen_radius", 0.5...3.0),
                                     ("SharpeningDetail", "SharpenDetail", "sharpen_detail", 0.0...100.0),
                                     ("SharpeningMasking", "SharpenEdgeMasking", "sharpen_masking", 0.0...100.0)]

    /// Colour grading's shadow and highlight hue and saturation: Lightroom keeps them in the SplitToning fields and
    /// renders those, so these are only duplicates when the SplitToning field is there.
    private static let gradingDuplicates = ["ColorGradeShadowHue": "SplitToningShadowHue", "ColorGradeShadowSat": "SplitToningShadowSaturation",
                                            "ColorGradeHighlightHue": "SplitToningHighlightHue", "ColorGradeHighlightSat": "SplitToningHighlightSaturation"]

    /// A curve stored as one flat `"x0, y0, x1, y1, ..."` attribute (0..255), as the engine's own points; `[]` for the
    /// straight 0,0 to 255,255 line, which is no curve. nil when it is not that form (the engine reads `rdf:Seq` itself).
    static func flatCurve(_ text: String?) -> [[String: Double]]? {
        guard let text, text.contains(",") else { return nil }
        let values = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.filter(\.isFinite)
        guard values.count >= 4, values.count % 2 == 0, values.count == text.split(separator: ",").count else { return nil }
        let points = stride(from: 0, to: values.count, by: 2).map {
            ["x": min(max(values[$0] / 255, 0), 1), "y": min(max(values[$0 + 1] / 255, 0), 1)]
        }
        return points.count == 2 && points.allSatisfy { $0["x"] == $0["y"] } ? [] : points
    }

    /// The engine's `crs::rel_to_kelvin`: the relative -100..100 scale as Kelvin, a mired shift around 6500 K.
    static func relativeToKelvin(_ r: Double) -> Double {
        1e6 / (1e6 / 6500 - min(max(r, -100), 100) * 0.8)
    }

    /// The engine's unmapped field names that these fixes carry over (or that are only duplicates), so not lost.
    static func carried(unmapped: [String], xmp text: String) -> Set<String> {
        var carried = Set<String>()
        if flatCurve(value("ToneCurvePV2012", in: text)) != nil {
            carried.formUnion(channels.map { "ToneCurvePV2012\($0.0)" })
        }
        for (name, adobe, _, _) in sharpening where value(adobe, in: text) == nil && value(name, in: text).flatMap({ Double($0) }) != nil {
            carried.insert(name)
        }
        for (field, splitToning) in gradingDuplicates where value(splitToning, in: text) != nil {
            carried.insert(field)
        }
        return carried.intersection(unmapped)
    }

    /// The engine's settings for the preset in `text`, with what it dropped or misread put right.
    static func amend(_ settings: inout [String: Any], xmp text: String) {
        // the engine's `curve()` reads only rdf:Seq items, so a flat master curve is dropped (and silently marked read)
        var curve = settings["curve"] as? [String: Any] ?? [:]
        if curve["master"] == nil, let master = flatCurve(value("ToneCurvePV2012", in: text)) {
            curve["master"] = master
            let parsed = channels.map { (flatCurve(value("ToneCurvePV2012\($0.0)", in: text)), $0.1) }
            // the engine's rule (Lightroom's): channel curves only with the master and all three
            if parsed.allSatisfy({ $0.0 != nil }) {
                for (points, channel) in parsed { curve[channel] = points }
            }
            settings["curve"] = curve
        }

        var detail = settings["detail"] as? [String: Any] ?? [:]
        for (name, adobe, path, range) in sharpening where value(adobe, in: text) == nil {
            guard let v = value(name, in: text).flatMap({ Double($0) }) else { continue }
            detail[path] = min(max(v, range.lowerBound), range.upperBound)
        }
        if !detail.isEmpty { settings["detail"] = detail }

        // a Temperature with no WhiteBalance in -100..100 is the relative scale; the engine wrote it as Kelvin, which
        // clamps to 2000 K. Written as the engine writes an IncrementalTemperature: Kelvin, no scale.
        if var wb = settings["wb"] as? [String: Any], wb["scale"] as? String == "kelvin",
           let temp = wb["temp"] as? Double, (-100...100).contains(temp), value("WhiteBalance", in: text) == nil {
            wb["temp"] = relativeToKelvin(temp)
            wb["scale"] = nil
            settings["wb"] = wb
        }
    }
}

extension PresetImport {
    /// Posted once Presets were written, so an open Presets panel lists them at once.
    static let didImport = Notification.Name("PresetImportDidImport")
}
