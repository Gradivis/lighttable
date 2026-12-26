//
//  AlphaThirtySevenTests.swift
//  LightTableTests
//
//  Alpha 37: flag for deletion and the Batch delete run. Every photoshoot, card and file is a fake one in a temporary
//  folder. No test ever reaches the real Trash: each run is given a stand-in that moves into a "Test Trash" folder of
//  the test's own, and the real handler refuses to work at all under the tests.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaThirtySevenTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var trashFolder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha37-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        trashFolder = root.appending(path: "Test Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), trashFolder!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        guard let root else { return }
        if let walk = fm.enumerator(atPath: root.path) {
            for case let path as String in walk { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: path).path) }
        }
        try? fm.removeItem(at: root)
    }

    // MARK: Fixtures

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(dump)
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(dump.appending(path: "Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ name: String = "Rooftops", in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func jpeg(_ url: URL, taken: String, shade: CGFloat = 0.5) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// A photoshoot with three originals copied in by Add from a Card or Folder (read-only copies, indexed, with
    /// previews), and an XMP sidecar beside the first.
    private func ingested(in library: Library) throws -> (Photoshoot, URL) {
        let shoot = try photoshoot(in: library)
        let dcim = root.appending(path: "Fake Card/DCIM/100TEST")
        try jpeg(dcim.appending(path: "IMG_0001.JPG"), taken: "2026:11:14 10:00:00")
        try jpeg(dcim.appending(path: "IMG_0002.JPG"), taken: "2026:11:14 10:01:00", shade: 0.2)
        try jpeg(dcim.appending(path: "IMG_0003.JPG"), taken: "2026:11:14 10:02:00", shade: 0.8)
        let card = root.appending(path: "Fake Card")
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(result.copied.count, 3)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try Data("<x:xmpmeta/>".utf8).write(to: working.appending(path: "2026-11-14/IMG_0001.xmp"))
        return (shoot, working)
    }

    /// Stands in for the Trash: moves into the test's own folder and records what it was given.
    private final class TestTrash {
        var given: [URL] = []
        var failOn: Set<String> = []
        let folder: URL
        init(_ folder: URL) { self.folder = folder }
        func handler() -> (URL) throws -> Void {
            { url in
                self.given.append(url)
                if self.failOn.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.moveItem(at: url, to: self.folder.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
            }
        }
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    // MARK: Flagging

    func testFlagsAreKeptInPicksJSONAndTouchNoOtherFile() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let record = try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))
        let gallery = try Data(contentsOf: shoot.folder.appending(path: "Finals/gallery.json"))
        let original = try Data(contentsOf: working.appending(path: "2026-11-14/IMG_0002.JPG"))

        try await library.setFlagged(["2026-11-14/IMG_0002.JPG"], true, in: shoot)

        XCTAssertEqual(library.flags(of: shoot), ["2026-11-14/IMG_0002.JPG"])
        let picks = try json(shoot.folder.appending(path: PhotoshootPicks.fileName))
        let deletion = try XCTUnwrap((picks["flags"] as? [String: Any])?["deletion"] as? [String: Any])
        XCTAssertNotNil((deletion["files"] as? [String: Any])?["2026-11-14/IMG_0002.JPG"])
        XCTAssertEqual(deletion["label"] as? String, "Flagged for deletion")
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName)), record)
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: "Finals/gallery.json")), gallery)
        XCTAssertEqual(try Data(contentsOf: working.appending(path: "2026-11-14/IMG_0002.JPG")), original)
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0002.JPG").path))

        try await library.setFlagged(["2026-11-14/IMG_0002.JPG"], false, in: shoot)
        XCTAssertEqual(library.flags(of: shoot), [], "unflagged")
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).flagged, [:])
    }

    func testFlagsAndPicksSurviveEachOthersWritesWithUnknownKeys() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try Data(#"{"handWritten": 7, "stages": {"finals": {"files": {"A.jpg": {}}}}, "flags": {"other": {"files": {"Z": {}}}}}"#.utf8).write(to: url)

        try await library.setPicked(["A.CR3"], true, stage: .editing, in: shoot)
        try await library.setFlagged(["B.CR3"], true, in: shoot)
        try await library.setPicked(["C.CR3"], true, stage: .editing, in: shoot)
        try await library.setPicked(["A.CR3"], false, stage: .editing, in: shoot)

        let out = try json(url)
        XCTAssertEqual(out["handWritten"] as? Int, 7)
        XCTAssertNotNil((out["stages"] as? [String: Any])?["finals"])
        XCTAssertNotNil((out["flags"] as? [String: Any])?["other"], "a flag kind this version does not know survives")
        let read = PhotoshootPicks.read(in: shoot.folder)
        XCTAssertEqual(read.names(.editing), ["C.CR3"])
        XCTAssertEqual(Set(read.flagged.keys), ["B.CR3"], "picks writes keep the flags")
        try await library.setFlagged(["D.CR3"], true, in: shoot)
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["C.CR3"], "flag writes keep the picks")
    }

    func testTheFlaggedFilterAndMissingFlaggedFiles() throws {
        let folder = root.appending(path: "W")
        let files = ["A.CR3", "B.CR3"].map { folder.appending(path: $0) }
        let flags: Set<String> = ["B.CR3", "2026-11-14/Gone.CR3"]
        XCTAssertEqual(OriginalsFilter.flagged.apply(files, in: folder, picks: [], flags: flags).map(\.lastPathComponent), ["B.CR3"])
        XCTAssertEqual(OriginalsFilter.all.apply(files, in: folder, picks: [], flags: flags).map(\.lastPathComponent), ["A.CR3"], "REJ-2: All leaves Rejected out")
        XCTAssertEqual(OriginalsFilter.flagged.label(flagged: 2), "Rejected (2)")
        XCTAssertEqual(OriginalsFilter.missing(files, in: folder, picks: flags), ["2026-11-14/Gone.CR3"])
    }

    // MARK: The run's list

    func testThePlanListsFilesSidecarsPreviewsAndWarnings() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        try jpeg(shoot.folder.appending(path: "Finals/IMG_0001.jpg"), taken: "2026:11:15 09:00:00")
        try await library.setPicked(["2026-11-14/IMG_0002.JPG"], true, stage: .editing, in: shoot)
        try await library.setFlagged(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG", "2026-11-14/Gone.JPG"], true, in: shoot)

        let plan = await library.batchDeletePlan()
        XCTAssertEqual(plan.count, 1)
        let group = try XCTUnwrap(plan.first)
        XCTAssertEqual(group.items.map(\.key), ["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG"])
        XCTAssertEqual(group.missing, ["2026-11-14/Gone.JPG"])
        let first = group.items[0]
        XCTAssertEqual(first.original, working.appending(path: "2026-11-14/IMG_0001.JPG"))
        XCTAssertEqual(first.sidecars.map(\.lastPathComponent), ["IMG_0001.xmp"])
        XCTAssertEqual(first.companions, first.sidecars, "alpha 49: no preview goes with it")
        XCTAssertTrue(first.warnings.contains { $0.contains("Finals") && $0.contains("IMG_0001.jpg") && $0.contains("stem") }, "\(first.warnings)")
        XCTAssertTrue(group.items[1].warnings.contains { $0.contains("selected for editing") }, "\(group.items[1].warnings)")
        XCTAssertNil(first.refusal)
    }

    // MARK: The run

    func testTheRunMovesToTheTrashClearsFlagsAndMarksTheIndex() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        try await library.setFlagged(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0003.JPG", "2026-11-14/Gone.JPG"], true, in: shoot)
        let plan = await library.batchDeletePlan()
        let preview = try XCTUnwrap(PreviewCache.fillNow(.originals, shoot)["2026-11-14/IMG_0001.JPG"])
        let trash = TestTrash(trashFolder)

        let outcome = await library.runBatchDelete(plan, excluding: [], trash: trash.handler())

        XCTAssertEqual(outcome.moved, 2)
        XCTAssertEqual(outcome.failures, [])
        XCTAssertTrue(outcome.summary.hasPrefix("Moved 2 files to the Trash"), outcome.summary)
        XCTAssertFalse(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0001.JPG").path))
        XCTAssertFalse(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0001.xmp").path), "its sidecar goes with it")
        XCTAssertTrue(fm.fileExists(atPath: preview.path), "alpha 49: its preview stays in the cache")
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0002.JPG").path), "not flagged, stays")
        XCTAssertEqual(trash.given.count, 3, "two originals and one sidecar, nothing else: \(trash.given.map(\.lastPathComponent))")
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-14/Gone.JPG"], "flags of moved files cleared; a missing one stays")
        let index = try json(shoot.folder.appending(path: OriginalsIndex.fileName))["originals"] as? [String: Any]
        XCTAssertEqual(index?.count, 3, "no row is dropped")
        XCTAssertNotNil((index?["2026-11-14/IMG_0001.JPG"] as? [String: Any])?["removed"])
        XCTAssertNil((index?["2026-11-14/IMG_0002.JPG"] as? [String: Any])?["removed"])
    }

    func testUntickedItemsStay() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        try await library.setFlagged(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0003.JPG"], true, in: shoot)
        let plan = await library.batchDeletePlan()
        let trash = TestTrash(trashFolder)
        let outcome = await library.runBatchDelete(plan, excluding: [plan[0].items[1].id], trash: trash.handler())
        XCTAssertEqual(outcome.moved, 1)
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0003.JPG").path))
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-14/IMG_0003.JPG"], "an unticked file keeps its flag")
    }

    func testAPartialFailureIsListedAndTheRunGoesOn() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        try await library.setFlagged(["2026-11-14/IMG_0001.JPG", "2026-11-14/IMG_0002.JPG", "2026-11-14/IMG_0003.JPG"], true, in: shoot)
        let trash = TestTrash(trashFolder)
        trash.failOn = ["IMG_0002.JPG"]
        let outcome = await library.runBatchDelete(await library.batchDeletePlan(), excluding: [], trash: trash.handler())
        XCTAssertEqual(outcome.moved, 2)
        XCTAssertEqual(outcome.failures.map(\.path), ["2026-11-14/IMG_0002.JPG"])
        XCTAssertFalse(outcome.failures[0].reason.isEmpty)
        XCTAssertTrue(outcome.summary.contains("1 could not be moved"), outcome.summary)
        XCTAssertTrue(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0002.JPG").path))
        XCTAssertFalse(fm.fileExists(atPath: working.appending(path: "2026-11-14/IMG_0003.JPG").path), "the one after the failure still went")
        XCTAssertEqual(library.flags(of: shoot), ["2026-11-14/IMG_0002.JPG"], "the failed one stays flagged")
    }

    // MARK: Hard rules

    func testAPathOutsideTheWorkingCopyIsRefused() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let outside = working.deletingLastPathComponent().appending(path: "Outside.JPG")
        try Data("keep me".utf8).write(to: outside)
        try await library.setFlagged(["../Outside.JPG", "/etc/hosts"], true, in: shoot)
        let trash = TestTrash(trashFolder)
        let outcome = await library.runBatchDelete(await library.batchDeletePlan(), excluding: [], trash: trash.handler())
        XCTAssertEqual(outcome.moved, 0)
        XCTAssertEqual(trash.given, [], "nothing outside the working copy is ever handed to the Trash")
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertEqual(BatchDelete.refusal(outside, inside: working, protected: []), "outside the photoshoot's RAW Workbench folder") // Alpha 52: the name
    }

    func testASymbolicLinkIsRefusedAndNotFollowed() async throws {
        let library = library()
        let (shoot, working) = try ingested(in: library)
        let elsewhere = root.appending(path: "Elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let target = elsewhere.appending(path: "Real.JPG")
        try Data("keep me".utf8).write(to: target)
        try fm.createSymbolicLink(at: working.appending(path: "2026-11-14/Link.JPG"), withDestinationURL: target)
        try fm.createSymbolicLink(at: working.appending(path: "LinkedFolder"), withDestinationURL: elsewhere)
        try await library.setFlagged(["2026-11-14/Link.JPG", "LinkedFolder/Real.JPG"], true, in: shoot)
        let trash = TestTrash(trashFolder)
        let outcome = await library.runBatchDelete(await library.batchDeletePlan(), excluding: [], trash: trash.handler())
        XCTAssertEqual(outcome.moved, 0)
        XCTAssertEqual(trash.given, [])
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(outcome.failures.count, 2, "\(outcome.failures)")
        XCTAssertTrue(outcome.failures.allSatisfy { $0.reason.contains("symbolic link") }, "\(outcome.failures)")
    }

    func testCardAndBackupDestinationPathsAreRefused() throws {
        // A working copy on a card (a DCIM folder) and one inside a backup destination: both refused outright.
        let card = root.appending(path: "EOS_DIGITAL/DCIM/100CANON")
        let backupDrive = root.appending(path: "backup drive/Photography")
        let inBackupDrive = backupDrive.appending(path: "Fixture Studio/Rooftops/Originals")
        for folder in [card, inBackupDrive] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let onCard = card.appending(path: "IMG_0001.JPG")
        let onBackupDrive = inBackupDrive.appending(path: "IMG_0001.JPG")
        for file in [onCard, onBackupDrive] { try Data("keep me".utf8).write(to: file) }
        XCTAssertEqual(BatchDelete.refusal(onCard, inside: card, protected: []), "on a card (a DCIM folder)")
        XCTAssertEqual(BatchDelete.refusal(onBackupDrive, inside: inBackupDrive, protected: [backupDrive]), "in a backup destination")

        let library = library()
        var shoot = try photoshoot(in: library)
        shoot.record.photoDumpPath = inBackupDrive.path
        shoot.record.backups = [.init(destination: "backupDrive", name: "backup drive", path: inBackupDrive.path, state: .verified, folderCreated: true)]
        let plan = BatchDelete.plan([shoot], flags: { _ in ["IMG_0001.JPG"] }, picks: { _ in [] })
        let trash = TestTrash(trashFolder)
        let outcome = BatchDelete.run(plan, excluding: [], protected: BatchDelete.protectedRoots([shoot], places: library.places),
                                      trash: trash.handler())
        XCTAssertEqual(outcome.moved, 0)
        XCTAssertEqual(trash.given, [])
        XCTAssertTrue(fm.fileExists(atPath: onBackupDrive.path))
    }

    func testTheRealTrashRefusesUnderTheTests() {
        let file = root.appending(path: "Never.JPG")
        XCTAssertNoThrow(try Data("x".utf8).write(to: file))
        XCTAssertThrowsError(try BatchDelete.systemTrash(file))
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    func testExamplePhotoshootsAreNeverInTheRun() async throws {
        let library = library()
        let working = root.appending(path: "Example Working")
        try fm.createDirectory(at: working, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: working.appending(path: "Anything.jpg"))
        let demo = Photoshoot(folder: root.appending(path: "Example"), record: PhotoshootRecord(
            id: "example", name: "Example", kind: .client, persona: "", client: nil, created: .now, finalsPath: "", photoDumpPath: working.path,
            backups: [], galleries: []), isDemo: true)
        try await library.setFlagged(["Anything.jpg"], true, in: demo)
        XCTAssertEqual(library.flags(of: demo), ["Anything.jpg"], "an example's flags live in memory")
        XCTAssertFalse(fm.fileExists(atPath: demo.folder.appending(path: PhotoshootPicks.fileName).path), "never written")
        XCTAssertEqual(BatchDelete.plan([demo], flags: { _ in ["Anything.jpg"] }, picks: { _ in [] }).flatMap(\.items).count, 0)
    }

    // MARK: Artemis

    func testArtemisListsFlagsAndCannotFlagOrDelete() async throws {
        let library = library()
        let (shoot, _) = try ingested(in: library)
        try await library.setFlagged(["2026-11-14/IMG_0003.JPG"], true, in: shoot)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .home, scope: .persona("fx-studio")),
                                 switches: ArtemisSwitches(values: ArtemisSwitches.Values()))
        let registry = try tools.makeRegistry()
        XCTAssertTrue(ArtemisTools.readTools.contains("list_flags"))
        XCTAssertFalse(registry.tools.keys.contains { $0.contains("delete") || $0.contains("trash") || ($0.contains("flag") && $0 != "list_flags" && $0 != "set_flag") })
        guard case let .ok(listed) = try await XCTUnwrap(registry.tools["list_photoshoots"]).run([:]),
              let id = listed["photoshoots"]?.arrayValue?.first?["id"]?.stringValue,
              case let .ok(flags) = try await XCTUnwrap(registry.tools["list_flags"]).run(["photoshoot": .string(id)]) else { return XCTFail() }
        XCTAssertEqual(flags["files"]?.arrayValue?.compactMap(\.stringValue), ["2026-11-14/IMG_0003.JPG"])
        XCTAssertEqual(flags["missing"]?.arrayValue?.count, 0)
    }
}
