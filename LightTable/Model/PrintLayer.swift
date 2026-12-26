//
//  PrintLayer.swift
//  LightTable
//
//  SP2: the print layer, settings for the print alone, kept per photo in picks.json
//  (`photos.<side>.<key>.print`) and never in the sidecar. Each value is an amount added to the main edit's own value of
//  that control at render time, so a later change to the edit carries the print tweak with it. It is never part of the
//  edit session: no undo step, no autosave, no XMP, and Copy Settings, Paste and Presets never see it. Soft Proof shows
//  the main edit with this layer over it; Export for Print (SP3) will render the same.
//

import Foundation
import LightTableKit

struct PrintLayer: Equatable, Sendable {
    static let key = "print"
    /// The layer's own version inside its picks.json entry; one above this is read as none and never written over.
    static let version = 1
    /// The controls the panel offers, top to bottom. The layer itself may hold others (another tool's), kept as they are.
    static let controls = ["light.exposure", "light.contrast", "color.saturation", "detail.sharpenAmount"]

    /// By control id, what is added to the main edit's value; a control not named is the main edit's own.
    var offsets: [String: Double] = [:]

    var isEmpty: Bool { !offsets.values.contains { $0 != 0 } }

    func offset(_ id: String) -> Double { offsets[id] ?? 0 }

    /// How far a print offset reaches either way: half the control's span.
    static func reach(_ control: Control) -> Double { (control.max - control.min) / 2 }

    /// The main edit's render arguments with this layer over them: each control the layer moves gets the edit's value plus
    /// its offset, held to the control's range, in place of the edit's own `--set` for it. Everything else is as it was.
    func arguments(over arguments: [String], edits: EditSettings, in catalogue: ControlCatalogue) -> [String] {
        let moved = offsets.filter { $0.value != 0 }.compactMap { id, offset in catalogue[id].map { ($0, offset) } }
            .sorted { $0.0.id < $1.0.id }
        guard !moved.isEmpty else { return arguments }
        let ids = Set(moved.map(\.0.id))
        var result: [String] = []
        var index = arguments.startIndex
        while index < arguments.endIndex {
            if arguments[index] == "--set", index + 1 < arguments.endIndex,
               let id = arguments[index + 1].split(separator: "=", maxSplits: 1).first.map(String.init), ids.contains(id) {
                index += 2
                continue
            }
            result.append(arguments[index])
            index += 1
        }
        for (control, offset) in moved {
            result += ["--set", "\(control.id)=\(control.text(edits.value(control) + offset))"]
        }
        return result
    }

    /// SP3: the controls this layer moves, each at the edit's value (`values`, by id) plus its offset, held to the control's
    /// range: what Export for Print sets over the saved edit for its render alone.
    func values(over values: [String: Double], in catalogue: ControlCatalogue) -> [String: Double] {
        var moved: [String: Double] = [:]
        for (id, offset) in offsets where offset != 0 {
            guard let control = catalogue[id] else { continue }
            moved[id] = control.clamped((values[id] ?? control.defaultValue) + offset)
        }
        return moved
    }

    // MARK: In picks.json

    enum Reading: Equatable {
        case none
        case layer(PrintLayer)
        /// Another shape, or a newer version: shown as none and never written over.
        case unreadable
    }

    /// `{"v": 1, "offsets": {id: number}}`; a missing `v` is 1. Offsets that are not numbers are read as absent.
    static func read(_ value: Any?) -> Reading {
        guard let value else { return .none }
        guard let entry = value as? [String: Any], (entry["v"].map { ($0 as? Int) == version } ?? true),
              let raw = (entry["offsets"].map { $0 as? [String: Any] } ?? [:]) else { return .unreadable }
        var offsets: [String: Double] = [:]
        for (id, number) in raw {
            if let number = number as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { offsets[id] = number.doubleValue }
        }
        return .layer(PrintLayer(offsets: offsets))
    }

    /// This layer as written over `old` (the entry's `print` as it was): its other keys kept, `v` and `offsets` replaced.
    func json(over old: Any?) -> [String: Any] {
        var entry = old as? [String: Any] ?? [:]
        entry["v"] = Self.version
        entry["offsets"] = offsets.filter { $0.value != 0 }
        return entry
    }
}

// PLACEHOLDER WORDING: The user to change.
enum PrintLayerWords {
    static let title = "Print Adjustments"
    static let help = "Settings for the print alone, kept with this photo. They are added to the edit only when proofing or printing; the edit itself, its undo and its sidecar never change."
    static let reset = "Reset Print Layer"
    static let resetHelp = "Takes every print adjustment off this photo. The edit is not touched."
    static let needsEditor = "Open the editing panel (E) to adjust this photo for print."
    static let notOnFinals = "Print adjustments are made on the original."
    static let unreadable = "This photo's print adjustments were written by a newer LightTable, so they are left as they are."
    static let label = "the print adjustments"

    static func name(_ id: String) -> String {
        switch id {
        case "light.exposure": "Exposure"
        case "light.contrast": "Contrast"
        case "color.saturation": "Saturation"
        case "detail.sharpenAmount": "Sharpening"
        default: id
        }
    }
}
