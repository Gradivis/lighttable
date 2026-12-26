//
//  EngineContractTests.swift
//  LightTableKitTests
//
//  What every RenderEngine must do, run against FakeEngine now and against the embedded engine in its own slice
//  (`Contract.run` takes any engine). Fake data only; no file is read or written.
//

import XCTest
@testable import LightTableKit

enum Contract {
    static let original = URL(fileURLWithPath: "/fake/RAW Workbench/2026-11-20/IMG_0001.CR3")

    static func render(_ engine: some RenderEngine, _ photo: PhotoID, _ w: Int = 300, _ h: Int = 300, flags: RenderFlags = [.applyCrop], id: UInt64 = 1) async throws -> RenderedImage {
        try await engine.render(RenderRequest(photo: photo, width: w, height: h, flags: flags, requestID: id))
    }

    /// The behaviour LightTable relies on, whatever is behind the protocol.
    static func run(_ engine: some RenderEngine) async throws {
        let a = try await engine.open(original)
        let b = try await engine.open(original.deletingLastPathComponent().appending(path: "IMG_0002.CR3"))
        XCTAssertNotEqual(a, b, "each opened photo has its own id")

        // Settings are JSON text and come back as set.
        let edited = #"{"version":1,"process":8,"light":{"exposure":0.7}}"#
        try await engine.setSettings(edited, of: a)
        let back = try await engine.settings(of: a)
        XCTAssertEqual(back, edited)
        let other = try await engine.settings(of: b)
        XCTAssertNotEqual(other, edited, "an edit to one photo does not touch another")

        // Render: fits the box, keeps the aspect ratio, echoes the request id, tightly packed RGBA.
        let wide = try await render(engine, a, 300, 300, id: 41)
        XCTAssertEqual(wide.requestID, 41)
        XCTAssertLessThanOrEqual(wide.width, 300)
        XCTAssertLessThanOrEqual(wide.height, 300)
        XCTAssertEqual(wide.stride, wide.width * 4)
        XCTAssertEqual(wide.rgba.count, wide.stride * wide.height)

        // Same inputs, same pixels; a changed setting or a draft is a different picture.
        let again = try await render(engine, a, 300, 300, id: 42)
        XCTAssertEqual(again.rgba, wide.rgba)
        try await engine.setSettings(#"{"version":1,"process":8,"light":{"exposure":-0.7}}"#, of: a)
        let changed = try await render(engine, a, 300, 300, id: 43)
        XCTAssertNotEqual(changed.rgba, wide.rgba, "the edit reaches the render")

        // Refusals.
        do {
            try await engine.setSettings("not json", of: a)
            XCTFail("settings that are not JSON are refused")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .badSettings("not json"))
        }
        let ghost = PhotoID("never-opened")
        do {
            _ = try await render(engine, ghost)
            XCTFail("an unknown photo is refused")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .unknownPhoto(ghost))
        }
    }
}

final class EngineContractTests: XCTestCase {
    func testFakeEngineMeetsTheContract() async throws {
        try await Contract.run(FakeEngine())
    }

    func testAnUnreachableOriginalIsRefusedAndNeverOpened() async throws {
        let engine = FakeEngine()
        await engine.setUnreachable([Contract.original.path])
        do {
            _ = try await engine.open(Contract.original)
            XCTFail("an original on a missing volume is refused")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(Contract.original.path))
        }
    }

    func testAnInjectedFailureHitsTheNextCallOnce() async throws {
        let engine = FakeEngine()
        let photo = try await engine.open(Contract.original)
        await engine.failNext(with: .cancelled)
        do {
            _ = try await Contract.render(engine, photo)
            XCTFail("the injected failure")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .cancelled)
        }
        let image = try await Contract.render(engine, photo)
        XCTAssertGreaterThan(image.width, 0)
    }

    func testRendersFitTheBoxAtTheSourceAspectRatio() async throws {
        let engine = FakeEngine(sourceWidth: 6000, sourceHeight: 4000)
        let photo = try await engine.open(Contract.original)
        let landscape = try await Contract.render(engine, photo, 300, 300)
        XCTAssertEqual(landscape.width, 300)
        XCTAssertEqual(landscape.height, 200)
        let tall = try await Contract.render(engine, photo, 100, 1000)
        XCTAssertEqual(tall.width, 100)
        XCTAssertEqual(tall.height, 67)
        let degenerate = try await Contract.render(engine, photo, 0, 0)
        XCTAssertEqual([degenerate.width, degenerate.height], [1, 1])
    }

    func testTheEngineIsAskedExactlyWhatTheCallerDid() async throws {
        let engine = FakeEngine()
        let photo = try await engine.open(Contract.original)
        _ = try await engine.settings(of: photo)
        let request = RenderRequest(photo: photo, width: 64, height: 64, flags: [.draft], requestID: 9)
        _ = try await engine.render(request)
        let calls = await engine.calls
        XCTAssertEqual(calls, [.open(Contract.original.path), .settings(photo), .render(request)])
    }

    func testADraftIsADifferentPictureFromTheFullRender() async throws {
        let engine = FakeEngine()
        let photo = try await engine.open(Contract.original)
        let full = try await Contract.render(engine, photo, flags: [.applyCrop])
        let draft = try await Contract.render(engine, photo, flags: [.applyCrop, .draft])
        XCTAssertNotEqual(full.rgba, draft.rgba)
    }
}
