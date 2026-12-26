//
//  EditCopyPaste.swift
//  LightTable
//
//  FB3: Copy Settings and Paste Settings, as Lightroom Classic. Copy takes a snapshot of the photo's
//  edits and the groups ticked; Paste lays only those groups over another photo's edits as one undo step. A group is
//  catalogue sections (the controls) plus the settings document's top-level keys (what the engine keeps outside any
//  control: point curves, the crop rectangle, spots, masks).
//

import Foundation
import LightTableKit
import Observation
import os

/// One tickable group of Copy Settings.
struct EditCopyGroup: Equatable, Sendable, Identifiable {
    let id: String
    let label: String
    /// Catalogue sections whose controls the group carries.
    let sections: [String]
    /// Top-level keys of the engine's settings document the group carries (embedded engine only).
    let documentKeys: [String]
    let onByDefault: Bool

    /// Unavailable where either photo has no document (the CLI path): nothing but document keys, or the crop, whose
    /// rectangle is only in the document (its Angle alone, without the rectangle, would not be the source's crop).
    var needsDocument: Bool { sections.isEmpty || id == "geometry" }
}

enum EditCopyGroups {
    /// G1c: Film Grain (LightTable's own, `lt:grain`) is pasted and saved in presets with this group.
    static let grainGroup = "vignetteGrain"

    /// The groups in the order the sheet lists them. Every section of the 0.21.1 catalogue is in exactly one; a section
    /// a later engine adds is given a group of its own by `groups(for:)`. Document keys never copied: `version`, `process`,
    /// `orientation` (a turn of the whole photo) and `disabled_sections`.
    static let known: [EditCopyGroup] = [
        .init(id: "profile", label: "Treatment and profile", sections: ["profile"], documentKeys: ["profile", "treatment"], onByDefault: true),
        .init(id: "color", label: "White balance and colour", sections: ["color"], documentKeys: ["wb", "color"], onByDefault: true),
        .init(id: "light", label: "Basic tone", sections: ["light"], documentKeys: ["light", "hdr"], onByDefault: true),
        .init(id: "effects", label: "Presence", sections: ["effects"], documentKeys: ["effects"], onByDefault: true),
        .init(id: "curve", label: "Tone curve", sections: ["curve"], documentKeys: ["curve"], onByDefault: true),
        .init(id: "mixer", label: "Colour mixer", sections: ["mixer"], documentKeys: ["mixer", "point_colors"], onByDefault: true),
        .init(id: "bwMix", label: "Black and white mix", sections: ["bwMix"], documentKeys: ["bw_mix"], onByDefault: true),
        .init(id: "grading", label: "Colour grading", sections: ["grading"], documentKeys: ["grading"], onByDefault: true),
        .init(id: "detail", label: "Detail and Denoise", sections: ["detail"], documentKeys: ["detail", "enhance"], onByDefault: true),
        .init(id: "vignetteGrain", label: "Vignette and grain", sections: ["vignette", "grain"], documentKeys: ["vignette", "grain"], onByDefault: true),
        .init(id: "optics", label: "Lens corrections", sections: ["optics"], documentKeys: ["optics"], onByDefault: true),
        .init(id: "lensBlur", label: "Lens blur", sections: ["lensBlur"], documentKeys: ["lens_blur"], onByDefault: true),
        .init(id: "calibration", label: "Calibration", sections: ["calibration"], documentKeys: ["calibration"], onByDefault: true),
        .init(id: "geometry", label: "Crop and geometry", sections: ["geometry"], documentKeys: ["geometry", "crop"], onByDefault: false),
        .init(id: "healing", label: "Spots and red eye", sections: [], documentKeys: ["spots", "red_eye"], onByDefault: false),
        .init(id: "masks", label: "Masks", sections: [], documentKeys: ["masks"], onByDefault: false),
    ]

    /// The groups for this catalogue: every known one (each also carries document keys, which mean something whatever
    /// controls the catalogue lists), then one group, ticked by default, for each section no known group names.
    static func groups(for catalogue: ControlCatalogue) -> [EditCopyGroup] {
        let named = Set(known.flatMap(\.sections))
        let extra = catalogue.sections.filter { !named.contains($0) }.map {
            EditCopyGroup(id: $0, label: $0, sections: [$0], documentKeys: [], onByDefault: true)
        }
        return known + extra
    }

    static func defaultSelection(_ groups: [EditCopyGroup]) -> Set<String> { Set(groups.filter(\.onByDefault).map(\.id)) }

    static func controlIDs(of ids: Set<String>, groups: [EditCopyGroup], in catalogue: ControlCatalogue) -> [String] {
        let sections = Set(groups.filter { ids.contains($0.id) }.flatMap(\.sections))
        return catalogue.controls.filter { sections.contains($0.section) }.map(\.id)
    }

    static func documentKeys(of ids: Set<String>, groups: [EditCopyGroup]) -> [String] {
        groups.filter { ids.contains($0.id) }.flatMap(\.documentKeys)
    }

    // MARK: The last ticks (preferences.json `ui`)

    static let preferencesKey = "copySettingsGroups"

    /// `id:1,id:0,...`: every group's tick, so a group a later build adds is given its own default rather than read as off.
    static func text(of selection: Set<String>, groups: [EditCopyGroup]) -> String {
        groups.map { "\($0.id):\(selection.contains($0.id) ? 1 : 0)" }.joined(separator: ",")
    }

    /// The stored ticks over the defaults; an id this build does not know is ignored, a group the text lacks keeps its default.
    static func selection(from text: String?, groups: [EditCopyGroup], defaults: Set<String>? = nil) -> Set<String> {
        var selection = defaults ?? defaultSelection(groups)
        let known = Set(groups.map(\.id))
        for pair in (text ?? "").split(separator: ",") {
            let parts = pair.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, known.contains(parts[0]) else { continue }
            if parts[1] == "1" { selection.insert(parts[0]) } else if parts[1] == "0" { selection.remove(parts[0]) }
        }
        return selection
    }

    /// PRE1a: Save as Preset's ticks, kept apart from Copy Settings' (same text, its own defaults).
    static let presetPreferencesKey = "savePresetGroups"

    /// SP-SAVE: the groups Save Current Edit as Preset leaves unticked until changed, as Lightroom's New Preset does:
    /// what belongs to this photo alone (its lens, its depth, its framing, its repairs and masks). Everything else,
    /// a group a later engine adds included, is ticked.
    static let presetOffByDefault: Set<String> = ["optics", "lensBlur", "geometry", "healing", "masks"]

    static func presetDefaultSelection(_ groups: [EditCopyGroup]) -> Set<String> {
        Set(groups.map(\.id)).subtracting(presetOffByDefault)
    }

    static func load(groups: [EditCopyGroup], from store: PreferencesStore, key: String = preferencesKey) -> Set<String> {
        let defaults = key == presetPreferencesKey ? presetDefaultSelection(groups) : nil
        return selection(from: UISettings.string(key, in: store), groups: groups, defaults: defaults)
    }

    static func save(_ selection: Set<String>, groups: [EditCopyGroup], to store: PreferencesStore, key: String = preferencesKey) {
        store.setUI(text(of: selection, groups: groups), forKey: key)
    }

    // MARK: Paste

    /// `target` with each of `keys` replaced by `source`'s, or removed where `source` has none (the engine leaves a
    /// default out, so a group at its default on the source resets it on the target). nil when either can't be read.
    static func pastedDocument(_ source: String, over target: String, keys: [String]) -> String? {
        guard let from = object(source), var result = object(target) else { return nil }
        let ownDepthMap = (result[lensBlur] as? [String: Any])?[depthMap]
        for key in keys { result[key] = from[key] }
        if keys.contains(lensBlur), var blur = result[lensBlur] as? [String: Any] {
            blur[depthMap] = ownDepthMap
            result[lensBlur] = blur
        }
        return EditState.canonical(result)
    }

    /// 207-A: `target` with Classic Denoise (`enhance.denoise`, `enhance.denoise_on`) as `source` has it; the rest of
    /// `enhance` (raw details, super resolution) stays the target's. nil when either can't be read.
    static func pastedClassicDenoise(_ source: String, over target: String) -> String? {
        guard let from = object(source), var result = object(target) else { return nil }
        let theirs = from[enhance] as? [String: Any] ?? [:]
        var ours = result[enhance] as? [String: Any] ?? [:]
        for key in ["denoise", "denoise_on"] { ours[key] = theirs[key] }
        result[enhance] = ours.isEmpty ? nil : ours
        return EditState.canonical(result)
    }

    private static let enhance = "enhance"

    /// The stored depth map (`lens_blur.depth_map`) is made from one photo's pixels: as the engine's own copy and presets
    /// (`to_json_for_merge`), it is never carried to another photo nor cleared on it.
    private static let lensBlur = "lens_blur"
    private static let depthMap = "depth_map"

    /// PRE1a: a preset's `settings` from a developed document: the keys of the ticked groups that it holds, as the
    /// engine's own `extract_groups` takes them (a group at its default is left out, as the engine leaves it out).
    /// DF1: never AI Defringe's switch or Amount. SP-SAVE: a white balance left As Shot is saved as the mode alone: its
    /// numbers are this photo's own as-shot white (the engine renders the mode, not them), and another photo has its own.
    static func presetSettings(_ document: String, keys: [String]) -> [String: Any]? {
        guard let from = object(document) else { return nil }
        var settings: [String: Any] = [:]
        for key in keys { if let value = from[key] { settings[key] = value } }
        if let wb = settings["wb"] as? [String: Any], wb["mode"] as? String == asShot { settings["wb"] = ["mode": asShot] }
        if var blur = settings[lensBlur] as? [String: Any] {
            blur[depthMap] = nil
            settings[lensBlur] = blur
        }
        return AIDefringe.withoutAIDefringe(settings)
    }

    /// The engine's name for As Shot white balance (`WbMode::AsShot`, camelCase).
    static let asShot = "asShot"

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}

/// What Copy Settings took: every control's value on the source, its profile, its whole developed document, the groups
/// ticked. In memory only (never the system pasteboard); the last copy stays until the app quits.
struct EditClipboard: Equatable, Sendable {
    var values: [String: Double]
    /// The source's profile; nil when it is unknown (then the profile is not pasted).
    var profile: String?
    /// The engine's document with the source's edits folded in; nil on the CLI path.
    var document: String?
    var superDenoise: SuperDenoiseSettings?
    /// G1c: the source's Film Grain (nil: none). Its seed is never pasted (`GrainSettings.pasted(over:)`).
    var grain: GrainSettings?
    /// The source's Film Grain could not be read: nothing of it is pasted.
    var grainLocked = false
    var groups: Set<String>
    /// Groups this source can't give: those needing a document when it has none, the crop when the source's own crop
    /// is refused (a Lightroom crop the engine reads wrongly, #2687). The sheet shows them unticked and disabled.
    var unavailable: Set<String> = []
    /// 207-A (Match to This Frame): Classic Denoise (`enhance.denoise` and its switch) goes with it even with Detail
    /// unticked, and only that of Detail; never onto a photo with Neural Denoise on (one denoise at a time).
    var classicDenoise = false
    /// HIGHLIGHTS-MENU: the highlights the source is drawn with, so they hold on a photo of another process. nil for a
    /// source that has no such choice.
    var highlights: HighlightsLook?

    /// The groups that go onto a target: the ticked ones, less any needing a document when the target has none.
    func pastable(_ groups: [EditCopyGroup], targetHasDocument: Bool) -> Set<String> {
        let usable = self.groups.subtracting(unavailable)
        guard !targetHasDocument || document == nil else { return usable }
        return usable.subtracting(groups.filter(\.needsDocument).map(\.id))
    }
}

extension EditSettings {
    /// These edits with every control of the ticked groups set to the clipboard's value (its default when the clipboard
    /// has none), and the profile when that group is ticked. Unticked groups are left exactly as they are.
    func pasting(_ clip: EditClipboard, ticked: Set<String>, groups: [EditCopyGroup], in catalogue: ControlCatalogue) -> EditSettings {
        var result = self
        for id in EditCopyGroups.controlIDs(of: ticked, groups: groups, in: catalogue) {
            guard let control = catalogue[id] else { continue }
            result.set(control, to: clip.values[id] ?? control.defaultValue)
        }
        if ticked.contains("profile"), let profile = clip.profile { result.setProfile(profile) }
        return result
    }
}

/// The copied settings and the ticks, shared by every loupe for the life of the app.
@MainActor
@Observable
final class EditCopyPaste {
    static let shared = EditCopyPaste()

    private(set) var clipboard: EditClipboard?
    @ObservationIgnored private let store: PreferencesStore

    init(store: PreferencesStore = .shared) { self.store = store }

    var canPaste: Bool { clipboard != nil }

    /// The ticks the sheet opens with: the last ones kept, an unavailable group shown unticked.
    func lastSelection(_ groups: [EditCopyGroup], unavailable: Set<String> = []) -> Set<String> {
        EditCopyGroups.load(groups: groups, from: store).subtracting(unavailable)
    }

    /// The sheet's Copy: keeps the snapshot (taken when ⇧⌘C was pressed) with these ticks, and the ticks for next time.
    /// The ticks of groups this source could not give are kept as they were, so one photo on the CLI path does not untick them.
    func copy(_ snapshot: EditClipboard, ticked selection: Set<String>, groups: [EditCopyGroup]) {
        var kept = snapshot
        kept.groups = selection.subtracting(snapshot.unavailable)
        clipboard = kept
        let remembered = kept.groups.union(EditCopyGroups.load(groups: groups, from: store).intersection(snapshot.unavailable))
        EditCopyGroups.save(remembered, groups: groups, to: store)
    }

    /// PASTE-LOG: a short line while the last paste was dropped, shown without blocking; cleared by the next paste.
    private(set) var dropNote: String?

    func dismissDropNote() { dropNote = nil }

    /// ⇧⌘V: the copied groups onto this photo, one undo step. PASTE-LOG: every outcome is logged, a drop also noted.
    @discardableResult
    func paste(into session: EditSession) async throws -> Bool {
        let target = session.original.lastPathComponent
        guard let clipboard else {
            report(.dropped(PasteWords.nothingCopied), target: target, groups: [])
            return false
        }
        do {
            let changed = try await session.paste(clipboard)
            report(changed ? .applied : session.lastPasteDrop.map(PasteLog.Outcome.dropped) ?? .unchanged, target: target, groups: clipboard.groups)
            return changed
        } catch {
            report(.dropped(error.localizedDescription), target: target, groups: clipboard.groups)
            throw error
        }
    }

    func report(_ outcome: PasteLog.Outcome, target: String, groups: Set<String>) {
        PasteLog.record(outcome, target: target, groups: groups)
        if case let .dropped(reason) = outcome {
            dropNote = PasteLog.note(reason)
            EditFlowLog.log.notice("paste onto \(target, privacy: .public) not applied: \(reason, privacy: .public)")
        } else { dropNote = nil }
    }
}

/// PASTE-LOG: why a paste did not apply, in the words the note and the log use.
enum PasteWords {
    static let nothingCopied = "nothing is copied"
    static let unreadable = "the copied settings couldn't be laid over this photo's"
    static let closed = "the photo was closed while the paste was worked out"
    static let editLanded = "another edit landed while the paste was worked out"
    static let stillOpening = "the photo was still opening"
}

/// PASTE-LOG: every paste's outcome (target photo, groups, applied, unchanged or why it was dropped) in the unified log,
/// category `Paste`: `log stream --predicate 'subsystem BEGINSWITH "com.hyperhumans.lighttable" AND category == "Paste"'`.
enum PasteLog {
    enum Outcome: Equatable {
        case applied, unchanged
        case dropped(String)
    }

    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.hyperhumans.lighttable", category: "Paste")

    static func line(_ outcome: Outcome, target: String, groups: Set<String>, batch: Bool = false) -> String {
        let head = "\(batch ? "batch " : "")paste onto \(target) [\(groups.sorted().joined(separator: ", "))]"
        switch outcome {
        case .applied: return head + ": applied"
        case .unchanged: return head + ": nothing changed"
        case let .dropped(reason): return head + ": dropped, " + reason
        }
    }

    static func note(_ reason: String) -> String { "Paste Settings didn't apply: \(reason). Paste again." }

    static func record(_ outcome: Outcome, target: String, groups: Set<String>, batch: Bool = false) {
        let text = line(outcome, target: target, groups: groups, batch: batch)
        log.notice("\(text, privacy: .public)")
    }
}
