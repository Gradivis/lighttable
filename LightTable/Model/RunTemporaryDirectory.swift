//
//  RunTemporaryDirectory.swift
//  LightTable
//
//  The temporary folder for scratch work. Normally the system one; a test run sets LT_TEST_RUN_ROOT (LightTestRunRoot)
//  so what the model makes during tests lands in that run's own folder, which is removed when the run ends.
//

import Foundation

extension FileManager {
    var runTemporaryDirectory: URL {
        if let root = ProcessInfo.processInfo.environment["LT_TEST_RUN_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root, isDirectory: true)
        }
        return temporaryDirectory
    }
}
