//
//  RedEyeTool.swift
//  LightTable
//
//  RE1: the Red Eye tool. The engine's `red_eye` list is read here and changed only through its
//  `redeye.add` and `redeye.delete` commands (`EditSession.perform`, one undo step each), so the sidecar gets it the way
//  it gets spots. An eye lives in the spots' frame (normalised to the oriented photo before the crop) and its radii are
//  fractions of the long edge; the engine finds the pupil inside it itself. Drawn over the same crop-off picture as the
//  heal tool, so `HealFrame` does the maths.
//

import CoreGraphics
import Foundation

/// One of the document's red eye corrections, read only.
struct RedEyeCorrection: Equatable, Sendable {
    var centre: CGPoint
    var rx: Double
    var ry: Double
    var pupilSize: Double
    var darken: Double
    var pet: Bool

    /// The corrections in a settings document, in the engine's order (an index is a position here); nil for one that
    /// can't be read, so indices still match the engine's.
    static func all(inSettings document: String) -> [RedEyeCorrection?] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any],
              let list = object["red_eye"] as? [[String: Any]] else { return [] }
        return list.map(RedEyeCorrection.init(json:))
    }

    private init?(json: [String: Any]) {
        guard let centre = json["center"] as? [String: Any], let x = centre["x"] as? Double, let y = centre["y"] as? Double,
              let rx = json["rx"] as? Double, let ry = json["ry"] as? Double else { return nil }
        self.centre = CGPoint(x: x, y: y)
        self.rx = rx
        self.ry = ry
        pupilSize = json["pupil_size"] as? Double ?? 50
        darken = json["darken"] as? Double ?? 50
        pet = json["pet"] as? Bool ?? false
    }
}

extension EditSession {
    /// The document's red eye corrections by the engine's index. Empty on the CLI path.
    var redEyes: [RedEyeCorrection?] { document.map(RedEyeCorrection.all(inSettings:)) ?? [] }
}

extension HealFrame {
    /// The red eye a press at `point` lands on: inside its ellipse (or within `minReach` of its centre), the later one on
    /// a tie, as it is drawn on top.
    func hit(redEyes: [RedEyeCorrection?], at point: CGPoint) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, eye) in redEyes.enumerated() {
            guard let eye else { continue }
            let at = screen(fromSpot: eye.centre)
            let (dx, dy) = (point.x - at.x, point.y - at.y)
            let (a, b) = (max(radius(of: eye.rx), 1), max(radius(of: eye.ry), 1))
            let inside = (dx * dx) / (a * a) + (dy * dy) / (b * b) <= 1 || hypot(dx, dy) <= Self.minReach
            if inside, best == nil || hypot(dx, dy) <= best!.distance { best = (index, hypot(dx, dy)) }
        }
        return best?.index
    }
}

/// The Red Eye tool of one loupe: whether it was asked for, the eye selected, the Pupil Size and Darken for the next eye,
/// and what a pointer or a control does to the eyes.
@MainActor
@Observable
final class RedEyeToolModel {
    /// The engine's own cap (`MAX_RED_EYES`); the tool sends nothing past it.
    static let maxEyes = 64
    static let clickSlop: CGFloat = 4
    /// A click with no drag: the engine's own default size, as a circle.
    static let clickRadius = 0.02
    /// The engine's clamp for a radius (a fraction of the long edge).
    static let radiusRange: ClosedRange<Double> = 0.0001...0.5

    /// The eye being drawn by a press and drag: its centre (normalised to the oriented photo) and radius (long edges).
    struct Draft: Equatable {
        var centre: CGPoint
        var radius: Double
        var moved = false
    }

    private(set) var wanted = false
    private(set) var selected: Int?
    private(set) var notice: String?
    private(set) var pupilSize = 50.0
    private(set) var darken = 50.0
    private(set) var draft: Draft?
    /// A pointer is down on the picture: the loupe holds its crop-off picture still meanwhile, as for the heal tool.
    var isDragging: Bool { draft != nil }

    @ObservationIgnored private var start: CGPoint?
    /// The eyes as the tool last knew them: a different list (an undo or redo) drops the selection.
    @ObservationIgnored private var knownEyes: [RedEyeCorrection?] = []

    func open() { wanted = true }

    func close() {
        wanted = false
        selected = nil
        notice = nil
        focusLost()
    }

    /// The window lost focus, or the overlay went mid-press: the press adds nothing.
    func focusLost() {
        draft = nil
        start = nil
    }

    /// Esc: a press going is dropped; else an open tool closes. False when there was nothing for Esc to do here.
    func escape() -> Bool {
        if draft != nil { focusLost(); return true }
        guard wanted else { return false }
        close()
        return true
    }

    func selection(in session: EditSession) -> Int? {
        let eyes = session.redEyes
        guard let selected, eyes == knownEyes, eyes.indices.contains(selected), eyes[selected] != nil else { return nil }
        return selected
    }

    /// The eyes changed some way other than the tool's own commands: the selection and the line go.
    func reconcile(in session: EditSession) {
        guard session.redEyes != knownEyes else { return }
        knownEyes = session.redEyes
        selected = nil
        notice = nil
    }

    func capReached(_ session: EditSession) -> Bool { session.redEyes.count >= Self.maxEyes }

    func message(for session: EditSession) -> String? {
        if capReached(session) { return EditWords.redEyeCap }
        return session.redEyes == knownEyes ? notice : nil
    }

    /// Selects an eye and shows its Pupil Size and Darken on the sliders.
    func select(_ index: Int?, in session: EditSession) {
        knownEyes = session.redEyes
        guard let index, knownEyes.indices.contains(index), let eye = knownEyes[index] else { selected = nil; return }
        selected = index
        pupilSize = eye.pupilSize
        darken = eye.darken
    }

    // MARK: Pointer

    /// Mouse-down: an eye is selected; on empty picture the press starts a new eye centred here.
    func pointerDown(at point: CGPoint, frame: HealFrame, in session: EditSession) {
        guard frame.image.contains(point) else { return }
        reconcile(in: session)
        if let index = frame.hit(redEyes: session.redEyes, at: point) {
            select(index, in: session)
            return
        }
        start = point
        draft = Draft(centre: HealFrame.clamped(frame.spot(fromScreen: point)), radius: Self.clickRadius)
    }

    /// The drag's length is the new eye's radius.
    func pointerMoved(to point: CGPoint, frame: HealFrame) {
        guard let start, var open = draft else { return }
        let length = hypot(point.x - start.x, point.y - start.y)
        if length > Self.clickSlop { open.moved = true }
        if open.moved {
            let long = Double(max(frame.image.width, frame.image.height))
            open.radius = min(max(Double(length) / long, Self.radiusRange.lowerBound), Self.radiusRange.upperBound)
        }
        draft = open
    }

    /// Mouse-up: the press adds its eye (the task returned, for a caller that must wait).
    @discardableResult
    func pointerUp(in session: EditSession) -> Task<Void, Never>? {
        guard let open = draft else { return nil }
        focusLost()
        return Task { _ = await add(at: open.centre, radius: open.radius, in: session) }
    }

    // MARK: Commands

    /// Adds an eye at `point` (normalised to the oriented photo), a circle of `radius` long edges, with the sliders' Pupil
    /// Size and Darken; one undo step, selected. Nothing is sent at the cap.
    @discardableResult
    func add(at point: CGPoint, radius: Double, in session: EditSession) async -> Bool {
        reconcile(in: session)
        let before = session.redEyes.count
        guard before < Self.maxEyes else { return false }
        let at = HealFrame.clamped(point)
        let params = HealToolModel.json(["center": [at.x, at.y], "rx": radius, "ry": radius, "pupilSize": pupilSize, "darken": darken])
        do {
            let changed = try await session.perform("redeye.add", params: params)
            notice = nil
            if changed, session.redEyes.count > before { select(session.redEyes.count - 1, in: session) }
            return changed
        } catch {
            notice = EditWords.healCouldNot
            return false
        }
    }

    /// Delete / Backspace, or the right-click menu: the selected eye goes (later ones move down one index); one undo step.
    @discardableResult
    func deleteSelected(in session: EditSession) async -> Bool {
        guard let index = selection(in: session) else { return false }
        do {
            let changed = try await session.perform("redeye.delete", params: HealToolModel.json(["index": index]))
            knownEyes = session.redEyes
            selected = nil
            notice = nil
            return changed
        } catch {
            notice = EditWords.healCouldNot
            return false
        }
    }

    @discardableResult
    func delete(_ index: Int, in session: EditSession) async -> Bool {
        select(index, in: session)
        return await deleteSelected(in: session)
    }

    // MARK: Sliders

    func setPupilSize(_ value: Double) { pupilSize = min(max(value, 0), 100) }
    func setDarken(_ value: Double) { darken = min(max(value, 0), 100) }

    /// A slider let go: the selected eye takes the sliders' values. The engine has no command to change an eye, so it is
    /// deleted and added again in one command gesture (one undo step); it becomes the last eye, still selected.
    @discardableResult
    func applyToSelected(in session: EditSession) async -> Bool {
        guard let index = selection(in: session), let eye = session.redEyes[index],
              eye.pupilSize != pupilSize || eye.darken != darken else { return false }
        let params = HealToolModel.json(["center": [eye.centre.x, eye.centre.y], "rx": eye.rx, "ry": eye.ry, "pet": eye.pet,
                                         "pupilSize": pupilSize, "darken": darken])
        let gesture = session.beginCommandGesture()
        do {
            guard try await session.perform("redeye.delete", params: HealToolModel.json(["index": index]), in: gesture),
                  try await session.perform("redeye.add", params: params, in: gesture) else {
                session.cancelCommandGesture(gesture)
                return false
            }
            session.endCommandGesture(gesture)
            select(session.redEyes.count - 1, in: session)
            notice = nil
            return true
        } catch {
            session.cancelCommandGesture(gesture)
            knownEyes = session.redEyes
            notice = EditWords.healCouldNot
            return false
        }
    }
}

// MARK: Words (PLACEHOLDER WORDING: The user to change)

extension EditWords {
    static let redEyeToolHelp = "Correct red eyes from a flash"
    static let redEyeToolCloseHelp = "Close the Red Eye tool"
    static let redEyeToolUnavailableHelp = "Red eye correction isn't offered here"
    static let redEyeUnavailable = "Red eye correction isn't available for this photo here."
    static let redEyePupilSize = "Pupil Size"
    static let redEyePupilSizeHelp = "How much of the eye is corrected. Changes the selected eye, and the next one you add"
    static let redEyeDarken = "Darken"
    static let redEyeDarkenHelp = "How dark the pupil becomes. Changes the selected eye, and the next one you add"
    static let redEyeDelete = "Delete"
    static let redEyeDeleteHelp = "Take the selected eye's correction off"
    static let redEyeCap = "This photo has the most red eye corrections the tool takes (64). Delete one to add another."
    static let redEyeCanvasHelp = "Click on an eye, or drag out from its centre to size it. Click a correction to select it."

    /// Every fixed red eye line, for the vocabulary check.
    static var redEyeAll: [String] {
        [redEyeToolHelp, redEyeToolCloseHelp, redEyeToolUnavailableHelp, redEyeUnavailable, redEyePupilSize, redEyePupilSizeHelp, redEyeDarken,
         redEyeDarkenHelp, redEyeDelete, redEyeDeleteHelp, redEyeCap, redEyeCanvasHelp]
    }
}
