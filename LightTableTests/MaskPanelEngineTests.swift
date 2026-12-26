//
//  MaskPanelEngineTests.swift
//  LightTableTests
//
//  Masks step 2B on the linked-in engine, on a scratch copy of the approved raw sample (as EditModelEngineTests: skipped where
//  it is missing, the sample only read, nothing deleted): everything the Masks panel does, one undo step each; a slider's
//  drag drafting and then not; Dodge, Burn and Lens Blur's mask left exactly as they are; a new mask in the middle of a
//  cropped picture; save and reopen; the red overlay leaving nothing behind. The timings run with LT_SPEED=1.
//

import CoreGraphics
import LightTableKit
import XCTest

@MainActor
final class MaskPanelEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var engine: EmbeddedRenderEngine!
    private var session: EditSession!
    private let tool = MaskTool()

    private var raw: URL { folder.appending(path: "IMG.CR2") }

    override func setUp() async throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: RealSample.publicCR2)
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableMaskPanel/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        session = try await open()
        tool.follow(session)
    }

    private func open() async throws -> EditSession {
        let catalogue = try await engine.catalogue()
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: .embedded(engine, catalogue: catalogue, idle: .seconds(600))) { true }
        return try XCTUnwrap(opened)
    }

    private var steps: Int { session.history.currentIndex }
    private var listed: [PhotoMask] { session.masks.listed }
    private var exposure: Control { MaskSliders.groups[1].controls[0] }

    private func object(_ session: EditSession) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(session.document).utf8)) as? NSDictionary)
    }

    /// Runs one thing the panel does and checks it is one undo step under this name.
    private func step(_ name: String, line: UInt = #line, _ act: () -> Void) async {
        let before = steps
        act()
        await tool.settled()
        XCTAssertEqual(steps, before + 1, "one step: \(name)", line: line)
        XCTAssertEqual(session.historySteps.last?.label, name, line: line)
        XCTAssertNil(tool.notice, line: line)
        XCTAssertFalse(session.interacting, line: line)
    }

    private func add(_ shape: MaskPlace.Shape) async -> UInt32 {
        tool.add(shape, in: session)
        await tool.settled()
        return tool.selected(in: session)?.id ?? 0
    }

    // MARK: Actions

    func testEveryActionIsOneNamedStepAndUndoTakesItBack() async throws {
        let start = session.document
        await step("Linear mask") { tool.add(.linear, in: session) }
        XCTAssertEqual(tool.selected(in: session)?.kind, .linear, "the new one is chosen")
        XCTAssertEqual(tool.overlay(in: session), 1, "and shown in red, as it changes nothing yet")
        XCTAssertEqual(listed[0].adjust.filter { $0.value != 0 }, ["amount": 100])
        await step("Radial mask") { tool.add(.radial, in: session) }
        XCTAssertEqual(tool.selected(in: session)?.id, 2)
        await step("Rename mask") { tool.rename(1, to: "  Sky ", in: session) }
        XCTAssertEqual(listed.map(\.name), ["Sky", "Mask 2"])
        await step("Invert mask") { tool.invert(1, in: session) }
        XCTAssertTrue(listed[0].invert)
        await step("Hide mask") { tool.setVisible(1, false, in: session) }
        XCTAssertFalse(listed[0].visible)
        await step("Show mask") { tool.setVisible(1, true, in: session) }
        await step("Duplicate mask") { tool.duplicate(1, in: session) }
        XCTAssertEqual(listed.map(\.name), ["Sky", "Sky copy", "Mask 2"])
        XCTAssertEqual(tool.selected(in: session)?.id, 3, "the copy is chosen")
        await step("Reorder masks") { tool.move(3, onto: 2, in: session) }
        XCTAssertEqual(session.masks.order, [1, 2, 3])
        await step("Delete mask") { tool.delete(3, in: session) }
        XCTAssertNil(tool.selected(in: session), "gone, so no longer chosen")
        XCTAssertFalse(tool.showsOverlay)
        while session.undo() {}
        XCTAssertEqual(session.document, start)
    }

    /// Clicked faster than the engine answers: each still lands, in order.
    func testQuickClicksAllLand() async throws {
        for _ in 0..<2 { tool.add(.linear, in: session) }
        tool.setVisible(1, false, in: session)
        await tool.settled()
        XCTAssertEqual(session.masks.order, [1, 2])
        XCTAssertEqual(listed.map(\.visible), [false, true])
        tool.rename(1, to: "First", in: session)
        tool.invert(1, in: session)
        tool.duplicate(1, in: session)
        await tool.settled()
        XCTAssertEqual(listed.map(\.name), ["First", "First copy", "Mask 2"])
        XCTAssertEqual(listed.map(\.invert), [true, true, false])
    }

    func testAMaskThatIsGoneIsNoLongerChosen() async throws {
        let id = await add(.radial)
        XCTAssertTrue(session.undo())
        XCTAssertNil(tool.selected(in: session), "at once")
        XCTAssertNil(tool.overlay(in: session))
        tool.follow(session)
        XCTAssertTrue(session.redo())
        XCTAssertEqual(listed.map(\.id), [id])
        XCTAssertNil(tool.selected(in: session), "and it stays so when the mask comes back")
        tool.select(id, in: session)
        tool.toggleOverlay(in: session)
        XCTAssertEqual(tool.overlay(in: session), id)
        tool.follow(nil)
        XCTAssertNil(tool.overlay(in: session), "the panel shut: no red")
        XCTAssertEqual(tool.selected(in: session)?.id, id, "open again on the same photo: still chosen")
        // Another photo has a mask 1 of its own.
        let other = folder.appending(path: "OTHER.CR2")
        try fm.copyItem(at: raw, to: other)
        let opened = try await EditSession.open(other, catalogue: session.catalogue, environment: .embedded(engine, catalogue: session.catalogue)) { true }
        let second = try XCTUnwrap(opened)
        let added = try await second.addMask(.linear)
        XCTAssertTrue(added)
        XCTAssertNil(tool.selected(in: second))
        tool.toggleOverlay(in: session)
        tool.follow(second)
        XCTAssertNil(tool.selected(in: second))
        XCTAssertFalse(tool.showsOverlay)
    }

    // MARK: LightTable's own masks

    /// Dodge, Burn and Lens Blur's mask, with one of mine on either side of the last.
    private func withOwnMasks() async throws -> (first: UInt32, last: UInt32) {
        let line = [CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.4, y: 0.7)]
        for mode in DodgeBurnMode.allCases {
            let painted = try await session.paintDodgeBurn(mode, points: line, size: 0.05, feather: 50, flow: 100, strength: 1)
            XCTAssertTrue(painted)
        }
        let first = await add(.linear)
        let matte = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        matte.setFillColor(gray: 1, alpha: 1)
        matte.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        let focused = try await session.focusLensBlur(on: try XCTUnwrap(matte.makeImage()))
        XCTAssertTrue(focused)
        let last = await add(.radial)
        return (first, last)
    }

    private func own() throws -> [String] {
        let document = try object(session)
        let masks = try XCTUnwrap(document["masks"] as? [NSDictionary]).filter { ["Dodge", "Burn", "Lens Blur Subject"].contains($0["name"] as? String) }
        return try (masks + [try XCTUnwrap(document["lens_blur"] as? NSDictionary)]).map {
            String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    func testNothingThePanelDoesTouchesDodgeBurnOrLensBlursMask() async throws {
        let (first, last) = try await withOwnMasks()
        let before = try own()
        XCTAssertEqual(before.count, 4)
        XCTAssertTrue(before[2].contains("Lens Blur Subject"))
        XCTAssertEqual(session.masks.order.count, 5)
        XCTAssertEqual(listed.map(\.name).prefix(2), ["Dodge", "Burn"])
        XCTAssertEqual(listed.count, 4, "Lens Blur's is not listed")
        let (dodge, subject) = (listed[0].id, try XCTUnwrap(session.masks.order.first { id in !listed.contains { $0.id == id } }))

        func unharmed(_ what: String, _ act: () -> Void) async throws {
            let was = session.document
            act()
            await tool.settled()
            XCTAssertNotEqual(session.document, was, "\(what) did something")
            XCTAssertEqual(try own(), before, what)
        }
        try await unharmed("move down past Lens Blur's") { tool.move(first, onto: last, in: session) }
        XCTAssertEqual(session.masks.order.suffix(3), [subject, last, first])
        try await unharmed("move up past it") { tool.move(first, onto: last, in: session) }
        XCTAssertEqual(session.masks.order.suffix(3), [subject, first, last])
        try await unharmed("move onto Dodge") { tool.move(first, onto: dodge, in: session) }
        XCTAssertEqual(session.masks.order.first, first)
        try await unharmed("duplicate") { tool.duplicate(first, in: session) }
        try await unharmed("rename") { tool.rename(first, to: "Sky", in: session) }
        try await unharmed("invert") { tool.invert(first, in: session) }
        try await unharmed("hide") { tool.setVisible(first, false, in: session) }
        tool.select(first, in: session)
        for control in MaskSliders.groups.flatMap(\.controls) {
            try await unharmed(control.label) { tool.set(control, to: control.max, dragging: false, in: session) }
        }
        try await unharmed("reset") { tool.reset(exposure, in: session) }
        try await unharmed("add") { tool.add(.linear, in: session) }
        try await unharmed("delete") { tool.delete(first, in: session) }

        // What the panel can't do to Dodge does nothing at all.
        tool.select(dodge, in: session)
        let (document, was) = (session.document, steps)
        tool.set(exposure, to: 2, dragging: false, in: session)
        tool.set(exposure, to: 2, dragging: true, in: session)
        tool.endDrag(in: session)
        tool.invert(dodge, in: session)
        tool.duplicate(dodge, in: session)
        tool.move(dodge, onto: last, in: session)
        XCTAssertFalse(tool.rename(dodge, to: "Sky", in: session))
        await tool.settled()
        XCTAssertEqual(session.document, document)
        XCTAssertEqual(steps, was)
        XCTAssertFalse(session.commandGestureIsOpen)
        // Hidden and deleted it can be, and Burn stays.
        await step("Hide mask") { tool.setVisible(dodge, false, in: session) }
        await step("Delete mask") { tool.delete(dodge, in: session) }
        XCTAssertEqual(try own(), Array(before.dropFirst()))
    }

    func testAReservedNameIsRefusedAndNothingIsSent() async throws {
        let id = await add(.linear)
        let (document, was) = (session.document, steps)
        for name in ["Dodge", " burn 2", "LENS BLUR SUBJECT", ""] {
            XCTAssertFalse(tool.rename(id, to: name, in: session), name)
        }
        XCTAssertTrue(tool.rename(id, to: "Mask 1", in: session), "its own name again: nothing to do")
        await tool.settled()
        XCTAssertEqual(session.document, document)
        XCTAssertEqual(steps, was)
        // So a Dodge stroke makes its own mask.
        let painted = try await session.paintDodgeBurn(.dodge, points: [CGPoint(x: 0.5, y: 0.5)], size: 0.05, feather: 50, flow: 100, strength: 1)
        XCTAssertTrue(painted)
        XCTAssertEqual(listed.map(\.kind), [.linear, .brush])
    }

    // MARK: Sliders

    func testASlidersDragIsOneStepDraftedWhileItMovesAndFullAfter() async throws {
        let id = await add(.radial)
        let (before, was) = (session.document, steps)
        for value in stride(from: 0.1, through: 1.5, by: 0.1) {
            tool.set(exposure, to: value, dragging: true, in: session)
            XCTAssertEqual(tool.value(exposure, in: session), (value * 100).rounded() / 100, "the number follows the pointer")
            try await Task.sleep(for: .milliseconds(5))
        }
        await tool.settled()
        XCTAssertTrue(session.interacting, "drafts while it moves")
        XCTAssertTrue(EditRenderQueue.Job.of(session, drafts: true).draft)
        XCTAssertTrue(session.commandGestureIsOpen)
        tool.endDrag(in: session)
        await tool.settled()
        XCTAssertFalse(session.interacting, "one full picture at the end")
        XCTAssertFalse(EditRenderQueue.Job.of(session, drafts: true).draft)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertEqual(steps, was + 1)
        XCTAssertEqual(session.masks[id]?.adjust["exposure"], 1.5, "the newest value")
        XCTAssertEqual(session.historySteps.last?.label, "Mask exposure")
        XCTAssertEqual(tool.value(exposure, in: session), 1.5)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
    }

    func testADragLetGoBeforeItsAnswerStillLandsAndAResetAfterItWaits() async throws {
        let id = await add(.radial)
        let was = steps
        tool.set(exposure, to: 2, dragging: true, in: session)
        tool.endDrag(in: session)
        // The second click of a double-click: set, then reset.
        tool.set(exposure, to: 2.5, dragging: true, in: session)
        tool.endDrag(in: session)
        tool.reset(exposure, in: session)
        await tool.settled()
        XCTAssertEqual(session.masks[id]?.adjust["exposure"], 0)
        XCTAssertEqual(steps, was + 3, "set, set, reset")
        XCTAssertFalse(session.interacting)
        XCTAssertFalse(session.commandGestureIsOpen)
        // Typed past the end: held at the engine's limit; not a number: nothing.
        await step("Mask exposure") { tool.set(exposure, to: 9, dragging: false, in: session) }
        XCTAssertEqual(session.masks[id]?.adjust["exposure"], 4)
        tool.set(exposure, to: .nan, dragging: false, in: session)
        await tool.settled()
        XCTAssertEqual(session.masks[id]?.adjust["exposure"], 4)
    }

    /// A drag begun while an action is still on its way waits for it, and both land.
    func testADragBegunDuringAnActionWaitsForIt() async throws {
        let id = await add(.radial)
        let was = steps
        tool.invert(id, in: session)
        tool.set(exposure, to: 1, dragging: true, in: session)
        tool.set(exposure, to: 2, dragging: true, in: session)
        tool.endDrag(in: session)
        tool.setVisible(id, false, in: session)
        await tool.settled()
        let mask = try XCTUnwrap(session.masks[id])
        XCTAssertEqual([mask.invert, mask.visible], [true, false])
        XCTAssertEqual(mask.adjust["exposure"], 2)
        XCTAssertEqual(steps, was + 3)
        XCTAssertEqual(session.historySteps.suffix(3).map(\.label), ["Invert mask", "Mask exposure", "Hide mask"])
        XCTAssertFalse(session.interacting)
    }

    /// Whatever ends a drafting drag ends the drafts: a cancel, an undo, another change, the panel shut under it.
    func testDraftingIsNeverLeftOn() async throws {
        let id = await add(.radial)
        let (document, history) = (session.document, session.history)
        let adjust = #"{"id":\#(id),"values":{"exposure":1}}"#
        func drag() async throws -> EditSession.CommandGesture {
            let gesture = session.beginCommandGesture(drafts: true)
            XCTAssertFalse(session.interacting, "not before anything moved")
            let moved = try await session.perform("mask.adjust", params: adjust, in: gesture)
            XCTAssertTrue(moved)
            XCTAssertTrue(session.interacting)
            return gesture
        }
        let cancelled = try await drag()
        XCTAssertTrue(session.cancelCommandGesture(cancelled))
        XCTAssertFalse(session.interacting, "cancelled")
        XCTAssertEqual(session.document, document)
        XCTAssertEqual(session.history, history, "and no step is left")

        let ends: [(String, () async throws -> Void)] = [
            ("undo", { self.session.undo() }),
            ("another command", { _ = try await self.session.perform("mask.invert", params: #"{"id":\#(id)}"#) }),
            ("another gesture", { self.session.endCommandGesture(self.session.beginCommandGesture()) }),
            ("a flush", { _ = await self.session.flush() }),
        ]
        for (what, end) in ends {
            _ = try await drag()
            try await end()
            XCTAssertFalse(session.interacting, what)
            XCTAssertFalse(session.commandGestureIsOpen, what)
            while session.document != document, session.undo() {}
            XCTAssertEqual(session.document, document, what)
        }
        tool.select(id, in: session)
        tool.set(exposure, to: 1, dragging: true, in: session)
        tool.follow(nil)
        await tool.settled()
        XCTAssertFalse(session.interacting, "the panel shut mid-drag")
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    /// Every other command gesture is drawn at full quality throughout, as it was.
    func testOtherCommandGesturesStillDoNotDraft() async throws {
        let driver = HealGestureDriver(session: session)
        driver.begin()
        driver.push { gesture in _ = try await self.session.perform("develop.merge", params: #"{"settings":{"light":{"contrast":7}}}"#, in: gesture) }
        await driver.settled()
        XCTAssertTrue(session.commandGestureIsOpen)
        XCTAssertTrue(session.canUndo)
        XCTAssertFalse(session.interacting)
        driver.end()
        await driver.settled()
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    // MARK: Where it lands, and what is kept

    /// Under a crop, a straighten, a flip and a lens correction together, a new mask is in the middle of what is on screen.
    func testANewMaskIsInTheMiddleOfTheCroppedPicture() async throws {
        let params = #"{"settings":{"crop":{"geometry":{"rect":{"x0":0.55,"y0":0.1,"x1":0.95,"y1":0.5},"angle":4},"flip_h":true},"optics":{"distortion":20}}}"#
        let cropped = try await session.perform("develop.merge", params: params)
        XCTAssertTrue(cropped)
        for (shape, across) in [(MaskPlace.Shape.radial, 0.5), (.linear, 0.5)] {
            let id = await add(shape)
            let (normal, shown) = (try await picture(nil), try await picture(id))
            var (x, y, count) = (0.0, 0.0, 0.0)
            for row in stride(from: 0, to: normal.height, by: 2) {
                for column in stride(from: 0, to: normal.width, by: 2) {
                    let at = row * normal.stride + column * 4
                    // By how much the red took the green away, so the soft edge counts for less.
                    let weight = Double(abs(Int(normal.rgba[at + 1]) - Int(shown.rgba[at + 1]))) + Double(abs(Int(normal.rgba[at]) - Int(shown.rgba[at])))
                    if weight > 4 { (x, y, count) = (x + Double(column), y + Double(row), count + 1) }
                }
            }
            XCTAssertGreaterThan(count, 1000)
            XCTAssertEqual(x / count / Double(normal.width), across, accuracy: 0.04, "\(shape)")
            // A linear mask covers the top half of the picture and fades out below it.
            XCTAssertEqual(y / count / Double(normal.height), shape == .radial ? 0.5 : 0.3, accuracy: 0.05, "\(shape)")
        }
    }

    private func picture(_ mask: UInt32?, region: LoupeZoom.Region? = nil, draft: Bool = false, in queue: EditRenderQueue? = nil) async throws -> RenderedImage {
        var job = EditRenderQueue.Job.of(session, drafts: false, region: region, fitBox: FitRenderSize.Box(width: 900, height: 900))
        (job.shownMask, job.draft) = (mask, draft)
        let outcome = await (queue ?? .editorBlending(for: raw, engine: engine)).submit(job)
        guard case let .picture(image) = outcome else { throw RenderEngineError.other("\(outcome)") }
        return image
    }

    /// The loupe's own queue, fit and zoomed: the red is there while asked for and gone without a trace after.
    func testTheRedOverlayLeavesTheNormalPictureAsItWas() async throws {
        let id = await add(.radial)
        tool.set(exposure, to: 1, dragging: false, in: session)
        await tool.settled()
        let document = session.document
        let zoomed = LoupeZoom.Region(frameWidth: 2400, frameHeight: 1600, window: PixelRect(x: 900, y: 600, width: 600, height: 400))
        let queue = EditRenderQueue.editorBlending(for: raw, engine: engine)
        for region in [nil, zoomed] {
            for draft in [false, true] {
                let before = try await picture(nil, region: region, draft: draft, in: queue)
                let shown = try await picture(id, region: region, draft: draft, in: queue)
                XCTAssertNotEqual(shown.rgba, before.rgba)
                XCTAssertGreaterThan(shown.requestID, before.requestID)
                let after = try await picture(nil, region: region, draft: draft, in: queue)
                XCTAssertGreaterThan(after.requestID, shown.requestID)
                XCTAssertEqual(after.rgba, before.rgba, "zoomed \(region != nil), draft \(draft)")
            }
        }
        XCTAssertEqual(session.document, document, "nothing of it is in the edits")
        XCTAssertFalse(session.renderArguments.joined().contains("overlay"))
    }

    func testMasksAreSavedAndComeBack() async throws {
        let (first, last) = try await withOwnMasks()
        tool.select(first, in: session)
        tool.set(exposure, to: -1.25, dragging: true, in: session)
        tool.endDrag(in: session)
        tool.rename(last, to: "Face", in: session)
        tool.move(last, onto: first, in: session)
        await tool.settled()
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let again = try await open()
        XCTAssertEqual(again.masks, session.masks)
        XCTAssertEqual(try object(again)["masks"] as? NSArray, try object(session)["masks"] as? NSArray)
        XCTAssertEqual(again.masks[first]?.adjust["exposure"], -1.25)
        XCTAssertEqual(again.masks[last]?.name, "Face")
    }

    // MARK: Timings

    /// A slider's step from the pointer to the picture (the command, then the render), for a mask's Exposure at full quality
    /// (as every command gesture was drawn) and as drafts, against the photo's own Exposure, with the same four masks; then
    /// again with the lens profile on: the engine then works linear and radial masks out on the CPU for every picture.
    func testDragTimings() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LT_SPEED"] == "1", "set LT_SPEED=1 to time a mask's slider")
        // On the GPU, as in the app.
        EmbeddedRenderEngine.warmUp()
        try await Task.sleep(for: .seconds(3))
        for shape in [MaskPlace.Shape.radial, .linear, .radial] { _ = await add(shape) }
        let id = await add(.linear)
        let (own, clock) = (try XCTUnwrap(session.catalogue["light.exposure"]), ContinuousClock())
        let full = try await engine.fullSize(raw)
        let window = PixelRect(x: full.width / 4, y: full.height / 4, width: 2400, height: 1720)
        let zoomed = LoupeZoom.Region(frameWidth: full.width, frameHeight: full.height, window: window)
        for (place, region, lens) in [("fit, lens profile off", nil, false), ("1:1, lens profile off", zoomed, false),
                                      ("fit, lens profile on", nil, true), ("1:1, lens profile on", zoomed, true)] {
            _ = try await session.setLensProfile(lens)
            let queue = EditRenderQueue.editorBlending(for: raw, engine: engine)
            func render() async throws {
                let job = EditRenderQueue.Job.of(session, drafts: true, region: region, fitBox: FitRenderSize.Box(width: 2400, height: 1600))
                guard case .picture = await queue.submit(job) else { return XCTFail("no picture") }
            }
            func time(_ what: String, _ step: (Double) async throws -> Void) async throws {
                var times: [Double] = []
                for tick in 1...40 {
                    let took = try await clock.measure { try await step(Double(tick) / 40); try await render() }
                    times.append(Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15)
                }
                let sorted = times.dropFirst(5).sorted()
                print(String(format: "BENCH %@, %@: median %.1f ms, slowest %.1f ms", place, what, sorted[sorted.count / 2], sorted[sorted.count - 1]))
            }
            try await render()
            for round in 1...2 {
                try await time("the photo's Exposure, round \(round)") { value in session.edit(gesture: own.id) { _ = $0.set(own, to: value) } }
                session.endGesture()
                for drafts in [false, true] {
                    let gesture = session.beginCommandGesture(drafts: drafts)
                    try await time("a mask's Exposure, \(drafts ? "drafts" : "full quality"), round \(round)") { value in
                        _ = try await session.perform("mask.adjust", params: #"{"id":\#(id),"values":{"exposure":\#(value)}}"#, in: gesture)
                    }
                    session.endCommandGesture(gesture)
                }
            }
        }
    }
}
