//
//  StorageTests.swift
//  LightTableTests
//
//  ST1a-c: the record store on this Mac, the one-way migration into it, and the mirror back into
//  iCloud Drive. Everything runs on copies of Fixtures/compat/alpha-st1 under this run's own folder (LightTestRunRoot);
//  nothing here reads or writes the user's library or Application Support. Nothing is deleted by a test.
//

import XCTest

final class StorageTests: XCTestCase {
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/compat/alpha-st1", directoryHint: .isDirectory)
    private var root: URL!
    /// Stands in for `~/Library/Application Support/LightTable`.
    private var home: URL!
    /// Stands in for iCloud Drive.
    private var drive: URL!
    private var shoot: URL!
    private let shootID = "6f1c2a10-0000-4000-8000-000000000301"

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "lt-st1-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = root.appending(path: "AppSupport/LightTable", directoryHint: .isDirectory)
        drive = root.appending(path: "iCloud Drive", directoryHint: .isDirectory)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: drive.appending(path: "Photos/LightTable", directoryHint: .isDirectory), withIntermediateDirectories: true)
        shoot = try place("shoot", as: "Photography/IL/Storage test")
    }

    override func tearDown() {
        RecordMirror.current?.stop()
        RecordMirror.current = nil
        RecordStore.current = nil
        super.tearDown()
    }

    // MARK: Helpers

    private func place(_ fixture: String, as path: String) throws -> URL {
        let folder = drive.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: fixture), to: folder)
        return folder
    }

    private func store() throws -> RecordStore { try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory)) }

    private func mirror(_ store: RecordStore, probe: DatalessProbe = JSONFile.datalessProbe) -> RecordMirror {
        RecordMirror(store: store, home: home, iCloudFolder: drive.appending(path: "Photos/LightTable"), iCloudDrive: drive,
                     debounce: 3600, probe: probe)
    }

    private func sha(_ url: URL) throws -> String { RecordStore.sha256(try Data(contentsOf: url)) }

    /// Every file in the folder (recursively) with its sha256.
    private func shas(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        let base = folder.standardizedFileURL.path + "/"
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! where !url.hasDirectoryPath {
            out[String(url.standardizedFileURL.path.dropFirst(base.count))] = try sha(url)
        }
        return out
    }

    private func canonical(_ name: String, id: String? = nil) -> URL {
        home.appending(path: "Records/Photoshoots/\(id ?? shootID)/\(name)")
    }

    private func migrate(_ sources: [RecordMigration.Source]? = nil, store: RecordStore, mirror: RecordMirror? = nil,
                         afterCopy: (URL) throws -> Void = { _ in }) -> RecordMigration.Outcome {
        RecordMigration.run(sources ?? [.init(kind: .photoshoot, folder: shoot)], store: store, mirror: mirror, afterCopy: afterCopy)
    }

    // MARK: ST1a: the store

    func testRecordNamesAreTheWritersOwn() {
        XCTAssertEqual(Set(RecordStore.Kind.photoshoot.records.keys),
                       ["photoshoot.json", "picks.json", "originals.json", "finals.json", "analysis.json", "ingest-run.json",
                        "backups.json", "videos.json", "cleanup-run.json", "versions.json", "finals-v2.json"])
        XCTAssertEqual(Set(RecordStore.Kind.client.records.keys), ["client.json", "documents.json"])
        XCTAssertEqual(Set(RecordStore.Kind.gallery.records.keys), ["analysis.json"])
    }

    func testWithNoStoreEveryRecordIsInItsFolder() {
        XCTAssertNil(RecordStore.current)
        XCTAssertEqual(RecordStore.url("picks.json", in: shoot), shoot.appending(path: "picks.json"))
    }

    func testAFolderNotMovedInIsReadAtItsOldPlace() throws {
        let store = try store()
        RecordStore.current = store
        XCTAssertEqual(RecordStore.url("picks.json", in: shoot), shoot.appending(path: "picks.json"))
        XCTAssertEqual(PhotoshootRecord.read(RecordStore.url(PhotoshootRecord.fileName, in: shoot))?.id, shootID)
        _ = migrate(store: store)
        XCTAssertEqual(Library.pathKey(RecordStore.url("picks.json", in: shoot)), Library.pathKey(canonical("picks.json")))
        XCTAssertEqual(RecordStore.url("gallery.json", in: shoot), shoot.appending(path: "gallery.json"), "only LightTable's records move")
        XCTAssertEqual(RecordStore.url("lightroom-handoff.txt", in: shoot), shoot.appending(path: "lightroom-handoff.txt"))
    }

    func testReadersAndWritersUseTheStoreOnceMovedIn() throws {
        let store = try store()
        RecordStore.current = store
        _ = migrate(store: store)
        let before = try sha(shoot.appending(path: "photoshoot.json"))
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-11-21", in: shoot))
        XCTAssertEqual(PhotoshootRecord.read(RecordStore.url(PhotoshootRecord.fileName, in: shoot))?.shootDay, "2026-11-21")
        XCTAssertEqual(JSONFile.read(canonical("photoshoot.json"))?["shootDay"] as? String, "2026-11-21")
        XCTAssertEqual(try sha(shoot.appending(path: "photoshoot.json")), before, "the folder's copy is the mirror's to write")
        XCTAssertNotNil(JSONFile.read(canonical("photoshoot.json"))?["zzLater"], "unknown keys kept by the writer")
        XCTAssertNotNil(PhotoshootPicks.readChecked(in: shoot))
        XCTAssertEqual(FinalsRecord.read(in: shoot).matching?.matched["5DM03664.jpg"], "2026-11-21/5DM03664.CR2")
        XCTAssertEqual(OriginalsIndex.read(in: shoot).count, 1)
        XCTAssertNotNil(ShootAnalysis.load(RecordStore.url(ShootAnalysis.fileName, in: shoot))?.photos["raw:5DM03664.CR2 2026:11:21 22:03:17"])
    }

    func testAClientIsReadFromTheStore() throws {
        let client = try place("client", as: "Photography/Clients/Fixture Client")
        let store = try store()
        RecordStore.current = store
        let outcome = migrate([.init(kind: .client, folder: client)], store: store)
        XCTAssertEqual(outcome.migrated.count, 1)
        XCTAssertEqual(try sha(home.appending(path: "Records/Clients/client-fixture-st1/client.json")), try sha(client.appending(path: "client.json")))
        XCTAssertEqual(ClientStore.read(folder: client)?.name, "Fixture Client")
        XCTAssertEqual(Library.pathKey(DocumentStore.registryURL(client)),
                       Library.pathKey(home.appending(path: "Records/Clients/client-fixture-st1/documents.json")))
    }

    func testRecordsJSONKeepsUnknownKeysAndANewerOneIsRefused() throws {
        let records = home.appending(path: "Records/records.json")
        try fm.createDirectory(at: records.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "records.json"), to: records)
        let store = try store()
        XCTAssertEqual(store.entry(.photoshoot, shootID)?.folders, ["/Users/fixture/Photography/IL/Storage test"])
        let other = try place("newer-shoot", as: "Photography/IL/Other")
        try store.register(.init(kind: .gallery, id: "g1", folders: [Library.pathKey(other)], migrated: "x", source: Library.pathKey(other)))
        let json = try XCTUnwrap(JSONFile.read(records))
        XCTAssertNotNil(json["zzLater"])
        XCTAssertNotNil((json["photoshoots"] as? [String: Any])?[shootID].flatMap { $0 as? [String: Any] }?["zzLater"])
        XCTAssertEqual(json["generation"] as? Int, 2)

        var newer = json
        newer["version"] = 2
        try JSONSerialization.data(withJSONObject: newer).write(to: records)
        XCTAssertThrowsError(try self.store(), "a newer records.json is never read or written")
        try Data("not json {".utf8).write(to: records)
        XCTAssertThrowsError(try self.store(), "nor an unreadable one")
    }

    // MARK: ST1b: the migration

    func testMigrationCopiesByteForByteAndLeavesTheSourcesAsTheyAre() throws {
        let before = try shas(shoot)
        let store = try store()
        let outcome = migrate(store: store)
        XCTAssertEqual(outcome.migrated, [Library.pathKey(shoot)])
        XCTAssertEqual(try shas(shoot), before, "nothing in the folder is written, moved or deleted")
        for name in ["photoshoot.json", "picks.json", "originals.json", "finals.json", "analysis.json", "videos.json"] {
            XCTAssertEqual(try sha(canonical(name)), before[name], name)
        }
        XCTAssertFalse(fm.fileExists(atPath: canonical("lightroom-handoff.txt").path), "not a record")
        XCTAssertEqual(try Data(contentsOf: canonical("videos.json")), Data(), "the empty file is copied as it is")
        let picks = try XCTUnwrap(JSONFile.read(canonical("picks.json")))
        let rated = ((picks["photos"] as? [String: Any])?["originals"] as? [String: Any])?["2026-11-21/5DM03664.CR2"] as? [String: Any]
        XCTAssertEqual(rated?["rating"] as? Int, 5)
        XCTAssertNotNil(rated?["zzLater"], "unknown keys at every level survive")
        let entry = try XCTUnwrap(store.entry(.photoshoot, shootID))
        XCTAssertEqual(entry.folders, [Library.pathKey(shoot)])
        XCTAssertEqual(try self.store().entry(.photoshoot, shootID), entry, "records.json holds it")
        let log = try String(contentsOf: home.appending(path: "Records/migration.log"), encoding: .utf8)
        let line = try XCTUnwrap(log.split(separator: "\n").first { $0.contains("/picks.json") })
        XCTAssertTrue(line.contains("\(before["picks.json"]!) -> ") && line.hasSuffix("\(before["picks.json"]!) copied"), String(line))
    }

    func testASecondRunChangesNothing() throws {
        let store = try store()
        _ = migrate(store: store)
        let records = try sha(home.appending(path: "Records/records.json"))
        let log = try sha(home.appending(path: "Records/migration.log"))
        let outcome = migrate(store: store)
        XCTAssertEqual(outcome.already, 1)
        XCTAssertTrue(outcome.migrated.isEmpty)
        XCTAssertEqual(try sha(home.appending(path: "Records/records.json")), records)
        XCTAssertEqual(try sha(home.appending(path: "Records/migration.log")), log)
    }

    func testTheStoresOwnWorkIsNeverReplacedFromTheFolder() throws {
        let store = try store()
        RecordStore.current = store
        _ = migrate(store: store)
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-11-22", in: shoot))
        let kept = try sha(canonical("photoshoot.json"))
        _ = migrate(store: store)
        XCTAssertEqual(try sha(canonical("photoshoot.json")), kept)
    }

    func testAFolderWithANewerRecordIsLeftAsItIs() throws {
        let newer = try place("newer-shoot", as: "Photography/IL/Newer test")
        let before = try shas(newer)
        let store = try store()
        let outcome = migrate([.init(kind: .photoshoot, folder: newer)], store: store)
        XCTAssertTrue(outcome.migrated.isEmpty)
        XCTAssertEqual(outcome.skipped.count, 1)
        XCTAssertTrue(outcome.skipped[0].contains("newer LightTable"), outcome.skipped[0])
        XCTAssertNil(store.entry(forFolder: newer))
        XCTAssertFalse(fm.fileExists(atPath: canonical("photoshoot.json", id: "6f1c2a10-0000-4000-8000-000000000302").path), "nothing half moved")
        XCTAssertEqual(try shas(newer), before)
        XCTAssertTrue(try String(contentsOf: home.appending(path: "Records/migration.log"), encoding: .utf8).contains("skipped"))
    }

    func testAFolderWithAnUnreadableRecordIsLeftAsItIs() throws {
        try Data("{ not json".utf8).write(to: shoot.appending(path: "finals.json"))
        let before = try shas(shoot)
        let store = try store()
        let outcome = migrate(store: store)
        XCTAssertEqual(outcome.skipped, ["finals.json can't be read, so the folder was left where it is."])
        XCTAssertNil(store.entry(.photoshoot, shootID))
        XCTAssertFalse(fm.fileExists(atPath: canonical("picks.json").path))
        XCTAssertEqual(try shas(shoot), before)
    }

    func testADatalessRecordMakesTheFolderWaitThenMoveIn() throws {
        let picks = shoot.appending(path: "picks.json")
        JSONFile.datalessProbe.pretend([picks])
        let store = try store()
        let outcome = migrate(store: store)
        XCTAssertEqual(outcome.waiting, [Library.pathKey(shoot)])
        XCTAssertGreaterThan(JSONFile.datalessProbe.asks(picks), 0, "its download is asked for")
        XCTAssertNil(store.entry(.photoshoot, shootID))
        XCTAssertFalse(fm.fileExists(atPath: canonical("photoshoot.json").path), "the folder moves whole or not at all")
        JSONFile.datalessProbe.download(picks)
        XCTAssertEqual(migrate(store: store).migrated, [Library.pathKey(shoot)])
        XCTAssertEqual(try sha(canonical("picks.json")), try sha(picks))
    }

    func testARunStoppedHalfWayIsFinishedByTheNextAndItsCopiesAreKept() throws {
        struct Stop: Error {}
        let before = try shas(shoot)
        let store = try store()
        var copied = 0
        let stopped = migrate(store: store) { _ in
            copied += 1
            if copied == 2 { throw Stop() }
        }
        XCTAssertTrue(stopped.migrated.isEmpty)
        XCTAssertNil(store.entry(.photoshoot, shootID), "not listed, so still read from the folder")
        XCTAssertNil(try self.store().entry(.photoshoot, shootID))
        XCTAssertEqual(try shas(shoot), before)

        XCTAssertEqual(migrate(store: store).migrated, [Library.pathKey(shoot)])
        for name in ["photoshoot.json", "picks.json", "originals.json", "finals.json", "analysis.json", "videos.json"] {
            XCTAssertEqual(try sha(canonical(name)), before[name], name)
        }
        let aside = try fm.contentsOfDirectory(atPath: home.appending(path: "Records/Interrupted").path)
        XCTAssertEqual(aside.count, 1, "the unfinished copy is kept aside, never deleted")
        XCTAssertEqual(try shas(shoot), before)
    }

    func testTheSameIDInTwoFoldersIsNotMergedAndAMovedFolderIsFollowed() throws {
        let store = try store()
        _ = migrate(store: store)
        let copy = drive.appending(path: "Photography/IL/Storage test copy", directoryHint: .isDirectory)
        try fm.copyItem(at: shoot, to: copy)
        let twice = migrate([.init(kind: .photoshoot, folder: copy)], store: store)
        XCTAssertEqual(twice.skipped.count, 1)
        XCTAssertNil(store.entry(forFolder: copy))

        let moved = drive.appending(path: "Photography/IL/Storage test renamed", directoryHint: .isDirectory)
        try fm.moveItem(at: shoot, to: moved)
        let found = migrate([.init(kind: .photoshoot, folder: moved)], store: store)
        XCTAssertTrue(found.migrated.isEmpty && found.skipped.isEmpty)
        XCTAssertEqual(store.entry(forFolder: moved)?.id, shootID)
        XCTAssertEqual(store.entry(.photoshoot, shootID)?.folder, Library.pathKey(moved))
    }

    // MARK: ST1c: the mirror

    func testTheFirstPassAfterTheMigrationWritesNothing() throws {
        let store = try store()
        let mirror = mirror(store)
        _ = migrate(store: store, mirror: mirror)
        let before = try fm.attributesOfItem(atPath: shoot.appending(path: "picks.json").path)[.modificationDate] as? Date
        mirror.reconcile()
        XCTAssertEqual(mirror.waiting, 0)
        XCTAssertEqual(try fm.attributesOfItem(atPath: shoot.appending(path: "picks.json").path)[.modificationDate] as? Date, before)
        XCTAssertEqual(mirror.snapshot.files.count, 6)
        XCTAssertTrue(fm.fileExists(atPath: drive.appending(path: "Photos/LightTable/index.json").path))
    }

    func testAWriteIsCopiedBackIntoTheFolderThenTheIndex() throws {
        let store = try store()
        let mirror = mirror(store)
        RecordStore.current = store
        RecordMirror.current = mirror
        _ = migrate(store: store, mirror: mirror)
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-11-21", in: shoot))
        _ = mirror.snapshot
        XCTAssertEqual(mirror.waiting, 1, "queued by JSONFile.write")
        XCTAssertTrue(mirror.flush())
        XCTAssertEqual(mirror.waiting, 0)
        XCTAssertEqual(try sha(shoot.appending(path: "photoshoot.json")), try sha(canonical("photoshoot.json")))
        let rel = "Records/Photoshoots/\(shootID)/photoshoot.json"
        XCTAssertEqual(mirror.snapshot.files[rel]?.sha256, try sha(canonical("photoshoot.json")))
        let index = try XCTUnwrap(JSONFile.read(drive.appending(path: "Photos/LightTable/index.json")))
        XCTAssertEqual(index["version"] as? Int, 1)
        XCTAssertEqual(index["generation"] as? Int, mirror.snapshot.generation)
        let files = try XCTUnwrap(index["files"] as? [[String: Any]])
        let entry = try XCTUnwrap(files.first { $0["path"] as? String == "Photography/IL/Storage test/photoshoot.json" })
        XCTAssertEqual(entry["sha256"] as? String, try sha(canonical("photoshoot.json")))
        XCTAssertEqual(entry["shootID"] as? String, shootID)
        let stateDate = try XCTUnwrap(fm.attributesOfItem(atPath: home.appending(path: "mirror-state.json").path)[.modificationDate] as? Date)
        let indexDate = try XCTUnwrap(fm.attributesOfItem(atPath: drive.appending(path: "Photos/LightTable/index.json").path)[.modificationDate] as? Date)
        XCTAssertGreaterThanOrEqual(indexDate, stateDate, "index.json last")
    }

    func testAFinderEditIsKeptOnceThenOverwritten() throws {
        let store = try store()
        let mirror = mirror(store)
        _ = migrate(store: store, mirror: mirror)
        mirror.reconcile()
        let picks = shoot.appending(path: "picks.json")
        let edit = Data("{\"version\": 1, \"edited\": \"in Finder\"}\n".utf8)
        try edit.write(to: picks)
        mirror.reconcile()
        XCTAssertEqual(try sha(picks), try sha(canonical("picks.json")))
        let day = RecordStore.dayStamp.string(from: .now)
        XCTAssertEqual(try Data(contentsOf: shoot.appending(path: "picks.json.icloud-edit-\(day).bak")), edit)
        mirror.reconcile()
        let baks = try fm.contentsOfDirectory(atPath: shoot.path).filter { $0.contains(".icloud-edit-") }
        XCTAssertEqual(baks.count, 1, "kept once")
    }

    func testADatalessCopyIsNeverOpened() throws {
        let store = try store()
        let probe = DatalessProbe(wait: { _, _ in }, ask: { _ in })
        let mirror = mirror(store, probe: probe)
        _ = migrate(store: store, mirror: mirror)
        let picks = shoot.appending(path: "picks.json")
        try Data("{\"version\": 1, \"other\": \"Mac\"}\n".utf8).write(to: picks)
        probe.pretend([picks])
        mirror.reconcile()
        XCTAssertEqual(mirror.waiting, 1, "waits for it to come down")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: shoot.path).contains { $0.contains(".icloud-edit-") })
        XCTAssertEqual(try String(contentsOf: picks, encoding: .utf8), "{\"version\": 1, \"other\": \"Mac\"}\n")
        probe.download(picks)
        mirror.reconcile()
        XCTAssertEqual(mirror.waiting, 0)
        XCTAssertEqual(try sha(picks), try sha(canonical("picks.json")))
    }

    func testForgettingTakesAwayOnlyTheCopiesItWroteAndAddingAgainBringsThemBack() throws {
        let store = try store()
        let mirror = mirror(store)
        RecordStore.current = store
        _ = migrate(store: store, mirror: mirror)
        let photo = shoot.appending(path: "Finals/5DM03664.jpg")
        try fm.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("jpeg".utf8).write(to: photo)
        try Data("{}".utf8).write(to: shoot.appending(path: "backups.json.v1.bak"))
        XCTAssertNotNil(try store.setForgotten(shoot, on: "2026-12-03"))
        mirror.reconcile()
        let left = try fm.contentsOfDirectory(atPath: shoot.path).sorted()
        XCTAssertEqual(left, ["Finals", "backups.json.v1.bak", "lightroom-handoff.txt"], "photos and files it did not write stay")
        XCTAssertTrue(fm.fileExists(atPath: canonical("picks.json").path), "the records stay on this Mac")
        XCTAssertEqual(RecordStore.url("picks.json", in: shoot).lastPathComponent, "picks.json")

        XCTAssertNotNil(try store.setForgotten(shoot, on: nil))
        mirror.reconcile()
        XCTAssertEqual(try sha(shoot.appending(path: "picks.json")), try sha(canonical("picks.json")))
        XCTAssertEqual(try sha(shoot.appending(path: "photoshoot.json")), try sha(canonical("photoshoot.json")))
    }

    func testAStoreThatIsGoneNeverDeletesACopy() throws {
        let store = try store()
        let mirror = mirror(store)
        _ = migrate(store: store, mirror: mirror)
        mirror.reconcile()
        let before = try shas(shoot)
        try fm.moveItem(at: home.appending(path: "Records"), to: root.appending(path: "Records moved away"))
        let again = self.mirror(try self.store())
        again.reconcile()
        XCTAssertEqual(try shas(shoot), before)
        XCTAssertEqual(again.waiting, 0)
    }

    func testAFolderNotThereIsWaitedForAndNeverMade() throws {
        let store = try store()
        let mirror = mirror(store)
        RecordStore.current = store
        RecordMirror.current = mirror
        _ = migrate(store: store, mirror: mirror)
        let away = root.appending(path: "Unplugged", directoryHint: .isDirectory)
        try fm.moveItem(at: shoot, to: away)
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-11-23", in: shoot), "the records are written while the folder is away")
        mirror.flush()
        XCTAssertEqual(mirror.waiting, 1)
        XCTAssertFalse(fm.fileExists(atPath: shoot.path))
    }

    func testCentralRecordsGoToSettingsInICloud() throws {
        let store = try store()
        let mirror = mirror(store)
        RecordMirror.current = mirror
        try fm.copyItem(at: fixtures.deletingLastPathComponent().appending(path: "alpha-lic4/licences.json"), to: home.appending(path: "licences.json"))
        try JSONFile.write(home.appending(path: "licences.json"), version: LicenceFile.version) { $0 }
        try JSONFile.write(home.appending(path: "preferences.json"), version: 1) { $0 }
        mirror.flush()
        let copy = drive.appending(path: "Photos/LightTable/Settings/licences.json")
        XCTAssertEqual(try sha(copy), try sha(home.appending(path: "licences.json")))
        XCTAssertFalse(fm.fileExists(atPath: drive.appending(path: "Photos/LightTable/Settings/preferences.json").path))
    }

    func testANewerMirrorStateStopsTheMirror() throws {
        try fm.copyItem(at: fixtures.appending(path: "mirror-state.json"), to: home.appending(path: "mirror-state.json"))
        XCTAssertNil(mirror(try store()).refusal, "version 1 is read")
        var json = try XCTUnwrap(JSONFile.read(home.appending(path: "mirror-state.json")))
        json["version"] = 2
        try JSONSerialization.data(withJSONObject: json).write(to: home.appending(path: "mirror-state.json"))
        let before = try sha(home.appending(path: "mirror-state.json"))
        let refused = mirror(try store())
        XCTAssertNotNil(refused.refusal)
        refused.enqueue(home.appending(path: "licences.json"))
        refused.flush()
        XCTAssertEqual(try sha(home.appending(path: "mirror-state.json")), before)
    }

    func testTheICloudFolderIsThePresetsFoldersParent() {
        XCTAssertEqual(RecordMirror.iCloudFolder(presetsFolderPath: "/x/Photos/LightTable/Recipes")?.path, "/x/Photos/LightTable")
        XCTAssertNil(RecordMirror.iCloudFolder(presetsFolderPath: "/Users/x/Library/Application Support/LightTable/Presets"))
        XCTAssertNil(RecordMirror.iCloudFolder(presetsFolderPath: nil))
    }
}
