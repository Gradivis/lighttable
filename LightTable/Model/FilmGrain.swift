//
//  FilmGrain.swift
//  LightTable
//
//  GRAIN1 slice G1d: the Film Grain row's controls, their words, and how a preset's Film
//  Grain is applied at the preset's Amount. The row sits in Detail above Classic Grain (the engine's own grain, its
//  group key unchanged). Settings and seed rules are the kit's GrainSettings (G1c). Wording is PLACEHOLDER.
//

import LightTableKit

enum FilmGrainWords {
    static let title = "Film Grain"
    static let classic = "Classic Grain"
    static let iso = "ISO"
    static let help = "Grain modelled on film, added last on top of everything, at each export's own size. Each photo keeps its own pattern."
    static let isoHelp = "The film speed the grain looks like: higher is coarser and stronger."
    static func isoName(_ iso: Int) -> String { "ISO \(iso)" }
}

/// The row's sliders, as Controls (ids outside the engine's catalogue, so never sent to it).
enum FilmGrainControls {
    static let amount = Control(id: "lt.grain.amount", label: "Amount", section: "detail", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain")
    static let size = Control(id: "lt.grain.size", label: "Size", section: "detail", min: 0, max: 100, defaultValue: 25, step: 1, decimals: 0, track: "plain")
    static let roughness = Control(id: "lt.grain.roughness", label: "Roughness", section: "detail", min: 0, max: 100, defaultValue: 50, step: 1, decimals: 0, track: "plain")
    static let colour = Control(id: "lt.grain.colour", label: "Colour", section: "detail", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain")
    static let tone = Control(id: "lt.grain.tone", label: "Tone", section: "detail", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain")
    /// Top to bottom, never reordered (stable positions).
    static let all = [amount, size, roughness, colour, tone]

    /// What a slider shows: the photo's Film Grain, or the defaults while it has none.
    static func value(_ id: String, of grain: GrainSettings?) -> Double {
        let g = grain ?? GrainSettings(seed: 0)
        switch id {
        case amount.id: return g.amount
        case size.id: return g.size
        case roughness.id: return g.roughness
        case colour.id: return g.colour
        case tone.id: return g.tone
        default: return 0
        }
    }

    /// The Film Grain after a slider moved. A photo with none is switched on (`switchedOn()`, a seed of its own) when
    /// Amount goes above 0; until then the other controls change nothing (they are dimmed).
    static func set(_ id: String, to value: Double, in grain: GrainSettings?) -> GrainSettings? {
        var g = grain ?? GrainSettings.switchedOn()
        switch id {
        case amount.id: g.amount = value.rounded()
        case size.id: g.size = value.rounded()
        case roughness.id: g.roughness = value.rounded()
        case colour.id: g.colour = value.rounded()
        case tone.id: g.tone = value.rounded()
        default: return grain
        }
        return onlyOnWithAmount(g, was: grain)
    }

    /// The ISO picker: as a slider.
    static func setISO(_ iso: Int, in grain: GrainSettings?) -> GrainSettings? {
        var g = grain ?? GrainSettings.switchedOn()
        g.iso = iso
        return onlyOnWithAmount(g, was: grain)
    }

    /// A photo with none is switched on only by Amount above 0; once on, Amount 0 keeps its settings and seed.
    private static func onlyOnWithAmount(_ g: GrainSettings, was: GrainSettings?) -> GrainSettings? {
        was == nil && g.amount == 0 ? nil : g
    }
}

extension GrainSettings {
    /// A preset's Film Grain applied over the photo's (`start`, nil: none) at the preset's Amount (percent, 0–200), as the
    /// engine applies the preset's own settings (upstream presets.rs): each number moves from the photo's (the defaults
    /// when it has none) towards the preset's by Amount; the ISO, a choice, is the preset's from half Amount up. The seed
    /// is the photo's own (`pasted(over:)`). Nil when the photo had none and Amount leaves it at no grain.
    func presetApplied(over start: GrainSettings?, amount percent: Int) -> GrainSettings? {
        let t = Double(min(max(percent, 0), 200)) / 100
        let base = start ?? GrainSettings(seed: 0)
        let mix = { (from: Double, to: Double) in from + (to - from) * t }
        var out = pasted(over: start)
        out.amount = mix(base.amount, amount)
        out.size = mix(base.size, size)
        out.roughness = mix(base.roughness, roughness)
        out.colour = mix(base.colour, colour)
        out.tone = mix(base.tone, tone)
        out.iso = t >= 0.5 ? iso : base.iso
        return start == nil && out.amount == 0 ? nil : out
    }
}
