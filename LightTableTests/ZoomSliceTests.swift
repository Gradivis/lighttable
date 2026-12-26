//
//  ZoomSliceTests.swift
//  LightTableTests
//
//  Zoom slice: the zoom readout, the live Fit and Click 1:1, zoom by scroll or pinch anchored at
//  the pointer, and the super loupe (off unless turned on, its source rectangle). Pure functions and fakes: no window,
//  no real photos, nothing written.
//

import XCTest
import LightTableKit

final class ZoomSliceTests: XCTestCase {
    private let view = CGSize(width: 1000, height: 600)
    private let pixels = CGSize(width: 5760, height: 3840)
    private var fit: CGSize { LoupeZoom.fit(pixels, in: view) }          // 900 x 600
    private var limit: CGFloat { LoupeZoom.factor(tier: .full, pixels: pixels, fit: fit, backing: 2) }   // 3.2

    // MARK: The readout

    func testTheReadoutSaysFitOneToOneOrAPercentage() {
        func text(_ zoomed: Bool, _ magnification: CGFloat) -> String {
            LoupeZoom.readout(zoomed: zoomed, magnification: magnification, fit: fit, pixels: pixels, backing: 2)
        }
        XCTAssertEqual(text(false, 1), "Fit")
        XCTAssertEqual(text(true, limit), "1:1")
        XCTAssertEqual(text(true, 1.6), "50%")
        XCTAssertEqual(text(true, 2.4), "75%")
        XCTAssertEqual(text(true, 3.0), "94%", "close to 1:1 is still a percentage")
    }

    // MARK: Fit and Click 1:1

    func testTheMagnificationIsOneAtFitTheLimitAtOneToOneAndAChosenLevelBetween() {
        var zoom = LoupeZoom()
        XCTAssertEqual(zoom.magnification(limit: limit), 1)
        zoom.zoomed = true
        XCTAssertEqual(zoom.magnification(limit: limit), limit, accuracy: 1e-9, "a click's zoom is as far as it goes")
        zoom.level = 1.7
        XCTAssertEqual(zoom.magnification(limit: limit), 1.7, accuracy: 1e-9)
        zoom.level = 9
        XCTAssertEqual(zoom.magnification(limit: limit), limit, accuracy: 1e-9, "never past the limit, even if the limit shrank")
        zoom.level = 0.2
        XCTAssertEqual(zoom.magnification(limit: limit), 1, accuracy: 1e-9)
    }

    func testClickOneToOneFromFitCentresOnThePictureAndFitReturns() {
        var zoom = LoupeZoom()
        zoom.oneToOne(fit: fit, view: view, limit: limit)
        XCTAssertTrue(zoom.zoomed)
        XCTAssertNil(zoom.level)
        XCTAssertEqual(zoom.focus.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(zoom.focus.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(LoupeZoom.readout(zoomed: true, magnification: zoom.magnification(limit: limit), fit: fit, pixels: pixels, backing: 2), "1:1")
        zoom.reset()
        XCTAssertEqual(zoom, LoupeZoom(), "Fit is the unzoomed state exactly")
    }

    func testClickOneToOneFromAnotherLevelKeepsTheMiddleOfTheViewWhereItWas() {
        var zoom = LoupeZoom()
        zoom.zoom(toward: 1.6, at: CGPoint(x: 150, y: -80), fit: fit, view: view, limit: limit)
        let middle = zoom.focus
        zoom.oneToOne(fit: fit, view: view, limit: limit)
        XCTAssertNil(zoom.level)
        XCTAssertEqual(zoom.focus.x, middle.x, accuracy: 1e-9)
        XCTAssertEqual(zoom.focus.y, middle.y, accuracy: 1e-9)
    }

    // Guard test: pins that nothing happens, no new behaviour.
    func testClickOneToOneWithNothingToZoomIntoDoesNothing() {
        var zoom = LoupeZoom()
        zoom.oneToOne(fit: fit, view: view, limit: 1)
        XCTAssertEqual(zoom, LoupeZoom())
    }

    // MARK: Zoom by scroll or pinch

    func testScrollingUpZoomsInDownZoomsOutAndTheEndsClamp() {
        // Reversed: a negative delta zooms in, a positive one zooms out.
        XCTAssertGreaterThan(LoupeZoom.scrolled(1.5, by: -10, limit: limit), 1.5)
        XCTAssertLessThan(LoupeZoom.scrolled(1.5, by: 10, limit: limit), 1.5)
        XCTAssertEqual(LoupeZoom.scrolled(1.5, by: 0, limit: limit), 1.5, accuracy: 1e-12)
        XCTAssertEqual(LoupeZoom.scrolled(limit, by: -500, limit: limit), limit, accuracy: 1e-12, "no further than 1:1")
        XCTAssertEqual(LoupeZoom.scrolled(1, by: 500, limit: limit), 1, accuracy: 1e-12, "no smaller than fit")
        // Smooth: equal and opposite scrolls undo each other, and small steps are small.
        let there = LoupeZoom.scrolled(1.5, by: -7, limit: limit)
        XCTAssertEqual(LoupeZoom.scrolled(there, by: 7, limit: limit), 1.5, accuracy: 1e-9)
        XCTAssertLessThan(LoupeZoom.scrolled(1.5, by: -1, limit: limit), 1.5 * 1.02)
    }

    func testZoomingKeepsTheSpotUnderThePointerWhereItWas() {
        var zoom = LoupeZoom()
        let point = CGPoint(x: 200, y: -100)                // from the middle of the view
        let spot = CGPoint(x: 0.5 + point.x / fit.width, y: 0.5 + point.y / fit.height)
        zoom.zoom(toward: 2, at: point, fit: fit, view: view, limit: limit)
        func screen(_ spot: CGPoint) -> CGPoint {
            let size = zoom.zoomedSize(fit: fit, factor: zoom.magnification(limit: limit))
            let offset = zoom.offset(fit: fit, factor: zoom.magnification(limit: limit), view: view)
            return CGPoint(x: (spot.x - 0.5) * size.width + offset.width, y: (spot.y - 0.5) * size.height + offset.height)
        }
        XCTAssertTrue(zoom.zoomed)
        XCTAssertEqual(zoom.level ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(screen(spot).x, point.x, accuracy: 1e-6)
        XCTAssertEqual(screen(spot).y, point.y, accuracy: 1e-6)
        // Zoom in again somewhere else: that new spot holds still instead.
        let other = CGPoint(x: -120, y: 60)
        let size = zoom.zoomedSize(fit: fit, factor: 2)
        let newSpot = CGPoint(x: zoom.focus.x + other.x / size.width, y: zoom.focus.y + other.y / size.height)
        zoom.zoom(toward: 2.8, at: other, fit: fit, view: view, limit: limit)
        XCTAssertEqual(screen(newSpot).x, other.x, accuracy: 1e-6)
        XCTAssertEqual(screen(newSpot).y, other.y, accuracy: 1e-6)
    }

    func testZoomingPastTheLimitStopsAtOneToOneAndZoomingOutToFitLeavesTheZoom() {
        var zoom = LoupeZoom()
        zoom.zoom(toward: 50, at: .zero, fit: fit, view: view, limit: limit)
        XCTAssertTrue(zoom.zoomed)
        XCTAssertNil(zoom.level, "at the limit it is the same state a click gives")
        XCTAssertEqual(zoom.magnification(limit: limit), limit, accuracy: 1e-9)
        zoom.zoom(toward: 1.5, at: .zero, fit: fit, view: view, limit: limit)
        XCTAssertEqual(zoom.level ?? 0, 1.5, accuracy: 1e-9)
        zoom.zoom(toward: 0.4, at: .zero, fit: fit, view: view, limit: limit)
        XCTAssertEqual(zoom, LoupeZoom(), "below fit it is fit")
    }

    // Guard test: pins that nothing happens, no new behaviour.
    func testAPictureWithNothingToZoomIntoIgnoresAScroll() {
        var zoom = LoupeZoom()
        zoom.zoom(toward: 2, at: .zero, fit: fit, view: view, limit: 1)
        XCTAssertEqual(zoom, LoupeZoom())
    }

    func testZoomingAtTheTopLeftCornerShowsTheCornerWithNoGap() {
        var zoom = LoupeZoom()
        zoom.zoom(toward: 3, at: CGPoint(x: -440, y: -290), fit: fit, view: view, limit: limit)
        // The picture is 2700 x 1800 and the view 1000 x 600. Across, the anchor would show a gap, so the view's edge is
        // the picture's edge (clamped); down, the anchor holds: the spot stays 290 pt above the middle.
        XCTAssertEqual(zoom.focus.x, 500 / 2700, accuracy: 1e-9)
        XCTAssertEqual(zoom.focus.y, 0.5 - 290.0 / 600 + 290.0 / 1800, accuracy: 1e-9)
    }

    func testSmallScrollStepsAddUpFromFitAndBackToFit() {
        var zoom = LoupeZoom()
        for _ in 0..<40 {   // 0.05 point each: under the old 0.1 point dead zone at fit
            zoom.zoom(toward: LoupeZoom.scrolled(zoom.magnification(limit: limit), by: -0.05, limit: limit), at: .zero, fit: fit, view: view, limit: limit)
        }
        XCTAssertTrue(zoom.zoomed)
        XCTAssertEqual(zoom.magnification(limit: limit), exp(0.02), accuracy: 1e-9)
        for _ in 0..<40 {
            zoom.zoom(toward: LoupeZoom.scrolled(zoom.magnification(limit: limit), by: 0.05, limit: limit), at: .zero, fit: fit, view: view, limit: limit)
        }
        XCTAssertEqual(zoom, LoupeZoom(), "back at fit exactly")
    }

    func testTheReadoutIsDerivedSoSteppingAtFitKeepsClickOneToOneLive() {
        let before = LoupeZoom.Readout.of(zoom: LoupeZoom(), limit: limit, fit: fit, pixels: pixels, backing: 2)
        var zoom = LoupeZoom()
        zoom.zoom(toward: 2, at: .zero, fit: fit, view: view, limit: limit)
        zoom.reset()   // another photo: back to fit
        XCTAssertEqual(LoupeZoom.Readout.of(zoom: zoom, limit: limit, fit: fit, pixels: pixels, backing: 2), before)
        XCTAssertTrue(before.canZoom)
        XCTAssertEqual(before.text, "Fit")
    }

    // MARK: Regions at a level between fit and 1:1 (guard tests: they pin what the engine is asked for)

    func testTheRegionAtAnIntermediateLevelIsTheWindowOnScreen() throws {
        var zoom = LoupeZoom()
        zoom.zoom(toward: 1.6, at: .zero, fit: fit, view: view, limit: limit)
        let region = try XCTUnwrap(zoom.region(fit: fit, factor: zoom.magnification(limit: limit), view: view, backing: 2))
        // Drawn 1440 x 960 pt, so a 2880 x 1920 frame; the view shows 1000 x 600 pt of it, from (220, 180) pt in.
        XCTAssertEqual(region.frameWidth, 2880)
        XCTAssertEqual(region.frameHeight, 1920)
        XCTAssertEqual(region.window, PixelRect(x: 440, y: 360, width: 2000, height: 1200))
        // A render of just the window sits at the window; a render of the whole frame sits over all of it.
        XCTAssertEqual(LoupeZoom.placement(width: 2000, height: 1200, for: region), PixelRect(x: 440, y: 360, width: 2000, height: 1200))
        XCTAssertEqual(LoupeZoom.placement(width: 2880, height: 1920, for: region), PixelRect(x: 0, y: 0, width: 2880, height: 1920))
    }

    // MARK: The super loupe

    func testTheSuperLoupeIsOnByDefaultWithoutTheSwitchAndStaysOffOnceSwitchedOff() {
        let store = Store()
        XCTAssertTrue(store.preference.on, "available without touching the switch")
        store.preference.set(false)
        XCTAssertFalse(store.preference.on)
        XCTAssertFalse(Store(value: store.value).preference.on, "a relaunch reads the same store")
        store.preference.set(true)
        XCTAssertTrue(Store(value: store.value).preference.on)
        XCTAssertEqual(SuperLoupePreference.key, "LightTable.superLoupe")
    }

    // Guard test: the store's failure modes all mean the default, which is on.
    func testAnOldOrUnreadableStoreMeansTheDefaultOn() {
        XCTAssertTrue(Store(value: "yes").preference.on, "a value of another kind is ignored")
        XCTAssertTrue(Store(value: ["on": true]).preference.on)
        var failing = Store()
        failing.failing = true
        XCTAssertTrue(failing.preference.on, "a store that can't be read means the default")
        failing.preference.set(true)   // a store that can't be written is not an error
    }

    func testTheLensShowsTheMiddleOfWhatIsUnderThePointer() {
        let picture = CGSize(width: 900, height: 600)
        let rect = SuperLoupe.source(cursor: CGPoint(x: 450, y: 300), in: picture, lens: 160, magnification: 3)
        XCTAssertEqual(rect.width, 160 / 3, accuracy: 1e-9)
        XCTAssertEqual(rect.height, 160 / 3, accuracy: 1e-9)
        XCTAssertEqual(rect.midX, 450, accuracy: 1e-9)
        XCTAssertEqual(rect.midY, 300, accuracy: 1e-9)
    }

    func testTheLensSourceNeverLeavesThePictureAtItsEdges() {
        let picture = CGSize(width: 900, height: 600)
        let side = 160 / 3.0
        let topLeft = SuperLoupe.source(cursor: .zero, in: picture, lens: 160, magnification: 3)
        XCTAssertEqual(topLeft.origin.x, 0, accuracy: 1e-9)
        XCTAssertEqual(topLeft.origin.y, 0, accuracy: 1e-9)
        XCTAssertEqual(topLeft.width, side, accuracy: 1e-9, "shifted in, not shrunk")
        let bottomRight = SuperLoupe.source(cursor: CGPoint(x: 900, y: 600), in: picture, lens: 160, magnification: 3)
        XCTAssertEqual(bottomRight.maxX, 900, accuracy: 1e-9)
        XCTAssertEqual(bottomRight.maxY, 600, accuracy: 1e-9)
        let beyond = SuperLoupe.source(cursor: CGPoint(x: 5000, y: -40), in: picture, lens: 160, magnification: 3)
        XCTAssertEqual(beyond.maxX, 900, accuracy: 1e-9)
        XCTAssertEqual(beyond.minY, 0, accuracy: 1e-9)
        // A picture smaller than the lens' window: that axis is all of it.
        let tiny = SuperLoupe.source(cursor: CGPoint(x: 10, y: 10), in: CGSize(width: 30, height: 20), lens: 160, magnification: 3)
        XCTAssertEqual(tiny, CGRect(x: 0, y: 0, width: 30, height: 20))
    }

    // MARK: Words

    func testTheNewWordsAvoidTheBannedOnes() throws {
        let avoided = try NSRegularExpression(pattern: #"\b(projects?|catalogues?|catalogs?|shoots?|sessions?|imports?|drafts?|unpublished|photo dump|working cop(?:y|ies))\b"#,
                                              options: [.caseInsensitive])
        let words = [SuperLoupeWords.switchLabel, SuperLoupeWords.help, LoupeZoom.readout(zoomed: false, magnification: 1, fit: fit, pixels: pixels, backing: 2)]
        for word in words {
            XCTAssertFalse(word.isEmpty, "every new string says something")
            XCTAssertNil(avoided.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)), word)
        }
    }

    // MARK: Fakes

    private struct Store {
        final class Box { var value: Any? }
        let box = Box()
        var failing = false
        init(value: Any? = nil) { box.value = value }
        var value: Any? { box.value }
        struct Failure: Error {}
        var preference: SuperLoupePreference {
            let box = box, failing = failing
            return SuperLoupePreference(load: { if failing { throw Failure() }; return box.value },
                                        save: { if failing { throw Failure() }; box.value = $0 })
        }
    }
}
