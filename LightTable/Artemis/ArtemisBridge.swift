//
//  ArtemisBridge.swift
//  LightTable
//
//  The assistant bridge is not part of this version. Its tools and its server (`ControlServer`) are in the source,
//  unused: nothing in the app creates a server, so no socket is ever opened, and no setting can switch it on
//  (`ArtemisSwitches.init(preferences:)`). DormantBridgeTests holds both to that.
//

import Foundation

enum ArtemisBridge {
    nonisolated static let socketName = "artemis.sock"
    nonisolated static let auditName = "artemis-audit.jsonl"

    /// Launched for a check, a snapshot, the DEV publish test, the icon maker or unit tests, where the bridge must stay off.
    nonisolated static var isHarnessLaunch: Bool { NSClassFromString("XCTestCase") != nil || isHarness(CommandLine.arguments) }

    nonisolated static func isHarness(_ arguments: [String]) -> Bool {
        arguments.contains { $0.hasPrefix("--check-") || ["--snapshot", "--snapshot-gallery", "--publish-dev-test"].contains($0) }
    }
}
