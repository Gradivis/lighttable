//
//  AIDefringe.swift
//  LightTable
//
//  DF1: Lens Corrections › AI Defringe, the engine's own per-photo switch and Amount
//  (`optics.ai_defringe_on`, `optics.ai_defringe` in the settings document, so in the sidecar's `lc:settings`), with a
//  model the user puts in LightTable's own folder. LightTable never gets a model. Never saved into or applied from a Preset.
//

import Foundation
import LightTableKit

/// What the engine says about AI Defringe (`lt.aiDefringe`).
struct AIDefringeStatus: Equatable, Sendable {
    /// The installed model's name; nil: none.
    var modelName: String?
    /// The folder a model is put in; nil: the engine was given none.
    var folder: String?
    /// Why the model in the folder could not be used.
    var problem: String?

    var available: Bool { modelName != nil }

    static func parse(_ answer: [String: Any]) -> AIDefringeStatus {
        let runtime = answer["runtime"] as? Bool ?? false
        let model = runtime ? (answer["model"] as? [String: Any])?["name"] as? String : nil
        return AIDefringeStatus(modelName: model, folder: answer["dir"] as? String, problem: answer["error"] as? String)
    }

    /// The one line under the switch: where a model goes while there is none, why one could not be used, or nothing.
    var note: String? {
        if available { return nil }
        if let problem { return AIDefringeWords.unusable(problem) }
        return AIDefringeWords.noModel(folder)
    }
}

enum AIDefringeWords {
    static let title = "AI Defringe"
    static let help = "Removes colour fringes of every hue with the defringe model in LightTable's folder"
    static func noModel(_ folder: String?) -> String {
        "No defringe model: put its .onnx file in \(folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "LightTable's Defringe Models folder")"
    }
    static func unusable(_ reason: String) -> String { "The defringe model could not be used: \(reason)" }
    static let all = [title, help, noModel("~/folder"), noModel(nil), unusable("reason")]
}

enum AIDefringe {
    static let amountID = "optics.aiDefringe"
    static let documentKeys = ["ai_defringe", "ai_defringe_on"]

    private static func object(_ text: String?) -> [String: Any]? {
        text.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    /// The engine's own reading: the switch when set, else on while the Amount is above 0. nil: no document (CLI path).
    static func isOn(_ document: String?) -> Bool? {
        guard let object = object(document) else { return nil }
        let optics = object["optics"] as? [String: Any]
        if let on = optics?["ai_defringe_on"] as? Bool { return on }
        return ((optics?["ai_defringe"] as? NSNumber)?.doubleValue ?? 0) > 0
    }

    /// The `develop.merge` that turns it on or off, as the engine's own switch does: the Amount stays where it is, and a
    /// photo switched on for the first time with no Amount starts at 100.
    static func mergeParams(on: Bool, document: String?) -> String {
        let optics = object(document)?["optics"] as? [String: Any]
        let amount = (optics?["ai_defringe"] as? NSNumber)?.doubleValue ?? 0
        if on, optics?["ai_defringe_on"] == nil, amount <= 0 {
            return #"{"settings":{"optics":{"ai_defringe_on":true,"ai_defringe":100}}}"#
        }
        return #"{"settings":{"optics":{"ai_defringe_on":\#(on)}}}"#
    }

    /// A Preset's settings without AI Defringe (the decision: like AI denoise, never in a Preset).
    static func withoutAIDefringe(_ settings: [String: Any]) -> [String: Any] {
        guard var optics = settings["optics"] as? [String: Any] else { return settings }
        var out = settings
        for key in documentKeys { optics[key] = nil }
        out["optics"] = optics.isEmpty ? nil : optics
        return out
    }

    /// A Preset's answer with the photo's own AI Defringe put back (switch and Amount as they were before it), so a
    /// Preset never turns it on, off or changes its Amount.
    static func keepingPhotos(_ answer: EditSession.EditPresetAnswer, from start: EditState, catalogue: ControlCatalogue) -> EditSession.EditPresetAnswer {
        var answer = answer
        if let control = catalogue[amountID] {
            answer.controls[amountID] = start.controls.value(control)
        } else {
            answer.controls[amountID] = nil
        }
        guard var developed = object(answer.document) else { return answer }
        let before = object(start.document)?["optics"] as? [String: Any]
        var optics = developed["optics"] as? [String: Any] ?? [:]
        for key in documentKeys { optics[key] = before?[key] }
        developed["optics"] = optics.isEmpty ? nil : optics
        answer.document = EditState.canonical(developed) ?? answer.document
        return answer
    }
}
