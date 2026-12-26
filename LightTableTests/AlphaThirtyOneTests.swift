//
//  AlphaThirtyOneTests.swift
//  LightTableTests
//
//  Alpha 31: how the window moves between screens (Motion): which style under Reduce Motion and in the off-screen
//  check, which way a move goes, and that the window history remembers where each move came from, for Back and
//  Forward as for a click.
//

import XCTest

final class AlphaThirtyOneTests: XCTestCase {
    private let gallery = Screen.gallery(URL(fileURLWithPath: "/tmp/Finals/Wedding"), .photos)
    private let other = Screen.gallery(URL(fileURLWithPath: "/tmp/Finals/Portraits"), .photos)

    func testTheCheckGetsNoAnimationWhateverReduceMotionSays() {
        XCTAssertEqual(Motion.style(reduceMotion: false, checking: true), .instant)
        XCTAssertEqual(Motion.style(reduceMotion: true, checking: true), .instant)
    }

    func testReduceMotionKeepsTheFadeAndDropsTheDrift() {
        XCTAssertEqual(Motion.style(reduceMotion: true, checking: false), .fade)
        XCTAssertEqual(Motion.style(reduceMotion: false, checking: false), .drift)
        for direction in [Motion.Direction.deeper, .shallower, .across] {
            XCTAssertEqual(Motion.offset(.fade, direction), 0)
            XCTAssertEqual(Motion.offset(.instant, direction), 0)
        }
    }

    func testGoingDeeperComesFromTheTrailingSideAndBackOutFromTheLeading() {
        XCTAssertEqual(Motion.offset(.drift, .deeper), Motion.drift)
        XCTAssertEqual(Motion.offset(.drift, .shallower), -Motion.drift)
        XCTAssertEqual(Motion.offset(.drift, .across), 0)
        XCTAssertGreaterThan(Motion.drift, 0)
        XCTAssertLessThanOrEqual(Motion.drift, 16, "the drift is a hint, not a slide")
    }

    func testTheDurationIsShort() {
        XCTAssertGreaterThanOrEqual(Motion.duration, 0.2)
        XCTAssertLessThanOrEqual(Motion.duration, 0.25)
    }

    func testDirectionFollowsDepth() {
        XCTAssertEqual(Motion.direction(from: .personas, to: .home), .deeper)
        XCTAssertEqual(Motion.direction(from: .home, to: gallery), .deeper)
        XCTAssertEqual(Motion.direction(from: .clients, to: .client("anna")), .deeper)
        XCTAssertEqual(Motion.direction(from: .client("anna"), to: gallery), .deeper)
        XCTAssertEqual(Motion.direction(from: gallery, to: .home), .shallower)
        XCTAssertEqual(Motion.direction(from: gallery, to: .client("anna")), .shallower)
        XCTAssertEqual(Motion.direction(from: .home, to: .personas), .shallower)
    }

    func testSidewaysMovesOnlyCrossFade() {
        XCTAssertEqual(Motion.direction(from: .home, to: .clients), .across)
        XCTAssertEqual(Motion.direction(from: gallery, to: other), .across)
        XCTAssertEqual(Motion.direction(from: gallery, to: .gallery(gallery.galleryID!, .settings)), .across)
        XCTAssertEqual(Motion.direction(from: .home, to: .home), .across)
        XCTAssertEqual(Motion.direction(from: nil, to: gallery), .across, "the first screen has nothing to move from")
    }

    func testTheHistoryRemembersWhereEachMoveCameFrom() {
        let navigator = Navigator(start: .personas)
        XCTAssertNil(navigator.cameFrom)
        navigator.choose(.persona("studio"))
        navigator.go(gallery)
        XCTAssertEqual(navigator.cameFrom, .home)
        XCTAssertEqual(Motion.direction(from: navigator.cameFrom, to: navigator.current), .deeper)

        navigator.back()
        XCTAssertEqual(navigator.cameFrom, gallery)
        XCTAssertEqual(Motion.direction(from: navigator.cameFrom, to: navigator.current), .shallower, "Back out of a gallery")

        navigator.forward()
        XCTAssertEqual(navigator.cameFrom, .home)
        XCTAssertEqual(Motion.direction(from: navigator.cameFrom, to: navigator.current), .deeper, "Forward into it again")
    }

    func testAMoveThatGoesNowhereLeavesWhereItCameFrom() {
        let navigator = Navigator(start: .home, scope: .persona("studio"))
        navigator.go(.clients)
        navigator.go(.clients)
        XCTAssertEqual(navigator.cameFrom, .home)
        navigator.forward()
        XCTAssertEqual(navigator.cameFrom, .home, "Forward with nothing ahead moves nothing")
    }
}
