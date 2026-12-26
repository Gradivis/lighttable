//
//  StraightenRulerTests.swift
//  LightTableKitTests
//
//  SR1: the straighten ruler's shared logic, from a crop tool's side: the angle two points ask for, and the live drag
//  as one undo step, against a stand-in session (no engine).
//

import CoreGraphics
import Foundation
import XCTest
@testable import LightTableKit

@MainActor
private final class FakeSession: EditSessioning {
    var document: String?
    var cropRefusal: String?
    var cropRefusalKnown = true
    var renderArguments: [String] = []
    var interacting = false
    var delay: Duration = .zero
    var refuse = false
    private(set) var sent: [Double] = []
    private(set) var started = 0
    private(set) var steps: [String] = []
    private var open: (id: Int, before: String?)?
    private var gestures = 0

    init(angle: Double = 0) { document = Self.document(angle) }

    static func document(_ angle: Double) -> String {
        #"{"orientation":"Normal","crop":{"geometry":{"rect":{"x0":0,"y0":0,"x1":1,"y1":1},"angle":\#(angle)},"flip_h":false,"flip_v":false}}"#
    }

    var angle: Double? { StraightenBase.geometry(of: document ?? "")?.angle }
    var canUndo: Bool { !steps.isEmpty }

    func perform(_ command: String, params: String, in gesture: CommandGesture?) async throws -> Bool {
        if refuse { throw CropRefused(reason: "refused") }
        XCTAssertEqual(command, "crop.straighten")
        let angle = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Double])?["angle"])
        started += 1
        if delay > .zero { try await Task.sleep(for: delay) }
        guard gesture == nil || gesture?.id == open?.id else { return false }
        sent.append(angle)
        let before = document
        document = Self.document(angle)
        if gesture == nil, let before { steps.append(before) }
        return document != before
    }

    func beginCommandGesture() -> CommandGesture {
        gestures += 1
        open = (gestures, document)
        return CommandGesture(id: gestures)
    }

    func endCommandGesture(_ gesture: CommandGesture) {
        guard let open, open.id == gesture.id else { return }
        self.open = nil
        if document != open.before, let before = open.before { steps.append(before) }
    }

    func cancelCommandGesture(_ gesture: CommandGesture) -> Bool {
        guard let open, open.id == gesture.id else { return false }
        self.open = nil
        document = open.before
        return true
    }

    func undo() {
        document = steps.removeLast()
    }
}

@MainActor
final class StraightenRulerTests: XCTestCase {
    private let picture = CGSize(width: 1000, height: 500)

    private func frame(_ session: FakeSession) throws -> CropFrame {
        try XCTUnwrap(CropFrame(document: try XCTUnwrap(session.document), picture: picture, in: CGRect(origin: .zero, size: picture)))
    }

    private func frame(angle: Double = 0) throws -> CropFrame { try frame(FakeSession(angle: angle)) }

    /// A line `degrees` from level (clockwise positive on screen, y down) through the middle, in the straightened frame, normalised.
    private func line(_ degrees: Double, length: Double = 400) -> (CGPoint, CGPoint) {
        let (dx, dy) = (length * cos(degrees * .pi / 180), length * sin(degrees * .pi / 180))
        let a = CGPoint(x: 0.5 - dx / 2 / picture.width, y: 0.5 - dy / 2 / picture.height)
        return (a, CGPoint(x: a.x + dx / picture.width, y: a.y + dy / picture.height))
    }

    // MARK: The angle two points ask for

    func testANearlyLevelLineIsMadeLevelWithTheRightSign() throws {
        let (a, b) = line(4)
        XCTAssertEqual(try XCTUnwrap(LevelLineDriver.angle(from: a, to: b, in: try frame())), -4, accuracy: 0.011, "sloping down to the right turns anticlockwise")
        let (c, d) = line(-4)
        XCTAssertEqual(try XCTUnwrap(LevelLineDriver.angle(from: c, to: d, in: try frame())), 4, accuracy: 0.011)
        XCTAssertEqual(LevelLineDriver.angle(from: b, to: a, in: try frame()), LevelLineDriver.angle(from: a, to: b, in: try frame()), "drawn either way round")
    }

    func testANearlyUprightLineIsMadeUprightNotLevel() throws {
        let (a, b) = line(86)
        XCTAssertEqual(try XCTUnwrap(LevelLineDriver.angle(from: a, to: b, in: try frame())), 4, accuracy: 0.011)
        let (c, d) = line(-87)
        XCTAssertEqual(try XCTUnwrap(LevelLineDriver.angle(from: c, to: d, in: try frame())), -3, accuracy: 0.011, "leaning the other way turns the other way")
    }

    func testTheAngleIsWhatIsLeftToRemoveAndWrapsIntoPlusMinus45() throws {
        let (a, b) = line(-10)
        XCTAssertEqual(try XCTUnwrap(LevelLineDriver.angle(from: a, to: b, in: try frame(angle: 20))), 30, accuracy: 0.011)
        XCTAssertEqual(try XCTUnwrap(LevelLineDriver.angle(from: a, to: b, in: try frame(angle: 40))), -40, accuracy: 0.011, "50 wraps to -40")
    }

    func testAClickSizedLineAsksForNothing() throws {
        XCTAssertNil(LevelLineDriver.angle(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.505, y: 0.502), in: try frame()))
    }

    // MARK: The live drag

    private func screen(_ frame: CropFrame, _ p: CGPoint) -> CGPoint { frame.screen(fromStraightened: p) }

    /// Drags the ruler along a line `degrees` from level in `steps` moves (screen points, through the frame at mouse-down).
    private func drag(_ driver: LevelLineDriver, _ session: FakeSession, to degrees: [Double]) throws -> CropFrame {
        let start = try frame(session)
        driver.begin(live: true)
        for degree in degrees {
            let (a, b) = line(degree)
            driver.update(from: screen(start, a), to: screen(start, b), in: try frame(session))
        }
        return start
    }

    private func settle(_ session: FakeSession, _ driver: LevelLineDriver, until done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    func testTheAngleFollowsThePointerAndTheWholeDragIsOneUndoStep() async throws {
        let session = FakeSession()
        let driver = LevelLineDriver(session: session)
        let start = try drag(driver, session, to: [2])
        try await settle(session, driver) { session.angle != 0 }
        XCTAssertEqual(try XCTUnwrap(session.angle), -2, accuracy: 0.05, "the photo turns while the ruler is dragged")
        XCTAssertNotNil(driver.centre)
        XCTAssertEqual(try XCTUnwrap(driver.liveAngle), -2, accuracy: 0.011)
        for degree in [3.0, 5.0] {
            let (a, b) = line(degree)
            driver.update(from: screen(start, a), to: screen(start, b), in: try frame(session))
            try await settle(session, driver) { abs((session.angle ?? 0) + degree) < 0.05 }
            XCTAssertEqual(try XCTUnwrap(session.angle), -degree, accuracy: 0.05)
        }
        let (a, b) = line(6)
        let now = try frame(session)
        let changed = await driver.end(from: now.straightened(fromScreen: screen(start, a)), to: now.straightened(fromScreen: screen(start, b)), in: now)
        XCTAssertTrue(changed)
        XCTAssertEqual(try XCTUnwrap(session.angle), -6, accuracy: 0.05)
        XCTAssertFalse(driver.isDragging)
        XCTAssertNil(driver.line)
        XCTAssertNil(driver.centre)
        XCTAssertEqual(session.steps.count, 1, "one undo step for the whole drag")
        session.undo()
        XCTAssertEqual(session.angle, 0)
    }

    func testMovesWhileOneIsOnItsWayAreCoalescedToTheNewest() async throws {
        let session = FakeSession()
        session.delay = .milliseconds(100)
        let driver = LevelLineDriver(session: session)
        let start = try drag(driver, session, to: [1])
        try await settle(session, driver) { session.started == 1 }
        for degree in [2.0, 3, 4, 5] {
            let (a, b) = line(degree)
            driver.update(from: screen(start, a), to: screen(start, b), in: try frame(session))
        }
        try await settle(session, driver) { session.sent.count >= 2 }
        XCTAssertEqual(session.sent.count, 2, "the first, then only the newest")
        XCTAssertEqual(try XCTUnwrap(session.sent.last), -5, accuracy: 0.011)
        let (a, b) = line(5)
        _ = await driver.end(from: a, to: b, in: start)
        XCTAssertEqual(session.sent.count, 2, "release at the angle already sent sends nothing more")
        XCTAssertEqual(session.steps.count, 1)
    }

    func testEscPutsBackTheStateBeforeTheDragWithNoStep() async throws {
        let session = FakeSession()
        let driver = LevelLineDriver(session: session)
        _ = try drag(driver, session, to: [3])
        try await settle(session, driver) { session.angle != 0 }
        driver.cancel()
        XCTAssertEqual(session.angle, 0)
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(driver.isDragging)
        XCTAssertNil(driver.liveAngle)
    }

    func testReleasingAsAClickPutsBackTheStateBeforeTheDrag() async throws {
        let session = FakeSession()
        let driver = LevelLineDriver(session: session)
        _ = try drag(driver, session, to: [3])
        try await settle(session, driver) { session.angle != 0 }
        let changed = await driver.end(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.501, y: 0.5), in: try frame(session))
        XCTAssertFalse(changed)
        XCTAssertEqual(session.angle, 0)
        XCTAssertFalse(session.canUndo)
    }

    func testARefusedRulerChangesNothingAndLeavesNoGestureOpen() async throws {
        let session = FakeSession()
        session.refuse = true
        let driver = LevelLineDriver(session: session)
        let start = try drag(driver, session, to: [3])
        for _ in 0..<20 { await Task.yield() }
        let (a, b) = line(3)
        let changed = await driver.end(from: start.straightened(fromScreen: screen(start, a)), to: start.straightened(fromScreen: screen(start, b)), in: start)
        XCTAssertFalse(changed)
        XCTAssertEqual(session.angle, 0)
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(driver.isDragging)
    }

    func testLevelStillSendsNothingUntilRelease() async throws {
        let session = FakeSession()
        let driver = LevelLineDriver(session: session)
        let start = try frame(session)
        driver.begin()
        let (a, b) = line(3)
        driver.update(from: screen(start, a), to: screen(start, b), in: start)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(session.sent, [])
        XCTAssertNil(driver.liveAngle)
        XCTAssertFalse(driver.isLive)
        let changed = await driver.end(from: a, to: b, in: start)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.sent.count, 1)
        XCTAssertEqual(session.steps.count, 1)
    }
}
