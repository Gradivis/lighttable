//
//  SetOnePreferencesTests.swift
//  LightTableTests
//
//  SET1: every user setting in preferences.json, surviving updates. The keys moved from
//  UserDefaults round trip through the file, unknown keys survive, the one-off import takes them from a throwaway
//  defaults suite once and never over the file, a value of another shape reads as absent and stays, the pre-update copy
//  keeps the last five, and an unreadable file gets one copy beside it. Unique temporary folders and throwaway suites
//  only; nothing is deleted (copies past five go to a folder of the test's own).
//

import XCTest

@MainActor
final class SetOnePreferencesTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private var suites: [String] = []

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableSetOnePrefs/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() {
        SaveNotice.shared.reset()
        for name in suites { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    }

    private var file: URL { folder.appending(path: PreferencesStore.fileName) }

    private func write(_ json: String) throws { try Data(json.utf8).write(to: file) }

    // MARK: Round trips

    func testEveryMovedKeyRoundTripsThroughTheFile() throws {
        let store = PreferencesStore(folder: folder)
        let credits = ["dinidh": PersonaCredit(artistName: "A", copyrightTemplate: "© {year} A", website: "a.example")]
        ExportCredits.save(credits, in: store)
        ExportDestinations.remember(folder, for: "dinidh", in: store)
        FavouritesStore.preferences(store).write(Favourites(keys: ["basic/tone", "gone/old"]))
        let lists = ProfileShortlists(store: store)
        lists.toggleFavourite("lc.mono")
        lists.noteApplied("lc.color")
        EditPanelPreference.preferences(store).set(true)
        let ui = UISettings(store: store)
        ui.photoGridSize = 400
        ui.tileSize = 260
        ui.gallerySort = .client
        ui.photoshootSort = .shootDate
        ui.embeddedEngine = false
        ui.superLoupe = false
        ui.neuralBrush = false
        ui.cropSuggestions = true

        let again = PreferencesStore(folder: folder)
        XCTAssertEqual(ExportCredits.records(in: again), credits)
        XCTAssertEqual(ExportDestinations.last(for: "dinidh", in: again)?.standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertEqual(FavouritesStore.preferences(again).favourites.keys, ["basic/tone", "gone/old"])
        XCTAssertEqual(ProfileShortlists(store: again).favourites, ["lc.mono"])
        XCTAssertEqual(ProfileShortlists(store: again).recent, ["lc.color"])
        XCTAssertTrue(EditPanelPreference.preferences(again).shown)
        let read = UISettings(store: again)
        XCTAssertEqual(read.photoGridSize, 400)
        XCTAssertEqual(read.tileSize, 260)
        XCTAssertEqual(read.gallerySort, .client)
        XCTAssertEqual(read.photoshootSort, .shootDate)
        XCTAssertFalse(read.embeddedEngine)
        XCTAssertFalse(read.superLoupe)
        XCTAssertFalse(read.neuralBrush)
        XCTAssertTrue(read.cropSuggestions)
        XCTAssertEqual(GridSize.stored(in: again), 400)
        XCTAssertFalse(EngineChoice.embedded(in: again))
        XCTAssertFalse(NeuralBrushSwitch.on(in: again))

        let json = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual(json["favouriteTools"] as? [String], ["basic/tone", "gone/old"], "a plain list in the file")
        XCTAssertEqual((json["exportCredits"] as? [String: [String: String]])?["dinidh"]?["artistName"], "A", "a plain map in the file")
        XCTAssertEqual((json["ui"] as? [String: Any])?["photoGridSize"] as? Double, 400)
        XCTAssertEqual(json["version"] as? Int, 1)
    }

    func testTheDefaultsAreTheOnesTheAppStorageBindingsHad() {
        let ui = UISettings(store: PreferencesStore(folder: nil))
        XCTAssertEqual(ui.photoGridSize, GridSize.standard)
        XCTAssertEqual(ui.tileSize, 200)
        XCTAssertEqual(ui.gallerySort, .date)
        XCTAssertEqual(ui.photoshootSort, .latest)
        XCTAssertTrue(ui.embeddedEngine)
        XCTAssertTrue(ui.superLoupe)
        XCTAssertTrue(ui.neuralBrush)
        XCTAssertFalse(ui.cropSuggestions, "off until turned on")
        XCTAssertFalse(EditPanelPreference.preferences(PreferencesStore(folder: nil)).shown)
        XCTAssertEqual(ExportCredits.records(in: PreferencesStore(folder: nil)), ExportCredits.seeded)
    }

    func testUnknownKeysAtEveryLevelSurviveAWrite() throws {
        try write(#"""
        {"version": 1, "migratedFromDefaults": true, "migratedSettingsFromDefaults": true, "zzFuture": {"a": 1},
         "ui": {"tileSize": 220, "zzLaterSetting": "kept"},
         "exportCredits": {"dinidh": {"artistName": "A", "copyrightTemplate": "c", "website": "w", "zzField": 3}},
         "exportDestinations": {"other": "/Volumes/X", "zzOdd": 5}}
        """#)
        let store = PreferencesStore(folder: folder)
        UISettings(store: store).gallerySort = .name
        var credits = ExportCredits.records(in: store)
        credits["dinidh"]?.artistName = "B"
        ExportCredits.save(credits, in: store)
        ExportDestinations.remember(folder, for: "dinidh", in: store)

        let json = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual((json["zzFuture"] as? [String: Int])?["a"], 1)
        let ui = try XCTUnwrap(json["ui"] as? [String: Any])
        XCTAssertEqual(ui["zzLaterSetting"] as? String, "kept")
        XCTAssertEqual(ui["tileSize"] as? Int, 220)
        XCTAssertEqual(ui["gallerySort"] as? String, "name")
        let record = try XCTUnwrap((json["exportCredits"] as? [String: [String: Any]])?["dinidh"])
        XCTAssertEqual(record["artistName"] as? String, "B")
        XCTAssertEqual(record["zzField"] as? Int, 3, "a newer field inside a record is kept")
        let destinations = try XCTUnwrap(json["exportDestinations"] as? [String: Any])
        XCTAssertEqual(destinations["zzOdd"] as? Int, 5)
        XCTAssertEqual(destinations["other"] as? String, "/Volumes/X")
    }

    func testTwoLightTablesChangingDifferentViewSettingsKeepBoth() {
        let installed = PreferencesStore(folder: folder)
        let debug = PreferencesStore(folder: folder)
        UISettings(store: installed).tileSize = 300
        UISettings(store: debug).gallerySort = .photos
        let read = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertEqual(read.tileSize, 300, "the other's change is not written over")
        XCTAssertEqual(read.gallerySort, .photos)
    }

    // MARK: The one-off import

    private func suite() -> (UserDefaults, String) {
        let name = "LightTableSetOnePrefs-\(UUID().uuidString)"
        suites.append(name)
        return (UserDefaults(suiteName: name)!, name)
    }

    func testTheOldDefaultsAreImportedOnceNeverOverTheFileAndLeftInPlace() throws {
        // An alpha whose file the first import already marked: the SET1 keys still come across, once.
        try write(#"{"version": 1, "migratedFromDefaults": true, "profileRecent": ["from.file"], "ui": {"tileSize": 222}}"#)
        let (defaults, name) = suite()
        let credits = ["dinidh": PersonaCredit(artistName: "Old", copyrightTemplate: "c", website: "w")]
        defaults.set(try JSONEncoder().encode(credits), forKey: ExportCredits.key)
        defaults.set(["dinidh": "/Volumes/Old"], forKey: ExportDestinations.key)
        defaults.set(#"["basic/tone"]"#, forKey: FavouritesStore.key)
        defaults.set(["lc.mono"], forKey: ProfileShortlists.favouritesKey)
        defaults.set(["from.defaults"], forKey: ProfileShortlists.recentKey)
        defaults.set(300.0, forKey: GridSize.key)
        defaults.set(180.0, forKey: UISettings.tileSizeKey)
        defaults.set("client", forKey: GallerySort.defaultsKey)
        defaults.set("name", forKey: PhotoshootSort.defaultsKey)
        defaults.set(false, forKey: EngineChoice.key)
        defaults.set(false, forKey: SuperLoupePreference.key)
        defaults.set(false, forKey: NeuralBrushSwitch.key)
        defaults.set(true, forKey: EditPanelPreference.key)
        defaults.set("not a switch", forKey: "showDemo")
        let source = try XCTUnwrap(defaults.persistentDomain(forName: name))

        let store = PreferencesStore(folder: folder, source: source)
        XCTAssertEqual(ExportCredits.records(in: store), credits)
        XCTAssertEqual(ExportDestinations.last(for: "dinidh", in: store), nil, "imported, but that folder is not on this Mac")
        XCTAssertEqual((store.object(forKey: ExportDestinations.key) as? [String: String])?["dinidh"], "/Volumes/Old")
        XCTAssertEqual(FavouritesStore.preferences(store).favourites.keys, ["basic/tone"], "the old JSON text becomes a list")
        XCTAssertEqual(store.strings(ProfileShortlists.favouritesKey), ["lc.mono"])
        XCTAssertEqual(store.strings(ProfileShortlists.recentKey), ["from.file"], "the file's own value wins")
        let ui = UISettings(store: store)
        XCTAssertEqual(ui.tileSize, 222, "the file's own setting wins")
        XCTAssertEqual(ui.photoGridSize, 300)
        XCTAssertEqual(ui.gallerySort, .client)
        XCTAssertEqual(ui.photoshootSort, .name)
        XCTAssertFalse(ui.embeddedEngine)
        XCTAssertFalse(ui.superLoupe)
        XCTAssertFalse(ui.neuralBrush)
        XCTAssertTrue(EditPanelPreference.preferences(store).shown)

        let written = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual(written[PreferencesStore.set1MigratedKey] as? Bool, true)
        XCTAssertEqual(written["profileRecent"] as? [String], ["from.file"], "never written over")
        XCTAssertEqual((written["ui"] as? [String: Any])?["tileSize"] as? Int, 222, "never written over")
        XCTAssertNil(written["showDemo"], "the first import is not run again")

        // Idempotent: a second launch imports nothing, whatever the old defaults say now.
        let before = try Data(contentsOf: file)
        defaults.set(["lc.other"], forKey: ProfileShortlists.favouritesKey)
        defaults.set(440.0, forKey: GridSize.key)
        _ = PreferencesStore(folder: folder, source: try XCTUnwrap(defaults.persistentDomain(forName: name)))
        XCTAssertEqual(try Data(contentsOf: file), before, "nothing written at the second launch")

        // The old keys are left where they were.
        XCTAssertNotNil(defaults.data(forKey: ExportCredits.key))
        XCTAssertEqual(defaults.string(forKey: FavouritesStore.key), #"["basic/tone"]"#)
        XCTAssertEqual(defaults.object(forKey: EngineChoice.key) as? Bool, false)
    }

    func testAnImportedValueOfTheWrongShapeIsNotTaken() throws {
        let source: [String: Any] = [ExportCredits.key: "not data", FavouritesStore.key: "not json", ProfileShortlists.favouritesKey: [1, 2],
                                     GridSize.key: "big", EngineChoice.key: 1.5, ExportDestinations.key: ["x": Data()]]
        let store = PreferencesStore(folder: folder, source: source)
        let written = try XCTUnwrap(JSONFile.read(file))
        for key in [ExportCredits.key, FavouritesStore.preferencesKey, ProfileShortlists.favouritesKey, ExportDestinations.key, UISettings.preferencesKey] {
            XCTAssertNil(written[key], key)
        }
        XCTAssertEqual(UISettings(store: store).photoGridSize, GridSize.standard)
    }

    // MARK: Values of another shape

    func testAValueOfAnotherShapeReadsAsAbsentAndStaysInTheFile() throws {
        try write(#"""
        {"version": 1, "migratedFromDefaults": true, "migratedSettingsFromDefaults": true,
         "ui": "garbage", "profileFavourites": 5, "exportDestinations": [1], "favouriteTools": {"v": 2}}
        """#)
        let before = try Data(contentsOf: file)
        let store = PreferencesStore(folder: folder)
        XCTAssertTrue(store.writable, "the file itself is fine")
        let ui = UISettings(store: store)
        XCTAssertEqual(ui.tileSize, 200)
        XCTAssertTrue(ui.superLoupe)
        XCTAssertEqual(ProfileShortlists(store: store).favourites, [])
        XCTAssertEqual(FavouritesStore.preferences(store).favourites.keys, [])
        XCTAssertNil(ExportDestinations.last(for: "dinidh", in: store))
        XCTAssertEqual(try Data(contentsOf: file), before, "reading changes nothing")

        ExportDestinations.remember(folder, for: "dinidh", in: store)
        XCTAssertEqual(try Data(contentsOf: file), before, "a destinations value of another shape is never written over")

        ui.tileSize = 250
        ProfileShortlists(store: store).toggleFavourite("lc.mono")
        let json = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual(json["ui.unreadable"] as? String, "garbage", "kept beside before the first write replaced it")
        XCTAssertEqual(json["profileFavourites.unreadable"] as? Int, 5)
        XCTAssertEqual((json["ui"] as? [String: Any])?["tileSize"] as? Int, 250)
        XCTAssertEqual(json["profileFavourites"] as? [String], ["lc.mono"])
    }

    func testAViewSettingOfAnotherShapeReadsAsItsDefaultAndStaysUntilChanged() throws {
        try write(#"{"version": 1, "migratedFromDefaults": true, "migratedSettingsFromDefaults": true, "ui": {"tileSize": "big", "LightTable.superLoupe": 0, "gallerySort": "nonsense"}}"#)
        let store = PreferencesStore(folder: folder)
        let ui = UISettings(store: store)
        XCTAssertEqual(ui.tileSize, 200)
        XCTAssertTrue(ui.superLoupe, "a number is not a yes/no")
        XCTAssertEqual(ui.gallerySort, .date)
        ui.photoshootSort = .name
        let written = try XCTUnwrap(JSONFile.read(file)?["ui"] as? [String: Any])
        XCTAssertEqual(written["tileSize"] as? String, "big", "left in the file")
        XCTAssertEqual(written["gallerySort"] as? String, "nonsense")
        XCTAssertEqual(written["photoshootSort"] as? String, "name")
    }

    // MARK: Unreadable file

    func testAnUnreadableFileIsCopiedOnceBesideItAndNeverWritten() throws {
        try write("not json {")
        let before = try Data(contentsOf: file)
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z"))
        let store = PreferencesStore(folder: folder, source: ["showDemo": false], appVersion: "9.9-9", today: day)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(UISettings(store: store).tileSize, 200, "the defaults")
        store.set(false, forKey: "showDemo")
        XCTAssertEqual(try Data(contentsOf: file), before, "byte for byte as it was")
        let copies = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(PreferencesStore.badPrefix) }
        XCTAssertEqual(copies, [PreferencesStore.badPrefix + "2026-11-30"])
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: copies[0])), before)

        _ = PreferencesStore(folder: folder, today: day.addingTimeInterval(86_400 * 3))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(PreferencesStore.badPrefix) }.count, 1,
                       "the same bytes are copied once")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(PreferencesStore.preUpdatePrefix) })
    }

    func testANewerOrMissingFileGetsNoBadCopy() throws {
        _ = PreferencesStore(folder: folder.appending(path: "empty", directoryHint: .isDirectory))
        try write(#"{"version": 2, "showDemo": false}"#)
        _ = PreferencesStore(folder: folder)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["empty", PreferencesStore.fileName])
    }

    // MARK: The pre-update copy

    func testANewVersionCopiesTheFileFirstAndKeepsTheLastFive() throws {
        try write(#"{"version": 1, "migratedFromDefaults": true, "migratedSettingsFromDefaults": true, "lastAppVersion": "0.1-1", "showDemo": false}"#)
        let before = try Data(contentsOf: file)
        // Six older copies, oldest first.
        for n in 0..<6 {
            let old = folder.appending(path: PreferencesStore.preUpdatePrefix + "0.0-\(n).bak")
            try Data("old \(n)".utf8).write(to: old)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(n - 100) * 3600)], ofItemAtPath: old.path)
        }
        let discarded = folder.appending(path: "test-trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: discarded, withIntermediateDirectories: true)
        let discard: (URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: discarded.appending(path: $0.lastPathComponent)) }

        _ = PreferencesStore(folder: folder, appVersion: "0.2-7", discard: discard)
        let copy = folder.appending(path: PreferencesStore.preUpdatePrefix + "0.2-7.bak")
        XCTAssertEqual(try Data(contentsOf: copy), before, "the file as it was before this version wrote to it")
        XCTAssertEqual(JSONFile.read(file)?[PreferencesStore.lastAppVersionKey] as? String, "0.2-7")
        let kept = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(PreferencesStore.preUpdatePrefix) }.sorted()
        XCTAssertEqual(kept, ["0.0-2", "0.0-3", "0.0-4", "0.0-5", "0.2-7"].map { PreferencesStore.preUpdatePrefix + $0 + ".bak" })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: discarded.path).sorted(),
                       ["0.0-0", "0.0-1"].map { PreferencesStore.preUpdatePrefix + $0 + ".bak" }, "moved away, never deleted")

        // The same version again: no copy, nothing written.
        let after = try Data(contentsOf: file)
        _ = PreferencesStore(folder: folder, appVersion: "0.2-7", discard: discard)
        XCTAssertEqual(try Data(contentsOf: file), after)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(PreferencesStore.preUpdatePrefix) }.count, 5)
    }

    func testAFreshMacMakesNoPreUpdateCopy() throws {
        _ = PreferencesStore(folder: folder, appVersion: "0.2-7", discard: { _ in XCTFail("nothing to discard") })
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(PreferencesStore.preUpdatePrefix) })
        XCTAssertEqual(JSONFile.read(file)?[PreferencesStore.lastAppVersionKey] as? String, "0.2-7")
    }

    func testTheAppVersionIsTheShortVersionAndTheBuild() {
        XCTAssertTrue(PreferencesStore.appVersion(Bundle(for: Self.self)).contains("-"))
    }
}
