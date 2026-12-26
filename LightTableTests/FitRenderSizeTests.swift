//
//  FitRenderSizeTests.swift
//  LightTableTests
//
//  The loupe's fit picture is sized from the view and the display scale. No files.
//

import LightTableKit
import XCTest

final class FitRenderSizeTests: XCTestCase {
    private func edge(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) -> Int {
        FitRenderSize.longEdge(view: CGSize(width: width, height: height), scale: scale)
    }

    func testASmallWindowKeepsTheOldFixedSize() {
        XCTAssertEqual(edge(900, 600, 2), 2048)
        XCTAssertEqual(edge(400, 300, 2), 2048)
    }

    func testALargeRetinaWindowGetsItsTruePixels() {
        XCTAssertEqual(edge(1440, 900, 2), 3072, "2880 px rounds up to 3072")
        XCTAssertEqual(edge(2000, 1200, 2), 4096)
        XCTAssertEqual(edge(2560, 1440, 2), 5120, "a full 5K window")
    }

    func testPastAFiveKWindowIsCapped() {
        XCTAssertEqual(edge(3000, 2000, 2), 5120)
        XCTAssertEqual(edge(6016, 3384, 2), 5120, "a 6K display")
    }

    func testAOneXDisplayNeverGoesPastItsPixels() {
        XCTAssertEqual(edge(1440, 900, 1), 2048, "1440 px is under the floor")
        XCTAssertEqual(edge(2400, 1200, 1), 2560)
    }

    func testTheMiddleSizesRoundUpToAStep() {
        XCTAssertEqual(edge(1100, 700, 2), 2304, "2200 px rounds up to 2304")
        XCTAssertEqual(edge(1152, 700, 2), 2304, "2304 px exactly stays")
        XCTAssertEqual(edge(1153, 700, 2), 2560)
    }

    func testAWindowDragAsksForFewSizes() {
        let sizes = Set(stride(from: 600.0, through: 2000.0, by: 1.0).map { edge($0, 700, 2) })
        XCTAssertEqual(sizes, Set(stride(from: 2048, through: 4096, by: 256)))
    }

    func testTheLongerEdgeDecides() {
        XCTAssertEqual(edge(500, 1300, 2), 2816, "a tall view")
        XCTAssertEqual(edge(1300, 500, 2), 2816)
    }

    func testBadInputGivesTheFloor() {
        XCTAssertEqual(edge(0, 0, 2), 2048)
        XCTAssertEqual(edge(-10, 5, 2), 2048)
        XCTAssertEqual(edge(.nan, 800, 2), 2048)
        XCTAssertEqual(edge(.infinity, .infinity, 2), 2048)
        XCTAssertEqual(edge(1400, 900, 0), 2048, "no scale counts as 1")
        XCTAssertEqual(edge(1400, 900, .nan), 2048)
        XCTAssertEqual(edge(1400, 900, -2), 2048)
    }

    func testTheFloorIsTheOldFixedSize() {
        XCTAssertEqual(FitRenderSize.floor, EditPanel.renderLongEdge)
        XCTAssertEqual(FitRenderSize.cap, 5120)
    }

    // MARK: The loupe's request

    private actor RecordingEngine: EditorEngine {
        nonisolated let info = LightTableKit.EngineInfo(version: "test", process: 0)
        nonisolated let key = "test"
        nonisolated let draftsAndRegions = true
        private(set) var sizes: [(Int, Int)] = []
        func open(_ original: URL) async throws -> PhotoID { PhotoID("p") }
        func settings(of photo: PhotoID) async throws -> String { "{}" }
        func setSettings(_ json: String, of photo: PhotoID) async throws {}
        func setEdits(_ arguments: [String], of photo: PhotoID) async throws {}
        func closePhoto(_ photo: PhotoID) async {}
        func render(_ request: RenderRequest) async throws -> RenderedImage { try await render(request, priority: .editor) }
        func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority) async throws -> RenderedImage {
            sizes.append((request.width, request.height))
            return RenderedImage(width: 1, height: 1, stride: 4, rgba: Data(count: 4), requestID: request.requestID)
        }
        func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {}
        func fullSize(_ original: URL) async throws -> CGImage { throw RenderEngineError.cancelled }
        func fullSize(of photo: PhotoID) async throws -> CGImage { throw RenderEngineError.cancelled }
    }

    func testTheFitRequestUsesTheJobsSize() async {
        let engine = RecordingEngine()
        let queue = EditRenderQueue.editor(for: URL(fileURLWithPath: "/nonexistent/IMG.CR2"), engine: engine)
        _ = await queue.submit(EditRenderQueue.Job(arguments: [], fitEdge: FitRenderSize.longEdge(view: CGSize(width: 1440, height: 900), scale: 2)))
        _ = await queue.submit(EditRenderQueue.Job(arguments: []))
        let sizes = await engine.sizes
        XCTAssertEqual(sizes.count, 2)
        XCTAssertEqual(sizes[0].0, 3072)
        XCTAssertEqual(sizes[0].1, 3072)
        XCTAssertEqual(sizes[1].0, 2048, "a job with no size keeps the old fit")
    }

    func testTheSizeIsPartOfTheJobsIdentity() {
        XCTAssertNotEqual(EditRenderQueue.Job(arguments: [], fitEdge: 2048), EditRenderQueue.Job(arguments: [], fitEdge: 2560))
    }
}
