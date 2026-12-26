//
//  CombinedVideoTests.swift
//  LightTableTests
//
//  Combined pass, phase C: video clips on a card are offered, copied, checked,
//  indexed and backed up as opaque originals; the grid, previews and numbering warnings stay photos only, and Clean Up
//  never moves a clip to the Trash. Fake cards and drives under a unique temporary folder; nothing is deleted.
//

import XCTest

@MainActor
final class CombinedVideoTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCombinedVideo/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here.
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func plugIn(uuid: String = "VAULT-1") throws {
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: uuid, isLocal: true)
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        return library
    }

    private var seams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private var cleanupSeams: CleanupSeams {
        var s = CleanupSeams()
        s.lightroomRunning = { false }
        return s
    }

    /// A card with two raw files and a clip numbered past 9900 (a photo with that number would warn).
    private func card() throws -> URL {
        let card = root.appending(path: "Card \(UUID().uuidString.prefix(4))", directoryHint: .isDirectory)
        for (n, name) in ["IMG_0001.CR2", "IMG_0002.CR2", "MVI_9950.MOV"].enumerated() {
            let url = card.appending(path: "DCIM/100TEST/\(name)")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(150_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ n) }).write(to: url)
        }
        return card
    }

    private func shoot(in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Clips", kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    func testWhatCountsAsAVideoClip() {
        for name in ["a.mov", "A.MP4", "b.m4v", "c.MXF", "d.mts", "e.m2ts", "f.avi", "g.CRM", "h.braw", "i.mpg"] {
            XCTAssertTrue(Originals.isVideo(URL(fileURLWithPath: "/x/\(name)")), name)
            XCTAssertTrue(Originals.isIngestible(URL(fileURLWithPath: "/x/\(name)")), name)
        }
        for name in ["a.jpg", "b.CR3", "c.heic", "d.xmp", "e.wav", "f.txt", "g"] {
            XCTAssertFalse(Originals.isVideo(URL(fileURLWithPath: "/x/\(name)")), name)
        }
        XCTAssertFalse(Originals.isIngestible(URL(fileURLWithPath: "/x/notes.txt")))
        XCTAssertTrue(CardFile(url: URL(fileURLWithPath: "/c/MVI_1.MOV"), rel: "MVI_1.MOV", size: 1, modified: .now).isVideo)
    }

    func testAClipIsCopiedCheckedAndIndexedButTheGridAndWarningsStayPhotos() throws {
        let library = library()
        let shoot = try shoot(in: library)
        let card = try card()
        let clip = card.appending(path: "DCIM/100TEST/MVI_9950.MOV")
        let files = Ingest.candidates(in: card)
        XCTAssertEqual(files.map(\.lastPathComponent), ["IMG_0001.CR2", "IMG_0002.CR2", "MVI_9950.MOV"])
        let listed = try XCTUnwrap(CardListing.read(card, shoot: shoot))
        XCTAssertEqual(listed.filter(\.isVideo).map(\.name), ["MVI_9950.MOV"])

        let result = Ingest.run(files, from: card, into: shoot)
        XCTAssertEqual(result.failed, [])
        // The Videos folder pass: a clip lands in the RAW Workbench copy's Videos folder, not a day folder.
        let key = "Videos/MVI_9950.MOV"
        XCTAssertTrue(result.copied.contains(key), "the clip lands in the workbench's Videos folder: \(result.copied)")
        XCTAssertFalse(result.copied.contains { $0.hasSuffix(".MOV") && $0 != key }, "and in no day folder")
        let index = OriginalsIndex.read(in: shoot.folder)
        let row = try XCTUnwrap(index[key])
        XCTAssertEqual(row.sha256, try Ingest.hash(clip), "checked against the card")
        XCTAssertNil(row.captured, "no EXIF is read from a clip")
        XCTAssertEqual(index.count, 3)

        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath)
        XCTAssertEqual(Originals.list(shoot.record.photoDumpPath).files.map { Originals.key($0, in: workbench) }.filter { $0.hasSuffix(".MOV") }, [],
                       "the grid and previews list photos only")
        XCTAssertEqual(OriginalsIndex.numberingWarnings(index.values), [], "MVI_9950 is a clip's number, not a camera's photo count")
    }

    func testAClipIsBackedUpWithItsChecksumAndCleanUpLeavesIt() async throws {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let card = try card()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        let index = OriginalsIndex.read(in: shoot.folder)
        let clipKey = try XCTUnwrap(index.keys.first { $0.hasSuffix("MVI_9950.MOV") })

        XCTAssertNil(library.startBackup(shoot, seams: seams))
        await library.backupJob(for: shoot)?.finished()
        let originals = vault.appending(path: "Fixture Studio/Clips/Originals")
        XCTAssertEqual(try Ingest.hash(originals.appending(path: clipKey)), index[clipKey]?.sha256, "on the Vault, the same bytes")
        let rows = try XCTUnwrap(BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID]?.rows)
        XCTAssertEqual(rows[clipKey]?.state, .verified)
        XCTAssertEqual(rows[clipKey]?.sha256, index[clipKey]?.sha256)
        let d = try XCTUnwrap(library.places.backups.first { $0.id == PhotographyVault.destinationID })
        XCTAssertEqual(Backup.status(of: shoot, destination: d), "Backed up to Photography Vault")

        let started = await library.startCleanup(shoot, seams: cleanupSeams)
        XCTAssertNil(started)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        await job.finished()
        let plan = try XCTUnwrap(job.plan)
        XCTAssertEqual(plan.gatePassed, true)
        XCTAssertEqual(plan.raws.map(\.key).sorted(), index.keys.filter { !$0.hasSuffix(".MOV") }.sorted(), "only the photos are offered for the Trash")
        XCTAssertTrue(plan.problems.contains(CleanupWords.clipsKept(1)))
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.rows[clipKey]?.state, "left")
        XCTAssertTrue(fm.fileExists(atPath: URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: clipKey).path), "the clip is still there")
    }
}
