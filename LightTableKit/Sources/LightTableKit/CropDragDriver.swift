//
//  CropDragDriver.swift
//  LightTableKit
//
//  Crop slice (a) step 2b: one crop drag, from mouse-down to the end, on top of EditSession's command gesture
//  (docs/CROP-PLAN.md, "How perform is called"). It sends `crop.drag` with an explicit `start` (the rect at mouse-down),
//  so a late or dropped answer cannot drift the rect. Pointer moves are coalesced: one `perform` is in flight, and only
//  the newest pointer position waits for it. The gesture is ALWAYS ended, because an open one blocks the idle save:
//    - mouse-up (`end`), tool close and loss of focus (the same `end`, called by the tool): after the last perform sent
//      has returned, with the newest position sent first;
//    - idle (no pointer event for `idle`): the same end; a move after it carries on as a new gesture from where it ended;
//    - Esc (`cancel`): the state before the drag comes back at once, no undo step, any answer still on its way is dropped;
//    - a failed perform (refused, engine error): ends the gesture with what it has.
//

import CoreGraphics
import Foundation
import Observation

@MainActor
@Observable
public final class CropDragDriver {
    private struct Active {
        let gesture: CommandGesture
        let handle: String
        let from: CGPoint
        let start: [Double]
    }

    private let session: any EditSessioning
    private let idle: Duration
    private let currentRect: () -> [Double]
    private var active: Active?
    @ObservationIgnored private var pending: (to: CGPoint, keepRatio: Bool)?
    @ObservationIgnored private var ending = false
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var idleTimer: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Where an idle end left off, so the next move carries on from there.
    @ObservationIgnored private var resume: (handle: String, at: CGPoint)?
    @ObservationIgnored private var lastTo: CGPoint?

    public var isDragging: Bool { active != nil }

    /// `currentRect`: the crop rect now, `[x0, y0, x1, y1]` in the straightened frame (a drag's `start`).
    public init(session: any EditSessioning, idle: Duration = .milliseconds(1500), currentRect: @escaping () -> [Double]) {
        self.session = session
        self.idle = idle
        self.currentRect = currentRect
    }

    /// Mouse-down on `handle` (a `crop.drag` handle name) at `point`, normalised to the straightened frame.
    public func begin(handle: String, at point: CGPoint) {
        // A drag still going (or still sending its last position) drains first: the new one begins when it has ended, so
        // the session never closes the old gesture ahead of its newest answer.
        if active != nil {
            queued = Queued(handle: handle, at: point)
            resume = nil
            endNow()
            return
        }
        startGesture(handle: handle, at: point)
    }

    private struct Queued {
        var handle: String
        var at: CGPoint
        var move: (to: CGPoint, keepRatio: Bool)?
        var endRequested = false
    }

    @ObservationIgnored private var queued: Queued?

    private func startGesture(handle: String, at point: CGPoint) {
        generation &+= 1
        pump = nil
        pending = nil
        ending = false
        resume = nil
        lastTo = point
        active = Active(gesture: session.beginCommandGesture(), handle: handle, from: point, start: currentRect())
        restartIdle()
    }

    public func move(to point: CGPoint, keepRatio: Bool = false) {
        if active == nil, let resume {
            begin(handle: resume.handle, at: resume.at)
        }
        if queued != nil {
            queued?.move = (point, keepRatio)
            return
        }
        guard active != nil, !ending else { return }
        pending = (point, keepRatio)
        lastTo = point
        restartIdle()
        startPump()
    }

    /// Mouse-up, tool close or loss of focus.
    public func end() {
        resume = nil
        if queued != nil {
            queued?.endRequested = true
            return
        }
        endNow()
    }

    private func endNow() {
        guard active != nil else { return }
        ending = true
        idleTimer?.cancel()
        if pump == nil { finish() }
    }

    /// Esc.
    public func cancel() {
        // Esc while the next drag waits for the last to drain: the waiting one is dropped; the last still ends as it was.
        if queued != nil {
            queued = nil
            return
        }
        guard let open = active else { return }
        generation &+= 1
        pump = nil
        pending = nil
        ending = false
        resume = nil
        idleTimer?.cancel()
        active = nil
        session.cancelCommandGesture(open.gesture)
    }

    /// Returns once nothing is in flight (for tests and for a caller that must not go on before the end).
    public func settled() async {
        while let running = pump { await running.value; if pump == running { pump = nil } }
    }

    private func startPump() {
        guard pump == nil, active != nil else { return }
        let mine = generation
        pump = Task { [weak self] in
            guard let self else { return }
            while mine == self.generation, let open = self.active, let next = self.pending {
                self.pending = nil
                do {
                    try await self.session.perform("crop.drag", params: Self.params(open, to: next.to, keepRatio: next.keepRatio), in: open.gesture)
                } catch {
                    if mine == self.generation { self.pump = nil; self.finish() }
                    return
                }
            }
            guard mine == self.generation else { return }
            self.pump = nil
            if self.ending { self.finish() }
        }
    }

    private func finish() {
        guard let open = active else { return }
        active = nil
        pending = nil
        ending = false
        idleTimer?.cancel()
        session.endCommandGesture(open.gesture)
        guard let next = queued else { return }
        queued = nil
        startGesture(handle: next.handle, at: next.at)
        if let move = next.move { self.move(to: move.to, keepRatio: move.keepRatio) }
        if next.endRequested { end() }
    }

    private func restartIdle() {
        idleTimer?.cancel()
        let (idle, mine) = (idle, generation)
        idleTimer = Task { [weak self] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled, let self, mine == self.generation, let open = self.active, !self.ending else { return }
            self.resume = (open.handle, self.lastTo ?? open.from)
            self.endNow()
        }
    }

    public static func params(_ drag: (handle: String, from: CGPoint, start: [Double]), to: CGPoint, keepRatio: Bool) -> String {
        var object: [String: Any] = ["handle": drag.handle, "from": [drag.from.x, drag.from.y], "to": [to.x, to.y], "start": drag.start]
        if keepRatio { object["keepRatio"] = true }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func params(_ open: Active, to: CGPoint, keepRatio: Bool) -> String {
        params((open.handle, open.from, open.start), to: to, keepRatio: keepRatio)
    }
}
