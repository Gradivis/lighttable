//
//  ProcessUpdateTests.swift
//  LightTableTests
//
//  ENG1: Update to Current Process (`develop.updateProcess`) on the linked-in LightCraft 0.22.0. A photo whose sidecar
//  was written on an older process (LightCraftSidecarFixture.edited, process 8) is offered the update; it moves the
//  edits onto the engine's process, naming the highlights they were drawn with, as one undo step. A made-up grey PNG in this run's own temporary
//  folder; nothing is deleted and nothing of his is read.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ProcessUpdateTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableProcessUpdate/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func gradient(_ name: String) throws -> URL {
        let (width, height) = (200, 150)
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = UInt8(60 + x / 2) } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let url = folder.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func session(_ original: URL) async throws -> EditSession {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func withoutProcess(_ document: String?) throws -> NSMutableDictionary {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(document).utf8), options: .mutableContainers)
            as? NSMutableDictionary)
        object.removeObject(forKey: "process")
        return object
    }

    func testAnOlderProcessIsUpdatedAsOneUndoStepAndNothingElseChanges() async throws {
        let original = try gradient("old.png")
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "old.xmp"))
        let session = try await session(original)
        XCTAssertEqual(session.process, 8)
        XCTAssertTrue(session.needsProcessUpdate)
        let before = session.history.current

        let updated = try await session.updateProcess()
        XCTAssertTrue(updated)
        XCTAssertEqual(session.process, EmbeddedRenderEngine.currentProcess)
        XCTAssertFalse(session.needsProcessUpdate)
        XCTAssertEqual(session.history.current.controls, before.controls, "the sliders keep their values")
        let expected = try withoutProcess(before.document)
        (expected["profile"] as? NSMutableDictionary)?["highlights"] = "vivid_lights"
        XCTAssertEqual(try withoutProcess(session.document), expected, "only the process moved, and process 8's Vivid lights is named")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.history.current, before, "one undo step back to the old process")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.process, EmbeddedRenderEngine.currentProcess)
        let again = try await session.updateProcess()
        XCTAssertFalse(again, "already current: nothing is sent")
    }

    func testANewPhotoStartsOnTheCurrentProcessAndIsNotOfferedTheUpdate() async throws {
        let session = try await session(try gradient("new.png"))
        XCTAssertEqual(session.process, EmbeddedRenderEngine.currentProcess)
        XCTAssertFalse(session.needsProcessUpdate)
        let updated = try await session.updateProcess()
        XCTAssertFalse(updated)
    }
}
