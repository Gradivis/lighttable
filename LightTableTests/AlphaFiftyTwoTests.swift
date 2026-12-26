//
//  AlphaFiftyTwoTests.swift
//  LightTableTests
//
//  Alpha 52: the RAW Workbench (the name, its local location, the line under the progress),
//  the Lightroom catalog folder inside the workbench, Clean Up RAW Workbench (the RAWs confirmed on Backup Drive by size
//  and SHA-256, XMPs and the catalog copied and verified, then, after one confirmation, the workbench copies moved to a
//  stand-in Trash), and the alpha 51 review's carry-over fixes. The workbench, Backup Drive and the Trash are temporary
//  folders; Lightroom running, offline and full are seams. Nothing is ever deleted: the temporary folders are left
//  for the job-end cleanup (moved to the Trash).
//

import XCTest
import LightTableKit

@MainActor
final class AlphaFiftyTwoTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private var backupDrive: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha52Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        backupDrive = root.appending(path: "Backup Drive")
        trash = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), trash!, backupDrive.appending(path: "Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here: the temporary folder is moved to the Trash at the end of the job.
    }

    // MARK: Fixtures

    private func library(enabled: Bool = true, destination: Bool = true, personaFolder: Bool = true) -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        if personaFolder { p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio")) }
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        if destination {
            var d = places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
            d.enabled = enabled
            places.updateBackup(d)
        }
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String = "Rooftops", in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func raw(_ url: URL, bytes: Int, seed: UInt8 = 7) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    }

    @discardableResult
    private func ingest(_ count: Int = 3, bytes: Int = 300_000, into shoot: Photoshoot) throws -> [String] {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...count {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try raw(url, bytes: bytes + n, seed: UInt8(n))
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

    private var seams: CleanupSeams {
        var s = CleanupSeams()
        s.copy.discard = backupSeams.copy.discard
        s.lightroomRunning = { false }
        s.trash = { [trash] url in try FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func workbench(_ shoot: Photoshoot) -> URL { URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true) }
    private func backupDriveShoot(_ shoot: Photoshoot) -> URL { backupDrive.appending(path: "Fixture Studio/\(shoot.folder.lastPathComponent)") }
    private func backupDriveOriginals(_ shoot: Photoshoot) -> URL { backupDriveShoot(shoot).appending(path: "Originals") }

    private func listing(_ folder: URL) -> [String] {
        (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter { !$0.hasSuffix(".DS_Store") }.sorted()
    }

    /// A photoshoot ingested and backed up, with an XMP beside the first two originals and a fake catalog.
    private func readyShoot(_ name: String = "Rooftops", xmps: Int = 2, catalog: Bool = true) throws -> (Library, Photoshoot, [String]) {
        let library = library()
        let shoot = try photoshoot(name, in: library)
        let copied = try ingest(into: shoot)
        XCTAssertEqual(Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).copied, 3)
        for path in copied.prefix(xmps) {
            let xmp = workbench(shoot).appending(path: ((path as NSString).deletingPathExtension) + ".xmp")
            try Data("<x:xmpmeta>\(path)</x:xmpmeta>".utf8).write(to: xmp)
        }
        if catalog {
            let folder = workbench(shoot).appending(path: "Catalogue/Lightroom")
            try raw(folder.appending(path: "Rooftops.lrcat"), bytes: 40_000, seed: 11)
            try raw(folder.appending(path: "Rooftops.lrcat-data/settings.db"), bytes: 900, seed: 12)
            try raw(folder.appending(path: "Rooftops Previews.lrdata/A/0001.lrprev"), bytes: 5_000, seed: 13)
        }
        library.reloadPhotoshoots()
        return (library, try XCTUnwrap(library.photoshoot(shoot.id)), copied)
    }

    private func sha(_ url: URL) throws -> String { try Ingest.hash(url) }

    // MARK: Neural slice 3f: the patch folder travels with its XMP

    /// The hidden patch folder beside the first original's XMP, with `ids.count` made-up patch files (bytes only).
    private func files3fPatches(_ shoot: Photoshoot, _ path: String, ids: [String]) throws -> URL {
        let xmp = workbench(shoot).appending(path: ((path as NSString).deletingPathExtension) + ".xmp")
        let folder = NeuralPatchStore.folder(for: xmp)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for (n, id) in ids.enumerated() { try Data("patch \(id) \(n)".utf8).write(to: folder.appendingPathComponent("\(id).png")) }
        return folder
    }

    private func files3fKey(_ path: String) -> String {
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(".\(stem)\(NeuralPatchStore.folderSuffix)")
    }

    private let files3fIDs = [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()].sorted()

    func testFiles3fCleanUpCopiesThePatchFolderThenTrashesItAfterItsXMP() throws {
        let (library, shoot, copied) = try readyShoot()
        let folder = try files3fPatches(shoot, copied[0], ids: files3fIDs)
        let key = files3fKey(copied[0])
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.gatePassed, plan.lines.joined(separator: " "))
        XCTAssertEqual(plan.xmps.count, 2)
        XCTAssertEqual(plan.xmpPatches.count, 1)
        let backupDriveFolder = backupDriveOriginals(shoot).appending(path: key)
        for id in files3fIDs {
            XCTAssertEqual(try Data(contentsOf: backupDriveFolder.appendingPathComponent("\(id).png")), try Data(contentsOf: folder.appendingPathComponent("\(id).png")))
        }
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.rows[key]?.kind, "patch")
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.rows[key]?.state, "verified")

        let result = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertEqual(result.patchFolders, 1, result.lines.joined(separator: " "))
        XCTAssertFalse(fm.fileExists(atPath: folder.path), "moved, with its XMP")
        let trashed = try XCTUnwrap(try fm.contentsOfDirectory(atPath: trash.path).first { $0.hasSuffix("-" + folder.lastPathComponent) })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.appending(path: trashed).path).sorted(), files3fIDs.map { "\($0).png" },
                       "in the Trash whole: nothing is ever deleted")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backupDriveFolder.path).sorted(), files3fIDs.map { "\($0).png" }, "the backup's copy stays")
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.rows[key]?.state, "trashed")
    }

    func testFiles3fNoPatchFolderMeansNoPatchRow() throws {
        let (library, shoot, _) = try readyShoot()
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.xmpPatches.isEmpty)
        _ = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertFalse(try XCTUnwrap(CleanupJournal.read(in: shoot.folder)).rows.values.contains { $0.kind == "patch" })
    }

    func testFiles3fAPatchFolderChangedAfterTheCheckIsLeftAndNothingIsLost() throws {
        let (library, shoot, copied) = try readyShoot()
        let folder = try files3fPatches(shoot, copied[0], ids: files3fIDs)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        let late = UUID().uuidString.lowercased()
        try Data("a later stroke".utf8).write(to: folder.appendingPathComponent("\(late).png"))
        let result = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertEqual(result.patchFolders, 0)
        XCTAssertTrue(result.problems.contains { $0.contains(CleanupWords.patchesChanged) })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), (files3fIDs + [late]).sorted().map { "\($0).png" })
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.rows[files3fKey(copied[0])]?.state, "left")
    }

    func testFiles3fPatchRowsRoundTripAndAnUnknownKindIsKeptAsAnOlderBuildWould() throws {
        let folder = try XCTUnwrap(trash).deletingLastPathComponent().appending(path: "files3f-journal-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha-neural3f/cleanup-run.json"), to: CleanupJournal.url(in: folder))
        var journal = try XCTUnwrap(CleanupJournal.read(in: folder))
        XCTAssertFalse(journal.newer)
        XCTAssertEqual(journal.rows["2026-06-25/.IMG_0001.lt-patches"], .init(kind: "patch", state: "trashed", size: 2048, sha256: "", reason: nil))
        journal.rows["2026-06-25/IMG_0009.future"] = .init(kind: "a-kind-from-later", state: "verified", size: 1, sha256: "", reason: nil)
        try CleanupJournal.write(journal, in: folder)
        let again = try XCTUnwrap(CleanupJournal.read(in: folder))
        XCTAssertEqual(again.rows, journal.rows, "every row, known kind or not, comes back as it was")
        XCTAssertEqual(again.cleanedAt, journal.cleanedAt)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [CleanupJournal.fileName], "same version: no .bak")
    }

    func testFiles3fBatchDeleteTrashesThePatchFolderAfterItsXMP() throws {
        let (_, shoot, copied) = try readyShoot()
        let folder = try files3fPatches(shoot, copied[0], ids: files3fIDs)
        let groups = BatchDelete.plan([shoot], flags: { _ in [copied[0]] }, picks: { _ in [] })
        let item = try XCTUnwrap(groups.first?.items.first)
        XCTAssertEqual(item.patchFolders.map(\.lastPathComponent), [folder.lastPathComponent])
        var order: [String] = []
        let outcome = BatchDelete.run(groups, excluding: [], protected: [backupDrive], trash: { [trash] url in
            order.append(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
        })
        XCTAssertEqual(outcome.patchFolders, 1, outcome.failures.map(\.reason).joined(separator: " "))
        let xmpAt = try XCTUnwrap(order.firstIndex { $0.lowercased().hasSuffix(".xmp") })
        let folderAt = try XCTUnwrap(order.firstIndex(of: folder.lastPathComponent))
        XCTAssertLessThan(xmpAt, folderAt, "the XMP goes first, so it never points at patches that went")
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let trashed = try XCTUnwrap(try fm.contentsOfDirectory(atPath: trash.path).first { $0.hasSuffix("-" + folder.lastPathComponent) })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.appending(path: trashed).path).sorted(), files3fIDs.map { "\($0).png" },
                       "in the Trash whole: nothing is ever deleted")
    }

    // MARK: A. The name

    func testEveryVisibleWordSaysRAWWorkbench() throws {
        let banned = try NSRegularExpression(pattern: #"\b(photo dump|working cop(y|ies))\b"#, options: [.caseInsensitive])
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
        var hits: [String] = []
        for folder in ["LightTable/Views", "LightTable/Model", "LightTable/App", "LightTable/Artemis"] {
            guard let files = fm.enumerator(at: repo.appending(path: folder), includingPropertiesForKeys: nil)?.allObjects as? [URL] else { continue }
            for file in files where file.pathExtension == "swift" {
                for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    let line = String(line)
                    for match in literal.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                        let string = (line as NSString).substring(with: match.range(at: 1))
                        if banned.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil { hits.append("\(file.lastPathComponent): \(string)") }
                    }
                }
            }
        }
        XCTAssertEqual(hits, [])
        XCTAssertEqual(RawWorkbench.name, "RAW Workbench")
        XCTAssertEqual(RawWorkbench.personaRow, "RAW Workbench folder")
        XCTAssertEqual(RawWorkbench.locationRow, "RAW Workbench location")
        let navigation = try String(contentsOf: repo.appending(path: "docs/NAVIGATION.md"), encoding: .utf8)
        XCTAssertFalse(navigation.localizedCaseInsensitiveContains("photo dump"), "the navigation map says RAW Workbench")
    }

    // MARK: B. The location

    func testTheLocationDefaultsToPicturesAndRefusesICloudAndNetworkFolders() throws {
        let home = root.appending(path: "Home", directoryHint: .isDirectory)
        XCTAssertEqual(RawWorkbench.defaultLocation(home: home).path, home.appending(path: "Pictures/RAW Workbench").path)
        let icloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/RAW")
        XCTAssertEqual(RawWorkbench.refusal(icloud, home: home, isNetwork: { _ in false }), RawWorkbench.iCloudRefusal)
        XCTAssertEqual(RawWorkbench.refusal(bench, home: home, isNetwork: { _ in true }), RawWorkbench.networkRefusal)
        XCTAssertNil(RawWorkbench.refusal(bench, home: home, isNetwork: { _ in false }))
        XCTAssertFalse(RawWorkbench.iCloudRefusal.isEmpty)
        XCTAssertFalse(RawWorkbench.networkRefusal.isEmpty)
        XCTAssertEqual(RawWorkbench.iCloudRefusal.filter { $0 == "." }.count, 1, "one plain sentence")
    }

    func testTheLocationIsKeptInPlacesJsonAndARefusedFolderLeavesTheOldOne() throws {
        let folder = root.appending(path: "Settings/location")
        let places = StoragePlaces(folder: folder)
        places.addBackup(name: "Backup Drive", root: FolderRef(backupDrive))
        XCTAssertNil(places.rawWorkbench)
        XCTAssertNil(places.setRawWorkbench(bench, isNetwork: { _ in false }))
        XCTAssertEqual(StoragePlaces(folder: folder).rawWorkbench?.path, bench.path)
        XCTAssertEqual(places.setRawWorkbench(bench, isNetwork: { _ in true }), RawWorkbench.networkRefusal)
        XCTAssertEqual(StoragePlaces(folder: folder).rawWorkbench?.path, bench.path, "a refused folder changes nothing")
        let json = try XCTUnwrap(JSONFile.read(places.url))
        XCTAssertEqual((json["rawWorkbenchLocation"] as? [String: Any])?["path"] as? String, bench.path)
        XCTAssertEqual((json["backups"] as? [Any])?.count, 1, "the rest of places.json kept")
    }

    func testPlacesJsonFromAlpha51ReadsWithNoLocationAndKeepsEverythingWhenWritten() throws {
        let folder = root.appending(path: "Settings/migrate")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha51/places.json"), to: folder.appending(path: "places.json"))
        let places = StoragePlaces(folder: folder)
        XCTAssertNil(places.rawWorkbench, "alpha 51 had no location")
        XCTAssertEqual(places.backups.first?.enabled, true)
        XCTAssertNil(places.setRawWorkbench(bench, isNetwork: { _ in false }))
        let again = StoragePlaces(folder: folder)
        XCTAssertEqual(again.rawWorkbench?.path, bench.path)
        XCTAssertEqual(again.backups.first?.name, "Backup Drive")
        XCTAssertEqual(JSONFile.read(folder.appending(path: "places.json"))?["version"] as? Int, 1, "additive, still version 1")
        let alpha52 = try XCTUnwrap(JSONFile.read(fixtures.appending(path: "alpha52/places.json")))
        XCTAssertNotNil(alpha52["rawWorkbenchLocation"])
    }

    func testAPersonaWithoutAFolderUsesTheLocationAndOneSetByHandIsKept() throws {
        let library = library(personaFolder: false)
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        XCTAssertTrue(RawWorkbench.needsSetUp(p, places: library.places), "no location, no folder: offer to set it")
        let empty = PhotoshootPlan.make(name: "Dunes", kind: .portfolio, persona: p, client: nil, places: library.places)
        XCTAssertEqual(empty.photoDump.state, .notSet)

        let location = root.appending(path: "Local/RAW Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: location, withIntermediateDirectories: true)
        XCTAssertNil(library.places.setRawWorkbench(location, isNetwork: { _ in false }))
        XCTAssertFalse(RawWorkbench.needsSetUp(p, places: library.places))
        XCTAssertEqual(RawWorkbench.personaFolder(p, in: location).path, location.appending(path: "Fixture Studio").path)
        let plan = PhotoshootPlan.make(name: "Dunes", kind: .portfolio, persona: p, client: nil, places: library.places)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.photoDump.folder?.path, location.appending(path: "Fixture Studio/Dunes").path)
        XCTAssertTrue(plan.creates.contains { $0.path == location.appending(path: "Fixture Studio").path }, "the persona's folder is made, one level")
        let (record, _) = try library.createPhotoshootWithGallery(plan)
        XCTAssertEqual(record.photoDumpPath, location.appending(path: "Fixture Studio/Dunes").path)
        XCTAssertTrue(PhotoshootPlan.isFolder(location.appending(path: "Fixture Studio/Dunes")))
        XCTAssertNil(library.personas.persona("fx-studio")?.photoDumpFolder, "the persona's own setting is never written by the default")

        let byHand = self.library()
        let q = try XCTUnwrap(byHand.personas.persona("fx-studio"))
        XCTAssertNil(byHand.places.setRawWorkbench(location, isNetwork: { _ in false }))
        let kept = PhotoshootPlan.make(name: "Dunes", kind: .portfolio, persona: q, client: nil, places: byHand.places)
        XCTAssertEqual(kept.photoDump.folder?.path, bench.appending(path: "Fixture Studio/Dunes").path, "a folder set by hand wins")
        XCTAssertFalse(RawWorkbench.needsSetUp(q, places: byHand.places))
    }

    // MARK: C. The line under the progress

    func testTheLineUnderTheProgressAndItsShortPath() throws {
        XCTAssertEqual(RawWorkbench.explainer,
                       "RAW Workbench: where this photoshoot's photos are edited from. The originals are backed up to the Photography Vault, and a copy is only ever removed by a command you choose to run, such as Delete, Batch delete, Clean Up or Remove the Files Too.")
        let home = root.appending(path: "Home", directoryHint: .isDirectory)
        XCTAssertEqual(RawWorkbench.shortPath(home.appending(path: "Pictures/RAW Workbench"), home: home), "Pictures/RAW Workbench")
        XCTAssertEqual(RawWorkbench.shortPath(URL(fileURLWithPath: "/Volumes/Fast/RAW Workbench"), home: home), "/Volumes/Fast/RAW Workbench")
        let library = library()
        let shoot = try photoshoot(in: library)
        XCTAssertEqual(RawWorkbench.folderToReveal(shoot, places: library.places)?.path, bench.appending(path: "Fixture Studio").path,
                       "without a location, the folder above this photoshoot's")
        XCTAssertNil(library.places.setRawWorkbench(bench, isNetwork: { _ in false }))
        XCTAssertEqual(RawWorkbench.folderToReveal(shoot, places: library.places)?.path, bench.path, "the location once set")
    }

    // MARK: D. The catalog folder in the workbench

    func testTheCatalogFolderIsMadeInTheWorkbenchAfterTheFirstIngestAndNeverInTheShootFolder() async throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places)
        XCTAssertFalse(plan.creates.contains { $0.lastPathComponent == "Catalogue" || $0.lastPathComponent == "Lightroom" })
        let shoot = try photoshoot(in: library)
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: "Catalogue").path), "nothing in the iCloud folder")
        let expected = workbench(shoot).appending(path: "Catalogue/Lightroom")
        XCTAssertEqual(LightroomCatalogue.folder(for: shoot)?.standardizedFileURL.path, expected.standardizedFileURL.path)
        XCTAssertFalse(PhotoshootPlan.isFolder(expected), "not yet: made when the first ingest completes")

        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        try raw(card.appending(path: "DCIM/IMG_0001.CR2"), bytes: 4000)
        let job = try XCTUnwrap(library.startIngest([card.appending(path: "DCIM/IMG_0001.CR2")], from: card, into: shoot))
        await job.finished()
        for _ in 0..<50 where !PhotoshootPlan.isFolder(expected) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(PhotoshootPlan.isFolder(expected))
        XCTAssertFalse(fm.fileExists(atPath: backupDrive.appending(path: "Fixture Studio/Rooftops/Catalogue").path), "never on Backup Drive")
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: "Catalogue").path))

        let other = try photoshoot("Second", in: library)
        XCTAssertNil(LightroomCatalogue.make(for: other))
        XCTAssertTrue(PhotoshootPlan.isFolder(workbench(other).appending(path: "Catalogue/Lightroom")), "Make the Catalogue Folder")
    }

    func testACatalogInTheWorkbenchIsOfferedAndTheOldICloudFolderIsStillRead() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        XCTAssertNil(LightroomCatalogue.make(for: shoot))
        try raw(workbench(shoot).appending(path: "Catalogue/Lightroom/Rooftops.lrcat"), bytes: 100)
        XCTAssertEqual(LightroomCatalogue.found(for: shoot).map(\.lastPathComponent), ["Rooftops.lrcat"])
        XCTAssertEqual(library.catalogueOffer(for: shoot, found: LightroomCatalogue.found(for: shoot))?.lastPathComponent, "Rooftops.lrcat")

        let old = try photoshoot("Older", in: library)
        try raw(LightroomCatalogue.folder(of: old.folder).appending(path: "Older.lrcat"), bytes: 100)
        XCTAssertEqual(LightroomCatalogue.found(for: old).map(\.lastPathComponent), ["Older.lrcat"], "alpha 51's place, read as a fallback")
    }

    func testXMPsAndTheCatalogNeverTripTheListingBackupRelinkOrBatchDelete() throws {
        let (library, shoot, copied) = try readyShoot()
        XCTAssertEqual(Originals.list(shoot.record.photoDumpPath).files.count, 3, "only the originals are listed")
        XCTAssertEqual(listing(backupDriveOriginals(shoot)).filter { !$0.hasSuffix(".CR2") && $0.contains(".") }, [], "the backup took originals only")
        XCTAssertEqual(Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).alreadyThere, 3)
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: backupDriveOriginals(shoot)))
        XCTAssertTrue(report.everythingMatches)
        XCTAssertEqual(report.extra, [])
        let flagged = copied[0]
        let groups = BatchDelete.plan([shoot], flags: { _ in [flagged] }, picks: { _ in [] })
        var moved: [String] = []
        _ = BatchDelete.run(groups, excluding: [], protected: [], trash: { url in moved.append(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: self.trash.appending(path: UUID().uuidString + url.lastPathComponent)) })
        XCTAssertEqual(Set(moved), [(flagged as NSString).lastPathComponent, (((flagged as NSString).lastPathComponent as NSString).deletingPathExtension) + ".xmp"])
        XCTAssertTrue(fm.fileExists(atPath: workbench(shoot).appending(path: "Catalogue/Lightroom/Rooftops.lrcat").path), "the catalog is not touched")
    }

    // MARK: E. Clean Up RAW Workbench

    func testCleanUpIsRefusedInOneSentenceEachAndTouchesNothing() async throws {
        let (library, shoot, _) = try readyShoot()
        let before = (listing(workbench(shoot)), listing(backupDrive))
        let d = library.places.backups
        XCTAssertEqual(Cleanup.refusal(shoot, destinations: [], seams: seams), CleanupWords.noDestination)
        var off = d[0]; off.enabled = false
        XCTAssertEqual(Cleanup.refusal(shoot, destinations: [off], seams: seams), CleanupWords.switchedOff("Backup Drive"))
        var gone = seams; gone.destinationPresent = { _ in false }
        XCTAssertEqual(Cleanup.refusal(shoot, destinations: d, seams: gone), CleanupWords.offline("Backup Drive"))
        var lightroom = seams; lightroom.lightroomRunning = { true }
        XCTAssertEqual(Cleanup.refusal(shoot, destinations: d, seams: lightroom), CleanupWords.lightroomOpen)
        XCTAssertTrue(CleanupWords.lightroomOpen.contains("Quit Lightroom, then try again"))
        XCTAssertNil(Cleanup.refusal(shoot, destinations: d, seams: seams))
        let plan = Cleanup.prepare(shoot, to: d[0], seams: lightroom)
        XCTAssertEqual(plan.refused, CleanupWords.lightroomOpen, "checked again by the job itself")
        for words in [CleanupWords.noDestination, CleanupWords.switchedOff("Backup Drive"), CleanupWords.offline("Backup Drive"), CleanupWords.lightroomOpen,
                      CleanupWords.relinked, CleanupWords.busy, CleanupWords.unsafe, CleanupWords.notBackedUp("Backup Drive")] {
            XCTAssertFalse(words.isEmpty)
        }
        // Busy: a backup running on it.
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        try ingest(1, bytes: 200_000, into: shoot)
        var slow = backupSeams
        slow.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(shoot, seams: slow))
        await Task.detached { reached.wait() }.value
        let started1 = await library.startCleanup(shoot, seams: seams)
        XCTAssertEqual(started1, CleanupWords.busy)
        gate.signal()
        await library.backupJob(for: shoot)?.finished()
        XCTAssertEqual(before.1.count + 1, listing(backupDrive).count, "only the backup's own new original")
        XCTAssertEqual(listing(workbench(shoot)).count, before.0.count + 1)
    }

    func testCleanUpRefusesAnUnsafePathAndARelinkedPhotoshootAndMakesNothing() async throws {
        let (library, shoot, copied) = try readyShoot()
        var escape = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder)[copied[0]])
        escape.path = "../Escaped.CR2"
        try OriginalsIndex.add([escape], in: shoot.folder, photoshoot: shoot.record.id)
        let before = listing(backupDrive)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertEqual(plan.refused, CleanupWords.unsafe)
        XCTAssertEqual(listing(backupDrive), before, "nothing made or copied")
        XCTAssertEqual(listing(trash), [])

        let (other, again, _) = try readyShoot("Second", xmps: 0, catalog: false)
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: again.folder), in: backupDriveOriginals(again)))
        XCTAssertNil(other.relink(again, with: report))
        let relinked = try XCTUnwrap(other.photoshoot(again.id))
        XCTAssertEqual(Cleanup.refusal(relinked, destinations: other.places.backups, seams: seams), CleanupWords.relinked)
        let started2 = await other.startCleanup(relinked, seams: seams)
        XCTAssertEqual(started2, CleanupWords.relinked)
    }

    func testARawMissingOrDifferentOnTheBackupDriveStopsEverythingAndMovesNothing() throws {
        let (library, shoot, copied) = try readyShoot()
        let changed = backupDriveOriginals(shoot).appending(path: copied[1])
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: changed.path)
        let handle = try FileHandle(forWritingTo: changed)
        try handle.seek(toOffset: 10)
        handle.write(Data([0, 1, 2, 3]))
        try handle.close()
        let workbenchBefore = listing(workbench(shoot)), backupDriveBefore = listing(backupDrive)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertFalse(plan.gatePassed)
        XCTAssertEqual(plan.different, [copied[1]])
        XCTAssertTrue(plan.lines.contains { $0.contains(copied[1]) }, "listed")
        XCTAssertEqual(listing(backupDrive), backupDriveBefore, "no XMP or catalog copied")
        let result = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertEqual(result.raws + result.xmps + result.catalog, 0)
        XCTAssertEqual(listing(workbench(shoot)), workbenchBefore)
        XCTAssertEqual(listing(trash), [])
    }

    func testCleanUpCopiesAndVerifiesThenAsksOnceThenMovesOnlyVerifiedFilesToTheTrash() throws {
        let (library, shoot, copied) = try readyShoot()
        XCTAssertNil(PhotoshootRecord.linkLightroomCatalog(workbench(shoot).appending(path: "Catalogue/Lightroom/Rooftops.lrcat").path, in: shoot.folder))
        library.reloadPhotoshoots()
        let linked = try XCTUnwrap(library.photoshoot(shoot.id))
        let d = library.places.backups[0]
        let workbenchBefore = listing(workbench(linked))
        let plan = Cleanup.prepare(linked, to: d, seams: seams)
        XCTAssertNil(plan.refused)
        XCTAssertTrue(plan.gatePassed)
        XCTAssertTrue(plan.catalogComplete)
        XCTAssertEqual(plan.raws.count, 3)
        XCTAssertEqual(plan.xmps.count, 2)
        XCTAssertEqual(plan.catalog.count, 3)
        XCTAssertEqual(listing(workbench(linked)), workbenchBefore, "nothing moved before the confirmation")
        XCTAssertEqual(listing(trash), [])
        // XMPs beside their originals on Backup Drive, and the catalog in Catalogue/Lightroom beside Originals.
        for path in copied.prefix(2) {
            let name = ((path as NSString).deletingPathExtension) + ".xmp"
            XCTAssertEqual(try sha(backupDriveOriginals(linked).appending(path: name)), try sha(workbench(linked).appending(path: name)))
        }
        let backupDriveCatalog = backupDriveShoot(linked).appending(path: "Catalogue/Lightroom")
        XCTAssertEqual(listing(backupDriveCatalog).filter { $0.contains(".lrcat") || $0.hasSuffix(".lrprev") || $0.hasSuffix(".db") }.sorted(),
                       ["Rooftops Previews.lrdata/A/0001.lrprev", "Rooftops.lrcat", "Rooftops.lrcat-data", "Rooftops.lrcat-data/settings.db"])
        XCTAssertEqual(try sha(backupDriveCatalog.appending(path: "Rooftops.lrcat")), try sha(workbench(linked).appending(path: "Catalogue/Lightroom/Rooftops.lrcat")))
        let bytes = plan.raws.reduce(0) { $0 + $1.size } + plan.xmps.reduce(0) { $0 + $1.size } + plan.catalog.reduce(0) { $0 + $1.size }
        XCTAssertEqual(plan.bytes, bytes)
        XCTAssertEqual(plan.confirmation, CleanupWords.confirmation(raws: 3, xmps: 2, catalog: true, bytes: bytes, destination: "Backup Drive", previews: true)) // review fix 10
        XCTAssertEqual(CleanupWords.confirmation(raws: 3, xmps: 2, catalog: true, bytes: 2_000_000_000, destination: "Backup Drive"),
                       "Move 3 RAW files, 2 XMPs and the Lightroom catalog (2 GB) from the RAW Workbench to the Trash? Everything is verified on Backup Drive.")

        let result = Cleanup.clear(plan, shoot: linked, seams: seams)
        XCTAssertEqual(result.raws, 3)
        XCTAssertEqual(result.xmps, 2)
        XCTAssertEqual(result.catalog, 3)
        XCTAssertEqual(result.left, [])
        XCTAssertEqual(result.problems, [])
        let left = listing(workbench(linked)).filter { (try? fm.attributesOfItem(atPath: workbench(linked).appending(path: $0).path)[.type] as? FileAttributeType) == .typeRegular }
        XCTAssertEqual(left, [], "every file went to the Trash; folders stay")
        XCTAssertTrue(PhotoshootPlan.isFolder(workbench(linked).appending(path: (copied[0] as NSString).deletingLastPathComponent)), "date folders stay")
        XCTAssertEqual(listing(trash).count, 8)
        for path in copied { XCTAssertTrue(fm.fileExists(atPath: backupDriveOriginals(linked).appending(path: path).path)) }
        library.reloadPhotoshoots()
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.lightroomCatalog, backupDriveCatalog.appending(path: "Rooftops.lrcat").path,
                       "the link follows the catalog to Backup Drive")
        XCTAssertTrue(result.lines.contains(CleanupWords.lightroomNote))

        let journal = try XCTUnwrap(CleanupJournal.read(in: linked.folder))
        XCTAssertEqual(journal.status, .finished)
        XCTAssertEqual(journal.rows[copied[0]]?.state, "trashed")
        XCTAssertEqual(journal.rows[copied[0]]?.kind, "raw")
        XCTAssertEqual(journal.rows["Catalogue/Lightroom/Rooftops.lrcat"]?.kind, "catalog")
        XCTAssertEqual(JSONFile.read(CleanupJournal.url(in: linked.folder))?["version"] as? Int, 1)
    }

    func testTheBackupsJsonFastPathHoldsOnlyWhileSizeAndTimeStillMatch() throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let hashed = Locked<[String]>([])
        var s = seams
        s.hashed = { url in hashed.mutate { $0.append(url.path) } }
        XCTAssertTrue(Cleanup.prepare(shoot, to: library.places.backups[0], seams: s).gatePassed)
        XCTAssertEqual(hashed.value.filter { $0.hasPrefix(backupDrive.path) }, [], "verified in backups.json and the same size and time: not read again")
        let touched = backupDriveOriginals(shoot).appending(path: copied[2])
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: touched.path)
        hashed.mutate { $0 = [] }
        XCTAssertTrue(Cleanup.prepare(shoot, to: library.places.backups[0], seams: s).gatePassed, "the bytes are still the same")
        XCTAssertEqual(hashed.value.filter { $0.hasPrefix(backupDrive.path) }, [touched.path], "read again once its time changed")
    }

    func testADifferentXMPAlreadyOnTheBackupDriveIsLeftAndNeitherIsMoved() throws {
        let (library, shoot, copied) = try readyShoot(catalog: false)
        let name = ((copied[0] as NSString).deletingPathExtension) + ".xmp"
        try Data("other settings".utf8).write(to: backupDriveOriginals(shoot).appending(path: name))
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.gatePassed)
        XCTAssertEqual(plan.xmps.count, 1, "only the XMP verified there")
        XCTAssertTrue(plan.problems.contains { $0.contains(name) })
        _ = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertEqual(try String(contentsOf: backupDriveOriginals(shoot).appending(path: name), encoding: .utf8), "other settings", "never overwritten")
        XCTAssertTrue(fm.fileExists(atPath: workbench(shoot).appending(path: name).path), "the workbench copy stays")
    }

    func testAFileChangedAfterTheCheckIsLeftInTheWorkbench() throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.gatePassed)
        let changed = workbench(shoot).appending(path: copied[0])
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: changed.path)
        let result = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertEqual(result.raws, 2)
        XCTAssertEqual(result.left, [copied[0]])
        XCTAssertTrue(fm.fileExists(atPath: changed.path))
        var open = seams; open.lightroomRunning = { true }
        XCTAssertEqual(Cleanup.clear(plan, shoot: shoot, seams: open).refused, CleanupWords.lightroomOpen, "checked again before anything moves")
    }

    func testStopIsResumableAndANewerJournalIsRefused() throws {
        let (library, shoot, _) = try readyShoot()
        let cancel = IngestCancel()
        let stopped = Cleanup.prepare(shoot, to: library.places.backups[0], cancel: cancel, seams: seams, progress: { _ in cancel.cancel() })
        XCTAssertTrue(stopped.stopped)
        XCTAssertFalse(stopped.gatePassed)
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.status, .stopped)
        let again = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(again.gatePassed)
        XCTAssertTrue(again.catalogComplete)
        XCTAssertEqual(again.xmps.count, 2)
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.status, .ready)

        try Data(#"{"version": 2, "photoshoot": "x"}"#.utf8).write(to: CleanupJournal.url(in: shoot.folder))
        let before = try Data(contentsOf: CleanupJournal.url(in: shoot.folder))
        XCTAssertEqual(Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams).refused, CleanupWords.newerJournal)
        XCTAssertEqual(try Data(contentsOf: CleanupJournal.url(in: shoot.folder)), before)
    }

    func testTheJobRunsOffTheMainThreadAndWaitsForTheConfirmation() async throws {
        let (library, shoot, _) = try readyShoot()
        let started3 = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(started3)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        XCTAssertTrue(job.running)
        let started4 = await library.startCleanup(shoot, seams: seams)
        XCTAssertEqual(started4, nil, "one job per photoshoot: the running one stays")
        XCTAssertTrue(library.cleanupJob(for: shoot) === job)
        await job.finished()
        XCTAssertTrue(job.awaitingConfirmation)
        XCTAssertEqual(listing(trash), [])
        job.confirm()
        await job.finished()
        XCTAssertEqual(job.result?.raws, 3)
        XCTAssertFalse(job.awaitingConfirmation)
        XCTAssertNotNil(library.cleanupNotice(for: shoot), "a summary line on the photoshoot")
        XCTAssertGreaterThan(job.bytesTotal, 0)
    }

    func testCancelAtTheConfirmationMovesNothing() async throws {
        let (library, shoot, _) = try readyShoot()
        let started5 = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(started5)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        await job.finished()
        job.cancelConfirmation()
        await job.finished()
        XCTAssertFalse(job.awaitingConfirmation)
        XCTAssertEqual(listing(trash), [])
        XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.status, .cancelled)
    }

    func testThePromptAfterFinalsIsOfferedOncePerSessionOnlyWithFinalsAndAWorkbenchCopy() throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        XCTAssertFalse(library.offersCleanup(shoot, finals: 0), "no finals yet")
        XCTAssertTrue(library.offersCleanup(shoot, finals: 2))
        library.dismissCleanupOffer(shoot)
        XCTAssertFalse(library.offersCleanup(shoot, finals: 2), "never nags")
        let (other, again, _) = try readyShoot("Second", xmps: 0, catalog: false)
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: again.folder), in: backupDriveOriginals(again)))
        XCTAssertNil(other.relink(again, with: report))
        XCTAssertFalse(other.offersCleanup(try XCTUnwrap(other.photoshoot(again.id)), finals: 2), "a relinked photoshoot has no workbench copy")
        XCTAssertEqual(CleanupWords.prompt, "Your finals are in. Clean up the RAW Workbench for this photoshoot?")
    }

    // MARK: F. Carry-over fixes from the alpha 51 review

    func testAQueuedBackupChecksItsClientAgainWhenItStarts() async throws {
        let library = library()
        let a = try photoshoot("First", in: library)
        let b = try photoshoot("Second", in: library)
        try ingest(1, into: a)
        try ingest(1, into: b)
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        var slow = backupSeams
        slow.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(a, seams: slow))
        await Task.detached { reached.wait() }.value
        XCTAssertEqual(library.startBackup(b, seams: backupSeams), BackupWords.waiting("Backup Drive"))
        let url = b.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["client"] = "nobody-known"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        library.reloadPhotoshoots()
        gate.signal()
        await library.backupJob(for: a)?.finished()
        await library.endedRefresh?.value  // Alpha 54: the queue is drained once the records are read again.
        XCTAssertNil(library.backupJob(for: try XCTUnwrap(library.photoshoot(b.id))), "never launched")
        XCTAssertEqual(library.backupNotice(for: b), BackupWords.clientUnknown)
        XCTAssertFalse(fm.fileExists(atPath: backupDrive.appending(path: "Fixture Studio/Second").path))
    }

    func testTheMadeFolderSentenceNeverHidesAFailureAndAFollowUpKeepsThePreviousNotice() async throws {
        var r = BackupResult(destination: "Backup Drive")
        r.madeFolder = BackupWords.madeFolder(backupDrive.appending(path: "Fixture Studio/X"), "Backup Drive")
        r.failed = [.init(name: "IMG_0001.CR2", reason: "it is not in the RAW Workbench")]
        let notice = try XCTUnwrap(Library.notice(r))
        XCTAssertTrue(notice.contains("Not backed up: 1"), notice)
        XCTAssertTrue(notice.contains(r.madeFolder!), notice)

        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(2, into: shoot)
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        var slow = backupSeams
        slow.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(shoot, seams: slow))
        await Task.detached { reached.wait() }.value
        let first = try XCTUnwrap(library.backupJob(for: shoot))
        try ingest(1, bytes: 400_000, into: shoot)
        XCTAssertEqual(library.startBackup(shoot, seams: backupSeams), BackupWords.again("Backup Drive"))
        gate.signal()
        await first.finished()
        let made = BackupWords.madeFolder(backupDriveShoot(shoot), "Backup Drive")
        XCTAssertEqual(library.backupNotice(for: shoot), made, "the first run's notice stays while the follow-up runs")
        await library.backupJob(for: shoot)?.finished()
        XCTAssertEqual(library.backupNotice(for: shoot), made, "a follow-up with nothing to say keeps it")
    }

    func testAWaitingNoticeGoesWhenTheDestinationIsSwitchedOff() async throws {
        let library = library()
        let a = try photoshoot("First", in: library)
        let b = try photoshoot("Second", in: library)
        try ingest(1, into: a)
        try ingest(1, into: b)
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        var slow = backupSeams
        slow.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(a, seams: slow))
        await Task.detached { reached.wait() }.value
        XCTAssertEqual(library.startBackup(b, seams: backupSeams), BackupWords.waiting("Backup Drive"))
        XCTAssertEqual(library.backupNotice(for: b), BackupWords.waiting("Backup Drive"))
        var d = library.places.backups[0]
        d.enabled = false
        library.places.updateBackup(d)
        XCTAssertNil(library.backupNotice(for: b), "no longer waiting for anything")
        gate.signal()
        await library.backupJob(for: a)?.finished()
        XCTAssertNil(library.backupNotice(for: b))
    }

    func testAFolderOfEmptyFoldersOrAnUnreadableOneIsNotAdopted() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        try ingest(1, into: shoot)
        let d = library.places.backups[0]
        let title = backupDriveShoot(shoot)
        try fm.createDirectory(at: title.appending(path: "Originals/2026-01-01"), withIntermediateDirectories: true)
        XCTAssertEqual(Backup.target(for: shoot, destination: d, personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).problem,
                       BackupWords.notOurs(title, "Backup Drive"), "empty folders someone made are not this photoshoot's")
        let other = try photoshoot("Locked", in: library)
        let locked = backupDriveShoot(other)
        try fm.createDirectory(at: locked, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        XCTAssertEqual(Backup.target(for: other, destination: d, personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).problem,
                       BackupWords.notOurs(locked, "Backup Drive"), "an unreadable folder is not empty")
        let third = try photoshoot("Empty", in: library)
        try fm.createDirectory(at: backupDriveShoot(third), withIntermediateDirectories: false)
        XCTAssertNil(Backup.target(for: third, destination: d, personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).problem,
                     "a truly empty folder is still used")
    }

    func testNewPhotoshootChecksTheDestinationsOffTheMainThread() async throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let onMain = Locked<[Bool]>([])
        let places = await PhotoshootPlan.checkDestinations(name: "Dunes", persona: p, client: nil, destinations: library.places.backups,
                                                            isFolder: { url in onMain.mutate { $0.append(Thread.isMainThread) }; return PhotoshootPlan.isFolder(url) })
        XCTAssertEqual(places.count, 1)
        XCTAssertEqual(places.first?.state, .willCreate)
        XCTAssertFalse(onMain.value.isEmpty)
        XCTAssertFalse(onMain.value.contains(true), "no destination check on the main thread")
        let plan = PhotoshootPlan.make(name: "Dunes", kind: .portfolio, persona: p, client: nil, places: library.places, destinations: places)
        XCTAssertEqual(plan.backups, places)
        XCTAssertEqual(plan.backups.first?.folder?.path, backupDrive.appending(path: "Fixture Studio/Dunes").path)
    }

    func testRelinkRefusesAChosenFolderThatIsItselfALinkToTheWorkbench() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let copied = try ingest(2, into: shoot)
        let link = root.appending(path: "Looks Like Backup Drive")
        try fm.createSymbolicLink(at: link, withDestinationURL: workbench(shoot))
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: link, excluding: workbench(shoot)))
        XCTAssertEqual(report.matched, 0)
        XCTAssertEqual(Set(report.unsafe), Set(copied), "the real path leads back into the workbench")
        XCTAssertFalse(report.everythingMatches)
    }

    // MARK: Compatibility

    func testTheUnversionedCleanupJournalReadsAsVersionOneAndIsKeptFirst() throws {
        let folder = root.appending(path: "Journal", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "noversion/cleanup-run.json"), to: CleanupJournal.url(in: folder))
        var journal = try XCTUnwrap(CleanupJournal.read(in: folder))
        XCTAssertFalse(journal.newer)
        XCTAssertFalse(journal.rows.isEmpty)
        let rows = journal.rows
        journal.status = .stopped
        try CleanupJournal.write(journal, in: folder)
        XCTAssertTrue(fm.fileExists(atPath: JSONFile.backupURL(CleanupJournal.url(in: folder), version: 1).path), "kept as v1 first")
        XCTAssertEqual(CleanupJournal.read(in: folder)?.rows, rows)
        XCTAssertEqual(JSONFile.read(CleanupJournal.url(in: folder))?["version"] as? Int, 1)
    }
}

/// A value shared with closures run on other threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

// MARK: - Review fixes (2026-11-17, "fix first"), each written failing first

extension AlphaFiftyTwoTests {
    private func regular(_ folder: URL) -> [String] {
        listing(folder).filter { (try? fm.attributesOfItem(atPath: folder.appending(path: $0).path)[.type] as? FileAttributeType) == .typeRegular }
    }

    // 1
    func testReviewEachMoveChecksTheBackupDriveCopyTheWorkbenchFileAndTheDestinationAgain() throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let d = library.places.backups[0]
        let plan = Cleanup.prepare(shoot, to: d, seams: seams)
        XCTAssertTrue(plan.gatePassed)
        // Backup Drive copy of the first: its time changed since the check.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000_000)], ofItemAtPath: backupDriveOriginals(shoot).appending(path: copied[0]).path)
        // The second: its backup drive copy is now the workbench file itself (a hard link; same size and time, same inode).
        let backupDriveTwo = backupDriveOriginals(shoot).appending(path: copied[1])
        try fm.moveItem(at: backupDriveTwo, to: trash.appending(path: "old-backupDrive-two"))
        try fm.linkItem(at: workbench(shoot).appending(path: copied[1]), to: backupDriveTwo)
        // The third: the workbench file was replaced by a copy (same size and time, another inode).
        let three = workbench(shoot).appending(path: copied[2])
        let mtime = try XCTUnwrap(fm.attributesOfItem(atPath: three.path)[.modificationDate] as? Date)
        try fm.moveItem(at: three, to: trash.appending(path: "old-three"))
        try fm.copyItem(at: trash.appending(path: "old-three"), to: three)
        try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: three.path)
        let given = Locked<[String]>([])
        var s = seams
        let moveToTrash = s.trash
        s.trash = { url in given.mutate { $0.append(url.lastPathComponent) }; try moveToTrash(url) }
        let result = Cleanup.clear(plan, shoot: shoot, seams: s)
        XCTAssertEqual(result.raws, 0)
        XCTAssertEqual(Set(result.left), Set(copied))
        XCTAssertEqual(given.value, [])

        let (other, again, _) = try readyShoot("Second", xmps: 0, catalog: false)
        let fresh = Cleanup.prepare(again, to: other.places.backups[0], seams: seams)
        var off = seams; off.destinationEnabled = { _ in false }
        XCTAssertEqual(Cleanup.clear(fresh, shoot: again, seams: off).raws, 0, "switched off since the check")
        var gone = seams; gone.destinationPresent = { _ in false }
        XCTAssertEqual(Cleanup.clear(fresh, shoot: again, seams: gone).raws, 0, "offline since the check")
        XCTAssertEqual(regular(workbench(again)).count, 3)
    }

    func testReviewAPreparedPlanExpiresAndIsCheckedAgain() async throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertFalse(plan.expired(now: plan.checkedAt.addingTimeInterval(60)))
        XCTAssertTrue(plan.expired(now: plan.checkedAt.addingTimeInterval(CleanupPlan.lifetime + 1)))
        XCTAssertEqual(Cleanup.clear(plan, shoot: shoot, seams: seams, now: plan.checkedAt.addingTimeInterval(CleanupPlan.lifetime + 1)).refused, CleanupWords.expired)
        XCTAssertEqual(regular(workbench(shoot)).count, 3)
        XCTAssertFalse(CleanupWords.expired.isEmpty)

        let started6 = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(started6)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        await job.finished()
        XCTAssertTrue(job.awaitingConfirmation)
        library.reloadPhotoshoots()
        XCTAssertFalse(job.awaitingConfirmation, "a reload expires the plan")
        XCTAssertTrue(job.expired)
        job.confirm()
        XCTAssertFalse(job.running, "an expired plan is never confirmed")
        let started7 = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(started7, "it is checked again instead")
        await library.cleanupJob(for: shoot)?.finished()
        XCTAssertEqual(library.cleanupJob(for: shoot)?.awaitingConfirmation, true)
        library.expireCleanupPlans()
        XCTAssertEqual(library.cleanupJob(for: shoot)?.awaitingConfirmation, false)
    }

    // 2
    func testReviewTheCatalogGoesWholeOrNotAtAllAgainstAFreshListing() throws {
        let (library, shoot, _) = try readyShoot()
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.catalogComplete)
        let catalog = workbench(shoot).appending(path: "Catalogue/Lightroom")
        try raw(catalog.appending(path: "Rooftops Previews.lrdata/B/0002.lrprev"), bytes: 300)
        let result = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertEqual(result.catalog, 0)
        XCTAssertTrue(result.problems.contains(CleanupWords.catalogChanged))
        XCTAssertEqual(regular(catalog).count, 4, "all of it left")
        XCTAssertEqual(result.raws, 3, "the rest still goes")

        let (other, again, _) = try readyShoot("Second")
        let second = Cleanup.prepare(again, to: other.places.backups[0], seams: seams)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 4_000_000)],
                             ofItemAtPath: workbench(again).appending(path: "Catalogue/Lightroom/Rooftops.lrcat-data/settings.db").path)
        XCTAssertEqual(Cleanup.clear(second, shoot: again, seams: seams).catalog, 0)
        XCTAssertEqual(regular(workbench(again).appending(path: "Catalogue/Lightroom")).count, 3)
    }

    func testReviewALockFileOrAnUnreadableFolderRefusesTheCatalogStep() throws {
        let (library, shoot, _) = try readyShoot()
        let catalog = workbench(shoot).appending(path: "Catalogue/Lightroom")
        try Data().write(to: catalog.appending(path: "Rooftops.lrcat.lock"))
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.gatePassed)
        XCTAssertFalse(plan.catalogComplete)
        XCTAssertTrue(plan.problems.contains(CleanupWords.catalogLocked))
        XCTAssertFalse(fm.fileExists(atPath: backupDriveShoot(shoot).appending(path: "Catalogue/Lightroom/Rooftops.lrcat").path), "nothing copied")
        XCTAssertEqual(Cleanup.clear(plan, shoot: shoot, seams: seams).catalog, 0)
        for name in ["Rooftops.lrcat-wal", "Rooftops.lrcat-shm", "Rooftops.lrcat-journal"] { XCTAssertTrue(Cleanup.isTransient(name), name) }
        XCTAssertFalse(Cleanup.isTransient("Rooftops.lrcat"))

        let (other, again, _) = try readyShoot("Second")
        let locked = workbench(again).appending(path: "Catalogue/Lightroom/Rooftops Previews.lrdata/A")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let unreadable = Cleanup.prepare(again, to: other.places.backups[0], seams: seams)
        XCTAssertFalse(unreadable.catalogComplete)
        XCTAssertTrue(unreadable.problems.contains(CleanupWords.catalogUnreadable))
    }

    // 3
    func testReviewALinkedCatalogFolderOrXMPIsNeverFollowed() throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let elsewhere = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try raw(elsewhere.appending(path: "Other.lrcat"), bytes: 800)
        try fm.createDirectory(at: workbench(shoot).appending(path: "Catalogue"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: workbench(shoot).appending(path: "Catalogue/Lightroom"), withDestinationURL: elsewhere)
        let outside = root.appending(path: "outside.xmp")
        try Data("not ours".utf8).write(to: outside)
        try fm.createSymbolicLink(at: workbench(shoot).appending(path: ((copied[0] as NSString).deletingPathExtension) + ".xmp"), withDestinationURL: outside)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.gatePassed)
        XCTAssertFalse(plan.catalogComplete)
        XCTAssertEqual(plan.xmps, [])
        XCTAssertTrue(plan.problems.contains(CleanupWords.catalogLinked))
        XCTAssertFalse(fm.fileExists(atPath: backupDriveShoot(shoot).appending(path: "Catalogue").path), "nothing copied")
        _ = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertTrue(fm.fileExists(atPath: elsewhere.appending(path: "Other.lrcat").path))
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertFalse(listing(trash).contains { $0.contains("Other.lrcat") || $0.contains(".xmp") })
    }

    // 4
    func testReviewARawAndJpegPairShareOneXMPCountedAndMovedOnce() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "PairCard", directoryHint: .isDirectory)
        try raw(card.appending(path: "DCIM/IMG_0001.CR3"), bytes: 200_000, seed: 1)
        try raw(card.appending(path: "DCIM/IMG_0001.JPG"), bytes: 90_000, seed: 2)
        let copied = Ingest.run([card.appending(path: "DCIM/IMG_0001.CR3"), card.appending(path: "DCIM/IMG_0001.JPG")], from: card, into: shoot).copied
        XCTAssertEqual(copied.count, 2)
        XCTAssertEqual(Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).copied, 2)
        let xmp = workbench(shoot).appending(path: ((copied[0] as NSString).deletingLastPathComponent as NSString).appendingPathComponent("IMG_0001.xmp"))
        try Data("<x:xmpmeta/>".utf8).write(to: xmp)
        library.reloadPhotoshoots()
        let ready = try XCTUnwrap(library.photoshoot(shoot.id))
        let plan = Cleanup.prepare(ready, to: library.places.backups[0], seams: seams)
        XCTAssertEqual(plan.xmps.count, 1)
        XCTAssertEqual(plan.bytes, 200_000 + 90_000 + 12)
        XCTAssertTrue(plan.confirmation.hasPrefix("Move 2 RAW files and 1 XMP ("), plan.confirmation)
        let result = Cleanup.clear(plan, shoot: ready, seams: seams)
        XCTAssertEqual(result.xmps, 1)
        XCTAssertEqual(result.problems, [])
        XCTAssertEqual(listing(trash).count, 3)
    }

    /// Alpha 72: SidecarWriter's `.bak` and hidden `.tmp` / `kept` files are never copied to Backup Drive, go to the Trash
    /// with their XMP, and one changed since the check is left; a stranger's `.bak` (no XMP of that name) is never touched.
    func testAnXMPsWriterFilesAreNotCopiedAndGoToTheTrashWithItUnlessChanged() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "WriterCard", directoryHint: .isDirectory)
        try raw(card.appending(path: "DCIM/IMG_0001.CR3"), bytes: 200_000, seed: 1)
        let copied = Ingest.run([card.appending(path: "DCIM/IMG_0001.CR3")], from: card, into: shoot).copied
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(Backup.run(shoot, to: library.places.backups[0], personaFolder: "Fixture Studio", clientFolder: nil, seams: backupSeams).copied, 1)
        let dir = workbench(shoot).appending(path: (copied[0] as NSString).deletingLastPathComponent)
        let xmp = dir.appending(path: "IMG_0001.xmp")
        let bak = dir.appending(path: "IMG_0001.xmp.bak")
        let tmp = dir.appending(path: ".IMG_0001.xmp-lighttable-ab12cd34.tmp")
        let kept = dir.appending(path: ".IMG_0001.xmp-lighttable-kept-ab12cd34")
        let stranger = dir.appending(path: "Other.xmp.bak")
        for url in [xmp, bak, tmp, kept, stranger] { try Data("<x:xmpmeta/>".utf8).write(to: url) }
        library.reloadPhotoshoots()
        let ready = try XCTUnwrap(library.photoshoot(shoot.id))
        let plan = Cleanup.prepare(ready, to: library.places.backups[0], seams: seams)
        XCTAssertEqual(plan.xmps.count, 1)
        XCTAssertEqual(plan.bytes, 200_000 + 12, "the writer's files are not counted or copied")
        XCTAssertTrue(plan.confirmation.hasPrefix("Move 1 RAW file and 1 XMP ("), plan.confirmation)
        XCTAssertEqual(listing(backupDriveOriginals(ready)).filter { $0.contains(".bak") || $0.contains(".tmp") || $0.contains("kept") }, [])
        // Changed after the check: left where it is.
        try Data("<x:xmpmeta>changed</x:xmpmeta>".utf8).write(to: bak)
        let result = Cleanup.clear(plan, shoot: ready, seams: seams)
        XCTAssertEqual(result.xmps, 1)
        XCTAssertEqual(result.problems, [])
        XCTAssertFalse(fm.fileExists(atPath: xmp.path))
        XCTAssertFalse(fm.fileExists(atPath: tmp.path))
        XCTAssertFalse(fm.fileExists(atPath: kept.path))
        XCTAssertTrue(fm.fileExists(atPath: bak.path), "changed since the check")
        XCTAssertTrue(fm.fileExists(atPath: stranger.path), "no XMP of that name: not touched")
        XCTAssertEqual(listing(trash).count, 4, "the RAW, the XMP, the .tmp and the kept file")
    }

    // 5
    func testReviewCloudFoldersAreRefusedForEveryRAWWorkbenchRowAndHandSetOnesAreKept() throws {
        let home = root.appending(path: "Home", directoryHint: .isDirectory)
        XCTAssertEqual(RawWorkbench.refusal(home.appending(path: "Library/CloudStorage/Dropbox/RAW"), home: home, isNetwork: { _ in false }, isUbiquitous: { _ in false }),
                       RawWorkbench.iCloudRefusal)
        XCTAssertEqual(RawWorkbench.refusal(home.appending(path: "Documents/RAW"), home: home, isNetwork: { _ in false },
                                            isUbiquitous: { $0.lastPathComponent == "Documents" }), RawWorkbench.iCloudRefusal,
                       "Desktop & Documents in iCloud")
        XCTAssertNil(RawWorkbench.refusal(home.appending(path: "Documents/RAW"), home: home, isNetwork: { _ in false }, isUbiquitous: { _ in false }))

        let places = StoragePlaces(folder: root.appending(path: "Settings/clients"))
        XCTAssertNil(places.setPhotoDumpClientsFolder(bench.appending(path: "Clients"), isNetwork: { _ in false }, isUbiquitous: { _ in false }))
        XCTAssertEqual(places.setPhotoDumpClientsFolder(finals, isNetwork: { _ in false }, isUbiquitous: { _ in true }), RawWorkbench.iCloudRefusal)
        XCTAssertEqual(places.photoDumpClientsFolder?.path, bench.appending(path: "Clients").path, "a refused folder changes nothing")
        let library = library()
        XCTAssertEqual(library.personas.persona("fx-studio")?.photoDumpFolder?.path, bench.appending(path: "Fixture Studio").path, "a folder already set is kept")
    }

    // 6
    func testReviewWhileACleanupIsActiveNothingElseTouchesThatWorkbench() async throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let started8 = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(started8)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        XCTAssertTrue(library.cleanupActive(for: shoot), "from the check")
        await job.finished()
        XCTAssertTrue(library.cleanupActive(for: shoot), "and while the confirmation waits")
        let card = root.appending(path: "BusyCard", directoryHint: .isDirectory)
        try raw(card.appending(path: "IMG_0900.CR2"), bytes: 1000)
        XCTAssertNil(library.startIngest([card.appending(path: "IMG_0900.CR2")], from: card, into: shoot))
        XCTAssertEqual(library.ingestRefusal, CleanupWords.inProgress)
        guard case let .refused(why) = await library.resumeIngest(shoot) else { return XCTFail("resume refused") }
        XCTAssertEqual(why, CleanupWords.inProgress)
        XCTAssertEqual(library.startBackup(shoot, seams: backupSeams), CleanupWords.inProgress)
        let report = try XCTUnwrap(Relink.check(OriginalsIndex.read(in: shoot.folder), in: backupDriveOriginals(shoot)))
        XCTAssertEqual(library.relink(shoot, with: report), CleanupWords.inProgress)
        let groups = BatchDelete.plan([shoot], flags: { _ in [copied[0]] }, picks: { _ in [] })
        let outcome = await library.runBatchDelete(groups, excluding: [], trash: { _ in XCTFail("nothing moves") })
        XCTAssertEqual(outcome.moved, 0)
        XCTAssertEqual(outcome.failures.first?.reason, CleanupWords.inProgress)
        let started9 = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(started9, "the same job, not a second")
        XCTAssertTrue(library.cleanupJob(for: shoot) === job)
        // Another photoshoot naming the same RAW Workbench folder.
        let twin = try photoshoot("Twin", in: library)
        let twinRecord = twin.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(twinRecord))
        json["photoDumpPath"] = shoot.record.photoDumpPath
        try JSONSerialization.data(withJSONObject: json).write(to: twinRecord)
        library.reloadPhotoshoots()
        let started10 = try await library.startCleanup(XCTUnwrap(library.photoshoot(twin.id)), seams: seams)
        XCTAssertEqual(started10, CleanupWords.sharedWorkbench)
        job.cancelConfirmation()
        await job.finished()
        XCTAssertFalse(library.cleanupActive(for: shoot))
        let started11 = try await library.startCleanup(XCTUnwrap(library.photoshoot(shoot.id)), seams: seams)
        XCTAssertEqual(started11, CleanupWords.sharedWorkbench,
                       "refused while another photoshoot uses the same folder")
    }

    func testReviewAWorkbenchThatIsARootOrOnTheBackupDriveIsRefused() async throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        let record = shoot.folder.appending(path: PhotoshootRecord.fileName)
        func point(_ path: String) throws -> Photoshoot {
            var json = try XCTUnwrap(JSONFile.read(record))
            json["photoDumpPath"] = path
            try JSONSerialization.data(withJSONObject: json).write(to: record)
            library.reloadPhotoshoots()
            return try XCTUnwrap(library.photoshoot(shoot.id))
        }
        let started12 = try await library.startCleanup(point(bench.appending(path: "Fixture Studio").path), seams: seams)
        XCTAssertEqual(started12, CleanupWords.workbenchIsRoot)
        XCTAssertNil(library.places.setRawWorkbench(bench, isNetwork: { _ in false }))
        let started13 = try await library.startCleanup(point(bench.path), seams: seams)
        XCTAssertEqual(started13, CleanupWords.workbenchIsRoot)
        let started14 = try await library.startCleanup(point(backupDriveShoot(shoot).path), seams: seams)
        XCTAssertEqual(started14, CleanupWords.workbenchOnDestination)
        XCTAssertNil(library.cleanupJob(for: shoot))
    }

    // 7
    func testReviewTheJournalSaysClearingBeforeTheFirstMoveAndEachMoveAsItHappens() throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        let seen = Locked<[String]>([])
        var s = seams
        let moveToTrash = s.trash
        s.trash = { [folder = shoot.folder] url in
            let journal = CleanupJournal.read(in: folder)
            let trashed = copied.filter { journal?.rows[$0]?.state == "trashed" }.count
            seen.mutate { $0.append("\(journal?.status.rawValue ?? "none") \(trashed)") }
            try moveToTrash(url)
        }
        XCTAssertEqual(Cleanup.clear(plan, shoot: shoot, seams: s).raws, 3)
        XCTAssertEqual(seen.value, ["clearing 0", "clearing 1", "clearing 2"])
    }

    // 8
    func testReviewTheConfirmationHasNoReturnShortcut() throws {
        let source = try String(contentsOf: repo.appending(path: "LightTable/Views/CleanupSheet.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains(".defaultAction"), "Return does nothing in the sheet")
        XCTAssertFalse(source.contains(".alert("), "the confirmation is in the sheet, not an alert whose default button the system picks")
        let move = try XCTUnwrap(source.range(of: "CleanupWords.moveButton"))
        XCTAssertFalse(source[move.upperBound...].prefix(200).contains("keyboardShortcut"), "the destructive button has no shortcut")
    }

    // 9
    func testReviewTheFinalsPromptIsNotOfferedOnceTheWorkbenchIsCleaned() throws {
        let (library, shoot, _) = try readyShoot()
        XCTAssertFalse(Cleanup.alreadyCleaned(shoot))
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        _ = Cleanup.clear(plan, shoot: shoot, seams: seams)
        XCTAssertNotNil(CleanupJournal.read(in: shoot.folder)?.cleanedAt)
        XCTAssertTrue(Cleanup.alreadyCleaned(shoot))
        XCTAssertFalse(library.offersCleanup(shoot, finals: 2, cleaned: true))
        XCTAssertTrue(library.offersCleanup(shoot, finals: 2, cleaned: false))
    }

    // 10
    func testReviewPreviewsAreCheckedBySizeAndTimeAndTheRestBySHA256() throws {
        let (library, shoot, _) = try readyShoot()
        let opened = Locked<[String]>([])
        let hashed = Locked<[String]>([])
        var s = seams
        s.copy.opened = { url in opened.mutate { $0.append(url.lastPathComponent) } }
        s.hashed = { url in hashed.mutate { $0.append(url.lastPathComponent) } }
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: s)
        XCTAssertTrue(plan.catalogComplete)
        XCTAssertTrue(opened.value.contains("Rooftops.lrcat"))
        XCTAssertTrue(opened.value.contains("settings.db"))
        XCTAssertFalse(opened.value.contains("0001.lrprev"), "a preview is copied without its checksum")
        XCTAssertFalse(hashed.value.contains("0001.lrprev"))
        let copy = backupDriveShoot(shoot).appending(path: "Catalogue/Lightroom/Rooftops Previews.lrdata/A/0001.lrprev")
        let original = workbench(shoot).appending(path: "Catalogue/Lightroom/Rooftops Previews.lrdata/A/0001.lrprev")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))
        XCTAssertEqual(try fm.attributesOfItem(atPath: copy.path)[.modificationDate] as? Date, try fm.attributesOfItem(atPath: original.path)[.modificationDate] as? Date)
        XCTAssertTrue(plan.previews)
        XCTAssertTrue(plan.confirmation.contains("previews checked by size"), plan.confirmation)
        XCTAssertFalse(CleanupWords.confirmation(raws: 1, xmps: 0, catalog: true, bytes: 1).contains("previews"))
        // Already there with the same size and time: counted, not read.
        opened.mutate { $0 = [] }
        XCTAssertTrue(Cleanup.prepare(shoot, to: library.places.backups[0], seams: s).catalogComplete)
        XCTAssertFalse(opened.value.contains("0001.lrprev"))
    }
}

// MARK: - Review fixes 2 (2026-11-17), each written failing first

extension AlphaFiftyTwoTests {
    private func wait(_ semaphore: DispatchSemaphore) async -> Bool {
        await Task.detached { semaphore.wait(timeout: .now() + 20) == .success }.value
    }

    private func pointWorkbench(of shoot: Photoshoot, at path: String, in library: Library) throws {
        let record = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(record))
        json["photoDumpPath"] = path
        try JSONSerialization.data(withJSONObject: json).write(to: record)
        library.reloadPhotoshoots()
    }

    /// A backup of `shoot` holding Backup Drive until `gate` is signalled.
    private func holdTheBackupDrive(_ shoot: Photoshoot, in library: Library) async throws -> (BackupJob, DispatchSemaphore) {
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let once = CallCount()
        var slow = backupSeams
        slow.copy.beforeWrite = { _ in if once.count == 0 { once.add(); reached.signal(); gate.wait() } }
        XCTAssertNil(library.startBackup(shoot, seams: slow))
        let job = try XCTUnwrap(library.backupJob(for: shoot))
        let ok = await wait(reached)
        XCTAssertTrue(ok, "the backup reached its first write")
        return (job, gate)
    }

    // (a)
    func testReview2ACleanUpIsRefusedWhileThePhotoshootWaitsForItsBackup() async throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        let other = try photoshoot("Other", in: library)
        try ingest(1, bytes: 200_000, into: other)
        let (running, gate) = try await holdTheBackupDrive(other, in: library)
        XCTAssertEqual(library.startBackup(shoot, seams: backupSeams), BackupWords.waiting("Backup Drive"))
        let refusal = await library.startCleanup(shoot, seams: seams)
        XCTAssertEqual(refusal, CleanupWords.backupQueued)
        XCTAssertEqual(CleanupWords.backupQueued.filter { $0 == "." }.count, 1, "one plain sentence")
        XCTAssertNil(library.cleanupJob(for: shoot))
        gate.signal()
        await running.finished()
        await library.endedRefresh?.value  // Alpha 54: the queue is drained once the records are read again.
        let queued = try XCTUnwrap(library.backupJob(for: shoot), "the queued backup still starts")
        await queued.finished()
        await library.cleanupJob(for: shoot)?.finished()
    }

    // (a)
    func testReview2AQueuedBackupWaitsOutACleanUpOnItsWorkbenchThenStarts() async throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        let other = try photoshoot("Other", in: library)
        try ingest(1, bytes: 200_000, into: other)
        let twin = try photoshoot("Twin", in: library)
        try ingest(1, bytes: 200_000, into: twin)
        let (running, gate) = try await holdTheBackupDrive(other, in: library)
        XCTAssertEqual(library.startBackup(try XCTUnwrap(library.photoshoot(twin.id)), seams: backupSeams), BackupWords.waiting("Backup Drive"))
        // A clean-up of the first photoshoot, held in its check.
        let checking = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        let first = CallCount()
        var s = seams
        s.lightroomRunning = { if first.count == 0 { first.add(); checking.signal(); held.wait() }; return false }
        let started = await library.startCleanup(shoot, seams: s)
        XCTAssertNil(started)
        let job = try XCTUnwrap(library.cleanupJob(for: shoot))
        let inCheck = await wait(checking)
        XCTAssertTrue(inCheck)
        // The twin's record now names the same RAW Workbench folder (changed on another Mac, say).
        try pointWorkbench(of: twin, at: shoot.record.photoDumpPath, in: library)
        XCTAssertTrue(library.cleanupActive(for: try XCTUnwrap(library.photoshoot(twin.id))))
        gate.signal()
        await running.finished()
        XCTAssertNil(library.backupJob(for: twin), "kept in the queue while the clean-up checks")
        held.signal()
        await job.finished()
        XCTAssertTrue(job.awaitingConfirmation)
        XCTAssertNil(library.backupJob(for: twin), "and while its confirmation waits")
        job.cancelConfirmation()
        await library.endedRefresh?.value  // Alpha 54: released once the records are read again, off the main thread.
        let resumed = try XCTUnwrap(library.backupJob(for: twin), "started once the clean-up ended: nothing lost")
        await resumed.finished()
    }

    // (b)
    func testReview2TheCatalogIsListedAndLightroomCheckedAgainJustBeforeItsFirstMove() throws {
        let (library, shoot, _) = try readyShoot(xmps: 0)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertTrue(plan.catalogComplete)
        // Lightroom opened after the clean-up began.
        let calls = CallCount()
        var s = seams
        s.lightroomRunning = { calls.add(); return calls.count > 1 }
        let result = Cleanup.clear(plan, shoot: shoot, seams: s)
        XCTAssertEqual(result.catalog, 0)
        XCTAssertTrue(result.problems.contains(CleanupWords.catalogLightroomOpened), "\(result.problems)")
        XCTAssertEqual(regular(workbench(shoot).appending(path: "Catalogue/Lightroom")).count, 3, "all of it left")
        XCTAssertEqual(result.raws, 3)

        // A catalog file appeared after the clean-up began (the first move made it, standing in for Lightroom).
        let (other, again, _) = try readyShoot("Second", xmps: 0)
        let second = Cleanup.prepare(again, to: other.places.backups[0], seams: seams)
        XCTAssertTrue(second.catalogComplete)
        let catalog = workbench(again).appending(path: "Catalogue/Lightroom")
        let once = CallCount()
        var t = seams
        let moveToTrash = t.trash
        t.trash = { [self] url in
            if once.count == 0 { once.add(); try raw(catalog.appending(path: "Rooftops.lrcat-data/added.db"), bytes: 300) }
            try moveToTrash(url)
        }
        let cleared = Cleanup.clear(second, shoot: again, seams: t)
        XCTAssertEqual(cleared.catalog, 0, "nothing of the catalog moved")
        XCTAssertTrue(cleared.problems.contains(CleanupWords.catalogChanged))
        XCTAssertEqual(regular(catalog).count, 4)
    }

    // (c) 1
    func testReview2ACleanUpIsRefusedWhileABatchDeleteRuns() async throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        let other = try photoshoot("Other", in: library)
        let flagged = try ingest(1, bytes: 1000, into: other)
        let groups = BatchDelete.plan([try XCTUnwrap(library.photoshoot(other.id))], flags: { _ in Set(flagged) }, picks: { _ in [] })
        XCTAssertEqual(groups.first?.items.first?.refusal, nil)
        let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0)
        let move = seams.trash
        let run = Task { await library.startBatchDelete(groups, excluding: [], trash: { url in reached.signal(); gate.wait(); try move(url) }) }
        let inRun = await wait(reached)
        XCTAssertTrue(inRun)
        let refusal = await library.startCleanup(shoot, seams: seams)
        XCTAssertEqual(refusal, CleanupWords.batchDeleteRunning)
        XCTAssertNil(library.cleanupJob(for: shoot))
        gate.signal()
        let outcome = await run.value
        XCTAssertEqual(outcome.moved, 1)
        let after = await library.startCleanup(shoot, seams: seams)
        XCTAssertNil(after, "and starts once it is done")
        await library.cleanupJob(for: shoot)?.finished()
    }

    // (c) 2
    func testReview2AnXMPMovesOnlyAfterItsRawWasMovedToTheTrash() throws {
        let (library, shoot, copied) = try readyShoot(catalog: false)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertEqual(plan.xmps.count, 2)
        // The first RAW is refused by the Trash; the second changed after the check, so it is skipped.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5_000_000)], ofItemAtPath: workbench(shoot).appending(path: copied[1]).path)
        var s = seams
        let moveToTrash = s.trash
        let refused = workbench(shoot).appending(path: copied[0]).lastPathComponent
        s.trash = { url in
            if url.lastPathComponent == refused { throw BatchDelete.Refused(errorDescription: "the Trash said no") }
            try moveToTrash(url)
        }
        let result = Cleanup.clear(plan, shoot: shoot, seams: s)
        XCTAssertEqual(result.raws, 1)
        XCTAssertEqual(result.xmps, 0)
        for path in copied.prefix(2) {
            let xmp = workbench(shoot).appending(path: ((path as NSString).deletingPathExtension) + ".xmp")
            XCTAssertTrue(fm.fileExists(atPath: xmp.path), "the XMP stays with its RAW: \(path)")
            XCTAssertEqual(CleanupJournal.read(in: shoot.folder)?.rows[((path as NSString).deletingPathExtension) + ".xmp"]?.state, "left")
        }
        XCTAssertTrue(result.problems.contains { $0.hasSuffix(CleanupWords.xmpKept + ".") }, "\(result.problems)")

        // Once its RAW goes, the XMP goes too, after it.
        let (other, again, twice) = try readyShoot("Second", catalog: false)
        let order = Locked<[String]>([])
        var t = seams
        let move = t.trash
        t.trash = { url in order.mutate { $0.append(url.pathExtension.lowercased()) }; try move(url) }
        let cleared = Cleanup.clear(Cleanup.prepare(again, to: other.places.backups[0], seams: seams), shoot: again, seams: t)
        XCTAssertEqual(cleared.raws, 3)
        XCTAssertEqual(cleared.xmps, 2)
        XCTAssertEqual(order.value, ["cr2", "cr2", "cr2", "xmp", "xmp"])
        XCTAssertFalse(fm.fileExists(atPath: workbench(again).appending(path: twice[0]).path))
    }

    // (c) 3
    func testReview2AnUppercaseXMPCountsAsACopyInTheWorkbench() throws {
        // Alpha 68: called with the original's whole name, so `IMG_0001.CR2.xmp` (any case) counts too.
        XCTAssertEqual(Cleanup.xmpNames(of: "IMG_0001.CR2", in: ["IMG_0001.XMP", "IMG_0001.CR2", "IMG_00010.xmp", "img_0001.xmp.bak", "IMG_0001.Xmp",
                                                                 "img_0001.cr2.XMP", "IMG_0001.RAF.xmp"]),
                       ["IMG_0001.XMP", "IMG_0001.Xmp", "img_0001.cr2.XMP"])
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertEqual(Cleanup.clear(plan, shoot: shoot, seams: seams).raws, 3)
        XCTAssertFalse(Cleanup.workbenchHasCopy(shoot))
        try Data("<x:xmpmeta/>".utf8).write(to: workbench(shoot).appending(path: ((copied[0] as NSString).deletingPathExtension) + ".XMP"))
        XCTAssertTrue(Cleanup.workbenchHasCopy(shoot), "an uppercase .XMP is still a copy in the RAW Workbench")
        XCTAssertFalse(Cleanup.alreadyCleaned(shoot))
    }

    // Alpha 68: Fujifilm's `IMG.RAF.xmp` goes with its original, as `IMG.xmp` always did; an unrelated XMP stays.
    func testAlpha68CleanupMovesNameDotXMPAndStemXMPLeavesUnrelated() throws {
        let (library, shoot, copied) = try readyShoot(xmps: 0, catalog: false)
        let bench = workbench(shoot)
        let byName = bench.appending(path: copied[0] + ".xmp")
        let byStem = bench.appending(path: ((copied[1] as NSString).deletingPathExtension) + ".xmp")
        let folder = bench.appending(path: (copied[0] as NSString).deletingLastPathComponent)
        let unrelated = folder.appending(path: "Unrelated.xmp"), otherPhoto = folder.appending(path: "IMG_9999.RAF.xmp")
        for url in [byName, byStem, unrelated, otherPhoto] { try Data("<x:xmpmeta/>".utf8).write(to: url) }
        XCTAssertEqual(Cleanup.xmpNames(of: "IMG_1.RAF", in: ["IMG_10.RAF.xmp", "IMG_1.RAF.xmp", "IMG_10.xmp"]), ["IMG_1.RAF.xmp"])
        XCTAssertTrue(Cleanup.workbenchHasCopy(shoot))
        let plan = Cleanup.prepare(shoot, to: library.places.backups[0], seams: seams)
        XCTAssertNil(plan.refused)
        XCTAssertEqual(Cleanup.clear(plan, shoot: shoot, seams: seams).raws, 3)
        XCTAssertFalse(fm.fileExists(atPath: byName.path))
        XCTAssertFalse(fm.fileExists(atPath: byStem.path))
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
        XCTAssertTrue(fm.fileExists(atPath: otherPhoto.path), "another photo's <name>.RAF.xmp stays")
    }

    // (c) 4
    func testReview2APersonasDefaultFolderAndAnyFolderAboveTheLocationAreRefused() async throws {
        let library = library(personaFolder: false)
        XCTAssertNil(library.places.setRawWorkbench(bench, isNetwork: { _ in false }))
        let shoot = try photoshoot(in: library)
        XCTAssertEqual(shoot.record.photoDumpPath.hasPrefix(bench.appending(path: "Fixture Studio").path + "/"), true, shoot.record.photoDumpPath)
        for (path, why) in [(bench.appending(path: "Fixture Studio").path, "the persona's default folder"),
                            (bench.deletingLastPathComponent().path, "the folder holding the location"),
                            (root.path, "a folder further up")] {
            try pointWorkbench(of: shoot, at: path, in: library)
            let refusal = await library.startCleanup(try XCTUnwrap(library.photoshoot(shoot.id)), seams: seams)
            XCTAssertEqual(refusal, CleanupWords.workbenchIsRoot, why)
            XCTAssertNil(library.cleanupJob(for: shoot), why)
        }
    }

    // (c) 5
    func testReview2StartingACleanUpWorksOutItsFoldersOffTheMainThread() async throws {
        let (library, shoot, _) = try readyShoot(xmps: 0, catalog: false)
        let onMain = Locked<[Bool]>([])
        var s = seams
        s.resolving = { _ in onMain.mutate { $0.append(Thread.isMainThread) } }
        let started = await library.startCleanup(shoot, seams: s)
        XCTAssertNil(started)
        XCTAssertFalse(onMain.value.isEmpty)
        XCTAssertEqual(onMain.value.filter { $0 }.count, 0, "no link or case lookup on the main thread")
        await library.cleanupJob(for: shoot)?.finished()
    }
}
