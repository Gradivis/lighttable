//
//  MaskHandlesEngineTests.swift
//  LightTableTests
//
//  Masks step 2C on the linked-in engine, on a scratch copy of the approved raw sample (as MaskPanelEngineTests): a mask drawn
//  and dragged on the photo is where its outline is, held against the red the engine draws, under every kind of framing; one
//  undo step for each drag and none when cancelled; LightTable's own masks untouched. With LT_MASK_RENDERS=<folder> the
//  overlay is drawn over the engine's picture as the loupe does and written there as PNGs, to be looked at.
//

import AppKit
import LightTableKit
import SwiftUI
import XCTest

@MainActor
final class MaskHandlesEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var engine: EmbeddedRenderEngine!
    private var session: EditSession!
    private let tool = MaskTool()

    private var raw: URL { folder.appending(path: "IMG.CR2") }

    override func setUp() async throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: RealSample.publicCR2)
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableMaskHandles/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: .embedded(engine, catalogue: catalogue, idle: .seconds(600))) { true }
        session = try XCTUnwrap(opened)
        tool.follow(session)
    }

    private var steps: Int { session.history.currentIndex }

    private func picture(_ mask: UInt32?, box: Int = 1200) async throws -> RenderedImage {
        var job = EditRenderQueue.Job.of(session, drafts: false, fitBox: FitRenderSize.Box(width: box, height: box))
        job.shownMask = mask
        let outcome = await EditRenderQueue.editorBlending(for: raw, engine: engine).submit(job)
        guard case let .picture(image) = outcome else { throw RenderEngineError.other("\(outcome)") }
        return image
    }

    /// The picture drawn at its own size, so points are pixels; `zoom` times that round its middle.
    private func canvas(_ size: CGSize, zoom: CGFloat = 1) throws -> MaskCanvas {
        MaskCanvas(map: try XCTUnwrap(tool.map), image: CGRect(x: size.width / 2 * (1 - zoom), y: size.height / 2 * (1 - zoom), width: size.width * zoom, height: size.height * zoom),
                   view: size)
    }

    private func draw(_ shape: MaskPlace.Shape, _ from: CGPoint, _ to: CGPoint, on canvas: MaskCanvas) async {
        if tool.drawing != shape { tool.arm(shape, in: session) }
        tool.pressToDraw(at: from, on: canvas)
        for step in 1...4 {
            let part = CGFloat(step) / 4
            tool.move(to: CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part), even: false, on: canvas, in: session)
        }
        tool.release(at: to, even: false, on: canvas, in: session)
        await tool.settled()
        await Task.yield()
    }

    private func drag(_ handle: MaskHandle, by x: CGFloat, _ y: CGFloat, on canvas: MaskCanvas) async throws {
        let drawing = MaskDrawing(try XCTUnwrap(tool.shown(in: session)), on: canvas)
        let from = try XCTUnwrap(drawing.knobs.first { $0.handle == handle }?.at, "\(handle) of \(String(describing: tool.shown(in: session))), knobs \(drawing.knobs)")
        tool.press(handle, at: from, on: canvas, turnEdge: drawing.turnEdge, in: session)
        for step in 1...4 { tool.move(to: CGPoint(x: from.x + x * CGFloat(step) / 4, y: from.y + y * CGFloat(step) / 4), even: false, on: canvas, in: session) }
        tool.release(at: CGPoint(x: from.x + x, y: from.y + y), even: false, on: canvas, in: session)
        await tool.settled()
        await Task.yield()
    }

    // MARK: Agreement with the picture

    /// How far, in pixels, the place where the red is half as strong as it gets lies from each point of `line`, looked for
    /// square across it. Only points well inside the picture, on pixels the red changes enough to be read.
    private func gaps(_ line: [CGPoint], _ plain: RenderedImage, _ red: RenderedImage) -> [Double] {
        let tint = [230.0, 30, 40]
        func cover(_ p: CGPoint) -> Double? {
            let (x, y) = (Int(p.x), Int(p.y))
            guard x >= 0, y >= 0, x < plain.width, y < plain.height else { return nil }
            let at = y * plain.stride + x * 4
            let channel = (0..<3).max { abs(tint[$0] - Double(plain.rgba[at + $0])) < abs(tint[$1] - Double(plain.rgba[at + $1])) }!
            let room = tint[channel] - Double(plain.rgba[at + channel])
            guard abs(room) > 60 else { return nil }
            return (Double(red.rgba[y * red.stride + x * 4 + channel]) - Double(plain.rgba[at + channel])) / (0.5 * room)
        }
        var found: [Double] = []
        for (a, b) in zip(line, line.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 0 else { continue }
            let count = max(1, Int(length / 25))
            for step in 0..<count {
                let part = CGFloat(step) / CGFloat(count)
                let p = CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part)
                guard CGRect(x: 0, y: 0, width: plain.width, height: plain.height).insetBy(dx: 14, dy: 14).contains(p) else { continue }
                let across = CGVector(dx: -(b.y - a.y) / length, dy: (b.x - a.x) / length)
                let cuts = stride(from: -12.0, through: 12, by: 0.25).compactMap { t in cover(CGPoint(x: p.x + across.dx * t, y: p.y + across.dy * t)).map { (t, $0) } }
                guard cuts.count == 97, abs(cuts[0].1 - cuts[96].1) > 0.1 else { continue }
                let rises = cuts[0].1 < cuts[96].1
                // The middle of the readings nearest a half, so that a noisy pixel does not decide.
                let below = cuts.filter { rises ? $0.1 < 0.5 : $0.1 >= 0.5 }.count
                found.append(-12.0 + Double(below) * 0.25 - 0.125)
            }
        }
        return found
    }

    private func check(_ what: String, _ line: [[CGPoint]], _ mask: UInt32, line number: UInt = #line) async throws {
        let (plain, red) = (try await picture(nil), try await picture(mask))
        let gaps = line.flatMap { self.gaps($0, plain, red) }.sorted { abs($0) < abs($1) }
        guard gaps.count >= 6 else { return XCTFail("\(what): only \(gaps.count) places to look at", line: number) }
        let (middle, most) = (abs(gaps[gaps.count / 2]), abs(gaps[Int(Double(gaps.count) * 0.95)]))
        print(String(format: "MASK 2C %@: %d places, median %.2f px, 95%% within %.2f px", what, gaps.count, middle, most))
        XCTAssertLessThan(middle, 1.25, what, line: number)
        XCTAssertLessThan(most, 2, what, line: number)
    }

    /// Draws both kinds under each framing, then drags them, and holds the outline against the red each time: an oval with a
    /// hard edge by its rim, a linear mask by its middle line, where the red is at half.
    func testTheOutlineIsOnTheRedUnderEveryFraming() async throws {
        let crop = #"{"settings":{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0.15,"x1":0.8,"y1":0.85},"angle":0}}}}"#
        let straighten = #"{"settings":{"crop":{"geometry":{"rect":{"x0":0.15,"y0":0.15,"x1":0.85,"y1":0.85},"angle":6}}}}"#
        let distortion = ("develop.merge", #"{"settings":{"optics":{"distortion":40}}}"#)
        let perspective = ("geometry.vertical", "35")
        let cases: [(String, [(String, String)])] = [
            ("nothing", []), ("lens profile", []), ("crop", [("develop.merge", crop)]), ("straighten", [("develop.merge", straighten)]), ("crop and lens profile", [("develop.merge", crop)]),
            ("straighten and lens profile", [("develop.merge", straighten)]), ("flip across", [("photo.flipHorizontal", "{}")]),
            ("flip down", [("photo.flipVertical", "{}")]), ("quarter turn", [("photo.rotateLeft", "{}")]), ("distortion", [distortion]), ("perspective", [perspective]),
            ("all together", [("photo.rotateLeft", "{}"), ("photo.flipHorizontal", "{}"), distortion, perspective, ("develop.merge", straighten)]),
        ]
        for (name, setup) in cases {
            // On by itself for this photo, and a bend of its own.
            _ = try await session.setLensProfile(name.contains("lens profile") || name == "all together")
            for (command, params) in setup {
                if let control = session.catalogue[command] {
                    session.edit { _ = $0.set(control, to: Double(params)!) }
                } else {
                    let done = try await session.perform(command, params: params)
                    XCTAssertTrue(done, "\(name): \(command)")
                }
            }
            tool.follow(session)
            await tool.refreshMap(for: session)
            let image = try await picture(nil)
            let size = CGSize(width: image.width, height: image.height)
            let canvas = try canvas(size)
            XCTAssertEqual(canvas.map.isPlain, !(name.contains("lens profile") || ["distortion", "perspective", "all together"].contains(name)), name)

            XCTAssertNotNil(canvas.map.mask(fromPicture: CGPoint(x: 0.497, y: 0.503)), "\(name): round the middle")

            // A hard-edged oval: drawn, feathered to nothing by its own handle, then moved, widened and turned.
            await draw(.radial, CGPoint(x: size.width * 0.45, y: size.height * 0.5), CGPoint(x: size.width * 0.57, y: size.height * 0.58), on: canvas)
            let oval = try XCTUnwrap(tool.selected(in: session)?.id)
            let knobs = MaskDrawing(try XCTUnwrap(tool.shown(in: session)), on: canvas).knobs
            let (middle, feather) = (try XCTUnwrap(knobs.first { $0.handle == .centre }).at, try XCTUnwrap(knobs.first { $0.handle == .feather }).at)
            try await drag(.feather, by: (feather.x - middle.x) * 1.5, (feather.y - middle.y) * 1.5, on: canvas)
            guard case .radial(_, _, _, _, 0, _)? = tool.shown(in: session) else { return XCTFail("\(name): still soft") }
            func rim() throws -> [[CGPoint]] { MaskDrawing(try XCTUnwrap(tool.shown(in: session)), on: canvas).outer }
            try await check("\(name), oval drawn", try rim(), oval)
            try await drag(.centre, by: 60, -45, on: canvas)
            try await drag(.edge(0), by: 24, 10, on: canvas)
            try await drag(.turn, by: 40, 25, on: canvas)
            try await check("\(name), oval moved, widened and turned", try rim(), oval)

            // A short linear mask, slanted; then its middle and one end.
            await draw(.linear, CGPoint(x: size.width * 0.4, y: size.height * 0.42), CGPoint(x: size.width * 0.44, y: size.height * 0.52), on: canvas)
            let line = try XCTUnwrap(tool.selected(in: session)?.id)
            func halfway() throws -> [[CGPoint]] { MaskDrawing(try XCTUnwrap(tool.shown(in: session)), on: canvas).middle }
            try await check("\(name), linear drawn", try halfway(), line)
            try await drag(.middle, by: 70, 30, on: canvas)
            try await drag(.none, by: -30, 12, on: canvas)
            try await check("\(name), linear moved and turned", try halfway(), line)

            // The same places zoomed in are the same mask.
            let near = try self.canvas(size, zoom: 4)
            for shape in [try XCTUnwrap(tool.shown(in: session))] {
                let (fit, zoomed) = (MaskDrawing(shape, on: canvas), MaskDrawing(shape, on: near))
                for (a, b) in zip(fit.knobs, zoomed.knobs) {
                    XCTAssertEqual(canvas.picture(a.at).x, near.picture(b.at).x, accuracy: 1e-6, name)
                    XCTAssertEqual(canvas.picture(a.at).y, near.picture(b.at).y, accuracy: 1e-6, name)
                }
                let (from, to) = (zoomed.knobs[2].at, CGPoint(x: zoomed.knobs[2].at.x + 80, y: zoomed.knobs[2].at.y - 40))
                let small = MaskDrag(.middle, of: shape, at: fit.knobs[2].at, on: canvas)?.shape(at: canvas.screen(ofPicture: near.picture(to)), even: false, on: canvas)
                let big = MaskDrag(.middle, of: shape, at: from, on: near)?.shape(at: to, even: false, on: near)
                guard case let .linear(a, b)? = small, case let .linear(c, d)? = big else { return XCTFail(name) }
                for (p, q) in [(a, c), (b, d)] {
                    XCTAssertEqual(p.x, q.x, accuracy: 1e-6, name)
                    XCTAssertEqual(p.y, q.y, accuracy: 1e-6, name)
                }
            }
            while session.undo() {}
            tool.follow(session)
        }
    }

    // MARK: Undo

    func testEachDragIsOneStepAndUndoAndRedoBringTheHandlesBack() async throws {
        await tool.refreshMap(for: session)
        let canvas = try canvas(CGSize(width: 1200, height: 800))
        await draw(.radial, CGPoint(x: 500, y: 400), CGPoint(x: 700, y: 500), on: canvas)
        XCTAssertEqual(steps, 1, "drawing is one step, however many moves")
        XCTAssertEqual(session.historySteps.last?.label, "Radial mask")
        let drawn = tool.shown(in: session)
        XCTAssertEqual(tool.overlay(in: session), 1)
        for (count, handle) in [MaskHandle.centre, .edge(0), .edge(1), .feather, .turn].enumerated() {
            let before = tool.shown(in: session)
            try await drag(handle, by: 30, 22, on: canvas)
            XCTAssertNil(tool.live)
            XCTAssertNotEqual(tool.shown(in: session), before, "\(handle)")
            XCTAssertEqual(steps, count + 2, "\(handle)")
            XCTAssertEqual(session.historySteps.last?.label, "Radial mask")
            XCTAssertFalse(session.interacting)
            XCTAssertFalse(session.commandGestureIsOpen)
        }
        let (last, document) = (tool.shown(in: session), session.document)
        for _ in 0..<5 { XCTAssertTrue(session.undo()) }
        tool.follow(session)
        XCTAssertEqual(tool.shown(in: session), drawn, "the shape and its handles as they were")
        for _ in 0..<5 { XCTAssertTrue(session.redo()) }
        XCTAssertEqual(session.document, document)
        XCTAssertEqual(tool.shown(in: session), last)
    }

    func testACancelledDragLeavesNoStep() async throws {
        await tool.refreshMap(for: session)
        let canvas = try canvas(CGSize(width: 1200, height: 800))
        await draw(.linear, CGPoint(x: 500, y: 300), CGPoint(x: 520, y: 500), on: canvas)
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.redo())
        tool.select(1, in: session)
        let (document, history) = (session.document, session.history)
        tool.press(.middle, at: CGPoint(x: 510, y: 400), on: canvas, in: session)
        for y in 1...5 {
            tool.move(to: CGPoint(x: 510, y: 400 + 20 * y), even: false, on: canvas, in: session)
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(tool.escape())
        XCTAssertEqual(session.document, document)
        await tool.settled()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.document, document, "no late answer lands either")
        XCTAssertEqual(session.history, history)
        XCTAssertFalse(session.interacting)
        XCTAssertFalse(session.commandGestureIsOpen)
        // The next drag works.
        tool.release(at: CGPoint(x: 510, y: 500), even: false, on: canvas, in: session)
        try await drag(.middle, by: 0, 40, on: canvas)
        XCTAssertEqual(steps, 2)
    }

    // MARK: LightTable's own masks

    func testHandleDragsLeaveDodgeBurnAndLensBlurByteForByte() async throws {
        let line = [CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.4, y: 0.7)]
        for mode in DodgeBurnMode.allCases {
            let painted = try await session.paintDodgeBurn(mode, points: line, size: 0.05, feather: 50, flow: 100, strength: 1)
            XCTAssertTrue(painted)
        }
        let matte = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        matte.setFillColor(gray: 1, alpha: 1)
        matte.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        let focused = try await session.focusLensBlur(on: try XCTUnwrap(matte.makeImage()))
        XCTAssertTrue(focused)
        func own() throws -> [String] {
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(session.document).utf8)) as? [String: Any])
            let masks = try XCTUnwrap(document["masks"] as? [[String: Any]]).filter { ["Dodge", "Burn", "Lens Blur Subject"].contains($0["name"] as? String) }
            return try (masks + [try XCTUnwrap(document["lens_blur"] as? [String: Any])]).map {
                String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self)
            }
        }
        let before = try own()
        XCTAssertEqual(before.count, 4)
        tool.follow(session)
        await tool.refreshMap(for: session)
        let canvas = try canvas(CGSize(width: 1200, height: 800))
        await draw(.radial, CGPoint(x: 480, y: 400), CGPoint(x: 640, y: 480), on: canvas)
        for handle in [MaskHandle.centre, .edge(2), .feather, .turn] { try await drag(handle, by: 25, 15, on: canvas) }
        await draw(.linear, CGPoint(x: 480, y: 300), CGPoint(x: 500, y: 480), on: canvas)
        for handle in [MaskHandle.middle, .full, .none] { try await drag(handle, by: 25, 15, on: canvas) }
        XCTAssertEqual(try own(), before)
        XCTAssertEqual(session.masks.order.count, 5)
    }

    /// A stroke on a hidden Dodge is seen: the real engine takes the eye in the same step.
    func testAStrokeShowsAHiddenDodgeAndAGradientCalledDodgeIsLeftAlone() async throws {
        func paint(_ x: Double) async throws {
            let painted = try await session.paintDodgeBurn(.dodge, points: [CGPoint(x: x, y: 0.4), CGPoint(x: x, y: 0.6)], size: 0.05, feather: 50, flow: 100, strength: 2)
            XCTAssertTrue(painted)
        }
        await tool.refreshMap(for: session)
        let canvas = try canvas(CGSize(width: 1200, height: 800))
        await draw(.linear, CGPoint(x: 500, y: 300), CGPoint(x: 520, y: 500), on: canvas)
        let named = try await session.perform("mask.rename", params: #"{"id":1,"name":"Dodge"}"#)
        XCTAssertTrue(named)
        let gradient = session.masks[1]
        XCTAssertFalse(DodgeBurnBrush.hasMasks(session.document))
        try await paint(0.4)
        XCTAssertEqual(session.masks.listed.map(\.kind), [.linear, .brush])
        tool.setVisible(2, false, in: session)
        await tool.settled()
        let (hidden, was) = (try await picture(nil, box: 600), steps)
        try await paint(0.6)
        XCTAssertEqual(steps, was + 1)
        XCTAssertEqual(session.masks[2]?.visible, true)
        let seen = try await picture(nil, box: 600)
        XCTAssertNotEqual(seen.rgba, hidden.rgba)
        XCTAssertEqual(session.masks[1], gradient)
        let reset = try await session.resetDodgeBurn()
        XCTAssertTrue(reset)
        XCTAssertEqual(session.masks.listed, [gradient].compactMap { $0 })
    }

    // MARK: To be looked at

    /// The map's own time, and one move of a handle: everything the pointer waits for.
    func testHandlesAreQuickToDraw() async throws {
        let bent = try await session.perform("develop.merge", params: #"{"settings":{"optics":{"distortion":40}}}"#)
        XCTAssertTrue(bent)
        tool.follow(session)
        let clock = ContinuousClock()
        let map = await clock.measure { await tool.refreshMap(for: session) }
        let canvas = try canvas(CGSize(width: 1200, height: 800))
        let shape = MaskShape.radial(center: CGPoint(x: 0.5, y: 0.5), rx: 0.3, ry: 0.2, angle: 20, feather: 50, invert: false)
        let drag = try XCTUnwrap(MaskDrag(.centre, of: shape, at: CGPoint(x: 600, y: 400), on: canvas))
        let moves = clock.measure {
            for step in 0..<50 {
                let moved = drag.shape(at: CGPoint(x: 600 + step, y: 400), even: false, on: canvas)
                _ = moved.map { MaskDrawing($0, on: canvas) }
            }
        }
        print("MASK 2C timings, distortion on, this build: the map \(map), one move \(moves / 50)")
        XCTAssertLessThan(moves / 50, .milliseconds(16), "a move is under a frame, even unoptimised")
    }

    func testRendersToLookAt() async throws {
        guard let path = ProcessInfo.processInfo.environment["LT_MASK_RENDERS"] else { throw XCTSkip("set LT_MASK_RENDERS to draw them") }
        let folder = URL(fileURLWithPath: path)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
        let view = CGSize(width: 1240, height: 860)
        for (photo, ev) in [("light", 2.0), ("dark", -2.5)] {
            session.edit { _ = $0.set(exposure, to: ev) }
            tool.follow(session)
            await tool.refreshMap(for: session)
            for zoom in [1.0, 3] {
                for shape in [MaskPlace.Shape.linear, .radial] {
                    let plain = try await picture(nil, box: 1200)
                    let fit = CGSize(width: plain.width, height: plain.height)
                    let rect = CGRect(x: (view.width - fit.width * zoom) / 2, y: (view.height - fit.height * zoom) / 2, width: fit.width * zoom, height: fit.height * zoom)
                    let canvas = MaskCanvas(map: try XCTUnwrap(tool.map), image: rect, view: view)
                    // Another mask first, for its pin.
                    tool.add(shape == .linear ? .radial : .linear, at: CGPoint(x: 0.56, y: 0.44), in: session)
                    await tool.settled()
                    if shape == .linear {
                        await draw(.linear, CGPoint(x: 560, y: 250), CGPoint(x: 640, y: 560), on: canvas)
                    } else {
                        await draw(.radial, CGPoint(x: 560, y: 470), CGPoint(x: 800, y: 620), on: canvas)
                        try await drag(.turn, by: 60, 0, on: canvas)
                    }
                    for red in [true, false] {
                        if tool.showsOverlay != red { tool.toggleOverlay(in: session) }
                        // Zoomed, the picture behind is rendered large enough to be sharp.
                        let shown = try await picture(tool.overlay(in: session), box: Int(1200 * zoom))
                        let image = NSImage(cgImage: try XCTUnwrap(EditPanel.image(shown)), size: rect.size)
                        let page = ZStack(alignment: .topLeading) {
                            Color(white: 0.09)
                            Image(nsImage: image).resizable().frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                            MaskOverlay(session: session, tool: tool, imageRect: rect, view: view)
                        }
                        .frame(width: view.width, height: view.height, alignment: .topLeading).clipped()
                        try await write(page, view, to: folder.appending(path: "\(photo)-\(shape)-\(zoom == 1 ? "fit" : "zoomed")\(red ? "-red" : "").png"))
                    }
                    while session.masks.order.count > 0, session.undo() {}
                    tool.follow(session)
                }
            }
        }
    }

    private func write(_ page: some View, _ size: CGSize, to url: URL) async throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: page)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
