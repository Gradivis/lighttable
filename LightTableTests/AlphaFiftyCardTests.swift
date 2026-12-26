//
//  AlphaFiftyCardTests.swift
//  LightTableTests
//
//  Alpha 50, card selection: the ingest sheet marks card files already in the photoshoot
//  or deleted earlier (from originals.json, by name and size, no hashing), leaves them unticked and out of Tick All,
//  ticks a ⇧-click range in the order shown, groups by day or by the card's own folders, and copies only what is
//  ticked. Fake cards in temporary folders under one prefix; nothing is deleted (a stand-in Trash moves files aside).
//

import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaFiftyCardTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var dump: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha50Tests/cards-\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        dump = root.appending(path: "Photo Dump Folder")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), dump.appending(path: "Clients"), root.appending(path: "Stand-in Trash")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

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

    private func photoshoot(in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func raw(_ url: URL, bytes: Int, seed: Int = 7, modified: Date? = nil) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) }).write(to: url)
        if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    private func trash(_ url: URL) throws {
        try fm.moveItem(at: url, to: root.appending(path: "Stand-in Trash/\(UUID().uuidString)-\(url.lastPathComponent)"))
    }

    private var seams: IngestSeams {
        var s = IngestSeams()
        s.freeSpace = { _ in 1 << 40 }
        s.discard = { _ in }
        return s
    }

    private func file(_ name: String, _ size: Int64, mark: CardMark = .none, folder: String = "DCIM/100CANON") -> CardFile {
        CardFile(url: root.appending(path: "Card/\(folder)/\(name)"), rel: "\(folder)/\(name)", size: size, modified: Date(timeIntervalSince1970: 1_800_000_000), mark: mark)
    }

    // MARK: Marks

    func testEachCardFileIsMarkedFromTheIndexByNameAndSize() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        for n in 1...3 { try raw(card.appending(path: "DCIM/100CANON/IMG_000\(n).CR3"), bytes: 10_000 + n, modified: day) }
        _ = Ingest.run(Ingest.candidates(in: card), from: card, into: shoot, seams: seams)
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let dayFolder = try XCTUnwrap(try fm.contentsOfDirectory(atPath: working.path).first { !$0.hasPrefix(".") })
        try OriginalsIndex.markRemoved(["\(dayFolder)/IMG_0001.CR3"], in: shoot.folder)
        try trash(working.appending(path: "\(dayFolder)/IMG_0001.CR3"))
        try trash(working.appending(path: "\(dayFolder)/IMG_0003.CR3"))
        try raw(card.appending(path: "DCIM/100CANON/IMG_0004.CR3"), bytes: 10_004, modified: day)
        try raw(card.appending(path: "DCIM/101CANON/IMG_0002.CR3"), bytes: 99, modified: day)

        let files = try XCTUnwrap(CardListing.read(card, shoot: shoot), "alpha 55: nil only while originals.json can't be read")
        let marks = Dictionary(uniqueKeysWithValues: files.map { ($0.rel, $0.mark) })
        XCTAssertEqual(marks["DCIM/100CANON/IMG_0002.CR3"], .alreadyHere)
        XCTAssertEqual(marks["DCIM/100CANON/IMG_0001.CR3"], .deletedEarlier)
        XCTAssertEqual(marks["DCIM/100CANON/IMG_0003.CR3"], CardMark.none, "its copy is gone and its row not removed: not here")
        XCTAssertEqual(marks["DCIM/100CANON/IMG_0004.CR3"], CardMark.none)
        XCTAssertEqual(marks["DCIM/101CANON/IMG_0002.CR3"], CardMark.none, "same name, another size")
        XCTAssertEqual(CardMark.alreadyHere.label, "Already in this photoshoot")
        XCTAssertEqual(CardMark.deletedEarlier.label, "Deleted earlier")
        XCTAssertEqual(files.count, 5, "every image on the card, marked or not")
    }

    /// Review: the same name and size from another body (uncompressed raw, a reset counter) is not "already here":
    /// the date and the card's label must match too, as Ingest's own rules need; else it stays unmarked for Ingest's
    /// hash to decide.
    func testASameNamedSameSizedFileFromAnotherBodyIsNotMarked() throws {
        let library = library()
        let shoot = try photoshoot(in: library)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let first = root.appending(path: "A/Card", directoryHint: .isDirectory)
        try raw(first.appending(path: "DCIM/100CANON/IMG_0001.CR3"), bytes: 10_000, seed: 1, modified: day)
        _ = Ingest.run(Ingest.candidates(in: first), from: first, into: shoot, seams: seams)
        func mark(_ card: URL) -> CardMark? { CardListing.read(card, shoot: shoot)?.first?.mark }

        let otherBody = root.appending(path: "B/Card", directoryHint: .isDirectory)
        try raw(otherBody.appending(path: "DCIM/100CANON/IMG_0001.CR3"), bytes: 10_000, seed: 2, modified: day.addingTimeInterval(3600))
        XCTAssertEqual(mark(otherBody), CardMark.none, "same name, same size, another time and other bytes")
        let sameTimeOtherBytes = root.appending(path: "E/Card", directoryHint: .isDirectory)
        try raw(sameTimeOtherBytes.appending(path: "DCIM/100CANON/IMG_0001.CR3"), bytes: 10_000, seed: 3, modified: day.addingTimeInterval(1))
        XCTAssertEqual(mark(sameTimeOtherBytes), CardMark.none, "a second apart is another file")

        let same = root.appending(path: "C/Card", directoryHint: .isDirectory)
        try fm.createDirectory(at: same.appending(path: "DCIM/100CANON"), withIntermediateDirectories: true)
        try fm.copyItem(at: first.appending(path: "DCIM/100CANON/IMG_0001.CR3"), to: same.appending(path: "DCIM/100CANON/IMG_0001.CR3"))
        XCTAssertEqual(mark(same), .alreadyHere, "the true file: name, size, date and card")
        let otherLabel = root.appending(path: "D/Another card", directoryHint: .isDirectory)
        try fm.createDirectory(at: otherLabel.appending(path: "DCIM/100CANON"), withIntermediateDirectories: true)
        try fm.copyItem(at: first.appending(path: "DCIM/100CANON/IMG_0001.CR3"), to: otherLabel.appending(path: "DCIM/100CANON/IMG_0001.CR3"))
        XCTAssertEqual(mark(otherLabel), CardMark.none, "the row records another card")

        // The same rules for Deleted earlier.
        let working = URL(fileURLWithPath: shoot.record.photoDumpPath)
        let path = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).keys.first)
        try OriginalsIndex.markRemoved([path], in: shoot.folder)
        try trash(working.appending(path: path))
        XCTAssertEqual(mark(same), .deletedEarlier)
        XCTAssertEqual(mark(otherBody), CardMark.none)
        XCTAssertEqual(mark(otherLabel), CardMark.none)
    }

    // MARK: Review: the preview column, thumbnails, the layout

    /// A slow answer for a photo no longer shown never lands, and the old one is cleared at once.
    func testOnlyTheLatestLoadLands() async throws {
        let latest = LatestLoad<String, String>()
        let hold = DispatchSemaphore(value: 0)
        let slow = Task { await latest.load("A") { _ in await Task.detached { hold.wait() }.value; return "a" } }
        await Task.yield()
        await latest.load("B") { _ in "b" }
        XCTAssertEqual(latest.value, "b")
        hold.signal()
        await slow.value
        XCTAssertEqual(latest.key, "B")
        XCTAssertEqual(latest.value, "b", "A's late answer was dropped")
        let hold2 = DispatchSemaphore(value: 0)
        let pending = Task { await latest.load("C") { _ in await Task.detached { hold2.wait() }.value; return "c" } }
        await Task.yield()
        XCTAssertNil(latest.value, "cleared when the photo changes, not left showing B")
        hold2.signal()
        await pending.value
        XCTAssertEqual(latest.value, "c")
    }

    func testACardThumbnailUsesTheCamerasEmbeddedJPEG() throws {
        let sample = try RealSample.cr2()
        let started = Date()
        let made = try XCTUnwrap(Thumbnails.makeThumbnailRoute(sample, size: Thumbnails.pixelSize))
        print("CR2 thumbnail: embedded \(made.embedded), \(made.image.width) x \(made.image.height), \(Date().timeIntervalSince(started)) s")
        XCTAssertTrue(made.embedded, "the camera's own JPEG, not a raw develop")
        XCTAssertEqual(max(made.image.width, made.image.height), Thumbnails.pixelSize)
        XCTAssertGreaterThan(Thumbnails.memoryCostLimit, 0, "the memory cache is capped by cost too")
        XCTAssertLessThanOrEqual(Thumbnails.memoryCostLimit, 512 << 20)
    }

    func testAThumbnailTooSmallInTheFileIsMadeFromTheImage() throws {
        let url = root.appending(path: "Small thumb/IMG_0001.JPG")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 1200, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationEmbedThumbnail: true] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let made = try XCTUnwrap(Thumbnails.makeThumbnailRoute(url, size: Thumbnails.pixelSize))
        XCTAssertFalse(made.embedded, "a 160-pixel EXIF thumbnail is too small for a 720-pixel tile")
        XCTAssertEqual(max(made.image.width, made.image.height), Thumbnails.pixelSize)
    }

    func testTheGroupedListIsWorkedOutOnceNotOnEachTick() throws {
        let a = file("IMG_0001.CR3", 1, folder: "DCIM/101CANON"), b = file("IMG_0002.CR3", 2, folder: "DCIM/100CANON")
        let layout = CardLayout(files: [a, b], grouping: .folder)
        XCTAssertEqual(layout.groups, CardListing.groups([a, b], by: .folder))
        XCTAssertEqual(layout.order.map(\.name), ["IMG_0002.CR3", "IMG_0001.CR3"])
        XCTAssertEqual(layout.file(a.url), a)
        XCTAssertNil(layout.file(nil))
        let view = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Views/AddOriginals.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("@State private var layout"), "kept in state, made again only when the files or the grouping change")
        XCTAssertFalse(view.contains("private var groups: [CardGroup] {"), "never worked out on each redraw")
    }

    // MARK: Ticks

    func testMarkedFilesStartUntickedAndTickAllLeavesThemOut() {
        let files = [file("A.CR3", 10), file("B.CR3", 20, mark: .alreadyHere), file("C.CR3", 30, mark: .deletedEarlier), file("D.CR3", 40)]
        var ticks = CardTicks()
        XCTAssertEqual(ticks.count, 0, "nothing is ticked until he ticks it")
        ticks.tickAll(files)
        XCTAssertEqual(ticks.chosen(in: files), [files[0].url, files[3].url])
        ticks.click(files[1], extending: false, order: files)
        XCTAssertTrue(ticks.contains(files[1].url), "a marked file can still be ticked on purpose")
        ticks.untick(files)
        XCTAssertEqual(ticks.count, 0)
    }

    func testShiftClickTicksTheRangeInTheOrderShown() {
        let files = (1...6).map { file("IMG_000\($0).CR3", Int64($0)) }
        var order = files
        order[3].mark = .alreadyHere
        var ticks = CardTicks()
        ticks.click(order[1], extending: false, order: order)
        ticks.click(order[4], extending: true, order: order)
        XCTAssertEqual(ticks.chosen(in: order), [order[1].url, order[2].url, order[4].url], "the marked one in between stays unticked")
        XCTAssertEqual(ticks.last, order[4].url)
        // Backwards, from the last one clicked.
        ticks.tickNone()
        ticks.click(order[5], extending: false, order: order)
        ticks.click(order[3], extending: true, order: order)
        XCTAssertEqual(ticks.chosen(in: order), [order[3].url, order[4].url, order[5].url], "the one clicked is ticked even when marked")
    }

    func testTheFooterSaysHowManyAndHowBigAndCopyTakesOnlyThose() async throws {
        let files = [file("A.CR3", 1_000_000), file("B.CR3", 2_000_000), file("C.CR3", 4_000_000)]
        var ticks = CardTicks()
        ticks.click(files[0], extending: false, order: files)
        ticks.click(files[2], extending: false, order: files)
        XCTAssertEqual(ticks.bytes(of: files), 5_000_000)
        XCTAssertEqual(ticks.summary(of: files), "2 ticked · \(IngestJob.bytes(5_000_000))")
        XCTAssertEqual(ticks.chosen(in: files), [files[0].url, files[2].url])

        let library = library()
        let shoot = try photoshoot(in: library)
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        for f in files { try raw(f.url, bytes: 1_000 + Int(f.size % 7)) }
        let job = try XCTUnwrap(library.startIngest(ticks.chosen(in: files), from: card, into: shoot, seams: seams))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        XCTAssertFalse(job.result?.copied.contains { $0.hasSuffix("B.CR3") } ?? true)
    }

    // MARK: Grouping

    func testGroupingByTheCardsFoldersOrByDay() {
        let a = file("IMG_0001.CR3", 1, folder: "DCIM/101CANON"), b = file("IMG_0002.CR3", 2, folder: "DCIM/100CANON"),
            c = file("IMG_0003.CR3", 3, folder: "DCIM/100CANON")
        let byFolder = CardListing.groups([a, b, c], by: .folder)
        XCTAssertEqual(byFolder.map(\.title), ["DCIM/100CANON", "DCIM/101CANON"])
        XCTAssertEqual(byFolder.map { $0.files.map(\.name) }, [["IMG_0002.CR3", "IMG_0003.CR3"], ["IMG_0001.CR3"]])
        XCTAssertEqual(CardListing.groups([a, b, c], by: .day).count, 1, "all three on one day")
        XCTAssertEqual(CardGrouping.allCases.map(\.rawValue), ["By Day", "By Folder"])
        let top = CardFile(url: root.appending(path: "Card/IMG_9.CR3"), rel: "IMG_9.CR3", size: 1, modified: .now)
        XCTAssertEqual(CardListing.groups([top], by: .folder).map(\.title), ["Top of the card or folder"])
    }
}
