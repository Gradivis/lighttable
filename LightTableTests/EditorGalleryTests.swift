//
//  EditorGalleryTests.swift
//  LightTableTests
//
//  EDG1: the editor's Gallery switch: the masonry layout (columns, stable places, the visible band, shapes, an empty list),
//  its clicks going to the shoot's one selection exactly as the filmstrip's do, and the switch leaving the photo on screen.
//

import AppKit
import XCTest

@MainActor
final class EditorGalleryTests: XCTestCase {
    // MARK: Layout

    func testEachPhotoGoesIntoTheShortestColumnLeftmostOnATie() {
        // Width 320, 3 columns, spacing 10: cells 93.33 wide.
        let layout = MasonryLayout(aspects: [1, 0.5, 2, 1, 1], width: 320, columns: 3, spacing: 10)
        XCTAssertEqual(layout.columnItems.count, 3)
        // 0, 1, 2 fill the first row left to right; 2 is the shortest (landscape), so 3 goes under it; then 0's column.
        XCTAssertEqual(layout.columnItems[0], [0, 4])
        XCTAssertEqual(layout.columnItems[1], [1])
        XCTAssertEqual(layout.columnItems[2], [2, 3])
        XCTAssertEqual(layout.frames[3].minY, layout.frames[2].maxY + 10)
        XCTAssertEqual(layout.frames[0].minX, 10)
        XCTAssertEqual(layout.height, layout.columnItems.map { layout.frames[$0.last!].maxY + 10 }.max())
    }

    func testCellsKeepTheirAspectRatio() {
        let layout = MasonryLayout(aspects: [1.5, 2.0 / 3.0, 1], width: 340, columns: 3, spacing: 10)
        for (frame, aspect) in zip(layout.frames, [1.5, 2.0 / 3.0, 1]) {
            XCTAssertEqual(frame.width, 100)
            XCTAssertEqual(frame.height, CGFloat((100 / aspect).rounded()))
        }
    }

    func testTheSameListLandsInTheSamePlacesAndAnAddedPhotoMovesNoneBeforeIt() {
        let aspects = (0..<200).map { [1.5, 0.67, 1, 1.78][$0 % 4] }
        let one = MasonryLayout(aspects: aspects, width: 1200, columns: 5, spacing: 6)
        let two = MasonryLayout(aspects: aspects, width: 1200, columns: 5, spacing: 6)
        XCTAssertEqual(one, two)
        let more = MasonryLayout(aspects: aspects + [1.5], width: 1200, columns: 5, spacing: 6)
        XCTAssertEqual(Array(more.frames.prefix(200)), one.frames)
    }

    func testUnknownAndExtremeShapesAreHeldInRange() {
        XCTAssertEqual(MasonryLayout.clamped(0), MasonryLayout.defaultAspect)
        XCTAssertEqual(MasonryLayout.clamped(.nan), MasonryLayout.defaultAspect)
        XCTAssertEqual(MasonryLayout.clamped(-2), MasonryLayout.defaultAspect)
        XCTAssertEqual(MasonryLayout.clamped(20), 4)
        XCTAssertEqual(MasonryLayout.clamped(0.01), 0.25)
        XCTAssertEqual(MasonryLayout.clamped(0.8), 0.8)
    }

    func testAnEmptyListHasNoCellsAndNothingVisible() {
        let layout = MasonryLayout(aspects: [], width: 800, columns: 4, spacing: 6)
        XCTAssertTrue(layout.frames.isEmpty)
        XCTAssertEqual(layout.height, 0)
        XCTAssertEqual(layout.visible(top: 0, bottom: 600, margin: 200), [])
        XCTAssertEqual(MasonryLayout.empty.frames, [])
    }

    func testColumnCountFollowsTheWidth() {
        XCTAssertEqual(MasonryLayout.columnCount(width: 0, target: 220, spacing: 6), 1)
        XCTAssertEqual(MasonryLayout.columnCount(width: 150, target: 220, spacing: 6), 1)
        XCTAssertEqual(MasonryLayout.columnCount(width: 1150, target: 220, spacing: 6), 5)
        XCTAssertEqual(MasonryLayout.columnCount(width: 2000, target: 220, spacing: 6), 9)
    }

    func testTheVisibleBandIsExactlyTheCellsThatMeetItInListOrder() {
        let aspects = (0..<3000).map { [1.5, 0.67, 1, 1.78, 0.8][$0 % 5] }
        let layout = MasonryLayout(aspects: aspects, width: 1400, columns: 6, spacing: 6)
        let bands: [(CGFloat, CGFloat, CGFloat)] = [(0, 800, 0), (12_345, 13_100, 300), (layout.height - 500, layout.height, 200)]
        for (top, bottom, margin) in bands {
            let found = layout.visible(top: top, bottom: bottom, margin: margin)
            let expected = layout.frames.indices.filter {
                layout.frames[$0].maxY >= top - margin && layout.frames[$0].minY <= bottom + margin
            }
            XCTAssertEqual(found, expected)
            XCTAssertLessThan(found.count, 200, "a screenful, never the whole list")
        }
        XCTAssertEqual(layout.visible(top: layout.height + 5000, bottom: layout.height + 6000, margin: 100), [])
    }

    // MARK: Clicks and the shared selection

    func testClicksResolveAsTheFilmstripsAndADoubleClickOpens() {
        XCTAssertEqual(EditorCentre.Click.resolve(clickCount: 1, command: false, shift: false), .strip(.plain))
        XCTAssertEqual(EditorCentre.Click.resolve(clickCount: 1, command: true, shift: false), .strip(.command))
        XCTAssertEqual(EditorCentre.Click.resolve(clickCount: 1, command: false, shift: true), .strip(.range))
        XCTAssertEqual(EditorCentre.Click.resolve(clickCount: 1, command: true, shift: true), .strip(.addRange))
        XCTAssertEqual(EditorCentre.Click.resolve(clickCount: 2, command: false, shift: false), .open)
        XCTAssertEqual(EditorCentre.Click.resolve(clickCount: 2, command: true, shift: false), .strip(.command), "⌘ double-click still checks")
    }

    func testTheGalleryAndTheStripFeedOneSelection() {
        let strip = ["a", "b", "c", "d", "e"].map { URL(fileURLWithPath: "/shoot/\($0).CR3") }
        var selection = GridSelection()
        // ⌘-click in the gallery, then in the strip: the same checked set, which Export reads.
        if case .strip(let click) = EditorCentre.Click.resolve(clickCount: 1, command: true, shift: false) {
            selection.stripClick(click, on: strip[2], shown: strip, current: strip[0])
        }
        selection.stripClick(.command, on: strip[4], shown: strip, current: strip[0])
        XCTAssertEqual(selection.checked.files, [strip[0], strip[2], strip[4]])
        // ⇧-click in the gallery extends from the last clicked, as in the strip.
        if case .strip(let click) = EditorCentre.Click.resolve(clickCount: 1, command: true, shift: true) {
            selection.stripClick(click, on: strip[1], shown: strip, current: strip[0])
        }
        XCTAssertEqual(selection.checked.files, Set(strip))
        let export = OriginalLoupeModel.exportFiles(loupe: strip[0], side: .originals, selected: selection.checked.files, shown: strip)
        XCTAssertEqual(export, strip, "Export from the gallery takes the checked photos in the strip's order")
    }

    // MARK: The switch

    func testTheSwitchKeepsThePhotoOnScreenAndADoubleClickOpensTheOneClicked() throws {
        let folder = URL(fileURLWithPath: "/shoot")
        let shown = ["a", "b", "c", "d"].map { folder.appending(path: "\($0).CR3") }
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: shown, pointer: shown[1], inspected: nil, folder: folder))
        var centre = EditorCentre()
        centre.toggle(current: model.currentKey)
        XCTAssertTrue(centre.showsGallery)
        XCTAssertEqual(centre.anchor, model.currentKey, "the gallery opens on the photo on screen")
        centre.toggle(current: model.currentKey)
        XCTAssertFalse(centre.showsGallery)
        XCTAssertNil(centre.anchor)
        XCTAssertEqual(model.current, shown[1], "switching back shows the same photo")

        centre.toggle(current: model.currentKey)
        let offset = centre.open(model.keys[3], keys: model.keys, current: model.index)
        XCTAssertEqual(offset, 2)
        XCTAssertFalse(centre.showsGallery)
        _ = model.step(try XCTUnwrap(offset))
        XCTAssertEqual(model.current, shown[3])
        XCTAssertNil(centre.open("gone", keys: model.keys, current: model.index))
    }

    func testTheSwitchsWordsAvoidTheBannedOnes() {
        for word in [EditorCentre.label, EditorCentre.help, EditorCentre.backHelp] {
            let lower = word.lowercased()
            XCTAssertFalse(lower.replacingOccurrences(of: "photoshoot", with: "").contains("shoot"), word)
            XCTAssertNil(lower.range(of: #"\bimport\b"#, options: .regularExpression), word)
            XCTAssertFalse(lower.contains("working copy"), word)
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
        XCTAssertEqual(EditorCentre.shortcut, "g")
    }

    func testAPreviewHeaderGivesItsShapeWithoutDecoding() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "edg1-\(UUID().uuidString).png")
        let image = NSImage(size: NSSize(width: 60, height: 40))
        image.lockFocus(); NSColor.gray.setFill(); NSRect(x: 0, y: 0, width: 60, height: 40).fill(); image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        let aspect = try XCTUnwrap(GalleryAspects.headerAspect(url))
        XCTAssertEqual(aspect, 1.5, accuracy: 0.01)
        XCTAssertNil(GalleryAspects.headerAspect(URL(fileURLWithPath: "/nowhere/missing.jpg")))
    }
}
