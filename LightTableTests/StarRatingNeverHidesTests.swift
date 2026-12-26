//
//  StarRatingNeverHidesTests.swift
//  LightTableTests
//
//  Diagnosis test: a star rating on a Finals photo must never hide it. Marks are written to picks.json only, the
//  default filter passes every rating, and the key a mark is written under is the key the Finals listing yields.
//  Fake photoshoots in a temporary folder of the test's own; nothing is ever deleted or moved to the Trash.
//

import XCTest

@MainActor
final class StarRatingNeverHidesTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableStarVisible-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    /// A photoshoot folder holding a Finals folder with one small file at `relative` (a subfolder is created).
    private func shoot(finals relative: String = "Lone Final.jpg") throws -> (shoot: Photoshoot, finals: URL, file: URL) {
        let folder = root.appending(path: "Shoot-\(UUID().uuidString)", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        let file = finals.appending(path: relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: file)
        let shoot = Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-star", "name": "Star"]))
        return (shoot, finals, file)
    }

    // MARK: 1. The marks write touches no photo

    func testFourStarsOnTheLoneFinalsPhotoKeepsItListedAndRated() throws {
        let fixture = try shoot()
        let key = Originals.key(fixture.file, in: fixture.finals)
        XCTAssertEqual(Originals.list(fixture.finals.path).files.count, 1, "precondition: the Finals photo is listed")
        let before = try Data(contentsOf: fixture.file)

        let read = try XCTUnwrap(PhotoshootPicks.mark([key], .rating(4), side: .finals, in: fixture.shoot.folder, photoshoot: "shoot-star"))

        XCTAssertEqual(read.ratings[.finals]?[key], 4)
        XCTAssertEqual(read.rating(key, side: .finals), 4)
        let after = Originals.list(fixture.finals.path)
        XCTAssertEqual(after.files.map { Originals.key($0, in: fixture.finals) }, [key], "the rated photo is still in the Finals listing")
        XCTAssertEqual(try Data(contentsOf: fixture.file), before, "a marks write touches no photo file")
        let reread = try XCTUnwrap(PhotoshootPicks.readChecked(in: fixture.shoot.folder))
        XCTAssertEqual(reread.ratings[.finals]?[key], 4, "re-read from disk")
    }

    // MARK: 2. The default filter passes every rating

    func testTheDefaultFilterPassesEveryRatingWithNoFlags() {
        let filter = PhotoMarksFilter()
        XCTAssertEqual(filter.minRating, 0)
        XCTAssertEqual(filter.content, .any)
        for stars in 0...5 {
            XCTAssertTrue(filter.passes(rating: stars, content: []), "\(stars) stars must pass the default filter")
        }
    }

    /// The manual-only filter: a rating is hidden only when the person raises "at least N stars" above it.
    func testARatingIsOnlyHiddenWhenTheMinimumIsRaisedAboveIt() {
        for minimum in 0...5 {
            let filter = PhotoMarksFilter(minRating: minimum)
            for stars in 0...5 {
                XCTAssertEqual(filter.passes(rating: stars, content: []), stars >= minimum, "rating \(stars), minimum \(minimum)")
            }
        }
        XCTAssertTrue(PhotoMarksFilter(minRating: 4).passes(rating: 4, content: []))
    }

    /// SM1: "exactly" shows only that many stars; no stars chosen still shows everything.
    func testExactlyShowsOnlyThatRating() {
        for chosen in 0...5 {
            let filter = PhotoMarksFilter(minRating: chosen, ratingMatch: .exactly)
            for stars in 0...5 {
                XCTAssertEqual(filter.passes(rating: stars, content: []), chosen == 0 || stars == chosen, "rating \(stars), exactly \(chosen)")
            }
        }
        XCTAssertEqual(PhotoMarksFilter().ratingMatch, .atLeast, "and above stays the default")
        XCTAssertFalse(RatingMatch.exactly.passes(5, stars: 3))
        XCTAssertTrue(RatingMatch.atLeast.passes(5, stars: 3))
    }

    // MARK: 3. Through the Library

    func testLibraryMarkLeavesTheFinalsPhotoListedAndRated() async throws {
        let library = library()
        let fixture = try shoot()
        let key = Originals.key(fixture.file, in: fixture.finals)
        await library.reloadPicks(of: fixture.shoot)

        try await library.mark([key], .rating(4), side: .finals, in: fixture.shoot).value

        XCTAssertEqual(library.ratings(.finals, of: fixture.shoot), [key: 4])
        XCTAssertEqual(Originals.list(fixture.finals.path).files.count, 1)
        XCTAssertTrue(PhotoMarksFilter().passes(rating: library.ratings(.finals, of: fixture.shoot)[key] ?? 0, content: library.content(.finals, of: fixture.shoot)[key] ?? []))
    }

    // MARK: 4. Sides are separate

    func testARatingOnOneSideIsNotOnTheOther() throws {
        let fixture = try shoot()
        let key = Originals.key(fixture.file, in: fixture.finals)

        var read = try XCTUnwrap(PhotoshootPicks.mark([key], .rating(4), side: .originals, in: fixture.shoot.folder, photoshoot: "shoot-star"))
        XCTAssertEqual(read.rating(key, side: .originals), 4)
        XCTAssertEqual(read.rating(key, side: .finals), 0, "an Originals rating is not a Finals rating")

        read = try XCTUnwrap(PhotoshootPicks.mark([key], .rating(2), side: .finals, in: fixture.shoot.folder, photoshoot: "shoot-star"))
        XCTAssertEqual(read.rating(key, side: .finals), 2)
        XCTAssertEqual(read.rating(key, side: .originals), 4, "and the other way round")
    }

    // MARK: Never silent, manual only

    func testHiddenCountAndNote() {
        XCTAssertEqual(PhotoMarksFilter.hiddenCount(total: 5, shown: 5), 0)
        XCTAssertEqual(PhotoMarksFilter.hiddenCount(total: 1, shown: 0), 1)
        XCTAssertEqual(PhotoMarksFilter.hiddenCount(total: 10, shown: 7), 3)
        XCTAssertEqual(PhotoMarksFilter.hiddenCount(total: 2, shown: 4), 0, "never negative")
        XCTAssertEqual(PhotoMarksFilter.hiddenNote(0), "", "the slot stays, empty")
        XCTAssertEqual(PhotoMarksFilter.hiddenNote(3), "3 hidden by filter")
    }

    func testAFreshFilterIsOffAndShowAllIsTheDefault() {
        var filter = PhotoMarksFilter(minRating: 4, content: .unflagged)
        XCTAssertNotEqual(filter, PhotoMarksFilter())
        filter = PhotoMarksFilter()
        XCTAssertEqual(filter, PhotoMarksFilter(minRating: 0, content: .any), "what Show all and opening a photoshoot start from")
        XCTAssertEqual(filter.minRating, 0)
    }

    /// A view test is impractical: the test target compiles LightTable/Model only, so PhotosTab and FlagFilter are not
    /// visible, and the filter is private @State. So this reads PhotosTab.swift by path and checks the Preset defaults
    /// are off and that init copies them into the filter state, and that nothing there stores the filter.
    func testTheGalleryPhotosTabOpensWithNoFilter() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Views/PhotosTab.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("var minRating = 0\n        var flag: FlagFilter = .any"), "a default Preset has no filter")
        XCTAssertTrue(text.contains("_minRating = State(initialValue: preset.minRating)"))
        XCTAssertTrue(text.contains("_flagFilter = State(initialValue: preset.flag)"))
        XCTAssertFalse(text.contains("@AppStorage(\"minRating\")") || text.contains("@AppStorage(\"flagFilter\")"), "the filter is never stored")
    }

    func testTheFilterIsNeverWrittenToPicks() throws {
        let fixture = try shoot()
        _ = try PhotoshootPicks.mark(["x.jpg"], .rating(4), side: .finals, in: fixture.shoot.folder, photoshoot: "shoot-star")
        let text = try String(contentsOf: fixture.shoot.folder.appending(path: PhotoshootPicks.fileName), encoding: .utf8)
        XCTAssertFalse(text.lowercased().contains("minrating"), "no filter state in picks.json")
    }

    // MARK: Key normalisation

    func testTheFinalsKeyFromTheListingIsTheKeyMarkWritesAndReads() throws {
        let fixture = try shoot(finals: "Day 1/Shot One.JPG")
        let listed = try XCTUnwrap(Originals.list(fixture.finals.path).files.first, "a subfolder file with spaces and an upper-case extension is listed")
        let key = Originals.key(listed, in: fixture.finals)
        XCTAssertEqual(key, "Day 1/Shot One.JPG")
        XCTAssertEqual(key, Originals.key(fixture.file, in: fixture.finals), "the listed URL and the written URL give one key")

        let read = try XCTUnwrap(PhotoshootPicks.mark([key], .rating(4), side: .finals, in: fixture.shoot.folder, photoshoot: "shoot-star"))
        XCTAssertEqual(read.ratings[.finals]?[key], 4)
        let again = Originals.key(try XCTUnwrap(Originals.list(fixture.finals.path).files.first), in: fixture.finals)
        XCTAssertEqual(read.rating(again, side: .finals), 4, "the key from a fresh listing finds the rating")
    }
}
