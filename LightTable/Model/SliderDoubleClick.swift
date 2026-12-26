//
//  SliderDoubleClick.swift
//  LightTable
//
//  A double-click on a native slider's track resets its control as one undo step, like a double tap on the iPhone.
//  No double-tap watcher sits over the slider (one swallowed the next click elsewhere): the press
//  reads its own click count instead. The native slider jumps to the first click, so a click's gesture stays open for
//  the double-click interval; a second press puts the value back inside that same gesture (a step that ends where it
//  began is dropped) and then resets, leaving the reset as the only step.
//

import Foundation

struct SliderDoubleClick: Equatable {
    enum Press: Equatable {
        case normal
        /// Put the value back to `restore` inside the still-open gesture (when there is one), then reset.
        case reset(restore: Double?)
    }

    enum End: Equatable { case now, later(generation: Int) }

    private var startValue: Double?
    private var sets = 0
    private var resetting = false
    private var pendingEnd = false
    private(set) var generation = 0

    mutating func begin(clickCount: Int, value: Double) -> Press {
        if clickCount >= 2 {
            let restore = pendingEnd ? startValue : nil
            (pendingEnd, resetting, startValue) = (false, true, nil)
            return .reset(restore: restore)
        }
        (startValue, sets, resetting, pendingEnd) = (value, 0, false, false)
        return .normal
    }

    /// Whether a value the slider sends goes through: the second press of a double-click sends none, so the reset stands.
    mutating func passes() -> Bool {
        guard !resetting else { return false }
        sets += 1
        return true
    }

    /// A press that sent at most one value was a click: its end waits in case a second click follows.
    mutating func end() -> End {
        if resetting || sets > 1 {
            (resetting, startValue) = (false, nil)
            return .now
        }
        pendingEnd = true
        generation += 1
        return .later(generation: generation)
    }

    /// The double-click interval is over: whether the click's gesture still needs ending.
    mutating func expire(generation: Int) -> Bool {
        guard pendingEnd, generation == self.generation else { return false }
        (pendingEnd, startValue) = (false, nil)
        return true
    }
}
