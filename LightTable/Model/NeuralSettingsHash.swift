//
//  NeuralSettingsHash.swift
//  LightTable
//
//  Neural slice 3a: what a neural stroke's fill was made over, as one SHA-256 hex, so a later change to the develop
//  edits marks the stroke stale. Crop and straighten never change it (the fill is on the picture with no crop); flips
//  and orientation do, as do the controls, the profile, the engine version and the strokes it was filled over.
//

import CryptoKit
import Foundation
import LightTableKit

enum NeuralSettingsHash {
    static func hash(of state: EditState, engineVersion: String, under: [String] = []) -> String {
        let controls = state.controls.base.merging(state.controls.overrides) { _, edit in edit }.filter { !$0.key.hasPrefix("crop.") }
        let parts: [String: Any] = [
            "document": state.document.flatMap { Self.document($0) } ?? NSNull(),
            "controls": controls,
            "profile": state.controls.profile,
            "engine": engineVersion,
            "under": under.sorted(),
        ]
        let text = EditState.canonical(parts) ?? ""
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The settings document without the crop rectangle, straighten angle and aspect lock (`crop.geometry.rect`,
    /// `crop.geometry.angle`, `crop.angle`, `crop.aspect`). A flip that is off counts as no flip, since the engine
    /// writes it either way; an empty `crop` or `geometry` left behind counts as none.
    private static func document(_ text: String) -> Any? {
        guard var object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        if var crop = object["crop"] as? [String: Any] {
            crop["aspect"] = nil
            crop["angle"] = nil
            for flip in ["flip_h", "flip_v"] where crop[flip] as? Bool == false { crop[flip] = nil }
            if var geometry = crop["geometry"] as? [String: Any] {
                geometry["rect"] = nil
                geometry["angle"] = nil
                if geometry.isEmpty { crop["geometry"] = nil } else { crop["geometry"] = geometry }
            }
            if crop.isEmpty { object["crop"] = nil } else { object["crop"] = crop }
        }
        return object
    }
}
