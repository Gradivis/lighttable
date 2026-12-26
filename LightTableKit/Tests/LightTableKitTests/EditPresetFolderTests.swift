//
//  EditPresetFolderTests.swift
//  LightTableKitTests
//
//  Kit seam S4: the preset folder and its bundled source are the caller's; seeding happens once, then only reads.
//

import Foundation
import XCTest
@testable import LightTableKit

final class EditPresetFolderTests: XCTestCase {
    func testAnInjectedFolderIsSeededOnceFromItsBundledSource() throws {
        let fm = FileManager.default
        let root = fm.testTemporaryDirectory.appending(path: "EditPresetFolderTests-\(UUID().uuidString)")
        addTeardownBlock { try? fm.removeItem(at: root) }
        let bundled = root.appending(path: "bundled")
        try fm.createDirectory(at: bundled, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: bundled.appending(path: "a.\(EditPresetLibrary.fileExtension)"))
        try Data("x".utf8).write(to: bundled.appending(path: "notes.txt"))

        let shelf = EditPresetFolder(folder: root.appending(path: "Recipes"), bundled: bundled)
        XCTAssertTrue(shelf.seedIfMissing())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shelf.folder.path), ["a.\(EditPresetLibrary.fileExtension)"])
        XCTAssertFalse(shelf.seedIfMissing(), "a folder that is there is never seeded again")
        XCTAssertFalse(EditPresetFolder(folder: root.appending(path: "None"), bundled: nil).seedIfMissing())
    }
}
