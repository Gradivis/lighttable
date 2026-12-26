//
//  EditHistorySteps.swift
//  LightTable
//
//  H1: the History panel's rows. Each step of the edit history (UndoHistory.steps) gets a short label from what changed
//  since the step before it: a command the engine made (crop, healing, masks) by what it touched in the settings
//  document, else the one control moved (by its catalogue label), else "Several adjustments". Newest first for display;
//  the step the photo is at is marked, and the ones redo would bring are marked as later.
//

import Foundation
import LightTableKit

enum HistoryWords {
    static let title = "History"
    /// The permanent line under the title, as Edit's.
    static let hint = "Click a step to go back to it"
    static let empty = "No edits yet"
    static let opened = "Start"
    static let edit = "Edit"
    static let crop = "Crop"
    static let healing = "Healing"
    static let masks = "Masks"
    static let redEye = "Red Eye"
    static let neural = "Neural brush"
    static let profile = "Profile"
    static let adjustment = "Adjustment"
    static let several = "Several adjustments"
    /// HIST2: the saved history's own steps.
    static let original = "Original"
    static let beforeHistory = "Before history"
    static let resetToOriginal = "Reset to Original"
    static let changedInLightroom = "Changed in Lightroom"
    static let changedOutside = "Changed outside LightTable"
    static let neuralDenoise = "Neural Denoise"
    /// G1c: a step that changed Film Grain (placeholder name, as the row's).
    static let filmGrain = "Film Grain"
    static let openHelp = "Show the edit history"
    static let closeHelp = "Back to the Develop panels"
    /// HIST2c: the ask before going back past a step another app made (once per photo while LightTable is open).
    static let outsideTitle = "Go back past a change made outside LightTable?"
    static let outsideMessage = "Lightroom or another app changed this photo after that step. Going back writes LightTable's earlier "
        + "settings to the sidecar; Lightroom's own settings are kept. You won't be asked again for this photo until LightTable is quit."
    static let outsideGoBack = "Go Back"
    static let originalHelp = "Go back to the untouched RAW; every later step stays for Redo"
    /// LENS1b: the step the one-time lens migration adds to each photo it switches on.
    static let lensCorrectionOn = "Lens correction on"

    /// The fixed lines added by HIST2c, for the vocabulary check.
    static let hist2cAll = [original, beforeHistory, resetToOriginal, changedInLightroom, changedOutside, neuralDenoise, outsideTitle,
                            outsideMessage, outsideGoBack, originalHelp, lensCorrectionOn, EditHistoryFile.newerWords, EditHistoryFile.unreadableWords]

    static func accessibility(_ step: HistoryStep) -> String {
        let place = switch step.place {
        case .past: "earlier"
        case .current: "current"
        case .future: "undone"
        }
        return "Step \(step.index), \(step.label), \(place)"
    }

    static func help(_ step: HistoryStep) -> String { step.place == .current ? step.label : "Go back to: \(step.label)" }
}

struct HistoryStep: Equatable, Identifiable {
    enum Place: Equatable { case past, current, future }

    /// The step's position in `UndoHistory.steps` (0 is the photo as opened), which `EditSession.jump(to:)` takes.
    let index: Int
    let label: String
    let place: Place
    var id: Int { index }
    /// The muted number on the right; the photo as opened (the Start row) carries none.
    var ordinal: String { index == 0 ? "" : String(index) }
}

enum HistoryCursor {
    /// The step a keyboard cursor reaches from `cursor` (an index into the steps, newest at the top of the list): up is
    /// newer, down is older, and it stops at either end. With no cursor yet, it starts at the current step.
    static func moved(_ cursor: Int?, current: Int, up: Bool, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let from = min(max(cursor ?? current, 0), count - 1)
        return min(max(from + (up ? 1 : -1), 0), count - 1)
    }
}

/// HIST2c: what the History panel shows for a photo. With a saved history (an Original), every step carries its own kind
/// and label (`EditSession.historySteps`) and the Original is the fixed bottom row; without one (the CLI path, a history
/// left as it is), H1's rows with "Start" at the bottom.
struct HistoryPanelContent: Equatable {
    /// Newest first; the Original is not among them when it is fixed at the bottom.
    var rows: [HistoryStep]
    var original: HistoryStep?
    /// Why the saved history is left as it is, shown under the hint.
    var refusal: String?

    @MainActor
    init(_ session: EditSession, catalogue: ControlCatalogue?) {
        let current = session.history.currentIndex
        refusal = session.historyRefusal
        guard session.originalState != nil else {
            rows = HistorySteps.isEmpty(session.history.steps) ? [] : HistorySteps.rows(session.history.steps, current: current, catalogue: catalogue)
            original = nil
            return
        }
        let records = session.historySteps
        let all = records.indices.reversed().map { index in
            HistoryStep(index: index, label: records[index].label, place: index < current ? .past : index == current ? .current : .future)
        }
        rows = all.filter { $0.index != 0 }
        original = all.last
    }
}

/// HIST2c: a History panel click. Going back past a step another app made ("Changed in Lightroom", "Changed outside
/// LightTable") asks first, once per photo while LightTable is open; the jump itself is EditSession's.
@MainActor
final class HistoryJump {
    static let shared = HistoryJump()
    private var confirmed: Set<String> = []

    /// A step another app made lies between `target` and the current step, so going back undoes it.
    static func passesOutside(_ records: [EditHistoryFile.Step], from current: Int, to target: Int) -> Bool {
        guard target >= 0, target < current, current < records.count else { return false }
        return records[(target + 1)...current].contains { $0.kind == EditHistoryFile.Kind.outside.rawValue }
    }

    @discardableResult
    func go(to target: Int, in session: EditSession, ask: () async -> Bool) async -> Bool {
        let key = EditSessions.key(session.original, version: session.version?.id)
        if !confirmed.contains(key), Self.passesOutside(session.historySteps, from: session.history.currentIndex, to: target) {
            guard await ask() else { return false }
            confirmed.insert(key)
        }
        return session.jump(to: target)
    }
}

enum HistorySteps {
    /// Settings-document keys an engine command changes, and the name of that command.
    private static let commands: [(keys: Set<String>, label: String)] = [
        (["crop", "orientation"], HistoryWords.crop),
        (["spots"], HistoryWords.healing),
        (["red_eye"], HistoryWords.redEye),
        (["masks"], HistoryWords.masks),
    ]

    /// Nothing but the photo as opened.
    static func isEmpty(_ steps: [EditState]) -> Bool { steps.count <= 1 }

    static func rows(_ steps: [EditState], current: Int, catalogue: ControlCatalogue?) -> [HistoryStep] {
        steps.indices.reversed().map { index in
            HistoryStep(index: index,
                        label: index == 0 ? HistoryWords.opened : label(from: steps[index - 1], to: steps[index], in: catalogue),
                        place: index < current ? .past : index == current ? .current : .future)
        }
    }

    static func label(from before: EditState, to after: EditState, in catalogue: ControlCatalogue?) -> String {
        // A command folds the controls into the document and may move a control of its own (the crop's angle): the
        // command names the step whole.
        var labels = commandLabels(before.document, after.document)
        if labels.isEmpty { labels = controlLabels(before.controls, after.controls, in: catalogue) }
        if before.neural != after.neural { labels.append(HistoryWords.neural) }
        if before.superDenoise != after.superDenoise { labels.append(HistoryWords.neuralDenoise) }
        if before.grain != after.grain { labels.append(HistoryWords.filmGrain) }
        switch labels.count {
        case 0: return HistoryWords.edit
        case 1: return labels[0]
        default: return HistoryWords.several
        }
    }

    private static func commandLabels(_ before: String?, _ after: String?) -> [String] {
        guard before != after else { return [] }
        let old = before.flatMap(object) ?? [:]
        let new = after.flatMap(object) ?? [:]
        let changed = Set(old.keys).union(new.keys).filter { (old[$0] as? NSObject) != (new[$0] as? NSObject) }
        return commands.filter { !$0.keys.isDisjoint(with: changed) }.map { command in
            command.keys == ["masks"] ? MaskHistory.label(from: old["masks"], to: new["masks"]) : command.label
        }
    }

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func controlLabels(_ before: EditSettings, _ after: EditSettings, in catalogue: ControlCatalogue?) -> [String] {
        let ids = Set(before.base.keys).union(before.overrides.keys).union(after.base.keys).union(after.overrides.keys)
        func value(_ settings: EditSettings, _ id: String) -> Double? {
            settings.overrides[id] ?? settings.base[id] ?? catalogue?[id]?.defaultValue
        }
        var labels: [String] = []
        for id in ids.sorted() where value(before, id) != value(after, id) {
            let label = catalogue?[id]?.label ?? HistoryWords.adjustment
            if !labels.contains(label) { labels.append(label) }
        }
        if before.profile != after.profile { labels.append(HistoryWords.profile) }
        return labels
    }
}
