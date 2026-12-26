//
//  EditorEngine.swift
//  LightTable
//
//  S3b-1: the Mac's engines behind LightTableKit's EditorEngine (kit seam S5: the
//  protocol moved there). EngineChoice is the switch between them: a key in preferences.json's `ui` map (SET1); since S4 the linked-in engine
//  unless the key says otherwise. The CLI's runner is injected (LightCraft.runner), so the CLI engine stays Mac only.
//

import CoreGraphics
import Foundation
import LightTableKit

extension EditorEngine {
    func develop(_ original: URL, to target: URL) async throws {
        try await develop(original, to: target, maxPixelSize: Thumbnails.loupePixelSize)
    }
}

extension CLIRenderEngine: EditorEngine {
    nonisolated var key: String { "cli:\(cli)" }
    nonisolated var draftsAndRegions: Bool { false }
}

enum EngineChoice {
    static let key = "LightTable.embeddedEngine"
    /// S4: the linked-in engine is the default. Only an absent key takes it; a stored
    /// choice, `false` (the older CLI engine) included, is kept as it was. Nothing is ever written here except by Settings.
    static let embeddedByDefault = true

    static var embedded: Bool { embedded(in: .shared) }

    /// Slice B: the same answer from any store, so a test can use its own and leave the real preferences alone. SET1:
    /// kept in preferences.json's `ui` map; a value that is not a yes/no reads as absent.
    static func embedded(in store: PreferencesStore) -> Bool { UISettings.bool(key, in: store) ?? embeddedByDefault }

    static func key(cli: String) -> String { embedded && EmbeddedRenderEngine.shared != nil ? "embedded" : "cli:\(cli)" }

    /// The engine the grid and the loupe use: the linked-in one when chosen (and able to start), else the CLI.
    static func engine(cli: String) -> any EditorEngine {
        if embedded, let shared = EmbeddedRenderEngine.shared { return shared }
        return CLIRenderEngine(cli: cli, runner: LightCraft.runner, start: CLIUntouched.live)
    }

    /// S4 review: the line Settings shows when the linked-in engine is chosen but could not start, so the CLI is in use
    /// while the fallback switch reads off. Nil otherwise.
    static func unavailableNotice(chosen: Bool, started: Bool) -> String? { chosen && !started ? TestFeatureWords.unavailable : nil }

    /// At launch: the GPU starts warming up only when the linked-in engine is chosen.
    static func warmUpIfChosen() {
        if embedded { EmbeddedRenderEngine.warmUp() }
    }
}

/// The switches Settings › Editor Features holds, by heading, in the model so the tests can read them.
enum EditorFeaturesTab {
    static let engineHeading = "Engine"
    static let loupeHeading = "Loupe"
    static let cropHeading = "Crop"
    static let cropLabel = "Suggest a crop and a level"
    static let cropHelp = "When the crop tool opens, LightTable looks at the photo and may offer a crop around the subject and a level for the horizon, once for each photo. Nothing changes unless you accept it. Off by default; while it is off, photos are not looked at for this. The crop tool's own Auto button works either way."
    static let neuralHeading = "Neural brush"
    static let neuralLabel = "Neural brush"
    static let neuralHelp = "Fills a painted stroke with the bundled model. On by default. Switching it off hides nothing already saved: strokes you have filled stay in the photo."
    static let sections: [(heading: String, key: String)] = [
        (engineHeading, EngineChoice.key),
        (loupeHeading, SuperLoupePreference.key),
        (cropHeading, CropSuggestion.preferencesKey),
        (neuralHeading, NeuralBrushSwitch.key),
    ]
}

/// Slice B: the words of Settings › Editor Features, in the model so the tests can read them.
enum TestFeatureWords {
    static let tab = "Editor Features"
    // PLACEHOLDER WORDING: The user to change. S4: the built-in engine is the default, so the switch is the way back.
    static let switchLabel = "Use the older engine instead (fallback)"
    // PLACEHOLDER WORDING: The user to change. The numbers come from the 2026-11-18 spike and the A2 measurements.
    static let warning = "LightTable now develops photos with its built-in engine. Turn this on only if something looks wrong: it goes back to the older engine, LightCraft's command-line tool, which is slower. The built-in engine can use 1.5 GB of memory or more for each photo you zoom into, and about 3.2 GB when it has to fall back to the processor."
    // PLACEHOLDER WORDING: The user to change.
    static let timing = "A change takes effect on the next photo you open. A photo that is open keeps the engine it started with. Previews made by each engine are kept separately."
    // PLACEHOLDER WORDING: The user to change.
    static let startingLook = "With the built-in engine, a photo that has no edits of its own starts from the Color profile, as it does with the older engine."

    // PLACEHOLDER WORDING: The user to change.
    static let unavailable = "The built-in engine could not start on this Mac, so the older engine is in use now."

    static var all: [String] { [tab, switchLabel, warning, timing, startingLook, unavailable] }
}
