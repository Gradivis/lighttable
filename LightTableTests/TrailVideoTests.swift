//
//  TrailVideoTests.swift
//  LightTableTests
//
//  LL-f: the trail's order, its running maximum with fade, and a real MP4 written from synthetic frames (one moving
//  dot each), never over a file and nothing left behind on Cancel.
//

import AVFoundation
import CoreGraphics
import XCTest

final class TrailVideoTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "trail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A black 64 x 48 frame with a white dot at `x`.
    private static func dot(at x: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: x, y: 20, width: 8, height: 8))
        return ctx.makeImage()!
    }

    func testFramesGoInCaptureOrderAndAStackGivesTheLook() {
        let a = URL(fileURLWithPath: "/s/IMG_3.CR2"), b = URL(fileURLWithPath: "/s/IMG_1.CR2"), c = URL(fileURLWithPath: "/s/IMG_2.CR2")
        let when = [a: "2026-12-11T21:00:01", b: "2026-12-11T21:00:03", c: "2026-12-11T21:00:02"]
        let (frames, look) = TrailVideo.frames([a, b, c], captured: { when[$0] })
        XCTAssertEqual(frames, [a, c, b])
        XCTAssertEqual(look, a, "the first frame's edits when no stack is checked")
        XCTAssertEqual(TrailVideo.target(for: a).path, "/s/IMG_3-Trail.mp4")
    }

    func testTheTrailKeepsTheMaximumAndFadeDimsOlderLight() {
        var acc: [Float] = [200, 0, 10]
        TrailVideo.fold(&acc, [0, 100, 10], fade: 1)
        XCTAssertEqual(acc, [200, 100, 10])
        TrailVideo.fold(&acc, [0, 0, 60], fade: 0.5)
        XCTAssertEqual(acc, [100, 50, 60])
    }

    func testAVideoIsWrittenFromTheFramesBesideTheFirstAndNeverOverAFile() async throws {
        let dir = try folder()
        let files = (1...4).map { dir.appending(path: "IMG_\($0).CR2") }
        for f in files { try Data("raw".utf8).write(to: f) }
        let developer: TrailVideo.Developer = { frame, look, edge in
            XCTAssertEqual(look, "look-of-IMG_1.CR2")
            XCTAssertEqual(edge, 3840)
            return Self.dot(at: (Int(frame.deletingPathExtension().lastPathComponent.dropFirst(4)) ?? 0) * 12)
        }
        let look: TrailVideo.LookReader = { "look-of-\($0.lastPathComponent)" }
        var seen: [Int] = []
        let made = try await TrailVideo.make(files, options: TrailOptions(fps: 4, fade: 1), develop: developer, look: look,
                                             captured: { _ in nil }, progress: { done, _ in seen.append(done); return true }).get()
        XCTAssertEqual(made.lastPathComponent, "IMG_1-Trail.mp4")
        XCTAssertEqual(seen, [1, 2, 3, 4])
        let asset = AVURLAsset(url: made)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 64, height: 48))
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 1, accuracy: 0.01, "4 frames at 4 fps, the last one shown for its whole frame time")

        let again = try await TrailVideo.make(files, options: TrailOptions(fps: 4), develop: developer, look: look, captured: { _ in nil }).get()
        XCTAssertEqual(again.lastPathComponent, "IMG_1-Trail-2.mp4")

        let cancelled = await TrailVideo.make(files, options: TrailOptions(), develop: developer, look: look, captured: { _ in nil },
                                              progress: { done, _ in done < 2 })
        XCTAssertEqual(cancelled, .failure(.cancelled))
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(left, [], "no temp left behind")
    }
}
