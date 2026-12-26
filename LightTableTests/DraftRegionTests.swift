//
//  DraftRegionTests.swift
//  LightTableTests
//
//  S3b-2 slice A: drafts while a control moves, one full render when it stops, and
//  region renders of a view zoomed past fit, on the linked-in engine with a scratch copy of the approved 5D Mark III CR2
//  (as EmbeddedRenderEngineTests; skipped where the sample is missing, nothing is deleted). The geometry tests need no
//  engine. MEASURE lines go to the decisions doc.
//

import LightTableKit
import XCTest

@MainActor
final class DraftRegionTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    private func copySample() throws -> URL {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: RealSample.publicCR2)
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableDraftRegion/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        return raw
    }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
    }

    private func millis(_ start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    // MARK: Drafts

    func testAGestureAsksForDraftsAndItsEndForOneFullRender() async throws {
        let raw = try copySample()
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let control = try XCTUnwrap(catalogue["light.exposure"])
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: .embedded(engine, catalogue: catalogue, idle: .seconds(600))) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertFalse(session.interacting)

        session.edit(gesture: control.id) { $0.set(control, to: 0.4) }
        XCTAssertTrue(session.interacting)
        XCTAssertTrue(EditRenderQueue.Job.of(session, drafts: true).draft, "a drag asks for drafts")
        XCTAssertFalse(EditRenderQueue.Job.of(session, drafts: false).draft, "never from an engine that does not draft (the CLI)")
        session.edit(gesture: control.id) { $0.set(control, to: 0.6) }
        session.endGesture()
        XCTAssertFalse(session.interacting)
        XCTAssertFalse(EditRenderQueue.Job.of(session, drafts: true).draft, "the end of the drag asks for a full render")
        // The undo grouping is the same as before: the whole drag is one step.
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo)
        XCTAssertNil(session.edits.overrides[control.id])
        // A typed number (no gesture) is a full render at once.
        session.edit { $0.set(control, to: 0.2) }
        XCTAssertFalse(session.interacting)

        // Through the loupe's own queue: a draft still under way when the drag ends is dropped; the full one lands.
        let queue = EditRenderQueue.editor(for: raw, engine: engine)
        session.edit(gesture: control.id) { $0.set(control, to: 0.8) }
        let draftJob = EditRenderQueue.Job.of(session, drafts: true)
        XCTAssertTrue(draftJob.draft)
        let draft = Task { await queue.submit(draftJob) }
        try await Task.sleep(for: .milliseconds(5))
        session.endGesture()
        let full = await queue.submit(.of(session, drafts: true))
        let draftOutcome = await draft.value
        XCTAssertEqual(draftOutcome, .superseded, "the stale draft is never drawn")
        guard case let .picture(picture) = full else { return XCTFail("the full render landed: \(full)") }
        XCTAssertEqual(max(picture.width, picture.height), EditPanel.renderLongEdge)
        let newest = await queue.newestRequest
        XCTAssertEqual(picture.requestID, newest)
    }

    // MARK: Regions

    func testARegionIsTheRightWindowOfTheFrameAtItsSize() async throws {
        let raw = try copySample()
        let engine = try engine()
        let photo = try await engine.open(raw)
        try await engine.setEdits(["--set", "light.exposure=0.4"], of: photo)
        // Fit-to-window is unchanged: the whole picture fitted to the box.
        let whole = try await engine.render(RenderRequest(photo: photo, width: 1024, height: 1024, requestID: 1), priority: .editor)
        XCTAssertEqual(max(whole.width, whole.height), 1024)

        let window = PixelRect(x: 300, y: 200, width: 240, height: 160)
        let tile = try await engine.render(RenderRequest(photo: photo, width: whole.width, height: whole.height, requestID: 2, region: window),
                                           priority: .editor)
        XCTAssertEqual(tile.requestID, 2)
        XCTAssertEqual(LoupeZoom.placement(width: tile.width, height: tile.height,
                                           for: .init(frameWidth: whole.width, frameHeight: whole.height, window: window)), window)
        // The window's pixels are the whole frame's at that place (the same render, cut).
        var worst = 0
        for y in 0..<window.height {
            for x in 0..<window.width {
                for k in 0..<3 {
                    let a = Int(tile.rgba[y * tile.stride + x * 4 + k])
                    let b = Int(whole.rgba[(window.y + y) * whole.stride + (window.x + x) * 4 + k])
                    worst = max(worst, abs(a - b))
                }
            }
        }
        XCTAssertLessThanOrEqual(worst, 2, "the window differs from the frame by up to \(worst) levels")

        // A window that is the whole frame is the whole-image render, placed over all of it.
        let all = PixelRect(x: 0, y: 0, width: whole.width, height: whole.height)
        let fallback = try await engine.render(RenderRequest(photo: photo, width: whole.width, height: whole.height, requestID: 3, region: all),
                                               priority: .editor)
        XCTAssertEqual(fallback.width, whole.width)
        XCTAssertEqual(fallback.height, whole.height)
        XCTAssertEqual(LoupeZoom.placement(width: fallback.width, height: fallback.height,
                                           for: .init(frameWidth: whole.width, frameHeight: whole.height, window: all)), all)
    }

    func testAnOlderRegionIsDroppedOnceANewerOneIsAsked() async throws {
        let raw = try copySample()
        let engine = try engine()
        let photo = try await engine.open(raw)
        let busy = try await engine.open(raw)
        let hold = Task { try await engine.render(RenderRequest(photo: busy, width: 4096, height: 4096, requestID: 1), priority: .editor) }
        try await Task.sleep(for: .milliseconds(30))
        let box = PixelRect(x: 0, y: 0, width: 200, height: 100)
        let older = Task {
            try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, requestID: 1, region: box), priority: .editor)
        }
        try await Task.sleep(for: .milliseconds(30))
        let moved = PixelRect(x: 100, y: 100, width: 200, height: 100)
        let newer = Task {
            try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, requestID: 2, region: moved), priority: .editor)
        }
        _ = try await hold.value
        do {
            _ = try await older.value
            XCTFail("the older window was drawn")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .cancelled)
        }
        let picture = try await newer.value
        XCTAssertEqual(picture.requestID, 2)
        XCTAssertEqual(picture.width, 200)
        XCTAssertEqual(picture.height, 100)
    }

    /// A2: three photos zoomed to 1:1 in turn, twice round, each window after an edit: the engine keeps only the zoomed
    /// photo's region pictures, so memory settles instead of growing with every photo zoomed. MEASURE: the peak and the
    /// footprint of the test process, against the engine's 1 GiB budget (run with `-only-testing` for a clean peak).
    func testMeasureZoomingPhotosInTurnHoldsMemory() async throws {
        let startMB = Self.footprintMB()
        let raw = try copySample()
        let copies = try (1...2).map { n -> URL in
            let copy = folder.appending(path: "IMG-\(n).CR2")
            try fm.copyItem(at: raw, to: copy)
            return copy
        }
        let pixels = try XCTUnwrap(FullSizePictures.pixelSize(of: raw))
        let (fw, fh) = (Int(pixels.width), Int(pixels.height))
        let engine = try engine()
        var photos: [PhotoID] = []
        for file in [raw] + copies { photos.append(try await engine.open(file)) }
        let window = PixelRect(x: (fw - 2800) / 2, y: (fh - 1800) / 2, width: 2800, height: 1800)
        var request: UInt64 = 100
        var footprints: [Int] = []
        for round in 0..<2 {
            for photo in photos {
                try await engine.setEdits(["--set", "light.exposure=\(0.3 + Double(round) * 0.2)"], of: photo)
                request += 1
                let tile = try await engine.render(RenderRequest(photo: photo, width: fw, height: fh, requestID: request, region: window),
                                                   priority: .editor)
                XCTAssertEqual(tile.width, window.width)
                footprints.append(Self.footprintMB())
            }
        }
        print("MEASURE zoom 3 photos in turn (1:1, \(window.width)x\(window.height) of \(fw)x\(fh)), footprint \(startMB) MB before, after each: "
              + footprints.map(String.init).joined(separator: ", ") + " MB; peak RSS \(Self.peakMB()) MB (budget 1024 MB)")
        // The copies are byte-identical (one approved raw), so they share the decoded source: this guards against growth
        // round on round; the engine's own test checks that only the zoomed photo's region stages are kept.
        XCTAssertLessThanOrEqual(footprints[5], footprints[2] + 150, "zooming the same photos again grows memory: \(footprints)")
    }

    override class func tearDown() {
        print("MEASURE DraftRegionTests done: peak RSS of the test process \(peakMB()) MB, footprint \(footprintMB()) MB (budget 1024 MB)")
        super.tearDown()
    }

    private static func peakMB() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) >> 20
    }

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) >> 20 : -1
    }

    /// Zoomed on a Retina screen (2 pixels a point) into a 1400 x 900 point view: the window at 100% (the frame at the
    /// photo's own pixels), first, then after each of seven exposure changes, full and draft; 200% is past the cap.
    func testMeasureRegionRendersAt100And200Percent() async throws {
        let raw = try copySample()
        let pixels = try XCTUnwrap(FullSizePictures.pixelSize(of: raw))
        let engine = try engine()
        let photo = try await engine.open(raw)
        _ = try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, requestID: 1), priority: .editor)
        let view = PixelRect(x: 0, y: 0, width: 2800, height: 1800)
        var request: UInt64 = 10
        // A2: 200% of this 22 Mpx photo is an 88 Mpx frame, past the engine's cap: refused, so no tile is drawn.
        let (w2, h2) = (Int(pixels.width) * 2, Int(pixels.height) * 2)
        do {
            _ = try await engine.render(RenderRequest(photo: photo, width: w2, height: h2, requestID: 5,
                                                      region: PixelRect(x: 0, y: 0, width: view.width, height: view.height)), priority: .editor)
            XCTFail("a frame past the cap was rendered")
        } catch {}
        for scale in [1] {
            let (fw, fh) = (Int(pixels.width) * scale, Int(pixels.height) * scale)
            let window = PixelRect(x: (fw - view.width) / 2, y: (fh - view.height) / 2, width: view.width, height: view.height)
            request += 1
            var start = ContinuousClock.now
            let first = try await engine.render(RenderRequest(photo: photo, width: fw, height: fh, requestID: request, region: window), priority: .editor)
            let cold = millis(start)
            XCTAssertEqual(first.width, window.width)
            XCTAssertEqual(first.height, window.height)
            var full: [Double] = [], drafts: [Double] = []
            for exposure in [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7] {
                try await engine.setEdits(["--set", "light.exposure=\(exposure + Double(scale))"], of: photo)
                request += 1
                start = .now
                _ = try await engine.render(RenderRequest(photo: photo, width: fw, height: fh, requestID: request, region: window), priority: .editor)
                full.append(millis(start))
                try await engine.setEdits(["--set", "light.exposure=\(exposure + Double(scale) + 0.05)"], of: photo)
                request += 1
                start = .now
                _ = try await engine.render(RenderRequest(photo: photo, width: fw, height: fh, flags: [.applyCrop, .draft], requestID: request,
                                                          region: window), priority: .editor)
                drafts.append(millis(start))
            }
            print(String(format: "MEASURE region %d%% %dx%d of %dx%d: first %.1f ms; after a change full median %.1f ms (min %.1f, max %.1f), draft median %.1f ms (min %.1f, max %.1f)",
                         scale * 100, window.width, window.height, fw, fh, cold, median(full), full.min()!, full.max()!,
                         median(drafts), drafts.min()!, drafts.max()!))
            XCTAssertLessThan(median(full), 1000, "a window after one change is interactive")
        }
    }

    // MARK: Geometry (no engine)

    func testTheRegionIsTheVisiblePartOfTheZoomedFrameInScreenPixels() throws {
        var zoom = LoupeZoom()
        let fit = CGSize(width: 600, height: 400)
        let view = CGSize(width: 800, height: 400)
        XCTAssertNil(zoom.region(fit: fit, factor: 4, view: view, backing: 2), "fit asks for no window")
        zoom.click(at: .zero, fit: fit, view: view, factor: 4)
        let region = try XCTUnwrap(zoom.region(fit: fit, factor: 4, view: view, backing: 2))
        // Drawn at 2400 x 1600 points, so a 4800 x 3200 pixel frame; the middle 800 x 400 points are on screen.
        XCTAssertEqual(region.frameWidth, 4800)
        XCTAssertEqual(region.frameHeight, 3200)
        XCTAssertEqual(region.window, PixelRect(x: 1600, y: 1200, width: 1600, height: 800))
        // Panned hard left (the view looks at the right edge): the window stops at the frame's edge.
        zoom.pan(by: CGSize(width: -10_000, height: 0), fit: fit, view: view, factor: 4)
        let edge = try XCTUnwrap(zoom.region(fit: fit, factor: 4, view: view, backing: 2))
        XCTAssertEqual(edge.window.x + edge.window.width, 4800)
        XCTAssertEqual(edge.window.width, 1600)
    }

    func testAZoomSmallerThanTheViewAsksForTheWholeFrame() throws {
        var zoom = LoupeZoom()
        let fit = CGSize(width: 300, height: 200)
        zoom.click(at: .zero, fit: fit, view: CGSize(width: 1000, height: 800), factor: 2)
        let region = try XCTUnwrap(zoom.region(fit: fit, factor: 2, view: CGSize(width: 1000, height: 800), backing: 1))
        XCTAssertEqual(region.window, PixelRect(x: 0, y: 0, width: 600, height: 400), "all of it shows: the whole frame")
    }

    /// A2: a kept window of older edits (a newer render failed or was refused) is hidden once no control moves; while one
    /// moves, the last one stays until the newer lands. Another original or another zoom never shows it.
    func testAWindowOfOlderEditsIsHiddenOnceNothingMoves() {
        let region = LoupeZoom.Region(frameWidth: 4000, frameHeight: 3000, window: PixelRect(x: 1000, y: 800, width: 500, height: 400))
        let otherZoom = LoupeZoom.Region(frameWidth: 8000, frameHeight: 6000, window: region.window)
        func shows(_ revision: Int?, now: Int?, interacting: Bool = false, over: LoupeZoom.Region? = nil, of key: String = "a") -> Bool {
            LoupeZoom.showsTile(key: "a", frame: region, revision: revision, over: over ?? region, of: key, revision: now, interacting: interacting)
        }
        XCTAssertTrue(shows(3, now: 3))
        XCTAssertFalse(shows(3, now: 4), "older edits, nothing moving: hidden")
        XCTAssertTrue(shows(3, now: 4, interacting: true), "a drag goes on drawing its last draft")
        XCTAssertFalse(shows(3, now: 3, of: "b"), "another original")
        XCTAssertFalse(shows(3, now: 3, over: otherZoom), "another zoom")
        XCTAssertFalse(LoupeZoom.showsTile(key: "a", frame: region, revision: 3, over: nil, of: "a", revision: 3, interacting: false), "fit")
    }

    /// SPEED-DRAG: an edit in the window on screen is asked for at once; only a window that moved waits to hold still.
    func testOnlyAWindowThatMovedWaitsToHoldStill() {
        let region = LoupeZoom.Region(frameWidth: 4000, frameHeight: 3000, window: PixelRect(x: 1000, y: 800, width: 500, height: 400))
        var panned = region
        panned.window.x += 1
        XCTAssertEqual(LoupeZoom.settle(region, after: region), .zero)
        XCTAssertEqual(LoupeZoom.settle(region, after: nil), .milliseconds(100), "just zoomed in, or another photo")
        XCTAssertEqual(LoupeZoom.settle(region, after: panned), .milliseconds(100))
    }

    func testAPictureLargerThanItsWindowIsTheWholeFrame() {
        let region = LoupeZoom.Region(frameWidth: 4000, frameHeight: 3000, window: PixelRect(x: 1000, y: 800, width: 500, height: 400))
        XCTAssertEqual(LoupeZoom.placement(width: 500, height: 400, for: region), region.window)
        XCTAssertEqual(LoupeZoom.placement(width: 499, height: 400, for: region), PixelRect(x: 1000, y: 800, width: 499, height: 400),
                       "clamped by a pixel at the frame's edge: still the window")
        XCTAssertEqual(LoupeZoom.placement(width: 4000, height: 3000, for: region), PixelRect(x: 0, y: 0, width: 4000, height: 3000))
    }
}
