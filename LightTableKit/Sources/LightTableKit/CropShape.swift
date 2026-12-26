//
//  CropShape.swift
//  LightTableKit
//
//  Crop slice (b): the aspect menu, the lock, rotate-aspect and the straighten line-drag, on top of EditSession.perform
//  (docs/CROP-PLAN.md, "The commands"). Every one is a `crop.*` perform, so every one goes through the same refusal gate
//  (`settledCropRefusal`) as the rest. The lock is the document's `crop.aspect`, so it is part of the undo state and the
//  saved sidecar, and the UI reads it from there.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation

/// What the aspect menu offers, in the menu's order. `param` is the `crop.aspect` value.
public enum CropShape: CaseIterable, Equatable {
    case original, free, square, fourFive, fiveSeven, twoThree, fourThree, sixteenNine, sixteenTen, current

    public var param: String {
        switch self {
        case .original: "original"
        case .free: "free"
        case .square: "1x1"
        case .fourFive: "4x5"
        case .fiveSeven: "5x7"
        case .twoThree: "2x3"
        case .fourThree: "4x3"
        case .sixteenNine: "16x9"
        case .sixteenTen: "16x10"
        case .current: "current"
        }
    }

    /// The named ratio (width, height) as the menu says it; nil for original, free and current.
    public var ratio: (Int, Int)? {
        switch self {
        case .square: (1, 1)
        case .fourFive: (4, 5)
        case .fiveSeven: (5, 7)
        case .twoThree: (2, 3)
        case .fourThree: (4, 3)
        case .sixteenNine: (16, 9)
        case .sixteenTen: (16, 10)
        case .original, .free, .current: nil
        }
    }

    public var words: String {
        if let (w, h) = ratio { return "\(w):\(h)" }
        switch self {
        case .original: return CropWords.shapeOriginal
        case .free: return CropWords.shapeFree
        default: return CropWords.shapeCurrent
        }
    }

    /// Whether the menu ticks this choice for the lock the document holds: free when there is none, a named ratio in
    /// either orientation (a named ratio takes the crop's present orientation). Original and Current are actions, not states.
    public func isShown(for lock: (w: Int, h: Int)?) -> Bool {
        guard let lock else { return self == .free }
        guard let (w, h) = ratio else { return false }
        // The engine stores a named ratio times 100 (4x5 is [400, 500]): compare the ratio, not the numbers.
        return lock.w * h == lock.h * w || lock.w * w == lock.h * h
    }

    /// The readout for a lock: the reduced ratio (`4:5`), or a decimal width over height (`1.50`) when the reduced numbers
    /// are large (the engine stores Current and Toggle as the crop's own pixel size times 100). The tuple's order is the
    /// engine's, which follows the crop's orientation, so 4x5 on a landscape crop reads `5:4`: shown as stored, on purpose.
    public static func readout(for lock: (w: Int, h: Int)?) -> String {
        guard let lock, lock.w > 0, lock.h > 0 else { return CropWords.shapeFree }
        var (a, b) = (lock.w, lock.h)
        while b != 0 { (a, b) = (b, a % b) }
        let (w, h) = (lock.w / a, lock.h / a)
        return max(w, h) <= 99 ? "\(w):\(h)" : String(format: "%.2f", Double(lock.w) / Double(lock.h))
    }
}

public extension EditSessioning {
    /// One aspect pick, as one undo step.
    @discardableResult
    func pickShape(_ shape: CropShape) async throws -> Bool {
        try await perform("crop.aspect", params: #"{"aspect":"\#(shape.param)"}"#)
    }

    /// The lock switch: lock the present shape, or free it.
    @discardableResult
    func toggleShapeLock() async throws -> Bool {
        try await perform("crop.aspect", params: #"{"aspect":"toggle"}"#)
    }

    /// The X key: swap the lock's width and height and refit.
    @discardableResult
    func rotateShape() async throws -> Bool {
        try await perform("crop.rotateAspect")
    }

    @discardableResult
    /// A quarter turn or a flip (CropTurn), as one undo step.
    func turn(_ turn: CropTurn) async throws -> Bool {
        try await perform(turn.rawValue)
    }

    /// One straighten, `angle` in degrees (clockwise positive), as one undo step (or as part of `gesture`).
    @discardableResult
    func straighten(to angle: Double, in gesture: CommandGesture? = nil) async throws -> Bool {
        try await perform("crop.straighten", params: #"{"angle":\#(angle)}"#, in: gesture)
    }
}

extension CropFrame {
    /// The aspect lock a document holds (`crop.aspect`, a width and height), nil when free.
    public static func shapeLock(of document: String?) -> (w: Int, h: Int)? {
        guard let document, let object = (try? JSONSerialization.jsonObject(with: Data(document.utf8))) as? [String: Any],
              let pair = (object["crop"] as? [String: Any])?["aspect"] as? [NSNumber], pair.count == 2,
              pair[0].intValue > 0, pair[1].intValue > 0 else { return nil }
        return (pair[0].intValue, pair[1].intValue)
    }

    /// The straighten angle (degrees, clockwise positive, to 0.01) a line drawn from `a` to `b` asks for: the angle that
    /// makes the line level, or upright when it is nearer that. `a` and `b` are in the straightened frame, normalised
    /// (what `straightened(fromScreen:)` gives), so the pointer has been through `EditGeometry.straightened(fromOriented:)`
    /// at the present angle; the line's tilt there is what is left to remove. nil for a line with no length.
    public func levelAngle(from a: CGPoint, to b: CGPoint) -> Double? {
        let size = orientedSize
        let (dx, dy) = ((b.x - a.x) * size.width, (b.y - a.y) * size.height)
        guard hypot(dx, dy) > 0 else { return nil }
        var tilt = (atan2(dy, dx) * 180 / .pi).truncatingRemainder(dividingBy: 90)
        if tilt > 45 { tilt -= 90 } else if tilt < -45 { tilt += 90 }
        var next = angle - tilt
        if next > 45 { next -= 90 } else if next < -45 { next += 90 }
        return (next * 100).rounded() / 100
    }
}

/// B4: the crop a straighten turns from. The engine's `CropGeometry::with_angle` keeps a crop that still fits at the new
/// angle and shrinks one that doesn't, but never grows a crop that isn't the largest of its aspect, so an angle applied to
/// a document an earlier angle already shrank tightens and sticks. Each document a straighten (or a folded Straighten
/// slider value) produced is mapped to the geometry it was turned from, and whenever the angle changes that geometry is
/// what the engine starts from: one angle always gives one rectangle, and 0 gives the base back. Keyed by the document's
/// text, so undo and redo find their base with no bookkeeping of their own.
public struct StraightenBase {
    public struct Geometry: Equatable {
        public var x0: Double, y0: Double, x1: Double, y1: Double, angle: Double

        public init(x0: Double, y0: Double, x1: Double, y1: Double, angle: Double) {
            (self.x0, self.y0, self.x1, self.y1, self.angle) = (x0, y0, x1, y1, angle)
        }
    }

    public static let control = "crop.angle"

    private var bases: [String: Geometry] = [:]

    public init() {}

    /// The geometry `document` was turned from: its mapped base, else its own.
    public func base(of document: String) -> Geometry? { bases[document] ?? Self.geometry(of: document) }

    /// `document` as it goes to the engine when the angle changes: holding the crop it was turned from.
    public func sendable(_ document: String) -> String {
        guard let base = bases[document] else { return document }
        return Self.replacing(base, in: document) ?? document
    }

    /// A command's answer: a crop command other than a straighten or Auto (a drag, a set, an aspect, a reset) or a photo turn makes
    /// its own crop the base; anything else keeps the base of the document it was sent.
    public mutating func record(_ result: String, sent document: String, command: String) {
        guard !Self.setsBase(command), result != document, let base = base(of: document) else { return }
        if Self.geometry(of: result) != base { bases[result] = base }
    }

    public static func setsBase(_ command: String) -> Bool {
        command.hasPrefix("photo.") || (command.hasPrefix("crop.") && !turnsAngle(command))
    }

    /// The commands that change only the angle: a straighten, and Auto straighten (which straightens by what it finds).
    public static func turnsAngle(_ command: String) -> Bool { command == "crop.straighten" || command == "crop.autoStraighten" }

    public static func geometry(of document: String) -> Geometry? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? NSDictionary,
              let rect = object.value(forKeyPath: "crop.geometry.rect") as? [String: Any],
              let angle = (object.value(forKeyPath: "crop.geometry.angle") as? NSNumber)?.doubleValue else { return nil }
        let number = { (key: String) -> Double? in (rect[key] as? NSNumber)?.doubleValue }
        guard let x0 = number("x0"), let y0 = number("y0"), let x1 = number("x1"), let y1 = number("y1") else { return nil }
        return Geometry(x0: x0, y0: y0, x1: x1, y1: y1, angle: angle)
    }

    public static func replacing(_ geometry: Geometry, in document: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(document.utf8), options: .mutableContainers) as? NSMutableDictionary,
              object.value(forKeyPath: "crop.geometry") != nil else { return nil }
        object.setValue(["x0": geometry.x0, "y0": geometry.y0, "x1": geometry.x1, "y1": geometry.y1], forKeyPath: "crop.geometry.rect")
        object.setValue(geometry.angle, forKeyPath: "crop.geometry.angle")
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// One straighten line-drag: the pointer goes down, a line is drawn, and on release the straighten for it is performed.
/// Level (`begin()`): ONE `crop.straighten` on release, never one per move. SR1, the straighten ruler (`begin(live: true)`):
/// each move straightens to the line as it stands (coalesced: one perform in flight, only the newest angle waits for it),
/// so the angle follows the pointer, and the whole drag is still ONE undo step. Either way the command gesture opens at
/// mouse-down, so Esc (`cancel`) puts back exactly the state captured then, without an engine call and without an undo
/// step, even when a perform is still on its way. Shared by every platform's crop tool (the phone's later).
@MainActor
@Observable
public final class LevelLineDriver {
    /// A line shorter than this (normalised distance in the straightened frame: a fraction of the picture's width and height) is a click, not a line.
    public static let shortest = 0.02

    private let session: any EditSessioning
    @ObservationIgnored private var gesture: CommandGesture?
    @ObservationIgnored private var pending: Double?
    @ObservationIgnored private var pump: Task<Void, Never>?
    /// The angle the photo had at mouse-down (the ruler's first frame), and the last one the ruler sent.
    @ObservationIgnored private var startAngle: Double?
    @ObservationIgnored private var sentAngle: Double?
    @ObservationIgnored private var sendFailed = false
    /// The line being drawn, on screen (the overlay draws it).
    public private(set) var line: (from: CGPoint, to: CGPoint)?
    /// The ruler straightens while it is dragged.
    public private(set) var isLive = false
    /// The ruler's angle as it stands (degrees, clockwise positive), for its readout; nil for a click-sized line or Level.
    public private(set) var liveAngle: Double?

    public init(session: any EditSessioning) { self.session = session }

    public var isDragging: Bool { gesture != nil }

    /// The ruler's centre marker: the midpoint of the line, on screen.
    public var centre: CGPoint? {
        line.map { CGPoint(x: ($0.from.x + $0.to.x) / 2, y: ($0.from.y + $0.to.y) / 2) }
    }

    /// Mouse-down. `live`: the straighten ruler (the angle follows the pointer) rather than Level (one straighten on release).
    public func begin(live: Bool = false) {
        cancel()
        isLive = live
        gesture = session.beginCommandGesture()
    }

    /// A move. `from` and `to` are on screen; the ruler also needs the frame they are on, to straighten as it goes.
    public func update(from: CGPoint, to: CGPoint, in frame: CropFrame? = nil) {
        guard gesture != nil else { return }
        line = (from, to)
        guard isLive, let frame else { return }
        if startAngle == nil { startAngle = frame.angle }
        liveAngle = Self.angle(from: frame.straightened(fromScreen: from), to: frame.straightened(fromScreen: to), in: frame)
        guard let liveAngle, !sendFailed, liveAngle != (pending ?? sentAngle ?? startAngle) else { return }
        pending = liveAngle
        startPump()
    }

    /// Release: the straighten for the line from `a` to `b` (straightened frame, normalised), as one step. False when
    /// nothing changed: a click, a line already level, a refusal (the gate is `perform`'s own), or Esc meanwhile.
    @discardableResult
    public func end(from a: CGPoint, to b: CGPoint, in frame: CropFrame) async -> Bool {
        line = nil
        liveAngle = nil
        guard let open = gesture else { return false }
        if isLive { return await endLive(open, angle: Self.angle(from: a, to: b, in: frame)) }
        guard let angle = Self.angle(from: a, to: b, in: frame), abs(angle - frame.angle) >= 0.01 else {
            cancel()
            return false
        }
        let changed = (try? await session.straighten(to: angle, in: open)) ?? false
        if gesture == open {
            gesture = nil
            session.endCommandGesture(open)
        }
        return changed
    }

    /// The ruler's release: the last angle goes out after any still on its way; a click-sized line, or a drag that ends
    /// at the angle it started from, puts back the state before it (no step).
    private func endLive(_ open: CommandGesture, angle: Double?) async -> Bool {
        while let running = pump { await running.value }
        guard gesture == open else { return false }
        guard let angle, let startAngle, abs(angle - startAngle) >= 0.01 else {
            cancel()
            return false
        }
        var changed = sentAngle != nil
        if !sendFailed, angle != sentAngle, (try? await session.straighten(to: angle, in: open)) == true { changed = true }
        guard gesture == open else { return false }
        reset()
        session.endCommandGesture(open)
        return changed
    }

    /// Esc, tool close, loss of focus: the line is dropped and the state before it is back; no undo step.
    public func cancel() {
        line = nil
        liveAngle = nil
        guard let open = gesture else { return }
        reset()
        session.cancelCommandGesture(open)
    }

    private func reset() {
        gesture = nil
        pending = nil
        pump = nil
        startAngle = nil
        sentAngle = nil
        sendFailed = false
        isLive = false
    }

    private func startPump() {
        guard pump == nil, let open = gesture else { return }
        pump = Task { [weak self] in
            while let self, self.gesture == open, let next = self.pending {
                self.pending = nil
                do {
                    try await self.session.straighten(to: next, in: open)
                    if self.gesture == open { self.sentAngle = next }
                } catch {
                    if self.gesture == open { self.sendFailed = true; self.pending = nil }
                }
            }
            if let self, self.gesture == open { self.pump = nil }
        }
    }

    /// The straighten a line from `a` to `b` (straightened frame, normalised) asks for: nil for a click-sized line.
    public static func angle(from a: CGPoint, to b: CGPoint, in frame: CropFrame) -> Double? {
        guard hypot(b.x - a.x, b.y - a.y) >= shortest else { return nil }
        return frame.levelAngle(from: a, to: b)
    }
}
