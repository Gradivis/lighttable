import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

/// LENS1: the embedded engine has lensfun's database, so a raw whose lens it knows opens with
/// its lens profile on and renders with vignetting and distortion corrected, as in Lightroom and LightCraft.
final class LensDatabaseTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableLens/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func testAFreshEngineFindsTheLensDatabaseAndCorrectsTheCanonFifty() async throws {
        let raw = try copy(try RealSample.cr2())
        let config = folder.appending(path: "config", directoryHint: .isDirectory)
        let engine = try EmbeddedRenderEngine(configFolder: config)
        XCTAssertTrue(BundledLensDatabase.isInstalled(in: config), "the engine's own config folder holds the database")

        let look = try await Self.look(raw, engine: engine, side: 512)
        XCTAssertEqual(look.lensProfile, true, "the EF50mm f/1.8 STM is in the database, so the photo opens with its profile on")
        // UP1 measured about 9 levels of mean brightness for this photo's vignetting correction.
        XCTAssertGreaterThan(look.on.mean - look.off.mean, 4, "vignetting corrected: the picture is brighter")
        XCTAssertGreaterThan(look.on.corners - look.on.mean, look.off.corners - look.off.mean, "and most of all in the corners")
    }

    /// The LENS1 look check, run by hand: `LT_LENS_LOOK_DIR` names a folder of raws (copies), `LT_LENS_LOOK_OUT` where the
    /// table and the pictures go. Skipped otherwise.
    func testTheLookCheckGivenByTheEnvironment() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let input = environment["LT_LENS_LOOK_DIR"], let output = environment["LT_LENS_LOOK_OUT"] else {
            throw XCTSkip("set LT_LENS_LOOK_DIR and LT_LENS_LOOK_OUT to run the look check")
        }
        let out = URL(fileURLWithPath: output, isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        var table = ["| Photo | Profile on | Size off -> on | Mean off -> on | Corners off -> on | Clipped % off -> on | R-G, B-G off -> on |",
                     "|---|---|---|---|---|---|---|"]
        let raws = try fm.contentsOfDirectory(at: URL(fileURLWithPath: input), includingPropertiesForKeys: nil)
            .filter { ["cr2", "cr3", "raf", "nef", "arw", "dng"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
        for original in raws {
            let look = try await Self.look(try copy(original), engine: engine, side: 1200)
            let name = original.deletingPathExtension().lastPathComponent
            try Self.png(look.offImage, to: out.appending(path: "\(name)-off.png"))
            try Self.png(look.onImage, to: out.appending(path: "\(name)-on.png"))
            let (off, on) = (look.off, look.on)
            table.append(String(format: "| %@ | %@ | %dx%d -> %dx%d | %.1f -> %.1f | %.1f -> %.1f | %.2f -> %.2f | %.1f, %.1f -> %.1f, %.1f |",
                                original.lastPathComponent, look.lensProfile.map { $0 ? "yes" : "no" } ?? "?",
                                look.offImage.width, look.offImage.height, look.onImage.width, look.onImage.height,
                                off.mean, on.mean, off.corners, on.corners, off.clipped * 100, on.clipped * 100,
                                off.redGreen, off.blueGreen, on.redGreen, on.blueGreen))
        }
        try table.joined(separator: "\n").appending("\n").write(to: out.appending(path: "look.md"), atomically: true, encoding: .utf8)
    }

    // MARK: Helpers

    struct Stats {
        var mean: Double
        var corners: Double
        var clipped: Double
        var redGreen: Double
        var blueGreen: Double
    }

    struct Look {
        var lensProfile: Bool?
        var onImage: RenderedImage
        var offImage: RenderedImage
        var on: Stats { LensDatabaseTests.stats(onImage) }
        var off: Stats { LensDatabaseTests.stats(offImage) }
    }

    /// The photo as opened (its profile as the engine set it) and the same with the lens profile switched off.
    static func look(_ raw: URL, engine: EmbeddedRenderEngine, side: Int) async throws -> Look {
        let photo = try await engine.open(raw)
        defer { Task { await engine.closePhoto(photo) } }
        let settings = try await engine.settings(of: photo)
        let json = try JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any]
        let profile = (json?["optics"] as? [String: Any])?["lens_profile"] as? Bool
        let on = try await engine.render(RenderRequest(photo: photo, width: side, height: side, requestID: 1))
        try await engine.setSettings(#"{"optics": {"lens_profile": false}}"#, of: photo)
        let off = try await engine.render(RenderRequest(photo: photo, width: side, height: side, requestID: 2))
        return Look(lensProfile: profile, onImage: on, offImage: off)
    }

    static func stats(_ image: RenderedImage) -> Stats {
        let (w, h) = (image.width, image.height)
        let corner = max(min(w, h) / 10, 1)
        var (sum, sumR, sumG, sumB, cornerSum, cornerCount, clipped) = (0.0, 0.0, 0.0, 0.0, 0.0, 0, 0)
        image.rgba.withUnsafeBytes { p in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * image.stride + x * 4
                    let (r, g, b) = (Double(p[i]), Double(p[i + 1]), Double(p[i + 2]))
                    let luma = (r + g + b) / 3
                    sum += luma
                    sumR += r
                    sumG += g
                    sumB += b
                    if p[i] == 255 || p[i + 1] == 255 || p[i + 2] == 255 { clipped += 1 }
                    if (x < corner || x >= w - corner) && (y < corner || y >= h - corner) {
                        cornerSum += luma
                        cornerCount += 1
                    }
                }
            }
        }
        let n = Double(max(w * h, 1))
        return Stats(mean: sum / n, corners: cornerSum / Double(max(cornerCount, 1)), clipped: Double(clipped) / n,
                     redGreen: (sumR - sumG) / n, blueGreen: (sumB - sumG) / n)
    }

    private static func png(_ image: RenderedImage, to url: URL) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: image.rgba as CFData))
        let cg = try XCTUnwrap(CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                       bytesPerRow: image.stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func copy(_ original: URL) throws -> URL {
        let target = folder.appending(path: original.lastPathComponent)
        try fm.copyItem(at: original, to: target)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        return target
    }
}
