//
//  AlphaThirtySixTests.swift
//  LightTableTests
//
//  Alpha 36: Add from a Card or Folder (copy, verify, index, previews) and five carry-overs from alpha 35. Every card,
//  folder and photo is a fake one made in a temporary folder; nothing real is read.
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaThirtySixTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha36-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        guard let root else { return }
        // The copies are read-only; the folder that holds them is ours and can go.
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

    /// A small real JPEG with the EXIF a camera writes.
    private func jpeg(_ url: URL, taken: String? = nil, subsec: String? = nil, serial: String? = nil, unique: String? = nil, shade: CGFloat = 0.5) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        var exif: [CFString: Any] = [:]
        if let taken { exif[kCGImagePropertyExifDateTimeOriginal] = taken }
        if let subsec { exif[kCGImagePropertyExifSubsecTimeOriginal] = subsec }
        if let serial { exif[kCGImagePropertyExifBodySerialNumber] = serial }
        if let unique { exif[kCGImagePropertyExifImageUniqueID] = unique }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// A file no decoder can read, with an image extension, like a raw file from a camera newer than the system.
    private func unreadable(_ url: URL, bytes: Int = 2_500_000, modified: Date? = nil) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        try data.write(to: url)
        if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    /// A fake card: a DCIM folder with two JPEGs and a raw file nothing can decode, plus a hidden file and (combined
    /// pass C: only when asked, since a video is now ingested too) a video.
    private func card(_ name: String = "Fake Card", video: Bool = false) throws -> URL {
        let card = root.appending(path: name, directoryHint: .isDirectory)
        let dcim = card.appending(path: "DCIM/100TEST")
        try jpeg(dcim.appending(path: "IMG_0001.JPG"), taken: "2026:11:14 10:00:00", subsec: "42", serial: "S100", unique: "U1")
        try jpeg(dcim.appending(path: "DSC_9001.JPG"), taken: "2026:11:14 10:05:00", serial: "S200", shade: 0.1)
        try unreadable(dcim.appending(path: "IMG_0002.CR3"), modified: date("2026-11-13T09:00:00Z"))
        if video { try Data("not a photo".utf8).write(to: dcim.appending(path: "MVI_0003.MP4")) }
        try Data("x".utf8).write(to: dcim.appending(path: ".hidden.JPG"))
        return card
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Every file under `folder` with its bytes' hash, size and modification time, to show nothing changed.
    private func snapshot(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            let a = try fm.attributesOfItem(atPath: url.path)
            let isFile = (a[.type] as? FileAttributeType) == .typeRegular
            out[url.path] = "\(a[.size] ?? "") \(a[.modificationDate] ?? "") \(a[.posixPermissions] ?? "") " + (isFile ? try Ingest.hash(url) : "")
        }
        return out
    }

    private func everyFile(under folder: URL) -> [String] {
        (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter {
            var dir: ObjCBool = false
            return fm.fileExists(atPath: folder.appending(path: $0).path, isDirectory: &dir) && !dir.boolValue
        }.sorted()
    }

    // MARK: Carry-overs

    func testGallerySortDefaultsToDateNewestFirstAndIsRemembered() {
        XCTAssertEqual(GallerySort.initial, .date)
        XCTAssertFalse(GallerySort.defaultsKey.isEmpty, "the choice is kept in the app's defaults")
    }

    func testPActsOnTheOriginalUnderThePointerWhenNothingIsHighlighted() {
        let a = URL(fileURLWithPath: "/x/a.jpg"), b = URL(fileURLWithPath: "/x/b.jpg")
        XCTAssertEqual(OriginalsFilter.targets(highlighted: [], pointer: a), [a])
        XCTAssertEqual(OriginalsFilter.targets(highlighted: [b], pointer: a), [b], "a highlight wins over the pointer")
        XCTAssertEqual(OriginalsFilter.targets(highlighted: [], pointer: nil), [])
    }

    func testPicksWhoseFileHasGoneAreKeptAndShownAsMissing() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let folder = URL(fileURLWithPath: shoot.record.photoDumpPath)
        try jpeg(folder.appending(path: "A.jpg"))
        try jpeg(folder.appending(path: "Gone.jpg"))
        try await library.setPicked(["A.jpg", "Gone.jpg"], true, stage: .editing, in: shoot)
        try fm.trashItem(at: folder.appending(path: "Gone.jpg"), resultingItemURL: nil)
        let files = Originals.list(shoot.record.photoDumpPath).files
        let picks = library.picks(.editing, of: shoot)
        XCTAssertEqual(OriginalsFilter.missing(files, in: folder, picks: picks), ["Gone.jpg"])
        XCTAssertTrue(OriginalsFilter.count(files, in: folder, picks: picks).contains("1 missing"))
        try await library.setPicked(["A.jpg"], false, stage: .editing, in: shoot)
        XCTAssertEqual(PhotoshootPicks.read(in: shoot.folder).names(.editing), ["Gone.jpg"], "a later write never drops a missing pick")
    }

    func testTheGridShowsDateFoldersOneLevelDown() throws {
        let folder = root.appending(path: "Working")
        try jpeg(folder.appending(path: "Loose.jpg"))
        try jpeg(folder.appending(path: "2026-11-15/IMG_0142.JPG"))
        try jpeg(folder.appending(path: "2026-11-15/deeper/Too Deep.jpg"))
        try Data("n".utf8).write(to: folder.appending(path: "2026-11-15/notes.txt"))
        let listing = Originals.list(folder.path)
        XCTAssertEqual(listing.files.map { Originals.key($0, in: folder) }, ["2026-11-15/IMG_0142.JPG", "Loose.jpg"])
    }

    // MARK: Ingest

    func testCopiesAndVerifiesIntoCaptureDateFoldersKeepingNamesAndTimes() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(video: true)
        let before = try snapshot(card)
        let files = Ingest.candidates(in: card)
        // Combined pass C: the video is offered too, as an opaque original; hidden files are still left out.
        XCTAssertEqual(files.map(\.lastPathComponent), ["DSC_9001.JPG", "IMG_0001.JPG", "IMG_0002.CR3", "MVI_0003.MP4"], "images and video, hidden files left out")

        let result = Ingest.run(files.filter(Originals.isImage), from: card, into: shoot)
        XCTAssertEqual(Set(result.copied), ["2026-11-14/IMG_0001.JPG", "2026-11-14/DSC_9001.JPG", "2026-11-13/IMG_0002.CR3"])
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(try snapshot(card), before, "the card is only ever read")

        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        for (path, source) in [("2026-11-14/IMG_0001.JPG", "DCIM/100TEST/IMG_0001.JPG"), ("2026-11-13/IMG_0002.CR3", "DCIM/100TEST/IMG_0002.CR3")] {
            let copy = working.appending(path: path), original = card.appending(path: source)
            XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))
            let (a, b) = (try fm.attributesOfItem(atPath: copy.path), try fm.attributesOfItem(atPath: original.path))
            XCTAssertEqual(a[.modificationDate] as? Date, b[.modificationDate] as? Date, "modification time kept")
            XCTAssertEqual((a[.posixPermissions] as? NSNumber)?.intValue, 0o444, "the copy is read-only")
        }
        XCTAssertEqual(everyFile(under: working).filter { $0.contains("partial") }, [])

        let index = OriginalsIndex.read(in: shoot.folder)
        let first = try XCTUnwrap(index["2026-11-14/IMG_0001.JPG"])
        XCTAssertEqual(first.captured, "2026-11-14T10:00:00.42")
        XCTAssertEqual(first.bodySerial, "S100")
        // ImageIO does not write ImageUniqueID into a JPEG, so the fixture cannot carry one to read back.
        XCTAssertEqual(first.fileNumber, 1)
        XCTAssertEqual(first.stem, "IMG_0001")
        XCTAssertEqual(first.sha256, try Ingest.hash(card.appending(path: "DCIM/100TEST/IMG_0001.JPG")))
        XCTAssertEqual(first.source, "Fake Card")
        let raw = try XCTUnwrap(index["2026-11-13/IMG_0002.CR3"])
        XCTAssertNil(raw.captured, "no EXIF: the file's date chose its folder")
        XCTAssertEqual(raw.size, 2_500_000)
        let json = try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: OriginalsIndex.fileName)))
        XCTAssertEqual(json["photoshoot"] as? String, shoot.record.id)
        let stored = try XCTUnwrap((json["originals"] as? [String: Any])?["2026-11-14/IMG_0001.JPG"] as? [String: Any])
        XCTAssertEqual(Set(stored.keys), ["name", "stem", "size", "mtime", "captured", "bodySerial", "imageUniqueID", "fileNumber",
                                          "shutterCount", "sha256", "ingested", "source"])
    }

    func testSummarySaysCopiedAndVerifiedAndNeverThatTheCardCanBeFormatted() throws {
        let library = library()
        let card = try card()
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: try photoshoot(in: library))
        let text = (result.lines + result.warnings).joined(separator: " ")
        XCTAssertTrue(text.contains("Copied and verified: 3 files."))
        for word in ["format", "safe", "erase", "delete", "clear"] { XCTAssertFalse(text.lowercased().contains(word), word) }
    }

    func testPreviewsAreMadeBesideThePhotoshootAndAnUnreadableFileHasNoneAndIsStillCopied() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        // Alpha 50: the copy makes no previews; the photoshoot's PreviewJob makes them afterwards (here, fillNow).
        XCTAssertTrue(result.copied.contains("2026-11-13/IMG_0002.CR3"), "an unreadable file never blocks the copy")
        let previews = PreviewCache.fillNow(.originals, shoot)
        XCTAssertEqual(Set(previews.keys), ["2026-11-14/IMG_0001.JPG", "2026-11-14/DSC_9001.JPG"])
        let preview = try XCTUnwrap(previews["2026-11-14/IMG_0001.JPG"])
        XCTAssertEqual(preview.deletingLastPathComponent().deletingLastPathComponent(), PreviewCache.folder(for: shoot).appending(path: "originals", directoryHint: .isDirectory),
                       "alpha 49: in the cache, never in the photoshoot's folder")
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: Previews.folderName).path))
        XCTAssertTrue(preview.lastPathComponent.hasPrefix("IMG_0001.JPG-") && preview.pathExtension == "webp")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(preview as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier, "WebP since alpha 38")

        // A rebuildable cache: gone (the test's own temporary cache), and made again for every original missing one.
        try fm.removeItem(at: PreviewCache.folder(for: shoot))
        XCTAssertEqual(Set(PreviewCache.fillNow(.originals, shoot).keys), Set(previews.keys))
    }

    func testPutTheSameCardInAgainAndNothingIsCopiedOrChanged() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let before = try snapshot(working)
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(again.copied, [])
        XCTAssertEqual(again.skipped.count, 3)
        XCTAssertEqual(again.failed, [])
        XCTAssertEqual(try snapshot(working), before)
    }

    /// Alpha 50 review (must-fix 1) reverses this: a copy no longer in the working copy is never "already ingested",
    /// so moving copies away and ingesting the card again copies them again. Was: skipped by name, size and hash.
    func testAFileWhoseCopyHasMovedAwayIsCopiedAgain() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        try fm.moveItem(at: working.appending(path: "2026-11-14"), to: root.appending(path: "Moved to other storage"))
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(Set(again.copied), ["2026-11-14/DSC_9001.JPG", "2026-11-14/IMG_0001.JPG"], "their copies are gone from the working copy")
        XCTAssertEqual(again.skipped.count, 1, "the one still there skips")
    }

    func testAChecksumMismatchRemovesOnlyOurCopyAndTheRunGoesOn() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        let before = try snapshot(card)
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, afterWrite: { partial in
            guard partial.lastPathComponent.contains("DSC_9001") else { return }
            let handle = try! FileHandle(forUpdating: partial)
            try! handle.seek(toOffset: 10)
            try! handle.write(contentsOf: Data([0x00, 0x01, 0x02]))
            try! handle.close()
        })
        XCTAssertEqual(result.failed.map(\.name), ["DSC_9001.JPG"])
        XCTAssertTrue(result.failed.first?.reason.contains("checksum") == true)
        XCTAssertEqual(Set(result.copied), ["2026-11-14/IMG_0001.JPG", "2026-11-13/IMG_0002.CR3"], "the rest are copied")
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        XCTAssertFalse(everyFile(under: working).contains { $0.contains("DSC_9001") }, "no copy and no partial file is left")
        XCTAssertNil(OriginalsIndex.read(in: shoot.folder)["2026-11-14/DSC_9001.JPG"])
        XCTAssertEqual(try snapshot(card), before)
        // Put in again, the failed one is copied and the rest are skipped.
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(again.copied, ["2026-11-14/DSC_9001.JPG"])
    }

    /// Alpha 50: a same-named different file on the same day is no longer refused; it gets a suffix (AlphaFiftyTests).
    func testARolloverNameClashLandsInItsOwnDateFolderAndNothingIsOverwritten() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let first = root.appending(path: "Card A")
        try jpeg(first.appending(path: "IMG_0001.JPG"), taken: "2026:11:14 10:00:00", shade: 0.2)
        _ = Ingest.run(Ingest.candidates(in: first), from: first, into: shoot)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let kept = try snapshot(working)

        let later = root.appending(path: "Card B")
        try jpeg(later.appending(path: "IMG_0001.JPG"), taken: "2026:11:20 18:00:00", shade: 0.9)
        try jpeg(later.appending(path: "same day/IMG_0001.JPG"), taken: "2026:11:14 11:00:00", shade: 0.6)
        let result = Ingest.run(Ingest.candidates(in: later), from: later, into: shoot)
        XCTAssertEqual(Set(result.copied), ["2026-11-20/IMG_0001.JPG", "2026-11-14/IMG_0001-2.JPG"])
        XCTAssertEqual(result.failed, [], "a different file of the same name on the same day gets a suffix")
        let index = OriginalsIndex.read(in: shoot.folder)
        XCTAssertNotNil(index["2026-11-14/IMG_0001.JPG"])
        XCTAssertNotNil(index["2026-11-20/IMG_0001.JPG"], "the index records both")
        // Files only (a folder's own size changes as the suffixed copy is added beside the first).
        for (path, value) in kept where !value.hasSuffix(" ") { XCTAssertEqual(try snapshot(working)[path], value, "the first copy is untouched") }
    }

    func testStoppingMidCopyLeavesEverythingConsistentAndAddingAgainFinishes() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "Big Card")
        for n in 1...4 { try unreadable(card.appending(path: "IMG_000\(n).CR3"), bytes: 3_000_000 + n, modified: date("2026-11-1\(n)T09:00:00Z")) }
        let cancel = IngestCancel()
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, progress: { p in
            if p.done == 2 { cancel.cancel() }
        })
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.copied.count, 2)
        XCTAssertEqual(result.notReached, 2)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        XCTAssertEqual(everyFile(under: working).filter { $0.contains("partial") }, [], "the partial file was ours and is gone")
        XCTAssertEqual(Set(OriginalsIndex.read(in: shoot.folder).keys), Set(result.copied), "the index has exactly what was verified")
        XCTAssertTrue(result.lines.joined().contains("Stopped before the end: 2 not copied yet."))

        let rest = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(rest.copied.count, 2)
        XCTAssertEqual(rest.skipped.count, 2)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 4)
    }

    func testStoppingInsideALargeFileRemovesItsPartialCopy() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "One Big File")
        try unreadable(card.appending(path: "IMG_0009.CR3"), bytes: 5_000_000)
        let cancel = IngestCancel()
        var pieces = 0
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, afterWrite: { _ in XCTFail("never verified") },
                                chunkRead: { pieces += 1; if pieces == 2 { cancel.cancel() } })
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.copied, [])
        XCTAssertEqual(everyFile(under: URL(fileURLWithPath: shoot.record.photoDumpPath)), [])
    }

    func testNumberingWarningsPerCameraBodyAt9000And9500And9900() {
        func e(_ n: Int, _ body: String?) -> OriginalEntry {
            OriginalEntry(path: "d/IMG_\(n).JPG", size: 1, modified: .now, bodySerial: body, fileNumber: n, sha256: "x", ingested: .now, source: "c")
        }
        XCTAssertEqual(OriginalsIndex.numberingWarnings([e(8999, "A")]), [])
        let warnings = OriginalsIndex.numberingWarnings([e(9000, "A"), e(9600, "B"), e(9950, "C"), e(100, "C"), e(9499, "A")])
        XCTAssertEqual(warnings.count, 3)
        XCTAssertTrue(warnings.count == 3 && warnings[0].contains("Camera A") && warnings[0].contains("9499") && warnings[0].contains("past 9000"))
        XCTAssertTrue(warnings.count == 3 && warnings[1].contains("Camera B") && warnings[1].contains("past 9500"))
        XCTAssertTrue(warnings.count == 3 && warnings[2].contains("Camera C") && warnings[2].contains("past 9900"))
        XCTAssertEqual(CaptureFacts.fileNumber("5DM02203.CR2"), 2203, "any prefix with four digits")
        XCTAssertNil(CaptureFacts.fileNumber("Wedding.jpg"))
    }

    func testTheWarningIsInTheSummaryOfTheRunThatReachesIt() throws {
        let library = library()
        let card = try card()
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: try photoshoot(in: library))
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings.first?.contains("S200") == true && result.warnings[0].contains("9001"))
    }

    func testGalleryAndPhotoshootRecordsAreUntouchedByIngest() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let sidecar = shoot.folder.appending(path: "Finals/gallery.json")
        let record = shoot.folder.appending(path: PhotoshootRecord.fileName)
        let (g, r) = (try Data(contentsOf: sidecar), try Data(contentsOf: record))
        let card = try card()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        XCTAssertEqual(try Data(contentsOf: sidecar), g)
        XCTAssertEqual(try Data(contentsOf: record), r)
    }

    func testArtemisReadsTheOriginalsIndex() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .home, scope: .persona("fx-studio")),
                                 switches: ArtemisSwitches(values: ArtemisSwitches.Values()))
        let registry = try tools.makeRegistry()
        XCTAssertTrue(ArtemisTools.readTools.contains("list_originals"))
        guard case let .ok(listed) = try await XCTUnwrap(registry.tools["list_photoshoots"]).run([:]),
              let id = listed["photoshoots"]?.arrayValue?.first?["id"]?.stringValue,
              case let .ok(originals) = try await XCTUnwrap(registry.tools["list_originals"]).run(["photoshoot": .string(id)]) else { return XCTFail() }
        XCTAssertEqual(originals["count"], 3)
        XCTAssertEqual(originals["originals"]?.arrayValue?.compactMap { $0["path"]?.stringValue },
                       ["2026-11-13/IMG_0002.CR3", "2026-11-14/DSC_9001.JPG", "2026-11-14/IMG_0001.JPG"])
        XCTAssertEqual(originals["warnings"]?.arrayValue?.count, 1)
    }

    func testTheGridReadsAPreviewBeforeTheOriginal() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let previews = PreviewCache.fillNow(.originals, shoot)
        let original = working.appending(path: "2026-11-14/IMG_0001.JPG")
        XCTAssertEqual(Originals.shown(original, in: working, previews: previews), previews["2026-11-14/IMG_0001.JPG"])
        let raw = working.appending(path: "2026-11-13/IMG_0002.CR3")
        XCTAssertEqual(Originals.shown(raw, in: working, previews: previews), raw, "no preview: the original itself")
    }
}
