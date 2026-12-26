//
//  CombinedPreferencesTests.swift
//  LightTableTests
//
//  Combined pass, phase A: the registrations and app-wide switches in
//  preferences.json, read the same by any build; the one-off import from the old UserDefaults; read-only said loudly.
//  Unique temporary folders and throwaway defaults suites only; nothing is deleted.
//

import XCTest

@MainActor
final class CombinedPreferencesTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableCombinedPrefs/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    /// Review fix: each test's own defaults suites, cleared at the end (its own artefact), so nothing stays in
    /// ~/Library/Preferences.
    private var suites: [String] = []

    override func tearDown() {
        SaveNotice.shared.reset()
        for name in suites { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    }

    private var file: URL { folder.appending(path: PreferencesStore.fileName) }

    private func suite() -> UserDefaults {
        let name = "LightTableCombinedPrefs-\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func bookmark() throws -> (URL, Data) {
        let shoot = folder.appending(path: "Shoot \(UUID().uuidString.prefix(4))", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        return (shoot, try shoot.bookmarkData())
    }

    func testWhatOneBuildSavesAnotherBuildReads() throws {
        let (shoot, data) = try bookmark()
        let release = PreferencesStore(folder: folder, mirror: suite())
        release.set(false, forKey: ArtemisSwitches.enabledKey)
        release.set(false, forKey: "showDemo")
        release.set("LightTable/Settings", forKey: SettingsPointer.defaultsKey)
        release.set([data], forKey: "photoshootBookmarks")
        release.set(["/Volumes/X/Gone"], forKey: "forgottenPhotoshoots")
        release.set(["/a": "id-a"], forKey: "registrationIDs")

        // A rebuild, or a Debug build with its own bundle id: another defaults suite, the same Application Support.
        let debug = PreferencesStore(folder: folder, mirror: suite())
        XCTAssertEqual(debug.bool(ArtemisSwitches.enabledKey), false)
        XCTAssertFalse(ArtemisSwitches(preferences: debug).enabled)
        XCTAssertEqual(debug.bool("showDemo"), false)
        XCTAssertEqual(SettingsPointer.store(debug).get(), "LightTable/Settings")
        XCTAssertEqual(debug.bookmarks("photoshootBookmarks"), [data])
        XCTAssertEqual(debug.strings("forgottenPhotoshoots"), ["/Volumes/X/Gone"])
        XCTAssertEqual(debug.dictionary("registrationIDs"), ["/a": "id-a"])

        // The file names each registered folder, so it can be read without resolving the bookmark.
        let entries = try XCTUnwrap(JSONFile.read(file)?["photoshootBookmarks"] as? [[String: Any]])
        XCTAssertEqual((entries.first?["path"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       shoot.resolvingSymlinksInPath().path)
        XCTAssertEqual(JSONFile.read(file)?["version"] as? Int, 1)
    }

    func testEachWriteIsMirroredToThisBuildsOwnDefaultsForAnOlderLightTable() {
        let defaults = suite()
        let store = PreferencesStore(folder: folder, mirror: defaults)
        store.set(false, forKey: "showDemo")
        store.set(["/x"], forKey: "forgottenPhotoshoots")
        XCTAssertEqual(defaults.object(forKey: "showDemo") as? Bool, false)
        XCTAssertEqual(defaults.stringArray(forKey: "forgottenPhotoshoots"), ["/x"])
    }

    func testTheInstalledAppsPreferencesAreImportedOnceAndNeverOverAValueAlreadyInTheFile() throws {
        let (_, data) = try bookmark()
        try Data(#"{"version": 1, "showDemo": true, "zzOther": "kept"}"#.utf8).write(to: file)
        let release: [String: Any] = ["showDemo": false, ArtemisSwitches.enabledKey: false, "photoshootBookmarks": [data],
                                      "gallerySort": "name", ArtemisSwitches.devPublishKey: "not a switch"]
        let store = PreferencesStore(folder: folder, source: release)
        XCTAssertEqual(store.bool("showDemo"), true, "the file's own value wins")
        XCTAssertEqual(store.bool(ArtemisSwitches.enabledKey), false)
        XCTAssertEqual(store.bookmarks("photoshootBookmarks"), [data])
        XCTAssertNil(store.object(forKey: ArtemisSwitches.devPublishKey), "a value of the wrong kind is not imported")
        let written = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual(written[PreferencesStore.migratedKey] as? Bool, true)
        XCTAssertEqual(written["zzOther"] as? String, "kept")
        XCTAssertEqual(written["showDemo"] as? Bool, true, "never written over")
        XCTAssertNil(written["gallerySort"], "only the kept keys are imported")
        XCTAssertFalse(fm.fileExists(atPath: JSONFile.backupURL(file, version: 1).path), "same version, no .bak")

        // Idempotent: a second launch imports nothing, whatever the old preferences say now.
        let before = try Data(contentsOf: file)
        let again = PreferencesStore(folder: folder, source: ["showDemo": false, "artemisDevPublish": false, "photoshootBookmarks": [Data]()])
        XCTAssertEqual(try Data(contentsOf: file), before, "nothing written at the second launch")
        XCTAssertNil(again.object(forKey: ArtemisSwitches.devPublishKey))
        XCTAssertEqual(again.bookmarks("photoshootBookmarks"), [data])
    }

    /// Review fix: a Debug build's registrations, switches and settings location are a test's; they are taken only on a
    /// Mac with no installed app's preferences at all.
    func testADebugBuildsPreferencesAreNeverImportedBesideTheInstalledApps() throws {
        let (_, debugShoot) = try bookmark()
        let release: [String: Any] = ["showDemo": false, "NSWindow Frame main": "0 0 10 10"]
        let debug: [String: Any] = [ArtemisSwitches.enabledKey: false, SettingsPointer.defaultsKey: "From/Debug", "photoshootBookmarks": [debugShoot]]
        let chosen = try XCTUnwrap(PreferencesStore.migrationSource(release: release, debug: debug))
        XCTAssertEqual(chosen["showDemo"] as? Bool, false, "the installed app's")
        let store = PreferencesStore(folder: folder, source: chosen)
        XCTAssertNil(store.object(forKey: SettingsPointer.defaultsKey), "no settings location from Debug")
        XCTAssertNil(store.object(forKey: "photoshootBookmarks"), "no registrations from Debug")
        XCTAssertNil(store.object(forKey: ArtemisSwitches.enabledKey), "no switches from Debug")

        XCTAssertEqual(PreferencesStore.migrationSource(release: nil, debug: debug)?[SettingsPointer.defaultsKey] as? String, "From/Debug",
                       "only with no installed app's preferences at all")
        XCTAssertEqual(PreferencesStore.migrationSource(release: [:], debug: debug)?[SettingsPointer.defaultsKey] as? String, "From/Debug")
        XCTAssertNil(PreferencesStore.migrationSource(release: nil, debug: nil))
    }

    /// Review fix: two LightTables at once (the installed app and a Debug build) on one preferences.json: neither
    /// overwrites a key the other changed, and a list keeps what the other added.
    /// FIX-PREFS1: the Export sheet's last subfolder (a string) and file name parts (a dictionary) read back after a
    /// relaunch; they used to fall through to the switch check, read as unreadable and were never saved again.
    func testTheExportSheetsSubfolderAndFileNameReadBackAfterARelaunch() {
        let store = PreferencesStore(folder: folder)
        store.set("{date}/{shoot}", forKey: ExportSubfolder.key)
        store.set(["prefix": "IL-", "suffix": ""], forKey: ExportFileName.key)

        let read = PreferencesStore(folder: folder)
        XCTAssertFalse(read.holdsUnreadable(ExportSubfolder.key))
        XCTAssertFalse(read.holdsUnreadable(ExportFileName.key))
        XCTAssertEqual(read.object(forKey: ExportSubfolder.key) as? String, "{date}/{shoot}")
        XCTAssertNotNil(read.object(forKey: ExportFileName.key) as? [String: Any])
    }

    /// An existing settings file's assistant switches are kept as they are, though nothing in this version reads them as on.
    func testEveryArtemisSwitchIsKeptAndReadsBack() {
        let switches = [ArtemisSwitches.enabledKey, ArtemisSwitches.devPublishKey, ArtemisSwitches.ingestKey,
                        ArtemisSwitches.editExportKey, ArtemisSwitches.localWorkbenchKey]
        XCTAssertEqual(Set(switches), Set(SetupRules.assistantKeys), "a new switch is listed here and in Setup")
        let all = switches
        for value in [true, false] {
            let store = PreferencesStore(folder: folder)
            for key in all {
                XCTAssertTrue(PreferencesStore.keys.contains(key), key)
                store.set(value, forKey: key)
                XCTAssertEqual(store.bool(key), value, key)
            }
            let read = PreferencesStore(folder: folder)
            for key in all {
                XCTAssertEqual(read.bool(key), value, key)
                XCTAssertFalse(read.holdsUnreadable(key), key)
            }
            // Settings › Editor Features' switches, kept in the `ui` map.
            for (_, key) in EditorFeaturesTab.sections {
                store.setUI(value, forKey: key)
                XCTAssertEqual(UISettings.bool(key, in: PreferencesStore(folder: folder)), value, key)
            }
            XCTAssertFalse(ArtemisSwitches(preferences: read).localWorkbench, "kept in the file, never on")
            XCTAssertFalse(ArtemisSwitches(preferences: read).editExport, "kept in the file, never on")
        }
    }

    func testTwoStoresOnOneFileNeverOverwriteEachOther() throws {
        let (_, a) = try bookmark()
        let (_, b) = try bookmark()
        let installed = PreferencesStore(folder: folder)
        let debug = PreferencesStore(folder: folder)
        installed.set(false, forKey: "showDemo")
        debug.set(false, forKey: ArtemisSwitches.devPublishKey)
        installed.set([a], forKey: "photoshootBookmarks")
        debug.set([b], forKey: "photoshootBookmarks")
        installed.set(["/x": "1"], forKey: "registrationIDs")
        debug.set(["/y": "2"], forKey: "registrationIDs")

        let read = PreferencesStore(folder: folder)
        XCTAssertEqual(read.bool("showDemo"), false, "the installed app's change survives the Debug build's write")
        XCTAssertEqual(read.bool(ArtemisSwitches.devPublishKey), false)
        XCTAssertEqual(Set(read.bookmarks("photoshootBookmarks") ?? []), [a, b], "both registrations kept")
        XCTAssertEqual(read.dictionary("registrationIDs"), ["/x": "1", "/y": "2"])

        // The installed app saves its own list again (it never saw b): b is kept; one it removes itself goes.
        installed.set([Data](), forKey: "photoshootBookmarks")
        XCTAssertEqual(PreferencesStore(folder: folder).bookmarks("photoshootBookmarks"), [b])

        // On coming to the front, the other's changes are read in.
        XCTAssertTrue(installed.reload())
        XCTAssertEqual(installed.bool(ArtemisSwitches.devPublishKey), false)
    }

    /// Review fix: the rollback copy in the build's own defaults is never written while the file can't be saved (the
    /// store may hold less than the file).
    func testTheRollbackCopyIsLeftAloneWhileTheFileCantBeSaved() throws {
        let defaults = suite()
        defaults.set(["/kept"], forKey: "forgottenPhotoshoots")
        try Data(#"{"version": 2, "migratedFromDefaults": true}"#.utf8).write(to: file)
        let store = PreferencesStore(folder: folder, mirror: defaults)
        store.set(["/new"], forKey: "forgottenPhotoshoots")
        XCTAssertEqual(defaults.stringArray(forKey: "forgottenPhotoshoots"), ["/kept"])
    }

    /// Review fix: a harness run or a unit test never opens the real preferences.json.
    func testTheSharedStoreIsInMemoryInTestsAndHarnessRuns() {
        XCTAssertTrue(ArtemisBridge.isHarnessLaunch)
        XCTAssertNil(PreferencesStore.shared.url)
        XCTAssertTrue(ArtemisBridge.isHarness(["LightTable", "--check-navigation"]))
        XCTAssertTrue(ArtemisBridge.isHarness(["LightTable", "--snapshot"]))
        let app = try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/App/LightTableApp.swift"), encoding: .utf8)
        XCTAssertEqual(app?.components(separatedBy: "Library(persist: !ArtemisBridge.isHarnessLaunch)").count, 3, "Debug and Release")
    }

    func testAFreshMacWithNoOldPreferencesWritesOnlyTheMarker() throws {
        _ = PreferencesStore(folder: folder, source: nil)
        let written = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual(Set(written.keys), ["version", PreferencesStore.migratedKey, PreferencesStore.set1MigratedKey])
    }

    func testUnknownKeysInsideABookmarkEntryAndAnEntryThisVersionCantReadSurvive() throws {
        let (_, data) = try bookmark()
        let json: [String: Any] = ["version": 1, PreferencesStore.migratedKey: true,
                                   "photoshootBookmarks": [["bookmark": data.base64EncodedString(), "zzNote": "a newer field"],
                                                           ["path": "/Volumes/Other", "zzKind": "another tool's entry"]]]
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let store = PreferencesStore(folder: folder)
        XCTAssertEqual(store.bookmarks("photoshootBookmarks"), [data])
        store.set([data], forKey: "photoshootBookmarks")
        let entries = try XCTUnwrap(JSONFile.read(file)?["photoshootBookmarks"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0]["zzNote"] as? String, "a newer field")
        XCTAssertEqual(entries[1]["zzKind"] as? String, "another tool's entry")
    }

    func testANewerFileIsOnlyReadAndTheWindowAndArtemisSaySo() async throws {
        let newer = #"{"version": 2, "migratedFromDefaults": true, "showDemo": false}"#
        try Data(newer.utf8).write(to: file)
        let store = PreferencesStore(folder: folder, source: ["artemisEnabled": false])
        XCTAssertFalse(store.writable)
        XCTAssertEqual(store.bool("showDemo"), false, "read as well as it can be")
        store.set(true, forKey: "showDemo")
        XCTAssertEqual(store.bool("showDemo"), true, "kept in memory until quit")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), newer, "byte for byte as it was")
        XCTAssertEqual(SaveNotice.shared.refusedFiles, [PreferencesStore.fileName])

        let library = Library(persist: true, personas: PersonaRegistry(folder: folder, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: folder), preferences: store)
        XCTAssertEqual(library.readOnlyStores, [PreferencesStore.fileName])
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()))
        guard case let .ok(summary) = try await tools.makeRegistry().tools["get_settings_summary"]!.run([:]) else { return XCTFail() }
        XCTAssertEqual(summary.objectValue?["read_only_stores"], .array([.string(PreferencesStore.fileName)]))
    }

    func testAnUnreadablePlacesJsonIsSaidFromLaunchNotOnlyAtTheFirstSave() throws {
        try Data("not json".utf8).write(to: folder.appending(path: "places.json"))
        let library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: folder, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: folder))
        XCTAssertEqual(library.readOnlyStores, ["places.json"])
        XCTAssertNil(SaveNotice.shared.message, "no alert at launch; the banner says it")
    }

    func testALibraryReadsItsSwitchesAndRegistrationsFromTheStoreAndSavesThemThere() async throws {
        let store = PreferencesStore(folder: folder)
        store.set(false, forKey: "showDemo")
        store.set(["/Volumes/X/Forgotten"], forKey: "forgottenPhotoshoots")
        let library = Library(persist: true, personas: PersonaRegistry(folder: folder, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: folder), preferences: store)
        XCTAssertFalse(library.showDemo)
        XCTAssertTrue(library.isForgotten(URL(fileURLWithPath: "/Volumes/X/Forgotten")))
        library.showDemo = true
        XCTAssertEqual(PreferencesStore(folder: folder).bool("showDemo"), true, "saved where the next build reads it")
        XCTAssertTrue(library.readOnlyStores.isEmpty)
    }

    func testOnlyAReadOfTheInstalledAppsPreferencesIsMade() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Model/PreferencesStore.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("persistentDomain(forName:"))
        XCTAssertFalse(source.contains("setPersistentDomain"), "the old preferences are read, never changed")
        XCTAssertFalse(source.contains("removePersistentDomain"))
    }
}
