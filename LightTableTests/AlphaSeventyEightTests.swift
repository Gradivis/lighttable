//
//  AlphaSeventyEightTests.swift
//  LightTableTests
//
//  S3a step 2: the engine renders with edits held in memory (setEdits, setSettings) at editor priority and writes no
//  sidecar; EditRenderQueue keeps one render in flight, drops older waiting requests and late pictures, and caps the wait.
//  A fake runner only; each test in its own unique temporary folder, nothing deleted.
//

import Foundation
import LightTableKit
import XCTest

/// A runner that records what the CLI would have been given, including the `--settings` file's text at call time.
final class RecordingCLI: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var _settingsTexts: [String] = []
    private var released = false
    var holdFirst = false

    var calls: [[String]] { lock.withLock { _calls } }
    var settingsTexts: [String] { lock.withLock { _settingsTexts } }
    func release() { lock.withLock { released = true } }

    var runner: LightCraft.Runner { { [self] _, arguments in await run(arguments) } }

    private func run(_ arguments: [String]) async -> ConnectionTest.Output {
        let first = lock.withLock { () -> Bool in
            _calls.append(arguments)
            if let at = arguments.firstIndex(of: "--settings"), arguments.indices.contains(at + 1),
               let text = try? String(contentsOfFile: arguments[at + 1], encoding: .utf8) { _settingsTexts.append(text) }
            return _calls.count == 1
        }
        if first && holdFirst {
            while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
        try? await Task.sleep(for: .milliseconds(10))
        guard let at = arguments.firstIndex(of: "-o"), arguments.indices.contains(at + 1) else { return .init(status: 64, stderr: "no -o") }
        FakeCLI.jpeg(width: 600, height: 400, to: URL(fileURLWithPath: arguments[at + 1]))
        return .init(status: 0)
    }
}

final class AlphaSeventyEightEngineTests: XCTestCase {
    private var folder: URL!
    private var temporary: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableAlpha78Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        temporary = folder.appending(path: "tmp", directoryHint: .isDirectory)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    private func original() throws -> URL {
        let url = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: url)
        return url
    }

    private func engine(_ cli: RecordingCLI) -> CLIRenderEngine {
        CLIRenderEngine(cli: "/fake/bin/lightcraft-cli", runner: cli.runner, temporary: temporary)
    }

    private func listing() -> [String] { ((try? fm.contentsOfDirectory(atPath: temporary.path)) ?? []).sorted() }

    func testEditsGoToTheCLIAsSetArgumentsAfterTheSizeAndAClearedEditGoesNoMore() async throws {
        let cli = RecordingCLI()
        let engine = engine(cli)
        let photo = try await engine.open(try original())
        try await engine.setEdits(["--set", "light.exposure=0.50", "--set", "color.vibrance=20"], of: photo)
        _ = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 1))
        let call = try XCTUnwrap(cli.calls.first)
        XCTAssertEqual(Array(call.suffix(6)), ["--size", "300", "--set", "light.exposure=0.50", "--set", "color.vibrance=20"].suffix(6))
        try await engine.setEdits([], of: photo)
        _ = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 2))
        XCTAssertFalse(try XCTUnwrap(cli.calls.last).contains("--set"))
        XCTAssertEqual(listing(), [], "nothing left behind")
    }

    func testPartialSettingsAreGivenAsAHiddenSettingsFileThatIsGoneAfterwards() async throws {
        let cli = RecordingCLI()
        let engine = engine(cli)
        let photo = try await engine.open(try original())
        let json = #"{"light":{"exposure":0.7}}"#
        try await engine.setSettings(json, of: photo)
        _ = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 1))
        XCTAssertEqual(cli.settingsTexts, [json], "the CLI could read the file while it ran")
        let call = try XCTUnwrap(cli.calls.first)
        let file = URL(fileURLWithPath: call[try XCTUnwrap(call.firstIndex(of: "--settings")) + 1])
        XCTAssertTrue(file.lastPathComponent.hasPrefix("."), "hidden")
        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL, temporary.standardizedFileURL)
        XCTAssertEqual(listing(), [])
        try await engine.setSettings("{}", of: photo)
        _ = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 2))
        XCTAssertFalse(try XCTUnwrap(cli.calls.last).contains("--settings"))
    }

    func testEditsForAnUnknownOrClosedPhotoAreRefused() async throws {
        let engine = engine(RecordingCLI())
        do {
            try await engine.setEdits(["--set", "a=1"], of: PhotoID("nobody"))
            XCTFail("unknown")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .unknownPhoto(PhotoID("nobody")))
        }
        let photo = try await engine.open(try original())
        await engine.closePhoto(photo)
        do {
            _ = try await engine.render(RenderRequest(photo: photo, width: 10, height: 10, requestID: 1))
            XCTFail("closed")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .unknownPhoto(photo))
        }
    }

    func testTheEditorsRenderTakesTheNextTurnAheadOfBackgroundOnes() async throws {
        let cli = RecordingCLI()
        cli.holdFirst = true
        let engine = engine(cli)
        let raw = try original()
        let photo = try await engine.open(raw)
        try await engine.setEdits(["--set", "light.exposure=1.00"], of: photo)
        // The first call holds the slot; two background renders wait, then the editor's.
        let first = Task { _ = try await engine.render(RenderRequest(photo: photo, width: 50, height: 50, requestID: 1), priority: .background) }
        try await Task.sleep(for: .milliseconds(80))
        // One after the other, so their queue order is the order asked (two Tasks started together may queue either way).
        var backgrounds: [Task<Void, Error>] = []
        for id in 2...3 {
            backgrounds.append(Task { _ = try await engine.render(RenderRequest(photo: photo, width: 40 + id, height: 40 + id, requestID: UInt64(id)), priority: .background) })
            try await Task.sleep(for: .milliseconds(80))
        }
        let editor = Task { _ = try await engine.render(RenderRequest(photo: photo, width: 99, height: 99, requestID: 9), priority: .editor) }
        try await Task.sleep(for: .milliseconds(80))
        cli.release()
        _ = try await first.value
        _ = try await editor.value
        for task in backgrounds { _ = try await task.value }
        let sizes = cli.calls.compactMap { call in call.firstIndex(of: "--size").map { call[$0 + 1] } }
        XCTAssertEqual(sizes, ["50", "99", "42", "43"], "first in, then the editor's, then the background ones in order")
    }

    func testFullSizeOfAnOpenPhotoCarriesItsEditsAtEditorPriorityAndHasNoSize() async throws {
        let cli = RecordingCLI()
        let engine = engine(cli)
        let photo = try await engine.open(try original())
        try await engine.setEdits(["--set", "light.exposure=0.50"], of: photo)
        _ = try await engine.fullSize(of: photo)
        let call = try XCTUnwrap(cli.calls.first)
        XCTAssertFalse(call.contains("--size"))
        XCTAssertEqual(Array(call.suffix(2)), ["--set", "light.exposure=0.50"])
        XCTAssertEqual(listing(), [])
    }
}

final class EditRenderQueueTests: XCTestCase {
    private func picture(_ id: UInt64) -> RenderedImage {
        RenderedImage(width: 1, height: 1, stride: 4, rgba: Data([1, 2, 3, 255]), requestID: id)
    }

    /// Records each render's arguments and ids; can hold the first one until released.
    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var _renders: [(arguments: [String], id: UInt64)] = []
        private var released = false
        var holdFirst = false
        var fail = false
        var delay: Duration = .milliseconds(5)
        var renders: [(arguments: [String], id: UInt64)] { lock.withLock { _renders } }
        func release() { lock.withLock { released = true } }

        func render(_ arguments: [String], _ id: UInt64) async throws -> RenderedImage {
            let first = lock.withLock { () -> Bool in
                _renders.append((arguments, id))
                return _renders.count == 1
            }
            if first && holdFirst {
                while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(5)) }
            }
            try? await Task.sleep(for: delay)
            if fail { throw RenderEngineError.other("lightcraft-cli: could not decode raw") }
            return RenderedImage(width: 1, height: 1, stride: 4, rgba: Data([1, 2, 3, 255]), requestID: id)
        }
    }

    func testOneRequestGetsItsPicture() async {
        let script = Script()
        let queue = EditRenderQueue { try await script.render($0.arguments, $1) }
        let outcome = await queue.submit(["--set", "light.exposure=0.50"])
        XCTAssertEqual(outcome, .picture(picture(1)))
        XCTAssertEqual(script.renders.map(\.arguments), [["--set", "light.exposure=0.50"]])
    }

    /// Until the queue has taken request `id`, however late its task was run.
    private func taken(_ id: UInt64, by queue: EditRenderQueue) async throws {
        for _ in 0..<6000 where await queue.newestRequest < id { try await Task.sleep(for: .milliseconds(5)) }
        let newest = await queue.newestRequest
        XCTAssertEqual(newest, id)
    }

    func testANewestRequestWaitsBehindTheOneInFlightAndOlderWaitingOnesAreDropped() async throws {
        let script = Script()
        script.holdFirst = true
        let queue = EditRenderQueue { try await script.render($0.arguments, $1) }
        let first = Task { await queue.submit(["a"]) }
        try await taken(1, by: queue)
        let second = Task { await queue.submit(["b"]) }
        try await taken(2, by: queue)
        let third = Task { await queue.submit(["c"]) }
        try await taken(3, by: queue)
        script.release()
        let (one, two, three) = await (first.value, second.value, third.value)
        XCTAssertEqual(one, .superseded, "the in-flight picture is late: a newer edit exists")
        XCTAssertEqual(two, .superseded, "dropped while waiting, never rendered")
        XCTAssertEqual(three, .picture(picture(3)))
        XCTAssertEqual(script.renders.map(\.arguments), [["a"], ["c"]], "two renders for three requests")
    }

    /// SPEED-DRAG: a control slower than the drag still shows its drafts, one after another; a draft is dropped as before
    /// once the drag has ended (the full picture is asked for) or the frame is another.
    func testADraftShowsWhileTheSameDragGoesOnAndIsDroppedOnceItEnds() async throws {
        let window = LoupeZoom.Region(frameWidth: 4000, frameHeight: 3000, window: PixelRect(x: 10, y: 10, width: 500, height: 400))
        let draft = EditRenderQueue.Job(arguments: ["a"], draft: true)
        let cases: [(EditRenderQueue.Job, shows: Bool)] = [
            (.init(arguments: ["b"], draft: true), true), (.init(arguments: ["b"]), false),
            (.init(arguments: ["b"], draft: true, region: window), false), (.init(arguments: ["b"], draft: true, cropTool: true), false),
            (.init(arguments: ["b"], draft: true, fitEdge: 4096), false),
        ]
        for (next, shows) in cases {
            let script = Script()
            script.holdFirst = true
            let queue = EditRenderQueue { try await script.render($0.arguments, $1) }
            let first = Task { await queue.submit(draft) }
            try await taken(1, by: queue)
            let second = Task { await queue.submit(next) }
            try await taken(2, by: queue)
            script.release()
            let (one, two) = await (first.value, second.value)
            XCTAssertEqual(one, shows ? .picture(picture(1)) : .superseded, "\(next)")
            XCTAssertEqual(two, .picture(picture(2)), "\(next)")
        }
    }

    func testAFailureIsReportedWithTheCLIsWordsAndTheNextRequestStillWorks() async {
        let script = Script()
        script.fail = true
        let queue = EditRenderQueue { try await script.render($0.arguments, $1) }
        let outcome = await queue.submit(["a"])
        XCTAssertEqual(outcome, .failed("lightcraft-cli: could not decode raw"))
        script.fail = false
        let again = await queue.submit(["a"])
        XCTAssertEqual(again, .picture(picture(2)))
    }

    func testTheWaitIsCappedAndAfterwardsTheQueueWorksAgain() async {
        let script = Script()
        script.holdFirst = true
        // Held until released, so the answer can only be the cap's, never the render's end. Two seconds, not 100 ms: the fast
        // render has the same limit and must not pass it under a loaded suite.
        let queue = EditRenderQueue(limit: .seconds(2)) { try await script.render($0.arguments, $1) }
        let outcome = await queue.submit(["slow"])
        XCTAssertEqual(outcome, .timedOut)
        script.release()
        let next = await queue.submit(["fast"])
        XCTAssertEqual(next, .picture(picture(2)))
    }

    func testATimedOutRenderKeepsTheQueueBusyUntilItReallyEnds() async throws {
        let script = Script()
        script.holdFirst = true
        // Two seconds, not 100 ms: the held render times out whatever the limit, and the fast one must not under a loaded suite.
        let queue = EditRenderQueue(limit: .seconds(2)) { try await script.render($0.arguments, $1) }
        let outcome = await queue.submit(["slow"])
        XCTAssertEqual(outcome, .timedOut)
        let next = Task { await queue.submit(["fast"]) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(script.renders.map(\.arguments), [["slow"]], "no second render starts while the abandoned one runs")
        script.release()
        let result = await next.value
        XCTAssertEqual(result, .picture(picture(2)))
        XCTAssertEqual(script.renders.map(\.arguments), [["slow"], ["fast"]])
    }

    func testAZoomedTargetIsTheWindowOnlyWhenThePictureIsTheWindow() {
        let region = LoupeZoom.Region(frameWidth: 12000, frameHeight: 8000, window: PixelRect(x: 100, y: 200, width: 640, height: 480))
        let job = EditRenderQueue.Job(arguments: [], region: region)
        func image(_ w: Int, _ h: Int) -> RenderedImage { RenderedImage(width: w, height: h, stride: w * 4, rgba: Data(), requestID: 1) }
        XCTAssertEqual(job.target(for: image(640, 480)), RenderTarget(frame: CGSize(width: 12000, height: 8000), window: region.window, cropOff: false))
        XCTAssertEqual(job.target(for: image(8192, 5461)), RenderTarget(frame: CGSize(width: 8192, height: 5461), window: nil, cropOff: false),
                       "the engine drew the whole frame: it is the frame, not a window")
    }
}
