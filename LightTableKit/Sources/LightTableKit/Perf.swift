//
//  Perf.swift
//  LightTableKit
//
//  PERF0: named intervals on the paths from an edit or a photo switch to pixels. Each is an os_signpost
//  interval (subsystem com.hyperhumans.lighttable, category perf), which costs next to nothing unless Instruments is
//  recording. The perf tests also set `recorder` to get the same intervals in process; the app never sets it.
//

import Foundation
import os

public enum Perf {
    public static let signposter = OSSignposter(subsystem: "com.hyperhumans.lighttable", category: "perf")

    public struct Interval: Sendable {
        public let name: String
        public let start: ContinuousClock.Instant
        public let end: ContinuousClock.Instant
        public let onMain: Bool
        public let note: String?

        public var milliseconds: Double {
            let d = end - start
            return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }
    }

    public final class Recorder: @unchecked Sendable {
        // @unchecked: `list` is only touched under the lock.
        private let lock = NSLock()
        private var list: [Interval] = []

        public init() {}

        public func add(_ interval: Interval) { lock.withLock { list.append(interval) } }
        public var intervals: [Interval] { lock.withLock { list } }
        public func reset() { lock.withLock { list.removeAll() } }
    }

    /// Set by the perf tests only. Written once before any measured work starts, read without a lock after.
    nonisolated(unsafe) public static var recorder: Recorder?

    private static var onMain: Bool { pthread_main_np() != 0 }

    public static func measure<T>(_ name: StaticString, note: @autoclosure () -> String? = nil, _ work: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        let start = ContinuousClock.now
        defer {
            signposter.endInterval(name, state)
            if let recorder { recorder.add(Interval(name: "\(name)", start: start, end: .now, onMain: onMain, note: note())) }
        }
        return try work()
    }

    // Stays on the caller's actor: a hop here would change task timing (the crop read lands before open returns).
    public static func measure<T>(_ name: StaticString, note: @autoclosure () -> String? = nil, _ work: () async throws -> T,
                                isolation: isolated (any Actor)? = #isolation) async rethrows -> T {
        let state = signposter.beginInterval(name)
        let start = ContinuousClock.now
        let main = recorder != nil && onMain
        defer {
            signposter.endInterval(name, state)
            if let recorder { recorder.add(Interval(name: "\(name)", start: start, end: .now, onMain: main, note: note())) }
        }
        return try await work()
    }

    /// An interval that began earlier (a queued request's wait), recorded when it ends.
    public static func span(_ name: StaticString, since start: ContinuousClock.Instant, note: @autoclosure () -> String? = nil) {
        guard let recorder else { return }
        let end = ContinuousClock.now
        signposter.emitEvent(name)
        recorder.add(Interval(name: "\(name)", start: start, end: end, onMain: onMain, note: note()))
    }

    public static func event(_ name: StaticString, note: @autoclosure () -> String? = nil) {
        signposter.emitEvent(name)
        guard let recorder else { return }
        let now = ContinuousClock.now
        recorder.add(Interval(name: "\(name)", start: now, end: now, onMain: onMain, note: note()))
    }
}
