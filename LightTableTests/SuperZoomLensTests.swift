//
//  SuperZoomLensTests.swift
//  LightTableTests
//
//  The super-zoom lens: 3x in a 160 pt circle, shown only over a zoomed picture under an idle pointer. The source square's
//  edge clamping is covered in ZoomSliceTests.
//

import LightTableKit
import XCTest

final class SuperZoomLensTests: XCTestCase {
    func testTheLensIs160PointsAndMagnifiesThreeTimes() {
        XCTAssertEqual(SuperLoupe.diameter, 160)
        XCTAssertEqual(SuperLoupe.magnification, 3)
    }

    func testTheSourceIsAbout53PointsCentredOnAnInteriorPointer() {
        let rect = SuperLoupe.source(cursor: CGPoint(x: 400, y: 250), in: CGSize(width: 900, height: 600),
                                     lens: SuperLoupe.diameter, magnification: SuperLoupe.magnification)
        XCTAssertEqual(rect.width, 160.0 / 3, accuracy: 0.001)
        XCTAssertEqual(rect.height, 160.0 / 3, accuracy: 0.001)
        XCTAssertEqual(rect.midX, 400, accuracy: 0.001)
        XCTAssertEqual(rect.midY, 250, accuracy: 0.001)
    }

    func testTheSourceStaysInsideThePictureAtEveryEdgeAndCorner() {
        let picture = CGSize(width: 900, height: 600)
        let bounds = CGRect(origin: .zero, size: picture)
        let pointers = [CGPoint(x: 0, y: 300), CGPoint(x: 900, y: 300), CGPoint(x: 450, y: 0), CGPoint(x: 450, y: 600),
                        CGPoint(x: 0, y: 0), CGPoint(x: 900, y: 0), CGPoint(x: 0, y: 600), CGPoint(x: 900, y: 600)]
        for pointer in pointers {
            let rect = SuperLoupe.source(cursor: pointer, in: picture, lens: 160, magnification: 3)
            XCTAssertTrue(bounds.insetBy(dx: -0.001, dy: -0.001).contains(rect), "\(pointer)")
            XCTAssertEqual(rect.width, 160.0 / 3, accuracy: 0.001)
        }
    }

    func testVisibleOnlyWhenZoomedInsideIdleAndNoTool() {
        XCTAssertTrue(SuperLoupe.isVisible(zoomed: true, pointerInside: true, dragging: false, toolShown: false))
        XCTAssertFalse(SuperLoupe.isVisible(zoomed: false, pointerInside: true, dragging: false, toolShown: false))
        XCTAssertFalse(SuperLoupe.isVisible(zoomed: true, pointerInside: false, dragging: false, toolShown: false))
        XCTAssertFalse(SuperLoupe.isVisible(zoomed: true, pointerInside: true, dragging: true, toolShown: false))
        XCTAssertFalse(SuperLoupe.isVisible(zoomed: true, pointerInside: true, dragging: false, toolShown: true))
    }

    // BUG-LOUPE: zoomed with edits, the sharp detail on screen is a tile drawn over the fit-size picture. The lens used
    // to magnify only the picture under it (blocky); it now draws the tile too, where the loupe draws it.
    func testTheTileSitsWhereTheLoupeDrawsItInThePicturesPoints() {
        // A 6000 px wide frame drawn 3000 pt wide: tile pixels are halved into points.
        let rect = SuperLoupe.tileRect(PixelRect(x: 1200, y: 800, width: 2000, height: 1000), frameWidth: 6000, drawnWidth: 3000)
        XCTAssertEqual(rect, CGRect(x: 600, y: 400, width: 1000, height: 500))
    }

    func testTheTileRectNeverDividesByZero() {
        let rect = SuperLoupe.tileRect(PixelRect(x: 10, y: 10, width: 10, height: 10), frameWidth: 100, drawnWidth: 0)
        XCTAssertTrue(rect.width.isFinite && rect.minX.isFinite)
    }

    /// The views are not compiled into the tests, so the wiring is read from the source: the lens is handed the same
    /// tile the loupe draws, and draws it.
    func testTheLoupeHandsTheLensTheTileItDraws() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let loupe = try String(contentsOf: repo.appending(path: "LightTable/Views/OriginalLoupe.swift"), encoding: .utf8)
        let lens = try String(contentsOf: repo.appending(path: "LightTable/Views/SuperLoupeLens.swift"), encoding: .utf8)
        XCTAssertTrue(loupe.contains("tile: shownTile)"))
        XCTAssertTrue(loupe.contains("SuperLoupe.tileRect("))
        XCTAssertTrue(lens.contains("if let tile {"))
    }
}
