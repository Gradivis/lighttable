import XCTest
@testable import LightTableEngineKit

final class RenderTests: XCTestCase {
    func testRendersSmallJPEG() throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "small", withExtension: "jpg", subdirectory: "Fixtures"))
        let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("lt-engine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDir) }

        let session = try LightTableEngineSession(
            configJSON: "{\"memoryBudgetMb\":512,\"configDir\":\"\(configDir.path)\",\"lensDatabase\":false}")
        let reply = try session.execute("library.import", json: "{\"paths\":[\"\(fixture.path)\"],\"mode\":\"add\"}")
        let photoID = try XCTUnwrap(firstNumber(after: "\"imported\"", in: reply))

        let image = try session.render(photoID: photoID, maxWidth: 256, maxHeight: 256)
        XCTAssertGreaterThan(image.width, 0)
        XCTAssertLessThanOrEqual(max(image.width, image.height), 256)
        XCTAssertEqual(image.pixels.count, image.stride * image.height)
        XCTAssertTrue(image.pixels.contains { $0 != 0 }, "rendered pixels are all zero")

        let region = try session.renderRegion(photoID: photoID, fullWidth: 512, fullHeight: 512, x: 0, y: 0,
                                              width: 128, height: 128)
        XCTAssertGreaterThan(region.width, 0)
    }

    func testBadCommandThrows() throws {
        let session = try LightTableEngineSession(configJSON: "{\"memoryBudgetMb\":256,\"lensDatabase\":false}")
        XCTAssertThrowsError(try session.execute("no.such.command"))
    }

    private func firstNumber(after key: String, in text: String) -> UInt64? {
        guard let range = text.range(of: key) else { return nil }
        let digits = text[range.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber }
        return UInt64(digits)
    }
}
