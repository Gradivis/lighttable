//
//  LightTestRunRootTests.swift
//  LightTableTests
//
//  The run root: the tests' temporary folder and the model's sit inside this run's LightTableTestRun-* folder, and the
//  remover refuses any path that is not directly under the real user temp folder with that prefix. The remover is only
//  ever pointed at folders made here inside this run's own root, never at the real user temp folder.
//

import XCTest

final class LightTestRunRootTests: XCTestCase {
    func testTheTestsAndTheModelUseTheRunRoot() {
        let fm = FileManager.default
        let root = fm.testTemporaryDirectory.resolvingSymlinksInPath().path
        XCTAssertTrue(fm.fileExists(atPath: root))
        XCTAssertEqual(fm.runTemporaryDirectory.resolvingSymlinksInPath().path, root)
        XCTAssertTrue(URL(fileURLWithPath: root).lastPathComponent.hasPrefix(LightTestRunRoot.prefix), root)
        XCTAssertEqual(URL(fileURLWithPath: root).deletingLastPathComponent().path,
                       LightTestRunRoot.realTemp.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    func testRemoverRefusesPathsOutsideTheRealTempFolderOrWithoutThePrefix() throws {
        let fm = FileManager.default
        let fakeReal = fm.testTemporaryDirectory.appending(path: "fake-real-\(UUID().uuidString)", directoryHint: .isDirectory)
        let ok = fakeReal.appending(path: "\(LightTestRunRoot.prefix)1-x", directoryHint: .isDirectory)
        let noPrefix = fakeReal.appending(path: "Other-1-x", directoryHint: .isDirectory)
        let nested = ok.appending(path: "\(LightTestRunRoot.prefix)2-y", directoryHint: .isDirectory)
        for url in [ok, noPrefix, nested] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }

        XCTAssertFalse(LightTestRunRoot.removeRunRoot(noPrefix, realTemp: fakeReal))
        XCTAssertFalse(LightTestRunRoot.removeRunRoot(nested, realTemp: fakeReal))
        XCTAssertFalse(LightTestRunRoot.removeRunRoot(fakeReal, realTemp: fakeReal.deletingLastPathComponent()))
        XCTAssertTrue(fm.fileExists(atPath: noPrefix.path))
        XCTAssertTrue(fm.fileExists(atPath: nested.path))

        XCTAssertTrue(LightTestRunRoot.removeRunRoot(ok, realTemp: fakeReal))
        XCTAssertFalse(fm.fileExists(atPath: ok.path))
        XCTAssertTrue(fm.fileExists(atPath: noPrefix.path))
    }

    func testOnlyTheRunRootsOfRunsThatAreGoneAreSweptAway() throws {
        let fm = FileManager.default
        let fakeReal = fm.testTemporaryDirectory.appending(path: "fake-real-\(UUID().uuidString)", directoryHint: .isDirectory)
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let prefix = LightTestRunRoot.prefix
        let gone = fakeReal.appending(path: "\(prefix)\(ended.processIdentifier)-x", directoryHint: .isDirectory)
        let mine = fakeReal.appending(path: "\(prefix)\(getpid())-y", directoryHint: .isDirectory)
        let alive = fakeReal.appending(path: "\(prefix)1-z", directoryHint: .isDirectory)
        let unnumbered = fakeReal.appending(path: "\(prefix)x-w", directoryHint: .isDirectory)
        let other = fakeReal.appending(path: "Other-\(ended.processIdentifier)-v", directoryHint: .isDirectory)
        for url in [gone, mine, alive, unnumbered, other] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }

        LightTestRunRoot.removeAbandonedRunRoots(in: fakeReal)

        XCTAssertFalse(fm.fileExists(atPath: gone.path), "its process has ended")
        for kept in [mine, alive, unnumbered, other] { XCTAssertTrue(fm.fileExists(atPath: kept.path), kept.lastPathComponent) }
    }
}
