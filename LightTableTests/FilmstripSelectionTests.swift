//
//  FilmstripSelectionTests.swift
//  LightTableTests
//
//  FILTER1: the edit screen's filmstrip selection (Finder's click model over the photos the strip shows), and that Export
//  takes exactly the selected photos in the strip's order.
//

import XCTest

@MainActor
final class FilmstripSelectionTests: XCTestCase {
    private func url(_ n: String) -> URL { URL(fileURLWithPath: "/shoot/\(n).CR3") }
    private lazy var strip = ["a", "b", "c", "d", "e", "f"].map(url)
    private func names(_ set: CheckedSet) -> Set<String> { Set(set.files.map { $0.deletingPathExtension().lastPathComponent }) }
    private func click(_ set: inout CheckedSet, _ c: StripClick, _ n: String, shown: [URL]? = nil, current: String = "a") {
        set.stripClick(c, on: url(n), shown: shown ?? strip, current: url(current))
    }

    func testModifiersResolve() {
        XCTAssertEqual(StripClick.resolve(command: false, shift: false), .plain)
        XCTAssertEqual(StripClick.resolve(command: true, shift: false), .command)
        XCTAssertEqual(StripClick.resolve(command: false, shift: true), .range)
        XCTAssertEqual(StripClick.resolve(command: true, shift: true), .addRange)
    }

    func testPlainClickLeavesNothingCheckedAndSetsTheAnchor() {
        var set = CheckedSet()
        click(&set, .command, "c")
        click(&set, .plain, "e", current: "e")
        XCTAssertTrue(set.isEmpty)
        XCTAssertEqual(set.last, url("e"))
    }

    func testCommandTogglesAndAFirstCommandKeepsTheAnchorPhoto() {
        var set = CheckedSet()
        click(&set, .plain, "b", current: "b")
        click(&set, .command, "d", current: "b")
        XCTAssertEqual(names(set), ["b", "d"])
        click(&set, .command, "f", current: "b")
        XCTAssertEqual(names(set), ["b", "d", "f"])
        click(&set, .command, "d", current: "b")
        XCTAssertEqual(names(set), ["b", "f"])
        XCTAssertEqual(set.last, url("d"))
    }

    func testCommandOnTheOnlyCheckedPhotoEmptiesIt() {
        var set = CheckedSet()
        click(&set, .command, "a", current: "a")
        XCTAssertTrue(set.isEmpty)
    }

    func testShiftRangeBothDirectionsReplacesWhatWasChecked() {
        var set = CheckedSet()
        click(&set, .plain, "b", current: "b")
        click(&set, .range, "e", current: "b")
        XCTAssertEqual(names(set), ["b", "c", "d", "e"])
        click(&set, .range, "a", current: "b")
        XCTAssertEqual(names(set), ["a", "b"], "the anchor stays at b; the earlier range is replaced")
    }

    func testCommandShiftAddsTheRangeAndKeepsTheEarlierSelection() {
        var set = CheckedSet()
        click(&set, .plain, "a", current: "a")
        click(&set, .command, "b", current: "a")
        XCTAssertEqual(names(set), ["a", "b"])
        click(&set, .command, "d", current: "a")          // anchor d
        click(&set, .addRange, "f", current: "a")
        XCTAssertEqual(names(set), ["a", "b", "d", "e", "f"])
        XCTAssertEqual(set.last, url("d"), "the anchor stays")
    }

    func testNoAnchorUsesThePhotoOnScreen() {
        var set = CheckedSet()
        click(&set, .range, "c", current: "a")
        XCTAssertEqual(names(set), ["a", "b", "c"])
    }

    func testRangeOverAFilteredStripSkipsWhatItHides() {
        let filtered = ["a", "c", "f"].map(url)
        var set = CheckedSet()
        click(&set, .plain, "a", shown: filtered)
        click(&set, .range, "f", shown: filtered)
        XCTAssertEqual(names(set), ["a", "c", "f"], "b, d and e are not in the strip")
    }

    func testAnchorGoneFromTheStripFallsBackToTheCurrentPhoto() {
        var set = CheckedSet()
        click(&set, .plain, "b")
        click(&set, .range, "f", shown: ["a", "c", "d", "f"].map(url), current: "c")
        XCTAssertEqual(names(set), ["c", "d", "f"])
    }

    func testOnePhotoStripAndAClickOutsideTheStripChangeNothingBad() {
        var set = CheckedSet()
        click(&set, .range, "a", shown: [url("a")], current: "a")
        XCTAssertEqual(names(set), ["a"])
        var other = CheckedSet()
        click(&other, .range, "z", current: "a")
        XCTAssertTrue(other.isEmpty, "a photo the strip does not show is no range end")
    }

    func testSelectThenFilterKeepsWhatStaysVisible() {
        var selection = GridSelection()
        selection.stripClick(.plain, on: url("a"), shown: strip, current: url("a"))
        selection.stripClick(.command, on: url("c"), shown: strip, current: url("a"))
        selection.stripClick(.command, on: url("e"), shown: strip, current: url("a"))
        XCTAssertTrue(selection.selecting, "several checked start Select mode")
        selection.keepChecked(visible: ["a", "e", "f"].map(url))
        XCTAssertEqual(names(selection.checked), ["a", "e"])
    }

    func testExportTakesExactlyTheSelectedPhotosInStripOrder() {
        let selected: Set<URL> = ["e", "b", "c"].map(url).reduce(into: []) { $0.insert($1) }
        let files = OriginalLoupeModel.exportFiles(loupe: url("c"), side: .originals, selected: selected, shown: strip)
        XCTAssertEqual(files, ["b", "c", "e"].map(url))
    }

    func testExportOfAPhotoOutsideTheSelectionOrASingleOneIsThatPhotoAlone() {
        let selected: Set<URL> = [url("b"), url("c")]
        XCTAssertEqual(OriginalLoupeModel.exportFiles(loupe: url("e"), side: .originals, selected: selected, shown: strip), [url("e")])
        XCTAssertEqual(OriginalLoupeModel.exportFiles(loupe: url("b"), side: .originals, selected: [url("b")], shown: strip), [url("b")])
    }

    func testFinalsAreNeverExported() {
        XCTAssertEqual(OriginalLoupeModel.exportFiles(loupe: url("b"), side: .finals, selected: [url("b"), url("c")], shown: strip), [])
    }
}
