//
//  MaskHandlesTests.swift
//  LightTableTests
//
//  Masks step 2C, without the engine: what each handle does to a shape, the map from the picture to
//  the frame masks are kept in (a plain one and a bent one), and the drawing and dragging on the photo through the real
//  overlay, off screen, with clicks and drags sent through AppKit as HealClickGestureTests does, over the loupe's own
//  click-to-zoom and drag-to-pan. The picture tools and the Masks panel giving way to each other, the keys, the red stepping
//  aside, and the brushes keeping to their own masks. MaskHandlesEngineTests holds it all against the real picture.
//

import AppKit
import LightTableKit
import SwiftUI
import XCTest

/// An engine that knows linear and radial masks only, in a frame that is the picture's own (600 x 400).
final class FakeShapeEngine: @unchecked Sendable {
    // @unchecked: the counts are behind the lock.
    private let lock = NSLock()
    private var _sent: [String] = []
    var sent: [String] { lock.withLock { _sent } }
    private var _maps = 0
    var maps: Int { lock.withLock { _maps } }
    static let size = CGSize(width: 600, height: 400)
    private struct Refused: Error {}

    private func apply(_ command: EditSession.EngineCommand, to document: inout [String: Any]) throws {
        var masks = document["masks"] as? [[String: Any]] ?? []
        let p = (try? JSONSerialization.jsonObject(with: Data(command.params.utf8))) as? [String: Any] ?? [:]
        let index = masks.firstIndex { ($0["id"] as? Int) == p["id"] as? Int }
        func point(_ value: Any?) -> Any { (value as? [Double]).map { ["x": $0[0], "y": $0[1]] } ?? [:] }
        switch command.id {
        case "mask.add":
            var shape = p
            for key in ["start", "end", "center"] where p[key] != nil { shape[key] = point(p[key]) }
            let id = (masks.compactMap { $0["id"] as? Int }.max() ?? 0) + 1
            masks.append(["id": id, "name": "Mask \(id)", "visible": true, "components": [["shape": shape]]])
        case "mask.update":
            guard let index, let shape = p["shape"] else { throw Refused() }
            masks[index]["components"] = [["shape": shape]]
        case "mask.adjust":
            guard let index, let values = p["values"] else { throw Refused() }
            masks[index]["adjust"] = values
        case "mask.delete":
            guard let index else { throw Refused() }
            masks.remove(at: index)
        case "develop.merge": document.merge(p["settings"] as? [String: Any] ?? [:]) { _, new in new }
        default: throw Refused()
        }
        document["masks"] = masks
    }

    func environment(_ start: [String: Any] = [:]) -> EditSession.Environment {
        let start = EditState.canonical(start)!
        var environment = EditSession.Environment(settings: { _, edits in edits.document ?? start }, base: { _ in [:] },
                                                  now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600), document: { _ in start },
                                                  develop: { [self] _, edits, command in
            var document = (try? JSONSerialization.jsonObject(with: Data((edits.document ?? start).utf8))) as? [String: Any] ?? [:]
            if let command {
                lock.withLock { _sent.append(command.id) }
                try apply(command, to: &document)
            }
            return .init(document: EditState.canonical(document)!, controls: [:])
        })
        environment.maskPlace = { [self] _, _, points in
            lock.withLock { _maps += 1 }
            return (points, Self.size)
        }
        return environment
    }
}

@MainActor
final class MaskHandlesTests: XCTestCase {
    private var folder: URL!
    private let engine = FakeShapeEngine()
    private let tool = MaskTool()

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableMaskHandles/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open(_ start: [String: Any] = [:]) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: engine.environment(start)) { true }
        let session = try XCTUnwrap(opened)
        tool.follow(session)
        await tool.refreshMap(for: session)
        return session
    }

    /// The picture 600 x 400 in a view of 700 x 500, the mask's frame turned a quarter against it.
    private static let turned = MaskMap(points: MaskMap.nodes.map { CGPoint(x: $0.y, y: 1 - $0.x) }, size: CGSize(width: 400, height: 600))!
    private static let straight = MaskMap(points: MaskMap.nodes, size: FakeShapeEngine.size)!
    /// Bent as a lens bends it, and with no place past a circle round the photo.
    private static func bend(_ p: CGPoint) -> CGPoint? {
        let (x, y) = (p.x - 0.5, (p.y - 0.5) * 2 / 3)
        let r = x * x + y * y
        return r > 1 ? nil : CGPoint(x: 0.5 + x * (1 - 0.25 * r), y: 0.5 + y * (1 - 0.25 * r) * 1.5)
    }
    private static let bent = MaskMap(points: MaskMap.nodes.map(bend), size: FakeShapeEngine.size)!
    private static let view = CGSize(width: 700, height: 500)
    private func canvas(_ map: MaskMap = straight, zoom: CGFloat = 1) -> MaskCanvas {
        MaskCanvas(map: map, image: CGRect(x: 350 - 300 * zoom, y: 250 - 200 * zoom, width: 600 * zoom, height: 400 * zoom), view: Self.view)
    }

    private func near(_ a: CGPoint?, _ b: CGPoint, _ accuracy: CGFloat = 1e-6, _ what: String = "", line: UInt = #line) {
        guard let a else { return XCTFail("no place: \(what)", line: line) }
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, what, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, what, line: line)
    }

    private func ends(_ shape: MaskShape?, on canvas: MaskCanvas) -> (CGPoint, CGPoint) {
        guard case let .linear(start, end)? = shape, let a = canvas.screen(start), let b = canvas.screen(end) else { return (.zero, .zero) }
        return (a, b)
    }

    private struct Oval { var center = CGPoint.zero, rx = 0.0, ry = 0.0, angle = 0.0, feather = 0.0 }
    private func oval(_ shape: MaskShape?) -> Oval {
        guard case let .radial(center, rx, ry, angle, feather, _)? = shape else { return Oval() }
        return Oval(center: center, rx: rx, ry: ry, angle: angle, feather: feather)
    }

    // MARK: The map

    func testTheMapGoesThereAndBackPlainAndBent() throws {
        XCTAssertTrue(Self.straight.isPlain)
        XCTAssertTrue(Self.turned.isPlain)
        XCTAssertFalse(Self.bent.isPlain)
        near(Self.turned.mask(fromPicture: CGPoint(x: 0.2, y: 0.7)), CGPoint(x: 0.7, y: 0.8))
        near(Self.turned.picture(fromMask: CGPoint(x: 7, y: -4)), CGPoint(x: 5, y: 7), 1e-6, "a plain map is exact however far out")
        for x in stride(from: -0.2, through: 1.2, by: 0.07) {
            for y in stride(from: -0.3, through: 1.3, by: 0.09) {
                let p = CGPoint(x: x, y: y)
                guard let want = Self.bend(p), let m = Self.bent.mask(fromPicture: p) else { continue }
                near(m, want, 1.5e-4, "between the grid's points")
                near(Self.bent.picture(fromMask: m), p, 1e-5, "and back")
            }
        }
    }

    func testAPointWithNoPlaceIsNilAndNeverCrashes() {
        for p in [CGPoint(x: -0.9, y: -0.9), CGPoint(x: 1.95, y: 0.5), CGPoint(x: 40, y: 0.5), CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: CGFloat.infinity, y: 0)] {
            XCTAssertNil(Self.bent.mask(fromPicture: p), "\(p)")
        }
        for m in [CGPoint(x: 9, y: 9), CGPoint(x: -30, y: 0.5), CGPoint(x: CGFloat.nan, y: 0)] { XCTAssertNil(Self.bent.picture(fromMask: m), "\(m)") }
        XCTAssertNil(MaskMap(points: MaskMap.nodes.map { _ in nil }, size: FakeShapeEngine.size))
        XCTAssertNil(MaskMap(points: MaskMap.nodes.map { _ in .zero }, size: FakeShapeEngine.size), "flat")
        XCTAssertNil(MaskMap(points: [], size: FakeShapeEngine.size))
        // An oval that runs out of the photo is drawn in the pieces that have a place, a drag out there gives no shape.
        let wide = MaskShape.radial(center: CGPoint(x: 0.9, y: 0.5), rx: 0.6, ry: 0.6, angle: 0, feather: 50, invert: false)
        let drawing = MaskDrawing(wide, on: canvas(Self.bent))
        XCTAssertFalse(drawing.outer.isEmpty)
        XCTAssertTrue(drawing.knobs.allSatisfy { $0.at.x.isFinite && $0.at.y.isFinite })
        let drag = MaskDrag(.centre, of: wide, at: CGPoint(x: 590, y: 250), on: canvas(Self.bent))
        XCTAssertNil(drag?.shape(at: CGPoint(x: 5000, y: 250), even: false, on: canvas(Self.bent)))
        XCTAssertNil(MaskDrag(.centre, of: wide, at: CGPoint(x: 5000, y: 250), on: canvas(Self.bent)))
    }

    // MARK: Linear

    func testALinearMasksHandlesMoveTurnAndLengthen() throws {
        for map in [Self.straight, Self.turned, Self.bent] {
            for zoom in [1, 3.0] {
                let canvas = canvas(map, zoom: zoom)
                let shape = try XCTUnwrap(MaskGeometry.drawn(.linear, from: CGPoint(x: 300, y: 200), to: CGPoint(x: 340, y: 290), even: false, on: canvas))
                near(ends(shape, on: canvas).0, CGPoint(x: 300, y: 200), 1e-3)
                near(ends(shape, on: canvas).1, CGPoint(x: 340, y: 290), 1e-3)
                let drawing = MaskDrawing(shape, on: canvas)
                XCTAssertEqual(drawing.knobs.map(\.handle), [.full, .none, .middle])
                near(drawing.knobs[2].at, CGPoint(x: 320, y: 245), 1, "the middle")
                // Taken 5 points off its middle: nothing jumps.
                let grab = CGPoint(x: drawing.knobs[2].at.x + 5, y: drawing.knobs[2].at.y)
                XCTAssertEqual(drawing.hit(grab), .middle)
                let drag = try XCTUnwrap(MaskDrag(.middle, of: shape, at: grab, on: canvas))
                near(ends(drag.shape(at: grab, even: false, on: canvas), on: canvas).0, CGPoint(x: 300, y: 200), 1e-3, "still")
                let moved = ends(drag.shape(at: CGPoint(x: grab.x + 30, y: grab.y - 20), even: false, on: canvas), on: canvas)
                near(moved.0, CGPoint(x: 330, y: 180), 1.5)
                near(moved.1, CGPoint(x: 370, y: 270), 1.5, "both ends go along")
                // An end goes with the pointer, the other stays.
                let end = try XCTUnwrap(MaskDrag(.none, of: shape, at: CGPoint(x: 340, y: 290), on: canvas))
                let pulled = ends(end.shape(at: CGPoint(x: 400, y: 210), even: false, on: canvas), on: canvas)
                near(pulled.0, CGPoint(x: 300, y: 200), 1e-3)
                near(pulled.1, CGPoint(x: 400, y: 210), 1e-3)
                // Shift: a step of 15 degrees as seen, here level.
                let level = ends(end.shape(at: CGPoint(x: 400, y: 210), even: true, on: canvas), on: canvas)
                near(level.1, CGPoint(x: 300 + CGFloat(10100).squareRoot(), y: 200), 1e-3)
                let start = try XCTUnwrap(MaskDrag(.full, of: shape, at: CGPoint(x: 300, y: 200), on: canvas))
                let steep = ends(start.shape(at: CGPoint(x: 342, y: 220), even: true, on: canvas), on: canvas).0
                near(steep, CGPoint(x: 340, y: 290 - CGFloat(4904).squareRoot()), 1e-3, "upright about the other end")
            }
        }
    }

    func testALinearMaskIsNeverWithoutLength() throws {
        let canvas = canvas()
        let shape = MaskShape.linear(start: CGPoint(x: 0.4, y: 0.4), end: CGPoint(x: 0.6, y: 0.4))
        let place = try XCTUnwrap(canvas.screen(CGPoint(x: 0.6, y: 0.4)))
        let drag = try XCTUnwrap(MaskDrag(.none, of: shape, at: place, on: canvas))
        let other = try XCTUnwrap(canvas.screen(CGPoint(x: 0.4, y: 0.4)))
        guard case let .linear(start, end)? = drag.shape(at: other, even: false, on: canvas) else { return XCTFail() }
        XCTAssertEqual(start, CGPoint(x: 0.4, y: 0.4))
        XCTAssertEqual(end.x - start.x, MaskGeometry.minLength, accuracy: 1e-9)
        XCTAssertEqual(end.y, 0.4, accuracy: 1e-9)
    }

    // MARK: Radial

    func testARadialMasksHandles() throws {
        let canvas = canvas()
        let shape = MaskShape.radial(center: CGPoint(x: 0.5, y: 0.5), rx: 0.2, ry: 0.1, angle: 0, feather: 50, invert: true)
        let drawing = MaskDrawing(shape, on: canvas)
        func knob(_ handle: MaskHandle) throws -> CGPoint { try XCTUnwrap(drawing.knobs.first { $0.handle == handle }?.at) }
        near(try knob(.centre), CGPoint(x: 350, y: 250))
        near(try knob(.edge(0)), CGPoint(x: 470, y: 250))
        near(try knob(.edge(3)), CGPoint(x: 350, y: 190))
        near(try knob(.turn), CGPoint(x: 350, y: 190 - MaskGeometry.turnGap))
        near(try knob(.feather), CGPoint(x: 350 + 60 * 0.5.squareRoot(), y: 250 + 30 * 0.5.squareRoot()))
        func drag(_ handle: MaskHandle, by x: CGFloat, _ y: CGFloat, even: Bool = false) throws -> Oval {
            let at = handle == .inside ? CGPoint(x: 400, y: 260) : try knob(handle)
            XCTAssertEqual(drawing.hit(at), handle)
            let drag = try XCTUnwrap(MaskDrag(handle, of: shape, at: at, turnEdge: drawing.turnEdge, on: canvas))
            let new = try XCTUnwrap(drag.shape(at: CGPoint(x: at.x + x, y: at.y + y), even: even, on: canvas))
            guard case let .radial(_, _, _, _, _, invert) = new else { XCTFail(); return Oval() }
            XCTAssertTrue(invert, "what it covers is not turned round")
            return oval(new)
        }
        for handle in [MaskHandle.centre, .inside] {
            let moved = try drag(handle, by: 60, -40)
            near(moved.center, CGPoint(x: 0.6, y: 0.4))
            XCTAssertEqual([moved.rx, moved.ry, moved.feather], [0.2, 0.1, 50])
        }
        XCTAssertEqual(try drag(.edge(0), by: 60, 9).rx, 0.3, accuracy: 1e-9)
        XCTAssertEqual(try drag(.edge(0), by: 60, 9).ry, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try drag(.edge(2), by: 60, 0).rx, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try drag(.edge(3), by: 0, -30).ry, 0.15, accuracy: 1e-9)
        let both = try drag(.edge(1), by: 0, 30, even: true)
        XCTAssertEqual(both.ry, 0.15, accuracy: 1e-9)
        XCTAssertEqual(both.rx, 0.3, accuracy: 1e-9, "Shift keeps the proportions")
        XCTAssertEqual(try drag(.edge(0), by: -900, 0).rx, MaskGeometry.minRadius, "pulled through the middle: as small as it goes")
        // Turned: from straight up to the right is a quarter turn.
        let turned = try drag(.turn, by: 60 + MaskGeometry.turnGap, 60 + MaskGeometry.turnGap)
        XCTAssertEqual(turned.angle, 90, accuracy: 1e-9)
        XCTAssertEqual(try drag(.turn, by: 20, 0, even: true).angle.remainder(dividingBy: 15), 0, accuracy: 1e-9)
        // Feather: out makes the edge harder, in softer, and it stops at both ends.
        XCTAssertLessThan(try drag(.feather, by: 20, 10).feather, 50)
        XCTAssertEqual(try drag(.feather, by: 400, 200).feather, 0)
        XCTAssertEqual(try drag(.feather, by: -400, -200).feather, 100)
        XCTAssertNil(drawing.hit(CGPoint(x: 600, y: 400)))
    }

    func testATurnedOvalIsResizedAlongItsOwnAxesInATurnedPhoto() throws {
        let canvas = canvas(Self.turned)
        let shape = MaskShape.radial(center: CGPoint(x: 0.5, y: 0.5), rx: 0.2, ry: 0.1, angle: 30, feather: 50, invert: false)
        let drawing = MaskDrawing(shape, on: canvas)
        let edge = try XCTUnwrap(drawing.knobs.first { $0.handle == .edge(0) }?.at)
        let middle = CGPoint(x: 350, y: 250)
        let drag = try XCTUnwrap(MaskDrag(.edge(0), of: shape, at: edge, on: canvas))
        let out = CGPoint(x: middle.x + (edge.x - middle.x) * 1.5, y: middle.y + (edge.y - middle.y) * 1.5)
        let new = oval(drag.shape(at: out, even: false, on: canvas))
        XCTAssertEqual(new.rx, 0.3, accuracy: 1e-9)
        XCTAssertEqual(new.ry, 0.1, accuracy: 1e-9)
        XCTAssertEqual(new.angle, 30)
    }

    func testDrawingARadialGoesFromTheMiddleOutAndIsNeverASliver() throws {
        let canvas = canvas()
        func drawn(_ x: CGFloat, _ y: CGFloat, even: Bool = false) -> Oval {
            oval(MaskGeometry.drawn(.radial, from: CGPoint(x: 350, y: 250), to: CGPoint(x: 350 + x, y: 250 + y), even: even, on: canvas))
        }
        let plain = drawn(-120, 60)
        near(plain.center, CGPoint(x: 0.5, y: 0.5))
        for (value, want) in zip([plain.rx, plain.ry, plain.angle, plain.feather], [0.2, 0.1, 0, 50]) { XCTAssertEqual(value, want, accuracy: 1e-9) }
        XCTAssertEqual(drawn(120, 0).ry, 0.02, accuracy: 1e-9, "straight across")
        let circle = drawn(30, 40, even: true)
        XCTAssertEqual(circle.rx, 50.0 / 600, accuracy: 1e-9)
        XCTAssertEqual(circle.ry, 50.0 / 600, accuracy: 1e-9)
    }

    /// Every handle has its place wherever an oval is on a bent photo, however soft.
    func testNoHandleIsLostOnABentPhoto() {
        let canvas = canvas(Self.bent)
        for x in stride(from: 0.1, through: 0.9, by: 0.08) {
            for (rx, ry, angle) in [(0.05, 0.03, 0.0), (0.12, 0.2, 33), (0.003, 0.003, -80)] {
                for feather in [0.0, 37, 100] {
                    let drawing = MaskDrawing(.radial(center: CGPoint(x: x, y: 1 - x), rx: rx, ry: ry, angle: angle, feather: feather, invert: false), on: canvas)
                    XCTAssertEqual(drawing.knobs.count, 7, "\(x) \(rx) \(feather)")
                    XCTAssertEqual(drawing.outer.count, 1)
                }
            }
        }
    }

    /// However small, every handle of an oval can be taken; and the turning one goes where there is room.
    func testASmallOvalsHandlesAreApartAndTheTurningOneStaysInView() throws {
        let canvas = canvas()
        for feather in [0.0, 50, 100] {
            let drawing = MaskDrawing(.radial(center: CGPoint(x: 0.5, y: 0.5), rx: 0.004, ry: 0.003, angle: 20, feather: feather, invert: false), on: canvas)
            XCTAssertEqual(drawing.knobs.count, 7)
            for knob in drawing.knobs { XCTAssertEqual(drawing.hit(knob.at), knob.handle, "feather \(feather)") }
        }
        let top = MaskDrawing(.radial(center: CGPoint(x: 0.5, y: 0), rx: 0.2, ry: 0.2, angle: 0, feather: 50, invert: false), on: canvas)
        XCTAssertEqual(top.turnEdge, 1, "below, as there is no room above")
        XCTAssertEqual(MaskDrawing(.radial(center: CGPoint(x: 0.5, y: 0), rx: 0.2, ry: 0.2, angle: 0, feather: 50, invert: false), on: canvas, turnEdge: 3).turnEdge, 3,
                       "but it never changes sides in the middle of a drag")
    }

    // MARK: On the photo, through the overlay

    final class Counts { var tap = 0, pan = 0 }

    /// The loupe's stack round the overlay: its click-to-zoom and drag-to-pan on the view it lies over.
    private struct Loupe: View {
        let session: EditSession
        let tool: MaskTool
        let counts: Counts

        var body: some View {
            Color.gray
                .overlay { MaskOverlay(session: session, tool: tool, imageRect: CGRect(x: 50, y: 50, width: 600, height: 400), view: MaskHandlesTests.view) }
                .contentShape(Rectangle())
                .pointerStyle(.zoomIn)
                .gesture(SpatialTapGesture().onEnded { _ in counts.tap += 1 })
                .gesture(DragGesture(minimumDistance: 4).onChanged { _ in counts.pan += 1 })
        }
    }

    private func hosted(_ session: EditSession, _ counts: Counts) async throws -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: Self.view), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: Loupe(session: session, tool: tool, counts: counts).frame(width: Self.view.width, height: Self.view.height))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(200))
        return window
    }

    private func send(_ type: NSEvent.EventType, _ point: CGPoint, to window: NSWindow) async throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x, y: Self.view.height - point.y), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        window.sendEvent(event)
        try await Task.sleep(for: .milliseconds(30))
    }

    private func drag(_ window: NSWindow, _ from: CGPoint, _ to: CGPoint, release: Bool = true) async throws {
        try await send(.leftMouseDown, from, to: window)
        for step in 1...6 {
            let part = CGFloat(step) / 6
            try await send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part), to: window)
        }
        if release {
            try await send(.leftMouseUp, to, to: window)
            await tool.settled()
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private func click(_ window: NSWindow, _ at: CGPoint) async throws {
        try await send(.leftMouseDown, at, to: window)
        try await send(.leftMouseUp, at, to: window)
        // A tap is only told apart from a double-click after a while.
        try await Task.sleep(for: .milliseconds(600))
        await tool.settled()
        try await Task.sleep(for: .milliseconds(100))
    }

    func testDrawingDraggingAndClickingOnThePhoto() async throws {
        let (session, counts) = (try await open(), Counts())
        let window = try await hosted(session, counts)
        defer { window.close() }
        func steps() -> Int { session.history.currentIndex }

        // With no mask everything is the loupe's.
        try await click(window, CGPoint(x: 350, y: 250))
        try await drag(window, CGPoint(x: 350, y: 250), CGPoint(x: 300, y: 250))
        XCTAssertEqual(counts.tap, 1)
        XCTAssertGreaterThan(counts.pan, 0)
        (counts.tap, counts.pan) = (0, 0)

        // Add Linear, then a drag.
        tool.arm(.linear, in: session)
        XCTAssertEqual(tool.drawing, .linear)
        try await Task.sleep(for: .milliseconds(100))
        try await drag(window, CGPoint(x: 350, y: 170), CGPoint(x: 350, y: 290))
        XCTAssertNil(tool.drawing, "one mask for each press of the button")
        XCTAssertEqual(steps(), 1)
        XCTAssertEqual(session.historySteps.last?.label, "Linear mask")
        XCTAssertEqual(tool.selected(in: session)?.shape, .linear(start: CGPoint(x: 0.5, y: 0.3), end: CGPoint(x: 0.5, y: 0.6)))
        XCTAssertEqual(tool.overlay(in: session), 1)
        XCTAssertNil(tool.live)

        // Its middle handle, then its far line away from the handle.
        try await drag(window, CGPoint(x: 350, y: 230), CGPoint(x: 410, y: 230))
        near(ends(tool.selected(in: session)?.shape, on: canvas()).0, CGPoint(x: 410, y: 170))
        try await drag(window, CGPoint(x: 150, y: 290), CGPoint(x: 150, y: 330))
        near(ends(tool.selected(in: session)?.shape, on: canvas()).1, CGPoint(x: 410, y: 330))
        XCTAssertEqual(steps(), 3)
        try await click(window, CGPoint(x: 410, y: 250))
        XCTAssertEqual(steps(), 3, "a click on a handle changes nothing")
        XCTAssertEqual([counts.tap, counts.pan], [0, 0], "and none of it reached the loupe")

        // Away from the handles the loupe is as it was.
        try await click(window, CGPoint(x: 200, y: 400))
        XCTAssertEqual(counts.tap, 1)
        try await drag(window, CGPoint(x: 200, y: 400), CGPoint(x: 260, y: 400))
        XCTAssertGreaterThan(counts.pan, 0)
        XCTAssertEqual(steps(), 3)
        (counts.tap, counts.pan) = (0, 0)

        // Add Radial, then a click: the default shape round it.
        tool.arm(.radial, in: session)
        try await Task.sleep(for: .milliseconds(100))
        try await click(window, CGPoint(x: 230, y: 330))
        let placed = oval(tool.selected(in: session)?.shape)
        near(placed.center, CGPoint(x: 0.3, y: 0.7), 1e-9)
        XCTAssertEqual(placed.rx, 0.25, accuracy: 1e-9)
        XCTAssertEqual(session.historySteps.last?.label, "Radial mask")
        XCTAssertNil(tool.drawing)
        XCTAssertEqual(counts.tap, 0)

        // Inside it a click zooms and a drag moves it.
        try await click(window, CGPoint(x: 170, y: 340))
        XCTAssertEqual(counts.tap, 1)
        try await drag(window, CGPoint(x: 170, y: 340), CGPoint(x: 230, y: 300))
        near(oval(tool.selected(in: session)?.shape).center, CGPoint(x: 0.4, y: 0.6))
        XCTAssertEqual(counts.pan, 0)
        XCTAssertEqual(steps(), 5)
        // Outside it the loupe is as it was (an oval has no lines, whose empty place once took every press).
        try await click(window, CGPoint(x: 620, y: 80))
        XCTAssertEqual(counts.tap, 2)
        try await drag(window, CGPoint(x: 620, y: 80), CGPoint(x: 560, y: 80))
        XCTAssertGreaterThan(counts.pan, 0)
        XCTAssertEqual(steps(), 5)

        // The other mask's pin.
        try await click(window, CGPoint(x: 410, y: 250))
        XCTAssertEqual(tool.selected(in: session)?.kind, .linear)
        XCTAssertEqual(counts.tap, 2, "the pin's click is not a zoom")
        XCTAssertEqual(steps(), 5)
        XCTAssertEqual(engine.maps, 2, "the map once, and the click's own place: no drag asked the engine where it was")
    }

    func testEscInTheMiddleOfADragPutsItBackWithNoStep() async throws {
        let (session, counts) = (try await open(), Counts())
        let window = try await hosted(session, counts)
        defer { window.close() }
        tool.add(.linear, in: session)
        await tool.settled()
        let (document, history) = (session.document, session.history)
        try await Task.sleep(for: .milliseconds(150))
        try await drag(window, CGPoint(x: 350, y: 250), CGPoint(x: 350, y: 120), release: false)
        XCTAssertTrue(tool.isDragging)
        XCTAssertNotEqual(session.document, document)
        XCTAssertTrue(tool.escape())
        XCTAssertEqual(session.document, document, "at once")
        XCTAssertEqual(session.history, history)
        // The hand goes on moving, then lets go: nothing more happens.
        try await send(.leftMouseDragged, CGPoint(x: 350, y: 80), to: window)
        try await send(.leftMouseUp, CGPoint(x: 350, y: 80), to: window)
        await tool.settled()
        XCTAssertEqual(session.history, history)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(tool.isBusy)
        XCTAssertNil(tool.live)
        XCTAssertFalse(tool.escape(), "nothing left for Esc: the panel's turn")

        // A new mask in the middle of being drawn: it goes, the one chosen before is chosen again, and Add stays on.
        tool.arm(.radial, in: session)
        try await Task.sleep(for: .milliseconds(100))
        try await drag(window, CGPoint(x: 300, y: 200), CGPoint(x: 380, y: 260), release: false)
        XCTAssertEqual(session.masks.order, [1, 2])
        XCTAssertEqual(tool.selected(in: session)?.id, 2, "chosen while it is drawn, so its red shows")
        XCTAssertEqual(tool.overlay(in: session), 2)
        XCTAssertTrue(tool.escape())
        try await send(.leftMouseUp, CGPoint(x: 380, y: 260), to: window)
        await tool.settled()
        XCTAssertEqual(session.masks.order, [1])
        XCTAssertEqual(session.history, history)
        XCTAssertEqual(tool.selected(in: session)?.id, 1)
        XCTAssertEqual(tool.drawing, .radial)
        XCTAssertTrue(tool.escape())
        XCTAssertNil(tool.drawing)
        XCTAssertEqual([counts.tap, counts.pan], [0, 0])
    }

    // MARK: Add, keys and what gives way

    func testTheAddButtonsGoOnAndOff() async throws {
        let session = try await open()
        tool.arm(.linear, in: session)
        tool.arm(.radial, in: session)
        XCTAssertEqual(tool.drawing, .radial, "the other one takes over")
        tool.arm(.radial, in: session)
        XCTAssertNil(tool.drawing)
        tool.arm(.linear, in: session)
        tool.follow(nil)
        XCTAssertNil(tool.drawing, "the panel shut")
        tool.follow(session)
        tool.add(.linear, in: session)
        await tool.settled()
        XCTAssertEqual(tool.overlay(in: session), 1)
        tool.arm(.radial, in: session)
        XCTAssertNil(tool.overlay(in: session), "the last mask's red and handles are away while a new one waits")
        XCTAssertNil(tool.shown(in: session))
        tool.select(1, in: session)
        XCTAssertNil(tool.drawing, "a mask chosen in the list instead")
        XCTAssertEqual(tool.overlay(in: session), 1)
        XCTAssertEqual(session.masks.order, [1])
    }

    func testDeleteAndOAreTheMasksOnlyWhileThePanelIsOpenAndNothingIsTyped() async throws {
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: false, healToolShown: false, masksShown: true), .deleteMask)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: true, healToolShown: false, masksShown: true), .leaveToTyping)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: false, healToolShown: true, masksShown: true), .deleteHealSelection)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: false, healToolShown: false), .swallow)
        for key in ["o", "O"] {
            XCTAssertTrue(MaskTool.isOverlayKey(key, open: true))
            XCTAssertFalse(MaskTool.isOverlayKey(key, open: false))
            XCTAssertFalse(MaskTool.isOverlayKey(key, open: true, typing: true))
            XCTAssertFalse(MaskTool.isOverlayKey(key, open: true, otherModifiers: true))
            XCTAssertNil(LoupeShortcut.inLoupe(key, cropToolOpen: false), "free in the loupe")
            XCTAssertNil(OriginalLoupeModel.command(key))
        }
        let session = try await open(["masks": [["id": 4, "name": "Dodge", "components": [["shape": ["kind": "brush"]]]]]])
        tool.deleteSelected(in: session)
        await tool.settled()
        XCTAssertEqual(session.masks.order, [4], "none chosen")
        tool.select(4, in: session)
        XCTAssertNil(tool.shown(in: session), "a brush mask has no handles")
        XCTAssertTrue(tool.pins(in: session).isEmpty)
        tool.deleteSelected(in: session)
        await tool.settled()
        XCTAssertEqual(session.masks.order, [], "Dodge too, as its menu does")
    }

    func testEveryPictureToolAndTheMasksPanelGiveWayBothWays() {
        let editor = LoupeEditor(sessions: EditSessions(), context: LoupeEditor.Context(
            catalogue: { throw CancellationError() }, environment: { _ in fatalError("not opened") }, confirmLightroom: { true }),
                                 preference: EditPanelPreference(load: { false }, save: { _ in }), panelOrderStore: PreferencesStore(folder: nil))
        let tools = PictureTools(crop: CropToolModel(), heal: HealToolModel(), redEye: RedEyeToolModel(), editor: editor)
        let opens: [(String, () -> Void)] = [
            ("Crop", { tools.crop.open() }), ("Heal", { tools.heal.open() }), ("Red Eye", { tools.redEye.open() }),
            ("Lens Blur's brush", { editor.lensBlurBrush.choose(.focus) }), ("Dodge", { editor.dodgeBurnBrush.choose(.dodge) }),
            ("Burn", { editor.dodgeBurnBrush.choose(.burn) }), ("the focal range", { editor.lensBlurDepth.picking = true }),
            ("Visualize Depth", { editor.lensBlurDepth.visualize = true }),
        ]
        for (name, open) in opens {
            XCTAssertFalse(tools.isOpen)
            open()
            XCTAssertTrue(tools.isOpen, name)
            editor.dockView = .masks
            tools.closeMasks()
            XCTAssertEqual(editor.dockView, .develop, "\(name) opened: Masks gives way")
            tools.close()
            XCTAssertFalse(tools.isOpen, "Masks opened: \(name) gives way")
        }
        editor.dockView = .history
        tools.closeMasks()
        XCTAssertEqual(editor.dockView, .history, "History is left alone")
    }

    // MARK: The red, and the map

    func testTheRedStepsAsideWhileASliderMovesAndNotForAClick() async throws {
        let session = try await open()
        tool.add(.radial, in: session)
        await tool.settled()
        let exposure = MaskSliders.groups[1].controls[0]
        XCTAssertEqual(tool.overlay(in: session), 1)
        tool.set(exposure, to: 1, dragging: true, in: session)
        XCTAssertEqual(tool.overlay(in: session), 1, "a click on the track does not blink it")
        tool.set(exposure, to: 1, dragging: true, in: session)
        XCTAssertEqual(tool.overlay(in: session), 1)
        tool.set(exposure, to: 1.2, dragging: true, in: session)
        XCTAssertNil(tool.overlay(in: session), "away while it moves")
        XCTAssertTrue(tool.showsOverlay, "the button stays on")
        tool.endDrag(in: session)
        XCTAssertNil(tool.overlay(in: session), "until the last value is in")
        await tool.settled()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(tool.overlay(in: session), 1)
        XCTAssertEqual(session.masks[1]?.adjust["exposure"], 1.2)
        // A handle keeps it up.
        let canvas = canvas()
        tool.press(.centre, at: CGPoint(x: 350, y: 250), on: canvas, in: session)
        for x in 1...5 {
            tool.move(to: CGPoint(x: 350 + 10 * x, y: 250), even: false, on: canvas, in: session)
            XCTAssertEqual(tool.overlay(in: session), 1)
        }
        tool.release(at: CGPoint(x: 400, y: 250), even: false, on: canvas, in: session)
        await tool.settled()
        XCTAssertEqual(tool.overlay(in: session), 1)
    }

    func testTheMapIsAskedForAgainOnlyWhenTheFramingChanges() async throws {
        let session = try await open()
        XCTAssertEqual(engine.maps, 1)
        tool.add(.radial, in: session)
        await tool.settled()
        let after = engine.maps
        await tool.refreshMap(for: session)
        XCTAssertEqual(engine.maps, after, "a mask changes nothing")
        XCTAssertFalse(tool.mapIsOld)
        let cropped = try await session.perform("develop.merge", params: #"{"settings":{"crop":{"flip_h":true}}}"#)
        XCTAssertTrue(cropped)
        await tool.refreshMap(for: session)
        XCTAssertEqual(engine.maps, after + 1)
        XCTAssertTrue(session.undo())
        await tool.refreshMap(for: session)
        XCTAssertEqual(engine.maps, after + 2, "an undo of a crop too")
    }

    func testTheWindowLosingFocusEndsADragWhereItIs() async throws {
        let session = try await open()
        tool.add(.linear, in: session)
        await tool.settled()
        let (canvas, was) = (canvas(), session.history.currentIndex)
        tool.press(.middle, at: CGPoint(x: 350, y: 250), on: canvas, in: session)
        tool.move(to: CGPoint(x: 350, y: 200), even: false, on: canvas, in: session)
        tool.focusLost()
        await tool.settled()
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(session.interacting)
        XCTAssertEqual(session.history.currentIndex, was + 1)
        tool.move(to: CGPoint(x: 350, y: 100), even: false, on: canvas, in: session)
        XCTAssertNil(tool.live)
    }
}
