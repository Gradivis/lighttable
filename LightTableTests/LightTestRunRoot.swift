//
//  LightTestRunRoot.swift
//  LightTableTests
//
//  One folder per test run: LightTableTestRun-<pid>-<uuid> inside the real user temp folder. The tests make their
//  temporary folders under it (FileManager.testTemporaryDirectory, LightTestRunRoot.path), and at bundle end only
//  that folder is removed. It never removes a path that is not directly under the real user temp
//  folder with that prefix. (Setting TMPDIR does not work: NSTemporaryDirectory ignores it on macOS, so the model reads
//  LT_TEST_RUN_ROOT through FileManager.runTemporaryDirectory instead.)
//

import Foundation
import XCTest

extension FileManager {
    /// Stands in for temporaryDirectory inside the tests: this run's own folder, removed when the run ends.
    var testTemporaryDirectory: URL { LightTestRunRoot.url }
}

@objc(LightTestRunRoot)
final class LightTestRunRoot: NSObject, XCTestObservation {
    static let prefix = "LightTableTestRun-"

    static let realTemp: URL = realUserTemp()

    static let url: URL = {
        let root = realTemp.appending(path: "\(prefix)\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("LT_TEST_RUN_ROOT", root.path, 1)
        return root
    }()

    /// The run root as a path with a trailing slash, in the shape NSTemporaryDirectory() returns.
    static var path: String { url.path + "/" }

    override init() {
        super.init()
        _ = LightTestRunRoot.url
        LightTestRunRoot.removeAbandonedRunRoots(in: LightTestRunRoot.realTemp)
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    /// Removes the run roots of runs that were killed (a hang stopped by the time allowance, a crash), for which
    /// testBundleDidFinish never ran: only prefixed folders directly in `realTemp` whose process no longer exists.
    static func removeAbandonedRunRoots(in realTemp: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: realTemp.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            guard let pid = Int32(name.dropFirst(prefix.count).prefix { $0 != "-" }), pid != getpid(),
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            _ = removeRunRoot(realTemp.appending(path: name, directoryHint: .isDirectory), realTemp: realTemp)
        }
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        _ = LightTestRunRoot.removeRunRoot(LightTestRunRoot.url, realTemp: LightTestRunRoot.realTemp)
    }

    /// Removes `candidate` only when it sits directly under `realTemp` and carries the run-root prefix.
    static func removeRunRoot(_ candidate: URL, realTemp: URL) -> Bool {
        let parent = candidate.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        guard candidate.lastPathComponent.hasPrefix(prefix),
              parent == realTemp.resolvingSymlinksInPath().standardizedFileURL.path else { return false }
        return (try? FileManager.default.removeItem(at: candidate)) != nil
    }

    static func realUserTemp() -> URL {
        var buffer = [Int8](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let path = length > 0 ? String(cString: buffer) : NSTemporaryDirectory()
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
