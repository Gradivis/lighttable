//
//  ArtemisMemoryToolTests.swift
//  LightTableTests
//
//  MEM1 (MCP-MEMORY): get_engine_memory from Artemis's side of the bridge, with a given stage reading, and the engine's
//  own reading (and the render signpost's note) on a copy of the public pixls.us CR2, skipped where the sample is
//  missing. The sample is only read; nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class ArtemisMemoryToolTests: XCTestCase {
    private let fm = FileManager.default

    override func tearDown() {
        Perf.recorder = nil
    }

    private func tools() -> ArtemisTools {
        let library = Library(persist: false, showDemo: false)
        return ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values()))
    }

    private func answer(_ tools: ArtemisTools) async throws -> JSON {
        let registry = try tools.makeRegistry()
        XCTAssertEqual(registry.tools["get_engine_memory"]?.mayNeedConfirmation, false)
        guard case let .ok(out) = try await registry.tools["get_engine_memory"]!.run([:]) else { throw XCTSkip("asked") }
        return out
    }

    func testTheAnswerCarriesTheStagesThePhotosAndTheFootprint() async throws {
        let tools = tools()
        tools.engineMemory = {
            EngineMemoryReading(stages: .init(count: 3, bytes: 1_500_000_000, gpuBytes: 200_000_000, sourceBytesEstimate: 900_000_000),
                                regionStages: .init(count: 1, bytes: 40_000_000, gpuBytes: 0), photosKnown: 57)
        }
        let out = try await answer(tools)
        XCTAssertEqual(out["engine_running"], .bool(true))
        XCTAssertEqual(out["photos_known"], 57)
        XCTAssertEqual(out["stages"], ["count": 3, "bytes": 1_500_000_000, "gpu_bytes": 200_000_000, "source_bytes_estimate": 900_000_000])
        XCTAssertEqual(out["region_stages"], ["count": 1, "bytes": 40_000_000, "gpu_bytes": 0])
        guard case let .number(footprint)? = out["process_footprint_bytes"] else { return XCTFail("no footprint") }
        XCTAssertGreaterThan(footprint, 1_000_000)
        guard case .number? = out["elapsed_ms"] else { return XCTFail("no elapsed_ms") }
    }

    func testWithoutAnEngineTheCachesAreNull() async throws {
        let tools = tools()
        tools.engineMemory = { nil }
        let out = try await answer(tools)
        XCTAssertEqual(out["engine_running"], .bool(false))
        XCTAssertEqual(out["photos_known"], 0)
        XCTAssertEqual(out["stages"], .null)
        XCTAssertEqual(out["region_stages"], .null)
    }

    func testArgumentsAreRefused() async throws {
        let registry = try tools().makeRegistry()
        do {
            _ = try await registry.tools["get_engine_memory"]!.run(["photo": "x"])
            XCTFail("an unknown argument was taken")
        } catch is ToolError {}
    }

    /// The real engine: one photo opened and rendered at fit gives one fit cache with pictures in it, and the render's
    /// signpost note (read by the perf recorder only) says the same.
    func testTheEnginesOwnReadingAfterAFitRender() async throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: RealSample.publicCR2)
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        let folder = fm.testTemporaryDirectory.appending(path: "LightTableMemoryTool/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))

        let read = await engine.memoryReading()
        let before = try XCTUnwrap(read)
        XCTAssertEqual(before.photosKnown, 0)
        XCTAssertEqual(before.stages.count, 0)

        let recorder = Perf.Recorder()
        Perf.recorder = recorder
        let photo = try await engine.open(raw)
        _ = try await engine.render(RenderRequest(photo: photo, width: 1024, height: 1024, requestID: 1), priority: .editor)
        Perf.recorder = nil

        let reread = await engine.memoryReading()
        let after = try XCTUnwrap(reread)
        XCTAssertEqual(after.photosKnown, 1)
        XCTAssertEqual(after.stages.count, 1)
        XCTAssertGreaterThan(after.stages.bytes + after.stages.gpuBytes, 0)
        // PERF-E: the raw's decoded source, by size (RGB f32, at least the 1024 px edge asked for).
        XCTAssertGreaterThanOrEqual(after.stages.sourceBytesEstimate ?? 0, 1024 * 12)
        XCTAssertNil(after.regionStages.sourceBytesEstimate)
        let note = try XCTUnwrap(recorder.intervals.last { $0.name == "render.engine" }?.note)
        XCTAssertTrue(note.hasPrefix("full stages 1 "), note)
    }
}
