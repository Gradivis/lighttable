//
//  EditFlowLog.swift
//  LightTableKit
//
//  P0-FIX (2026-12-10): the unified log's `EditFlow` category (subsystem com.hyperhumans.lighttable), for the edit path's
//  quiet failures: an apply that did not land and why, a render queue timeout and how long the queue was held after it,
//  a long wait for the engine, a failed save. One line per event, never per frame.
//  Read with: log show --predicate 'subsystem == "com.hyperhumans.lighttable" && category == "EditFlow"' --last 1h
//

import Foundation
import os

public enum EditFlowLog {
    public static let log = Logger(subsystem: "com.hyperhumans.lighttable", category: "EditFlow")

    /// A wait for the engine shorter than this is not logged.
    public static let slowWait: Duration = .seconds(2)

    public static func seconds(_ duration: Duration) -> String {
        let c = duration.components
        return String(format: "%.1f", Double(c.seconds) + Double(c.attoseconds) / 1e18)
    }
}
