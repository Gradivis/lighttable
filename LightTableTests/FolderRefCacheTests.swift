//
//  FolderRefCacheTests.swift
//  LightTableTests
//
//  PERF-B: FolderRef.url no longer resolves its bookmark on every access. The cache is keyed by everything the answer
//  depends on, holds only a folder that is there, and never holds an answer the bookmark reported stale.
//

import XCTest

final class FolderRefCacheTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "folderref-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
    }

    private func key(_ path: String, bookmark: Data? = Data([1]), icloud: String? = nil, root: String = "/r") -> FolderURLCache.Key {
        FolderURLCache.Key(bookmark: bookmark, path: path, iCloudPath: icloud, iCloudRoot: root)
    }

    func testASecondAccessIsServedFromTheCache() {
        let cache = FolderURLCache()
        var resolutions = 0
        let ask = { cache.url(for: self.key(self.folder.path)) { resolutions += 1; return (self.folder, false) } }
        XCTAssertEqual(ask(), folder)
        XCTAssertEqual(ask(), folder)
        XCTAssertEqual(resolutions, 1)
    }

    func testAChangedBookmarkPathOrRootIsAskedAgain() {
        let cache = FolderURLCache()
        var resolutions = 0
        let resolve = { () -> (URL, Bool) in resolutions += 1; return (self.folder, false) }
        _ = cache.url(for: key(folder.path), resolve: resolve)
        _ = cache.url(for: key(folder.path, bookmark: Data([2])), resolve: resolve)
        _ = cache.url(for: key(folder.path, icloud: "x"), resolve: resolve)
        _ = cache.url(for: key(folder.path, root: "/other"), resolve: resolve)
        XCTAssertEqual(resolutions, 4)
    }

    func testAStaleAnswerIsNeverKept() {
        let cache = FolderURLCache()
        var resolutions = 0
        let ask = { cache.url(for: self.key(self.folder.path)) { resolutions += 1; return (self.folder, true) } }
        _ = ask()
        _ = ask()
        XCTAssertEqual(resolutions, 2)
    }

    func testAFolderThatIsGoneIsResolvedAgain() throws {
        let cache = FolderURLCache()
        var resolutions = 0
        let gone = folder.appending(path: "later")
        let ask = { cache.url(for: self.key(gone.path)) { resolutions += 1; return (gone, false) } }
        _ = ask()
        try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
        _ = ask()
        _ = ask()
        try FileManager.default.removeItem(at: gone)
        _ = ask()
        XCTAssertEqual(resolutions, 3)
    }

    func testAMovedFolderIsFoundThroughItsBookmark() throws {
        let original = folder.appending(path: "before", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        let ref = FolderRef(original)
        XCTAssertEqual(ref.url.resolvingSymlinksInPath().path, original.resolvingSymlinksInPath().path)
        let moved = folder.appending(path: "after", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: original, to: moved)
        XCTAssertEqual(ref.url.resolvingSymlinksInPath().path, moved.resolvingSymlinksInPath().path)
    }

    func testFolderRefGoesThroughTheCache() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Model/Persona.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("FolderURLCache.shared.url(for: key)"))
    }
}
