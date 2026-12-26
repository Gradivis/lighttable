//
//  TestAppFixtureTests.swift
//  LightTableTests
//
//  Sanity of the hand-made fixtures the user looks at on screen (lt-test-app/data/LTTEST-1127 Fixture Shoot, ON-SCREEN-
//  CHECKLIST sections 3 and 4): the flip photo opens with its white square top right and, after one rotate right, bottom
//  right; the spots photo's sidecar reads as 2 spots and 1 mask. It tells a fixture problem from an app bug before anyone
//  looks. The fixtures are copied to a unique $TMPDIR folder first (never written to); skipped when they are absent.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class TestAppFixtureTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var engine: EmbeddedRenderEngine!

    private var fixtures: URL {
        URL(fileURLWithPath: TestSamples.folder + "/lt-test-app/data/LTTEST-1127 Fixture Shoot/Originals", isDirectory: true)
    }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableTestAppFixtures-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root.appending(path: "shoot"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "Finals"), withIntermediateDirectories: true)
    }

    /// A scratch copy of one fixture and its sidecar, with its own engine config.
    private func copy(_ stem: String) throws -> URL {
        for ext in ["png", "xmp"] {
            try XCTSkipUnless(fm.fileExists(atPath: fixtures.appending(path: "\(stem).\(ext)").path),
                              "the test-app fixture \(stem).\(ext) is not at \(fixtures.path)")
            try fm.copyItem(at: fixtures.appending(path: "\(stem).\(ext)"), to: root.appending(path: "shoot/\(stem).\(ext)"))
        }
        engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        return root.appending(path: "shoot/\(stem).png")
    }

    private func session(_ original: URL) async throws -> EditSession {
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    /// The brightness (0 to 255) of a patch well inside each corner of the export: TL, TR, BL, BR.
    private func corners(of session: EditSession, _ original: URL, as name: String) async throws -> (size: [Int], values: [Double]) {
        if session.hasUnsavedEdits { await session.save() }
        let target = root.appending(path: "Finals/\(name).png")
        let result = await EmbeddedFinalExporter(engine: engine, settings: ExportSettings(format: .png), protectedFolders: [])
            .export(original, to: target, expecting: nil)
        XCTAssertEqual(result, .done, name)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil)), 0, nil))
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        func patch(_ u: Double, _ v: Double) -> Double {
            let (cx, cy) = (Int(u * Double(image.width)), Int(v * Double(image.height)))
            var sum = 0.0
            for dy in -2...2 { for dx in -2...2 {
                let i = ((cy + dy) * image.width + cx + dx) * 4
                sum += (Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2])) / 3
            } }
            return sum / 25
        }
        // The square is 80 x 80 of 600 x 400 (13 and 20 percent), so 6 and 10 percent is well inside its corner.
        return ([image.width, image.height], [patch(0.06, 0.1), patch(0.94, 0.1), patch(0.06, 0.9), patch(0.94, 0.9)])
    }

    private func whiteCorner(_ values: [Double], _ label: String) throws -> Int {
        let brightest = try XCTUnwrap(values.indices.max { values[$0] < values[$1] })
        // ED1: the fixture names no look, so it starts from Neutral (since 2026-12-02), which leaves its white square at
        // about 241 in the export where Vivid clipped it; every other corner stays at least 10 below the square.
        XCTAssertGreaterThan(values[brightest], 238, "\(label): a white square, in \(values)")
        for other in values.indices where other != brightest {
            XCTAssertLessThan(values[other], min(235, values[brightest] - 10), "\(label): only one white corner, in \(values)")
        }
        return brightest
    }

    func testTheFlipPhotoOpensWithItsSquareTopRightAndRotateRightPutsItBottomRight() async throws {
        let original = try copy("LTTEST-flip")
        let session = try await session(original)
        let opened = try await corners(of: session, original, as: "flip-open")
        XCTAssertEqual(opened.size, [600, 400])
        XCTAssertEqual(try whiteCorner(opened.values, "opened"), 1, "the sidecar's flip_h puts the square top right (0 TL, 1 TR, 2 BL, 3 BR)")

        try await session.turn(.right)
        let photo = try await engine.open(original)
        try await engine.setEdits(session.renderArguments, of: photo)
        let seen = try await engine.render(RenderRequest(photo: photo, width: 400, height: 600, requestID: 77), priority: .editor)
        func lum(_ u: Double, _ v: Double) -> Double { Double(seen.rgba[Int(v * Double(seen.height)) * seen.stride + Int(u * Double(seen.width)) * 4]) }
        let loupe = [lum(0.06, 0.1), lum(0.94, 0.1), lum(0.06, 0.9), lum(0.94, 0.9)]
        let turned = try await corners(of: session, original, as: "flip-right")
        XCTAssertEqual(turned.size, [400, 600])
        XCTAssertEqual([seen.width, seen.height], [400, 600])
        let exported = try whiteCorner(turned.values, "export after Rotate right")
        XCTAssertEqual(try whiteCorner(loupe, "loupe after Rotate right"), exported, "the loupe and the export agree")
        // The on-screen picture turns clockwise, so top right goes to bottom right (ON-SCREEN-CHECKLIST section 3). The engine
        // mirrors after it orients, so the wrapper's rotate swaps flip_h for flip_v (FlipRotatePixelTests has every case).
        XCTAssertEqual(exported, 3, "top right turned right is bottom right")
    }

    func testTheSpotsPhotoReadsAsTwoSpotsAndOneMask() async throws {
        let original = try copy("LTTEST-spots")
        let session = try await session(original)
        let spots = session.spots.compactMap { $0 }
        XCTAssertEqual(spots.count, 2)
        XCTAssertEqual(spots.map(\.mode).sorted { "\($0)" < "\($1)" }, [.heal, .remove].sorted { "\($0)" < "\($1)" })
        let document = try XCTUnwrap(session.document)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any])
        XCTAssertEqual((object["masks"] as? [Any])?.count, 1, "one radial mask")
        XCTAssertEqual((object["spots"] as? [Any])?.count, 2)
    }
}
