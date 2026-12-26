//
//  AlphaFiftyFiveIngestTests.swift
//  LightTableTests
//
//  Alpha 55, group B: an originals.json that can't be read yet (still downloading from
//  iCloud, or not JSON) is never taken as "no originals": ingest copies nothing, backup backs up nothing, Clean Up
//  and Relink refuse, and the card's marks are not shown. Fake photoshoots and cards in a temporary folder of the
//  test's own; Clean Up's moves go to a stand-in Trash folder, and nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftyFiveIngestTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var backupDrive: URL!
    private var trash: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha55Ingest/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        backupDrive = root.appending(path: "Backup Drive")
        trash = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), trash!, backupDrive.appending(path: "Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        var d = places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        d.enabled = true
        places.updateBackup(d)
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func raw(_ url: URL, bytes: Int, seed: UInt8 = 7) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    }

    private func card(_ count: Int) throws -> (URL, [URL]) {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        let files = try (1...count).map { n in
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try raw(url, bytes: 200_000 + n, seed: UInt8(n))
            return url
        }
        return (card, files)
    }

    private func regular(_ folder: URL) -> [String] {
        (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter {
            !$0.hasSuffix(".DS_Store") && (try? fm.attributesOfItem(atPath: folder.appending(path: $0).path)[.type] as? FileAttributeType) == .typeRegular
        }.sorted()
    }

    private var seams: CleanupSeams {
        var s = CleanupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        s.lightroomRunning = { false }
        s.trash = { [trash] url in try FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    /// The two ways originals.json can be there and not read: still downloading (the dataless stand-in), or not JSON.
    private func spoil(_ index: URL, _ layout: String) throws {
        if layout == "dataless" { JSONFile.datalessProbe.pretend([index]) } else { try Data("{ not json".utf8).write(to: index) }
    }

    /// Ingest before any copy: with originals.json not readable, files already here and files deleted on purpose would
    /// all look new, so nothing is copied and the index is left as it was. A missing originals.json is a new photoshoot.
    func testIngestWithAnOriginalsIndexThatCanNotBeReadCopiesNothing() throws {
        let library = library()
        for layout in ["dataless", "unreadable"] {
            let shoot = try photoshoot("Ingest \(layout)", in: library)
            let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
            let (card1, first) = try card(2)
            XCTAssertEqual(Ingest.run(first, from: card1, into: shoot).copied.count, 2, "\(layout): a missing index is a new photoshoot")
            let index = shoot.folder.appending(path: OriginalsIndex.fileName)
            let before = try Data(contentsOf: index)
            let copiedBefore = regular(workbench)
            try spoil(index, layout)
            let spoilt = try Data(contentsOf: index)
            let (card2, files) = try card(3)
            let result = Ingest.run(files, from: card2, into: shoot)
            XCTAssertEqual(result.copied, [], layout)
            XCTAssertEqual(result.failed.map(\.reason), Array(repeating: OriginalsIndex.notReadyReason, count: 3), layout)
            XCTAssertEqual(regular(workbench), copiedBefore, "\(layout): nothing copied, no -2 duplicates")
            XCTAssertEqual(try Data(contentsOf: index), spoilt, "\(layout): originals.json left as it was")
            XCTAssertNil(CardListing.read(card2, shoot: shoot), "\(layout): the card shows no marks rather than everything new")
            XCTAssertNil(OriginalsIndex.readChecked(in: shoot.folder), layout)
            JSONFile.datalessProbe.download(index)
            if layout == "unreadable" { try before.write(to: index) }
            XCTAssertEqual(OriginalsIndex.readChecked(in: shoot.folder)?.count, 2, "\(layout): read again once it can be")
        }
    }

    /// Backup, Clean Up, Relink and Artemis's list refuse in one plain sentence; nothing is copied or moved, and a
    /// photoshoot whose index can't be read is never taken to be cleaned.
    func testBackupCleanUpAndRelinkRefuseWhileTheOriginalsIndexCanNotBeRead() throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let (card, files) = try card(3)
        XCTAssertEqual(Ingest.run(files, from: card, into: shoot).copied.count, 3)
        let d = library.places.backups[0]
        var backupSeams = BackupSeams()
        backupSeams.copy.discard = seams.copy.discard
        XCTAssertEqual(Backup.run(shoot, to: d, personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).copied, 3)
        library.reloadPhotoshoots()
        let current = try XCTUnwrap(library.photoshoot(shoot.id))
        let index = current.folder.appending(path: OriginalsIndex.fileName)
        let workbench = URL(fileURLWithPath: current.record.photoDumpPath, isDirectory: true)
        let before = regular(workbench), backupDriveBefore = regular(backupDrive)
        JSONFile.datalessProbe.pretend([index])

        let backup = Backup.run(current, to: d, personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams)
        XCTAssertEqual(backup.problem, OriginalsIndex.notReady("nothing was backed up"))
        XCTAssertEqual(backup.filesTotal, 0)
        XCTAssertEqual(Backup.status(of: current, destination: d), BackupWords.indexNotReady)
        let plan = Cleanup.prepare(current, to: d, seams: seams)
        XCTAssertEqual(plan.refused, OriginalsIndex.notReady("nothing was moved"))
        XCTAssertTrue(Cleanup.workbenchHasCopy(current), "not knowing what is there is never nothing there")
        XCTAssertFalse(Cleanup.alreadyCleaned(current))
        var report = RelinkReport(folder: backupDrive, total: 1, matched: 1)
        report.checked = ["x": "y"]
        XCTAssertEqual(Relink.apply(report, to: current), OriginalsIndex.notReady("nothing was changed"))
        XCTAssertEqual(regular(workbench), before, "nothing moved")
        XCTAssertEqual(regular(backupDrive), backupDriveBefore, "nothing copied")
        JSONFile.datalessProbe.download(index)
        XCTAssertNotEqual(Backup.status(of: current, destination: d), BackupWords.indexNotReady)
    }
}
