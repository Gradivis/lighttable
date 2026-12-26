//
//  SuperDenoiseRowTests.swift
//  LightTableTests
//
//  Slice RF2, Super Denoise in the Detail panel: the photo's setting and its JSON, the per-pixel mix, the derived
//  picture's arguments, the row's job state, and the row against a fake runner (no Python, no network, no real photos).
//

import Foundation
import LightTableKit
import XCTest

final class SuperDenoiseSettingsTests: XCTestCase {
    func testDefaultsAndClamping() {
        let plain = SuperDenoiseSettings()
        XCTAssertFalse(plain.on)
        XCTAssertEqual(plain.amount, 30)
        XCTAssertEqual(SuperDenoiseSettings(amount: 150).amount, 100)
        XCTAssertEqual(SuperDenoiseSettings(amount: -4).amount, 0)
        var moved = SuperDenoiseSettings(on: true)
        moved.amount = 101
        XCTAssertEqual(moved.amount, 100)
        XCTAssertEqual(moved.t, 1)
        XCTAssertFalse(SuperDenoiseSettings(on: true, amount: 0).blends)
        XCTAssertFalse(SuperDenoiseSettings(on: false, amount: 50).blends)
        XCTAssertTrue(SuperDenoiseSettings(on: true, amount: 1).blends)
    }

    func testJSONRoundTrips() {
        let settings = SuperDenoiseSettings(on: true, amount: 45)
        XCTAssertEqual(settings.json, "{\"amount\":45,\"on\":true}")
        XCTAssertEqual(SuperDenoiseSettings.read(settings.json), .init(settings: settings, writable: true))
    }

    func testReadingIsTolerant() {
        XCTAssertEqual(SuperDenoiseSettings.read(nil), .init(settings: SuperDenoiseSettings(), writable: true))
        XCTAssertEqual(SuperDenoiseSettings.read("{\"on\":true}").settings, SuperDenoiseSettings(on: true, amount: 30))
        XCTAssertEqual(SuperDenoiseSettings.read("{\"on\":\"yes\",\"amount\":\"lots\"}").settings, SuperDenoiseSettings())
        XCTAssertEqual(SuperDenoiseSettings.read("{\"on\":true,\"amount\":250}").settings.amount, 100)
        XCTAssertEqual(SuperDenoiseSettings.read("{\"on\":true,\"amount\":12.6}").settings.amount, 13)
        XCTAssertEqual(SuperDenoiseSettings.read("{\"on\":true,\"amount\":30,\"later\":1}").writable, true)
        // Text that is no JSON object is never written over.
        XCTAssertEqual(SuperDenoiseSettings.read("not json"), .init(settings: SuperDenoiseSettings(), writable: false))
        XCTAssertEqual(SuperDenoiseSettings.read("[1,2]").writable, false)
    }
}

final class PixelBlendTests: XCTestCase {
    private func picture(_ bytes: [UInt8], width: Int = 1, height: Int = 1, stride: Int? = nil, id: UInt64 = 7) -> RenderedImage {
        RenderedImage(width: width, height: height, stride: stride ?? width * 4, rgba: Data(bytes), requestID: id)
    }

    func testEndsAreExact() {
        let a = picture([10, 20, 30, 255], id: 1)
        let b = picture([200, 100, 0, 255], id: 2)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: b, t: 0), a)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: b, t: -1), a)
        let one = PixelBlend.lerp(a: a, b: b, t: 1)
        XCTAssertEqual(one.rgba, b.rgba)
        XCTAssertEqual(one.requestID, 1, "the result keeps A's request id")
        XCTAssertEqual(PixelBlend.lerp(a: a, b: b, t: 0.999_999).rgba, b.rgba)
    }

    func testMidpointAndAlpha() {
        let a = picture([0, 255, 100, 255])
        let b = picture([255, 0, 100, 0])
        XCTAssertEqual([UInt8](PixelBlend.lerp(a: a, b: b, t: 0.5).rgba), [128, 128, 100, 128])
        XCTAssertEqual([UInt8](PixelBlend.lerp(a: a, b: b, t: 0.25).rgba), [64, 191, 100, 191])
    }

    func testMismatchedPicturesGiveA() {
        let a = picture([1, 2, 3, 4, 5, 6, 7, 8], width: 2)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: picture([9, 9, 9, 9]), t: 0.5), a)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: picture([9, 9, 9, 9, 9, 9, 9, 9], height: 2), t: 0.5), a)
        XCTAssertEqual(PixelBlend.lerp(a: a, b: picture([9, 9, 9, 9], width: 2), t: 0.5), a, "too few bytes")
    }

    func testRowPaddingIsKeptFromA() {
        // One pixel a row, stride 8: the four padding bytes are A's.
        let a = picture([0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0, 2, 2, 2, 2], width: 1, height: 2, stride: 8)
        let b = picture([200, 200, 200, 200, 9, 9, 9, 9, 100, 100, 100, 100, 9, 9, 9, 9], width: 1, height: 2, stride: 8)
        XCTAssertEqual([UInt8](PixelBlend.lerp(a: a, b: b, t: 0.5).rgba), [100, 100, 100, 100, 1, 1, 1, 1, 50, 50, 50, 50, 2, 2, 2, 2])
    }

    func testDerivedArgumentsNameTheSameDocument() {
        let flag = EditSession.documentFlag
        XCTAssertEqual(PixelBlend.arguments(["--set", "a=1"], document: "{}"), [flag, "{}", "--set", "a=1"])
        XCTAssertEqual(PixelBlend.arguments([flag, "{old}", "--set", "a=1"], document: "{new}"), [flag, "{new}", "--set", "a=1"])
        XCTAssertEqual(PixelBlend.arguments(["--set", "a=1"], document: nil), ["--set", "a=1"])
    }

    func testDerivedFilesAreNeverPhotos() {
        let derived = URL(fileURLWithPath: "/tmp/IMG_0001.superdenoise.dng")
        XCTAssertTrue(LightCraft.isSuperDenoiseDerived(derived))
        XCTAssertTrue(LightCraft.isSuperDenoiseDerived(URL(fileURLWithPath: "/tmp/IMG_0001.SuperDenoise.DNG")))
        XCTAssertFalse(LightCraft.isSuperDenoiseDerived(URL(fileURLWithPath: "/tmp/IMG_0001.dng")))
        XCTAssertFalse(Originals.isImage(derived))
        XCTAssertTrue(Originals.isImage(URL(fileURLWithPath: "/tmp/IMG_0001.dng")))
        XCTAssertEqual(LightCraft.isSuperDenoiseDerived(SuperDenoisePaths.derived(for: URL(fileURLWithPath: "/tmp/A.CR3"))), true)
    }
}

final class SuperDenoiseRowStateTests: XCTestCase {
    func testTransitions() {
        var state = SuperDenoiseRowState.idle
        state.heard(SuperDenoiseProgress(phase: .denoising, fraction: 0.5))
        XCTAssertEqual(state, .idle, "nothing heard while idle")
        state.start(isSetUp: false)
        XCTAssertEqual(state, .needsSetup)
        XCTAssertEqual(state.text, SuperDenoiseRowState.setupText)
        state.heard(SuperDenoiseProgress(phase: .settingUp, fraction: 0.33))
        XCTAssertEqual(state, .settingUp(0.33))
        XCTAssertEqual(state.text, "Setting up Neural Denoise (one time)")
        state.heard(SuperDenoiseProgress(phase: .denoising, fraction: nil))
        XCTAssertEqual(state, .denoising(nil))
        XCTAssertNil(state.fraction, "indeterminate")
        XCTAssertEqual(state.text, "Generating preview…", "DN2")
        state.heard(SuperDenoiseProgress(phase: .finishing, fraction: 0.95))
        XCTAssertEqual(state.text, "Generating preview…", "DN2: one word for denoising and finishing")
        XCTAssertTrue(state.isRunning)
        state.finished()
        XCTAssertEqual(state, .ready)
        XCTAssertFalse(state.isRunning)
        XCTAssertNil(state.text)
    }

    func testFailuresAndCancel() {
        var state = SuperDenoiseRowState.idle
        state.start(isSetUp: true)
        XCTAssertEqual(state, .denoising(nil))
        state.failed(CancellationError())
        XCTAssertEqual(state, .idle)
        state.start(isSetUp: true)
        state.failed(SuperDenoiseError.pythonMissing)
        XCTAssertEqual(state, .failed("Neural Denoise needs Python 3.11 or 3.12 (brew install python@3.12)."))
        XCTAssertNil(state.fraction)
        state.reset()
        XCTAssertEqual(state, .idle)
    }
}

/// Answers as told; `hold` keeps a run going until it is cancelled.
private actor FakeRunner: SuperDenoiseRunning {
    var setUpDone: Bool
    var setUpError: Error?
    var runError: Error?
    var hold = false
    private(set) var setUps = 0
    private(set) var runs: [URL] = []
    private(set) var cancels = 0

    init(setUp: Bool) { setUpDone = setUp }

    func configure(setUpError: Error? = nil, runError: Error? = nil, hold: Bool = false) {
        self.setUpError = setUpError
        self.runError = runError
        self.hold = hold
    }

    var isSetUp: Bool { setUpDone }

    func setUp(progress: @escaping SuperDenoiseRunner.Progress) async throws {
        setUps += 1
        if let setUpError { throw setUpError }
        progress(SuperDenoiseProgress(phase: .settingUp, fraction: 1))
        setUpDone = true
    }

    func run(raw: URL, quality: SuperDenoiseQuality, size: (width: Int, height: Int)?,
             progress: @escaping SuperDenoiseRunner.Progress) async throws -> URL {
        runs.append(raw)
        if let runError { throw runError }
        if hold { try await Task.sleep(for: .seconds(60)) }
        progress(SuperDenoiseProgress(phase: .denoising, fraction: 0.5))
        return SuperDenoisePaths.derived(for: raw)
    }

    func cancel() { cancels += 1 }
}

/// What the row's freshness check answers, changeable from the test.
private final class Stamps: @unchecked Sendable {
    private let lock = NSLock()
    private var fresh: [URL: Date] = [:]
    func set(_ raw: URL, _ date: Date?) { lock.withLock { fresh[raw] = date } }
    func get(_ raw: URL) -> Date? { lock.withLock { fresh[raw] } }
}

@MainActor
final class SuperDenoiseRowTests: XCTestCase {
    private let raw = URL(fileURLWithPath: "/tmp/rf2/IMG_0001.CR2")
    private let other = URL(fileURLWithPath: "/tmp/rf2/IMG_0002.CR2")
    private let made = Date(timeIntervalSince1970: 1_000)

    func testAFreshDerivedFileIsReadyAtOnce() async {
        let runner = FakeRunner(setUp: true)
        let stamps = Stamps()
        stamps.set(raw, made)
        let row = SuperDenoiseRow(runner: runner, fresh: { stamps.get($0) }, size: { _ in nil })
        await row.show(raw, on: true)
        XCTAssertEqual(row.state, .ready)
        XCTAssertEqual(row.stamp, made)
        let runs = await runner.runs
        XCTAssertTrue(runs.isEmpty)
        XCTAssertEqual(row.blend(for: raw, settings: SuperDenoiseSettings(on: true, amount: 40)),
                       PictureBlend(source: SuperDenoisePaths.derived(for: raw), stamp: made, amount: 0.4))
        XCTAssertNil(row.blend(for: raw, settings: SuperDenoiseSettings(on: false, amount: 40)), "off: today's picture")
        XCTAssertNil(row.blend(for: raw, settings: SuperDenoiseSettings(on: true, amount: 0)), "0: today's picture")
        XCTAssertNil(row.blend(for: other, settings: SuperDenoiseSettings(on: true, amount: 40)), "another photo")
    }

    func testAMissingFileIsSetUpThenMade() async {
        let runner = FakeRunner(setUp: false)
        let stamps = Stamps()
        let row = SuperDenoiseRow(runner: runner, fresh: { stamps.get($0) }, size: { _ in (100, 100) })
        await row.show(raw, on: true)
        XCTAssertEqual(row.state, .needsSetup)
        stamps.set(raw, made)
        await row.settled()
        XCTAssertEqual(row.state, .ready)
        XCTAssertEqual(row.stamp, made)
        let (setUps, runs) = (await runner.setUps, await runner.runs)
        XCTAssertEqual(setUps, 1)
        XCTAssertEqual(runs, [raw])
    }

    func testOffDoesNothingAndAFailureIsShownUntilOffAndOnAgain() async {
        let runner = FakeRunner(setUp: false)
        await runner.configure(setUpError: SuperDenoiseError.pythonMissing)
        let stamps = Stamps()
        let row = SuperDenoiseRow(runner: runner, fresh: { stamps.get($0) }, size: { _ in nil })
        await row.show(raw, on: false)
        XCTAssertEqual(row.state, .idle)
        await row.show(raw, on: true)
        await row.settled()
        XCTAssertEqual(row.state, .failed(SuperDenoiseError.pythonMissing.errorDescription!))
        await row.show(raw, on: true)
        let tries = await runner.setUps
        XCTAssertEqual(tries, 1, "a failure is not retried by itself")
        await row.show(raw, on: false)
        XCTAssertEqual(row.state, .idle)
        await runner.configure()
        stamps.set(raw, nil)
        await row.show(raw, on: true)
        await row.settled()
        XCTAssertEqual(row.state, .ready)
    }

    func testCancelStopsTheRunAndGoesBackToIdle() async {
        let runner = FakeRunner(setUp: true)
        await runner.configure(hold: true)
        let row = SuperDenoiseRow(runner: runner, fresh: { _ in nil }, size: { _ in nil })
        await row.show(raw, on: true)
        XCTAssertEqual(row.state, .denoising(nil))
        row.cancel()
        XCTAssertEqual(row.state, .idle)
        await row.settled()
        XCTAssertEqual(row.state, .idle, "the cancelled run's error is not shown")
        XCTAssertNil(row.blend(for: raw, settings: SuperDenoiseSettings(on: true)))
    }

    func testAnotherPhotoStartsAfresh() async {
        let runner = FakeRunner(setUp: true)
        let stamps = Stamps()
        stamps.set(raw, made)
        let row = SuperDenoiseRow(runner: runner, fresh: { stamps.get($0) }, size: { _ in nil })
        await row.show(raw, on: true)
        XCTAssertEqual(row.state, .ready)
        await row.show(other, on: false)
        XCTAssertEqual(row.photo, other)
        XCTAssertEqual(row.state, .idle)
        XCTAssertNil(row.stamp)
        XCTAssertNil(row.blend(for: raw, settings: SuperDenoiseSettings(on: true)))
    }
}
