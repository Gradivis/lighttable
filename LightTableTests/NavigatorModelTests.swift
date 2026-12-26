//
//  NavigatorModelTests.swift
//  LightTableTests
//
//  NAV1: the Navigator panel's pure logic (NavigatorModel.swift) and where it sits in the layout (PanelLayout.swift).
//

import AppKit
import LightTableKit
import XCTest

final class NavigatorModelTests: XCTestCase {
    private let fit = CGSize(width: 800, height: 400)
    private let view = CGSize(width: 1000, height: 500)

    // MARK: The rectangle

    func testAtFitTheRectangleCoversTheWholePicture() {
        XCTAssertEqual(NavigatorModel.region(zoomed: false, focus: CGPoint(x: 0.2, y: 0.9), fit: fit, magnification: 1, view: view),
                       CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testZoomedTheRectangleIsTheViewsShareAroundTheFocus() {
        // Drawn 3x the fit size: 2400 x 1200 in a 1000 x 500 view.
        let r = NavigatorModel.region(zoomed: true, focus: CGPoint(x: 0.5, y: 0.5), fit: fit, magnification: 3, view: view)
        XCTAssertEqual(r.width, 1000.0 / 2400, accuracy: 1e-9)
        XCTAssertEqual(r.height, 500.0 / 1200, accuracy: 1e-9)
        XCTAssertEqual(r.midX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.midY, 0.5, accuracy: 1e-9)
    }

    func testTheRectangleIsHeldInsideThePictureLikeTheLoupesOwnView() {
        let r = NavigatorModel.region(zoomed: true, focus: CGPoint(x: 0.99, y: 0.01), fit: fit, magnification: 3, view: view)
        XCTAssertEqual(r.maxX, 1, accuracy: 1e-9)
        XCTAssertEqual(r.minY, 0, accuracy: 1e-9)
    }

    func testAnAxisThatFitsInTheViewIsWholeAndCentred() {
        // 1.1x of 800 x 400 is 880 x 440: smaller than the view on both axes.
        let r = NavigatorModel.region(zoomed: true, focus: CGPoint(x: 0.1, y: 0.1), fit: fit, magnification: 1.1, view: view)
        XCTAssertEqual(r, CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    // MARK: Click and drag

    func testAPointInThePanelIsAPointOfThePictureHeldInside() {
        let rect = NavigatorModel.imageRect(image: CGSize(width: 400, height: 200), in: CGSize(width: 200, height: 200))
        XCTAssertEqual(rect, CGRect(x: 0, y: 50, width: 200, height: 100))
        XCTAssertEqual(NavigatorModel.normalized(CGPoint(x: 100, y: 100), in: rect), CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(NavigatorModel.normalized(CGPoint(x: -30, y: 0), in: rect), CGPoint(x: 0, y: 0), "above and left of the picture")
        XCTAssertEqual(NavigatorModel.normalized(CGPoint(x: 500, y: 190), in: rect), CGPoint(x: 1, y: 1))
        XCTAssertEqual(NavigatorModel.normalized(CGPoint(x: 5, y: 5), in: .zero), CGPoint(x: 0.5, y: 0.5), "no picture yet")
    }

    func testAPressOutsideTheRectangleCentresItThereAndOneInsideKeepsItsPlace() {
        let region = CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2)
        XCTAssertEqual(NavigatorModel.grab(at: CGPoint(x: 0.8, y: 0.8), region: region), .zero)
        let held = NavigatorModel.grab(at: CGPoint(x: 0.25, y: 0.35), region: region)
        XCTAssertEqual(held.width, 0.05, accuracy: 1e-9)
        XCTAssertEqual(held.height, -0.05, accuracy: 1e-9)
        let focus = NavigatorModel.focus(at: CGPoint(x: 0.5, y: 0.5), grab: held)
        XCTAssertEqual(focus.x, 0.55, accuracy: 1e-9)
        XCTAssertEqual(focus.y, 0.45, accuracy: 1e-9)
    }

    func testTheFocusNeverLeavesThePictureAndTheLoupeClampsItToTheEdges() {
        XCTAssertEqual(NavigatorModel.focus(at: CGPoint(x: 1, y: 0), grab: CGSize(width: 0.3, height: -0.3)), CGPoint(x: 1, y: 0))
        // What the loupe does with it: the view stops at the picture's edge.
        let size = CGSize(width: fit.width * 3, height: fit.height * 3)
        let held = LoupeZoom.clamp(CGPoint(x: 1, y: 0), zoomedSize: size, view: view)
        XCTAssertEqual(held.x, 1 - 1000.0 / 2400 / 2, accuracy: 1e-9)
        XCTAssertEqual(held.y, 500.0 / 1200 / 2, accuracy: 1e-9)
        let r = NavigatorModel.region(zoomed: true, focus: CGPoint(x: 1, y: 0), fit: fit, magnification: 3, view: view)
        XCTAssertEqual(r.maxX, 1, accuracy: 1e-9)
        XCTAssertEqual(r.minY, 0, accuracy: 1e-9)
    }

    // MARK: Zoom row

    func testFillCoversTheViewAndIsHeldToWhatThePictureReaches() {
        // 800 x 400 in 1000 x 500: the whole fit already fills the view's shape, 1000 / 800 = 1.25 either way.
        XCTAssertEqual(NavigatorModel.fillMagnification(fit: fit, view: view, limit: 4), 1.25, accuracy: 1e-9)
        // A wide picture in a tall view: the height fits, the width runs off.
        XCTAssertEqual(NavigatorModel.fillMagnification(fit: CGSize(width: 500, height: 250), view: CGSize(width: 500, height: 500), limit: 4), 2)
        XCTAssertEqual(NavigatorModel.fillMagnification(fit: CGSize(width: 500, height: 250), view: CGSize(width: 500, height: 500), limit: 1.5), 1.5)
        XCTAssertEqual(NavigatorModel.fillMagnification(fit: .zero, view: view, limit: 4), 1)
    }

    func testTheZoomFieldReadsPercentagesAndTheReadoutsOwnWords() {
        XCTAssertEqual(NavigatorModel.entry("150"), .percent(150))
        XCTAssertEqual(NavigatorModel.entry(" 50 % "), .percent(50))
        XCTAssertEqual(NavigatorModel.entry("12.5%"), .percent(12.5))
        XCTAssertEqual(NavigatorModel.entry("Fit"), .fit)
        XCTAssertEqual(NavigatorModel.entry("fill"), .fill)
        XCTAssertEqual(NavigatorModel.entry("1:1"), .oneToOne)
        XCTAssertEqual(NavigatorModel.entry("0.1"), .percent(1), "held to the least")
        XCTAssertEqual(NavigatorModel.entry("99999"), .percent(1600), "and the most")
        for bad in ["", "abc", "-5", "0", "nan", "inf", "%"] { XCTAssertNil(NavigatorModel.entry(bad), bad) }
    }

    func testATypedPercentageIsAMagnificationOfTheFitSize() throws {
        let info = LoupeNavigatorInfo(key: "a", image: NSImage(size: NSSize(width: 800, height: 400)), zoom: LoupeZoom(), fit: fit,
                                      view: view, magnification: 1, limit: 6, hundredPercent: 4)
        XCTAssertEqual(NavigatorModel.ask(for: .percent(50), info: info), .magnify(2))
        XCTAssertEqual(NavigatorModel.ask(for: .oneToOne, info: info), .oneToOne)
        XCTAssertEqual(NavigatorModel.ask(for: .fit, info: info), .fit)
        XCTAssertEqual(NavigatorModel.ask(for: .fill, info: info), .fill)
    }

    func testTheLevelLabelIsTheLoupesOwnReadout() {
        let pixels = CGSize(width: 3200, height: 1600)
        func text(_ zoom: LoupeZoom, _ magnification: CGFloat) -> String {
            LoupeZoom.readout(zoomed: zoom.zoomed, magnification: magnification, fit: fit, pixels: pixels, backing: 1)
        }
        XCTAssertEqual(text(LoupeZoom(), 1), "Fit")
        XCTAssertEqual(text(LoupeZoom(zoomed: true), 4), "1:1")
        XCTAssertEqual(text(LoupeZoom(zoomed: true), 2), "50%")
    }

    // MARK: The layout

    func testTheDefaultLayoutAddsOnlyTheFoldedNavigatorBelowThePhotoPanel() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.left, [.photo, .navigator])
        XCTAssertEqual(layout.right, [.histogram, .vectorscope, .presets, .edit])
        XCTAssertEqual(layout.collapsed, [.navigator])
        XCTAssertEqual(layout.shown(.left, photoOpen: true, editorOpen: false), [.photo], "off until its switch is on")
        XCTAssertEqual(layout.shown(.left, photoOpen: true, editorOpen: false, navigatorOpen: true), [.photo, .navigator])
        XCTAssertEqual(layout.shown(.left, photoOpen: false, editorOpen: false, navigatorOpen: true), [.navigator], "it needs no other panel")
        XCTAssertEqual(layout.shown(.right, photoOpen: true, editorOpen: true, navigatorOpen: true), [.presets, .edit])
        XCTAssertEqual(DockPanel.navigator.title, "Navigator")
        XCTAssertTrue(DockPanel.navigator.collapsible)
        XCTAssertTrue(DockPanel.navigator.boxed)
    }

    func testAFoldedNavigatorTakesOnlyItsHeaderAndTheOpenOneItsDefault() {
        let both: [DockPanel] = [.photo, .navigator]
        let folded = PanelLayout.spread.heights(both, available: 900)
        XCTAssertEqual(folded[.navigator], PanelLayout.collapsedHeight)
        XCTAssertEqual(folded[.photo], 900 - PanelLayout.gap - PanelLayout.collapsedHeight)
        let open = PanelLayout.spread.togglingCollapse(.navigator).heights(both, available: 900)
        XCTAssertEqual(open[.photo], DockPanel.photo.defaultHeight)
        XCTAssertEqual(open[.navigator], 900 - PanelLayout.gap - DockPanel.photo.defaultHeight)
    }

    func testALayoutFromBeforeTheNavigatorGainsItOnTheRight() throws {
        let old = try XCTUnwrap(PanelLayout(json: ["version": 1, "arrangement": 2, "left": ["photo"], "right": ["presets", "edit"]] as [String: Any]))
        XCTAssertEqual(old.right, [.navigator, .histogram, .vectorscope, .presets, .edit])
        XCTAssertTrue(old.collapsed.isEmpty)
        let moved = try XCTUnwrap(PanelLayout(json: ["arrangement": 2, "left": ["edit"], "right": ["presets", "photo"]] as [String: Any]))
        XCTAssertEqual(moved.left, [.edit])
        XCTAssertEqual(moved.right.first, .navigator)
    }

    func testALayoutNamingTheNavigatorKeepsItsPlaceAndItsFold() throws {
        let json: [String: Any] = ["version": 1, "arrangement": 2, "left": ["photo"], "right": ["navigator", "presets", "edit"], "collapsed": [String]()]
        let read = try XCTUnwrap(PanelLayout(json: json))
        XCTAssertEqual(read.right, [.navigator, .histogram, .vectorscope, .presets, .edit])
        XCTAssertEqual(read.left, [.photo])
        XCTAssertTrue(read.collapsed.isEmpty, "he unfolded it: stays unfolded")
    }

    func testTheNavigatorRoundTripsThroughTheFileAndMovesLikeTheOthers() throws {
        var layout = PanelLayout.spread.moving(.navigator, to: .right, before: .presets).togglingCollapse(.navigator)
        layout.heights[.navigator] = 250
        let back = try XCTUnwrap(PanelLayout(json: layout.json))
        XCTAssertEqual(back, layout)
        XCTAssertEqual(back.right, [.histogram, .vectorscope, .navigator, .presets, .edit])
        XCTAssertEqual(back.heights[.navigator], 250)
        let down = back.movingDown(.navigator, among: [.navigator, .presets, .edit])
        XCTAssertEqual(down.right, [.histogram, .vectorscope, .presets, .navigator, .edit])
    }

    func testTheDockWordsNameTheNavigator() {
        XCTAssertTrue(DockWords.all.contains("Navigator"))
        XCTAssertEqual(NavigatorWords.all.count, Set(NavigatorWords.all).count, "no two words alike")
    }
}
