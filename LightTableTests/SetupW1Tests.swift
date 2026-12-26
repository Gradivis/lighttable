//
//  SetupW1Tests.swift
//  LightTableTests
//
//  W1: Setup's steps, its folder checks on fake drives, the first-run decision, the
//  `setup` key in preferences.json and Finish's writes into the existing stores. Every store and folder is under this
//  run's own temporary folder; nothing reads or writes the user's settings, and nothing is deleted.
//

import XCTest

@MainActor
final class SetupW1Tests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var home: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "lt-setup-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = root.appending(path: "home", directoryHint: .isDirectory)
        try fm.createDirectory(at: home.appending(path: "Pictures"), withIntermediateDirectories: true)
    }

    // MARK: Fakes

    /// Real temporary folders for what exists, with the drives, space and write access made up.
    private func disk(free: Int64 = 500_000_000_000, readOnly: Set<String> = [], photoFolders: Int = 0,
                      network: Set<String> = [], volumes: [String: VolumeFacts] = [:]) -> SetupDisk {
        let volumesRoot = root.appending(path: "Volumes", directoryHint: .isDirectory)
        let probe = VolumeProbe(volumesRoot: volumesRoot, bootRoot: root, facts: { url in
            if let facts = volumes[url.lastPathComponent], url.path.hasPrefix(volumesRoot.path) { return facts }
            // Anything else that is there is a plain folder on the startup disk; nothing there is a missing drive.
            return FileManager.default.fileExists(atPath: url.path) ? VolumeFacts(mountPoint: self.root.path, uuid: "BOOT", isLocal: true) : nil
        })
        return SetupDisk(home: home,
                         exists: { FileManager.default.fileExists(atPath: $0.path) },
                         writable: { url in !readOnly.contains { url.path.hasPrefix($0) } },
                         freeBytes: { _ in free },
                         photoFolders: { _ in photoFolders },
                         isNetwork: { url in network.contains { url.path.hasPrefix($0) } },
                         isUbiquitous: { _ in false },
                         volumes: probe)
    }

    private func volume(_ name: String, uuid: String) throws -> (URL, VolumeFacts) {
        let url = root.appending(path: "Volumes/\(name)", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return (url, VolumeFacts(mountPoint: url.path, uuid: uuid, isLocal: true))
    }

    private func stores() -> (PersonaRegistry, StoragePlaces, PreferencesStore) {
        let settings = root.appending(path: "AppSupport/LightTable", directoryHint: .isDirectory)
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        return (registry, StoragePlaces(folder: settings), PreferencesStore(folder: settings))
    }

    private func everything(under url: URL) -> [String] {
        (fm.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).sorted()
    }

    // MARK: Steps

    func testTheStepsGoInOrderAndSayWhereYouAre() {
        XCTAssertEqual(SetupStep.allCases, [.welcome, .you, .finals, .workbench, .clients, .done])
        XCTAssertEqual(SetupStep.welcome.next, .you)
        XCTAssertEqual(SetupStep.workbench.next, .clients)
        XCTAssertNil(SetupStep.done.next)
        XCTAssertNil(SetupStep.welcome.previous)
        XCTAssertEqual(SetupStep.done.previous, .clients)
        XCTAssertEqual(SetupStep.finals.number, "Step 3 of 6")
        XCTAssertEqual(SetupStep.allCases.filter(\.skippable), [.clients], "only the Clients folder can be skipped in W1")
    }

    func testTheSuggestedFoldersAreThePersonasOwnFinalsAndPicturesRawWorkbench() {
        var draft = SetupDraft()
        draft.personaName = "  Harbour Light: Studio "
        XCTAssertEqual(draft.finalsFolder(home: home).path, home.appending(path: "Pictures/LightTable/Harbour Light Studio").path)
        XCTAssertEqual(draft.workbenchFolder(home: home).path, RawWorkbench.defaultLocation(home: home).path)
        draft.finals = URL(fileURLWithPath: "/Volumes/Archive/Finals")
        draft.workbench = URL(fileURLWithPath: "/Volumes/Fast SSD/RAW Workbench")
        XCTAssertEqual(draft.finalsFolder(home: home).path, "/Volumes/Archive/Finals", "a chosen folder wins")
        XCTAssertEqual(draft.workbenchFolder(home: home).path, "/Volumes/Fast SSD/RAW Workbench")
    }

    func testANameIsNeededAndNothingElseIsChosenForTheUser() {
        let draft = SetupDraft()
        XCTAssertEqual(draft.personaName, "", "no persona name is built in")
        XCTAssertNil(draft.finals)
        XCTAssertNil(draft.workbench)
        XCTAssertNil(draft.clients)
        XCTAssertTrue(draft.keepExamplePhotoshoots)
        for name in ["", "   ", "//", " : "] {
            var d = draft
            d.personaName = name
            XCTAssertEqual(d.nameProblem, SetupWords.nameNeeded, "'\(name)'")
        }
        var named = draft
        named.personaName = "Harbour Light"
        XCTAssertNil(named.nameProblem)
    }

    func testContinueWaitsForTheNameAndForEachFolderCheck() {
        var draft = SetupDraft()
        XCTAssertTrue(SetupChecks.canContinue(.welcome, draft: draft, check: nil))
        XCTAssertFalse(SetupChecks.canContinue(.you, draft: draft, check: nil))
        draft.personaName = "Harbour Light"
        XCTAssertTrue(SetupChecks.canContinue(.you, draft: draft, check: nil))
        XCTAssertFalse(SetupChecks.canContinue(.finals, draft: draft, check: nil), "still checking")
        XCTAssertFalse(SetupChecks.canContinue(.workbench, draft: draft, check: SetupFolderCheck(problem: .notWritable)))
        XCTAssertTrue(SetupChecks.canContinue(.workbench, draft: draft, check: SetupFolderCheck(notes: [.lowSpace(free: 1)])), "a note never stops it")
        XCTAssertTrue(SetupChecks.canContinue(.clients, draft: draft, check: nil), "no Clients folder is fine")
        draft.clients = home
        XCTAssertFalse(SetupChecks.canContinue(.clients, draft: draft, check: SetupFolderCheck(problem: .offline("Shared"))))
    }

    // MARK: Folder checks

    func testTheSuggestedFinalsFolderIsMadeOnlyOnFinishAndChecksTheFolderAbove() {
        let check = SetupChecks.finals(home.appending(path: "Pictures/LightTable/Harbour"), disk: disk())
        XCTAssertNil(check.problem)
        XCTAssertEqual(check.notes, [.willBeMade])
        let readOnly = SetupChecks.finals(home.appending(path: "Pictures/LightTable/Harbour"), disk: disk(readOnly: [home.appending(path: "Pictures").path]))
        XCTAssertEqual(readOnly.problem, .notWritable, "the nearest folder that is there decides")
    }

    func testAFinalsFolderWithPhotoFoldersSaysSo() {
        let check = SetupChecks.finals(home.appending(path: "Pictures"), disk: disk(photoFolders: 14))
        XCTAssertEqual(check.notes, [.hasPhotoFolders(14)])
        XCTAssertTrue(check.isFine, "existing photos never stop Continue")
    }

    func testAFinalsFolderInICloudDriveIsANoteNotAProblem() throws {
        let cloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        let check = SetupChecks.finals(cloud, disk: disk())
        XCTAssertNil(check.problem)
        XCTAssertEqual(check.notes, [.inICloud])
    }

    func testAFolderOnADriveThatIsNotConnectedStopsEveryStepByName() {
        let gone = root.appending(path: "Volumes/Fast SSD/RAW Workbench")
        XCTAssertEqual(SetupChecks.workbench(gone, vault: nil, disk: disk()).problem, .offline("Fast SSD"))
        XCTAssertEqual(SetupChecks.finals(root.appending(path: "Volumes/Archive/Finals"), disk: disk()).problem, .offline("Archive"))
        XCTAssertEqual(SetupChecks.clients(root.appending(path: "Volumes/Shared/Clients"), disk: disk()).problem, .offline("Shared"))
    }

    func testAPlainFolderStandingInForADriveIsRefused() throws {
        try fm.createDirectory(at: root.appending(path: "Volumes/Fast SSD"), withIntermediateDirectories: true)
        let check = SetupChecks.workbench(root.appending(path: "Volumes/Fast SSD/RAW Workbench"), vault: nil, disk: disk())
        guard case .refused = check.problem else { return XCTFail("\(check)") }
    }

    func testTheRawWorkbenchRefusesICloudAndNetworkDrivesInSettingsOwnWords() {
        let cloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/RAW")
        XCTAssertEqual(SetupChecks.workbench(cloud, vault: nil, disk: disk()).problem, .refused(RawWorkbench.iCloudRefusal))
        let nas = root.appending(path: "Volumes/nas/RAW")
        XCTAssertEqual(SetupChecks.workbench(nas, vault: nil, disk: disk(network: [nas.path])).problem, .refused(RawWorkbench.networkRefusal))
    }

    func testAConnectedExternalDriveIsFineAndItsSpaceIsRead() throws {
        let (ssd, facts) = try volume("Fast SSD", uuid: "SSD-1")
        let check = SetupChecks.workbench(ssd.appending(path: "RAW Workbench"), vault: nil,
                                          disk: disk(free: 1_600_000_000_000, volumes: ["Fast SSD": facts]))
        XCTAssertNil(check.problem)
        XCTAssertEqual(check.notes, [.willBeMade])
        XCTAssertEqual(check.free, 1_600_000_000_000)
    }

    func testLowSpaceOnTheRawWorkbenchIsANoteUnderTwoTypicalPhotoshoots() {
        let folder = home.appending(path: "Pictures")
        XCTAssertEqual(SetupChecks.workbench(folder, vault: nil, disk: disk(free: 18_000_000_000)).notes, [.lowSpace(free: 18_000_000_000)])
        XCTAssertEqual(SetupChecks.workbench(folder, vault: nil, disk: disk(free: SetupChecks.lowSpace)).notes, [])
    }

    func testTheRawWorkbenchOnTheVaultsDriveIsANote() throws {
        let (ssd, facts) = try volume("Fast SSD", uuid: "SSD-1")
        let (archive, archiveFacts) = try volume("Archive", uuid: "ARC-1")
        let drives = disk(volumes: ["Fast SSD": facts, "Archive": archiveFacts])
        let workbench = ssd.appending(path: "RAW Workbench")
        XCTAssertEqual(SetupChecks.workbench(workbench, vault: ssd.appending(path: "Vault").path, disk: drives).notes, [.willBeMade, .sameDriveAsVault])
        XCTAssertEqual(SetupChecks.workbench(workbench, vault: archive.path, disk: drives).notes, [.willBeMade])
        XCTAssertFalse(SetupChecks.sameDrive(workbench.path, root.appending(path: "Volumes/Gone").path, disk: drives), "an unknown drive is never the same")
        let onThisMac = home.appending(path: "Pictures/RAW Workbench")
        XCTAssertEqual(SetupChecks.workbench(onThisMac, vault: root.appending(path: "Volumes/Gone/Vault").path, disk: drives).notes, [.willBeMade],
                       "a Vault on a drive not connected is not the startup disk")
    }

    func testPhotoFoldersCountsOnlyFoldersWithPhotosOneOrTwoLevelsDown() throws {
        let finals = root.appending(path: "Finals", directoryHint: .isDirectory)
        for (path, data) in [("Wedding/a.jpg", Data([0xFF, 0xD8, 0xFF])), ("Rooftops/Finals/b.jpg", Data([0xFF, 0xD8, 0xFF])),
                             ("Notes/readme.txt", Data("x".utf8)), ("Deep/One/Two/c.jpg", Data([0xFF, 0xD8, 0xFF])), ("loose.jpg", Data([0xFF, 0xD8, 0xFF]))] {
            let url = finals.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try fm.createDirectory(at: finals.appending(path: "Empty"), withIntermediateDirectories: true)
        let before = everything(under: finals)
        XCTAssertEqual(SetupChecks.photoFolders(in: finals), 2, "Wedding and Rooftops; not Notes, Empty, or Deep's third level")
        XCTAssertEqual(everything(under: finals), before, "read only")
    }

    func testChecksMakeNothing() {
        let before = everything(under: root)
        _ = SetupChecks.finals(home.appending(path: "Pictures/LightTable/Harbour"), disk: .live)
        _ = SetupChecks.workbench(home.appending(path: "Pictures/RAW Workbench"), vault: nil, disk: .live)
        var draft = SetupDraft()
        draft.personaName = "Harbour"
        _ = SetupApply.recheck(draft, vault: nil, disk: disk())
        XCTAssertEqual(everything(under: root), before)
    }

    // MARK: First run

    private func persona(_ id: String, example: Bool) -> Persona {
        var p = Persona(id: id, name: id)
        p.isExample = example
        return p
    }

    func testTheFirstRunDecision() {
        let examples = [persona("studio", example: true), persona("portfolio", example: true)]
        var record = SetupRecord()
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: false, personas: [], registrations: 0), .wait)
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: examples, registrations: 0), .offer)
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: [], registrations: 0), .offer)
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: examples + [persona("mine", example: false)], registrations: 0),
                       .markFinished, "someone with a persona of their own already uses LightTable")
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: examples, registrations: 3), .markFinished,
                       "or with a photoshoot or gallery listed")
        record.laterAt = .now
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: examples, registrations: 0), .homeLine)
        record.hidden = true
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: examples, registrations: 0), .nothing)
        record.finishedAt = .now
        XCTAssertEqual(SetupRules.atLaunch(record, settingsReady: true, personas: [], registrations: 0), .nothing, "finished is final")
    }

    func testSomeoneWhoSetUpPlacesOrAnExamplePersonaCountsAsExisting() {
        let examples = [persona("studio", example: true), persona("portfolio", example: true)]
        XCTAssertEqual(SetupRules.atLaunch(SetupRecord(), settingsReady: true, personas: examples, registrations: 0, placesInUse: true), .markFinished)
        var used = persona("studio", example: true)
        used.finalsFolder = FolderRef(home)
        XCTAssertEqual(SetupRules.atLaunch(SetupRecord(), settingsReady: true, personas: [used], registrations: 0), .markFinished)
        var served = persona("studio", example: true)
        served.server.host = "example.org"
        XCTAssertEqual(SetupRules.atLaunch(SetupRecord(), settingsReady: true, personas: [served], registrations: 0), .markFinished)
        let (_, places, _) = stores()
        XCTAssertFalse(SetupRules.placesInUse(places))
        places.setRawWorkbench(home.appending(path: "Pictures"))
        XCTAssertTrue(SetupRules.placesInUse(places))
    }

    func testTheExamplesSwitchStartsFromWhatIsSetNow() {
        let (_, places, _) = stores()
        XCTAssertFalse(SetupDraft.prefilled(places: places, showDemo: false).keepExamplePhotoshoots)
        XCTAssertTrue(SetupDraft.prefilled(places: places, showDemo: true).keepExamplePhotoshoots)
    }

    func testFinishItselfRefusesADriveThatWentAwayBeforeMakingAnything() {
        let (registry, places, prefs) = stores()
        var draft = harbourDraft()
        draft.workbench = root.appending(path: "Volumes/Fast SSD/RAW Workbench")
        var made = 0
        let result = SetupApply.apply(draft, personas: registry, places: places, preferences: prefs, disk: disk(), makeFolder: { _ in made += 1 })
        XCTAssertEqual(result, .failure(SetupFailure(message: SetupWords.problem(.offline("Fast SSD"), folder: RawWorkbench.name))))
        XCTAssertEqual(made, 0, "not even the Finals folder")
        XCTAssertNil(places.rawWorkbench)
    }

    func testAnExistingUserIsMarkedFinishedAndNeverShownIt() async throws {
        let (registry, places, prefs) = stores()
        registry.add(name: "Harbour Light")
        let library = Library(persist: false, showDemo: true, personas: registry, places: places, preferences: prefs)
        let centre = SetupCentre(preferences: prefs)
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        await centre.atLaunch(library: library, now: { at })
        XCTAssertFalse(centre.showing)
        XCTAssertEqual(SetupRecord(preferences: PreferencesStore(folder: prefs.url!.deletingLastPathComponent())).finishedAt, at)
        XCTAssertNil(prefs.object(forKey: ArtemisSwitches.enabledKey), "an existing user's assistant setting is left as it was")
    }

    func testANewUserGetsSetupAndTheAssistantIsSwitchedOffExplicitly() async throws {
        let (registry, places, prefs) = stores()
        let library = Library(persist: false, showDemo: true, personas: registry, places: places, preferences: prefs)
        let centre = SetupCentre(preferences: prefs)
        await centre.atLaunch(library: library)
        XCTAssertTrue(centre.showing)
        XCTAssertEqual(centre.step, .welcome)
        let switches = ArtemisSwitches(preferences: prefs)
        XCTAssertFalse(switches.enabled)
        XCTAssertFalse(switches.devPublish)
        XCTAssertFalse(switches.ingest)
        XCTAssertEqual(everything(under: home), ["Pictures"], "nothing is made before Finish")
    }

    func testTheAssistantIsOnlyEverWrittenWhereNothingIsSet() {
        let prefs = PreferencesStore(folder: nil)
        prefs.set(true, forKey: ArtemisSwitches.enabledKey)
        SetupRules.assistantOffForNewUser(prefs)
        XCTAssertEqual(prefs.bool(ArtemisSwitches.enabledKey), true)
        XCTAssertEqual(prefs.bool(ArtemisSwitches.devPublishKey), false)
        XCTAssertEqual(prefs.bool(ArtemisSwitches.ingestKey), false)
        XCTAssertTrue(ArtemisSwitches(values: .init()).enabled, "the code's own default is unchanged for everyone else")
    }

    func testSetUpLaterShowsTheHomeLineUntilHiddenAndKeepsWhereYouWere() async {
        let (registry, places, prefs) = stores()
        let library = Library(persist: false, showDemo: true, personas: registry, places: places, preferences: prefs)
        let centre = SetupCentre(preferences: prefs)
        await centre.atLaunch(library: library)
        centre.step = .finals
        centre.draft.personaName = "Harbour"
        centre.later()
        XCTAssertFalse(centre.showing)
        XCTAssertTrue(centre.record.showsHomeLine)
        XCTAssertEqual(centre.decision(library: library), .homeLine)
        centre.open(library: library)
        XCTAssertEqual(centre.step, .finals, "Continue Setup comes back to the same step")
        XCTAssertEqual(centre.draft.personaName, "Harbour")
        centre.hideHomeLine()
        XCTAssertFalse(SetupCentre(preferences: prefs).record.showsHomeLine)
    }

    // MARK: The setup key

    func testTheRecordRoundTripsAndKeepsANewerLightTablesFields() {
        var record = SetupRecord()
        record.finishedAt = Date(timeIntervalSince1970: 1_800_000_000)
        record.examplePersonasHidden = true
        let raw = record.raw(over: ["step": "backup", "future": [1, 2]])
        XCTAssertEqual(raw["version"] as? Int, 1)
        XCTAssertEqual(raw["finishedAt"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(raw["future"] as? [Int], [1, 2])
        XCTAssertEqual(SetupRecord(raw: raw), record)
        XCTAssertEqual(SetupRecord(raw: ["finishedAt": 12, "hidden": "yes"]), SetupRecord(), "a field of another shape reads as unset")
    }

    func testTheSetupKeyIsKeptInPreferencesJSONOnly() throws {
        let folder = root.appending(path: "prefs", directoryHint: .isDirectory)
        let mirror = try XCTUnwrap(UserDefaults(suiteName: "lt-setup-test-\(UUID().uuidString)"))
        let prefs = PreferencesStore(folder: folder, mirror: mirror)
        var record = SetupRecord()
        record.laterAt = Date(timeIntervalSince1970: 1_800_000_000)
        record.save(to: prefs)
        XCTAssertNil(mirror.object(forKey: SetupRecord.preferencesKey), "no older LightTable reads it")
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: PreferencesStore.fileName))) as? [String: Any])
        XCTAssertEqual((file["setup"] as? [String: Any])?["laterAt"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(SetupRecord(preferences: PreferencesStore(folder: folder)), record)
    }

    // MARK: Finish

    private func harbourDraft() -> SetupDraft {
        var draft = SetupDraft()
        draft.personaName = "Harbour Light"
        draft.accentHex = SetupWords.accents[2]
        return draft
    }

    func testFinishWritesThroughTheExistingStoresAndMakesOnlyTheTwoFolders() throws {
        let (registry, places, prefs) = stores()
        let clients = home.appending(path: "Clients", directoryHint: .isDirectory)
        try fm.createDirectory(at: clients, withIntermediateDirectories: true)
        var draft = harbourDraft()
        draft.clients = clients
        let before = registry.personas
        var made: [String] = []
        let result = SetupApply.apply(draft, personas: registry, places: places, preferences: prefs, disk: disk(), makeFolder: { url in
            made.append(url.path)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }, now: Date(timeIntervalSince1970: 1_800_000_000))
        let id = try result.get()
        let finals = home.appending(path: "Pictures/LightTable/Harbour Light")
        let workbench = home.appending(path: "Pictures/RAW Workbench")
        XCTAssertEqual(made, [finals.path, workbench.path], "the Clients folder was there already")
        let persona = try XCTUnwrap(registry.persona(id))
        XCTAssertFalse(persona.isExample)
        XCTAssertEqual(persona.name, "Harbour Light")
        XCTAssertEqual(persona.accentHex, SetupWords.accents[2])
        XCTAssertEqual(persona.finalsFolder?.path, finals.path)
        XCTAssertNotNil(persona.finalsFolder?.bookmark, "bookmarked as Settings does, so a rename is followed")
        XCTAssertEqual(persona.clientsFolder?.path, clients.path)
        XCTAssertNil(persona.photoDumpFolder, "the persona's RAW Workbench folder follows the location")
        XCTAssertEqual(registry.personas.filter(\.isExample).map(\.id), before.filter(\.isExample).map(\.id), "the examples stay in personas.json")
        XCTAssertEqual(places.rawWorkbench?.path, workbench.path)

        let reread = PersonaRegistry(folder: registry.folder, keys: KeyStore.memory().store)
        XCTAssertEqual(reread.persona(id)?.finalsFolder?.path, finals.path, "saved in personas.json")
        XCTAssertEqual(StoragePlaces(folder: registry.folder).rawWorkbench?.path, workbench.path, "saved in places.json")
        let record = SetupRecord(preferences: PreferencesStore(folder: registry.folder))
        XCTAssertEqual(record.finishedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(record.examplePersonasHidden)
    }

    func testAfterFinishTheExamplePersonasLeaveTheListsAndTheExamplePhotoshootsStay() throws {
        let (registry, places, prefs) = stores()
        let library = Library(persist: false, showDemo: true, personas: registry, places: places, preferences: prefs)
        XCTAssertEqual(library.visiblePersonas.filter(\.isExample).count, 2)
        let id = try SetupApply.apply(harbourDraft(), personas: registry, places: places, preferences: prefs, disk: disk(),
                                      makeFolder: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }).get()
        XCTAssertEqual(library.visiblePersonas.map(\.id), [id])
        XCTAssertTrue(library.showDemo, "the example photoshoots are still shown")
    }

    func testFinishWithASuggestedFolderAlreadyThereMakesNothing() throws {
        let (registry, places, prefs) = stores()
        for path in ["Pictures/LightTable/Harbour Light", "Pictures/RAW Workbench"] {
            try fm.createDirectory(at: home.appending(path: path), withIntermediateDirectories: true)
        }
        var made = 0
        _ = try SetupApply.apply(harbourDraft(), personas: registry, places: places, preferences: prefs, disk: disk(),
                                 makeFolder: { _ in made += 1 }).get()
        XCTAssertEqual(made, 0)
    }

    func testFinishRefusesBeforeWritingWhileTheSettingsCannotBeSaved() throws {
        let settings = root.appending(path: "AppSupport/LightTable", directoryHint: .isDirectory)
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: settings.appending(path: "places.json"))
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        let places = StoragePlaces(folder: settings)
        XCTAssertFalse(places.writable)
        let prefs = PreferencesStore(folder: settings)
        let before = registry.personas
        var made = 0
        let result = SetupApply.apply(harbourDraft(), personas: registry, places: places, preferences: prefs, disk: disk(), makeFolder: { _ in made += 1 })
        XCTAssertEqual(result, .failure(SetupFailure(message: SetupWords.settingsNotSaved)))
        XCTAssertEqual(made, 0)
        XCTAssertEqual(registry.personas, before)
        XCTAssertNil(SetupRecord(preferences: prefs).finishedAt)
    }

    func testRecheckCatchesADriveThatWentAwayAndFinishIsNeverReached() {
        var draft = harbourDraft()
        draft.workbench = root.appending(path: "Volumes/Fast SSD/RAW Workbench")
        let failure = SetupApply.recheck(draft, vault: nil, disk: disk())
        XCTAssertEqual(failure?.message, SetupWords.problem(.offline("Fast SSD"), folder: RawWorkbench.name))
        XCTAssertNil(SetupApply.recheck(harbourDraft(), vault: nil, disk: disk()))
    }

    func testFinishStopsWhenAFolderCannotBeMade() {
        let (registry, places, prefs) = stores()
        let before = registry.personas
        let result = SetupApply.apply(harbourDraft(), personas: registry, places: places, preferences: prefs, disk: disk(),
                                      makeFolder: { _ in throw CocoaError(.fileWriteNoPermission) })
        guard case let .failure(failure) = result else { return XCTFail("finished") }
        XCTAssertTrue(failure.message.contains("Harbour Light"))
        XCTAssertEqual(registry.personas, before)
        XCTAssertNil(places.rawWorkbench)
    }

    // MARK: Words

    func testTheWordsKeepTheVocabulary() {
        for text in SetupWords.all {
            XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty)
            for banned in ["project", "session", "import", "catalog", "draft", "\u{2014}", "onboarding", "wizard", "artemis", "intrepid"] {
                XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)")
            }
        }
        XCTAssertTrue(SetupWords.lead(.workbench).contains(RawWorkbench.name))
    }
}
