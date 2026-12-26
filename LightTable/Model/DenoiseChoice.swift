//
//  DenoiseChoice.swift
//  LightTable
//
//  Slice DN2: the two denoisers' names, the words around them, and the loupe's badge. Neural
//  Denoise is RawForge's (RF2's Super Denoise renamed; its sidecar key `lt:superDenoise` and its `.superdenoise.dng`
//  file keep their names, so nothing written before changes meaning). Classic Denoise is the engine's own Denoise
//  slider (`enhance.denoise`). One at a time: EditSession.setNeuralDenoise and classicDenoiseMoved.
//

import Foundation
import LightTableKit

enum DenoiseWords {
    static let group = "Denoise"
    static let neural = "Neural Denoise"
    static let classic = "Classic Denoise"
    static let classicID = "enhance.denoise"
    static let generating = "Generating preview…"
    static let shown = "Shown in preview"
    static let denoising = "Denoising…"
    static let classicTurnedOff = "Classic Denoise turned off: one denoise at a time."
    static let neuralTurnedOff = "Neural Denoise turned off: one denoise at a time."
    static let neuralHelp = "Denoises the photo once with a neural model, then mixes it in by Amount. Turns Classic Denoise off."
}

enum DenoiseBadge {
    /// The loupe's corner badge: the denoise on and its Amount once the picture shows it, "Denoising…" while it is being
    /// made, nil with neither on. `classicShown`: a picture with Classic Denoise on has landed for this photo.
    static func text(neural: SuperDenoiseSettings, neuralState: SuperDenoiseRowState, classic: Double, classicShown: Bool) -> String? {
        if neural.blends {
            if neuralState.isRunning { return DenoiseWords.denoising }
            return neuralState == .ready ? "\(DenoiseWords.neural) \(neural.amount)" : nil
        }
        guard classic > 0 else { return nil }
        return classicShown ? "\(DenoiseWords.classic) \(Int(classic.rounded()))" : DenoiseWords.denoising
    }
}
