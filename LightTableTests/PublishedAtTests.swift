import XCTest

@MainActor
final class PublishedAtTests: XCTestCase {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "pa-\(UUID().uuidString)/Finals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json: [String: Any] = ["contract_version": 1, "id": "pa-\(UUID().uuidString)", "name": "Dated", "type": "portfolio"]
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appending(path: Gallery.sidecarName))
        return folder
    }

    private func publishBlock(_ merged: [String: Any]) -> [String: Any]? { merged["publish"] as? [String: Any] }

    func testSettingPublishedAtChangesOnlyThePublishedAtKey() throws {
        let folder = try makeFolder()
        let g = Gallery(folder: folder, scan: false)
        let before = g.merged(into: [:])
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        g.publishedAt = when
        let after = g.merged(into: before)
        XCTAssertNotNil(publishBlock(after)?["published_at"])
        XCTAssertNil(publishBlock(before)?["published_at"])
        XCTAssertEqual(after["name"] as? String, before["name"] as? String)
        XCTAssertEqual(publishBlock(after)?["state"] as? String, publishBlock(before)?["state"] as? String)
    }

    func testPublishedAtSurvivesAReadBack() throws {
        let folder = try makeFolder()
        let g = Gallery(folder: folder, scan: false)
        g.publishedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let merged = g.merged(into: [:])
        try JSONSerialization.data(withJSONObject: merged).write(to: folder.appending(path: Gallery.sidecarName))
        let again = Gallery(folder: folder, scan: false)
        XCTAssertEqual(again.publishedAt?.timeIntervalSince1970 ?? 0, 1_800_000_000, accuracy: 1)
    }

    func testAGalleryNeverPublishedHasNoPublishedAt() throws {
        let g = Gallery(folder: try makeFolder(), scan: false)
        XCTAssertNil(g.publishedAt)
        XCTAssertNil(publishBlock(g.merged(into: [:]))?["published_at"])
    }
}
