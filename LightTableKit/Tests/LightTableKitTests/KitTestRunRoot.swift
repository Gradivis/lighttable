//
//  KitTestRunRoot.swift
//  LightTableKitTests
//
//  The Kit's copy of the app's LightTestRunRoot (TMP1, TH2): one folder per `swift test` run,
//  LightTableKitTestRun-<pid>-<uuid> in the temp folder, which the tests make their folders under and which is removed
//  when the bundle finishes. It never removes a path that is not directly in the temp folder with that prefix.
//

import Foundation
import XCTest

extension FileManager {
    /// Stands in for temporaryDirectory inside the Kit tests: this run's own folder, removed when the run ends.
    var testTemporaryDirectory: URL { KitTestRunRoot.url }
}

final class KitTestRunRoot: NSObject, XCTestObservation {
    static let prefix = "LightTableKitTestRun-"

    static let url: URL = {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        removeAbandonedRunRoots()
        // SPM test bundles have no principal class, so the observer joins on first use (always before the bundle ends).
        XCTestObservationCenter.shared.addTestObserver(observer)
        return root
    }()

    private static let observer = KitTestRunRoot()

    func testBundleDidFinish(_ testBundle: Bundle) {
        KitTestRunRoot.remove(KitTestRunRoot.url)
    }

    private static func remove(_ root: URL) {
        let parent = root.deletingLastPathComponent().standardizedFileURL.path
        guard root.lastPathComponent.hasPrefix(prefix),
              parent == FileManager.default.temporaryDirectory.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: root)
    }

    /// Run folders of runs that were killed (testBundleDidFinish never ran for them) whose process no longer exists.
    private static func removeAbandonedRunRoots() {
        let temp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            guard let pid = Int32(name.dropFirst(prefix.count).prefix { $0 != "-" }), pid != getpid(),
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            remove(temp.appending(path: name, directoryHint: .isDirectory))
        }
    }
}
