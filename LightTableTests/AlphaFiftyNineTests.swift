//
//  AlphaFiftyNineTests.swift
//  LightTableTests
//
//  Alpha 59: the personas can be copied to a folder in iCloud Drive and kept there, with
//  folders named relative to iCloud Drive's root. Copy-only: nothing on this Mac is changed, nothing already in the
//  iCloud folder is written over, and an install that never copies behaves as before. Fake settings in a temporary
//  folder of the test's own ("iCloud Drive" is a folder in it), the choice held in memory, keys in memory; nothing is
//  ever deleted or moved to the Trash.
//

import XCTest

@MainActor
final class AlphaFiftyNineTests: XCTestCase {
    private var root: URL!
    private var local: URL!
    private var cloud: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha59-\(UUID().uuidString)", directoryHint: .isDirectory)
        local = root.appending(path: "Application Support/LightTable", directoryHint: .isDirectory)
        cloud = root.appending(path: "Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        for folder in [local!, cloud.appending(path: "Photography/Studio"), cloud.appending(path: "LightTable Settings"),
                       root.appending(path: "Pictures/RAW Workbench/Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    // MARK: Fixtures

    private var destination: URL { cloud.appending(path: "LightTable Settings", directoryHint: .isDirectory) }

    private func location(_ pointer: SettingsPointer) -> SettingsLocation {
        SettingsLocation(local: local, iCloudRoot: cloud, pointer: pointer)
    }

    /// Settings on this Mac, as an older alpha left them: one persona with a Finals folder in iCloud Drive, a RAW
    /// Workbench folder on this Mac, and a logo.
    private func makeLocalSettings() throws -> PersonaRegistry {
        let registry = PersonaRegistry(folder: local, keys: KeyStore.memory().store)
        var p = registry.add(name: "Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(cloud.appending(path: "Photography/Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Pictures/RAW Workbench/Studio"))
        registry.update(p)
        let logo = root.appending(path: "logo.png")
        try Data("logo".utf8).write(to: logo)
        try registry.setImage(.logo, from: logo, for: "fx-studio")
        return registry
    }

    private func library(_ registry: PersonaRegistry, _ location: SettingsLocation) -> Library {
        Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: local), settings: location)
    }

    /// Every file under `folder`, by its path inside it, with its bytes.
    private func contents(of folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walk where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            out[String(url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count))] = try Data(contentsOf: url)
        }
        return out
    }

    private func object(_ url: URL) throws -> [String: Any] { try XCTUnwrap(JSONFile.read(url)) }

    /// The fixture persona as written (the examples are beside it).
    private func firstPersona(_ url: URL, id: String = "fx-studio") throws -> [String: Any] {
        try XCTUnwrap((try object(url)["personas"] as? [[String: Any]])?.first { $0["id"] as? String == id })
    }

    // MARK: An old install

    func testAnInstallThatNeverChoseICloudReadsAndSavesOnThisMacAsBefore() throws {
        let registry = try makeLocalSettings()
        let start = location(.memory()).start()
        XCTAssertEqual(start, SettingsLocation.Start(folder: local, iCloud: false, notice: nil))
        let before = try contents(of: cloud)
        var p = try XCTUnwrap(registry.persona("fx-studio"))
        p.tagline = "Changed"
        registry.update(p)
        XCTAssertEqual(try contents(of: cloud), before, "nothing is written in iCloud Drive")
        XCTAssertFalse(registry.isInICloud)
        let finals = try XCTUnwrap(try firstPersona(registry.url)["finalsFolder"] as? [String: Any])
        XCTAssertNil(finals["iCloudPath"], "settings on this Mac are written exactly as before")
    }

    // MARK: Copy-only

    func testCopyingCopiesThePersonasAndTheirImagesAndLeavesThisMacsFilesAsTheyWere() throws {
        let registry = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))
        let before = try contents(of: local)

        XCTAssertEqual(lib.copySettingsToICloud(destination), .copied)
        XCTAssertEqual(try contents(of: local), before, "nothing on this Mac is changed or removed")
        XCTAssertEqual(pointer.get(), "LightTable Settings")
        XCTAssertEqual(registry.folder.standardizedFileURL, destination.standardizedFileURL)
        XCTAssertTrue(registry.isInICloud)

        let copied = try contents(of: destination)
        let logo = try XCTUnwrap(before.keys.first { $0.contains("/Personas/fx-studio/logo-") })
        XCTAssertEqual(copied[logo], before[logo], "the logo is copied as it is")
        let persona = try firstPersona(destination.appending(path: "personas.json"))
        XCTAssertEqual(persona["name"] as? String, "Studio")
        XCTAssertEqual((persona["finalsFolder"] as? [String: Any])?["iCloudPath"] as? String, "Photography/Studio",
                       "a folder in iCloud Drive is named relative to its root")
        XCTAssertNil((persona["photoDumpFolder"] as? [String: Any])?["iCloudPath"], "a folder on this Mac has no iCloud path")
        XCTAssertNotNil(registry.imageURL(.logo, for: try XCTUnwrap(registry.persona("fx-studio"))).map { fm.fileExists(atPath: $0.path) })
        XCTAssertEqual(registry.imageURL(.logo, for: try XCTUnwrap(registry.persona("fx-studio")))?.path.hasPrefix(destination.path), true)
    }

    func testAChangeAfterCopyingIsSavedInICloudDriveOnlyAndPlacesStayOnThisMac() throws {
        let registry = try makeLocalSettings()
        let lib = library(registry, location(.memory()))
        XCTAssertEqual(lib.copySettingsToICloud(destination), .copied)
        let localBefore = try Data(contentsOf: local.appending(path: "personas.json"))

        var p = try XCTUnwrap(registry.persona("fx-studio"))
        p.tagline = "Changed in iCloud"
        registry.update(p)
        lib.places.lastPersona = ["client": "studio"]

        XCTAssertEqual(try firstPersona(destination.appending(path: "personas.json"))["tagline"] as? String, "Changed in iCloud")
        XCTAssertEqual(try Data(contentsOf: local.appending(path: "personas.json")), localBefore, "the copy on this Mac is never written again")
        XCTAssertTrue(fm.fileExists(atPath: local.appending(path: "places.json").path), "places.json stays on this Mac")
        XCTAssertFalse(fm.fileExists(atPath: destination.appending(path: "places.json").path))
    }

    func testADifferentFileAlreadyInTheFolderIsRefusedInOneSentenceAndNothingChanges() throws {
        let registry = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))
        let theirs = Data("{\"version\": 1, \"personas\": [{\"id\": \"other\", \"name\": \"Other\"}]}\n".utf8)
        try theirs.write(to: destination.appending(path: "personas.json"))
        let localBefore = try contents(of: local)

        guard case let .refused(message) = lib.copySettingsToICloud(destination) else { return XCTFail("a different file must refuse the copy") }
        XCTAssertTrue(message.contains("nothing was copied"), message)
        XCTAssertEqual(message.filter { $0 == "." }.count, 2, "one sentence (with the file's name): \(message)")
        XCTAssertEqual(try Data(contentsOf: destination.appending(path: "personas.json")), theirs, "never written over")
        XCTAssertEqual(try contents(of: destination).count, 1, "no image was copied beside it either")
        XCTAssertEqual(try contents(of: local), localBefore)
        XCTAssertNil(pointer.get(), "LightTable keeps using the settings on this Mac")
        XCTAssertFalse(registry.isInICloud)
        XCTAssertEqual(registry.folder, local)
    }

    func testADifferentImageAlreadyInTheFolderRefusesTheWholeCopy() throws {
        let registry = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))
        let logo = try XCTUnwrap(registry.imageURL(.logo, for: try XCTUnwrap(registry.persona("fx-studio"))))
        let theirs = destination.appending(path: "Personas/fx-studio/\(logo.lastPathComponent)")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("another logo".utf8).write(to: theirs)

        guard case .refused = lib.copySettingsToICloud(destination) else { return XCTFail("a different image must refuse the copy") }
        XCTAssertEqual(try Data(contentsOf: theirs), Data("another logo".utf8))
        XCTAssertFalse(fm.fileExists(atPath: destination.appending(path: "personas.json").path))
        XCTAssertNil(pointer.get())
    }

    func testTheSameSettingsAlreadyInTheFolderAreUsedWithoutWritingOverThem() throws {
        let registry = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))
        // A copy made before: the same settings, laid out by another writer (keys in another order, no indent).
        let same = try JSONSerialization.data(withJSONObject: try object(registry.url))
        try same.write(to: destination.appending(path: "personas.json"))
        let logo = try XCTUnwrap(registry.imageURL(.logo, for: try XCTUnwrap(registry.persona("fx-studio"))))
        let theirs = destination.appending(path: "Personas/fx-studio/\(logo.lastPathComponent)")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: logo, to: theirs)

        XCTAssertEqual(lib.copySettingsToICloud(destination), .alreadyThere)
        XCTAssertEqual(try Data(contentsOf: destination.appending(path: "personas.json")), same, "an existing file is never written over")
        XCTAssertEqual(pointer.get(), "LightTable Settings")
        XCTAssertTrue(registry.isInICloud)
    }

    func testAFileStillDownloadingInTheFolderIsNeverWrittenOver() throws {
        let registry = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))
        let theirs = destination.appending(path: "personas.json")
        try Data("{\"version\": 1}".utf8).write(to: theirs)
        JSONFile.datalessProbe.pretend([theirs])

        guard case let .refused(message) = lib.copySettingsToICloud(destination) else { return XCTFail("an evicted file must refuse the copy") }
        XCTAssertTrue(message.contains("downloading"), message)
        JSONFile.datalessProbe.download(theirs)
        XCTAssertEqual(try Data(contentsOf: theirs), Data("{\"version\": 1}".utf8))
        XCTAssertNil(pointer.get())
    }

    func testAFolderOutsideICloudDriveIsRefused() throws {
        let registry = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))
        let outside = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)

        guard case .refused = lib.copySettingsToICloud(outside) else { return XCTFail("only a folder in iCloud Drive") }
        XCTAssertEqual(try contents(of: outside).count, 0)
        XCTAssertNil(pointer.get())
    }

    func testSettingsOnThisMacThatCanNotBeReadAreNeverCopied() throws {
        try Data("not json".utf8).write(to: local.appending(path: "personas.json"))
        let registry = PersonaRegistry(folder: local, keys: KeyStore.memory().store)
        let pointer = SettingsPointer.memory()
        let lib = library(registry, location(pointer))

        guard case .refused = lib.copySettingsToICloud(destination) else { return XCTFail("unreadable settings are never copied") }
        XCTAssertEqual(try contents(of: destination).count, 0)
        XCTAssertEqual(try Data(contentsOf: local.appending(path: "personas.json")), Data("not json".utf8))
        XCTAssertNil(pointer.get())
    }

    // MARK: At launch

    func testAtLaunchTheICloudCopyIsUsedOnceChosen() throws {
        _ = try makeLocalSettings()
        let pointer = SettingsPointer.memory()
        XCTAssertEqual(location(pointer).copy(to: destination), .copied)
        let start = location(pointer).start()
        XCTAssertEqual(start.folder.standardizedFileURL, destination.standardizedFileURL)
        XCTAssertTrue(start.iCloud)
        XCTAssertNil(start.notice)
    }

    func testAtLaunchAnICloudCopyStillDownloadingIsWaitedForAndNeverWrittenOver() throws {
        let theirs = destination.appending(path: "personas.json")
        try Data("{\"version\": 1, \"personas\": [{\"id\": \"studio\", \"name\": \"Studio\"}]}".utf8).write(to: theirs)
        JSONFile.datalessProbe.pretend([theirs])
        defer { JSONFile.datalessProbe.download(theirs) }
        let start = location(.memory("LightTable Settings")).start()
        XCTAssertTrue(start.iCloud, "an evicted copy is still the one in use")
        XCTAssertNil(start.notice)

        let registry = PersonaRegistry(folder: start.folder, keys: KeyStore.memory().store, iCloudRoot: cloud)
        XCTAssertTrue(registry.notReady)
        XCTAssertTrue(registry.personas.isEmpty, "never the examples meanwhile")
        registry.add(name: "Typed meanwhile")
        XCTAssertEqual(try Data(contentsOf: theirs), Data("{\"version\": 1, \"personas\": [{\"id\": \"studio\", \"name\": \"Studio\"}]}".utf8))
        XCTAssertFalse(fm.fileExists(atPath: local.appending(path: "personas.json").path), "nothing written on this Mac either")
    }

    func testAtLaunchAMissingICloudCopyUsesThisMacsSettingsAndSaysSoOnce() throws {
        _ = try makeLocalSettings()
        let start = location(.memory("LightTable Settings")).start()
        XCTAssertEqual(start.folder, local)
        XCTAssertFalse(start.iCloud)
        let notice = try XCTUnwrap(start.notice)
        XCTAssertEqual(notice.filter { $0 == "." }.count, 1, "one sentence: \(notice)")
        XCTAssertEqual(try contents(of: destination).count, 0, "nothing is made in iCloud Drive")
    }

    func testWhileTheChosenICloudCopyCanNotBeFoundThisMacsCopyIsOnlyReadAndResumesOnceItAppears() async throws {
        let registry = try makeLocalSettings()
        try Data("form".utf8).write(to: root.appending(path: "form.pdf"))
        let start = location(.memory("LightTable Settings")).start()
        let pending = try XCTUnwrap(start.pending)
        registry.pause(waitingFor: pending, iCloudRoot: cloud)
        SaveNotice.shared.reset()
        let localBefore = try contents(of: local)
        let persona = try XCTUnwrap(registry.persona("fx-studio"))

        var p = persona
        p.tagline = "Typed while paused"
        registry.update(p)
        XCTAssertEqual(registry.persona("fx-studio"), persona, "the change is refused, not kept in memory to be lost")
        XCTAssertEqual(SaveNotice.shared.message, SettingsLocation.paused)
        registry.add(name: "New while paused")
        XCTAssertNil(registry.changeID("fx-studio", to: "other"))
        XCTAssertThrowsError(try registry.setImage(.cover, from: root.appending(path: "logo.png"), for: "fx-studio"))
        registry.clearImage(.logo, for: "fx-studio")
        XCTAssertThrowsError(try registry.setReleaseForm(from: root.appending(path: "form.pdf"), for: "fx-studio"))
        registry.clearReleaseForm(for: "fx-studio")
        registry.delete("fx-studio")
        XCTAssertEqual(registry.persona("fx-studio"), persona)
        XCTAssertEqual(try contents(of: local), localBefore, "nothing written or deleted on this Mac")
        XCTAssertEqual(try contents(of: destination).count, 0, "nothing made in iCloud Drive")

        // iCloud Drive comes back: the next refresh reads it there, with no relaunch.
        try fm.copyItem(at: local.appending(path: "personas.json"), to: destination.appending(path: "personas.json"))
        await registry.readAgainIfNotReady()
        XCTAssertTrue(registry.isInICloud)
        XCTAssertFalse(registry.paused)
        registry.update(p)
        XCTAssertEqual(try firstPersona(destination.appending(path: "personas.json"))["tagline"] as? String, "Typed while paused")
        XCTAssertEqual(try contents(of: local), localBefore)
    }

    // MARK: Relative paths

    func testAFolderInICloudDriveIsFoundAgainUnderADifferentHomeFolder() throws {
        let data = Data("{\"path\": \"/Users/old-name/Library/Mobile Documents/com~apple~CloudDocs/Photography/Studio\", \"iCloudPath\": \"Photography/Studio\"}".utf8)
        let ref = try JSONDecoder().decode(FolderRef.self, from: data)
        XCTAssertEqual(ref.url(iCloudRoot: cloud).path, cloud.appending(path: "Photography/Studio").path)
        let plain = try JSONDecoder().decode(FolderRef.self, from: Data("{\"path\": \"/Users/old-name/Pictures/RAW Workbench\"}".utf8))
        XCTAssertEqual(plain.url(iCloudRoot: cloud).path, "/Users/old-name/Pictures/RAW Workbench", "a folder with no iCloud path reads as before")
    }

    // MARK: Migration of an older file

    func testAlphaFiftyEightsPersonasCopyToICloudWithTheirMeaningAndUnknownKeysKept() throws {
        var old = try object(fixtures.appending(path: "alpha58/personas.json"))
        old["zzLater"] = ["at": "top"]
        var persona = try XCTUnwrap((old["personas"] as? [[String: Any]])?.first)
        persona["finalsFolder"] = ["path": cloud.appending(path: "Photography/Studio").path, "zzLater": "kept"]
        old["personas"] = [persona]
        try JSONSerialization.data(withJSONObject: old, options: [.prettyPrinted, .sortedKeys]).write(to: local.appending(path: "personas.json"))
        let registry = PersonaRegistry(folder: local, keys: KeyStore.memory().store)
        let categories = registry.persona("fixture")?.categories?.map(\.name)
        let lib = library(registry, location(.memory()))

        XCTAssertEqual(lib.copySettingsToICloud(destination), .copied)
        let copied = destination.appending(path: "personas.json")
        let written = try object(copied)
        XCTAssertEqual(written["zzLater"] as? [String: String], ["at": "top"])
        let finals = try XCTUnwrap(try firstPersona(copied, id: "fixture")["finalsFolder"] as? [String: Any])
        XCTAssertEqual(finals["zzLater"] as? String, "kept")
        XCTAssertEqual(finals["iCloudPath"] as? String, "Photography/Studio")
        XCTAssertEqual(PersonaRegistry(folder: destination, keys: KeyStore.memory().store, iCloudRoot: cloud).persona("fixture")?.categories?.map(\.name), categories)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: destination.path).contains { $0.hasSuffix(".bak") }, "same version, no .bak")
    }
}
