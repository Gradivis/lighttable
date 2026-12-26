//
//  SettingsRetirementTests.swift
//  LightTableTests
//
//  ST1d: presets and settings come home to this Mac, and the presets' one-way copy to iCloud with deletions carried
//  through. The fixture is the user's setup on 2026-12-04, in this run's own folder only: preferences point at an iCloud
//  Recipes folder holding the same presets as Application Support/Presets, plus one only in iCloud and one edited
//  newer in each place. Nothing touches the real Application Support, preferences.json or iCloud Drive. Nothing is
//  deleted by a test: a preset or folder "deleted on the Mac" is moved away inside this run's temporary folder.
//

import LightTableKit
import XCTest

final class SettingsRetirementTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    /// Stands in for `~/Library/Application Support/LightTable`.
    private var home: URL!
    /// Stands in for iCloud Drive.
    private var drive: URL!
    private var recipes: URL!
    private var presets: URL!
    private let older = Date(timeIntervalSince1970: 1_764_000_000)
    private let newer = Date(timeIntervalSince1970: 1_764_700_000)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "lt-st1d-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = root.appending(path: "AppSupport/LightTable", directoryHint: .isDirectory)
        drive = root.appending(path: "iCloud Drive", directoryHint: .isDirectory)
        recipes = drive.appending(path: "Photos/LightTable/Recipes", directoryHint: .isDirectory)
        presets = home.appending(path: "Presets", directoryHint: .isDirectory)
        try fm.createDirectory(at: recipes, withIntermediateDirectories: true)
        try fm.createDirectory(at: presets, withIntermediateDirectories: true)
    }

    override func tearDown() {
        RecordMirror.current = nil
        RecordStore.current = nil
        super.tearDown()
    }

    // MARK: Helpers

    private func preset(_ name: String, _ look: String) -> Data {
        Data(#"{"format":"lightcraft-presets","version":1,"presets":[{"id":"user.\#(name)","name":"\#(name)","group":"Mine","settings":{"look":"\#(look)"}}]}"#.utf8)
    }

    private func write(_ data: Data, _ url: URL, modified: Date) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    private func prefs() -> PreferencesStore { PreferencesStore(folder: home) }

    /// Same: in both, byte for byte. Only iCloud. Cloud-newer: edited later in iCloud. Mac-newer: edited later here.
    /// Mac-only: never copied out yet.
    private func dinidhsSetup() throws -> PreferencesStore {
        try write(preset("Same", "a"), recipes.appending(path: "Same.lcpreset"), modified: older)
        try write(preset("Same", "a"), presets.appending(path: "Same.lcpreset"), modified: older)
        try write(preset("Only iCloud", "b"), recipes.appending(path: "Only iCloud.lcpreset"), modified: older)
        try write(preset("Cloud newer", "old"), presets.appending(path: "Cloud newer.lcpreset"), modified: older)
        try write(preset("Cloud newer", "new"), recipes.appending(path: "Cloud newer.lcpreset"), modified: newer)
        try write(preset("Mac newer", "old"), recipes.appending(path: "Mac newer.lcpreset"), modified: older)
        try write(preset("Mac newer", "new"), presets.appending(path: "Mac newer.lcpreset"), modified: newer)
        try write(preset("Mac only", "c"), presets.appending(path: "Mac only.lcpreset"), modified: older)
        let settings = prefs()
        settings.set(recipes.path, forKey: PresetsFolderSetting.preferencesKey)
        return settings
    }

    private func contents(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in try fm.contentsOfDirectory(atPath: folder.path) { out[name] = try Data(contentsOf: folder.appending(path: name)) }
        return out
    }

    private func retire(_ settings: PreferencesStore) -> SettingsRetirement.Outcome {
        SettingsRetirement.run(preferences: settings, home: home, iCloudRoot: drive)
    }

    // MARK: ST1d: presets come home

    func testEveryPresetComesHomeTheNewerWinsAndTheOtherIsKept() throws {
        let settings = try dinidhsSetup()
        let cloudBefore = try contents(recipes)
        let outcome = retire(settings)

        let here = try contents(presets)
        XCTAssertEqual(here["Same.lcpreset"], preset("Same", "a"))
        XCTAssertEqual(here["Only iCloud.lcpreset"], preset("Only iCloud", "b"), "a preset only in iCloud is copied in")
        XCTAssertEqual(here["Cloud newer.lcpreset"], preset("Cloud newer", "new"), "the newer iCloud edit wins")
        XCTAssertEqual(here["Cloud newer.lcpreset.before-st1.bak"], preset("Cloud newer", "old"), "this Mac's older one is kept")
        XCTAssertEqual(here["Mac newer.lcpreset"], preset("Mac newer", "new"), "the newer Mac edit stays")
        XCTAssertEqual(here["Mac newer.lcpreset.before-st1.bak"], preset("Mac newer", "old"), "iCloud's older one is kept here too")
        XCTAssertEqual(here["Mac only.lcpreset"], preset("Mac only", "c"))
        XCTAssertEqual(here.count, 7)
        XCTAssertEqual(try contents(recipes), cloudBefore, "the iCloud folder is only read")

        XCTAssertNil(settings.string(PresetsFolderSetting.preferencesKey), "presetsFolderPath retired")
        XCTAssertEqual(settings.string(PresetsFolderSetting.beforeST1Key), recipes.path)
        let reopened = prefs()
        XCTAssertNil(reopened.string(PresetsFolderSetting.preferencesKey))
        XCTAssertEqual(PresetsFolderSetting.iCloudRecipesPath(reopened), recipes.path, "the mirror still finds Recipes")
        XCTAssertEqual(Set(outcome.presetSeeds.map(\.canonical.lastPathComponent)), ["Same.lcpreset", "Only iCloud.lcpreset", "Cloud newer.lcpreset"],
                       "only presets the same in both places are seeded")
        XCTAssertEqual(try fm.attributesOfItem(atPath: presets.appending(path: "Only iCloud.lcpreset").path)[.modificationDate] as? Date, older,
                       "a copied-in preset keeps its time")
    }

    func testASecondRunChangesNothing() throws {
        let settings = try dinidhsSetup()
        _ = retire(settings)
        let after = try contents(presets)
        let outcome = retire(settings)
        XCTAssertEqual(try contents(presets), after)
        XCTAssertEqual(outcome, .init())
    }

    func testAPresetStillDownloadingKeepsTheSettingForTheNextLaunch() throws {
        let settings = try dinidhsSetup()
        let waiting = recipes.appending(path: "Only iCloud.lcpreset")
        JSONFile.datalessProbe.pretend([waiting])
        let outcome = retire(settings)
        XCTAssertNil(try contents(presets)["Only iCloud.lcpreset"])
        XCTAssertEqual(settings.string(PresetsFolderSetting.preferencesKey), recipes.path, "kept until every preset is in")
        XCTAssertTrue(outcome.log.contains { $0.contains("still downloading") })

        JSONFile.datalessProbe.download(waiting)
        _ = retire(settings)
        XCTAssertEqual(try contents(presets)["Only iCloud.lcpreset"], preset("Only iCloud", "b"))
        XCTAssertEqual(try contents(presets).keys.filter { $0.hasSuffix(".before-st1.bak") }.count, 2, "each loser kept once over both runs")
        XCTAssertNil(settings.string(PresetsFolderSetting.preferencesKey))
    }

    func testAPlaceholderStillInICloudKeepsTheSetting() throws {
        let settings = try dinidhsSetup()
        try Data("stub".utf8).write(to: recipes.appending(path: ".Not yet.lcpreset.icloud"))
        let outcome = retire(settings)
        XCTAssertEqual(settings.string(PresetsFolderSetting.preferencesKey), recipes.path)
        XCTAssertNil(settings.string(PresetsFolderSetting.beforeST1Key))
        XCTAssertTrue(outcome.log.contains { $0.hasPrefix("Not yet.lcpreset: still downloading") }, "\(outcome.log)")
        XCTAssertEqual(try contents(presets)["Only iCloud.lcpreset"], preset("Only iCloud", "b"), "what has arrived is still copied in")
    }

    func testADatalessOrEmptyChosenFolderKeepsTheSetting() throws {
        let settings = prefs()
        settings.set(recipes.path, forKey: PresetsFolderSetting.preferencesKey)
        var outcome = retire(settings)
        XCTAssertEqual(settings.string(PresetsFolderSetting.preferencesKey), recipes.path, "no presets listed: kept")
        XCTAssertTrue(outcome.log.contains { $0.contains("lists no presets") })

        try write(preset("Same", "a"), recipes.appending(path: "Same.lcpreset"), modified: older)
        JSONFile.datalessProbe.pretend([recipes])
        outcome = retire(settings)
        XCTAssertEqual(settings.string(PresetsFolderSetting.preferencesKey), recipes.path, "an evicted folder: kept")
        XCTAssertTrue(outcome.log.contains { $0.contains("still downloading") })
        XCTAssertNil(try contents(presets)["Same.lcpreset"])

        JSONFile.datalessProbe.download(recipes)
        _ = retire(settings)
        XCTAssertNil(settings.string(PresetsFolderSetting.preferencesKey))
        XCTAssertEqual(try contents(presets)["Same.lcpreset"], preset("Same", "a"))
    }

    func testAMissingChosenFolderIsWaitedFor() throws {
        let settings = prefs()
        settings.set(drive.appending(path: "Gone/Recipes").path, forKey: PresetsFolderSetting.preferencesKey)
        _ = retire(settings)
        XCTAssertNotNil(settings.string(PresetsFolderSetting.preferencesKey))
        XCTAssertNil(settings.string(PresetsFolderSetting.beforeST1Key))
    }

    func testNothingChosenIsANoOp() throws {
        let settings = prefs()
        XCTAssertEqual(retire(settings), .init())
        XCTAssertNil(settings.string(PresetsFolderSetting.beforeST1Key))
    }

    func testTheMacReadsItsOwnPresetsFolderWhateverWasChosen() throws {
        let settings = try dinidhsSetup()
        XCTAssertEqual(PresetsFolderSetting.defaultFolder(in: home).lastPathComponent, "Presets")
        XCTAssertEqual(PresetsFolderSetting.chosenPath(settings), recipes.path, "the chosen path is only read by the retirement")
    }

    // MARK: ST1d: settings in iCloud (alpha 59) come home

    func testSettingsInICloudAreCopiedInAndTheSettingUnset() throws {
        let cloud = drive.appending(path: "LightTable/Settings", directoryHint: .isDirectory)
        try write(Data(#"{"version":1,"personas":["cloud"]}"#.utf8), cloud.appending(path: "personas.json"), modified: newer)
        try write(Data(#"{"version":1,"personas":["mac"]}"#.utf8), home.appending(path: "personas.json"), modified: older)
        try write(Data(#"{"version":1,"hidden":[]}"#.utf8), cloud.appending(path: "archive.json"), modified: older)
        try write(Data("png".utf8), cloud.appending(path: "Personas/il/logo.png"), modified: older)
        try write(Data("unrelated".utf8), cloud.appending(path: "notes.txt"), modified: older)
        let settings = prefs()
        settings.set("LightTable/Settings", forKey: SettingsPointer.defaultsKey)

        _ = retire(settings)
        XCTAssertEqual(try Data(contentsOf: home.appending(path: "personas.json")), Data(#"{"version":1,"personas":["cloud"]}"#.utf8))
        XCTAssertEqual(try Data(contentsOf: home.appending(path: "personas.json.before-st1.bak")), Data(#"{"version":1,"personas":["mac"]}"#.utf8))
        XCTAssertEqual(try Data(contentsOf: home.appending(path: "archive.json")), Data(#"{"version":1,"hidden":[]}"#.utf8))
        XCTAssertEqual(try Data(contentsOf: home.appending(path: "Personas/il/logo.png")), Data("png".utf8))
        XCTAssertFalse(fm.fileExists(atPath: home.appending(path: "notes.txt").path), "only the settings' own files")
        XCTAssertNil(settings.string(SettingsPointer.defaultsKey))
        XCTAssertEqual(settings.string(SettingsRetirement.settingsBeforeST1Key), "LightTable/Settings")
        XCTAssertTrue(fm.fileExists(atPath: cloud.appending(path: "personas.json").path), "the iCloud copy is left as it is")
        XCTAssertEqual(SettingsLocation(local: home, iCloudRoot: drive, pointer: .store(settings)).start().iCloud, false,
                       "the settings are read on this Mac from now on")
    }

    // MARK: ST1d: the presets' copy to iCloud

    private func mirror(_ store: RecordStore, bundled: Set<String> = []) -> RecordMirror {
        RecordMirror(store: store, home: home, iCloudFolder: recipes.deletingLastPathComponent(), iCloudDrive: drive,
                     debounce: 3600, presets: presets, bundledPresetNames: bundled)
    }

    private func removed() throws -> [String] {
        try fm.contentsOfDirectory(atPath: recipes.appending(path: ".removed").path).sorted()
    }

    private func recipesIndex() throws -> [String: [String: Any]] {
        let index = try XCTUnwrap(JSONFile.read(recipes.appending(path: "index.json")))
        let files = try XCTUnwrap(index["files"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: files.map { ($0["name"] as? String ?? "?", $0) })
    }

    func testTheFirstPassWritesOnlyWhatDiffersAndKeepsNoEditCopies() throws {
        let settings = try dinidhsSetup()
        let outcome = retire(settings)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store)
        for seed in outcome.presetSeeds { mirror.seed(canonical: seed.canonical, destination: seed.copy) }
        mirror.saveSeeds()
        let untouched = try fm.attributesOfItem(atPath: recipes.appending(path: "Same.lcpreset").path)[.modificationDate] as? Date
        mirror.reconcile()

        XCTAssertEqual(mirror.waiting, 0)
        let cloud = try contents(recipes)
        for name in ["Same", "Only iCloud", "Cloud newer", "Mac newer", "Mac only"] {
            XCTAssertEqual(cloud["\(name).lcpreset"], try Data(contentsOf: presets.appending(path: "\(name).lcpreset")), name)
        }
        XCTAssertEqual(try fm.attributesOfItem(atPath: recipes.appending(path: "Same.lcpreset").path)[.modificationDate] as? Date, untouched)
        XCTAssertEqual(cloud.keys.filter { $0.contains(".icloud-edit-") }, ["Mac newer.lcpreset.icloud-edit-\(RecordStore.dayStamp.string(from: .now)).bak"],
                       "only the copy the Mac's newer edit replaced is kept, once")
        XCTAssertNil(cloud.keys.first { $0.hasSuffix(".before-st1.bak") && !$0.contains("icloud-edit") }, "the Mac's .bak files are never copied")

        let index = try recipesIndex()
        XCTAssertEqual(Set(index.keys), ["Same.lcpreset", "Only iCloud.lcpreset", "Cloud newer.lcpreset", "Mac newer.lcpreset", "Mac only.lcpreset"])
        XCTAssertEqual(index["Mac only.lcpreset"]?["sha256"] as? String, RecordStore.sha256(preset("Mac only", "c")))
        XCTAssertEqual(index["Mac only.lcpreset"]?["path"] as? String, "Photos/LightTable/Recipes/Mac only.lcpreset")
        XCTAssertEqual(index["Mac only.lcpreset"]?["kind"] as? String, "preset")
        let full = try XCTUnwrap(JSONFile.read(recipes.deletingLastPathComponent().appending(path: "index.json")))
        XCTAssertEqual((full["files"] as? [[String: Any]])?.filter { $0["kind"] as? String == "preset" }.count, 5)
        XCTAssertEqual(full["generation"] as? Int, try XCTUnwrap(JSONFile.read(recipes.appending(path: "index.json")))["generation"] as? Int)
    }

    func testAPresetDeletedOnTheMacIsTakenOffTheICloudCopyAndTheIndex() throws {
        try write(preset("Keep", "k"), presets.appending(path: "Keep.lcpreset"), modified: older)
        try write(preset("Drop", "d"), presets.appending(path: "Drop.lcpreset"), modified: older)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store)
        mirror.reconcile()
        XCTAssertEqual(Set(try recipesIndex().keys), ["Keep.lcpreset", "Drop.lcpreset"])
        let generation = mirror.snapshot.generation

        let elsewhere = root.appending(path: "moved-away", directoryHint: .isDirectory)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.moveItem(at: presets.appending(path: "Drop.lcpreset"), to: elsewhere.appending(path: "Drop.lcpreset"))
        mirror.presetsChanged()
        XCTAssertTrue(mirror.flush())

        XCTAssertFalse(fm.fileExists(atPath: recipes.appending(path: "Drop.lcpreset").path))
        XCTAssertTrue(fm.fileExists(atPath: recipes.appending(path: "Keep.lcpreset").path))
        let aside = try removed()
        XCTAssertEqual(aside.count, 1)
        XCTAssertTrue(aside[0].hasPrefix("Drop.") && aside[0].hasSuffix(".lcpreset"), aside[0])
        XCTAssertEqual(try Data(contentsOf: recipes.appending(path: ".removed/\(aside[0])")), preset("Drop", "d"), "never deleted outright")
        XCTAssertEqual(Set(try recipesIndex().keys), ["Keep.lcpreset"])
        XCTAssertGreaterThan(mirror.snapshot.generation, generation)
        XCTAssertNil(mirror.snapshot.files["Presets/Drop.lcpreset"])
    }

    func testAMissingPresetsFolderDeletesNothingAndAFileTheMirrorDidNotWriteIsNeverTouched() throws {
        try write(preset("Keep", "k"), presets.appending(path: "Keep.lcpreset"), modified: older)
        try write(preset("Theirs", "t"), recipes.appending(path: "Theirs.lcpreset"), modified: older)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store)
        mirror.reconcile()

        try fm.moveItem(at: presets, to: root.appending(path: "Presets moved away", directoryHint: .isDirectory))
        mirror.reconcile()
        XCTAssertTrue(fm.fileExists(atPath: recipes.appending(path: "Keep.lcpreset").path), "a missing folder never deletes")
        XCTAssertTrue(fm.fileExists(atPath: recipes.appending(path: "Theirs.lcpreset").path), "not written by the mirror")
        XCTAssertFalse((try recipesIndex()).keys.contains("Theirs.lcpreset"))
    }

    func testALostPresetsFolderSeededAgainWithTheExamplesTakesNothingAway() throws {
        let bundle = root.appending(path: "Bundle/Presets", directoryHint: .isDirectory)
        try write(preset("Example Brighter", "e1"), bundle.appending(path: "Example Brighter.lcpreset"), modified: older)
        try write(preset("Example Moody", "e2"), bundle.appending(path: "Example Moody.lcpreset"), modified: older)
        try fm.moveItem(at: presets, to: root.appending(path: "Presets made by setUp", directoryHint: .isDirectory))
        XCTAssertTrue(EditPresetFolder.seedIfMissing(presets, from: bundle))
        try write(preset("Mine", "m"), presets.appending(path: "Mine.lcpreset"), modified: older)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store, bundled: RecordMirror.presetNames(in: bundle))
        mirror.reconcile()
        XCTAssertEqual(Set(try recipesIndex().keys), ["Example Brighter.lcpreset", "Example Moody.lcpreset", "Mine.lcpreset"])

        // The Presets folder goes missing; the next list seeds it again with the two examples only.
        try fm.moveItem(at: presets, to: root.appending(path: "Presets lost", directoryHint: .isDirectory))
        _ = EditPresetFolder(folder: presets, bundled: bundle).list()
        mirror.presetsChanged()
        XCTAssertTrue(mirror.flush())

        XCTAssertEqual(try Data(contentsOf: recipes.appending(path: "Mine.lcpreset")), preset("Mine", "m"), "the user's copy survives")
        XCTAssertTrue(try recipesIndex().keys.contains("Mine.lcpreset"), "and stays in the index")
        XCTAssertNotNil(mirror.snapshot.files["Presets/Mine.lcpreset"])
        XCTAssertFalse(fm.fileExists(atPath: recipes.appending(path: ".removed").path))
        let log = try String(contentsOf: home.appending(path: "Records/migration.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("refused to take away all 1 of your presets"), log)
    }

    func testAPresetPutBackIsCopiedAgain() throws {
        try write(preset("Back", "1"), presets.appending(path: "Back.lcpreset"), modified: older)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store)
        mirror.reconcile()
        let away = root.appending(path: "away.lcpreset")
        try fm.moveItem(at: presets.appending(path: "Back.lcpreset"), to: away)
        mirror.presetsChanged()
        _ = mirror.snapshot
        try fm.moveItem(at: away, to: presets.appending(path: "Back.lcpreset"))
        XCTAssertTrue(mirror.flush())
        mirror.reconcile()
        XCTAssertTrue(fm.fileExists(atPath: recipes.appending(path: "Back.lcpreset").path))
        XCTAssertEqual(Set(try recipesIndex().keys), ["Back.lcpreset"])
    }

    /// SP-SAVE: a Preset saved from an edit reaches the iCloud copy and its index.json as any other, and the copy reads
    /// as a preset on the iPhone's reader (the Kit's).
    func testASavedPresetIsCopiedAndListedForTheIPhone() throws {
        try write(preset("Keep", "k"), presets.appending(path: "Keep.lcpreset"), modified: older)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store)
        mirror.reconcile()
        let generation = mirror.snapshot.generation

        let file = try EditPresetWriter.write(name: "Saved Look", group: "Mine", settings: ["light": ["exposure": 0.5]], to: presets)
        mirror.presetsChanged()
        XCTAssertTrue(mirror.flush())

        let index = try recipesIndex()
        XCTAssertEqual(Set(index.keys), ["Keep.lcpreset", "Saved Look.lcpreset"])
        XCTAssertEqual(index["Saved Look.lcpreset"]?["sha256"] as? String, RecordStore.sha256(try Data(contentsOf: file)))
        XCTAssertEqual(index["Saved Look.lcpreset"]?["kind"] as? String, "preset")
        XCTAssertGreaterThan(mirror.snapshot.generation, generation)
        let copy = recipes.appending(path: "Saved Look.lcpreset")
        guard case let .success(parsed, problems) = EditPresetLibrary.parse(try Data(contentsOf: copy), file: copy) else { return XCTFail("parses") }
        XCTAssertEqual(parsed.map(\.name), ["Saved Look"])
        XCTAssertEqual(problems, [])
    }

    /// EDN1e-Mobile: editions.json also goes into Recipes for LightTable on iPhone, rewritten only when it changes, and
    /// is never a preset: not in Recipes/index.json, never set aside when the presets change.
    func testEditionsAreCopiedIntoRecipesAndNeverReadAsAPreset() throws {
        try write(preset("Keep", "k"), presets.appending(path: "Keep.lcpreset"), modified: older)
        try write(preset("Drop", "d"), presets.appending(path: "Drop.lcpreset"), modified: older)
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = mirror(store)
        RecordMirror.current = mirror
        try JSONFile.write(home.appending(path: EditionFile.fileName), version: EditionFile.version) { _ in ["editions": ["abc": ["prints": []]]] }
        mirror.reconcile()

        let copy = recipes.appending(path: "editions.json")
        let settingsCopy = recipes.deletingLastPathComponent().appending(path: "Settings/editions.json")
        let mine = try Data(contentsOf: home.appending(path: EditionFile.fileName))
        XCTAssertEqual(try Data(contentsOf: copy), mine)
        XCTAssertEqual(try Data(contentsOf: settingsCopy), mine, "the Settings copy is kept as before")
        XCTAssertEqual(Set(try recipesIndex().keys), ["Keep.lcpreset", "Drop.lcpreset"])
        let stamp = try XCTUnwrap(FileStamp.of(copy))
        let generation = mirror.snapshot.generation

        mirror.reconcile()
        XCTAssertEqual(FileStamp.of(copy), stamp, "unchanged: not written again")
        XCTAssertEqual(mirror.snapshot.generation, generation)

        try JSONFile.write(home.appending(path: EditionFile.fileName), version: EditionFile.version) { _ in ["editions": ["def": ["prints": []]]] }
        XCTAssertTrue(mirror.flush())
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: home.appending(path: EditionFile.fileName)))

        let elsewhere = root.appending(path: "moved-away", directoryHint: .isDirectory)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.moveItem(at: presets.appending(path: "Drop.lcpreset"), to: elsewhere.appending(path: "Drop.lcpreset"))
        mirror.presetsChanged()
        XCTAssertTrue(mirror.flush())
        XCTAssertTrue(fm.fileExists(atPath: copy.path), "never swept with the presets")
        XCTAssertEqual(try removed().count, 1)
        XCTAssertEqual(try removed().filter { $0.hasPrefix("editions") }, [])
        XCTAssertEqual(Set(try recipesIndex().keys), ["Keep.lcpreset"])
    }

    func testWithoutPresetsEditionsStayInSettingsOnly() throws {
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = RecordMirror(store: store, home: home, iCloudFolder: recipes.deletingLastPathComponent(), iCloudDrive: drive, debounce: 3600)
        RecordMirror.current = mirror
        try JSONFile.write(home.appending(path: EditionFile.fileName), version: EditionFile.version) { _ in ["editions": [:]] }
        XCTAssertTrue(mirror.flush())
        XCTAssertTrue(fm.fileExists(atPath: recipes.deletingLastPathComponent().appending(path: "Settings/editions.json").path))
        XCTAssertFalse(fm.fileExists(atPath: recipes.appending(path: "editions.json").path))
    }
}
