//
//  SkinLibraryTests.swift
//  LightTableTests
//
//  SK2: the Skins folder as Settings › Appearance uses it (list, import, choose, reload), always in a throwaway folder.
//

import LightTableKit
import XCTest

final class SkinLibraryTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var folder: URL!
    private var bundled: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "skins-\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = root.appending(path: "Skins", directoryHint: .isDirectory)
        bundled = root.appending(path: "Bundle/Skins", directoryHint: .isDirectory)
        try fm.createDirectory(at: bundled, withIntermediateDirectories: true)
        try skin("High Contrast", corner: 3).write(to: bundled.appending(path: "High Contrast.ltskin"))
    }

    override func tearDown() {
        ActiveSkin.shared.skin = .standard
        super.tearDown()
    }

    private func skin(_ name: String, corner: Double) -> Data {
        Data(#"{"format":"lighttable-skin","version":1,"manifest":{"name":"\#(name)","author":"Test"},"radii":{"corner":\#(corner)}}"#.utf8)
    }

    /// Taken out of a folder without deleting anything (the run's folder goes at the end of the run).
    private func moveAway(_ url: URL) throws {
        let away = root.appending(path: "moved-away-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        try fm.moveItem(at: url, to: away.appending(path: url.lastPathComponent))
    }

    private func library() -> SkinLibrary { SkinLibrary(folder: folder, bundled: bundled) }

    func testTheFolderIsSeededWithTheSampleOnceAndListed() throws {
        let listing = library().list()
        XCTAssertEqual(listing.skins.map(\.fileName), ["High Contrast.ltskin"])
        XCTAssertEqual(listing.skins.first?.file.manifest.name, "High Contrast")
        try moveAway(folder.appending(path: "High Contrast.ltskin"))
        XCTAssertTrue(library().list().skins.isEmpty, "a folder that is there is never seeded again")
    }

    func testABrokenFileIsListedWithItsReasonAndOtherFilesAreIgnored() throws {
        _ = library().list()
        try Data("{".utf8).write(to: folder.appending(path: "Broken.ltskin"))
        try Data("x".utf8).write(to: folder.appending(path: "notes.txt"))
        let listing = library().list()
        XCTAssertEqual(listing.skins.map(\.fileName), ["High Contrast.ltskin"])
        XCTAssertEqual(listing.unreadable.map(\.fileName), ["Broken.ltskin"])
        XCTAssertFalse(listing.unreadable[0].reason.isEmpty)
    }

    func testANamelessSkinIsCalledByItsFileName() throws {
        _ = library().list()
        try Data(#"{"format":"lighttable-skin"}"#.utf8).write(to: folder.appending(path: "Quiet.ltskin"))
        XCTAssertEqual(library().list().skins.first { $0.fileName == "Quiet.ltskin" }?.name, "Quiet")
    }

    func testImportCopiesInNeverOverwritesAndRefusesWhatIsNotASkin() throws {
        let outside = root.appending(path: "Downloads", directoryHint: .isDirectory)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let mine = outside.appending(path: "High Contrast.ltskin")
        try skin("Mine", corner: 8).write(to: mine)
        let notSkin = outside.appending(path: "Preset.ltskin")
        try Data(#"{"format":"lightcraft-presets"}"#.utf8).write(to: notSkin)

        let result = library().importSkins([mine, notSkin])
        XCTAssertEqual(result.imported, ["High Contrast 2.ltskin"])
        XCTAssertEqual(result.refused.map(\.fileName), ["Preset.ltskin"])
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "High Contrast.ltskin")), skin("High Contrast", corner: 3), "the sample is untouched")
        XCTAssertEqual(library().load("High Contrast 2.ltskin")?[.corner], 8)
        XCTAssertTrue(fm.fileExists(atPath: mine.path), "an import copies, never moves")
    }

    func testLoadingAMissingOrBrokenSkinGivesNothing() throws {
        _ = library().list()
        try Data("{".utf8).write(to: folder.appending(path: "Broken.ltskin"))
        XCTAssertNil(library().load("Gone.ltskin"))
        XCTAssertNil(library().load("Broken.ltskin"))
        XCTAssertNil(library().load("../High Contrast.ltskin"), "a name, never a path")
    }

    // MARK: Choosing

    func testTheChosenSkinIsActiveAndSavedAndResetGoesBackToTheStandardOne() throws {
        let prefs = PreferencesStore(folder: root.appending(path: "prefs", directoryHint: .isDirectory))
        let active = ActiveSkin()
        let store = AppearanceStore(store: prefs, skins: library(), active: active)
        XCTAssertEqual(active.skin, .standard)
        store.settings.skinFile = "High Contrast.ltskin"
        XCTAssertEqual(active.skin[.corner], 3)
        XCTAssertEqual(active.fileName, "High Contrast.ltskin")

        let again = ActiveSkin()
        _ = AppearanceStore(store: prefs, skins: library(), active: again)
        XCTAssertEqual(again.skin[.corner], 3, "the choice is saved and read back at launch")

        store.reset()
        XCTAssertEqual(active.skin, .standard)
        XCTAssertNil(active.fileName)
    }

    func testAChosenSkinThatIsGoneFallsBackToTheStandardOneAndReloadPicksUpAnEdit() throws {
        let prefs = PreferencesStore(folder: root.appending(path: "prefs", directoryHint: .isDirectory))
        let active = ActiveSkin()
        let store = AppearanceStore(store: prefs, skins: library(), active: active)
        store.settings.skinFile = "High Contrast.ltskin"
        try skin("High Contrast", corner: 7).write(to: folder.appending(path: "High Contrast.ltskin"))
        XCTAssertEqual(active.skin[.corner], 3, "no file watcher")
        store.reloadSkin()
        XCTAssertEqual(active.skin[.corner], 7)
        try moveAway(folder.appending(path: "High Contrast.ltskin"))
        store.reloadSkin()
        XCTAssertEqual(active.skin, .standard)
        XCTAssertEqual(store.settings.skinFile, "High Contrast.ltskin", "the choice stays, so putting the file back restores it")
    }

    func testTheSkinSettingIsReadTolerantly() throws {
        XCTAssertNil(AppearanceSettings().skinFile)
        let bad = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"skinFile": 7, "glitchIntensity": 0.5}"#.utf8))
        XCTAssertNil(bad.skinFile)
        XCTAssertEqual(bad.glitchIntensity, 0.5)
        let good = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"skinFile": "Mine.ltskin"}"#.utf8))
        XCTAssertEqual(good.skinFile, "Mine.ltskin")
    }

    // MARK: On top of the skin

    func testThePersonsAccentAndWarningWinOverTheSkins() {
        var skin = Skin.standard
        skin[.accent] = SkinColourPair(SkinColour(hex: "#FF8800")!)
        skin[.warning] = SkinColourPair(SkinColour(hex: "#FFCC00")!)
        var look = AppearanceSettings()
        XCTAssertEqual(look.accent(on: skin), skin[.accent])
        XCTAssertNil(look.accent(on: .standard), "neither: the asset catalogue's")
        XCTAssertEqual(look.warning(on: skin), SkinColour(hex: "#FFCC00"), "white is the default, so the skin's shows")
        look.accentHex = "#3B82F6"
        look.warningHex = "#EF4444"
        XCTAssertEqual(look.accent(on: skin), SkinColourPair(SkinColour(hex: "#3B82F6")!))
        XCTAssertEqual(look.warning(on: skin), SkinColour(hex: "#EF4444"))
        XCTAssertEqual(AppearanceSettings().warning(on: .standard), .white)
    }

    // MARK: The iCloud copy

    /// As the presets: `<iCloud>/Photos/LightTable/Skins/`, never listed for the iPhone's Recipes, a removal set aside.
    func testSkinsAreCopiedToICloudAndARemovedOneIsSetAside() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(root.path, nil))
        defer { free(real) }
        let base = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        let home = base.appending(path: "AppSupport/LightTable", directoryHint: .isDirectory)
        let drive = base.appending(path: "iCloud Drive", directoryHint: .isDirectory)
        let lightTable = drive.appending(path: "Photos/LightTable", directoryHint: .isDirectory)
        let presets = home.appending(path: "Presets", directoryHint: .isDirectory)
        let skins = home.appending(path: "Skins", directoryHint: .isDirectory)
        for made in [lightTable.appending(path: "Recipes"), presets, skins] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
        try skin("Mine", corner: 8).write(to: skins.appending(path: "Mine.ltskin"))
        try skin("Keep", corner: 6).write(to: skins.appending(path: "Keep.ltskin"))
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = RecordMirror(store: store, home: home, iCloudFolder: lightTable, iCloudDrive: drive, debounce: 3600,
                                  presets: presets, skins: skins)
        mirror.reconcile()

        let copies = lightTable.appending(path: "Skins", directoryHint: .isDirectory)
        XCTAssertEqual(try Data(contentsOf: copies.appending(path: "Mine.ltskin")), skin("Mine", corner: 8))
        let index = try XCTUnwrap(JSONFile.read(lightTable.appending(path: "index.json")))
        XCTAssertEqual((index["files"] as? [[String: Any]])?.filter { $0["kind"] as? String == "skin" }.count, 2)
        let recipes = try XCTUnwrap(JSONFile.read(lightTable.appending(path: "Recipes/index.json")))
        XCTAssertEqual((recipes["files"] as? [[String: Any]])?.count, 0, "the iPhone's Recipes index lists presets only")

        try moveAway(skins.appending(path: "Mine.ltskin"))
        mirror.skinsChanged()
        XCTAssertTrue(mirror.flush())
        XCTAssertFalse(fm.fileExists(atPath: copies.appending(path: "Mine.ltskin").path))
        XCTAssertTrue(fm.fileExists(atPath: copies.appending(path: "Keep.ltskin").path))
        let aside = try fm.contentsOfDirectory(atPath: copies.appending(path: ".removed").path)
        XCTAssertEqual(aside.count, 1)
        XCTAssertTrue(aside[0].hasPrefix("Mine.") && aside[0].hasSuffix(".ltskin"), aside[0])
    }

    // MARK: The shipped sample

    func testTheShippedSampleSkinReadsCleanlyAndHasNoContrastWarnings() throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/Skins/High Contrast.ltskin")
        let file = try SkinFile(data: Data(contentsOf: sample))
        XCTAssertEqual(file.problems, [])
        XCTAssertEqual(file.skin.contrastWarnings(), [])
        XCTAssertNotEqual(file.skin, .standard)
        XCTAssertFalse(file.manifest.name.isEmpty)
        XCTAssertFalse(file.manifest.licence.isEmpty)
    }
}
