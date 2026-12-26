import LightTableKit
import XCTest

/// Neural slice 3g: the `lt:neuralStrokes` text as an earlier build wrote it (docs/DATA-COMPATIBILITY.md).
final class NeuralStrokesFixtureTests: XCTestCase {
    private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/compat/alpha-neural3a/lt-neuralStrokes.txt")

    private func text() throws -> String {
        try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testTheFixtureReadsAsOneStrokeAndIsRewrittenByteForByte() throws {
        let text = try text()
        let strokes = NeuralStrokesFile.read(text).strokes
        XCTAssertEqual(strokes.count, 1)
        XCTAssertEqual(strokes.first?.id, "3f2a9c1e-5b7d-4e8a-9c10-0a1b2c3d4e5f")
        XCTAssertEqual(strokes.first?.rect, [10, 20, 100, 80])
        XCTAssertEqual(strokes.first?.model.id, "lama")
        XCTAssertNil(NeuralStrokesFile.read(text).writeRefusal)
        XCTAssertEqual(NeuralStrokesFile.encode(strokes), text)
    }

    func testANewerVersionOfTheFixtureIsShownAndRefused() throws {
        let newer = try text().replacingOccurrences(of: "\"v\":1", with: "\"v\":2")
        let reading = NeuralStrokesFile.read(newer)
        XCTAssertEqual(reading.strokes.count, 1, "the strokes this build can read are shown")
        XCTAssertNotNil(reading.writeRefusal, "and never written over")
    }
}
