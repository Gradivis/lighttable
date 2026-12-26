//
//  AlphaFiftyTests.swift
//  LightTableTests
//
//  Alpha 50: the IngestJob. An app-level job that copies a card into the working copy with
//  progress by bytes, journals every file in ingest-run.json, resumes without hashing what it already verified, checks
//  free space first, stops cleanly on a full disk or a removed card, and gives a same-named different file a suffix.
//  Every card, photoshoot and disk here is a fake one in a temporary folder; a full disk and a removed card are
//  simulated through IngestSeams. Nothing is ever deleted: a partial copy the run gives up goes to a stand-in Trash in
//  the test's own folder, and the temporary folders are left for the job-end cleanup (moved to the Trash).
//

import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaFiftyTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private var trash: URL!
    private var savedPreviewRoot: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        // Review fix: every test folder under one known prefix, moved to the Trash (never copied) at the job's end.
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha50Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        trash = root.appending(path: "Stand-in Trash")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), trash!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        savedPreviewRoot = PreviewCache.root
        PreviewCache.root = root.appending(path: "Application Support/LightTable/Previews", directoryHint: .isDirectory)
        PreviewCache.forgetKeys()
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        Ingest.batchSeconds = 5
        IngestJournal.ioObserver = nil
        PreviewCache.root = savedPreviewRoot
        PreviewCache.forgetKeys()
        // Nothing is removed here: the temporary folder is moved to the Trash at the end of the job.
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

    private func jpeg(_ url: URL, taken: String = "2026:11:14 10:00:00", shade: CGFloat = 0.5, size: Int = 64) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: size, height: size * 3 / 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size * 3 / 4))
        context.setFillColor(CGColor(red: 1 - shade, green: shade, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Int(shade * 40) + 1, height: 7))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// Bytes no decoder reads, under a raw file's name, written out in full.
    private func raw(_ url: URL, bytes: Int, seed: UInt8 = 7) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    }

    /// A sparse file of `bytes` (no disk used until it is copied), as a large raw file stands in on a simulated card.
    private func sparse(_ url: URL, bytes: UInt64) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: url.path, contents: Data([0x49, 0x49])))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: bytes)
        try handle.close()
    }

    /// A card of `count` small JPEGs, all taken on 2026-11-14, named IMG_0001.JPG on.
    private func card(_ name: String = "Fake Card", count: Int = 4) throws -> URL {
        let card = root.appending(path: name, directoryHint: .isDirectory)
        for n in 1...count { try jpeg(card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.JPG", n)), shade: CGFloat(n % 10) / 10) }
        return card
    }

    private func standInTrash() -> (URL) -> Void {
        let trash = trash!
        return { url in try? FileManager.default.moveItem(at: url, to: trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")) }
    }

    private func seams() -> IngestSeams {
        var s = IngestSeams()
        s.discard = standInTrash()
        s.freeSpace = { _ in 1 << 40 }
        return s
    }

    private func snapshot(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            let a = try fm.attributesOfItem(atPath: url.path)
            // Files only: a folder's own size and date change as files are added beside the ones compared.
            guard (a[.type] as? FileAttributeType) == .typeRegular else { continue }
            out[url.path] = "\(a[.size] ?? "") \(a[.modificationDate] ?? "") \(a[.posixPermissions] ?? "") " + (try Ingest.hash(url))
        }
        return out
    }

    private func everyFile(under folder: URL) -> [String] {
        (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter {
            var dir: ObjCBool = false
            return fm.fileExists(atPath: folder.appending(path: $0).path, isDirectory: &dir) && !dir.boolValue
        }.sorted()
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    // MARK: 1. An app-level job, by bytes, with an ETA

    func testTheJobLivesInTheLibraryOutlivesItsSheetAndCountsBytes() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 6)
        let files = Ingest.candidates(in: card)
        let total = try files.reduce(Int64(0)) { $0 + Int64(try fm.attributesOfItem(atPath: $1.path)[.size] as! Int) }
        let job = try XCTUnwrap(library.startIngest(files, from: card, into: shoot, seams: seams()))
        XCTAssertTrue(library.ingestJob(for: shoot) === job, "held by the library, not by a sheet")
        XCTAssertTrue(library.startIngest(files, from: card, into: shoot, seams: seams()) === job, "one job per photoshoot; a second start is the same job")
        await job.finished()
        XCTAssertFalse(job.running)
        XCTAssertEqual(job.result?.copied.count, 6)
        XCTAssertEqual(job.bytesTotal, total)
        XCTAssertEqual(job.bytesDone, total)
        XCTAssertEqual(job.filesTotal, 6)
        XCTAssertGreaterThan(job.revision, 0, "the photoshoot's screen reloads on it")
        XCTAssertTrue(library.ingestJob(for: shoot) === job, "the finished job and its summary stay until Done")
    }

    func testProgressLineAndETAWording() {
        XCTAssertEqual(IngestJob.line(done: 1_200_000_000, total: 4_500_000_000),
                       "Copying \(IngestJob.bytes(1_200_000_000)) of \(IngestJob.bytes(4_500_000_000))")
        XCTAssertTrue(IngestJob.bytes(4_500_000_000).hasSuffix("GB"))
        XCTAssertEqual(IngestJob.eta(remaining: 14 * 60 * 100, bytesPerSecond: 100), "about 14 min left")
        XCTAssertEqual(IngestJob.eta(remaining: (2 * 3600 + 5 * 60) * 100, bytesPerSecond: 100), "about 2 h 5 min left")
        XCTAssertEqual(IngestJob.eta(remaining: 30 * 100, bytesPerSecond: 100), "less than a minute left")
        for word in ["import", "session", "project", "add more files"] {
            XCTAssertFalse(IngestJob.line(done: 1, total: 2).lowercased().contains(word))
        }
    }

    func testBytesProgressOnlyRisesAndEndsAtTheTotal() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "Raw Card")
        for n in 1...3 { try raw(card.appending(path: "IMG_000\(n).CR3"), bytes: 3_000_000 + n) }
        var seen: [Int64] = []
        var totals = Set<Int64>()
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, progress: { p in
            seen.append(p.bytesDone)
            totals.insert(p.bytesTotal)
        }, seams: seams())
        XCTAssertEqual(result.copied.count, 3)
        XCTAssertEqual(totals, [9_000_006])
        XCTAssertEqual(seen, seen.sorted(), "never goes back")
        XCTAssertEqual(seen.last, 9_000_006)
        XCTAssertGreaterThan(seen.count, 6, "reported between chunks, not only per file")
    }

    // MARK: 2. Copy first, usable at once, no previews

    func testEachFileIsInPlaceAsSoonAsItIsVerifiedAndTheCopyMakesNoPreviews() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 4)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        var seenEarly = false
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, progress: { p in
            guard p.done == 2, !seenEarly else { return }
            seenEarly = true
            for n in 1...2 {
                let copy = working.appending(path: String(format: "2026-11-14/IMG_%04d.JPG", n))
                XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "\(copy.lastPathComponent) is in place before the run ends")
            }
        }, seams: seams())
        XCTAssertTrue(seenEarly)
        XCTAssertEqual(result.copied.count, 4)
        let cache = PreviewCache.folder(for: shoot)
        XCTAssertEqual(everyFile(under: cache).filter { $0.hasSuffix(".webp") }, [], "previews are the PreviewJob's, after the copy")
    }

    // MARK: 3. The journal and resume

    func testTheJournalRecordsEveryFileWithItsCardSizeAndDate() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 3)
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        let json = try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: IngestJournal.fileName)))
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(json["photoshoot"] as? String, shoot.record.id)
        XCTAssertEqual(json["card"] as? String, "Fake Card")
        XCTAssertEqual(json["status"] as? String, "finished")
        let run = try XCTUnwrap(IngestJournal.read(in: shoot.folder))
        XCTAssertEqual(run.rows.count, 3)
        let row = try XCTUnwrap(run.rows["DCIM/100TEST/IMG_0001.JPG"])
        XCTAssertEqual(row.state, .verified)
        XCTAssertEqual(row.card, "Fake Card")
        XCTAssertEqual(row.target, "2026-11-14/IMG_0001.JPG")
        var info = stat()
        XCTAssertEqual(stat(card.appending(path: "DCIM/100TEST/IMG_0001.JPG").path, &info), 0)
        XCTAssertEqual(row.size, Int64(info.st_size))
        XCTAssertEqual(row.mtime, Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9, accuracy: 1e-6)
        XCTAssertNil(IngestJournal.resumable(in: shoot.folder), "a finished run is not offered again")
    }

    func testResumeSkipsWhatWasVerifiedWithoutReadingItAgain() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 4)
        let before = try snapshot(card)
        let cancel = IngestCancel()
        let first = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, progress: { p in
            if p.done == 2 { cancel.cancel() }
        }, seams: seams())
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(first.copied.count, 2)
        let run = try XCTUnwrap(IngestJournal.resumable(in: shoot.folder))
        XCTAssertEqual(run.status, .stopped)
        XCTAssertEqual(run.verified, 2)
        XCTAssertEqual(run.rows["DCIM/100TEST/IMG_0003.JPG"]?.state, .planned)

        let opened = Recorder()
        var s = seams()
        s.opened = { opened.add($0.lastPathComponent) }
        let rest = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertEqual(Set(opened.all), ["IMG_0003.JPG", "IMG_0004.JPG"], "the two verified files are never read again")
        XCTAssertEqual(rest.copied.count, 2)
        XCTAssertEqual(rest.skipped.count, 2)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 4)
        XCTAssertEqual(try snapshot(card), before, "the card is only ever read")
    }

    func testAFileThatChangedOrLostItsIndexRowIsReadAgain() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 2)
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        // Another modification date: no longer the file the journal verified.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: card.appending(path: "DCIM/100TEST/IMG_0002.JPG").path)
        let opened = Recorder()
        var s = seams()
        s.opened = { opened.add($0.lastPathComponent) }
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertEqual(Set(opened.all), ["IMG_0002.JPG"])
        XCTAssertEqual(again.copied, [], "same name and same bytes: already in this photoshoot")
    }

    func testStopAndCancelEachStopBetweenChunksOnlyStopIsResumable() async throws {
        for cancelling in [false, true] {
            let library = library()
            let shoot = try photoshoot("Rooftops \(cancelling)", in: library)
            let card = root.appending(path: "Big Card \(cancelling)")
            try raw(card.appending(path: "IMG_0001.CR3"), bytes: 1_500_000)
            try sparse(card.appending(path: "IMG_0002.CR3"), bytes: 40 << 20)
            try raw(card.appending(path: "IMG_0003.CR3"), bytes: 1_500_000, seed: 9)
            let chunks = Recorder()
            var s = seams()
            // Review fix: deterministic. The job's own token is what Stop and Cancel set; it is set here, in the copy's
            // thread, at the third piece, with no sleep or second thread involved.
            let cancel = IngestCancel()
            s.beforeWrite = { partial in
                guard partial.lastPathComponent.contains("IMG_0002") else { return }
                chunks.add(partial.lastPathComponent)
                if chunks.all.count == 3 { cancelling ? cancel.abandon() : cancel.cancel() }
            }
            let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, seams: s)
            XCTAssertEqual(chunks.all.count, 3, "stopped at the next piece, not at the end of a 40 MB file")
            XCTAssertEqual(result.stopped, true)
            XCTAssertEqual(result.copied.count, 1)
            XCTAssertEqual(everyFile(under: URL(fileURLWithPath: shoot.record.photoDumpPath)).filter { $0.contains("partial") }, [],
                           "the partial copy went to the (stand-in) Trash")
            let run = try XCTUnwrap(IngestJournal.read(in: shoot.folder))
            XCTAssertEqual(run.status, cancelling ? .cancelled : .stopped)
            XCTAssertEqual(IngestJournal.resumable(in: shoot.folder) == nil, cancelling, "only Stop leaves it to resume")
        }
    }

    func testResumeFromTheJournalAfterARelaunchFinishesTheRest() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 5)
        let cancel = IngestCancel()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, progress: { p in if p.done == 3 { cancel.cancel() } }, seams: seams())
        // A relaunch: nothing in memory but the journal.
        let fresh = self.library()
        XCTAssertNil(fresh.ingestJob(for: shoot))
        guard case let .started(job) = await fresh.resumeIngest(shoot, seams: seams()) else { return XCTFail("not resumed") }
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        XCTAssertEqual(job.filesTotal, 5)
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.status, .finished)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 5)
    }

    // MARK: 4. Safety

    func testFreeSpaceIsCheckedBeforeA64GBCardIsReadAtAll() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "EOS_DIGITAL")
        try sparse(card.appending(path: "DCIM/100CANON/IMG_9999.CR3"), bytes: 64 << 30)
        try jpeg(card.appending(path: "DCIM/100CANON/IMG_0001.JPG"))
        let opened = Recorder()
        var s = seams()
        s.freeSpace = { _ in 10 << 30 }
        s.opened = { opened.add($0.lastPathComponent) }
        // Should the check ever fail, the run stops at its first write rather than fill the disk with 64 GB.
        s.beforeWrite = { _ in throw POSIXError(.ENOSPC) }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertTrue(result.noSpace?.contains("Not enough free space") == true, result.noSpace ?? "nil")
        XCTAssertEqual(result.copied, [])
        XCTAssertEqual(opened.all, [], "nothing on the card was read")
        XCTAssertEqual(everyFile(under: URL(fileURLWithPath: shoot.record.photoDumpPath)), [])
        XCTAssertNil(IngestJournal.read(in: shoot.folder), "no run started")
    }

    func testAFullDiskStopsCleanlyAndResumes() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 4)
        let before = try snapshot(card)
        let opened = Recorder()
        var s = seams()
        s.opened = { opened.add($0.lastPathComponent) }
        s.beforeWrite = { if $0.lastPathComponent.contains("IMG_0003") { throw POSIXError(.ENOSPC) } }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertTrue(result.noSpace?.contains("full") == true, result.noSpace ?? "nil")
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.copied.count, 2)
        XCTAssertFalse(opened.all.contains("IMG_0004.JPG"), "nothing more was tried")
        XCTAssertTrue(result.lines.contains { $0.contains("full") })
        XCTAssertEqual(everyFile(under: URL(fileURLWithPath: shoot.record.photoDumpPath)).filter { $0.contains("partial") }, [])
        XCTAssertEqual(IngestJournal.resumable(in: shoot.folder)?.status, .noSpace)
        XCTAssertEqual(Set(OriginalsIndex.read(in: shoot.folder).keys), Set(result.copied))

        let rest = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        XCTAssertEqual(rest.copied.count, 2)
        XCTAssertEqual(try snapshot(card), before)
    }

    func testARemovedCardStopsSaysSoAndResumesWhenItIsBack() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 4)
        final class Flag: @unchecked Sendable { var removed = false }
        let flag = Flag()
        var s = seams()
        s.readFault = { url in
            if url.lastPathComponent == "IMG_0002.JPG" {
                flag.removed = true
                throw POSIXError(.EIO)
            }
        }
        s.sourcePresent = { _ in !flag.removed }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertTrue(result.cardRemoved)
        XCTAssertEqual(result.copied.count, 1)
        XCTAssertEqual(result.failed, [], "not a failure of the file")
        XCTAssertTrue(result.lines.contains("Card removed. Reinsert it to continue."))
        XCTAssertEqual(PhotoshootIngestWords.cardRemoved, "Card removed. Reinsert it to continue.")
        let run = try XCTUnwrap(IngestJournal.resumable(in: shoot.folder))
        XCTAssertEqual(run.status, .cardRemoved)
        XCTAssertEqual(run.rows["DCIM/100TEST/IMG_0002.JPG"]?.state, .planned)
        XCTAssertEqual(everyFile(under: URL(fileURLWithPath: shoot.record.photoDumpPath)).filter { $0.contains("partial") }, [])

        // Removed between two files: noticed before the next is opened.
        let opened = Recorder()
        var gone = seams()
        gone.sourcePresent = { _ in false }
        gone.opened = { opened.add($0.lastPathComponent) }
        XCTAssertTrue(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: gone).cardRemoved)
        XCTAssertEqual(opened.all, [])

        flag.removed = false
        let rest = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        XCTAssertEqual(rest.copied.count, 3)
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.status, .finished)
    }

    func testTheReadBackAsksForNoCacheEveryTime() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 3)
        let flags = Recorder()
        var s = seams()
        s.readBack = { flags.add($0 ? "nocache" : "cached") }
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s).copied.count, 3)
        XCTAssertEqual(flags.all, ["nocache", "nocache", "nocache"])
    }

    func testTheIndexIsWrittenInBatchesNotPerFile() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card("Busy Card", count: 120)
        Ingest.batchSeconds = .infinity
        let writes = Recorder()
        var s = seams()
        s.indexWritten = { writes.add("w") }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertEqual(result.copied.count, 120)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 120)
        XCTAssertGreaterThanOrEqual(writes.all.count, 2)
        XCTAssertEqual(writes.all.count, 3, "every 50 files and at the end (the 5 s timer set out of reach)")
    }

    func testALargeAndManyFileCardCopiesThrough() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "Simulated Card")
        try sparse(card.appending(path: "DCIM/100CANON/IMG_5000.CR3"), bytes: 256 << 20)
        for n in 1...300 { try raw(card.appending(path: String(format: "DCIM/101CANON/IMG_%04d.CR3", n)), bytes: 2_000 + n, seed: UInt8(n % 200)) }
        Ingest.chunk = 4 << 20
        let job = try XCTUnwrap(library.startIngest(Ingest.candidates(in: card), from: card, into: shoot, seams: seams()))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 301)
        XCTAssertEqual(job.result?.failed, [])
        XCTAssertEqual(job.bytesDone, job.bytesTotal)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 301)
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.verified, 301)
    }

    // MARK: 5. Same name, other bytes

    func testASameNamedDifferentFileGetsASuffixAndTheSameFileIsSkipped() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let a = root.appending(path: "Card A"), b = root.appending(path: "Card B"), c = root.appending(path: "Card C"), d = root.appending(path: "Card D")
        try jpeg(a.appending(path: "DCIM/IMG_0142.JPG"), shade: 0.2)
        try jpeg(b.appending(path: "DCIM/IMG_0142.JPG"), shade: 0.9)
        try jpeg(c.appending(path: "DCIM/IMG_0142.JPG"), shade: 0.6)
        try fm.createDirectory(at: d.appending(path: "DCIM"), withIntermediateDirectories: true)
        try fm.copyItem(at: b.appending(path: "DCIM/IMG_0142.JPG"), to: d.appending(path: "DCIM/IMG_0142.JPG"))

        XCTAssertEqual(Ingest.run(Ingest.candidates(in: a), from: a, into: shoot, seams: seams()).copied, ["2026-11-14/IMG_0142.JPG"])
        let kept = try snapshot(working)
        let second = Ingest.run(Ingest.candidates(in: b), from: b, into: shoot, seams: seams())
        XCTAssertEqual(second.copied, ["2026-11-14/IMG_0142-2.JPG"], "not refused: a suffix")
        XCTAssertEqual(second.failed, [])
        XCTAssertEqual(try Data(contentsOf: working.appending(path: "2026-11-14/IMG_0142-2.JPG")), try Data(contentsOf: b.appending(path: "DCIM/IMG_0142.JPG")))
        for (path, value) in kept { XCTAssertEqual(try snapshot(working)[path], value, "the first is untouched") }
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: c), from: c, into: shoot, seams: seams()).copied, ["2026-11-14/IMG_0142-3.JPG"])

        let index = OriginalsIndex.read(in: shoot.folder)
        XCTAssertEqual(index["2026-11-14/IMG_0142-2.JPG"]?.fileNumber, 142, "the camera's number, from the name on the card")
        XCTAssertEqual(index["2026-11-14/IMG_0142-2.JPG"]?.name, "IMG_0142-2.JPG")

        let before = try snapshot(working)
        let again = Ingest.run(Ingest.candidates(in: b), from: b, into: shoot, seams: seams())
        XCTAssertEqual(again.copied, [])
        XCTAssertEqual(again.skipped.map(\.reason), ["already in this photoshoot"])
        let copyOfB = Ingest.run(Ingest.candidates(in: d), from: d, into: shoot, seams: seams())
        XCTAssertEqual(copyOfB.copied, [], "same name and same hash on another card: already ingested")
        XCTAssertEqual(try snapshot(working), before)
    }

    // MARK: 6. The entry point and words

    func testTheEntryPointIsIngestAnotherCard() throws {
        XCTAssertEqual(PhotoshootIngestWords.ingestAnotherCard, "Import from SD/folder…")
        let view = try String(contentsOf: repo.appending(path: "LightTable/Views/PhotoshootView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("PhotoshootIngestWords.ingestAnotherCard"))
        for folder in ["LightTable/Views", "LightTable/Model", "LightTable/App"] {
            for file in try fm.contentsOfDirectory(at: repo.appending(path: folder), includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertFalse(text.contains("\"Add from a Card or Folder…\""), file.lastPathComponent)
                XCTAssertFalse(text.lowercased().contains("add more files"), file.lastPathComponent)
            }
        }
    }

    // MARK: 7. The stored file

    func testAnUnversionedJournalIsReadAsVersionOneAndKeptBeforeItsFirstWrite() throws {
        let fixtures = repo.appending(path: "LightTableTests/Fixtures/compat")
        let folder = root.appending(path: "Journal", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: IngestJournal.fileName)
        try fm.copyItem(at: fixtures.appending(path: "noversion/ingest-run.json"), to: url)
        let read = try XCTUnwrap(IngestJournal.read(in: folder))
        XCTAssertEqual(read.card, "EOS_DIGITAL")
        XCTAssertEqual(read.rows["DCIM/100CANON/IMG_0142.CR3"]?.state, .verified)
        try IngestJournal.mark(read.status, message: read.message, in: folder)
        XCTAssertEqual(JSONFile.read(url)?["version"] as? Int, 1)
        XCTAssertTrue(fm.fileExists(atPath: JSONFile.backupURL(url, version: 1).path), "kept as v1 first")
        XCTAssertEqual(IngestJournal.read(in: folder)?.rows, read.rows, "meaning kept")
        XCTAssertEqual((JSONFile.read(url)?["files"] as? [String: Any])?.count, 2)
    }

    func testAJournalFromANewerLightTableIsNeitherResumedNorWritten() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let url = shoot.folder.appending(path: IngestJournal.fileName)
        try fm.copyItem(at: repo.appending(path: "LightTableTests/Fixtures/compat/newer/ingest-run.json"), to: url)
        let before = try Data(contentsOf: url)
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.newer, true)
        XCTAssertNil(IngestJournal.resumable(in: shoot.folder))
        let card = try card(count: 1)
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        XCTAssertEqual(result.copied.count, 1, "the copy still runs and is verified")
        XCTAssertEqual(try Data(contentsOf: url), before, "never rewritten")
    }

    // MARK: Review fixes (alpha 50 review)

    private func working(_ shoot: Photoshoot) -> URL { URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true) }

    /// Must-fix 1: a copy gone from the working copy is never "already ingested", by the journal or by name and hash.
    func testACopyGoneFromTheWorkingCopyIsCopiedAgainNotSkipped() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 4)
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams()).copied.count, 4)
        standInTrash()(working(shoot).appending(path: "2026-11-14/IMG_0002.JPG"))
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        XCTAssertEqual(again.copied, ["2026-11-14/IMG_0002.JPG"], "the journal's verified row no longer counts once its copy is gone")
        XCTAssertEqual(again.skipped.count, 3, "the files genuinely there still skip")

        // By name and hash, from another card (another label, so no journal skip): the same.
        let other = root.appending(path: "Copy of the card", directoryHint: .isDirectory)
        try fm.copyItem(at: card, to: other)
        standInTrash()(working(shoot).appending(path: "2026-11-14/IMG_0003.JPG"))
        let byHash = Ingest.run(Ingest.candidates(in: other), from: other, into: shoot, seams: seams())
        XCTAssertEqual(byHash.copied, ["2026-11-14/IMG_0003.JPG"])
        XCTAssertEqual(byHash.skipped.count, 3)
    }

    /// Re-review B: a file he deleted with Batch delete is not brought back, and the summary says so on its own line.
    func testADeletedOriginalIsSkippedAgainAndSaidSeparately() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 3)
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        try OriginalsIndex.markRemoved(["2026-11-14/IMG_0001.JPG"], in: shoot.folder)
        standInTrash()(working(shoot).appending(path: "2026-11-14/IMG_0001.JPG"))
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        XCTAssertEqual(again.copied, [], "never resurrected")
        XCTAssertEqual(again.skipped.filter { $0.reason == PhotoshootIngestWords.deletedEarlier }.map(\.name), ["IMG_0001.JPG"])
        XCTAssertEqual(again.skipped.filter { $0.reason == PhotoshootIngestWords.alreadyHere }.count, 2)
        XCTAssertTrue(again.lines.contains("1 skipped: you deleted these earlier."), "\(again.lines)")
        XCTAssertTrue(again.lines.contains("2 skipped: already in this photoshoot."), "\(again.lines)")
        XCTAssertNotNil(OriginalsIndex.read(in: shoot.folder)["2026-11-14/IMG_0001.JPG"]?.removed, "its row still says removed")

        // The same from another card (by name, size and hash, not the journal).
        let other = root.appending(path: "Copy of the card", directoryHint: .isDirectory)
        try fm.copyItem(at: card, to: other)
        let byHash = Ingest.run(Ingest.candidates(in: other), from: other, into: shoot, seams: seams())
        XCTAssertEqual(byHash.copied, [])
        XCTAssertEqual(byHash.skipped.filter { $0.reason == PhotoshootIngestWords.deletedEarlier }.count, 1)
    }

    /// Re-review B: a row is never replaced silently. A name free on disk whose row is another file's takes the next suffix.
    func testANameFreeOnDiskButHeldByAnotherFilesRowGetsASuffix() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let a = root.appending(path: "Card A"), b = root.appending(path: "Card B")
        try jpeg(a.appending(path: "DCIM/IMG_0142.JPG"), shade: 0.2)
        try jpeg(b.appending(path: "DCIM/IMG_0142.JPG"), shade: 0.9)
        _ = Ingest.run(Ingest.candidates(in: a), from: a, into: shoot, seams: seams())
        let first = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder)["2026-11-14/IMG_0142.JPG"])
        standInTrash()(working(shoot).appending(path: "2026-11-14/IMG_0142.JPG"))
        let result = Ingest.run(Ingest.candidates(in: b), from: b, into: shoot, seams: seams())
        XCTAssertEqual(result.copied, ["2026-11-14/IMG_0142-2.JPG"])
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder)["2026-11-14/IMG_0142.JPG"], first, "A's row is kept as it was")
    }

    func testTheSameFilesNameIsReusedAndItsRowRefreshed() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 1)
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, now: { Date(timeIntervalSince1970: 1_800_000_000) }, seams: seams())
        standInTrash()(working(shoot).appending(path: "2026-11-14/IMG_0001.JPG"))
        let other = root.appending(path: "Other label", directoryHint: .isDirectory)
        try fm.copyItem(at: card, to: other)
        let again = Ingest.run(Ingest.candidates(in: other), from: other, into: shoot, now: { Date(timeIntervalSince1970: 1_900_000_000) }, seams: seams())
        XCTAssertEqual(again.copied, ["2026-11-14/IMG_0001.JPG"], "the same bytes: the same name")
        let row = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder)["2026-11-14/IMG_0001.JPG"])
        XCTAssertEqual(row.ingested, Date(timeIntervalSince1970: 1_900_000_000), "refreshed")
        XCTAssertEqual(row.source, "Other label")
    }

    /// Must-fix 2: a partial file's name is the run's own; something already at it is never followed, written or removed.
    func testSomethingAlreadyAtAPartialPathIsNeverFollowedOrRemoved() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 3)
        let folder = working(shoot).appending(path: "2026-11-14", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let sentinel = root.appending(path: "Sentinel.txt")
        try Data("someone else's".utf8).write(to: sentinel)
        let link = folder.appending(path: ".IMG_0001.JPG.T.lighttable-partial")
        try fm.createSymbolicLink(at: link, withDestinationURL: sentinel)
        let other = folder.appending(path: ".IMG_0002.JPG.T.lighttable-partial")
        try Data("keep".utf8).write(to: other)
        let discarded = Recorder()
        let names = Recorder()
        var s = seams()
        s.partialTag = "T"
        s.discard = { discarded.add($0.lastPathComponent) }
        s.beforeWrite = { names.add($0.lastPathComponent) }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertEqual(result.copied, ["2026-11-14/IMG_0003.JPG"])
        XCTAssertEqual(Set(result.failed.map(\.name)), ["IMG_0001.JPG", "IMG_0002.JPG"])
        XCTAssertEqual(discarded.all, [], "nothing it did not make is given up")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), sentinel.path, "the link is still the link")
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "someone else's")
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "keep")
        XCTAssertEqual(Set(names.all), [".IMG_0003.JPG.T.lighttable-partial"])
    }

    func testOnlyTheRunsOwnPartialFileIsEverGivenUp() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 2)
        let aside = root.appending(path: "Aside", directoryHint: .isDirectory)
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        let discarded = Recorder()
        var s = seams()
        s.partialTag = "T"
        s.discard = { discarded.add($0.lastPathComponent) }
        // Mid-copy, our partial file is swapped for another file at the same name; then the disk fills up.
        s.beforeWrite = { partial in
            guard partial.lastPathComponent.contains("IMG_0002"), !FileManager.default.fileExists(atPath: aside.appending(path: "ours").path) else { return }
            try FileManager.default.moveItem(at: partial, to: aside.appending(path: "ours"))
            try Data("not LightTable's".utf8).write(to: partial)
            throw POSIXError(.ENOSPC)
        }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertNotNil(result.noSpace)
        XCTAssertEqual(discarded.all, [], "another file at our partial name is never given up")
        let swapped = working(shoot).appending(path: "2026-11-14/.IMG_0002.JPG.T.lighttable-partial")
        XCTAssertEqual(try String(contentsOf: swapped, encoding: .utf8), "not LightTable's")
    }

    func testASecondIngestIntoTheSameWorkingCopyIsRefused() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let twin = Photoshoot(folder: root.appending(path: "Twin record", directoryHint: .isDirectory), record: shoot.record)
        let card = try card(count: 2)
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        var s = seams()
        s.beforeWrite = { partial in
            guard partial.lastPathComponent.contains("IMG_0001") else { return }
            entered.signal()
            gate.wait()
        }
        let first = try XCTUnwrap(library.startIngest(Ingest.candidates(in: card), from: card, into: shoot, seams: s))
        await Task.detached { entered.wait() }.value
        XCTAssertNil(library.startIngest(Ingest.candidates(in: card), from: card, into: twin, seams: seams()), "one ingest per working copy")
        XCTAssertNil(library.ingestJob(for: twin))
        XCTAssertNotNil(library.ingestRefusal)
        gate.signal()
        gate.signal()
        await first.finished()
        XCTAssertEqual(first.result?.copied.count, 2)
    }

    /// Must-fix 3: a read-only partial file an earlier run left is reported once in the summary and never touched.
    func testAStalePartialFileIsReportedAndLeftAsItIs() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let folder = working(shoot).appending(path: "2026-11-14", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = folder.appending(path: ".IMG_0009.JPG.lighttable-partial")
        try Data("half a photo".utf8).write(to: stale)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: stale.path)
        let before = try fm.attributesOfItem(atPath: stale.path)
        let card = try card(count: 1)
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams())
        XCTAssertEqual(result.staleParts, ["2026-11-14/.IMG_0009.JPG.lighttable-partial"])
        XCTAssertEqual(result.lines.filter { $0.contains("partial") }.count, 1, "said once")
        let after = try fm.attributesOfItem(atPath: stale.path)
        XCTAssertEqual(after[.modificationDate] as? Date, before[.modificationDate] as? Date)
        XCTAssertEqual((after[.posixPermissions] as? NSNumber)?.intValue, 0o444)
        XCTAssertEqual(try String(contentsOf: stale, encoding: .utf8), "half a photo")
    }

    /// Must-fix 4: in the photoshoot's status slot, Stop comes first and the changing text has a fixed width after it.
    func testTheStopLinkComesBeforeTheChangingText() throws {
        // JOBS1: every job's progress, the ingest's included, is drawn by the shared row in JobProgress.swift.
        let view = try String(contentsOf: repo.appending(path: "LightTable/Views/JobProgress.swift"), encoding: .utf8)
        let block = try XCTUnwrap(view.range(of: "private struct JobWordsRow"))
        let rest = String(view[block.upperBound...].prefix(1200))
        let stop = try XCTUnwrap(rest.range(of: "stop.run()"))
        let eta = try XCTUnwrap(rest.range(of: "Text(job.step)"))
        XCTAssertLessThan(stop.lowerBound, eta.lowerBound, "Stop first, so the text after it can't push it")
        XCTAssertTrue(rest.contains("PhotoshootIngestWords.statusWidth"), "the changing text has a fixed width")
    }

    /// Must-fix 5: three different reasons Resume can't run, each said as itself.
    func testResumeSaysWhyItCannot() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        guard case let .refused(nothing) = await library.resumeIngest(shoot, seams: seams()) else { return XCTFail() }
        XCTAssertEqual(nothing, PhotoshootIngestWords.nothingToResume)

        let card = try card(count: 3)
        let cancel = IngestCancel()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, progress: { p in if p.done == 1 { cancel.cancel() } }, seams: seams())
        var gone = seams()
        gone.sourcePresent = { _ in false }
        guard case let .refused(removed) = await library.resumeIngest(shoot, seams: gone) else { return XCTFail() }
        XCTAssertEqual(removed, PhotoshootIngestWords.cardRemoved)

        let url = IngestJournal.url(in: shoot.folder)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["version"] = 2
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        guard case let .refused(newer) = await library.resumeIngest(shoot, seams: seams()) else { return XCTFail() }
        XCTAssertEqual(newer, PhotoshootIngestWords.newerJournal)
        XCTAssertEqual(Set([nothing, removed, newer]).count, 3)
    }

    /// Must-fix 6: Resume and Don't Resume read and write the journal off the main thread.
    func testResumeAndDontResumeKeepTheJournalOffTheMainThread() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 3)
        func stoppedRun() {
            let cancel = IngestCancel()
            _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, progress: { p in if p.done == 1 { cancel.cancel() } },
                           seams: seams())
        }
        stoppedRun()
        let onMain = Recorder()
        IngestJournal.ioObserver = { onMain.add($0 ? "main" : "off") }
        guard case let .started(job) = await library.resumeIngest(shoot, seams: seams()) else { return XCTFail() }
        await job.finished()
        IngestJournal.ioObserver = nil
        standInTrash()(working(shoot).appending(path: "2026-11-14/IMG_0003.JPG"))
        stoppedRun()
        IngestJournal.ioObserver = { onMain.add($0 ? "main" : "off") }
        await IngestJournal.dontResume(in: shoot.folder)
        IngestJournal.ioObserver = nil
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.status, .cancelled)
        XCTAssertFalse(onMain.all.isEmpty)
        XCTAssertFalse(onMain.all.contains("main"), "\(onMain.all)")
    }

    func testStopAndCancelSetTheJobsOwnToken() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 1)
        let gate = DispatchSemaphore(value: 0)
        var s = seams()
        s.beforeWrite = { _ in gate.wait() }
        let job = try XCTUnwrap(library.startIngest(Ingest.candidates(in: card), from: card, into: shoot, seams: s))
        job.stop()
        XCTAssertTrue(job.token.isCancelled)
        XCTAssertFalse(job.token.isAbandoned)
        job.cancel()
        XCTAssertTrue(job.token.isAbandoned)
        gate.signal()
        await job.finished()
        XCTAssertEqual(job.result?.stopped, true)
    }

    // MARK: Review: the cheap ones

    func testProgressIsThrottledEvenWhenTheFileNumberChanges() {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1000) }
        let clock = Clock()
        let delivered = Recorder()
        let relay = ProgressRelay(clock: { clock.now }, deliver: { delivered.add("\($0.done)") })
        for n in 0..<1000 { relay.send(IngestProgress(done: n, total: 1000, name: "")) }
        XCTAssertEqual(delivered.all, ["0"], "a thousand skipped files in one instant: one update")
        clock.now += 0.25
        relay.send(IngestProgress(done: 1000, total: 1000, name: ""))
        XCTAssertEqual(delivered.all, ["0", "1000"])
    }

    /// Re-review C: every file not verified in the journal counts, and 1 GB is kept free.
    func testFreeSpaceCountsEveryFileAndKeepsAGigabyte() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let first = root.appending(path: "Body One"), second = root.appending(path: "Body Two")
        for n in 1...3 {
            try raw(first.appending(path: "IMG_000\(n).CR3"), bytes: 100_000, seed: 1)
            try raw(second.appending(path: "IMG_000\(n).CR3"), bytes: 100_000, seed: 2)
        }
        _ = Ingest.run(Ingest.candidates(in: first), from: first, into: shoot, seams: seams())
        var s = seams()
        s.freeSpace = { _ in (1 << 30) + 300_000 - 1 }
        let refused = Ingest.run(Ingest.candidates(in: second), from: second, into: shoot, seams: s)
        XCTAssertNotNil(refused.noSpace, "same names and sizes, other bytes: counted in full, and a gigabyte kept")
        XCTAssertTrue(refused.noSpace?.contains("plus 1 GB kept free") == true, refused.noSpace ?? "")
        XCTAssertEqual(refused.copied, [])
        s.freeSpace = { _ in (1 << 30) + 300_000 }
        XCTAssertEqual(Ingest.run(Ingest.candidates(in: second), from: second, into: shoot, seams: s).copied.count, 3)
        // Files the journal verified need nothing.
        s.freeSpace = { _ in 1 << 30 }
        XCTAssertNil(Ingest.run(Ingest.candidates(in: second), from: second, into: shoot, seams: s).noSpace, "the journal verified all three")
    }

    func testAFileThatChangesOnTheCardAfterTheListingIsNotRecorded() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 2)
        let changed = card.appending(path: "DCIM/100TEST/IMG_0002.JPG")
        var s = seams()
        s.opened = { url in
            if url.lastPathComponent == "IMG_0002.JPG" {
                try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: changed.path)
            }
        }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        XCTAssertEqual(result.copied, ["2026-11-14/IMG_0001.JPG"])
        XCTAssertEqual(result.failed.map(\.name), ["IMG_0002.JPG"])
        XCTAssertTrue(result.failed.first?.reason.contains("changed") == true, result.failed.first?.reason ?? "")
        XCTAssertNil(OriginalsIndex.read(in: shoot.folder)["2026-11-14/IMG_0002.JPG"])
    }

    func testTheJournalKeepsTheCardsVolumeAndAnotherVolumeIsNotTheSameCard() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 2)
        var a = seams()
        a.volumeID = { _ in "UUID-A" }
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: a)
        XCTAssertEqual(JSONFile.read(IngestJournal.url(in: shoot.folder))?["volumeUUID"] as? String, "UUID-A")
        XCTAssertEqual(IngestJournal.read(in: shoot.folder)?.volume, "UUID-A")
        let opened = Recorder()
        var b = seams()
        b.volumeID = { _ in "UUID-B" }
        b.opened = { opened.add($0.lastPathComponent) }
        let again = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: b)
        XCTAssertEqual(Set(opened.all), ["IMG_0001.JPG", "IMG_0002.JPG"], "same label, another volume: checked by hash, not trusted")
        XCTAssertEqual(again.copied, [])
    }

    func testAFailedRenameSaysWhyFromErrno() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 1)
        let target = working(shoot).appending(path: "2026-11-14/IMG_0001.JPG")
        var s = seams()
        s.beforeRename = { _ in try? Data("arrived meanwhile".utf8).write(to: target) }
        let result = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: s)
        let reason = try XCTUnwrap(result.failed.first?.reason)
        XCTAssertTrue(reason.contains(String(cString: strerror(EEXIST))), reason)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "arrived meanwhile", "nothing was overwritten")
    }

    // MARK: Re-review fixes

    /// A: two Resumes at once start one job.
    func testTwoResumesAtOnceStartExactlyOneJob() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 3)
        let cancel = IngestCancel()
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, cancel: cancel, progress: { p in if p.done == 1 { cancel.cancel() } }, seams: seams())
        async let a = library.resumeIngest(shoot, seams: seams())
        async let b = library.resumeIngest(shoot, seams: seams())
        let outcomes = await [a, b]
        var jobs: [IngestJob] = []
        for case let .started(job) in outcomes { jobs.append(job) }
        XCTAssertEqual(jobs.count, 1, "\(outcomes)")
        for job in jobs { await job.finished() }
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, 3)
        XCTAssertFalse(library.isResuming(shoot))
    }

    /// A: a resume into a working copy another photoshoot is ingesting into is refused, and the other way round.
    func testResumeIntoAWorkingCopyAnotherPhotoshootIsIngestingIsRefused() async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let twin = Photoshoot(folder: root.appending(path: "Twin record", directoryHint: .isDirectory), record: shoot.record)
        let card = try card(count: 2)
        let gate = DispatchSemaphore(value: 0), entered = DispatchSemaphore(value: 0)
        var s = seams()
        s.beforeWrite = { if $0.lastPathComponent.contains("IMG_0001") { entered.signal(); gate.wait() } }
        let first = try XCTUnwrap(library.startIngest(Ingest.candidates(in: card), from: card, into: shoot, seams: s))
        await Task.detached { entered.wait() }.value
        guard case let .refused(why) = await library.resumeIngest(twin, seams: seams()) else { gate.signal(); return XCTFail("resumed") }
        XCTAssertEqual(why, PhotoshootIngestWords.busyWorkingCopy)
        gate.signal()
        await first.finished()
    }

    /// D: the same working copy reached through a link.
    func testTheSameWorkingCopyThroughALinkIsBusy() async throws {
        try await busyCheck { dumpPath in
            let link = self.root.appending(path: "Link to dump")
            try self.fm.createSymbolicLink(atPath: link.path, withDestinationPath: dumpPath)
            return link.path
        }
    }

    /// D: the same working copy spelled in another case, on a volume that ignores case (skipped, saying so, elsewhere).
    func testTheSameWorkingCopyInAnotherCaseIsBusyOnACaseInsensitiveVolume() async throws {
        let probe = try photoshoot("Probe", in: library())
        let caseSensitive = try XCTUnwrap(URL(fileURLWithPath: probe.record.photoDumpPath)
            .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames)
        if caseSensitive { throw XCTSkip("the temporary folder's volume is case-sensitive, so two spellings are two folders") }
        try await busyCheck { $0.uppercased() }
    }

    private func busyCheck(_ otherSpelling: (String) throws -> String) async throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        var other = shoot.record
        other.photoDumpPath = try otherSpelling(shoot.record.photoDumpPath)
        let card = try card(count: 1)
        let gate = DispatchSemaphore(value: 0), entered = DispatchSemaphore(value: 0)
        var s = seams()
        s.beforeWrite = { _ in entered.signal(); gate.wait() }
        let first = try XCTUnwrap(library.startIngest(Ingest.candidates(in: card), from: card, into: shoot, seams: s))
        await Task.detached { entered.wait() }.value
        let twin = Photoshoot(folder: root.appending(path: "Other record", directoryHint: .isDirectory), record: other)
        XCTAssertNil(library.startIngest(Ingest.candidates(in: card), from: card, into: twin, seams: seams()), other.photoDumpPath)
        gate.signal()
        await first.finished()
    }

    /// E: a run on a volume with no UUID does not keep the last card's.
    func testAVolumeUUIDIsClearedWhenTheNewRunHasNone() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = try card(count: 1)
        var a = seams()
        a.volumeID = { _ in "UUID-A" }
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: a)
        var none = seams()
        none.volumeID = { _ in nil }
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: none)
        XCTAssertNil(JSONFile.read(IngestJournal.url(in: shoot.folder))?["volumeUUID"])
        XCTAssertNil(IngestJournal.read(in: shoot.folder)?.volume)
    }

    /// F: the slot's changing text fits its fixed width at its longest.
    func testTheSlotTextFitsItsWidth() {
        XCTAssertEqual(IngestJob.slotEta(remaining: (2 * 3600 + 15 * 60) * 100, bytesPerSecond: 100), "2 h 15 min left")
        XCTAssertEqual(IngestJob.slotEta(remaining: 14 * 60 * 100, bytesPerSecond: 100), "14 min left")
        XCTAssertEqual(IngestJob.slotEta(remaining: 30 * 100, bytesPerSecond: 100), "under 1 min left")
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        for text in [IngestJob.slotEta(remaining: (23 * 3600 + 59 * 60) * 100, bytesPerSecond: 100), IngestJob.slotFiles(done: 12_345, total: 12_345),
                     "under 1 min left"] {
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width, PhotoshootIngestWords.statusWidth, "\(text) is \(width) wide")
        }
    }
}
