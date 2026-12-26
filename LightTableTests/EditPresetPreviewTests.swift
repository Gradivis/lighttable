//
//  EditPresetPreviewTests.swift
//  LightTableTests
//
//  Slice 2b, the hover preview (EditPresetPreview, EditPresetPreviewCache, EditPresetPreviewRenderer): a fake clock for the rest
//  before an ask, tokens that drop a late result, one render at a time, the bounded cache, and the promise that a
//  hovered preset writes nothing. No engine, no real folder: fakes and temporary folders only.
//

import Foundation
import LightTableKit
import XCTest

/// A clock the test fires by hand. A sleep that is cancelled ends at once, as a real one does.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Void, Error>] = [:]
    private var next = 0
    private(set) var sleeps = 0

    func sleep(_ duration: Duration) async throws {
        let id = lock.withLock { next += 1; sleeps += 1; return next }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                waiting[id] = continuation
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let continuation = waiting.removeValue(forKey: id)
            lock.unlock()
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// The rest has passed for everything waiting, once at least `sleepers` sleeps have started (0 where the test
    /// expects none, as when the preview stands back).
    @MainActor
    func fire(sleepers: Int = 1) async {
        await eventually { lock.withLock { waiting.count >= sleepers } }
        lock.lock()
        let all = waiting
        waiting = [:]
        lock.unlock()
        for continuation in all.values { continuation.resume() }
    }
}

/// Stands in for the render: records each ask, can be held, and counts how many run at once.
@MainActor
final class FakeProducer {
    private(set) var asks: [String] = []
    private(set) var running = 0
    private(set) var mostAtOnce = 0
    private var held = false
    private var releases: [CheckedContinuation<Void, Never>] = []
    var fails = false

    func hold() { held = true }
    func release() {
        held = false
        let all = releases
        releases = []
        for continuation in all { continuation.resume() }
    }

    func produce(_ session: EditSession, _ preset: EditPreset, _ amount: Int) async -> RenderedImage? {
        asks.append("\(preset.id)@\(amount)")
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        if held { await withCheckedContinuation { releases.append($0) } }
        running -= 1
        return fails ? nil : EditPresetPreviewTests.image(width: preset.id.utf8.reduce(1) { $0 + Int($1) } % 50 + 1)
    }

    /// Lets the preview's tasks run until an ask has reached the render.
    func waitForAsk(_ count: Int) async {
        await eventually { asks.count >= count }
    }
}

/// Waits until `done`, for up to `seconds` of wall time. The preview's sleep starts, and wakes, on the shared pool,
/// which a throttled run (taskpolicy -b) may not schedule within any fixed count of main-actor yields: a count of
/// 200 let `fire` miss a sleep that started later, and `settle` then waited on it forever (TH2).
@MainActor
func eventually(within seconds: Int = 10, _ done: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !done(), ContinuousClock.now < deadline {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
final class EditPresetPreviewTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private let warm = EditPreset(id: "warm", name: "Warm", group: "Meadow", file: URL(fileURLWithPath: "/presets/m.lcpreset"))
    private let cool = EditPreset(id: "cool", name: "Cool", group: "Meadow", file: URL(fileURLWithPath: "/presets/m.lcpreset"))

    nonisolated static func image(width: Int, requestID: UInt64 = 0) -> RenderedImage {
        RenderedImage(width: width, height: 1, stride: width * 4, rgba: Data(count: width * 4), requestID: requestID)
    }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetPreviewTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Int] = []
        func record(_ amount: Int) { lock.withLock { list.append(amount) } }
        var all: [Int] { lock.withLock { list } }
    }

    private func session(name: String = "IMG_0001", calls: Calls = Calls()) async throws -> EditSession {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "\(name).xmp"))
        var environment = FakeEditBridge().environment
        environment.preset = { _, edits, _, _, amount in
            let overrides = edits.overrides
            calls.record(amount)
            var values = overrides
            values["light.exposure"] = 0.5 * Double(amount) / 100
            values["light.contrast"] = 20 * Double(amount) / 100
            return .init(controls: values)
        }
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func preview(_ clock: ManualClock, _ producer: FakeProducer) -> EditPresetPreview {
        let preview = EditPresetPreview(sleep: { try await clock.sleep($0) })
        preview.produce = { session, preset, amount in await producer.produce(session, preset, amount) }
        return preview
    }

    // MARK: The cache

    func testTheCacheKeepsAtMostItsCountAndDropsTheOldest() {
        var cache = EditPresetPreviewCache()
        XCTAssertEqual(EditPresetPreviewCache.maxEntries, 6)
        for amount in 1...8 { cache.store(Self.image(width: 4), for: .init(original: "a", preset: "r", amount: amount, revision: 0)) }
        XCTAssertEqual(cache.count, 6)
        XCTAssertNil(cache.lookup(.init(original: "a", preset: "r", amount: 1, revision: 0)))
        XCTAssertNil(cache.lookup(.init(original: "a", preset: "r", amount: 2, revision: 0)))
        XCTAssertNotNil(cache.lookup(.init(original: "a", preset: "r", amount: 8, revision: 0)))
    }

    func testTheCacheKeepsAtMostItsBytesAndRefusesOneImageOverTheBound() {
        var cache = EditPresetPreviewCache(maxEntries: 6, maxBytes: 100)
        for amount in 1...4 { cache.store(Self.image(width: 10), for: .init(original: "a", preset: "r", amount: amount, revision: 0)) }
        XCTAssertEqual(cache.bytes, 80, "two of 40 bytes at most, as 2 x 40 = 80 fits and a third would pass 100")
        XCTAssertEqual(cache.count, 2)
        cache.store(Self.image(width: 40), for: .init(original: "a", preset: "big", amount: 1, revision: 0))
        XCTAssertNil(cache.lookup(.init(original: "a", preset: "big", amount: 1, revision: 0)), "an image over the whole bound is not kept")
        XCTAssertEqual(cache.count, 2, "and it pushed nothing out")
    }

    func testAnEntryLookedUpIsTheLastToGo() {
        var cache = EditPresetPreviewCache(maxEntries: 2, maxBytes: 1000)
        let (one, two, three) = (EditPresetPreviewCache.Key(original: "a", preset: "1", amount: 100, revision: 0),
                                 EditPresetPreviewCache.Key(original: "a", preset: "2", amount: 100, revision: 0),
                                 EditPresetPreviewCache.Key(original: "a", preset: "3", amount: 100, revision: 0))
        cache.store(Self.image(width: 1), for: one)
        cache.store(Self.image(width: 1), for: two)
        XCTAssertNotNil(cache.lookup(one))
        cache.store(Self.image(width: 1), for: three)
        XCTAssertNotNil(cache.lookup(one))
        XCTAssertNil(cache.lookup(two))
    }

    func testTheKeyIsPhotoPresetAmountAndEditRevisionAndAChangeClearsTheRest() {
        var cache = EditPresetPreviewCache()
        let base = EditPresetPreviewCache.Key(original: "a", preset: "r", amount: 100, revision: 3)
        cache.store(Self.image(width: 1), for: base)
        for other in [EditPresetPreviewCache.Key(original: "b", preset: "r", amount: 100, revision: 3),
                      .init(original: "a", preset: "s", amount: 100, revision: 3),
                      .init(original: "a", preset: "r", amount: 90, revision: 3),
                      .init(original: "a", preset: "r", amount: 100, revision: 4),
                      .init(original: "a", preset: "r", amount: 100, revision: 3, presetStamp: 1),
                      .init(original: "a", preset: "r", amount: 100, revision: 3, box: FitRenderSize.Box(width: 2200, height: 1600))] {
            XCTAssertNil(cache.lookup(other), "\(other) is another picture")
        }
        cache.store(Self.image(width: 1), for: .init(original: "a", preset: "s", amount: 100, revision: 3))
        cache.retain(original: "a", revision: 4)
        XCTAssertEqual(cache.count, 0, "the photo's edits changed")
        cache.store(Self.image(width: 1), for: base)
        cache.retain(original: "b", revision: 3)
        XCTAssertEqual(cache.count, 0, "another photo")
    }

    // MARK: Rest, tokens and one at a time

    func testNothingIsAskedBeforeTheRestAndOnlyTheLastRowAfterIt() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        preview.hover(warm, amount: 100, session: session)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(producer.asks, [], "the pointer has only just arrived")
        preview.hover(cool, amount: 100, session: session)
        await clock.fire()
        await preview.settle()
        XCTAssertEqual(producer.asks, ["cool@100"], "the first row's wait was cancelled")
        XCTAssertEqual(preview.presetID, "cool")
        XCTAssertNotNil(preview.image)
        XCTAssertEqual(EditPresetPreview.rest, .milliseconds(120))
    }

    func testAResultThatLandsAfterThePointerLeftIsDroppedAndNeverShown() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        producer.hold()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await producer.waitForAsk(1)
        preview.leave()
        XCTAssertNil(preview.image, "reverted at once")
        producer.release()
        await preview.settle()
        XCTAssertNil(preview.image, "the late render is never shown")
        XCTAssertNil(preview.presetID)
        XCTAssertEqual(preview.cache.count, 0)
    }

    func testMovingToAnotherRowSupersedesAndOnlyOneRenderRunsAtATime() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        producer.hold()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await producer.waitForAsk(1)
        preview.hover(cool, amount: 100, session: session)
        await clock.fire()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(producer.asks, ["warm@100"], "the second row waits behind the render in flight")
        producer.release()
        await producer.waitForAsk(2)
        producer.release()
        await preview.settle()
        XCTAssertEqual(producer.asks, ["warm@100", "cool@100"])
        XCTAssertEqual(producer.mostAtOnce, 1)
        XCTAssertEqual(preview.presetID, "cool", "the older row's picture was dropped")
    }

    func testOnlyTheNewestWaitingRowIsAskedWhenSeveralPileUpBehindOne() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        let third = EditPreset(id: "third", name: "Third", group: "Meadow", file: warm.file)
        producer.hold()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await producer.waitForAsk(1)
        for preset in [cool, third] {
            preview.hover(preset, amount: 100, session: session)
            await clock.fire()
            for _ in 0..<10 { await Task.yield() }
        }
        producer.release()
        await producer.waitForAsk(2)
        producer.release()
        await preview.settle()
        XCTAssertEqual(producer.asks, ["warm@100", "third@100"])
    }

    func testARowAlreadyRenderedShowsAtOnceWithNoRestAndNoRender() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await preview.settle()
        preview.leave()
        XCTAssertNil(preview.image)
        preview.hover(warm, amount: 100, session: session)
        XCTAssertNotNil(preview.image, "flicking back is immediate")
        XCTAssertEqual(producer.asks.count, 1)
        preview.hover(warm, amount: 80, session: session)
        XCTAssertNil(preview.image, "another Amount is another picture")
    }

    func testAFailedRenderKeepsTheCurrentPictureAndSaysNothing() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        producer.fails = true
        let preview = preview(clock, producer)
        let session = try await session()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await preview.settle()
        XCTAssertNil(preview.image)
        XCTAssertEqual(preview.cache.count, 0)
    }

    // MARK: Nothing is written

    func testHoveringWritesNothingAndChangesNothingInTheSession() async throws {
        let calls = Calls()
        let session = try await session(calls: calls)
        let sidecar = folder.appending(path: "IMG_0001.xmp")
        let before = try Data(contentsOf: sidecar)
        let stamp = try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date
        let names = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        let (edits, revision, saving, undoable) = (session.edits.overrides, session.revision, session.saving, session.canUndo)
        let clock = ManualClock()
        let renderer = EditPresetPreviewRenderer(makeQueue: { _ in EditRenderQueue { _, id in Self.image(width: 8, requestID: id) } })
        let preview = EditPresetPreview(sleep: { try await clock.sleep($0) })
        preview.produce = { session, preset, amount in await renderer.render(session, preset, amount: amount) }
        for preset in [warm, cool, warm] {
            preview.hover(preset, amount: 70, session: session)
            await clock.fire(sleepers: preview.image == nil ? 1 : 0)
            await preview.settle()
        }
        preview.leave()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(calls.all.count, 2, "each preset read once; the third hover was the cache's")
        XCTAssertEqual(session.edits.overrides, edits)
        XCTAssertEqual(session.revision, revision)
        XCTAssertEqual(session.saving, saving)
        XCTAssertEqual(session.canUndo, undoable, "no undo entry")
        XCTAssertFalse(session.hasUnsavedEdits, "nothing for the autosave to write")
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
        XCTAssertEqual(try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date, stamp)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), names, "no new file")
    }

    func testTheRendererAsksTheSameQueueForThePresetAtTheAmountAsAFullPictureNotADraft() async throws {
        let session = try await session()
        final class Jobs: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [EditRenderQueue.Job] = []
            func record(_ job: EditRenderQueue.Job) { lock.withLock { list.append(job) } }
            var all: [EditRenderQueue.Job] { lock.withLock { list } }
        }
        let jobs = Jobs()
        let renderer = EditPresetPreviewRenderer(makeQueue: { _ in EditRenderQueue { job, id in jobs.record(job); return Self.image(width: 8, requestID: id) } })
        let picture = await renderer.render(session, warm, amount: 50)
        XCTAssertNotNil(picture)
        XCTAssertEqual(jobs.all.count, 1)
        XCTAssertFalse(jobs.all[0].draft)
        XCTAssertNil(jobs.all[0].region)
        XCTAssertTrue(jobs.all[0].arguments.joined(separator: " ").contains("0.25"), "exposure at half the preset's 0.5: \(jobs.all[0].arguments)")
        XCTAssertEqual(session.edits.overrides, [:])
        XCTAssertEqual(jobs.all[0].fitBox, FitRenderSize.Box(square: FitRenderSize.floor), "no box given: the old square")
        // Q1b2: given the loupe's box, the preview is made for exactly that box (drawn 1:1, as the loupe's own picture).
        _ = await renderer.render(session, warm, amount: 60, fitBox: FitRenderSize.Box(width: 2200, height: 1600))
        XCTAssertEqual(jobs.all.last?.fitBox, FitRenderSize.Box(width: 2200, height: 1600))
    }

    func testARenderThatFailsGivesNothingBack() async throws {
        let session = try await session()
        let renderer = EditPresetPreviewRenderer(makeQueue: { _ in EditRenderQueue { _, _ in throw RenderEngineError.other("no") } })
        let picture = await renderer.render(session, warm, amount: 100)
        XCTAssertNil(picture)
    }

    // MARK: Not while the editor is busy

    func testNoPreviewWhileASliderIsDraggedAndAnOneInFlightIsDroppedWhenADragBegins() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        session.edit(gesture: "drag") { $0.set(exposure, to: 0.4) }
        XCTAssertTrue(session.interacting)
        preview.hover(warm, amount: 100, session: session)
        await clock.fire(sleepers: 0)
        await preview.settle()
        XCTAssertEqual(producer.asks, [], "the editor's own render has priority")
        XCTAssertEqual(clock.sleeps, 0, "not even a rest is started")
        session.endGesture()
        producer.hold()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await producer.waitForAsk(1)
        session.edit(gesture: "again") { $0.set(exposure, to: 0.6) }
        producer.release()
        await preview.settle()
        XCTAssertNil(preview.image, "a drag began while it rendered: the answer is for older edits")
    }

    func testNoPreviewWhileAnApplyIsBeingAsked() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        preview.isBusy = { true }
        preview.hover(warm, amount: 100, session: session)
        await clock.fire(sleepers: 0)
        await preview.settle()
        XCTAssertEqual(producer.asks, [])
        XCTAssertEqual(clock.sleeps, 0)
    }

    func testAnEditClearsThePreviewAndTheCacheAndAPictureIsOnlyForItsOwnEdits() async throws {
        let (clock, producer) = (ManualClock(), FakeProducer())
        let preview = preview(clock, producer)
        let session = try await session()
        preview.hover(warm, amount: 100, session: session)
        await clock.fire()
        await preview.settle()
        XCTAssertNotNil(preview.drawn(for: session.original, revision: session.revision))
        XCTAssertNil(preview.drawn(for: session.original, revision: session.revision + 1), "for other edits")
        XCTAssertNil(preview.drawn(for: folder.appending(path: "other.CR3"), revision: session.revision), "for another photo")
        preview.editsChanged()
        XCTAssertNil(preview.image)
        XCTAssertEqual(preview.cache.count, 0)
    }

    // MARK: The panel's side

    func testClickingARowClearsThePreviewAndLeavingThePhotoResetsItAndItsCache() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        let preview = panel.preview
        preview.produce = { _, _, _ in nil }
        preview.cache.store(Self.image(width: 2), for: .init(original: session.original.path, preset: "warm", amount: 100, revision: session.revision))
        preview.hover(warm, amount: 100, session: session)
        XCTAssertNotNil(preview.image, "a row already rendered shows at once")
        panel.click(warm, session: session)
        XCTAssertNil(preview.image, "a click leaves no preview state")
        await panel.settle()
        XCTAssertEqual(session.edits.overrides["light.contrast"], 20)
        XCTAssertEqual(preview.cache.count, 0, "the click changed the edits, so the old pictures went")
        panel.leave(session, closing: false)
        XCTAssertNil(preview.image)
    }

    func testThePanelCountsAsBusyWhileAnAskIsOut() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        XCTAssertFalse(panel.isAsking)
        panel.click(warm, session: session)
        XCTAssertTrue(panel.isAsking)
        XCTAssertTrue(panel.preview.isBusy())
        await panel.settle()
        XCTAssertFalse(panel.isAsking)
    }

    /// PERF-C: a refused hover names every reason and always the `interacting` flag; an allowed one gives none.
    func testRefusalNamesEveryReasonAndTheInteractingFlag() {
        XCTAssertNil(EditPresetPreview.refusal(hasProducer: true, interacting: false, stepHeld: false, busy: false))
        XCTAssertEqual(EditPresetPreview.refusal(hasProducer: true, interacting: true, stepHeld: false, busy: false), "interacting=true")
        XCTAssertEqual(EditPresetPreview.refusal(hasProducer: false, interacting: false, stepHeld: true, busy: true, revisionMoved: true),
                       "no engine, step held, presets busy, edits changed, interacting=false")
    }
}
