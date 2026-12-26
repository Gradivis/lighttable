//
//  DodgeBurnBrush.swift
//  LightTable
//
//  DB-b: the Dodge and Burn brushes' model, no views yet (DB-c). Each mode paints one
//  engine brush mask, found by its name ("Dodge", "Burn") and its strokes, whose local exposure is the Strength: plus for Dodge, minus
//  for Burn. A stroke is captured as Lens Blur's is (BrushStrokeCapture, crop-off picture, the masks' frame) and goes in
//  as `mask.brushStroke` (plus `mask.adjust` and `mask.rename` when the mask is new or the Strength changed) inside one
//  command gesture: one undo step. Every command names its mask by an explicit id, so the Lens Blur Subject mask or any
//  other is never touched. Mask ids are numbers, so a new mask's id is predicted as the engine picks it (highest + 1);
//  if the engine ever picks another, the follow-up command fails and the gesture is rolled back.
//  Upstream combines the strokes of one mask by their maximum: painting over a spot again does not build it up.
//

import CoreGraphics
import Foundation
import Observation

enum DodgeBurnMode: String, CaseIterable, Sendable {
    case dodge, burn

    /// The engine mask this mode paints, found by this name.
    var maskName: String { self == .dodge ? DodgeBurnWords.dodge : DodgeBurnWords.burn }
    var help: String { self == .dodge ? DodgeBurnWords.dodgeHelp : DodgeBurnWords.burnHelp }

    /// The mask's local exposure for a Strength: brighter for Dodge, darker for Burn.
    func exposure(_ strength: Double) -> Double {
        let ev = min(max(strength, DodgeBurnBrush.strengthRange.lowerBound), DodgeBurnBrush.strengthRange.upperBound)
        return self == .dodge ? ev : -ev
    }
}

enum DodgeBurnWords {
    static let dodge = "Dodge"
    static let burn = "Burn"
    static let strength = "Strength"
    static let reset = "Reset dodge and burn"
    static let couldNot = "Dodge and burn could not take that stroke"
    static let dodgeHelp = "Paint on the photo what should be lighter"
    static let burnHelp = "Paint on the photo what should be darker"
    static let resetHelp = "Removes the Dodge and Burn strokes; every other edit stays"
    static let size = "Size"
    static let feather = "Feather"
    static let flow = "Flow"
    static let strengthHelp = "How much lighter (Dodge) or darker (Burn) the painted areas are, in stops"
    static let noBuildUp = "Painting over an area again does not build it up (strokes combine by maximum). Raise Strength or Flow instead."
    /// The longest note the brush bar's fixed box shows whole: three lines of about 50 characters at 10 pt in 300 pt.
    static let noBuildUpLimit = 150
    static let all = [dodge, burn, strength, reset, couldNot, dodgeHelp, burnHelp, resetHelp, size, feather, flow,
                      strengthHelp, noBuildUp]

    /// The Strength as shown beside its slider, in stops.
    static func stops(_ strength: Double) -> String { String(format: "%.2f EV", strength) }
}

enum DodgeBurnBrush {
    static let sizeRange = LensBlurBrush.sizeRange
    static let sizeScale = BrushSize.scale
    static let defaultSize = LensBlurBrush.defaultSize
    static let defaultFeather = LensBlurBrush.defaultFeather
    static let defaultFlow = LensBlurBrush.defaultFlow
    /// Strength, in stops of local exposure.
    static let defaultStrength = 0.5
    static let strengthRange: ClosedRange<Double> = 0.05...2

    struct Command: Equatable, Sendable {
        let id: String
        let params: String
    }

    private static func masks(_ document: String?) -> [[String: Any]] {
        let settings = document.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        return settings?["masks"] as? [[String: Any]] ?? []
    }

    private static func json(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The mask `mode` paints: its name and nothing but brush strokes. A gradient a preset happens to call "Dodge" is not
    /// the brush's, so it is never painted into, adjusted or deleted.
    private static func own(_ mode: DodgeBurnMode, in document: String?) -> [String: Any]? {
        masks(document).first { $0["name"] as? String == mode.maskName && PhotoMasks.isPainted($0) }
    }

    /// The id of the mask `mode` paints, when the photo has one.
    static func maskID(_ mode: DodgeBurnMode, in document: String?) -> UInt32? {
        (own(mode, in: document)?["id"] as? NSNumber)?.uint32Value
    }

    /// The id the engine gives the next new mask: one past the highest (`next_mask_id`).
    static func nextMaskID(in document: String?) -> UInt32 {
        let highest = masks(document).compactMap { ($0["id"] as? NSNumber)?.uint32Value }.max() ?? 0
        return highest == .max ? 0 : highest + 1
    }

    /// The commands for one stroke, in order: the stroke on the mode's mask (a new one when the photo has none), then its
    /// exposure and name when new or when the Strength changed, and its eye on when it was hidden, so the stroke is seen.
    /// nil when there is nothing to paint.
    static func strokeCommands(_ mode: DodgeBurnMode, points: [CGPoint], size: Double, feather: Double, flow: Double,
                               strength: Double, document: String?) -> [Command]? {
        guard !points.isEmpty else { return nil }
        let mask = own(mode, in: document)
        let existing = (mask?["id"] as? NSNumber)?.uint32Value
        let id = existing ?? nextMaskID(in: document)
        guard id > 0, let stroke = json(["id": id, "points": points.map { [Double($0.x), Double($0.y)] },
                                         "size": size, "feather": feather, "flow": flow]) else { return nil }
        var commands = [Command(id: "mask.brushStroke", params: stroke)]
        let ev = mode.exposure(strength)
        let current = ((mask?["adjust"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue ?? 0
        if existing == nil || abs(current - ev) > 1e-9, let adjust = json(["id": id, "values": ["exposure": ev]]) {
            commands.append(Command(id: "mask.adjust", params: adjust))
        }
        if existing == nil, let rename = json(["id": id, "name": mode.maskName]) {
            commands.append(Command(id: "mask.rename", params: rename))
        }
        if mask?["visible"] as? Bool == false, let show = json(["id": id, "visible": true]) {
            commands.append(Command(id: "mask.visible", params: show))
        }
        return commands
    }

    /// The photo has a Dodge or a Burn mask, so Reset has something to remove.
    static func hasMasks(_ document: String?) -> Bool { DodgeBurnMode.allCases.contains { maskID($0, in: document) != nil } }

    /// `mask.delete` for each of the Dodge and Burn masks the photo has; empty when it has neither.
    static func resetCommands(document: String?) -> [Command] {
        DodgeBurnMode.allCases.compactMap { maskID($0, in: document) }.compactMap { id in
            json(["id": id]).map { Command(id: "mask.delete", params: $0) }
        }
    }
}

extension EditSession {
    /// Runs `commands` as ONE undo step (a command gesture when there are several). False when nothing changed or an
    /// edit landed meanwhile; a refusal or failure rolls the whole step back.
    fileprivate func performAsOneStep(_ commands: [DodgeBurnBrush.Command]) async throws -> Bool {
        guard let first = commands.first else { return false }
        guard commands.count > 1 else { return try await perform(first.id, params: first.params) }
        let gesture = beginCommandGesture()
        do {
            for command in commands {
                guard try await perform(command.id, params: command.params, in: gesture) else {
                    cancelCommandGesture(gesture)
                    return false
                }
            }
        } catch {
            cancelCommandGesture(gesture)
            throw error
        }
        endCommandGesture(gesture)
        return true
    }

    /// One Dodge or Burn stroke (points normalised to the uncropped oriented photo, the masks' frame) as ONE undo step.
    @discardableResult
    func paintDodgeBurn(_ mode: DodgeBurnMode, points: [CGPoint], size: Double, feather: Double, flow: Double,
                        strength: Double) async throws -> Bool {
        guard let commands = DodgeBurnBrush.strokeCommands(mode, points: points, size: size, feather: feather, flow: flow,
                                                           strength: strength, document: document) else { return false }
        return try await performAsOneStep(commands)
    }

    /// Removes the Dodge and Burn masks and nothing else, as one undo step. False when there were none.
    @discardableResult
    func resetDodgeBurn() async throws -> Bool {
        try await performAsOneStep(DodgeBurnBrush.resetCommands(document: document))
    }
}

/// The dodge and burn brush of one loupe window: which mode is chosen (none: not painting), its size, feather, flow and
/// strength, and the stroke being painted.
@MainActor
@Observable
final class DodgeBurnBrushTool {
    private(set) var mode: DodgeBurnMode?
    var size = DodgeBurnBrush.defaultSize
    var feather = DodgeBurnBrush.defaultFeather
    var flow = DodgeBurnBrush.defaultFlow
    var strength = DodgeBurnBrush.defaultStrength
    private(set) var stroke: BrushStrokeCapture?
    /// The last stroke was refused or failed; cleared by the next one that worked.
    private(set) var notice: String?

    var isPainting: Bool { mode != nil }

    /// The mode button: chooses that mode, or puts the brush down when it is the one chosen.
    func choose(_ wanted: DodgeBurnMode) {
        mode = mode == wanted ? nil : wanted
        stroke = nil
    }

    func close() {
        mode = nil
        stroke = nil
        notice = nil
    }

    /// The bracket keys, as every brush: size and feather.
    func press(_ key: BrushKey) {
        size = key.size(size, in: DodgeBurnBrush.sizeRange)
        feather = key.feather(feather)
    }

    func begin(at point: CGPoint, picture: CGSize) {
        guard mode != nil, stroke == nil else { return }
        var capture = BrushStrokeCapture(size: size, picture: picture)
        capture.add(point)
        stroke = capture
    }

    func extend(to point: CGPoint) { stroke?.add(point) }

    /// The press is released: the stroke goes to the engine as one undo step. False when nothing was painted.
    @discardableResult
    func finish(in session: EditSession) async -> Bool {
        guard let capture = stroke, let mode else { return false }
        stroke = nil
        let painted = (try? await session.paintDodgeBurn(mode, points: capture.points, size: size, feather: feather, flow: flow,
                                                          strength: strength)) ?? false
        notice = painted ? nil : DodgeBurnWords.couldNot
        return painted
    }

    /// Esc: a stroke going is dropped; else the brush is put down. False when there was nothing to do.
    func escape() -> Bool {
        if stroke != nil { stroke = nil; return true }
        guard mode != nil else { return false }
        close()
        return true
    }

    func focusLost() { stroke = nil }
}
