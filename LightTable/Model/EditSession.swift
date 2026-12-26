//
//  EditSession.swift
//  LightTable
//
//  S3a step 3 (the data-safety core): one original's edit session. The edits live in memory (an UndoHistory of EditState); they reach
//  the sidecar only through SidecarWriter.update, after 1.5 s without a change and always on stepping, closing and
//  quitting (`flush`). The writer compares the sidecar's stamp with the one this session last saw: a refusal never
//  overwrites. The edits then stay in memory, the session shows a conflict, and the step to another photo is held until
//  Keep mine (re-reads, then writes over the newer sidecar after a fresh stamp) or Load theirs (re-reads, drops mine;
//  the caller confirms first). Never the engine's own save. Wording is the UI's (PLACEHOLDER until the user supplies it).
//
//  Decided: refuse to open when the original is unreachable; ask first when Lightroom owns the
//  sidecar; volume lost while editing = edits in memory only and a quit warning (`hasUnsavedEdits`), no journal file.
//  First sidecar: a photo with no sidecar gets `<stem>.xmp` from
//  SidecarWriter.create at its first save. One that appears meanwhile (another app) is a conflict, never written over.
//  E0: the edit state is the engine's settings document with the control edits over it
//  (EditState). An engine command (`perform`) is one undo step whose result is the engine's `develop.get`; undo is
//  LightTable's own stack of snapshots, never the engine's `edit.undo`. The CLI path holds no document and edits by
//  control values only, as before.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation
import os
import PhotoSense

/// S3a step 4: observed, so the editing panel follows the saving state and the edits as they change.
@MainActor
@Observable
final class EditSession {
    enum Saving: Equatable {
        /// Nothing unsaved.
        case saved
        /// Changed; the idle timer is running.
        case pending
        case saving
        /// Kept in memory only; saved when it can be (the next change, step, close or quit tries again).
        case notSaved(NotSaved)
        /// The sidecar refused the save: the edits are kept, the step is held until the user chooses.
        case conflict(Conflict)
    }

    enum NotSaved: Equatable {
        /// No sidecar, and one could not be made beside the original (the reason in words).
        case cannotCreate(String)
        case originalUnreachable
        case engineFailed(String)
        /// #2687 on the CLI path: the sidecar holds a straightened Lightroom crop and no `lc:settings`; the words to show.
        case cropFromLightroom(String)
    }

    enum Conflict: Equatable {
        /// Changed since this session saw it (another app), gone, or not a plain file.
        case changedElsewhere
        case unreadable
        case notXMP
        case other(String)

        init(_ refusal: SidecarWriter.Refusal) {
            switch refusal {
            case .changed, .missing, .notAFile, .expectedStampRequired, .exists: self = .changedElsewhere
            case .unreadable: self = .unreadable
            case .notXMP, .reserialiseChanged: self = .notXMP
            case .folderMissing, .cannotWrite: self = .other(FirstSidecarWords.reason(refusal))
            }
        }
    }

    /// What the engine starts from for a save, a preset or a command: `document` when it must replace what the engine
    /// reads from disk (nil: the sidecar as it is), then the picked `profile`, then the control values.
    struct EngineEdits: Equatable, Sendable {
        var document: String?
        var overrides: [String: Double]
        var profile: String?

        init(document: String? = nil, overrides: [String: Double] = [:], profile: String? = nil) {
            self.document = document
            self.overrides = overrides
            self.profile = profile
        }
    }

    /// E0: one engine command (an allowlisted id and its parameters as JSON text).
    struct EngineCommand: Equatable, Sendable {
        var id: String
        var params: String
    }

    /// E0: the engine's answer after a command: its settings document (`develop.get`) and every control's value.
    struct Developed: Equatable, Sendable {
        var document: String
        var controls: [String: Double]
    }

    /// What a preset leaves behind: every control's value and the engine's whole settings document (the preset's treatment,
    /// profile, point curves and white balance are in it and in no control). nil document: a fake that gives none.
    /// A dictionary literal is the controls alone, as the CLI path and the fakes in tests give them.
    struct EditPresetAnswer: Equatable, Sendable, ExpressibleByDictionaryLiteral {
        var document: String?
        var controls: [String: Double]

        init(document: String? = nil, controls: [String: Double]) {
            self.document = document
            self.controls = controls
        }

        init(dictionaryLiteral elements: (String, Double)...) {
            self.init(controls: Dictionary(elements, uniquingKeysWith: { _, last in last }))
        }
    }

    /// What a session needs from outside: the CLI's answers, the clock and the idle time. Tests give fakes.
    struct Environment {
        var settings: @Sendable (_ original: URL, _ edits: EngineEdits) async throws -> String
        var base: @Sendable (_ original: URL) async throws -> [String: Double]
        /// The settings once a preset (file, id) is applied at an amount (percent) over these edits, over the picked profile when the edits name one.
        var preset: @Sendable (_ original: URL, _ edits: EngineEdits, _ file: URL, _ id: String, _ amount: Int) async throws -> EditPresetAnswer
            = { _, _, _, _, _ in throw RenderEngineError.other("Presets are not available here.") }
        var now: () -> Date = { .now }
        var idle: Duration = .milliseconds(1500)
        /// The profile id the photo has as opened (its sidecar's); the engine's identity when the answer is unavailable.
        var baseProfile: @Sendable (_ original: URL) async throws -> String = { _ in EditSettings.defaultProfile }
        /// The engine's profiles for the drop-down, in its own order and groups.
        var profiles: @Sendable () async throws -> [ProfileChoice] = { [] }
        /// E0: the photo's settings document as opened; nil where the engine holds none (the CLI path).
        var document: @Sendable (_ original: URL) async throws -> String? = { _ in nil }
        /// E0: the engine's document and control values for these edits, after `command` when one is named.
        var develop: @Sendable (_ original: URL, _ edits: EngineEdits, _ command: EngineCommand?) async throws -> Developed
            = { _, _, _ in throw RenderEngineError.other("Editing tools are not available here.") }
        /// Crop slice: why crop commands are refused for this original, sidecar and document (nil: they are not); a test
        /// gives a fake. FIN1: neither engine path reads Lightroom's `crs:` any more, so no Lightroom crop is ever in the
        /// document wrongly and the #2687 gate (`cropRefusal(of:sidecar:document:)`) no longer applies: none by default.
        var cropRefusal: @Sendable (_ original: URL, _ sidecar: URL?, _ document: String?) async -> String? = { _, _, _ in nil }
        /// #2687 on the CLI path: why a save is refused for this original and sidecar (nil: it is not). Read afresh at every
        /// save. FIN1: none by default, for the same reason (`cliSaveRefusal(of:sidecar:)` is the old gate).
        var saveRefusal: @Sendable (_ original: URL, _ sidecar: URL?) async -> String? = { _, _ in nil }

        /// Neural slice 3c: the developed picture at its own size with the crop off (as the heal tool paints on it), for
        /// these `--set` arguments; nil when it can't be had. None on the CLI path, where the neural brush is refused.
        var neuralPicture: @Sendable (_ original: URL, _ arguments: [String]) async -> CGImage? = { _, _ in nil }
        /// HEAL-UX-i2: only `area` of that same picture: given the whole frame's exact size, `area` names the part a fill
        /// reads; nil when the size or the region can't be had (the fill then develops the whole picture).
        var neuralRegion: @Sendable (_ original: URL, _ arguments: [String],
                                     _ area: @escaping @Sendable (NeuralStroke.Size) -> FillRect?) async -> NeuralRegion? = { _, _, _ in nil }

        /// Masks step 2B: `points` of the picture these arguments make (fractions of it), in the frame masks are kept in, and
        /// that frame's size; nil for a point with no place there. None on the CLI path, which has no masks.
        var maskPlace: @Sendable (_ original: URL, _ arguments: [String], _ points: [CGPoint]) async throws -> (points: [CGPoint?], size: CGSize)
            = { _, _, _ in throw RenderEngineError.other("Masks are not available here.") }

        /// LB3: the compiled Lens Blur depth model, nil while it is not downloaded (no depth is estimated then).
        var depthModel: @Sendable () -> URL? = { nil }

        /// HIST2: where this photo's history is kept on this Mac; nil keeps it in memory only, as before HIST2.
        var history: @Sendable (_ original: URL) async -> EditHistoryLocation? = { _ in nil }
        /// HIST2: the Original, the untouched RAW: the engine's document and values with no sidecar settings at all (its
        /// own start, Color by default; Lightroom's `crs:` ignored). nil when it can't be had: no history is kept then.
        var untouched: @Sendable (_ original: URL) async throws -> Developed? = { _ in nil }

        /// CURVE1: false on the CLI path. It runs no engine commands: its document (the CLI's `develop.get`) only carries
        /// a preset's whole settings (point curves, profile, treatment, `wb.scale`) into renders and the sidecar, and is
        /// never shown or edited, so the session's `document` is nil there and crop, heal, masks and document copy stay off.
        var runsCommands = true

        /// CURVE1: the CLI holds the photo's document too (read with `develop.get`), so a preset's settings reach the
        /// sidecar as the embedded engine writes them; `develop` answers only with no command.
        /// VC1b: the photo's version 2+ in place of its sidecar: the document as opened (and re-read after a conflict) is the
        /// version's, its base values and profile the engine's for that document, and its history is filed under its id.
        /// Every other answer is the photo's own (the engine reads no sidecar settings once a document is named).
        func reading(_ version: VersionTarget, catalogue: ControlCatalogue) -> Environment {
            var out = self
            let (develop, history) = (develop, history)
            out.document = { _ in try await version.read().edit.document }
            out.base = { original in
                let developed = try await develop(original, EngineEdits(document: try await version.read().edit.document), nil)
                return developed.controls.filter { id, value in catalogue[id].map { value != $0.defaultValue } ?? false }
            }
            out.baseProfile = { _ in
                let id = EditState.profileID(inSettings: try await version.read().edit.document)
                guard id != EditSettings.unknownProfile else { throw RenderEngineError.other(EditWords.profileUnknown) }
                return id
            }
            out.history = { original in
                var location = await history(original)
                location?.versionID = version.id
                return location
            }
            out.saveRefusal = { _, _ in nil }
            return out
        }

        static func cli(_ bridge: EditCLIBridge, catalogue: ControlCatalogue, idle: Duration = .milliseconds(1500)) -> Environment {
            var environment = Environment(
                settings: { try await bridge.settings(of: $0, overrides: $1.overrides, profile: $1.profile, document: $1.document, catalogue: catalogue) },
                base: { try await bridge.baseValues(of: $0, catalogue: catalogue) },
                preset: { original, edits, file, id, amount in
                    let developed = try await bridge.presetValues(of: original, overrides: edits.overrides, profile: edits.profile, document: edits.document,
                                                                  file: file, id: id, amount: amount, catalogue: catalogue)
                    return EditPresetAnswer(document: developed.document, controls: developed.controls)
                }, idle: idle,
                baseProfile: { try await bridge.baseProfile(of: $0) },
                profiles: { try await bridge.profiles() },
                document: { try await bridge.document(of: $0) },
                develop: { original, edits, command in
                    guard command == nil else { throw RenderEngineError.other("Editing tools are not available here.") }
                    return try await bridge.developed(of: original, overrides: edits.overrides, profile: edits.profile, document: edits.document,
                                                      catalogue: catalogue)
                })
            environment.runsCommands = false
            return environment
        }
    }

    let original: URL
    let catalogue: ControlCatalogue
    private let environment: Environment
    /// VC1b: the version 2+ this session edits (in versions.json, never the sidecar); nil for version 1, the sidecar.
    let version: VersionTarget?
    /// VC1b: the version's revision as this session last read or wrote it: the `expected` of every save.
    private var versionRevision = 0
    /// VC1b: the name of the version it was duplicated from, for its first history step.
    private var versionBasedOnName: String?
    private(set) var history: UndoHistory<EditState>
    private(set) var saving: Saving = .saved {
        didSet {
            // P0-FIX: each failed autosave or sidecar write, once as it happens.
            guard saving != oldValue else { return }
            switch saving {
            case .notSaved, .conflict:
                let (name, state) = (original.lastPathComponent, String(describing: saving))
                EditFlowLog.log.error("save failed for \(name, privacy: .public): \(state, privacy: .public)")
            default: break
            }
        }
    }
    /// Bumped by every change to the edits, so a picture made for an older edit can be told from the current one.
    private(set) var revision = 0
    private var sidecar: URL?
    /// The sidecar the last save made (there was none before), for the saving line; nil again at the next change.
    private(set) var createdSidecar: URL?
    /// Masks step 1: what the last Keep Mine did with their masks, for the saving line once that save has worked; empty
    /// again at the next change after it.
    private(set) var keptMasks = MaskMerge()
    /// The sidecar's stamp as this session last saw or wrote it: the `expected` of every save.
    private var stamp: Cleanup.Stamp?
    /// The edits as last written (or as opened).
    private var savedOverrides: [String: Double] = [:]
    private var savedProfile: String?
    /// E0: the document as opened (or as re-read after a conflict), and the one the last save started from.
    private var openedDocument: String?
    private var savedDocument: String?
    /// HIST2: the last save took LightTable's edits off the sidecar (the photo is at its Original).
    private var savedAtOriginal = false
    /// Neural slice 3a: the strokes as opened (or as re-read after a conflict), and as last written.
    private var openedNeural: [NeuralStroke] = []
    private var savedNeural: [NeuralStroke] = []
    /// Why the neural strokes on this photo can't be changed or written (a newer format, or text that can't be read):
    /// they are shown and the sidecar's own are left exactly as they are. nil when they can. 3c enforces it in the tool.
    private(set) var neuralWriteRefusal: String?
    /// RF2: Super Denoise for this photo (`lt:superDenoise`), as now and as last written. HIST2: part of undo (EditState);
    /// a change still asks for no new render of the edits (the loupe mixes the pictures it has).
    var superDenoise: SuperDenoiseSettings { history.current.superDenoise }
    private var savedSuperDenoise = SuperDenoiseSettings()
    /// The sidecar's `lt:superDenoise` could not be read: it is left exactly as it is.
    private(set) var superDenoiseLocked = false
    /// G1c: Film Grain (`lt:grain`), as now and as last written; nil is none. Part of undo (EditState).
    var grain: GrainSettings? { history.current.grain }
    private var savedGrain: GrainSettings?
    /// Why Film Grain on this photo can't be changed or written (a newer format, or text that can't be read): it is left
    /// exactly as it is and drawn as none. nil when it can.
    private(set) var grainWriteRefusal: String?
    var grainLocked: Bool { grainWriteRefusal != nil }
    /// The sidecar held `lt:grain` when read (or this is a version 2+, whose engine photo may hold the sidecar's): Film
    /// Grain is then always named in the render arguments, `null` for none. Otherwise only when there is some, so a
    /// photo that never had Film Grain renders with exactly the arguments it always had.
    @ObservationIgnored private var grainOnDisk = false
    /// The engine's profiles for the Presets box drop-down; empty until read (or when the engine can't list them).
    private(set) var profiles: [ProfileChoice] = []

    /// PRE1b: asks the engine for its list again (LUTs were imported); a failed ask keeps the list as it was.
    func reloadProfiles() async {
        if let list = try? await environment.profiles() { profiles = list }
    }
    /// Crop slice (#2687): why crop commands are refused on this photo (the words to show), nil when they are not.
    /// Read off the main actor once per photo, sidecar stamp and document (a NAS raw can be slow to open): until
    /// `cropRefusalKnown` the answer is not in, and `perform` waits for it rather than guessing.
    private(set) var cropRefusal: String?
    private(set) var cropRefusalKnown = false
    var cropEditsAllowed: Bool { cropRefusalKnown && cropRefusal == nil }
    @ObservationIgnored private var cropRead: (generation: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var cropReadKey: CropReadKey?
    @ObservationIgnored private var cropReads = 0

    private struct CropReadKey: Equatable {
        var stamp: Cleanup.Stamp?
        var document: String?
    }
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The save under way, so a flush waits for it instead of reporting "done" while it is still running.
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    private var closed = false
    /// P0-FIX: closed (saved and let go, or abandoned): every later apply, paste or edit is dropped, so a panel still holding
    /// it for the photo on screen opens the photo again instead (LoupeEditor.liveSession).
    var isClosed: Bool { closed }
    /// P0-FIX: set by the panel that shows this session: given an edit made after it was closed, it hands it to the session
    /// the photo is opened again with.
    @ObservationIgnored var forwardWhenClosed: ((@escaping @MainActor (EditSession) -> Void) -> Void)?

    private init(original: URL, catalogue: ControlCatalogue, environment: Environment, sidecar: URL?, stamp: Cleanup.Stamp?, base: [String: Double],
                  baseProfile: String, profiles: [ProfileChoice], document: String?, neural: NeuralStrokesFile.Reading,
                  superDenoise: SuperDenoiseSettings.Reading, grain: GrainSettings.Reading, version: VersionTarget? = nil) {
        self.original = original
        self.catalogue = catalogue
        self.environment = environment
        self.version = version
        self.sidecar = sidecar
        self.stamp = stamp
        history = UndoHistory(EditState(document: document, controls: EditSettings(base: base, baseProfile: baseProfile), neural: neural.strokes,
                                        superDenoise: superDenoise.settings, grain: grain.grain))
        savedSuperDenoise = superDenoise.settings
        savedGrain = grain.grain
        grainWriteRefusal = grain.writeRefusal
        grainOnDisk = version != nil || grain != GrainSettings.read(nil)
        superDenoiseLocked = !superDenoise.writable
        self.profiles = profiles
        openedDocument = document
        savedDocument = document
        openedNeural = neural.strokes
        savedNeural = neural.strokes
        neuralWriteRefusal = neural.writeRefusal
    }

    /// The sidecar read and parsed once, off the main actor, for its neural strokes, Super Denoise and Film Grain.
    nonisolated static func sidecarReadings(_ sidecar: URL?)
        async -> (neural: NeuralStrokesFile.Reading, superDenoise: SuperDenoiseSettings.Reading, grain: GrainSettings.Reading) {
        guard let sidecar else { return (.strokes([]), SuperDenoiseSettings.read(nil), GrainSettings.read(nil)) }
        return await Task.detached {
            let reader = SidecarReader.read(sidecar)
            return (NeuralStrokesFile.read(reader?.ltNeural), SuperDenoiseSettings.read(reader?.ltSuperDenoise), GrainSettings.read(reader?.ltGrain))
        }.value
    }

    /// The sidecar's neural strokes, read off the main actor (a NAS sidecar can be slow). No sidecar: none.
    nonisolated static func neuralReading(_ sidecar: URL?) async -> NeuralStrokesFile.Reading {
        guard let sidecar else { return .strokes([]) }
        return await Task.detached { NeuralStrokesFile.read(SidecarReader.read(sidecar)?.ltNeural) }.value
    }

    /// RF2: the sidecar's Super Denoise setting, read off the main actor. No sidecar: the defaults.
    nonisolated static func superDenoiseReading(_ sidecar: URL?) async -> SuperDenoiseSettings.Reading {
        guard let sidecar else { return SuperDenoiseSettings.read(nil) }
        return await Task.detached { SuperDenoiseSettings.read(SidecarReader.read(sidecar)?.ltSuperDenoise) }.value
    }

    /// G1c: the sidecar's Film Grain, read off the main actor. No sidecar: none.
    nonisolated static func grainReading(_ sidecar: URL?) async -> GrainSettings.Reading {
        guard let sidecar else { return GrainSettings.read(nil) }
        return await Task.detached { GrainSettings.read(SidecarReader.read(sidecar)?.ltGrain) }.value
    }

    /// G1c: Film Grain's settings changed (nil: switched off); saved like any edit, an undo step, and a new picture. A
    /// change of the settings while it stays on is one gesture (a drag), ended by `endGesture`. The seed is the caller's:
    /// `GrainSettings.switchedOn()` makes the fresh one the first time it is switched on.
    func setGrain(_ next: GrainSettings?) {
        guard !grainLocked, next != grain else { return }
        finishCommandGesture()
        presetStart = nil
        // G1d: switching on starts the gesture, so a drag of Amount up from 0 is one step.
        let gesture = next != nil ? "grain" : nil
        if gesture == nil { history.endGesture() }
        guard history.apply(gesture: gesture, { $0.grain = next }) else { return }
        changed()
    }

    /// The sidecar's setting as on disk now: what a save compares with, and whether it may be written.
    private func adopt(_ reading: SuperDenoiseSettings.Reading) {
        savedSuperDenoise = reading.settings
        superDenoiseLocked = !reading.writable
    }

    /// RF2: the pill or the Amount changed; saved like any edit, a moment after the last change. HIST2: an undo step;
    /// one drag of the Amount is one step (its end calls `endGesture`).
    func setSuperDenoise(_ settings: SuperDenoiseSettings) {
        guard !superDenoiseLocked, settings != superDenoise else { return }
        finishCommandGesture()
        presetStart = nil
        let gesture = settings.on == superDenoise.on ? "superDenoise.amount" : nil
        if gesture == nil { history.endGesture() }
        guard history.apply(gesture: gesture, { $0.superDenoise = settings }) else { return }
        changed(render: false)
    }

    /// DN2: why the other denoise was just turned off, for the Neural Denoise row; nil when nothing was.
    private(set) var denoiseNote: String?

    /// DN2: Neural Denoise's checkbox or Amount. Ticking it sets Classic Denoise to 0 (one at a time; an undo step of its own).
    func setNeuralDenoise(_ settings: SuperDenoiseSettings) {
        let turningOn = settings.on && !superDenoise.on
        guard turningOn, !superDenoiseLocked, let classic = catalogue[DenoiseWords.classicID], edits.value(classic) > 0 else {
            setSuperDenoise(settings)
            if turningOn, superDenoise.on { denoiseNote = nil }
            return
        }
        // HIST2: the switch and Classic's turn-off are one undo step.
        finishCommandGesture()
        endGesture()
        presetStart = nil
        guard history.apply({ $0.superDenoise = settings; $0.controls.set(classic, to: 0) }) else { return }
        denoiseNote = DenoiseWords.classicTurnedOff
        changed()
    }

    /// DN2: after the Classic Denoise slider moved. Above 0 it turns Neural Denoise off (one at a time).
    func classicDenoiseMoved() {
        guard superDenoise.on, !superDenoiseLocked, let classic = catalogue[DenoiseWords.classicID], edits.value(classic) > 0 else { return }
        // HIST2: part of the step the slider just made, so one undo brings both back.
        guard history.amend({ $0.superDenoise.on = false }) else { return }
        changed(render: false)
        denoiseNote = DenoiseWords.neuralTurnedOff
    }

    /// Opens a session, or refuses: an original that is not reachable throws `originalUnreachable` (never guesses);
    /// a sidecar Lightroom edited last asks `confirmLightroom` first and returns nil when it is declined.
    /// VC1b: `version` names a version 2+ to edit instead (nil or "main": the sidecar, exactly as before). Its edits live
    /// in versions.json: the sidecar is never read for its settings, never written, and Lightroom is not asked about.
    static func open(_ original: URL, catalogue: ControlCatalogue, environment: Environment, version: VersionTarget? = nil,
                     confirmLightroom: () async -> Bool) async throws -> EditSession? {
        try await Perf.measure("edit.open") {
            try await opening(original, catalogue: catalogue, environment: environment, version: version, confirmLightroom: confirmLightroom)
        }
    }

    private static func opening(_ original: URL, catalogue: ControlCatalogue, environment: Environment, version: VersionTarget?,
                                confirmLightroom: () async -> Bool) async throws -> EditSession? {
        try CLIRenderEngine.reachable(original)
        if let version, version.id != VersionFile.mainID {
            return try await openVersion(original, catalogue: catalogue, environment: environment, version: version)
        }
        let sidecar = LightCraft.sidecar(of: original)
        if let sidecar, EditOwner.owner(sidecar) == .lightroom, !(await confirmLightroom()) { return nil }
        // Review fix: the stamp is taken BEFORE the CLI reads the sidecar, so a change in between is refused at the first save.
        let stamp = sidecar.flatMap(Cleanup.stamp)
        let base = try await environment.base(original)
        // E0b: a document that can't be read opens the editor as the CLI path does (control values only, no commands, no
        // document sent); the engine then starts every save from the sidecar on disk, so no document is ever written.
        let document = try? await environment.document(original)
        // S-A: fails closed. A profile that can't be read is unknown, never assumed `lc.color` (a revert would write it).
        let baseProfile = await Self.ownProfile(read: try? await environment.baseProfile(original), document: document, sidecar: sidecar)
        let profiles = (try? await environment.profiles()) ?? []
        let (neural, superDenoise, grain) = await Self.sidecarReadings(sidecar)
        let session = EditSession(original: original, catalogue: catalogue, environment: environment, sidecar: sidecar, stamp: stamp, base: base,
                                  baseProfile: baseProfile, profiles: profiles, document: document, neural: neural,
                                  superDenoise: superDenoise, grain: grain)
        // HIST2: first, so the crop read starts as the last thing before the session is handed back (as before).
        await Perf.measure("history.load") { await session.loadHistory() }
        session.readCropRefusal(document: document)
        return session
    }

    private static func openVersion(_ original: URL, catalogue: ControlCatalogue, environment: Environment,
                                    version: VersionTarget) async throws -> EditSession {
        // CURVE1's CLI path holds no document to edit or save a version with.
        guard environment.runsCommands else { throw RenderEngineError.other(VersionWords.needsEngine) }
        let record = try await version.read()
        let environment = environment.reading(version, catalogue: catalogue)
        let document = record.edit.document
        let base = try await environment.base(original)
        let baseProfile = await Self.ownProfile(read: try? await environment.baseProfile(original), document: document, sidecar: nil)
        let profiles = (try? await environment.profiles()) ?? []
        let session = EditSession(original: original, catalogue: catalogue, environment: environment, sidecar: nil, stamp: nil, base: base,
                                  baseProfile: baseProfile, profiles: profiles, document: document,
                                  neural: NeuralStrokesFile.read(record.edit.neuralStrokes),
                                  superDenoise: SuperDenoiseSettings.read(record.edit.superDenoise),
                                  grain: GrainSettings.read(record.edit.grain), version: version)
        session.versionRevision = record.revision
        session.versionBasedOnName = record.basedOnName
        await Perf.measure("history.load") { await session.loadHistory() }
        session.readCropRefusal(document: document)
        return session
    }

    /// The strokes as stored now: the version's, else the sidecar's.
    private func neuralNow() async -> NeuralStrokesFile.Reading {
        guard let version else { return await Self.neuralReading(sidecar) }
        return NeuralStrokesFile.read((try? await version.read())?.edit.neuralStrokes)
    }

    private func superDenoiseNow() async -> SuperDenoiseSettings.Reading {
        guard let version else { return await Self.superDenoiseReading(sidecar) }
        return SuperDenoiseSettings.read((try? await version.read())?.edit.superDenoise)
    }

    private func grainNow() async -> GrainSettings.Reading {
        guard let version else { return await Self.grainReading(sidecar) }
        return GrainSettings.read((try? await version.read())?.edit.grain)
    }

    /// VC1c's New Version from this one: its edit as a save would write it now (unsaved edits included); asks the engine,
    /// writes nothing.
    func currentEdit() async throws -> VersionEdit {
        let json = try await environment.settings(original, engineEdits(edits))
        return VersionEdit(document: json, neuralStrokes: neuralWriteRefusal == nil ? NeuralStrokesFile.encode(neuralStrokes) : nil,
                           superDenoise: superDenoiseLocked ? nil : superDenoise.json, grain: grainLocked ? nil : grain?.json)
    }

    /// S-A follow-up: the photo's own profile when the engine's read failed is still taken from the opened document, else
    /// from the sidecar's `lc:settings` (read off the main actor); only when neither names one is it unknown, and then
    /// nothing can be picked (`EditSettings.setProfile`), so no pick is ever saved that undo could not put back.
    static func ownProfile(read: String?, document: String?, sidecar: URL?) async -> String {
        if let read { return read }
        if let id = document.map(EditState.profileID(inSettings:)), id != EditSettings.unknownProfile { return id }
        guard let sidecar else { return EditSettings.unknownProfile }
        return await Task.detached {
            SidecarReader.read(sidecar)?.lcSettings.map(EditState.profileID(inSettings:)) ?? EditSettings.unknownProfile
        }.value
    }

    /// Starts the off-main read of the crop refusal for the sidecar (by its stamp) and document as they are now. The same
    /// stamp and document as the last read are not read again.
    private func readCropRefusal(document: String?) {
        // CURVE1: the CLI's document is its own uncorrected reading of a Lightroom crop, so it is read as no document.
        let document = environment.runsCommands ? document : nil
        let key = CropReadKey(stamp: stamp, document: document)
        guard key != cropReadKey else { return }
        cropReadKey = key
        cropRefusalKnown = false
        cropReads += 1
        let generation = cropReads
        let (original, sidecar, read) = (original, sidecar, environment.cropRefusal)
        cropRead = (generation, Task { [weak self] in
            let reason = await read(original, sidecar, document)
            guard let self, self.cropRead?.generation == generation else { return }
            self.cropRefusal = reason
            self.cropRefusalKnown = true
        })
    }

    /// The refusal once it is known (waits for the read in flight, and for a newer one that replaced it).
    func settledCropRefusal() async -> String? {
        while !cropRefusalKnown, let running = cropRead {
            await running.task.value
            if cropRead?.generation == running.generation, !cropRefusalKnown { break }
        }
        // Fails closed: an answer that is still unknown (a lost read) refuses, never allows.
        return cropRefusalKnown ? cropRefusal : EditWords.cropChecking
    }

    /// Test seam: the state a lost read would leave (no answer, nothing reading).
    func forgetCropRefusal() {
        cropRefusalKnown = false
        cropRefusal = nil
        cropRead = nil
        cropReadKey = nil
    }

    /// The refusal of a crop command (kit seam S1: the type lives in LightTableKit).
    typealias CropRefused = LightTableKit.CropRefused

    /// #2687 (docs/CROP-PLAN.md): a photo with no `lc:settings` (sidecar or the file's own XMP) is read through the
    /// engine's `crs:` mapping, which takes Lightroom's crop as stored. The embedded engine corrects a straightened one
    /// on a photo in the Normal orientation (LightroomCropReading); crop commands are refused on any Lightroom crop the
    /// document does not hold correctly (an angle or edge that can't be read, an orientation not Normal, the CLI path).
    nonisolated static func cropRefusal(_ xmp: SidecarReader?, document: String?, photo: LightroomCropReading.Photo?) -> String? {
        switch LightroomCropReading.outcome(xmp, document: document, photo: photo) {
        case .unaffected, .correct: nil
        case .corrected, .unresolved: EditWords.cropFromLightroom
        }
    }

    /// The CLI path holds no document, so a straightened crs-only crop is the wrong document in hand (`unresolved` here,
    /// `corrected` where there is one): the crop gate says refuse. A save is refused only for that narrow case: a non-zero
    /// (or unreadable) `CropAngle`. A crop at angle 0 is not what the CLI turns the wrong way, so it saves as before.
    nonisolated static func cliSaveRefusal(_ xmp: SidecarReader?, photo: LightroomCropReading.Photo?) -> String? {
        guard let xmp, xmp.lcSettings == nil, let angle = xmp.crsCrop["CropAngle"], LightroomCropReading.number(angle) != 0 else { return nil }
        return cropRefusal(xmp, document: nil, photo: photo) == nil ? nil : EditWords.notSavedCropFromLightroom
    }

    nonisolated static func cliSaveRefusal(of original: URL, sidecar: URL?) -> String? {
        cliSaveRefusal(LightroomCropReading.xmp(of: original, sidecar: sidecar), photo: LightroomCropReading.photo(original))
    }

    nonisolated static func cropRefusal(of original: URL, sidecar: URL?, document: String?) -> String? {
        cropRefusal(LightroomCropReading.xmp(of: original, sidecar: sidecar), document: document, photo: LightroomCropReading.photo(original))
    }

    // MARK: Editing

    /// E0: names the settings document in render arguments, ahead of the `--profile` and `--set` ones.
    static let documentFlag = "--lt-document"
    /// G1c: Film Grain for the embedded engine's `lt.grain` (its engine object as JSON, or `null`), always last. The CLI
    /// takes it off (it draws no Film Grain); an engine given no flag draws the one its photo opened with.
    static let grainFlag = "--lt-grain"

    nonisolated static func grainArguments(_ grain: GrainSettings?) -> [String] {
        let text = grain.flatMap { try? JSONSerialization.data(withJSONObject: $0.engineObject, options: [.sortedKeys]) }
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
        return [grainFlag, text]
    }

    /// G1d: a version 2+'s Film Grain (its stored `lt:grain` text) as render arguments: always named, `null` for none, so
    /// the photo's sidecar grain (version 1's) never shows on another version.
    nonisolated static func versionGrainArguments(_ text: String?) -> [String] { grainArguments(GrainSettings.read(text).grain) }

    /// The arguments with Film Grain off: a neural fill's input never carries grain (it would be filled into the patch).
    nonisolated static func withoutGrain(_ arguments: [String]) -> [String] {
        var rest = arguments
        if let index = rest.firstIndex(of: grainFlag) { rest.removeSubrange(index..<min(index + 2, rest.endIndex)) }
        return rest + grainArguments(nil)
    }

    /// The control values the engine renders with, as `--set` arguments, after the document when it must be named.
    var renderArguments: [String] { arguments(for: history.current.controls) }
    var edits: EditSettings { history.current.controls }
    /// E0: the engine's settings document the edits sit on, for the tools that edit it (nil on the CLI path, CURVE1).
    var document: String? { environment.runsCommands ? history.current.document : nil }
    /// A neural fill in flight counts: the first Undo stops it.
    var canUndo: Bool { cancelNeuralFill != nil || history.canUndo }
    var canRedo: Bool { history.canRedo }

    /// Unsaved edits exist: the quit warning's question.
    var hasUnsavedEdits: Bool {
        edits.overrides != savedOverrides || edits.profileEdit != savedProfile || history.current.document != savedDocument
            || history.current.neural != savedNeural || superDenoise != savedSuperDenoise || grain != savedGrain
    }

    /// Neural slice 3a: the strokes on the photo, oldest first.
    var neuralStrokes: [NeuralStroke] { history.current.neural }

    /// The document whenever the engine would otherwise start from something else: it differs from the one the last save
    /// started from (on disk is that, with its saved edits), or from the one opened (an undone command that was saved).
    /// Until a command is run it is neither, and the arguments are what they were before E0.
    private var documentToSend: String? { documentToSend(history.current.document) }

    private func documentToSend(_ document: String?) -> String? {
        // VC1b: the engine's own reading of the photo is the sidecar's, never a version's, so a version's is always named.
        if version != nil { return document }
        // HIST2: after a save at the Original the sidecar holds no `lc:settings`, so the engine would read Lightroom's.
        guard let document, savedAtOriginal || document != savedDocument || document != openedDocument else { return nil }
        return document
    }

    @ObservationIgnored private var straightenBases = StraightenBase()

    /// B4: while the Straighten slider holds a value, the document the angle turns from (always named then: what is on
    /// disk may be a crop an earlier angle shrank).
    private func documentToSend(_ document: String?, controls: EditSettings) -> String? {
        guard let document, controls.overrides[StraightenBase.control] != nil else { return documentToSend(document) }
        let base = straightenBases.sendable(document)
        return base == document ? documentToSend(document) : base
    }

    private func arguments(for controls: EditSettings) -> [String] {
        arguments(for: EditState(document: history.current.document, controls: controls, grain: history.current.grain))
    }

    private func arguments(for state: EditState) -> [String] {
        (documentToSend(state.document, controls: state.controls).map { [Self.documentFlag, $0] } ?? [])
            + state.controls.cliArguments(in: catalogue, forcingProfile: savedProfile != nil, forcingSaved: savedOverrides)
            + (state.grain != nil || savedGrain != nil || grainOnDisk ? Self.grainArguments(state.grain) : [])
    }

    /// What the engine starts from for these controls, as a save sends it (the profile included).
    private func engineEdits(_ controls: EditSettings, document: String?? = nil) -> EngineEdits {
        // A profile written earlier is on disk: a revert must say the photo's own again, or the engine reads the old one back.
        EngineEdits(document: documentToSend(document ?? history.current.document, controls: controls), overrides: controls.overrides(forcingSaved: savedOverrides, in: catalogue),
                    profile: controls.profileEdit ?? (savedProfile != nil && controls.baseProfileKnown ? controls.baseProfile : nil))
    }

    /// The step to another photo is held until Keep mine or Load theirs.
    var stepHeld: Bool {
        if case .conflict = saving { return true }
        return false
    }

    /// A change to the edits (a slider gesture, a reset). Starts or restarts the idle timer.
    @discardableResult
    func edit(gesture: String? = nil, _ change: (inout EditSettings) -> Void) -> Bool {
        if closed {
            let photo = original.lastPathComponent
            // P0-FIX: a slider or value edit on a closed session (the panel still drawn over it) goes to the photo opened
            // again, as the change it makes here, one step each; never kept here, where it would never be saved.
            guard let forward = forwardWhenClosed else {
                EditFlowLog.log.error("edit on \(photo, privacy: .public) after it was closed: dropped, nothing open to take it")
                return false
            }
            let before = history.current.controls
            var after = before
            change(&after)
            let catalogue = self.catalogue
            forward { live in
                live.edit { settings in
                    for id in Set(before.overrides.keys).union(after.overrides.keys) where before.overrides[id] != after.overrides[id] {
                        guard let control = catalogue[id] else { continue }
                        if after.overrides[id] == nil { _ = settings.reset(control) } else { _ = settings.set(control, to: after.value(control)) }
                    }
                    if after.profileEdit != before.profileEdit, let profile = after.profileEdit { _ = settings.setProfile(profile) }
                }
            }
            return false
        }
        finishCommandGesture()
        // Any edit that is not the preset being tried ends the trying: the next Amount move starts from these edits.
        if presetStart != nil, !(gesture?.hasPrefix("preset:") ?? false) { presetStart = nil }
        let didChange = history.apply(gesture: gesture) { change(&$0.controls) }
        if didChange {
            // A change with no gesture (a typed number, a reset, an assistive adjustment) is complete in itself: it
            // ends any drafting a missed end of drag left on.
            let moving = gesture != nil
            if interacting != moving { interacting = moving }
            changed()
        }
        return didChange
    }

    /// Picks the photo's profile: one undo step per pick. The engine keeps the Amount as it is.
    @discardableResult
    func pickProfile(_ id: String) -> Bool {
        endGesture()
        return edit { $0.setProfile(id) }
    }

    func endGesture() {
        history.endGesture()
        if interacting { interacting = false }
    }

    /// S3b-2: a slider or a preset's Amount is moving (an `edit(gesture:)` since the last `endGesture`), or a mask's slider
    /// (a command gesture that drafts), so the loupe
    /// asks the engine for quicker, rougher pictures until it ends. Separate from the undo grouping, which it leaves alone.
    private(set) var interacting = false

    /// The next preset ask starts from the edits as they are now (Apply, leaving the photo), not from before the one tried.
    func startPresetOver() { presetStart = nil }

    /// This preset is on the photo from moving its Amount and has not been kept (Apply) or left behind by another edit.
    func isTrying(_ preset: EditPreset) -> Bool {
        guard let kept = presetStart, kept.key == "preset:\(preset.id)" else { return false }
        return history.current != kept.state
    }

    // MARK: Presets

    /// The edits before the preset being tried, kept while its Amount is dragged so each value starts from there (never stacks).
    @ObservationIgnored private var presetStart: (key: String, state: EditState)?

    /// ED1: the Preset last applied to this photo: seeded by the loupe from picks.json, set by an apply that lands, and
    /// put back by an undo or redo across one (PresetSteps). Never written into the sidecar.
    private(set) var lastPreset: LastPreset?
    @ObservationIgnored private var presetSteps = PresetSteps<EditState>()
    /// Told of each change an apply, undo or redo makes to `lastPreset`, for the loupe to record it.
    @ObservationIgnored private var lastPresetChanged: ((LastPreset?) -> Void)?

    /// ED1: the record as LightTable holds it, and where to send changes; asks nothing of the engine.
    func seedLastPreset(_ recorded: LastPreset?, changed: @escaping (LastPreset?) -> Void) {
        lastPreset = recorded
        lastPresetChanged = changed
    }

    private func setLastPreset(_ preset: LastPreset?) {
        guard preset != lastPreset else { return }
        lastPreset = preset
        lastPresetChanged?(preset)
    }

    private func followPresetSteps() {
        if let record = presetSteps.record(at: history.current) { setLastPreset(record) }
    }
    @ObservationIgnored private var presetAsk = 0

    /// Applies a preset at an amount (percent) as one undo step; the same preset asked again within a gesture (its Amount
    /// dragged) replaces that step. A newer ask makes an older answer that comes back late count for nothing.
    /// Returns whether the edits changed. Saving is the session's own autosave, through SidecarWriter.
    @discardableResult
    func applyPreset(_ preset: EditPreset, amount: Int) async throws -> Bool {
        lastPresetDrop = nil
        guard !closed else {
            lastPresetDrop = PresetDropWords.closed
            notLanded(preset, PresetDropWords.closed)
            return false
        }
        let key = "preset:\(preset.id)"
        // While one is being tried, another preset is tried from the same edits (the first is replaced, not stacked on).
        let start = presetStart?.state ?? history.current
        presetStart = (key, start)
        presetAsk &+= 1
        let ask = presetAsk
        let seen = revision
        let answer = try await environment.preset(original, presetEdits(start), preset.file, preset.id, amount)
        // Any other change while the CLI was working (an edit, an undo, a reset) wins: this answer is dropped.
        guard ask == presetAsk, !closed, seen == revision else {
            if ask == presetAsk { lastPresetDrop = closed ? PresetDropWords.closed : PresetDropWords.editLanded }
            notLanded(preset, ask != presetAsk ? PresetDropWords.newerAsk : lastPresetDrop ?? "")
            return false
        }
        finishCommandGesture()
        var next = state(of: answer, over: start)
        // G1d: a preset with Film Grain sets it at the preset's Amount, as the engine scales the preset's own settings, on
        // the photo's own seed; one without leaves it.
        next.grain = grainLocked || preset.grain == nil ? start.grain : preset.grain?.presetApplied(over: start.grain, amount: amount)
        guard history.apply(gesture: key, { $0 = next }) else {
            notLanded(preset, "it changed nothing")
            return false
        }
        let applied = LastPreset(id: preset.id, name: preset.name)
        presetSteps.applied(applied, before: start, after: history.current, previous: lastPreset)
        setLastPreset(applied)
        if !interacting { interacting = true }
        changed()
        return true
    }

    /// P0-FIX: why the last preset apply did not land, in words to show (nil: it landed, changed nothing, or a newer apply
    /// of a preset took its place, which lands itself).
    private(set) var lastPresetDrop: String?

    /// P0-FIX: an apply that returns without landing, and why, to the EditFlow log.
    func notLanded(_ preset: EditPreset, _ reason: String) {
        let (name, photo) = (preset.name, original.lastPathComponent)
        EditFlowLog.log.notice("preset \(name, privacy: .public) not applied to \(photo, privacy: .public): \(reason, privacy: .public)")
    }

    /// Slice 2b: the `--set` arguments a render of this preset at this amount would use, over the same start Apply uses.
    /// Pure: nothing in the session changes (no step, no revision, no save). nil when an edit lands while the engine works.
    /// Starts from the edits as they are now, because a click on a row always starts over from there; a tried preset's
    /// own start would show a row over edits the click never uses.
    func presetPreviewArguments(_ preset: EditPreset, amount: Int) async throws -> [String]? {
        let start = history.current
        let seen = revision
        let answer = try await environment.preset(original, presetEdits(start), preset.file, preset.id, amount)
        guard !closed, seen == revision else {
            notLanded(preset, "preview dropped, " + (closed ? PresetDropWords.closed : PresetDropWords.editLanded))
            return nil
        }
        return arguments(for: state(of: answer, over: start))
    }

    /// A preset starts from the same document, profile and control values a render would: over the picked profile, and
    /// no profile at all while the base is unknown and none is picked (never an assumed `lc.color`).
    /// The start's document is always sent when there is one, as `perform` does: left to be re-read from the sidecar it could
    /// already hold an earlier save of the preset being tried.
    private func presetEdits(_ start: EditState) -> EngineEdits {
        var edits = engineEdits(start.controls, document: start.document)
        edits.document = start.document
        return edits
    }

    /// The picked profile the preset preview is made over (nil: the photo's own); part of the preview's cache key.
    var previewProfile: String? { engineEdits(edits).profile }

    // MARK: Copy and paste settings (FB3)

    /// Every control's value, the profile and the document with the edits folded in, as Copy Settings keeps them (all
    /// groups; the sheet picks). The document comes from the engine (nothing is saved by asking); nil on the CLI path.
    func copySnapshot() async throws -> EditClipboard {
        endGesture()
        let controls = edits
        var values: [String: Double] = [:]
        for control in catalogue.controls { values[control.id] = controls.value(control) }
        let profile = controls.profile == EditSettings.unknownProfile ? nil : controls.profile
        var document: String?
        if let current = self.document {
            var sent = engineEdits(controls)
            sent.document = controls.overrides[StraightenBase.control] != nil ? straightenBases.sendable(current) : current
            let developed = try await environment.develop(original, sent, nil)
            document = developed.document
            values.merge(developed.controls.filter { catalogue[$0.key] != nil }) { _, engine in engine }
        }
        let groups = EditCopyGroups.groups(for: catalogue)
        var unavailable = document == nil ? Set(groups.filter(\.needsDocument).map(\.id)) : []
        if document != nil, await settledCropRefusal() != nil { unavailable.insert("geometry") }
        var clip = EditClipboard(values: values, profile: profile, document: document,
                                 superDenoise: superDenoiseLocked ? nil : superDenoise, grain: grain, grainLocked: grainLocked,
                                 groups: [], unavailable: unavailable)
        clip.highlights = takesHighlights ? document.map(HighlightsLook.shown) : nil
        return clip
    }

    /// Lays the clipboard's groups over these edits as ONE undo step; unticked groups are untouched. With a document on
    /// both sides the ticked groups' document keys are taken whole from the copy (removed where the copy has them at
    /// their default) and the engine reads the result; without, only the controls and the profile are pasted. Super
    /// Denoise (Detail) is set as its own switch does it, outside undo. False when nothing changed or an edit landed meanwhile.
    /// PASTE-LOG: why the last `paste` was dropped (returned false with something to paste), nil when it applied or
    /// simply changed nothing.
    @ObservationIgnored private(set) var lastPasteDrop: String?

    @discardableResult
    func paste(_ clip: EditClipboard) async throws -> Bool {
        lastPasteDrop = nil
        // P0-FIX: never onto a closed session, where it would never be saved.
        guard !closed else { lastPasteDrop = PasteWords.closed; return false }
        finishCommandGesture()
        endGesture()
        presetStart = nil
        let groups = EditCopyGroups.groups(for: catalogue)
        let start = history.current
        let ticked = clip.pastable(groups, targetHasDocument: environment.runsCommands && start.document != nil)
        var controls = start.controls.pasting(clip, ticked: ticked, groups: groups, in: catalogue)
        // 207-A: Match to This Frame's Classic Denoise, the only part of Detail it carries.
        let classic = clip.classicDenoise && !ticked.contains("detail") && !start.superDenoise.on ? catalogue[DenoiseWords.classicID] : nil
        if let classic { controls.set(classic, to: clip.values[classic.id] ?? classic.defaultValue) }
        let keys = EditCopyGroups.documentKeys(of: ticked, groups: groups)
        var next = EditState(document: start.document, controls: controls, neural: start.neural, superDenoise: start.superDenoise,
                             grain: start.grain)
        if environment.runsCommands, let document = start.document, let source = clip.document, !keys.isEmpty {
            let turns = start.controls.overrides[StraightenBase.control] != nil
            guard let whole = EditCopyGroups.pastedDocument(source, over: turns ? straightenBases.sendable(document) : document, keys: keys),
                  let patched = classic == nil ? whole : EditCopyGroups.pastedClassicDenoise(source, over: whole)
            else { lastPasteDrop = PasteWords.unreadable; return false }
            // The document is the copy's for the ticked groups: their control values go in through it, never over it.
            let pasted = Set(EditCopyGroups.controlIDs(of: ticked, groups: groups, in: catalogue) + (classic.map { [$0.id] } ?? []))
            var sent = engineEdits(controls)
            // The process is never pasted, so highlights the copy leaves to its own process are named where this one differs.
            sent.document = ticked.contains("profile") && takesHighlights ? HighlightsLook.keeping(clip.highlights, in: patched) : patched
            sent.overrides = sent.overrides.filter { !pasted.contains($0.key) }
            if ticked.contains("profile") { sent.profile = nil }
            let seen = revision
            let result = try await environment.develop(original, sent, nil)
            guard !closed, seen == revision else { lastPasteDrop = closed ? PasteWords.closed : PasteWords.editLanded; return false }
            next = state(of: result)
        }
        // HIST2: Neural Denoise (Detail) goes in the same undo step.
        if ticked.contains("detail"), let setting = clip.superDenoise, !superDenoiseLocked { next.superDenoise = setting }
        // G1c: Film Grain with Vignette and grain, in the same step; never the source's seed (Q4).
        if ticked.contains(EditCopyGroups.grainGroup), !clip.grainLocked, !grainLocked { next.grain = clip.grain?.pasted(over: start.grain) }
        let changedEdits = history.apply { $0 = next }
        if changedEdits { changed() }
        return changedEdits
    }

    /// MCP-VERSIONS-REARRANGE: strokes, Neural Denoise or Film Grain this build can't write (a newer LightTable's): a
    /// whole edit can't be taken over it, or given away from it, without leaving part of it behind.
    var holdsUnwritablePart: Bool { neuralWriteRefusal != nil || superDenoiseLocked || grainLocked }

    /// MCP-VERSIONS-REARRANGE: another version's whole edit (its settings document, strokes, Neural Denoise and Film
    /// Grain, the seed kept) taken as ONE undo step, as Paste with every group takes a copy; saved by this version's own
    /// save, so Make main swaps two versions through the sidecar's writer and the version store as the editor saves them.
    /// Throws, changing nothing, on the CLI path or when either side holds a part this build can't write. False when
    /// nothing changed or an edit landed while the engine worked.
    @discardableResult
    func adopt(_ edit: VersionEdit) async throws -> Bool {
        guard !closed else { return false }
        guard environment.runsCommands, history.current.document != nil else { throw RenderEngineError.other(VersionWords.needsEngine) }
        let denoise = SuperDenoiseSettings.read(edit.superDenoise)
        let grain = GrainSettings.read(edit.grain)
        guard !holdsUnwritablePart, case let .strokes(strokes) = NeuralStrokesFile.read(edit.neuralStrokes), denoise.writable, grain.writable else {
            throw RenderEngineError.other(VersionWords.partsTooNew)
        }
        finishCommandGesture()
        endGesture()
        presetStart = nil
        let seen = revision
        let result = try await environment.develop(original, EngineEdits(document: edit.document), nil)
        guard !closed, seen == revision else { return false }
        var next = state(of: result)
        next.neural = strokes
        next.superDenoise = denoise.settings
        next.grain = grain.grain
        let changedEdits = history.apply { $0 = next }
        if changedEdits { changed() }
        return changedEdits
    }

    // MARK: Engine commands (E0)

    /// Runs one engine command (crop, masks and the like: an id the wrapper allows, its parameters as JSON) on the edits
    /// as they are, as one undo step. The engine's settings document after it is the new state, with the control edits
    /// folded in (the controls' values are the engine's). The engine's own undo (`edit.*`) is never used: undo is this
    /// session's stack. Throws without changing anything when the engine holds no document (the CLI path) or refuses.
    /// Returns false when an edit landed while the engine worked (that edit wins) or nothing changed.
    /// `gesture`: a command made as part of an open command gesture (a crop drag), so the gesture is one undo step;
    /// false without sending anything when that gesture has ended or been cancelled. Without one, any open gesture ends.
    @discardableResult
    func perform(_ command: String, params: String = "{}", in gesture: CommandGesture? = nil) async throws -> Bool {
        guard !command.hasPrefix("edit.") else { throw RenderEngineError.other("\(command) is not used: undo is LightTable's own.") }
        if command.hasPrefix("crop.") || command.hasPrefix("photo."), let reason = await settledCropRefusal() { throw CropRefused(reason: reason) }
        guard let document = self.document else { throw RenderEngineError.other("Editing tools are not available here.") }
        let ask: Int
        if let gesture {
            guard var open = openGesture, open.id == gesture.id else { return false }
            open.sent += 1
            openGesture = open
            ask = open.sent
        } else {
            finishCommandGesture()
            endGesture()
            ask = 0
        }
        presetStart = nil
        let seen = revision
        // The whole document goes in, so the command starts from exactly these edits whatever is on disk.
        var sent = engineEdits(edits)
        // B4: an angle change turns the crop the angle was turned from, never one an earlier angle already shrank.
        let turns = StraightenBase.turnsAngle(command) || edits.overrides[StraightenBase.control] != nil
        sent.document = turns ? straightenBases.sendable(document) : document
        let result = try await environment.develop(original, sent, EngineCommand(id: command, params: params))
        straightenBases.record(result.document, sent: document, command: command)
        guard !closed else { return false }
        if let gesture {
            // Every other change ends the gesture, so while it is open the only changes are its own answers: the one
            // to keep is the newest it sent. After its end (or cancel) an answer counts for nothing.
            guard let open = openGesture, open.id == gesture.id, open.sent == ask else { return false }
        } else {
            guard seen == revision else { return false }
        }
        let next = state(of: result)
        guard history.apply(gesture: gesture.map { "command:\($0.id)" }, { $0 = next }) else { return false }
        if openGesture?.drafts == true, !interacting { interacting = true }
        changed()
        return true
    }

    // MARK: Reset (crop slice)

    /// the decision (2026-11-22): Reset also clears the flips. true sends `crop.reset` (the engine's default `Crop`:
    /// rectangle, straighten angle, aspect lock and flips); the rotation stays. false would keep the flips, sending
    /// `crop.set` plus `crop.aspect free` instead. This one line is the whole switch.
    nonisolated static let resetAlsoClearsFlips = CropFrame.resetAlsoClearsFlips

    /// Crop and straighten back to the whole picture with the lock free, as ONE undo step. Returns whether anything changed.
    @discardableResult
    func resetCrop() async throws -> Bool {
        let before = history.current.document
        let gesture = beginCommandGesture()
        defer { endCommandGesture(gesture) }
        if Self.resetAlsoClearsFlips {
            try await perform("crop.reset", in: gesture)
        } else {
            try await perform("crop.set", params: #"{"rect":[0,0,1,1],"angle":0}"#, in: gesture)
            try await perform("crop.aspect", params: #"{"aspect":"free"}"#, in: gesture)
        }
        return history.current.document != before
    }

    /// SM1, Auto straighten (`crop.autoStraighten`): the engine levels the photo by its horizon or upright lines, as one
    /// undo step. False when it found none to level by (or an edit landed meanwhile).
    @discardableResult
    func autoStraighten() async throws -> Bool { try await perform("crop.autoStraighten") }

    // MARK: Remove Hot Pixels (SM1)

    /// The engine's on/off `detail.nr_outliers`, which it leaves out of the document while off. nil on the CLI path.
    var removesHotPixels: Bool? {
        guard let document, let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? NSDictionary else { return nil }
        return (object.value(forKeyPath: "detail.nr_outliers") as? Bool) ?? false
    }

    /// Turns Remove Hot Pixels on or off through `develop.merge`, as one undo step. False when nothing changed.
    @discardableResult
    func setRemovesHotPixels(_ on: Bool) async throws -> Bool {
        try await perform("develop.merge", params: #"{"settings":{"detail":{"nr_outliers":\#(on)}}}"#)
    }

    // MARK: Adobe-like base (BASE1)

    /// BASE1 (temporary, see upstream #3992/#1371 area; drop when fixed upstream): the document's `profile.standard_base`,
    /// a raw's base on one fixed Adobe-Standard-like curve instead of the one fitted to its camera JPEG. Absent reads as
    /// off (the engine leaves it out when off). nil on the CLI path, which holds no document.
    var standardBaseOn: Bool? {
        guard let document, let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? NSDictionary else { return nil }
        return (object.value(forKeyPath: "profile.standard_base") as? Bool) ?? false
    }

    /// Switches the Adobe-like base through `develop.merge`, as one undo step. False when nothing changed.
    @discardableResult
    func setStandardBase(_ on: Bool) async throws -> Bool {
        try await perform("develop.merge", params: #"{"settings":{"profile":{"standard_base":\#(on)}}}"#)
    }

    // MARK: Highlights (HIGHLIGHTS-MENU)

    /// Whether this photo has the Highlight style choice at all: a raw, not Apple ProRAW.
    @ObservationIgnored private(set) lazy var takesHighlights = HighlightsLook.applies(to: original)

    /// The photo's Highlight style. nil where there is no choice, on a process older than it, and on the CLI path, which
    /// holds no document.
    var highlights: HighlightsLook? {
        guard let document, takesHighlights else { return nil }
        return HighlightsLook.choice(inSettings: document)
    }

    /// Names the highlights (`profile.highlights`) through `develop.merge`, as one undo step. False when nothing changed.
    @discardableResult
    func setHighlights(_ look: HighlightsLook) async throws -> Bool {
        guard let document, highlights != nil, HighlightsLook.stored(inSettings: document) != look else { return false }
        return try await perform("develop.merge", params: look.mergeParams)
    }

    // MARK: Section eyes (EYE1)

    /// Whether an engine section (`SectionEye`) shows on the photo. nil on the CLI path, which holds no document.
    func sectionOn(_ section: String) -> Bool? { SectionEye.isOn(section, document: document) }

    /// Shows or hides a section's adjustments through `develop.merge`, as one undo step; its values stay as they are.
    /// False when nothing changed.
    @discardableResult
    func setSection(_ section: String, on: Bool) async throws -> Bool {
        guard let params = SectionEye.mergeParams(section, on: on, document: document) else { return false }
        return try await perform("develop.merge", params: params)
    }

    /// A control was set (a drag ended, a typed number): a section whose eye is off is shown again, as Lightroom does,
    /// as its own undo step after the edit.
    func controlMovedInSection(_ id: String) {
        guard let section = SectionEye.section(forControl: id), sectionOn(section) == false else { return }
        Task { _ = try? await setSection(section, on: true) }
    }

    // MARK: Lens profile (LENS1b)

    /// The document's `optics.lens_profile`. nil on the CLI path, which holds no document.
    var lensProfileOn: Bool? { document.map(LensProfileMigration.isOn) }

    /// Switches the lens profile through `develop.merge`, as one undo step, named `label` when given (else as any edit
    /// is named). False when nothing changed.
    @discardableResult
    func setLensProfile(_ on: Bool, label: String? = nil) async throws -> Bool {
        guard try await perform("develop.merge", params: #"{"settings":{"optics":{"lens_profile":\#(on)}}}"#) else { return false }
        if let label { addSpecial(.edit, label) }
        return true
    }

    // MARK: AI Defringe (DF1)

    /// The engine's per-photo AI Defringe switch (`AIDefringe.isOn`). nil on the CLI path, which holds no document.
    var aiDefringeOn: Bool? { AIDefringe.isOn(document) }

    /// Turns AI Defringe on or off through `develop.merge`, as one undo step. False when nothing changed.
    @discardableResult
    func setAIDefringe(_ on: Bool) async throws -> Bool {
        try await perform("develop.merge", params: AIDefringe.mergeParams(on: on, document: document))
    }

    // MARK: Lens Blur subject (LB1)

    /// Vision is looking for the subject (the Subject button waits).
    private(set) var findingLensBlurSubject = false
    /// The last look found no subject.
    private(set) var lensBlurSubjectMissing = false
    /// Looked once on its own this session: Amount moves after that never look again (the button still does).
    @ObservationIgnored private var lensBlurSubjectLooked = false

    /// Lens Blur's Amount was set: the first time it is above 0 with nothing in focus, the subject is found and kept in
    /// focus (`findLensBlurSubject`); LB3: the first time with no stored depth map and the model downloaded, the depth is
    /// estimated and stored too. Both together are one undo step (`prepareLensBlur`).
    func lensBlurAmountMoved() {
        guard environment.runsCommands, let amount = catalogue[LensBlurSubject.amountID].map({ edits.value($0) }), amount > 0 else { return }
        let subject = !lensBlurSubjectLooked && !LensBlurSubject.hasFocus(document)
        let wantsDepth = !lensBlurDepthLooked && !LensBlurDepth.hasMap(document)
        let model = wantsDepth ? environment.depthModel() : nil
        let depth = wantsDepth && (model != nil || hasRecordedLensBlurDepth)
        guard subject || depth else { return }
        if subject { lensBlurSubjectLooked = true }
        if depth { lensBlurDepthLooked = true }
        Task { _ = try? await prepareLensBlur(subject: subject, depth: depth, depthModel: model) }
    }

    /// LB3: estimated once per session on its own (a failed or overtaken try is not repeated).
    @ObservationIgnored private var lensBlurDepthLooked = false

    /// LB6: whether the photo carries a depth its camera recorded, read once per session.
    @ObservationIgnored private var recordedLensBlurDepth: Bool?
    var hasRecordedLensBlurDepth: Bool {
        if let known = recordedLensBlurDepth { return known }
        let found = RecordedAux.hasDepth(original)
        recordedLensBlurDepth = found
        return found
    }

    /// Finds the subject (when `subject`) and the depth (when `depth`) from one reading of the photo, then keeps the
    /// subject in focus and stores the depth as ONE undo step. LB6: what the camera recorded wins (its portrait matte, its
    /// depth); else Vision finds the subject and `depthModel` estimates the depth. False when neither changed anything,
    /// or an edit landed meanwhile.
    @discardableResult
    func prepareLensBlur(subject: Bool, depth: Bool = true, depthModel: URL?) async throws -> Bool {
        guard subject || depth else { return false }
        if subject {
            guard !findingLensBlurSubject else { return false }
            findingLensBlurSubject = true
        }
        defer { if subject { findingLensBlurSubject = false } }
        let original = original, document = document
        let (matte, found) = try await Task.detached(priority: .userInitiated) { () -> (CGImage?, DepthMap?) in
            var matte = subject ? LensBlurSubject.recordedMatte(of: original, document: document) : nil
            var map = depth ? LensBlurDepth.recorded(of: original, document: document) : nil
            let needsVision = subject && matte == nil, needsModel = depth && map == nil && depthModel != nil
            guard needsVision || needsModel else { return (matte, map) }
            guard let picture = LensBlurSubject.picture(of: original, document: document) else { return (matte, map) }
            if needsVision { matte = try await VisionRequests.subjectMatte(picture) }
            if needsModel, let depthModel { map = try DepthEstimator(modelURL: depthModel).depthMap(picture) }
            return (matte, map)
        }.value
        if subject { lensBlurSubjectMissing = matte == nil }
        return try await storeLensBlur(matte: matte, depth: found)
    }

    /// Keeps `matte` in focus (as `focusLensBlur(on:)`) and stores `depth` (`lensBlur.setDepth`), whichever are given, as
    /// ONE undo step. False when nothing changed or an edit landed meanwhile.
    @discardableResult
    func storeLensBlur(matte: CGImage?, depth: DepthMap?) async throws -> Bool {
        let focus = matte.flatMap(LensBlurSubject.segMask).flatMap { LensBlurSubject.mergeParams(document: document, seg: $0) }
        let stored = depth.flatMap(LensBlurDepth.setDepthParams)
        switch (focus, stored) {
        case (nil, nil): return false
        case let (focus?, nil): return try await focusLensBlur(params: focus)
        case let (nil, stored?):
            guard try await perform("lensBlur.setDepth", params: stored) else { return false }
            addSpecial(.edit, LensBlurDepth.label)
            return true
        case let (focus?, stored?):
            let gesture = beginCommandGesture()
            do {
                guard try await perform("develop.merge", params: focus, in: gesture),
                      try await perform("lensBlur.setDepth", params: stored, in: gesture) else {
                    cancelCommandGesture(gesture)
                    return false
                }
            } catch {
                cancelCommandGesture(gesture)
                throw error
            }
            endCommandGesture(gesture)
            addSpecial(.edit, LensBlurSubject.maskName)
            return true
        }
    }

    /// Finds the photo's subject with Vision and keeps it in focus (`focusLensBlur(on:)`). False when Vision found none,
    /// or an edit landed meanwhile.
    @discardableResult
    func findLensBlurSubject() async throws -> Bool {
        guard !findingLensBlurSubject else { return false }
        findingLensBlurSubject = true
        defer { findingLensBlurSubject = false }
        let original = original, document = document
        let matte = try await Task.detached(priority: .userInitiated) { try await LensBlurSubject.matte(of: original, document: document) }.value
        lensBlurSubjectMissing = matte == nil
        guard let matte else { return false }
        return try await focusLensBlur(on: matte)
    }

    /// Puts `matte` (grey, white in focus, over the uncropped upright photo) in focus as the "Lens Blur Subject" mask,
    /// replacing only that mask, as ONE undo step. False when nothing changed or an edit landed meanwhile.
    @discardableResult
    func focusLensBlur(on matte: CGImage) async throws -> Bool {
        guard let seg = LensBlurSubject.segMask(matte), let params = LensBlurSubject.mergeParams(document: document, seg: seg) else { return false }
        return try await focusLensBlur(params: params)
    }

    private func focusLensBlur(params: String) async throws -> Bool {
        guard try await perform("develop.merge", params: params) else { return false }
        addSpecial(.edit, LensBlurSubject.maskName)
        return true
    }

    // MARK: Lens Blur refine brushes and shape (LB2)

    /// One Focus or Blur brush stroke (points normalised to the uncropped oriented photo, the masks' frame) as ONE undo
    /// step; with Lens Blur off, switching it on is part of that step. False when nothing changed or an edit landed.
    @discardableResult
    func paintLensBlur(_ mode: LensBlurBrushMode, points: [CGPoint], size: Double, feather: Double, flow: Double) async throws -> Bool {
        guard let stroke = LensBlurBrush.strokeParams(mode, points: points, size: size, feather: feather, flow: flow) else { return false }
        guard let on = LensBlurBrush.switchOnParams(document) else { return try await perform("lensBlur.brushStroke", params: stroke) }
        let gesture = beginCommandGesture()
        do {
            guard try await perform("develop.merge", params: on, in: gesture),
                  try await perform("lensBlur.brushStroke", params: stroke, in: gesture) else {
                cancelCommandGesture(gesture)
                return false
            }
        } catch {
            cancelCommandGesture(gesture)
            throw error
        }
        endCommandGesture(gesture)
        return true
    }

    /// Removes both brushes' strokes and nothing else, as one undo step. False when there were none.
    @discardableResult
    func resetLensBlurBrushes() async throws -> Bool {
        guard LensBlurBrush.strokeCount(document) > 0 else { return false }
        return try await perform("lensBlur.brushReset")
    }

    /// What stays in focus without the brushes: the subject (Auto) or a fixed shape, as one undo step.
    @discardableResult
    func setLensBlurShape(_ shape: LensBlurShape) async throws -> Bool {
        guard LensBlurBrush.shape(document) != shape, let params = LensBlurBrush.shapeParams(shape, document: document) else { return false }
        return try await perform("develop.merge", params: params)
    }

    /// LB5: Lens Blur's Bokeh shape through `develop.merge`, as one undo step. False when nothing changed.
    @discardableResult
    func setLensBlurBokeh(_ bokeh: LensBlurBokeh) async throws -> Bool {
        guard document != nil, LensBlurBrush.bokeh(document) != bokeh, let params = LensBlurBrush.bokehParams(bokeh) else { return false }
        return try await perform("develop.merge", params: params)
    }

    // MARK: Lens Blur focal range (LB4)

    /// The depth is being estimated for Focus › Depth (the picker waits).
    private(set) var estimatingLensBlurDepth = false

    /// Focus › Subject or Depth, as one undo step. Depth on a photo with no stored map estimates one first (with the
    /// model downloaded), and storing it is part of the same step. False when nothing changed or it could not be done.
    @discardableResult
    func useLensBlurDepth(_ on: Bool) async throws -> Bool {
        guard on else {
            guard LensBlurFocalRange.usesDepth(document), let params = LensBlurFocalRange.subjectParams(document: document) else { return false }
            return try await perform("develop.merge", params: params)
        }
        if let grid = LensBlurDepthGrid(document: document) {
            guard let params = LensBlurFocalRange.depthOnParams(document: document, grid: grid, subject: LensBlurFocalRange.storedSubject(document))
            else { return false }
            return try await perform("develop.merge", params: params)
        }
        let model = environment.depthModel()
        guard !estimatingLensBlurDepth, model != nil || hasRecordedLensBlurDepth else { return false }
        estimatingLensBlurDepth = true
        defer { estimatingLensBlurDepth = false }
        let original = original, before = document
        let map = try await Task.detached(priority: .userInitiated) { try LensBlurDepth.depth(of: original, document: before, model: model) }.value
        guard let map, let stored = LensBlurDepth.setDepthParams(map),
              let grid = LensBlurDepthGrid(width: map.width, height: map.height, bytes: map.bytes),
              let params = LensBlurFocalRange.depthOnParams(document: document, grid: grid, subject: LensBlurFocalRange.storedSubject(document))
        else { return false }
        return try await performTogether([("lensBlur.setDepth", stored), ("develop.merge", params)], label: LensBlurFocalRange.label)
    }

    /// The commands as ONE undo step, in order; none kept when one fails.
    private func performTogether(_ commands: [(String, String)], label: String) async throws -> Bool {
        let gesture = beginCommandGesture()
        do {
            for (command, params) in commands {
                guard try await perform(command, params: params, in: gesture) else {
                    cancelCommandGesture(gesture)
                    return false
                }
            }
        } catch {
            cancelCommandGesture(gesture)
            throw error
        }
        endCommandGesture(gesture)
        addSpecial(.edit, label)
        return true
    }

    /// A click on the photo (`point` in the masks' frame): focus at the stored depth there. False without a map.
    @discardableResult
    func focusLensBlurDepth(at point: CGPoint) async throws -> Bool {
        guard let grid = LensBlurDepthGrid(document: document),
              let params = LensBlurFocalRange.clickParams(at: point, grid: grid, document: document) else { return false }
        return try await perform("develop.merge", params: params)
    }

    /// A box dragged on the photo (screen points of `frame`): the depths inside it in focus. False without a map.
    @discardableResult
    func focusLensBlurDepth(boxFrom a: CGPoint, to b: CGPoint, frame: LensBlurDepthFrame) async throws -> Bool {
        guard let grid = LensBlurDepthGrid(document: document), let span = LensBlurFocalRange.boxSpan(from: a, to: b, frame: frame, grid: grid),
              let params = LensBlurFocalRange.rangeParams(span, document: document) else { return false }
        return try await perform("develop.merge", params: params)
    }

    /// Focus › Depth's Subject button: the subject's depths in focus. The stored subject when there is one, else Vision
    /// finds it and its mask is added in the same step. False without a map or a subject.
    @discardableResult
    func focusLensBlurDepthOnSubject() async throws -> Bool {
        guard let grid = LensBlurDepthGrid(document: document) else { return false }
        if let seg = LensBlurFocalRange.storedSubject(document) {
            guard let span = LensBlurFocalRange.subjectSpan(seg, grid: grid),
                  let params = LensBlurFocalRange.rangeParams(span, document: document) else { return false }
            return try await perform("develop.merge", params: params)
        }
        guard !findingLensBlurSubject else { return false }
        findingLensBlurSubject = true
        defer { findingLensBlurSubject = false }
        let original = original, before = document
        let matte = try await Task.detached(priority: .userInitiated) { try await LensBlurSubject.matte(of: original, document: before) }.value
        lensBlurSubjectMissing = matte == nil
        guard let seg = matte.flatMap(LensBlurSubject.segMask), let span = LensBlurFocalRange.subjectSpan(seg, grid: grid),
              let params = LensBlurSubject.mergeParams(document: document, seg: seg,
                                                      lensBlur: LensBlurFocalRange.depthFields(span, document: document)) else { return false }
        return try await focusLensBlur(params: params)
    }

    // MARK: Process (ENG1)

    /// The rendering process the edits are read by: the document's `process`, 1 when it has none (settings saved before
    /// process versions existed). nil on the CLI path, which holds no document.
    var process: Int? {
        document.flatMap(Self.process(inSettings:))
    }

    nonisolated static func process(inSettings document: String) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any] else { return nil }
        return (object["process"] as? NSNumber)?.intValue ?? 1
    }

    /// The edits are on an older process than the engine's own: Update to Current Process applies.
    var needsProcessUpdate: Bool { process.map { $0 < EmbeddedRenderEngine.currentProcess } ?? false }

    /// Update to Current Process (`develop.updateProcess`): the edits move onto the engine's newest process, the sliders
    /// keeping their values, as one undo step. The look can change. False when already current or an edit won meanwhile.
    /// HIGHLIGHTS-MENU: a raw on V5 to V1006 that names no highlights has Vivid lights named in the same step, or the
    /// current process would turn them smooth. Named first, so a failure never leaves the process moved without it.
    @discardableResult
    func updateProcess() async throws -> Bool {
        guard needsProcessUpdate, let document else { return false }
        guard LightCraft.isRaw(original), HighlightsLook.needsNaming(inSettings: document) else {
            return try await perform("develop.updateProcess")
        }
        let gesture = beginCommandGesture()
        do {
            try await perform("develop.merge", params: HighlightsLook.vividLights.mergeParams, in: gesture)
            guard openGesture?.id == gesture.id else { return false }
            guard self.document.flatMap(HighlightsLook.stored) == .vividLights else {
                throw RenderEngineError.other(EditWords.highlightsNotKept)
            }
            guard try await perform("develop.updateProcess", in: gesture) else {
                cancelCommandGesture(gesture)
                return false
            }
            endCommandGesture(gesture)
            return true
        } catch {
            cancelCommandGesture(gesture)
            throw error
        }
    }

    // MARK: Spots (heal engine)

    /// The document's spots, by the engine's index (nil: a mode this build does not know). Empty on the CLI path.
    var spots: [HealSpot?] {
        guard let document else { return [] }
        // HEAL-UX-c: the heal overlay asks several times per pointer move; the document is parsed once per change.
        if let parsed = parsedSpots, parsed.document == document { return parsed.spots }
        let spots = HealSpot.spots(inSettings: document)
        parsedSpots = (document, spots)
        return spots
    }
    @ObservationIgnored private var parsedSpots: (document: String, spots: [HealSpot?])?

    // MARK: Masks

    /// The document's masks, parsed once per document. None on the CLI path.
    var masks: PhotoMasks {
        guard let document else { return PhotoMasks() }
        if let parsed = parsedMasks, parsed.document == document { return parsed.masks }
        let masks = PhotoMasks(document: document)
        parsedMasks = (document, masks)
        return masks
    }
    @ObservationIgnored private var parsedMasks: (document: String, masks: PhotoMasks)?

    /// Where `points` of the picture as it is cropped and corrected now (fractions of it) are in the frame masks are kept in.
    func maskPlace(_ points: [CGPoint]) async throws -> (points: [CGPoint?], size: CGSize) {
        try await environment.maskPlace(original, renderArguments, points)
    }

    /// A new linear or radial mask round `middle` of that picture, as one undo step.
    func addMask(_ shape: MaskPlace.Shape, at middle: CGPoint = CGPoint(x: 0.5, y: 0.5)) async throws -> Bool {
        let place = try await maskPlace(MaskPlace.picturePoints(shape, at: middle))
        guard let params = MaskPlace.params(shape, points: place.points, size: place.size) else {
            throw RenderEngineError.other("That part of the picture has no place in the photo.")
        }
        return try await perform("mask.add", params: params)
    }

    /// The document's framing (orientation, crop, straighten, flips) for a picture decoded at `source`, parsed once per
    /// document (HEAL-UX-c: the heal overlay builds its frame on every pointer move).
    func framing(source: CGSize) -> EditGeometry? {
        guard let document else { return nil }
        if let parsed = parsedFraming, parsed.document == document {
            return parsed.geometry.map { var g = $0; g.source = source; return g }
        }
        let geometry = EditGeometry(settings: document, source: source)
        parsedFraming = (document, geometry)
        return geometry
    }
    @ObservationIgnored private var parsedFraming: (document: String, geometry: EditGeometry?)?

    /// Moves spot `index` so its first point is at `target` (its source goes with it). `spot.update` moves by an offset,
    /// so the offset is taken from the document this very call sends: every move of a drag lands at its own pointer,
    /// never on top of an earlier answer. False when there is no such spot or the move changed nothing.
    @discardableResult
    func moveSpot(_ index: Int, to target: CGPoint, in gesture: CommandGesture? = nil) async throws -> Bool {
        guard spots.indices.contains(index), let centre = spots[index]?.centre else { return false }
        let move = [target.x - centre.x, target.y - centre.y]
        guard move != [0, 0] else { return false }
        let params = try JSONSerialization.data(withJSONObject: ["index": index, "move": move] as [String: Any])
        return try await perform("spot.update", params: String(decoding: params, as: UTF8.self), in: gesture)
    }

    // MARK: Neural strokes (slice 3a)

    /// Adds one neural stroke as ONE undo step, to the edits as they are now (a slider moved while the fill ran is
    /// kept, never undone with it). False when the photo's strokes can't be changed (`neuralWriteRefusal`).
    @discardableResult
    func addNeuralStroke(_ s: NeuralStroke) -> Bool {
        neuralStep { $0.append(s) }
    }

    /// S2: the stroke `id` off the photo as ONE undo step (Undo puts it back in its place). Its patch file stays on disk,
    /// as for a redo. False when there is no such stroke or the strokes can't be changed (`neuralWriteRefusal`: a newer
    /// build's strokes are never touched).
    @discardableResult
    func deleteNeuralStroke(_ id: String) -> Bool {
        guard neuralStrokes.contains(where: { $0.id == id }) else { return false }
        return neuralStep { $0.removeAll { $0.id == id } }
    }

    /// Neural slice 3e: puts `s` where the stroke `id` is (same place in the list), as ONE undo step, so Undo brings the
    /// old stroke back. False when that stroke is gone or the photo's strokes can't be changed.
    @discardableResult
    func replaceNeuralStroke(_ id: String, with s: NeuralStroke) -> Bool {
        guard neuralStrokes.contains(where: { $0.id == id }) else { return false }
        return neuralStep { strokes in
            if let i = strokes.firstIndex(where: { $0.id == id }) { strokes[i] = s }
        }
    }

    /// Every neural stroke off the photo, as ONE undo step. False when there were none or they can't be changed.
    @discardableResult
    func clearNeuralStrokes() -> Bool {
        neuralStep { $0.removeAll() }
    }

    /// Slice 3f: every neural stroke off the photo inside the open command gesture `gesture`, so they leave in the same
    /// undo step as the gesture's own changes (Remove all) and a cancel of the gesture brings them back too. The patch
    /// files stay on disk (undo needs them). False when there were none, `gesture` is not the open one, or the photo's
    /// strokes can't be changed (`neuralWriteRefusal`).
    @discardableResult
    func clearNeuralStrokes(in gesture: CommandGesture) -> Bool {
        guard neuralWriteRefusal == nil, openGesture?.id == gesture.id else { return false }
        guard history.apply(gesture: "command:\(gesture.id)", { $0.neural.removeAll() }) else { return false }
        changed()
        return true
    }

    /// Neural slice 3c: stops the neural fill running on this photo. The heal tool sets it while one runs; the first Undo
    /// uses it up (as Esc ends a gesture), and a flush (stepping, closing, quitting) calls it too. Observed, for `canUndo`.
    var cancelNeuralFill: (() -> Void)?

    /// The sidecar the neural patches sit beside: this photo's, or the one the first save will make.
    var patchSidecar: URL { sidecar ?? original.deletingPathExtension().appendingPathExtension("xmp") }

    /// The developed picture with the crop off for `arguments`, as a closure the neural fill runs off the main actor.
    func neuralPicture(arguments: [String]) -> @Sendable () async -> CGImage? {
        let (render, original) = (environment.neuralPicture, original)
        let arguments = Self.withoutGrain(arguments)
        return { await render(original, arguments) }
    }

    /// HEAL-UX-i2: the same picture's region a fill reads (see `Environment.neuralRegion`).
    func neuralRegion(arguments: [String]) -> NeuralFillService.Region {
        let (render, original) = (environment.neuralRegion, original)
        let arguments = Self.withoutGrain(arguments)
        return { area in await render(original, arguments, area) }
    }

    private func stopNeuralFill() -> Bool {
        guard let cancel = cancelNeuralFill else { return false }
        cancelNeuralFill = nil
        cancel()
        return true
    }

    private func neuralStep(_ change: (inout [NeuralStroke]) -> Void) -> Bool {
        guard neuralWriteRefusal == nil else { return false }
        finishCommandGesture()
        endGesture()
        presetStart = nil
        guard history.apply({ change(&$0.neural) }) else { return false }
        changed()
        return true
    }

    // MARK: Command gestures (crop slice)

    /// One drag of a tool made of many `perform(_:params:in:)` calls: one undo step, or none when cancelled.
    typealias CommandGesture = LightTableKit.CommandGesture

    private struct OpenGesture {
        let id: Int
        /// The whole history as the gesture began, so a cancel puts back exactly that (redo included).
        let before: UndoHistory<EditState>
        /// Masks step 2B: the loupe draws drafts while it moves, as for a slider of the photo's own.
        var drafts = false
        var sent = 0
    }

    /// However a drafting gesture goes (ended, cancelled, another change, a conflict read again), the drafts end with it.
    @ObservationIgnored private var openGesture: OpenGesture? {
        didSet { if openGesture == nil, oldValue?.drafts == true, interacting { interacting = false } }
    }
    @ObservationIgnored private var gestures = 0

    var commandGestureIsOpen: Bool { openGesture != nil }

    /// Starts a command gesture. One already open ends first (kept as its own step).
    func beginCommandGesture() -> CommandGesture { beginCommandGesture(drafts: false) }

    /// `drafts`: the pictures of its answers are drafts until it ends, which asks for one full one (a mask's slider). Every
    /// other command gesture is drawn at full quality throughout.
    func beginCommandGesture(drafts: Bool) -> CommandGesture {
        finishCommandGesture()
        endGesture()
        gestures &+= 1
        openGesture = OpenGesture(id: gestures, before: history, drafts: drafts)
        return CommandGesture(id: gestures)
    }

    /// Ends the gesture where it is (the pointer is up). An answer still on its way is dropped, so the caller ends it
    /// once its last `perform` has returned. Nothing when `gesture` is not the open one.
    func endCommandGesture(_ gesture: CommandGesture) {
        guard openGesture?.id == gesture.id else { return }
        finishCommandGesture()
    }

    /// Esc: the state before the gesture comes back and no undo step is left. False when `gesture` is not open.
    @discardableResult
    func cancelCommandGesture(_ gesture: CommandGesture) -> Bool {
        guard let open = openGesture, open.id == gesture.id else { return false }
        openGesture = nil
        history.endGesture()
        guard history != open.before else { return true }
        history = open.before
        changed()
        return true
    }

    private func finishCommandGesture() {
        guard openGesture != nil else { return }
        openGesture = nil
        history.endGesture()
        // The idle save waited for the gesture.
        if hasUnsavedEdits, !stepHeld, saving != .saving { saving = .pending; schedule() }
    }

    /// The state a preset answer stands for over `start`: the engine's document and values when the session holds a document
    /// and the answer gave one (the way a command's answer is taken), else only the control values the preset moved (E0b's
    /// fail-closed open on either engine: no document is ever adopted or written where none was read). CURVE1: the CLI path
    /// holds the document it read too, so a preset's curves, profile, treatment and `wb.scale` are kept there as well.
    /// Known, harmless difference: a preset that changes nothing can still be an undo step, because slider overrides are
    /// folded into the engine's base values.
    private func state(of answer: EditPresetAnswer, over start: EditState) -> EditState {
        let answer = AIDefringe.keepingPhotos(answer, from: start, catalogue: catalogue)
        guard start.document != nil, let document = answer.document else {
            return EditState(document: start.document, controls: start.controls.applyingPreset(answer.controls, in: catalogue),
                             neural: history.current.neural, superDenoise: history.current.superDenoise, grain: history.current.grain)
        }
        return state(of: Developed(document: document, controls: answer.controls))
    }

    /// The edit state an engine answer stands for: its document, and its control values as the photo's own. The neural
    /// strokes are the current ones: the engine knows nothing of them.
    private func state(of developed: Developed) -> EditState {
        let base = developed.controls.filter { id, value in catalogue[id].map { value != $0.defaultValue } ?? false }
        return EditState(document: developed.document,
                         controls: EditSettings(base: base, baseProfile: EditState.profileID(inSettings: developed.document)),
                         neural: history.current.neural, superDenoise: history.current.superDenoise, grain: history.current.grain)
    }

    @discardableResult func undo() -> Bool { if stopNeuralFill() { return true }; finishCommandGesture(); presetStart = nil; interacting = false; let done = history.undo(); if done { followPresetSteps(); changed() }; return done }
    @discardableResult func redo() -> Bool { finishCommandGesture(); presetStart = nil; interacting = false; let done = history.redo(); if done { followPresetSteps(); changed() }; return done }

    /// H1: the History panel's click. A neural fill on its way is stopped (it is not a step yet), then the jump is made
    /// of the history's own undos and redos, saved once.
    @discardableResult
    func jump(to step: Int) -> Bool {
        _ = stopNeuralFill()
        finishCommandGesture()
        presetStart = nil
        interacting = false
        guard history.jump(to: step) else { return false }
        followPresetSteps()
        changed()
        return true
    }

    /// `render` false: nothing the engine draws changed (Neural Denoise: the loupe mixes the pictures it has).
    private func changed(render: Bool = true) {
        if render { revision &+= 1 }
        createdSidecar = nil
        if saving == .saved { keptMasks = MaskMerge() }
        if case .conflict = saving { return }
        if hasUnsavedEdits {
            if saving != .saving { saving = .pending }
            schedule()
        } else {
            // Back to what is on disk (an undo, or a drag that ended where it began): nothing to write.
            timer?.cancel()
            if saving == .pending { saving = .saved }
            if case .notSaved = saving { saving = .saved }
        }
    }

    private func schedule() {
        guard !closed else { return }
        timer?.cancel()
        let idle = environment.idle
        timer = Task { [weak self] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    // MARK: History on this Mac (HIST2)

    typealias HistoryStepRecord = EditHistoryFile.Step

    /// Where this photo's history is kept; nil: in memory only (the CLI path, no location, no Original, or a saved
    /// history this build must not write over).
    @ObservationIgnored private var historyLocation: EditHistoryLocation?
    /// The Original (the untouched RAW), steps[0] of a saved history.
    @ObservationIgnored private(set) var originalState: EditState?
    /// Each step's id, kind, label and time, by its place in `history.steps`, as last matched (`historySteps`).
    @ObservationIgnored private var stepRecords: [HistoryStepRecord] = []
    /// Steps made with a kind of their own (reset, outside), by their place, until the next match takes them in.
    @ObservationIgnored private var specials: [Int: HistoryStepRecord] = [:]
    /// The saved file as read or last written, so a rewrite keeps the keys this build does not know.
    @ObservationIgnored private var historyCarried: Data?
    @ObservationIgnored private var historyPaths: [String] = []
    /// What was last written (or read), so an unchanged history is not written again.
    @ObservationIgnored private var persistedKey: PersistKey?
    /// Why the saved history is left as it is (a newer or unreadable file): the panel says so. nil when it is not.
    private(set) var historyRefusal: String?

    private struct PersistKey: Equatable {
        var ids: [String]
        var current: Int
        var sidecar: EditHistoryFile.SidecarHashes
    }

    private static func timestamp(_ date: Date) -> String { date.ISO8601Format() }

    /// Every step with its kind, label and time, oldest first (the History panel's rows; HIST2c).
    var historySteps: [HistoryStepRecord] {
        stepRecords = matchedRecords()
        specials = [:]
        return stepRecords
    }

    /// The records for `history.steps`: a step still where it was with the same state keeps its record, a special one
    /// made there takes its own, any other is a new edit named by what changed (H1's words).
    private func matchedRecords() -> [HistoryStepRecord] {
        let states = history.steps
        let now = Self.timestamp(environment.now())
        return states.indices.map { index in
            if stepRecords.indices.contains(index), stepRecords[index].state == states[index] { return stepRecords[index] }
            if let special = specials[index], special.state == states[index] { return special }
            if index == 0 { return HistoryStepRecord(kind: .original, label: HistoryWords.original, at: now, state: states[0]) }
            return HistoryStepRecord(kind: .edit, label: HistorySteps.label(from: states[index - 1], to: states[index], in: catalogue), at: now,
                                     state: states[index])
        }
    }

    private func addSpecial(_ kind: EditHistoryFile.Kind, _ label: String) {
        specials[history.currentIndex] = HistoryStepRecord(kind: kind, label: label, at: Self.timestamp(environment.now()), state: history.current)
    }

    /// At open: the saved history, checked against the sidecar as it is now (s.3); never a sidecar write. The state the
    /// session opened (the sidecar's) is always the current one: the sidecar is the truth.
    private func loadHistory() async {
        guard environment.runsCommands, history.current.document != nil, let location = await environment.history(original) else { return }
        let hashes: EditHistoryFile.SidecarHashes
        if let version {
            // VC1b: a version has no sidecar; its versions.json entry is checked instead.
            guard let record = try? await version.read() else { return }
            hashes = record.edit.historyHashes
        } else {
            hashes = EditHistoryFile.hashes(ofSidecar: await EditHistoryStore.sidecarBytes(sidecar))
        }
        let opened = history.current
        let now = Self.timestamp(environment.now())
        var records: [HistoryStepRecord]
        var current: Int
        switch await EditHistoryStore.read(location) {
        case .newer:
            historyRefusal = EditHistoryFile.newerWords
            return
        case .unreadable:
            historyRefusal = EditHistoryFile.unreadableWords
            return
        case .missing:
            guard let untouched = try? await environment.untouched(original) else { return }
            let base = untouched.controls.filter { id, value in catalogue[id].map { value != $0.defaultValue } ?? false }
            let start = EditState(document: untouched.document,
                                  controls: EditSettings(base: base, baseProfile: EditState.profileID(inSettings: untouched.document)))
            records = [HistoryStepRecord(kind: .original, label: HistoryWords.original, at: now, state: start)]
            // A photo already edited (by LightTable before HIST2, or read with Lightroom's settings): nothing earlier is hidden.
            // VC1b: a new version's first step says where it came from.
            if opened != start {
                let label = versionBasedOnName.map(VersionWords.duplicated(from:)) ?? HistoryWords.beforeHistory
                records.append(HistoryStepRecord(kind: .before, label: label, at: now, state: opened))
            }
            current = records.count - 1
            // Only looking at a photo writes nothing: the file is made at its first edit (or step back) that is saved.
            persistedKey = PersistKey(ids: records.map(\.id), current: current, sidecar: hashes)
        case let .history(file):
            records = file.steps
            current = file.current
            historyCarried = file.carried
            historyPaths = file.image.paths
            if file.sidecar.sha256 == hashes.sha256 {
                records[current].state = opened
            } else {
                // Lightroom (or anything else) changed the sidecar since: a marker step, later steps dropped as any new step drops them.
                let inLightroom = file.sidecar.lightTable == hashes.lightTable
                if inLightroom { records[current].state = opened }
                records = Array(records[...current])
                records.append(HistoryStepRecord(kind: .outside, label: inLightroom ? HistoryWords.changedInLightroom : HistoryWords.changedOutside,
                                                 at: now, state: opened))
                current += 1
            }
            persistedKey = PersistKey(ids: file.steps.map(\.id), current: file.current, sidecar: file.sidecar)
        }
        guard let restored = UndoHistory(steps: records.map(\.state), current: current) else { return }
        history = restored
        stepRecords = records
        originalState = records.first?.kind == EditHistoryFile.Kind.original.rawValue ? records[0].state : nil
        historyLocation = location
    }

    /// After a save, or a step back to what is saved: the history written beside the others, when the photo is saved,
    /// no gesture is open, and the sidecar is still the one this session last saw (otherwise the next open checks it).
    private func persistHistory() async {
        guard let location = historyLocation, historyRefusal == nil, openGesture == nil, saving == .saved, !hasUnsavedEdits else { return }
        var records = matchedRecords()
        specials = [:]
        let kept = UndoHistory<EditState>.kept(count: records.count, current: history.currentIndex, newest: EditHistoryFile.stepsKept)
        if kept.indices.count < records.count {
            records = kept.indices.map { records[$0] }
            history = history.trimmed(keeping: EditHistoryFile.stepsKept)
        }
        stepRecords = records
        let current = history.currentIndex
        let hashes: EditHistoryFile.SidecarHashes
        if let version {
            // Only while the version is still the one this session last saved.
            guard let record = try? await version.read(), record.revision == versionRevision else { return }
            hashes = record.edit.historyHashes
        } else {
            let sidecarNow = LightCraft.sidecar(of: original)
            guard sidecarNow == sidecar, sidecarNow.flatMap(Cleanup.stamp) == stamp else { return }
            hashes = EditHistoryFile.hashes(ofSidecar: await EditHistoryStore.sidecarBytes(sidecarNow))
        }
        // An edit made during the awaits above moved the history on: this write would describe a step that is not current.
        guard history.currentIndex == current, saving == .saved, !hasUnsavedEdits else { return }
        let key = PersistKey(ids: records.map(\.id), current: current, sidecar: hashes)
        guard key != persistedKey else { return }
        let paths = Array((location.paths + historyPaths.filter { !location.paths.contains($0) }).prefix(5))
        let file = EditHistoryFile(image: .init(key: location.key, paths: paths), versionID: location.versionID, sidecar: hashes,
                                   current: current, steps: records, carried: historyCarried)
        if let refusal = await EditHistoryStore.write(file, to: location) {
            historyRefusal = refusal == .newer ? EditHistoryFile.newerWords : EditHistoryFile.unreadableWords
            return
        }
        historyCarried = file.json()
        historyPaths = paths
        persistedKey = key
    }

    /// RST1 (model; the menu and buttons are HIST2c): the photo back to its Original as ONE new undo step ("Reset to
    /// Original"): no LightTable edits, no neural strokes, Neural Denoise off. Its save takes LightTable's edits off the
    /// sidecar (`SidecarWriter.clearLightTableEdits`); heal patches and the `.superdenoise.dng` stay on disk, so Undo is
    /// complete. Strokes or a Neural Denoise setting this build can't write are left as they are. With no Original (the
    /// CLI path), only the control edits are reset. False when nothing changed.
    @discardableResult
    func resetToOriginal() -> Bool {
        _ = stopNeuralFill()
        finishCommandGesture()
        endGesture()
        presetStart = nil
        let current = history.current
        var next = originalState ?? EditState(document: current.document,
                                              controls: EditSettings(base: current.controls.base, baseProfile: current.controls.baseProfile),
                                              neural: current.neural, superDenoise: current.superDenoise, grain: current.grain)
        if neuralWriteRefusal != nil { next.neural = current.neural }
        if superDenoiseLocked { next.superDenoise = current.superDenoise }
        if grainLocked { next.grain = current.grain }
        guard history.apply({ $0 = next }) else { return false }
        addSpecial(.reset, HistoryWords.resetToOriginal)
        denoiseNote = nil
        changed()
        return true
    }

    /// The save of a state at the Original: LightTable's edits taken off the sidecar, never a copy of the Original
    /// written into `lc:settings`. With no sidecar there is nothing to take off and nothing is made; false when there is
    /// none and strokes or Neural Denoise must be written, so the ordinary first save makes one (no `crs:` to cover then).
    private func saveAtOriginal() async -> Bool {
        let snapshot = history.current
        let clearNeural = neuralWriteRefusal == nil && snapshot.neural.isEmpty
        let clearDenoise = !superDenoiseLocked && snapshot.superDenoise == SuperDenoiseSettings()
        let neuralJSON = neuralWriteRefusal == nil && !clearNeural && snapshot.neural != savedNeural ? NeuralStrokesFile.encode(snapshot.neural) : nil
        let denoiseJSON = !superDenoiseLocked && !clearDenoise && snapshot.superDenoise != savedSuperDenoise ? snapshot.superDenoise.json : nil
        let clearGrain = !grainLocked && snapshot.grain == nil
        let grainJSON = !grainLocked && snapshot.grain != savedGrain ? snapshot.grain?.json : nil
        if sidecar == nil, neuralJSON != nil || denoiseJSON != nil || grainJSON != nil { return false }
        saving = .saving
        do {
            if let sidecar, let expected = stamp {
                stamp = try SidecarWriter.clearLightTableEdits(sidecar: sidecar, expected: expected, neural: clearNeural, superDenoise: clearDenoise,
                                                               grain: clearGrain, now: environment.now()) { doc in
                    if let neuralJSON { SidecarWriter.setNeural(neuralJSON, in: doc) }
                    if let denoiseJSON { SidecarWriter.setSuperDenoise(denoiseJSON, in: doc) }
                    if let grainJSON { SidecarWriter.setGrain(grainJSON, in: doc) }
                }
            }
            savedOverrides = snapshot.controls.overrides
            savedProfile = snapshot.controls.profileEdit
            savedDocument = snapshot.document
            savedAtOriginal = true
            if neuralWriteRefusal == nil { savedNeural = snapshot.neural }
            if !superDenoiseLocked { savedSuperDenoise = snapshot.superDenoise }
            if !grainLocked { savedGrain = snapshot.grain }
            saving = .saved
            if hasUnsavedEdits { saving = .pending; schedule() }
        } catch let refusal as SidecarWriter.Refusal {
            saving = .conflict(Conflict(refusal))
        } catch {
            saving = .conflict(.other(Self.words(error)))
        }
        return true
    }

    // MARK: Saving

    /// Writes the edits now if there are unsaved ones (stepping, closing, quitting); false when the step must be held.
    @discardableResult
    func flush() async -> Bool {
        // A step, close or quit during a gesture keeps it where it is, as one step, and writes it.
        _ = stopNeuralFill()
        finishCommandGesture()
        await save()
        return !stepHeld
    }

    func save() async {
        // Review fix: a save already under way is waited for, then this one runs for whatever changed meanwhile.
        while let running = inFlight { await running.value }
        let task = Task { [self] in
            await Perf.measure("edit.save") { await performSave() }
            await Perf.measure("history.write") { await persistHistory() }
            inFlight = nil
        }
        inFlight = task
        await task.value
    }

    private func performSave() async {
        timer?.cancel()
        timer = nil
        guard hasUnsavedEdits else {
            if saving == .pending { saving = .saved }
            return
        }
        if case .conflict = saving { return }
        if saving == .saving { return }
        // Nothing half-way through a gesture is written: its end schedules the save.
        if openGesture != nil { return }
        do { try CLIRenderEngine.reachable(original) } catch { saving = .notSaved(.originalUnreachable); return }
        if let version {
            await saveVersion(version)
            return
        }
        // Looked for again every time: another app may have made one since the session opened.
        sidecar = LightCraft.sidecar(of: original)
        // A sidecar this session never saw (it appeared since opening) is not ours to write over; one it saw that is
        // gone now was taken away by someone else, so it is not quietly made again either (Keep mine does that).
        if (sidecar == nil) != (stamp == nil) { saving = .conflict(.changedElsewhere); return }

        // #2687 on the CLI path (no document in hand): the CLI would write its uncorrected reading of a straightened
        // Lightroom crop into `lc:settings`, which then wins on both engines. Read afresh at every save (never cached), so
        // it lifts by itself once `lc:settings` is in the sidecar. The same rule as the crop commands' gate.
        if document == nil, let reason = await environment.saveRefusal(original, sidecar) {
            saving = .notSaved(.cropFromLightroom(reason))
            return
        }

        if let original = originalState, history.current.document == original.document, history.current.controls == original.controls,
           await saveAtOriginal() { return }

        saving = .saving
        let snapshot = edits.overrides
        let snapshotProfile = edits.profileEdit
        let snapshotDocument = history.current.document
        let snapshotNeural = history.current.neural
        // Written only when changed, and never over strokes this build can't read or a newer format's.
        let neuralJSON = neuralWriteRefusal == nil && snapshotNeural != savedNeural ? NeuralStrokesFile.encode(snapshotNeural) : nil
        let snapshotSuperDenoise = superDenoise
        // RF2: as the strokes, written only when changed and never over text this build can't read.
        let superDenoiseJSON = !superDenoiseLocked && snapshotSuperDenoise != savedSuperDenoise ? snapshotSuperDenoise.json : nil
        // G1c: Film Grain written (or taken off when switched off) only when changed, never over text this build can't read.
        let snapshotGrain = grain
        let grainChange: String?? = !grainLocked && snapshotGrain != savedGrain ? .some(snapshotGrain?.json) : nil
        let json: String
        // Controls written earlier and since put back to the photo's own value are sent as that value (the sidecar still
        // holds the saved one); the document when it differs from what is on disk.
        do { json = try await Perf.measure("save.settings") { try await environment.settings(original, engineEdits(edits)) } } catch {
            saving = .notSaved(.engineFailed(Self.words(error)))
            return
        }
        do {
            if let sidecar, let expected = stamp {
                stamp = try Perf.measure("sidecar.write", note: "update") {
                    try SidecarWriter.update(sidecar: sidecar, expected: expected, owner: .lightCraft, now: environment.now()) {
                        SidecarWriter.setSettings(json, in: $0)
                        if let neuralJSON { SidecarWriter.setNeural(neuralJSON, in: $0) }
                        if let superDenoiseJSON { SidecarWriter.setSuperDenoise(superDenoiseJSON, in: $0) }
                        if let grainChange { SidecarWriter.setGrain(grainChange, in: $0) }
                    }
                }
            } else {
                let made = original.deletingPathExtension().appendingPathExtension("xmp")
                do {
                    stamp = try Perf.measure("sidecar.write", note: "create") {
                        try SidecarWriter.create(sidecar: made, owner: .lightCraft, now: environment.now()) {
                            SidecarWriter.setSettings(json, in: $0)
                            if let neuralJSON { SidecarWriter.setNeural(neuralJSON, in: $0) }
                            if let superDenoiseJSON { SidecarWriter.setSuperDenoise(superDenoiseJSON, in: $0) }
                            if let grainChange { SidecarWriter.setGrain(grainChange, in: $0) }
                        }
                    }
                } catch let refusal as SidecarWriter.Refusal {
                    // Something is at the name but it is not a sidecar anyone can read (a folder, a broken link): Keep mine
                    // could never resolve that, so it is said plainly rather than shown as "changed elsewhere".
                    if refusal == .exists, LightCraft.sidecar(of: original) != nil { throw refusal }
                    saving = .notSaved(.cannotCreate(refusal == .exists ? "something else is named \(made.lastPathComponent)"
                                                                         : FirstSidecarWords.reason(refusal)))
                    return
                }
                sidecar = made
                createdSidecar = made
            }
            savedOverrides = snapshot
            savedProfile = snapshotProfile
            savedDocument = snapshotDocument
            savedAtOriginal = false
            if neuralWriteRefusal == nil { savedNeural = snapshotNeural }
            if !superDenoiseLocked { savedSuperDenoise = snapshotSuperDenoise }
            if !grainLocked { savedGrain = snapshotGrain }
            saving = .saved
            // Edited again while the write ran: another round.
            if hasUnsavedEdits { saving = .pending; schedule() }
        } catch let refusal as SidecarWriter.Refusal {
            saving = .conflict(Conflict(refusal))
        } catch {
            saving = .conflict(.other(Self.words(error)))
        }
    }

    /// VC1b: a version 2+ is saved into versions.json by compare-and-swap on its revision, never into the sidecar. A
    /// version saved or deleted elsewhere since is a conflict (Keep mine / Load theirs), as a changed sidecar is.
    private func saveVersion(_ version: VersionTarget) async {
        saving = .saving
        let snapshot = edits.overrides
        let snapshotProfile = edits.profileEdit
        let snapshotDocument = history.current.document
        let snapshotNeural = history.current.neural
        let neuralJSON = neuralWriteRefusal == nil && snapshotNeural != savedNeural ? NeuralStrokesFile.encode(snapshotNeural) : nil
        let snapshotSuperDenoise = superDenoise
        let superDenoiseJSON = !superDenoiseLocked && snapshotSuperDenoise != savedSuperDenoise ? snapshotSuperDenoise.json : nil
        let snapshotGrain = grain
        let grainChange: String?? = !grainLocked && snapshotGrain != savedGrain ? .some(snapshotGrain?.json) : nil
        let json: String
        do { json = try await Perf.measure("save.settings") { try await environment.settings(original, engineEdits(edits)) } } catch {
            saving = .notSaved(.engineFailed(Self.words(error)))
            return
        }
        let (expected, now) = (versionRevision, environment.now())
        do {
            versionRevision = try await Task.detached {
                try version.store.save(version.photo, version.id, document: json, neuralStrokes: neuralJSON, superDenoise: superDenoiseJSON,
                                       grain: grainChange, expected: expected, now: now)
            }.value
            savedOverrides = snapshot
            savedProfile = snapshotProfile
            savedDocument = snapshotDocument
            if neuralWriteRefusal == nil { savedNeural = snapshotNeural }
            if !superDenoiseLocked { savedSuperDenoise = snapshotSuperDenoise }
            if !grainLocked { savedGrain = snapshotGrain }
            saving = .saved
            if hasUnsavedEdits { saving = .pending; schedule() }
        } catch let refusal as VersionStore.Refusal where refusal == .changed || refusal == .missing {
            saving = .conflict(.changedElsewhere)
        } catch {
            saving = .conflict(.other(error.localizedDescription))
        }
    }

    // MARK: Resolving a conflict

    /// Keep mine: reads the sidecar again, keeps my edits over its values, and writes after a fresh stamp.
    func keepMine() async {
        guard case .conflict = saving else { return }
        guard let mine = await refresh(keepingMine: true) else { return }
        replaceCurrent(with: mine)
        // Review fix: what is on disk is not what was last written, so the write is forced, never skipped as "unchanged".
        savedOverrides = [:]
        savedProfile = nil
        // My document changes (commands) over theirs are written whole; with none, theirs is left to the sidecar.
        if history.current.document != openedDocument { savedDocument = nil }
        revision &+= 1
        saving = hasUnsavedEdits ? .pending : .saved
        await save()
    }

    /// Load theirs: reads the sidecar again and drops my edits. The caller asks for one confirmation first.
    func loadTheirs() async {
        guard case .conflict = saving else { return }
        guard let read = await refresh(keepingMine: false) else { return }
        let theirs = EditState(document: openedDocument, controls: EditSettings(base: read.controls.base, baseProfile: read.controls.baseProfile),
                               neural: openedNeural, superDenoise: savedSuperDenoise, grain: savedGrain)
        // HIST2: with a saved history, theirs is a new step ("Changed outside LightTable") and mine stays clickable.
        if historyLocation != nil {
            history.endGesture()
            if history.apply({ $0 = theirs }) { addSpecial(.outside, HistoryWords.changedOutside) }
        } else {
            history = UndoHistory(theirs)
        }
        presetStart = nil
        savedOverrides = [:]
        savedProfile = nil
        revision &+= 1
        saving = .saved
    }

    /// The sidecar as it is now: its stamp, its document, and its values as the new base. A failed read leaves the old
    /// base. `keepingMine`: my document changes (commands) are laid over theirs, and the controls' own values are the
    /// engine's for that result. HIST2: returns the state to go on from (nil: the conflict stays); the caller puts it in.
    private func refresh(keepingMine: Bool) async -> EditState? {
        // Crop slice: a gesture still open is dropped (its state before it is mine), so nothing half-way is merged or written.
        if let open = openGesture {
            openGesture = nil
            history = open.before
        }
        // E0b: first, so a command (or preset) whose answer lands while this reads is dropped rather than applied and
        // then replaced below.
        revision &+= 1
        let mine = history.current.document
        if let version {
            // Theirs is the version as stored now; a version deleted elsewhere can't be read, so the conflict stays.
            guard let record = try? await version.read() else { return nil }
            versionRevision = record.revision
        } else {
            sidecar = LightCraft.sidecar(of: original)
            stamp = sidecar.flatMap(Cleanup.stamp)
        }
        guard var base = try? await environment.base(original) else { return nil }
        // S-A: their profile may have changed, so a failed read is unknown rather than the old base.
        let read = try? await environment.baseProfile(original)
        let theirsRead = mine == nil ? nil : try? await environment.document(original)
        var baseProfile = await Self.ownProfile(read: read, document: theirsRead, sidecar: sidecar)
        // Neural slice 3a: theirs, or with Keep mine theirs plus the strokes I added since open, minus those I removed.
        let mineNeural = history.current.neural
        let theirsNeural = await neuralNow()
        let mineSuperDenoise = superDenoise
        let theirsSuperDenoise = await superDenoiseNow()
        let mineGrain = grain
        let theirsGrain = await grainNow()
        var neural = theirsNeural.strokes
        if keepingMine, mineNeural != openedNeural {
            // Nothing of mine is dropped quietly, and strokes this build can't write are never merged into.
            guard theirsNeural.writeRefusal == nil else { return nil }
            neural = Self.mergedNeural(mine: mineNeural, opened: openedNeural, theirs: neural)
        }
        var document: String?
        var masks = MaskMerge()
        if let mine {
            guard let theirs = theirsRead else { return nil }
            document = theirs
            if keepingMine, let opened = openedDocument, mine != opened {
                // Nothing of mine is dropped quietly: a merge or an engine answer that fails leaves the conflict as it is.
                guard let merged = EditState.merge(from: opened, saved: savedDocument, to: mine, over: theirs),
                      let developed = try? await environment.develop(original, EngineEdits(document: merged.document), nil) else { return nil }
                masks = merged.masks
                let own = state(of: developed)
                (document, base, baseProfile) = (developed.document, own.controls.base, own.controls.baseProfile)
            }
            // A command made (or undone) while this read is newer than what was merged: nothing is replaced, the
            // conflict stays for another try.
            guard history.current.document == mine, history.current.neural == mineNeural else { return nil }
            openedDocument = theirs
            savedDocument = theirs
            savedAtOriginal = false
            readCropRefusal(document: theirs)
        }
        guard history.current.neural == mineNeural else { return nil }
        openedNeural = theirsNeural.strokes
        savedNeural = theirsNeural.strokes
        neuralWriteRefusal = theirsNeural.writeRefusal
        // RF2: theirs on disk; with Keep mine my setting over it (written by the forced save), unless theirs can't be read.
        adopt(theirsSuperDenoise)
        let denoise = keepingMine && !superDenoiseLocked ? mineSuperDenoise : theirsSuperDenoise.settings
        // G1c: the same for Film Grain.
        savedGrain = theirsGrain.grain
        grainWriteRefusal = theirsGrain.writeRefusal
        if theirsGrain != GrainSettings.read(nil) { grainOnDisk = true }
        let keptGrain = keepingMine && !grainLocked ? mineGrain : theirsGrain.grain
        presetStart = nil
        keptMasks = masks
        return EditState(document: document, controls: edits.rebased(onto: base, profile: baseProfile, in: catalogue), neural: neural,
                         superDenoise: denoise, grain: keptGrain)
    }

    /// Keep mine's state in place of the current step: with a saved history the other steps stay (it adds no step).
    private func replaceCurrent(with state: EditState) {
        guard historyLocation != nil else { history = UndoHistory(state); return }
        var steps = history.steps
        steps[history.currentIndex] = state
        history = UndoHistory(steps: steps, current: history.currentIndex) ?? UndoHistory(state)
    }

    /// Keep mine for neural strokes, by id: theirs without the ones I removed since open, then the ones I added since.
    nonisolated static func mergedNeural(mine: [NeuralStroke], opened: [NeuralStroke], theirs: [NeuralStroke]) -> [NeuralStroke] {
        let mineIDs = Set(mine.map(\.id))
        let openedIDs = Set(opened.map(\.id))
        var result = theirs.filter { openedIDs.contains($0.id) == false || mineIDs.contains($0.id) }
        let present = Set(result.map(\.id))
        result += mine.filter { !openedIDs.contains($0.id) && !present.contains($0.id) }
        return result
    }

    /// LENS1b: let go without writing anything: an unsaved step that could not be written is dropped, so the photo
    /// stays as it is on disk.
    func abandon() {
        closed = true
        timer?.cancel()
        timer = nil
    }

    /// P0-FIX: closes at once a session whose edits were all just saved (EditSessions.leave, after its flush), so no edit
    /// can land in it between being let go and being closed and then never be saved.
    func closeSaved() {
        closed = true
        timer?.cancel()
        timer = nil
    }

    func close() async -> Bool {
        let ok = await flush()
        closed = true
        timer?.cancel()
        timer = nil
        return ok
    }

    private static func words(_ error: Error) -> String {
        if case let RenderEngineError.other(text) = error { return text }
        return String(describing: error)
    }
}

/// Kit seam S1: what the crop tool and the render queue (in LightTableKit) ask of a session.
extension EditSession: EditSessioning {
    typealias Turn = CropTurn
}

/// P0-FIX: why a preset apply did not land, in the words the Presets note and the EditFlow log use.
enum PresetDropWords {
    static let closed = "the photo was closed while it was worked out"
    static let editLanded = "another edit landed while it was worked out"
    static let newerAsk = "a newer preset apply came first"
    static let noPhoto = "no photo is open for editing"
    static let held = "a step is held"
    static let replaced = "a newer apply replaced it before it ran"
    static func note(_ name: String, _ reason: String) -> String { "\(name) not applied: \(reason)" }
}
