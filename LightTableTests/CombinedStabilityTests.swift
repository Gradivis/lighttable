//
//  CombinedStabilityTests.swift
//  LightTableTests
//
//  Combined pass, phase F: a pinch that ends over a grid tile never crashes the app
//  (only a mouse event's click count is read), and making previews takes less of the Mac.
//

import AppKit
import XCTest

final class CombinedStabilityTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    func testOnlyAMouseEventsClickCountIsRead() throws {
        let window = 0
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window,
                                                     context: nil, eventNumber: 1, clickCount: 2, pressure: 0))
        XCTAssertEqual(EventClicks.count(click), 2)
        // A key event, like a Magnify event, raises on clickCount; it counts as one click.
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window,
                                                 context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        XCTAssertEqual(EventClicks.count(key), 1)
        let other = try XCTUnwrap(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window, context: nil, subtype: 0, data1: 0, data2: 0))
        XCTAssertEqual(EventClicks.count(other), 1)
        XCTAssertEqual(EventClicks.count(nil), 1)
        XCTAssertFalse(EventClicks.mouseTypes.contains(.magnify))
    }

    /// Review fix: a pinch or scroll ending over a tile does nothing to it; a click, a key press or no event (an
    /// accessibility press) still acts.
    func testAGestureIsNeverAClick() throws {
        for type in [NSEvent.EventType.magnify, .rotate, .swipe, .smartMagnify, .scrollWheel] { XCTAssertTrue(EventClicks.gestureTypes.contains(type)) }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        XCTAssertFalse(EventClicks.isGesture(click))
        XCTAssertFalse(EventClicks.isGesture(nil))
        for file in ["LightTable/Views/PhotoshootView.swift", "LightTable/Views/PhotosTab.swift"] {
            let text = try String(contentsOf: repo.appending(path: file), encoding: .utf8)
            XCTAssertTrue(text.contains("if EventClicks.isGesture("), file)
        }
    }

    func testNoGridReadsTheClickCountStraightFromTheEvent() throws {
        for file in ["LightTable/Views/PhotoshootView.swift", "LightTable/Views/PhotosTab.swift"] {
            let text = try String(contentsOf: repo.appending(path: file), encoding: .utf8)
            XCTAssertFalse(text.contains("currentEvent?.clickCount"), file)
            XCTAssertFalse(text.contains("event?.clickCount"), file)
            XCTAssertTrue(text.contains("EventClicks.count("), file)
        }
    }

    func testPreviewsUseAQuarterOfTheCoresAtMostFour() {
        XCTAssertEqual(PreviewJob.concurrency(local: true, cores: 2), 1)
        XCTAssertEqual(PreviewJob.concurrency(local: true, cores: 8), 2)
        XCTAssertEqual(PreviewJob.concurrency(local: true, cores: 12), 3)
        XCTAssertEqual(PreviewJob.concurrency(local: true, cores: 24), 4)
        XCTAssertEqual(PreviewJob.concurrency(local: false, cores: 24), 3)
    }

    func testOneWorkerOnlyWhileMemoryIsShortOrTheMacIsHot() {
        XCTAssertEqual(PreviewJob.allowed(3, memoryShort: false, thermal: .nominal), 3)
        XCTAssertEqual(PreviewJob.allowed(3, memoryShort: false, thermal: .fair), 3)
        XCTAssertEqual(PreviewJob.allowed(3, memoryShort: true, thermal: .nominal), 1)
        XCTAssertEqual(PreviewJob.allowed(3, memoryShort: false, thermal: .serious), 1)
        XCTAssertEqual(PreviewJob.allowed(3, memoryShort: false, thermal: .critical), 1)
    }
}
