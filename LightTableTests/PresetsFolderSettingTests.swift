//
//  PresetsFolderSettingTests.swift
//  LightTableTests
//
//  Presets folder setting: the chosen path's round trip through a PreferencesStore in a temporary folder (ST1d retired
//  reading presets from it: SettingsRetirementTests), and the UI-6 rename. Never the real Application Support,
//  preferences or iCloud.
//

import LightTableKit
import XCTest

final class PresetsFolderSettingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "PresetsFolderSettingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func store() -> PreferencesStore { PreferencesStore(folder: root.appending(path: "prefs", directoryHint: .isDirectory)) }

    func testAChosenPathIsStillReadSoST1dCanRetireIt() throws {
        let settings = store()
        settings.set(root.appending(path: "Mine").path, forKey: PresetsFolderSetting.preferencesKey)
        XCTAssertEqual(PresetsFolderSetting.chosenPath(store()), root.appending(path: "Mine").path)
        settings.set("", forKey: PresetsFolderSetting.preferencesKey)
        XCTAssertNil(PresetsFolderSetting.chosenPath(store()))
    }

    // MARK: Slice UI-6, the Recipes to Presets rename (temporary folders only)

    private var recipes: URL { root.appending(path: "Recipes", directoryHint: .isDirectory) }
    private var presets: URL { root.appending(path: "Presets", directoryHint: .isDirectory) }

    private func folder(_ url: URL, holding files: [String: String]) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: url.appending(path: name)) }
    }

    private func contents(_ url: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
            out[name] = try String(contentsOf: url.appending(path: name), encoding: .utf8)
        }
        return out
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testTheDefaultFolderIsNowCalledPresets() {
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: root).lastPathComponent, "Presets")
    }

    func testTheOldFolderIsMovedOnceWithEverythingInItAndASecondRunDoesNothing() throws {
        let files = ["mine.lcpreset": "mine", "notes.txt": "kept too"]
        try folder(recipes, holding: files)
        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: nil), .moved)
        XCTAssertFalse(exists(recipes))
        XCTAssertEqual(try contents(presets), files)
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: root).lastPathComponent, "Presets")

        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: nil), .nothingToMove)
        XCTAssertEqual(try contents(presets), files)
        XCTAssertFalse(exists(recipes))
    }

    func testWhenBothExistNeitherIsTouchedAndTheOldOneStaysInUse() throws {
        try folder(recipes, holding: ["old.lcpreset": "old"])
        try folder(presets, holding: ["new.lcpreset": "new"])
        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: nil), .bothExist)
        XCTAssertEqual(try contents(recipes), ["old.lcpreset": "old"])
        XCTAssertEqual(try contents(presets), ["new.lcpreset": "new"])
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: root).lastPathComponent, "Recipes")
    }

    func testAChosenFolderIsNeverMovedAndTheDefaultIsLeftAloneToo() throws {
        let chosen = root.appending(path: "Mine", directoryHint: .isDirectory)
        try folder(chosen, holding: ["c.lcpreset": "c"])
        try folder(recipes, holding: ["r.lcpreset": "r"])
        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: chosen.path), .customFolderChosen)
        // Even a chosen folder that is the old Recipes folder itself.
        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: recipes.path), .customFolderChosen)
        XCTAssertEqual(try contents(chosen), ["c.lcpreset": "c"])
        XCTAssertEqual(try contents(recipes), ["r.lcpreset": "r"])
        XCTAssertFalse(exists(presets))
    }

    func testAMissingNewFolderFallsBackToTheOldOne() throws {
        try folder(recipes, holding: ["r.lcpreset": "r"])
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: root).lastPathComponent, "Recipes", "before the move, or if it failed")
    }

    func testAnUnreadableNewFolderFallsBackToTheOldOne() throws {
        try folder(recipes, holding: ["r.lcpreset": "r"])
        try folder(presets, holding: [:])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: presets.path)
        let locked = presets
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: nil), .bothExist)
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: root).lastPathComponent, "Recipes")
        XCTAssertEqual(try contents(recipes), ["r.lcpreset": "r"])
    }

    func testNeitherFolderMeansPresetsAndNothingIsCreated() {
        XCTAssertEqual(PresetsFolderSetting.migrateLegacyFolder(in: root, chosenPath: nil), .nothingToMove)
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: root).lastPathComponent, "Presets")
        XCTAssertFalse(exists(presets))
        XCTAssertFalse(exists(recipes))
    }

    func testABundleBuiltBeforeTheRenameStillSeedsFromRecipes() throws {
        let renamed = root.appending(path: "New.bundle", directoryHint: .isDirectory)
        try folder(renamed.appending(path: "Presets"), holding: ["a.lcpreset": "a"])
        try folder(renamed.appending(path: "Recipes"), holding: ["a.lcpreset": "a"])
        let old = root.appending(path: "Old.bundle", directoryHint: .isDirectory)
        try folder(old.appending(path: "Recipes"), holding: ["a.lcpreset": "a"])
        XCTAssertEqual(try XCTUnwrap(EditPresetFolder.bundledPresets(in: XCTUnwrap(Bundle(url: renamed)))).lastPathComponent, "Presets")
        XCTAssertEqual(try XCTUnwrap(EditPresetFolder.bundledPresets(in: XCTUnwrap(Bundle(url: old)))).lastPathComponent, "Recipes")
    }
}
