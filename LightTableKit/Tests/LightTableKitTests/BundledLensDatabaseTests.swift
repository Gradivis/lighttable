import Foundation
import LightTableKit
import XCTest

/// LENS1: the lensfun database the Kit ships lands in the engine's config folder whole, marker last, and only once.
final class BundledLensDatabaseTests: XCTestCase {
    private let fm = FileManager.default
    private var config: URL!

    override func setUpWithError() throws {
        config = fm.testTemporaryDirectory.appending(path: "lens-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    func testTheBundleHoldsThePinnedDatabaseItsMarkerAndItsLicence() {
        let names = BundledLensDatabase.files.map(\.lastPathComponent)
        XCTAssertEqual(names.filter { $0.hasSuffix(".xml") }.count, 56, "lensfun data/db at the engine's pinned commit")
        XCTAssertTrue(names.contains("COPYING.CC_BY-SA_3.0"))
        XCTAssertTrue(names.contains("slr-canon.xml"))
    }

    func testAFreshConfigFolderGetsTheWholeDatabaseWithTheMarker() throws {
        XCTAssertFalse(BundledLensDatabase.isInstalled(in: config))
        XCTAssertTrue(BundledLensDatabase.install(into: config))
        let folder = BundledLensDatabase.folder(in: config)
        let marker = try String(contentsOf: folder.appending(path: BundledLensDatabase.marker), encoding: .utf8)
        XCTAssertTrue(marker.contains("43f9e001ab66c4fcdd4f400463f13b72f94b2288"), "the engine's `installed` check looks for its pinned commit")
        for file in BundledLensDatabase.files {
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: file.lastPathComponent)), try Data(contentsOf: file))
        }
        XCTAssertTrue(BundledLensDatabase.isInstalled(in: config))
        XCTAssertFalse(BundledLensDatabase.install(into: config), "installed once, the next start copies nothing")
    }

    func testAFolderOfAnotherCommitIsReplacedAndItsOldFilesGo() throws {
        let folder = BundledLensDatabase.folder(in: config)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("an older commit".utf8).write(to: folder.appending(path: BundledLensDatabase.marker))
        try Data("<lensdatabase/>".utf8).write(to: folder.appending(path: "slr-gone.xml"))
        try Data("<lensdatabase/>".utf8).write(to: folder.appending(path: "slr-canon.xml"))
        XCTAssertTrue(BundledLensDatabase.install(into: config))
        XCTAssertFalse(fm.fileExists(atPath: folder.appending(path: "slr-gone.xml").path))
        XCTAssertTrue(BundledLensDatabase.isInstalled(in: config))
    }

    func testAFileGoneMissingIsPutBack() throws {
        BundledLensDatabase.install(into: config)
        let canon = BundledLensDatabase.folder(in: config).appending(path: "slr-canon.xml")
        try fm.removeItem(at: canon)
        XCTAssertFalse(BundledLensDatabase.isInstalled(in: config))
        XCTAssertTrue(BundledLensDatabase.install(into: config))
        XCTAssertTrue(fm.fileExists(atPath: canon.path))
    }
}
