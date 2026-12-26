//
//  FinalsV2Tests.swift
//  LightTableTests
//
//  FV2 (finals-v2): Start V2, the photoshoot-name prefix on every export, records per Finals folder, and the V1
//  rename tool, all on temporary fixtures.
//

import LightTableKit
import XCTest

@MainActor
final class FinalsV2Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFinalsV2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    private func file(_ url: URL, _ text: String = "x") throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func json(_ url: URL) -> [String: Any] { JSONFile.read(url) ?? [:] }

    /// A photoshoot "Test Photoshoot" with Finals (a.jpg, b.png, gallery.json) and a working copy with A.CR3.
    private func shoot(galleryInFinals: Bool = true) throws -> Photoshoot {
        let folder = root.appending(path: "Test Photoshoot", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        let work = root.appending(path: "Workbench/Test Photoshoot", directoryHint: .isDirectory)
        try file(finals.appending(path: "a.jpg"))
        try file(finals.appending(path: "b.png"))
        try file(work.appending(path: "a.CR3"))
        if galleryInFinals { try file(finals.appending(path: Gallery.sidecarName), #"{"contract_version": 1, "order": ["a.jpg", "b.png"], "cover": "a.jpg"}"#) }
        let record = PhotoshootRecord(id: "shoot-1", name: "Test Photoshoot", kind: .client, persona: "dinidh", client: nil, created: .distantPast,
                                      finalsPath: finals.path, photoDumpPath: work.path, backups: [],
                                      galleries: [.init(folder: "Finals", sidecar: "Finals/" + Gallery.sidecarName)])
        try record.write(in: folder)
        return Photoshoot(folder: folder, record: record)
    }

    private func reread(_ shoot: Photoshoot) -> Photoshoot {
        Photoshoot(folder: shoot.folder, record: PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))!)
    }

    private func started(_ shoot: Photoshoot) throws -> Photoshoot {
        guard case let .success(plan) = StartV2.check(shoot) else { XCTFail("refused"); throw CocoaError(.featureUnsupported) }
        XCTAssertNil(StartV2.apply(plan))
        return reread(shoot)
    }

    // MARK: Start V2

    func testStartV2RenamesFinalsMakesV2AndPointsTheRecordAndGalleryLinksAtThem() throws {
        let before = try shoot()
        let after = try started(before)
        let v1 = before.folder.appending(path: "V1 Finals"), v2 = before.folder.appending(path: "V2 Finals")
        XCTAssertFalse(fm.fileExists(atPath: before.folder.appending(path: "Finals").path))
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: "a.jpg").path), "every file is still there, in V1")
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: "b.png").path))
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: Gallery.sidecarName).path), "the gallery goes with its folder")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: v2.path), [], "V2 Finals starts empty")
        XCTAssertEqual(after.record.finalsPath, v2.path)
        XCTAssertEqual(after.record.galleries, [.init(folder: "V1 Finals", sidecar: "V1 Finals/" + Gallery.sidecarName)])
        XCTAssertEqual(FinalsVersions.folders(of: after.record).map(\.lastPathComponent), ["V2 Finals", "V1 Finals"])
        XCTAssertEqual(json(after.folder.appending(path: PhotoshootRecord.fileName))["id"] as? String, "shoot-1", "other keys kept")
    }

    func testStartV2RefusesWhenAnythingIsInTheWayAndChangesNothing() throws {
        let shoot = try shoot()
        try file(shoot.folder.appending(path: "V2 Finals"), "a file, not a folder")
        guard case let .failure(refusal) = StartV2.check(shoot) else { return XCTFail("should refuse") }
        XCTAssertEqual(refusal.words, FinalsVersionWords.inTheWay("V2 Finals"))
        XCTAssertTrue(fm.fileExists(atPath: shoot.folder.appending(path: "Finals/a.jpg").path))
    }

    func testStartV2RefusesAgainAFinalsFolderElsewhereAnUnmountedDriveAndTheExamples() throws {
        let shoot = try shoot()
        let v2 = try started(shoot)
        guard case let .failure(again) = StartV2.check(v2) else { return XCTFail("no V3") }
        XCTAssertEqual(again.words, FinalsVersionWords.already)

        var elsewhere = try self.shoot()
        elsewhere.record.finalsPath = root.appending(path: "Other/Finals").path
        guard case let .failure(other) = StartV2.check(elsewhere) else { return XCTFail("not its own Finals") }
        XCTAssertEqual(other.words, FinalsVersionWords.notOwnFinals)

        let offline = Photoshoot(folder: URL(fileURLWithPath: "/Volumes/NoSuchDrive-FV2/Shoot", isDirectory: true), record: shoot.record)
        guard case let .failure(drive) = StartV2.check(offline, probe: VolumeProbe(facts: { _ in nil })) else { return XCTFail("drive away") }
        XCTAssertTrue(drive.words.contains("not connected"), drive.words)

        var demo = shoot
        demo.isDemo = true
        guard case let .failure(example) = StartV2.check(demo) else { return XCTFail("examples") }
        XCTAssertEqual(example.words, FinalsVersionWords.example)
    }

    func testStartV2PutsTheFolderBackWhenTheRecordCannotBeWritten() throws {
        let shoot = try shoot()
        guard case let .success(plan) = StartV2.check(shoot) else { return XCTFail("refused") }
        let problem = StartV2.apply(plan, writeRecord: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertNotNil(problem)
        XCTAssertTrue(fm.fileExists(atPath: shoot.folder.appending(path: "Finals/a.jpg").path), "Finals is back")
        XCTAssertFalse(fm.fileExists(atPath: plan.v1.path))
        XCTAssertFalse(fm.fileExists(atPath: plan.v2.path), "the empty V2 Finals it made is gone")
        XCTAssertEqual(reread(shoot).record.finalsPath, shoot.record.finalsPath)
    }

    func testTheLibraryStartsV2AndTheFinalsGalleryFollowsToV1() throws {
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        let persona = registry.add(name: "Fixture Studio", id: "fx-studio")
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: settings))
        let folder = root.appending(path: "Existing Shoot", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        try file(finals.appending(path: "a.jpg"))
        let (record, gallery) = try library.addExistingPhotoshoot(.make(folder: folder, name: "Existing Shoot", kind: .portfolio, persona: persona,
                                                                         client: nil, originals: nil, finals: finals, addGallery: true))
        XCTAssertNotNil(gallery)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertEqual(library.startFinalsV2(shoot), FinalsVersionWords.done)
        let after = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertEqual(after.record.finalsPath, folder.appending(path: "V2 Finals").path)
        let listed = library.galleries.map { $0.folder.standardizedFileURL.path }
        XCTAssertTrue(listed.contains(folder.appending(path: "V1 Finals").standardizedFileURL.path), "\(listed)")
        XCTAssertFalse(listed.contains(finals.standardizedFileURL.path))
        XCTAssertEqual(library.galleries(of: after).count, 1, "the photoshoot still owns its gallery")
        XCTAssertEqual(library.startFinalsV2(after), FinalsVersionWords.already)
    }

    // MARK: Names

    func testTheShootPrefixIsAddedOnceAndNeverDoubled() {
        let a = URL(fileURLWithPath: "/x/5DM04222.CR3")
        XCTAssertEqual(ExportFileName.shootPrefix("Test  Photoshoot"), "Test-Photoshoot-")
        XCTAssertEqual(ExportFileName.shootStem("5DM04222", shoot: "Test Photoshoot"), "Test-Photoshoot-5DM04222")
        XCTAssertEqual(ExportFileName.shootStem("test-photoshoot-5DM04222", shoot: "Test Photoshoot"), "test-photoshoot-5DM04222")
        let plain = ExportSettings(format: .jpeg)
        XCTAssertEqual(ExportFileName.name(of: a, versionName: nil, settings: plain, shoot: "Test Photoshoot"), "Test-Photoshoot-5DM04222.jpg")
        XCTAssertEqual(ExportFileName.name(of: a, versionName: nil, settings: plain), "5DM04222.jpg", "a gallery's photo: no prefix")
        var typed = plain
        typed.namePrefix = "Test Photoshoot "
        XCTAssertEqual(ExportFileName.name(of: a, versionName: nil, settings: typed, shoot: "Test Photoshoot"), "Test Photoshoot5DM04222.jpg",
                       "a typed prefix holding the shoot's name is used as typed, never doubled")
        typed.namePrefix = "web_"
        XCTAssertEqual(ExportFileName.name(of: a, versionName: "Crop", settings: typed, shoot: "Test Photoshoot"), "Test-Photoshoot-web_5DM04222-crop.jpg")
        typed.namePrefix = ""
        typed.format = .png
        XCTAssertEqual(ExportFileName.name(of: a, versionName: nil, settings: ExportSheetModel.lowRes(named: ExportFileName.settings(typed, for: a, versionName: nil, shoot: "Test Photoshoot"))),
                       "Test-Photoshoot-5DM04222.png", "the low-res copy is named as the photo's own file")
    }

    func testTheExportSheetNamesAndDefaultsAPhotoshootsExport() async throws {
        let shoot = try started(try shoot())
        let original = try file(root.appending(path: "Workbench/Test Photoshoot/5DM04222.CR3"))
        let v2 = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let preferences = PreferencesStore(folder: nil)
        let old = root.appending(path: "Remembered", directoryHint: .isDirectory)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        ExportDestinations.remember(old, for: "dinidh", in: preferences)
        let seen = Seen()
        let ask = ExportAsk(files: [original], persona: "dinidh", startFolder: v2, shootName: shoot.record.name, finalsDefault: v2)
        let m = ExportSheetModel(request: ask, preferences: preferences, year: 2031, runner: { original, folder, settings, _, _ in
            let name = ExportFileName.name(of: original, versionName: nil, settings: settings)
            seen.add(name)
            try? Data("x".utf8).write(to: folder.appending(path: name))
            return .done
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero)
        XCTAssertEqual(m.pickerStart, v2, "V2 Finals wins over the folder remembered")
        XCTAssertEqual(m.fileNameExample, "Test-Photoshoot-5DM04222.jpg")
        m.alsoLowRes = true
        await m.settled()
        await m.run()
        XCTAssertEqual(seen.names, ["Test-Photoshoot-5DM04222.jpg", "Test-Photoshoot-5DM04222.png"])
        XCTAssertTrue(fm.fileExists(atPath: v2.appending(path: "Test-Photoshoot-5DM04222.jpg").path))
        XCTAssertFalse(fm.fileExists(atPath: v2.appending(path: "V2").path))
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var names: [String] { lock.withLock { all } }
        func add(_ name: String) { lock.withLock { all.append(name) } }
    }

    // MARK: Export to Finals and Update finals

    private var cli: LightCraft.Runner {
        { _, arguments in
            if let at = arguments.firstIndex(of: "-o") { try? Data("new".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
    }

    func testExportToFinalsWritesThePrefixedNameIntoItsFoldersOwnRecordAndSaysWhatItLeft() async throws {
        let shoot = try self.shoot()
        let work = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let place = FinalsExport.Place(shootFolder: shoot.folder, workingCopy: work, photoshoot: shoot.record.id, shootName: shoot.record.name)
        let export = FinalsExport()
        await export.run([work.appending(path: "a.CR3")], finals: finals, settings: LightCraftSettings(), runner: cli, exists: { _ in true }, record: place)
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "Test-Photoshoot-a.jpg").path))
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "a.jpg"), encoding: .utf8), "x", "the old-named final is left as it is")
        XCTAssertTrue(export.notes.contains(ExportWords.oldNameKept(old: "a.jpg", new: "Test-Photoshoot-a.jpg")), "\(export.notes)")
        XCTAssertNotNil(FinalsRecord.read(in: shoot.folder).records["Test-Photoshoot-a.jpg"])

        let v2shoot = try started(shoot)
        let v2 = URL(fileURLWithPath: v2shoot.record.finalsPath, isDirectory: true)
        let again = FinalsExport()
        await again.run([work.appending(path: "a.CR3")], finals: v2, settings: LightCraftSettings(), runner: cli, exists: { _ in true }, record: place)
        XCTAssertTrue(fm.fileExists(atPath: v2.appending(path: "Test-Photoshoot-a.jpg").path))
        XCTAssertNotNil(FinalsRecord.read(in: shoot.folder, finals: v2).records["Test-Photoshoot-a.jpg"], "V2 keeps its own record")
        XCTAssertTrue(fm.fileExists(atPath: shoot.folder.appending(path: FinalsVersions.v2RecordsFileName).path))
        let v1Record = FinalsRecord.read(in: shoot.folder).records["Test-Photoshoot-a.jpg"]
        XCTAssertNotNil(v1Record, "V1's record of its own final of the same name is untouched")
    }

    func testUpdateFinalsReplacesAStaleFinalUnderItsOwnOldName() async throws {
        let shoot = try self.shoot()
        let work = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let original = work.appending(path: "a.CR3")
        var record = FinalsRecord.entry(for: original, workingCopy: work, source: .lightTable)
        record.finalStamp = FileStamp.of(finals.appending(path: "a.jpg"))!
        try FinalsRecord.write(["a.jpg": record], in: shoot.folder, photoshoot: shoot.record.id)
        try Data("changed".utf8).write(to: original)
        let place = FinalsExport.Place(shootFolder: shoot.folder, workingCopy: work, photoshoot: shoot.record.id, shootName: shoot.record.name)
        let update = FinalsExport()
        await update.update(finals: finals, place: place, only: nil, settings: LightCraftSettings(), runner: cli, exists: { _ in true })
        XCTAssertEqual(try String(contentsOf: finals.appending(path: "a.jpg"), encoding: .utf8), "new", "replaced in place, under its recorded name")
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "Test-Photoshoot-a.jpg").path), "no second, prefixed copy")
        XCTAssertEqual(update.failures, [])
    }

    // MARK: Records follow the folders

    func testRecordsAndMatchingAreKeptPerFinalsFolder() throws {
        let shoot = try started(try shoot())
        let v2 = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath)!
        let work = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        _ = FinalsWatch.read(finalsFolder: v1, workingCopy: work, shootFolder: shoot.folder, photoshoot: shoot.record.id, record: true)
        try file(v2.appending(path: "Test-Photoshoot-a.jpg"))
        _ = FinalsWatch.read(finalsFolder: v2, workingCopy: work, shootFolder: shoot.folder, photoshoot: shoot.record.id, record: true)
        XCTAssertEqual(FinalsRecord.read(in: shoot.folder, finals: v1).matching?.matched["a.jpg"], "a.CR3")
        XCTAssertNil(FinalsRecord.read(in: shoot.folder, finals: v1).matching?.matched["Test-Photoshoot-a.jpg"])
        XCTAssertEqual(FinalsRecord.read(in: shoot.folder, finals: v2).matching?.matched["Test-Photoshoot-a.jpg"], "a.CR3")
        XCTAssertNil(FinalsRecord.read(in: shoot.folder, finals: v2).matching?.matched["a.jpg"])
        XCTAssertEqual(RawIdentity.byFinal(in: shoot.folder)["Test-Photoshoot-a.jpg"]?.name, "a.CR3", "the analysis finds both folders' RAWs")
        XCTAssertEqual(RawIdentity.byFinal(in: shoot.folder)["a.jpg"]?.name, "a.CR3")
        XCTAssertEqual(AnalysisPlaces.store(forGallery: v1.appending(path: "Dark")).standardizedFileURL.path, shoot.folder.standardizedFileURL.path)
    }

    // MARK: The V1 rename tool

    func testTheV1RenameDryRunChangesNothingAndApplyKeepsRecordsWithAnUndo() throws {
        let shoot = try started(try shoot())
        let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath)!
        let work = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try file(v1.appending(path: "c.jpg"))
        try file(v1.appending(path: "c.xmp"))
        try file(v1.appending(path: "Test-Photoshoot-d_V1.jpg"))
        try file(v1.appending(path: "e.jpg"))
        try file(v1.appending(path: "Test-Photoshoot-e_V1.jpg"))
        var record = FinalsRecord.entry(for: work.appending(path: "a.CR3"), workingCopy: work, source: .lightTable)
        record.finalStamp = FileStamp.of(v1.appending(path: "a.jpg"))!
        record.format = "jpeg"
        try FinalsRecord.write(["a.jpg": record], in: shoot.folder, photoshoot: shoot.record.id)
        try file(shoot.folder.appending(path: PhotoshootPicks.fileName),
                 #"{"version": 1, "stages": {"finals": {"files": {"a.jpg": {"selected": "2026-01-01T00:00:00Z"}}}}, "photos": {"finals": {"a.jpg": {"rating": 4}}}}"#)
        try file(shoot.folder.appending(path: ShootAnalysis.fileName),
                 #"{"version": 1, "photos": {"raw:a.CR3 x": {"finals": {"a.jpg": {"description": "A"}}}, "final:b.png": {"finals": {"b.png": {"description": "B"}}}}}"#)

        let plan = FinalsV1Rename.plan(shoot)
        XCTAssertNil(plan.refusal)
        XCTAssertEqual(plan.items, [.init(from: "a.jpg", to: "Test-Photoshoot-a_V1.jpg"), .init(from: "b.png", to: "Test-Photoshoot-b_V1.png")])
        XCTAssertEqual(plan.skipped.count, 2, "c has a sidecar; e's new name is taken: \(plan.skipped)")
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: "a.jpg").path), "a dry run renames nothing")

        let outcome = FinalsV1Rename.apply(plan)
        XCTAssertEqual(outcome.renamed.count, 2)
        XCTAssertEqual(outcome.notes, [])
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: "Test-Photoshoot-a_V1.jpg").path))
        XCTAssertEqual(try String(contentsOf: v1.appending(path: "Test-Photoshoot-e_V1.jpg"), encoding: .utf8), "x")
        XCTAssertNotNil(FinalsRecord.read(in: shoot.folder).records["Test-Photoshoot-a_V1.jpg"])
        XCTAssertEqual(FinalsRecord.read(in: shoot.folder).records["Test-Photoshoot-a_V1.jpg"]?.format, "jpeg", "LT-EXPORT-ROWS: new keys move with the row")
        XCTAssertNil(FinalsRecord.read(in: shoot.folder).records["a.jpg"])
        let picks = json(shoot.folder.appending(path: PhotoshootPicks.fileName))
        XCTAssertNotNil(((picks["photos"] as? [String: Any])?["finals"] as? [String: Any])?["Test-Photoshoot-a_V1.jpg"])
        let stages = ((picks["stages"] as? [String: Any])?["finals"] as? [String: Any])?["files"] as? [String: Any]
        XCTAssertNotNil(stages?["Test-Photoshoot-a_V1.jpg"])
        let photos = json(shoot.folder.appending(path: ShootAnalysis.fileName))["photos"] as? [String: Any]
        XCTAssertNotNil(((photos?["raw:a.CR3 x"] as? [String: Any])?["finals"] as? [String: Any])?["Test-Photoshoot-a_V1.jpg"])
        XCTAssertNotNil(photos?["final:Test-Photoshoot-b_V1.png"])
        let gallery = json(v1.appending(path: Gallery.sidecarName))
        XCTAssertEqual(gallery["order"] as? [String], ["Test-Photoshoot-a_V1.jpg", "Test-Photoshoot-b_V1.png"])
        XCTAssertEqual(gallery["cover"] as? String, "Test-Photoshoot-a_V1.jpg")

        let manifest = try XCTUnwrap(outcome.manifest)
        XCTAssertEqual(FinalsV1Rename.undo(manifest, shoot: shoot), [])
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: "a.jpg").path))
        XCTAssertTrue(fm.fileExists(atPath: v1.appending(path: "b.png").path))
        XCTAssertNotNil(FinalsRecord.read(in: shoot.folder).records["a.jpg"])
        XCTAssertEqual(json(v1.appending(path: Gallery.sidecarName))["cover"] as? String, "a.jpg")
        XCTAssertNotNil(json(manifest)["undone"])
    }

    func testTheV1RenameRefusesAPhotoshootWithoutV2() throws {
        XCTAssertNotNil(FinalsV1Rename.plan(try shoot()).refusal)
    }
}
