//
//  SliderDrag.swift
//  LightTable
//
//  PERF-F: a slider drag. The handle follows the pointer from its own value (never waiting for the edit model to come
//  back), and the value reaches the edits at most once per display frame: each commit re-draws the inspector and asks the
//  engine again, so pointer events faster than that were main-thread work nobody saw. The last value always lands, by a
//  trailing commit while the drag goes on and at its end.
//

import Foundation

struct SliderDrag: Equatable {
    static let commitInterval: TimeInterval = 1.0 / 60

    enum Move: Equatable {
        case commit(Double)
        /// Held: commit `flush` after this long (no other trailing commit is waiting).
        case flushAfter(TimeInterval)
        /// Held: the trailing commit already waiting takes it.
        case wait
    }

    /// The value the handle shows; nil when no drag is going.
    private(set) var shown: Double?
    private var lastCommit: TimeInterval?
    private var pending: Double?
    private var flushWaiting = false

    var active: Bool { shown != nil }

    mutating func move(to value: Double, at now: TimeInterval) -> Move {
        shown = value
        if let lastCommit, now - lastCommit < Self.commitInterval {
            pending = value
            if flushWaiting { return .wait }
            flushWaiting = true
            return .flushAfter(Self.commitInterval - (now - lastCommit))
        }
        lastCommit = now
        pending = nil
        return .commit(value)
    }

    /// The trailing commit: the held value, or nil when there is none or the drag has ended.
    mutating func flush(at now: TimeInterval) -> Double? {
        flushWaiting = false
        guard active, let value = pending else { return nil }
        pending = nil
        lastCommit = now
        return value
    }

    struct Ending: Equatable {
        /// A value moved to but not yet committed, to commit before the drag is ended.
        let last: Double?
    }

    /// The drag is over (released or cancelled); nil when none was going, so it is ended once.
    mutating func end() -> Ending? {
        guard active else { return nil }
        let ending = Ending(last: pending)
        self = SliderDrag()
        return ending
    }
}
