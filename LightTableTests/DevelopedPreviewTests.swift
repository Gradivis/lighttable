//
//  DevelopedPreviewTests.swift
//  LightTableTests
//
//  S1: which originals carry edits and who made them, and where their developed preview lives:
//  keyed by the original's and the sidecar's stamps and the engine version, so an edit, in LightCraft or in Lightroom,
//  makes a new preview and nothing else does. Fake files only, each test in its own unique temporary folder.
//

import XCTest

final class DevelopedPreviewTests: XCTestCase {
    private var folder: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableDevelopedTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        cache = folder.appending(path: "cache", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func packet(_ body: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            xmlns:lc="http://ns.lightcraft.app/lc/1.0/">
        \(body)
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    private var lightCraftEdit: String { packet(#"<lc:settings>{"version":1,"process":8,"light":{"exposure":0.7}}</lc:settings>"#) }
    private var lightroomEdit: String { packet("<crs:ProcessVersion>15.4</crs:ProcessVersion><crs:Exposure2012>+0.50</crs:Exposure2012>") }

    private func original(_ name: String = "IMG_0001.CR3") throws -> URL {
        let url = folder.appending(path: name)
        try Data("fake raw".utf8).write(to: url)
        return url
    }

    private func sidecar(_ text: String, beside original: URL) throws -> URL {
        let url = original.deletingPathExtension().appendingPathExtension("xmp")
        try Data(text.utf8).write(to: url)
        return url
    }

    func testAnOriginalWithNoSidecarOrNoEditsHasNothingToDevelop() throws {
        let raw = try original()
        XCTAssertNil(DevelopedPreviews.edits(of: raw), "no sidecar")
        _ = try sidecar(packet("<xmp:Rating>3</xmp:Rating>"), beside: raw)
        XCTAssertNil(DevelopedPreviews.edits(of: raw), "a rating is not an edit")
    }

    func testTheOwnerIsWhoeverMadeTheEdits() throws {
        let one = try original("IMG_0001.CR3")
        _ = try sidecar(lightCraftEdit, beside: one)
        XCTAssertEqual(DevelopedPreviews.edits(of: one)?.owner, .lightCraft)
        let two = try original("IMG_0002.CR3")
        _ = try sidecar(lightroomEdit, beside: two)
        XCTAssertEqual(DevelopedPreviews.edits(of: two)?.owner, .lightroom)
    }

    func testAnEditMakesANewPreviewNameAndNothingElseDoes() throws {
        let raw = try original()
        let side = try sidecar(lightCraftEdit, beside: raw)
        let first = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache))
        XCTAssertEqual(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache), first, "same stamps, same name")
        XCTAssertEqual(first.deletingLastPathComponent().lastPathComponent, DevelopedPreviews.folderName)
        XCTAssertEqual(first.pathExtension, "jpg")

        // An edit: a new size and date on the sidecar.
        try Data((lightCraftEdit + "\n<!-- edited -->").utf8).write(to: side)
        let edited = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache))
        XCTAssertNotEqual(edited, first)

        // A Lightroom change to the same sidecar counts the same way.
        try Data(lightroomEdit.utf8).write(to: side)
        let lightroom = try XCTUnwrap(DevelopedPreviews.url(of: raw, sidecar: side, key: "IMG_0001.CR3", in: cache))
        XCTAssertNotEqual(lightroom, edited)
        XCTAssertNotEqual(lightroom, first)

        // A different original keyed the same way is a different preview.
        let other = try original("IMG_0002.CR3")
        let otherSide = try sidecar(lightCraftEdit, beside: other)
        XCTAssertNotEqual(DevelopedPreviews.url(of: other, sidecar: otherSide, key: "IMG_0001.CR3", in: cache), lightroom)
    }

    func testALinkedOriginalIsNeverGivenAPreviewName() throws {
        let raw = try original()
        let side = try sidecar(lightCraftEdit, beside: raw)
        let link = folder.appending(path: "LINK.CR3")
        try fm.createSymbolicLink(at: link, withDestinationURL: raw)
        XCTAssertNil(DevelopedPreviews.url(of: link, sidecar: side, key: "LINK.CR3", in: cache), "Cleanup.stamp does not follow a link")
    }

    func testTheDevelopedFolderIsNeverTheOriginalsFolder() throws {
        XCTAssertEqual(DevelopedPreviews.folder(in: cache).deletingLastPathComponent().standardizedFileURL, cache.standardizedFileURL)
    }
}
