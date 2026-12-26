//
//  VideosFolderTests.swift
//  LightTableTests
//
//  The Videos folder: beside Finals and Collages in the photoshoot's folder, made by
//  New Photoshoot and, for an existing photoshoot, once when its screen opens (never over anything at that name). Never
//  listed in the grid, the Finals side or the matching; backed up to every destination beside Originals, each copy read
//  back and checked; Clean Up never sees it. The photoshoots, Backup Drive and the Trash are temporary folders; nothing is
//  ever deleted (the temporary folders are left for the job-end cleanup).
//

import XCTest

@MainActor
final class VideosFolderTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var backupDrive: URL!
    private var vault: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableVideosTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        backupDrive = root.appending(path: "Backup Drive")
        vault = root.appending(path: "Vault")
        trash = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), trash!, backupDrive.appending(path: "Fixture Studio"), vault.appending(path: "Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
    }

    // MARK: Fixtures

    private func library(destinations: [(String, URL)]? = nil) -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        for (name, folder) in destinations ?? [("Backup Drive", backupDrive)] {
            var d = places.addBackup(name: name, root: FolderRef(folder))
            d.enabled = true
            places.updateBackup(d)
        }
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String = "Rooftops", in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func bytes(_ url: URL, count: Int, seed: UInt8 = 7) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    }

    @discardableResult
    private func ingest(_ count: Int = 2, into shoot: Photoshoot) throws -> [String] {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...count {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try bytes(url, count: 200_000 + n, seed: UInt8(n))
            files.append(url)
        }
        let result = Ingest.run(files, from: card, into: shoot)
        XCTAssertEqual(result.copied.count, count)
        return result.copied
    }

    private var backupSeams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func backUp(_ shoot: Photoshoot, _ library: Library, to n: Int = 0, seams: BackupSeams? = nil) -> BackupResult {
        Backup.run(shoot, to: library.places.backups[n], personaFolder: "Fixture Studio", clientFolder: nil, seams: seams ?? backupSeams)
    }

    private func videos(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: VideosFolder.folderName, directoryHint: .isDirectory) }
    private func backupShoot(_ shoot: Photoshoot, on destination: URL) -> URL { destination.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)") }

    /// Every regular file under `folder`, by path there, with its bytes.
    private func contents(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                out[String(url.path.dropFirst(folder.path.count))] = try Data(contentsOf: url)
            }
        }
        return out
    }

    /// Two clips, one in a subfolder, a hidden file and a link to a file elsewhere.
    private func someVideos(in shoot: Photoshoot) throws {
        try bytes(videos(shoot).appending(path: "BTS.mov"), count: 300_000, seed: 3)
        try bytes(videos(shoot).appending(path: "Reels/Reel 1.mp4"), count: 120_000, seed: 4)
        try bytes(videos(shoot).appending(path: ".hidden.mov"), count: 100, seed: 5)
        try bytes(root.appending(path: "Elsewhere/secret.mov"), count: 100, seed: 6)
        try fm.createSymbolicLink(at: videos(shoot).appending(path: "Linked.mov"), withDestinationURL: root.appending(path: "Elsewhere/secret.mov"))
    }

    // MARK: Create

    func testANewPhotoshootGetsAnEmptyVideosFolderBesideFinalsAndCollages() throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = PhotoshootPlan.make(name: "Skyline", kind: .portfolio, persona: p, client: nil, places: library.places)
        let finalsAt = try XCTUnwrap(plan.creates.firstIndex { $0.lastPathComponent == "Finals" })
        XCTAssertEqual(Array(plan.creates.map(\.lastPathComponent)[finalsAt...].prefix(3)), ["Finals", Collages.folderName, VideosFolder.folderName],
                       "the New Photoshoot sheet lists the Videos folder it makes")
        let (record, _) = try library.createPhotoshootWithGallery(plan)
        let shoot = URL(fileURLWithPath: record.finalsPath).deletingLastPathComponent()
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: shoot.path)), ["photoshoot.json", "Finals", "Collages", "Videos"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.appending(path: "Videos").path), [], "plain and empty")
        XCTAssertEqual(VideosFolder.files(in: shoot), [])
    }

    // MARK: An existing photoshoot

    /// A photoshoot made before the Videos folder: its record, Finals with a final, picks.json.
    private func oldShoot(finalsIsTheFolder: Bool = false) throws -> (URL, PhotoshootRecord) {
        let shoot = finals.appending(path: "Fixture Studio/Old Shoot", directoryHint: .isDirectory)
        let finalsFolder = finalsIsTheFolder ? shoot : shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finalsFolder, withIntermediateDirectories: true)
        try bytes(finalsFolder.appending(path: "IMG_0001.jpg"), count: 2_000)
        try Data(#"{"version": 1, "photoshoot": "old", "stages": {}}"#.utf8).write(to: shoot.appending(path: "picks.json"))
        let record = PhotoshootRecord(id: "old", name: "Old Shoot", kind: .portfolio, persona: "fx-studio", client: nil, created: .now,
                                      finalsPath: finalsFolder.path, photoDumpPath: bench.appending(path: "Fixture Studio/Old Shoot").path,
                                      backups: [], galleries: [])
        try record.write(in: shoot)
        return (shoot, record)
    }

    func testAnExistingPhotoshootGainsTheFolderOnceAndNothingElseChanges() throws {
        let (shoot, record) = try oldShoot()
        let before = try contents(shoot)
        let attributes = try fm.attributesOfItem(atPath: shoot.appending(path: "photoshoot.json").path)[.modificationDate] as? Date
        XCTAssertTrue(VideosFolder.ensure(in: shoot, record: record), "made")
        XCTAssertTrue(PhotoshootPlan.isFolder(shoot.appending(path: "Videos")))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.appending(path: "Videos").path), [])
        XCTAssertEqual(try contents(shoot), before, "no file written, changed or removed")
        XCTAssertEqual(try fm.attributesOfItem(atPath: shoot.appending(path: "photoshoot.json").path)[.modificationDate] as? Date, attributes,
                       "the record is not rewritten: the folder is found by its name, not recorded")
        try bytes(shoot.appending(path: "Videos/Clip.mov"), count: 500)
        XCTAssertFalse(VideosFolder.ensure(in: shoot, record: record), "once there, nothing is done")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.appending(path: "Videos").path), ["Clip.mov"])
    }

    func testNothingIsMadeOverAFileOrALinkCalledVideosOrWithoutARecord() throws {
        let (shoot, record) = try oldShoot()
        try Data("notes".utf8).write(to: shoot.appending(path: "Videos"))
        XCTAssertFalse(VideosFolder.ensure(in: shoot, record: record))
        XCTAssertEqual(try Data(contentsOf: shoot.appending(path: "Videos")), Data("notes".utf8), "a file of that name is left as it is")
        XCTAssertNil(VideosFolder.files(in: shoot))

        let (linked, linkedRecord) = (finals.appending(path: "Fixture Studio/Linked Shoot"), record)
        try fm.createDirectory(at: linked, withIntermediateDirectories: true)
        try linkedRecord.write(in: linked)
        try fm.createDirectory(at: root.appending(path: "Elsewhere/Videos"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linked.appending(path: "Videos"), withDestinationURL: root.appending(path: "Elsewhere/Videos"))
        XCTAssertFalse(VideosFolder.ensure(in: linked, record: linkedRecord))
        XCTAssertNil(VideosFolder.files(in: linked), "a link is never followed")

        let bare = finals.appending(path: "Fixture Studio/No Record")
        try fm.createDirectory(at: bare, withIntermediateDirectories: true)
        XCTAssertFalse(VideosFolder.ensure(in: bare, record: record), "only a folder with its photoshoot.json")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bare.path), [])
        XCTAssertFalse(VideosFolder.ensure(in: root.appending(path: "Offline Drive/Shoot"), record: record), "a folder that can't be reached")
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Offline Drive").path), "and nothing above it is made")
    }

    func testNoFolderIsMadeWhereAGridWouldListIt() throws {
        // An added photoshoot whose Finals is the photoshoot folder itself: the Finals side lists one level down.
        let (shoot, record) = try oldShoot(finalsIsTheFolder: true)
        XCTAssertFalse(VideosFolder.ensure(in: shoot, record: record))
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: "Videos").path))
        var originalsHere = record
        originalsHere.finalsPath = ""
        originalsHere.photoDumpPath = shoot.path
        XCTAssertFalse(VideosFolder.ensure(in: shoot, record: originalsHere), "nor where the originals are read")
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: "Videos").path))
    }

    // MARK: Never shown

    func testTheGridTheFinalsSideAndTheMatchingNeverListTheVideosFolder() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        try someVideos(in: shoot)
        try bytes(videos(shoot).appending(path: "Poster still.jpg"), count: 3_000)
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let finalsFolder = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let before = try contents(videos(shoot))
        XCTAssertFalse(Originals.list(workbench.path).files.contains { $0.path.contains("/Videos/") }, "not an original")
        XCTAssertEqual(Originals.list(finalsFolder.path).files, [], "not a final")
        let seen = FinalsWatch.read(finalsFolder: finalsFolder, workingCopy: workbench, shootFolder: shoot.folder, photoshoot: shoot.record.id, record: false)
        XCTAssertEqual(seen.collages, [], "not a collage")
        XCTAssertFalse(FinalsWatch.look(finalsFolder, shootFolder: shoot.folder).keys.contains { $0.contains("Videos") }, "not watched")
        XCTAssertNil(OriginalsIndex.read(in: shoot.folder).keys.first { $0.contains("Videos") }, "not indexed")
        XCTAssertEqual(try contents(videos(shoot)), before, "only ever read")
    }

    // MARK: Backup

    func testEveryDestinationGetsTheVideosBesideOriginalsEachCopyReadBackAndChecked() throws {
        let library = library(destinations: [("Backup Drive", backupDrive), ("Vault", vault)])
        let shoot = try photoshoot(in: library)
        let originals = try ingest(into: shoot)
        try someVideos(in: shoot)
        for (n, destination) in [backupDrive!, vault!].enumerated() {
            var readBacks: [Bool] = []
            var s = backupSeams
            s.copy.readBack = { readBacks.append($0) }
            let result = backUp(shoot, library, to: n, seams: s)
            XCTAssertNil(result.problem)
            XCTAssertEqual(result.copied, 4, "two originals and two videos")
            XCTAssertEqual(result.filesTotal, 4)
            XCTAssertEqual(readBacks, [true, true, true, true], "each copy read back with the cache off")
            let there = backupShoot(shoot, on: destination)
            XCTAssertEqual(try Data(contentsOf: there.appending(path: "Videos/BTS.mov")), try Data(contentsOf: videos(shoot).appending(path: "BTS.mov")))
            XCTAssertEqual(try Data(contentsOf: there.appending(path: "Videos/Reels/Reel 1.mp4")),
                           try Data(contentsOf: videos(shoot).appending(path: "Reels/Reel 1.mp4")))
            XCTAssertFalse(fm.isWritableFile(atPath: there.appending(path: "Videos/BTS.mov").path), "read-only, like an original")
            XCTAssertFalse(fm.fileExists(atPath: there.appending(path: "Videos/.hidden.mov").path), "hidden files are not backed up")
            XCTAssertFalse(fm.fileExists(atPath: there.appending(path: "Videos/Linked.mov").path), "a link is never followed")
            for path in originals { XCTAssertTrue(fm.fileExists(atPath: there.appending(path: "Originals/" + path).path)) }
            let d = try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[library.places.backups[n].id])
            let v = try XCTUnwrap(d.videos)
            XCTAssertEqual(v.path, there.appending(path: "Videos").path)
            XCTAssertEqual(Set(v.rows.keys), ["BTS.mov", "Reels/Reel 1.mp4"])
            XCTAssertEqual(v.rows["BTS.mov"]?.state, .verified)
            XCTAssertEqual(v.rows["BTS.mov"]?.sha256, try Ingest.hash(videos(shoot).appending(path: "BTS.mov")))
            XCTAssertEqual(Set(d.rows.keys), Set(originals), "the originals' rows are only the originals")
            let record = try XCTUnwrap(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName)))
            XCTAssertEqual(record.backups.first { $0.destination == library.places.backups[n].id }?.state, .verified)
            let counts = try XCTUnwrap(Backup.counts(of: shoot, destination: library.places.backups[n]))
            XCTAssertEqual(counts.total, 4)
            XCTAssertEqual(counts.verified, 4)
        }
        XCTAssertFalse(OriginalsIndex.read(in: shoot.folder).keys.contains { $0.contains("Videos") }, "originals.json is never written by it")
    }

    func testAVideoAddedLaterIsCountedAndBackedUpAndAVerifiedOneIsNotReadAgain() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        try bytes(videos(shoot).appending(path: "BTS.mov"), count: 300_000, seed: 3)
        XCTAssertEqual(backUp(shoot, library).copied, 3)
        // Dropped in by hand in Finder, any letter case.
        try bytes(videos(shoot).appending(path: "Later.MP4"), count: 50_000, seed: 9)
        let counts = try XCTUnwrap(Backup.counts(of: shoot, destination: library.places.backups[0]))
        XCTAssertEqual(counts.total - counts.verified, 1, "Back Up Now is not \"nothing left\" while a video waits")
        var opened: [String] = []
        var s = backupSeams
        s.copy.opened = { opened.append($0.lastPathComponent) }
        let again = backUp(shoot, library, seams: s)
        XCTAssertEqual(again.copied, 1)
        XCTAssertEqual(again.alreadyThere, 3)
        XCTAssertEqual(opened, ["Later.MP4"], "a verified copy of the same size and time is never read again")
        XCTAssertEqual(VideosIndex.read(in: shoot.folder)["Later.MP4"]?.source, VideosIndex.addedByHand, "registered by the backup's look")
        XCTAssertTrue(fm.fileExists(atPath: backupShoot(shoot, on: backupDrive).appending(path: "Videos/Later.MP4").path))
    }

    func testAPhotoshootWithOnlyVideosIsBackedUpAndNothingLeftIsSaidOnlyWhenTheyAreThere() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        XCTAssertEqual(Backup.counts(of: shoot, destination: library.places.backups[0])?.total, 0)
        try bytes(videos(shoot).appending(path: "BTS.mov"), count: 30_000, seed: 3)
        XCTAssertEqual(Backup.counts(of: shoot, destination: library.places.backups[0])?.total, 1, "a video is something to back up")
        let result = backUp(shoot, library)
        XCTAssertEqual(result.copied, 1)
        XCTAssertTrue(fm.fileExists(atPath: backupShoot(shoot, on: backupDrive).appending(path: "Videos/BTS.mov").path))
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups.first?.state, .verified)
    }

    // MARK: Reels (REEL-1): a row in videos.json means "a backup may have copied it", and a reel gets one only then

    /// A reel as Make Reel leaves it: in the Videos folder and noted as made here, with no row.
    @discardableResult
    private func reel(_ name: String, in shoot: Photoshoot, seed: UInt8 = 9) throws -> URL {
        let url = videos(shoot).appending(path: name)
        try bytes(url, count: 40_000, seed: seed)
        try VideosIndex.noteMade(url, as: name, in: shoot.folder, photoshoot: shoot.record.id)
        return url
    }

    /// Gone from the Videos folder, as when he puts it in the Trash.
    private func trashed(_ url: URL) throws {
        try fm.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
    }

    private func state(_ shoot: Photoshoot) -> PhotoshootRecord.BackupState? {
        PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups.first?.state
    }

    func testAReelHasNoRowUntilABackupCopiesItAndCountsAsWaitingAsAnyNewVideoDoes() throws {
        let library = library()
        let shoot = try photoshoot(in: library), backupDrive = library.places.backups[0]
        try ingest(into: shoot)
        XCTAssertEqual(backUp(shoot, library).copied, 2)
        try reel("Reel A.mp4", in: shoot)
        XCTAssertEqual(VideosIndex.register(in: shoot.folder, photoshoot: shoot.record.id), VideosIndex.Registration(), "left for the backup")
        XCTAssertEqual(VideosIndex.read(in: shoot.folder), [:])
        XCTAssertEqual(VideosIndex.unlistedReels(in: shoot.folder).map(\.path), ["Reel A.mp4"])
        var counts = try XCTUnwrap(Backup.counts(of: shoot, destination: backupDrive))
        XCTAssertEqual([counts.total, counts.verified], [3, 2])
        try bytes(videos(shoot).appending(path: "His.mov"), count: 5_000, seed: 2)
        counts = try XCTUnwrap(Backup.counts(of: shoot, destination: backupDrive))
        XCTAssertEqual([counts.total, counts.verified], [4, 2], "each is one more waiting")

        let result = backUp(shoot, library)
        XCTAssertEqual(result.copied, 2)
        XCTAssertEqual(result.failed, [])
        let row = try XCTUnwrap(VideosIndex.read(in: shoot.folder)["Reel A.mp4"])
        XCTAssertEqual(row.sha256, try Ingest.hash(videos(shoot).appending(path: "Reel A.mp4"), cancel: IngestCancel()))
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations[backupDrive.id]?.videos?.rows["Reel A.mp4"]?.state, .verified)
        XCTAssertEqual(VideosIndex.unlistedReels(in: shoot.folder), [])
        counts = try XCTUnwrap(Backup.counts(of: shoot, destination: backupDrive))
        XCTAssertEqual([counts.total, counts.verified], [4, 4])
        XCTAssertEqual(state(shoot), .verified)
        XCTAssertEqual(backUp(shoot, library).alreadyThere, 4)
    }

    func testAReelDeletedBeforeAnyBackupIsNeverMissed() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        try trashed(try reel("Reel A.mp4", in: shoot))
        for _ in 0..<2 {
            let result = backUp(shoot, library)
            XCTAssertEqual(result.failed, [])
            XCTAssertEqual(result.filesTotal, 2)
            XCTAssertEqual(state(shoot), .verified)
        }
    }

    func testAReelCopiedAndThenDeletedIsReportedEvenWithNoBackupsJson() throws {
        let library = library(destinations: [("Backup Drive", backupDrive), ("Vault", vault)])
        let shoot = try photoshoot(in: library)
        let made = try reel("Reel A.mp4", in: shoot)
        XCTAssertEqual(backUp(shoot, library, to: 1).copied, 1)
        try trashed(made)
        for _ in 0..<2 { XCTAssertEqual(backUp(shoot, library, to: 0).failed.map(\.reason), [BackupWords.videoGone], "never dropped") }
        // As a photoshoot brought back from the Vault without its backup records is.
        try trashed(BackupIndex.url(in: shoot.folder))
        // Read again, as the app does: photoshoot.json is then what says the folder on the destination is its own.
        let back = Photoshoot(folder: shoot.folder, record: try XCTUnwrap(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))))
        for _ in 0..<3 {
            let result = backUp(back, library, to: 0)
            XCTAssertNil(result.problem)
            XCTAssertEqual(result.failed.map(\.reason), [BackupWords.videoGone])
            XCTAssertNotNil(VideosIndex.read(in: shoot.folder)["Reel A.mp4"])
        }
    }

    func testAStopDuringTheOriginalsLeavesAReelUnlisted() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        let made = try reel("Reel A.mp4", in: shoot)
        let cancel = IngestCancel()
        var s = backupSeams
        s.copy.beforeWrite = { _ in cancel.cancel() }
        XCTAssertTrue(Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, cancel: cancel, seams: s).stopped)
        XCTAssertEqual(VideosIndex.read(in: shoot.folder), [:])
        try trashed(made)
        for _ in 0..<2 { XCTAssertEqual(backUp(shoot, library).failed, []) }
        XCTAssertEqual(state(shoot), .verified)
    }

    func testAReelDeletedBeforeItsTurnInARunIsNotExpectedAndOneWhoseCopyBeganIs() throws {
        struct Broken: Error {}
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        let made = try reel("Reel A.mp4", in: shoot)
        var s = backupSeams
        var away = false
        s.copy.beforeWrite = { _ in
            guard !away else { return }
            away = true
            try self.trashed(made)
        }
        let result = backUp(shoot, library, seams: s)
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(result.copied, 2)
        XCTAssertEqual(state(shoot), .verified)
        XCTAssertEqual(VideosIndex.read(in: shoot.folder), [:])

        // Its copy began and broke off: from here on it may be there, so it is expected. The safe side.
        let second = try reel("Reel B.mp4", in: shoot)
        s.copy.beforeWrite = { _ in throw Broken() }
        XCTAssertEqual(backUp(shoot, library, seams: s).failed.map(\.name), ["Reel B.mp4"])
        XCTAssertNotNil(VideosIndex.read(in: shoot.folder)["Reel B.mp4"])
        try trashed(second)
        XCTAssertEqual(backUp(shoot, library).failed.map(\.reason), [BackupWords.videoGone])
    }

    func testAReelThatCannotBeListedIsNotCopiedByTheBackupNorTheVaultPassAndTheOriginalsAre() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let originals = try ingest(into: shoot)
        try reel("Reel A.mp4", in: shoot)
        let index = VideosIndex.url(in: shoot.folder), good = try Data(contentsOf: index)
        var newer = try XCTUnwrap(JSONFile.read(index))
        newer["version"] = 99
        let unwritable = try JSONSerialization.data(withJSONObject: newer)
        var s = backupSeams
        s.copy.beforeWrite = { _ in try unwritable.write(to: index) }
        func run(_ seams: BackupSeams) -> BackupResult {
            Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: seams, whole: true)
        }
        let result = run(s)
        XCTAssertEqual(result.failed.map(\.name), ["Reel A.mp4"])
        XCTAssertEqual(result.failed.first?.reason.hasPrefix(BackupWords.reelNotListed), true)
        XCTAssertEqual(result.copied, 2, "his originals are backed up all the same")
        let there = backupShoot(shoot, on: backupDrive)
        for path in originals { XCTAssertTrue(fm.fileExists(atPath: there.appending(path: "Originals/" + path).path)) }
        XCTAssertFalse(fm.fileExists(atPath: there.appending(path: "Videos/Reel A.mp4").path))
        try good.write(to: index)
        XCTAssertEqual(run(backupSeams).copied, 1)
        XCTAssertTrue(fm.fileExists(atPath: there.appending(path: "Videos/Reel A.mp4").path))
    }

    func testTheVaultPassLeavesAReelMadeDuringTheRunToTheNextOne() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        try reel("Reel A.mp4", in: shoot)
        var s = backupSeams
        var made = false
        s.copy.beforeWrite = { _ in
            guard !made else { return }
            made = true
            try self.reel("Late.mp4", in: shoot, seed: 12)
            try self.bytes(self.videos(shoot).appending(path: "His.mov"), count: 5_000, seed: 2)
        }
        func run(_ seams: BackupSeams) -> BackupResult {
            Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: seams, whole: true)
        }
        let first = run(s)
        XCTAssertEqual(first.copied, 3)
        XCTAssertEqual(first.folder?.copied.filter { $0.hasPrefix("Videos/") }, ["Videos/His.mov"], "his own is brought as it always was")
        XCTAssertNil(VideosIndex.read(in: shoot.folder)["Late.mp4"])
        XCTAssertFalse(fm.fileExists(atPath: backupShoot(shoot, on: backupDrive).appending(path: "Videos/Late.mp4").path), "never copied without a row")
        XCTAssertEqual(run(backupSeams).copied, 1)
        XCTAssertNotNil(VideosIndex.read(in: shoot.folder)["Late.mp4"])
    }

    func testAnotherFileUnderAReelsNameAndAnyVideoOfHisAreRegisteredAndReportedAsBefore() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let his = videos(shoot).appending(path: "Reel 2026-12-23 1430.mp4")
        try bytes(his, count: 30_000, seed: 3)
        let over = try reel("Reel B.mp4", in: shoot)
        try bytes(over, count: 41_000, seed: 12)
        XCTAssertEqual(VideosIndex.register(in: shoot.folder, photoshoot: shoot.record.id).registered, ["Reel 2026-12-23 1430.mp4", "Reel B.mp4"],
                       "a name says nothing of who made it")
        XCTAssertEqual(VideosIndex.unlistedReels(in: shoot.folder), [])
        try trashed(his)
        try trashed(over)
        for _ in 0..<2 { XCTAssertEqual(backUp(shoot, library).failed.map(\.reason), [BackupWords.videoGone, BackupWords.videoGone]) }
    }

    func testAnOlderVideosJsonReadsAsBeforeAndAnOlderWriteKeepsTheReelsNoted() throws {
        let shoot = root.appending(path: "Alpha 91 Shoot")
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha91/videos.json"), to: shoot.appending(path: VideosIndex.fileName))
        try bytes(shoot.appending(path: "Videos/New.mp4"), count: 3_000)
        XCTAssertEqual(VideosIndex.unlistedReels(in: shoot), [], "no reels are noted in it")
        XCTAssertEqual(VideosIndex.register(in: shoot, photoshoot: "p").registered, ["New.mp4"])
        XCTAssertEqual(Set(VideosIndex.read(in: shoot).keys), ["BTS.mov", "MVI_0001.MOV", "New.mp4"])

        // Rows are added as every version adds them: what is noted beside them stays, unknown keys in it too.
        let new = root.appending(path: "Reel Shoot")
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha-reel1/videos.json"), to: new.appending(path: VideosIndex.fileName))
        let before = try XCTUnwrap(JSONFile.read(VideosIndex.url(in: new))?[VideosIndex.madeKey] as? [String: Any])
        try VideosIndex.add(Array(VideosIndex.read(in: shoot).values), in: new, photoshoot: "p")
        try VideosIndex.noteMade(shoot.appending(path: "Videos/New.mp4"), as: "BTS.mov", in: new, photoshoot: "p")
        let after = try XCTUnwrap(JSONFile.read(VideosIndex.url(in: new))?[VideosIndex.madeKey] as? [String: Any])
        XCTAssertEqual(after as NSDictionary, before as NSDictionary, "and a name with a row is never noted")
    }

    func testNothingOnADestinationIsOverwrittenAndAChangedVideoKeepsTheEarlierCopy() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try bytes(videos(shoot).appending(path: "BTS.mov"), count: 30_000, seed: 3)
        try bytes(videos(shoot).appending(path: "Taken.mov"), count: 30_000, seed: 4)
        XCTAssertEqual(backUp(shoot, library).copied, 2)
        let backupDriveVideos = backupShoot(shoot, on: backupDrive).appending(path: "Videos")
        let earlier = try Data(contentsOf: backupDriveVideos.appending(path: "BTS.mov"))
        // Edited and saved again under the same name.
        try bytes(videos(shoot).appending(path: "BTS.mov"), count: 31_000, seed: 8)
        // Someone else's file under a name not yet backed up.
        try bytes(videos(shoot).appending(path: "New.mov"), count: 1_000, seed: 1)
        try Data("someone else's file".utf8).write(to: backupDriveVideos.appending(path: "New.mov"))
        let result = backUp(shoot, library)
        XCTAssertEqual(result.copied, 0)
        XCTAssertEqual(result.alreadyThere, 1)
        XCTAssertEqual(Set(result.failed.map(\.name)), ["BTS.mov", "New.mov"])
        XCTAssertEqual(try Data(contentsOf: backupDriveVideos.appending(path: "BTS.mov")), earlier, "the earlier copy is kept, never replaced")
        XCTAssertEqual(try Data(contentsOf: backupDriveVideos.appending(path: "New.mov")), Data("someone else's file".utf8), "left exactly as it was")
        XCTAssertEqual(PhotoshootRecord.read(shoot.folder.appending(path: PhotoshootRecord.fileName))?.backups.first?.state, .failed)
    }

    func testAVideoThatChangesWhileItIsCopiedIsNeverPlaced() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let clip = videos(shoot).appending(path: "BTS.mov")
        try bytes(clip, count: 3 << 20, seed: 3)
        var s = backupSeams
        var touched = false
        // Registered by the run first; then, mid-copy, bytes not read yet change: the recorded checksum no longer holds.
        s.copy.beforeWrite = { _ in
            guard !touched, let h = try? FileHandle(forWritingTo: clip) else { return }
            touched = true
            try? h.seek(toOffset: 2 << 20)
            try? h.write(contentsOf: Data([1, 2, 3]))
            try? h.close()
        }
        let result = backUp(shoot, library, seams: s)
        XCTAssertEqual(result.copied, 0)
        XCTAssertEqual(result.failed.map(\.name), ["BTS.mov"])
        XCTAssertFalse(fm.fileExists(atPath: backupShoot(shoot, on: backupDrive).appending(path: "Videos/BTS.mov").path), "nothing placed")
        XCTAssertEqual(BackupIndex.read(in: shoot.folder).destinations.values.first?.videos?.rows["BTS.mov"]?.state, .failed)
    }

    // MARK: Card import

    /// A card with two raw files and two clips.
    private func card() throws -> URL {
        let card = root.appending(path: "Card \(UUID().uuidString.prefix(4))", directoryHint: .isDirectory)
        for (n, name) in ["IMG_0001.CR2", "IMG_0002.CR2", "MVI_0001.MOV", "MVI_0002.mp4"].enumerated() {
            try bytes(card.appending(path: "DCIM/100TEST/\(name)"), count: 150_000 + n, seed: UInt8(n + 1))
        }
        return card
    }

    func testAClipOnTheCardIsTickedOnItsOwnLikeAPhoto() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let files = try XCTUnwrap(CardListing.read(try card(), shoot: shoot))
        let layout = CardLayout(files: files, grouping: .folder)
        let clip = try XCTUnwrap(layout.order.first { $0.name == "MVI_0001.MOV" })
        XCTAssertTrue(clip.isVideo)
        var ticks = CardTicks()
        ticks.click(clip, extending: false, order: layout.order)
        XCTAssertEqual(ticks.chosen(in: layout.order).map(\.lastPathComponent), ["MVI_0001.MOV"], "one clip, nothing else")
        ticks.click(clip, extending: false, order: layout.order)
        XCTAssertEqual(ticks.count, 0, "and unticked again")
        ticks.tickAll(layout.order)
        XCTAssertEqual(ticks.count, 4, "Tick All takes clips with the photos")
    }

    private func workbench(_ shoot: Photoshoot) -> URL { URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true) }

    func testCardClipsGoIntoTheWorkbenchVideosFolderAndOriginalsJsonAndPhotosStayInTheirDayFolders() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(result.copied.filter { $0.hasPrefix("Videos/") }.sorted(), ["Videos/MVI_0001.MOV", "Videos/MVI_0002.mp4"])
        XCTAssertEqual(result.copied.filter { !$0.hasPrefix("Videos/") }.count, 2, "the photos in their day folders")
        let benchVideos = workbench(shoot).appending(path: "Videos")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: benchVideos.path).sorted(), ["MVI_0001.MOV", "MVI_0002.mp4"], "flat, no day folders")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: videos(shoot).path), [], "never the photoshoot's own Videos folder (iCloud)")
        let clip = card.appending(path: "DCIM/100TEST/MVI_0001.MOV")
        let row = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder)["Videos/MVI_0001.MOV"])
        XCTAssertEqual(row.sha256, try Ingest.hash(clip), "checked against the card")
        XCTAssertEqual(row.source, Ingest.label(of: card))
        XCTAssertFalse(fm.isWritableFile(atPath: benchVideos.appending(path: "MVI_0001.MOV").path), "read-only, like an original")
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 4, "originals.json holds the clips, as before")
        XCTAssertEqual(VideosIndex.read(in: shoot.folder), [:], "videos.json is only for the Videos folder beside Finals")
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.rows["DCIM/100TEST/MVI_0001.MOV"]?.target, "Videos/MVI_0001.MOV")
        XCTAssertFalse(Originals.list(workbench(shoot).path).files.contains { $0.path.contains("/Videos/") }, "not in the grid")

        // The same card again: clips are marked and skipped, never copied twice.
        let marks = try XCTUnwrap(CardListing.read(card, shoot: shoot))
        XCTAssertEqual(marks.filter(\.isVideo).map(\.mark), [.alreadyHere, .alreadyHere])
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(again.copied, [])
        XCTAssertEqual(again.skipped.count, 4)
        // Backed up as originals, under Originals/Videos.
        XCTAssertEqual(backUp(shoot, library).copied, 4)
        XCTAssertTrue(fm.fileExists(atPath: backupShoot(shoot, on: backupDrive).appending(path: "Originals/Videos/MVI_0002.mp4").path))
    }

    func testAClipIngestedBeforeIntoADayFolderStaysThereIsNotCopiedAgainAndStillBacksUp() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        let clip = card.appending(path: "DCIM/100TEST/MVI_0001.MOV")
        // As combined pass C left it: in a capture-date folder of the RAW Workbench, recorded in originals.json.
        let old = workbench(shoot).appending(path: "2026-11-14/MVI_0001.MOV")
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: clip, to: old)
        let mtime = try XCTUnwrap(try fm.attributesOfItem(atPath: clip.path)[.modificationDate] as? Date)
        try OriginalsIndex.add([OriginalEntry(path: "2026-11-14/MVI_0001.MOV", size: 150_002, modified: mtime, captured: nil, bodySerial: nil,
                                              imageUniqueID: nil, fileNumber: 1, shutterCount: nil, sha256: try Ingest.hash(clip), ingested: .now,
                                              source: Ingest.label(of: card))], in: shoot.folder, photoshoot: shoot.record.id)
        let before = try Data(contentsOf: old)
        XCTAssertEqual(try XCTUnwrap(CardListing.read(card, shoot: shoot)).first { $0.name == "MVI_0001.MOV" }?.mark, .alreadyHere)
        let result = Ingest.run([clip], from: card, into: shoot)
        XCTAssertEqual(result.copied, [])
        XCTAssertEqual(result.skipped.map(\.reason), [PhotoshootIngestWords.alreadyHere])
        XCTAssertFalse(fm.fileExists(atPath: workbench(shoot).appending(path: "Videos/MVI_0001.MOV").path), "not copied into Videos")
        XCTAssertEqual(try Data(contentsOf: old), before, "left where it is, unchanged")
        XCTAssertEqual(backUp(shoot, library).copied, 1)
        XCTAssertTrue(fm.fileExists(atPath: backupShoot(shoot, on: backupDrive).appending(path: "Originals/2026-11-14/MVI_0001.MOV").path),
                      "backed up from its day folder, as before")
    }

    func testACardClipAlreadyInThePhotoshootsVideosFolderIsNotCopiedAgain() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        let clip = card.appending(path: "DCIM/100TEST/MVI_0002.mp4")
        try fm.copyItem(at: clip, to: videos(shoot).appending(path: "MVI_0002.mp4"))
        XCTAssertEqual(VideosIndex.register(in: shoot.folder, photoshoot: shoot.record.id).registered, ["MVI_0002.mp4"])
        let result = Ingest.run([clip], from: card, into: shoot)
        XCTAssertEqual(result.copied, [])
        XCTAssertEqual(result.skipped.map(\.reason), [PhotoshootIngestWords.alreadyHere])
        XCTAssertFalse(fm.fileExists(atPath: workbench(shoot).appending(path: "Videos/MVI_0002.mp4").path))
    }

    // MARK: Clean Up

    func testCleanUpNeverLooksInTheVideosFolder() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(into: shoot)
        try someVideos(in: shoot)
        XCTAssertNil(backUp(shoot, library).problem)
        library.reloadPhotoshoots()
        let ready = try XCTUnwrap(library.photoshoot(shoot.id))
        let before = try contents(videos(ready))
        var seams = CleanupSeams()
        seams.copy.discard = backupSeams.copy.discard
        seams.lightroomRunning = { false }
        seams.trash = { [trash] url in try FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        let plan = Cleanup.prepare(ready, to: library.places.backups[0], seams: seams)
        XCTAssertNil(plan.refused)
        XCTAssertTrue(plan.gatePassed)
        XCTAssertFalse(plan.raws.contains { $0.key.contains(VideosFolder.folderName) }, "no video is offered for the Trash")
        let result = Cleanup.clear(plan, shoot: ready, seams: seams)
        XCTAssertEqual(result.raws, 2)
        XCTAssertEqual(try contents(videos(ready)), before, "nothing in Videos is moved to the Trash")
        XCTAssertFalse((try fm.contentsOfDirectory(atPath: trash.path)).contains { $0.hasSuffix(".mov") || $0.hasSuffix(".mp4") })
    }

    // MARK: Stored data

    func testBackupsJsonKeepsTheVideosRowsThroughAnOriginalsOnlyWriteAndAnOlderFileGainsThemAdditively() throws {
        let shoot = root.appending(path: "Compat Shoot")
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha91/backups.json"), to: shoot.appending(path: BackupIndex.fileName))
        let read = BackupIndex.read(in: shoot)
        let d = try XCTUnwrap(read.destinations["backupDrive"])
        XCTAssertEqual(d.videos?.rows["BTS.mov"]?.state, .verified)
        XCTAssertEqual(d.videos?.path, "/Volumes/Backup Drive/Fixture Studio/Rooftops/Videos")
        // An originals-only write (what a LightTable from before the Videos folder writes) keeps every videos key.
        var originalsOnly = d
        originalsOnly.videos = nil
        try BackupIndex.write(originalsOnly, id: "backupDrive", in: shoot, photoshoot: "p")
        let after = try XCTUnwrap(JSONFile.read(shoot.appending(path: BackupIndex.fileName)))
        let videos = try XCTUnwrap(((after["destinations"] as? [String: Any])?["backupDrive"] as? [String: Any])?["videos"] as? [String: Any])
        XCTAssertEqual(videos["zzLater"] as? String, "kept")
        XCTAssertEqual(((videos["files"] as? [String: Any])?["BTS.mov"] as? [String: Any])?["zzLater"] as? String, "kept")
        XCTAssertEqual(BackupIndex.read(in: shoot).destinations["backupDrive"]?.videos, d.videos)

        let old = root.appending(path: "Alpha 51 Shoot")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha51/backups.json"), to: old.appending(path: BackupIndex.fileName))
        let oldRead = BackupIndex.read(in: old)
        XCTAssertTrue(oldRead.destinations.values.allSatisfy { $0.videos == nil }, "an alpha 51 file has no videos")
        var withVideos = try XCTUnwrap(oldRead.destinations.first)
        withVideos.value.videos = .init(path: "/backup drive/Videos", rows: ["A.mov": .init(state: .verified, size: 1, sha256: "ab", verified: nil, reason: nil)])
        try BackupIndex.write(withVideos.value, id: withVideos.key, in: old, photoshoot: oldRead.photoshoot)
        let reread = BackupIndex.read(in: old)
        XCTAssertEqual(reread.destinations[withVideos.key]?.rows, oldRead.destinations[withVideos.key]?.rows, "the originals' rows as they were")
        XCTAssertEqual(reread.destinations[withVideos.key]?.videos?.rows["A.mov"]?.sha256, "ab")
        XCTAssertEqual(JSONFile.read(old.appending(path: BackupIndex.fileName))?["version"] as? Int, 1, "still version 1")
    }
}
