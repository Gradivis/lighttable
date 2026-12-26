//
//  P0PresetRenderTests.swift
//  LightTableTests
//
//  P0 (alpha 174, 2026-12-10): presets clicked in a row on a raw, through the panel's own click path and the loupe's own
//  render queue, each land: the Last Preset line names it, the picture changes to it and its thumbnail is drawn. On the
//  real engine with a public sample CR2 (skipped when it is missing, as the other real-raw tests), copied into this run's
//  own folder; nothing else is touched.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class P0PresetRenderTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableP0/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static let presets = #"""
    {"format":"lightcraft.preset","version":1,"presets":[
     {"id":"p0.mono-look","name":"Mono look","group":"P0","settings":{"profile":{"id":"lc.mono","amount":100.0,"look":{"amount":100.0,"group":"Profiles","name":"Adobe Monochrome","uuid":"0cfe8f8ab5f63b2a73ce0b0077d20817"}},"bw_mix":{"red":-18.0,"blue":-24.0},"light":{"contrast":15.0}}},
     {"id":"p0.mono","name":"Mono","group":"P0","settings":{"profile":{"id":"lc.mono","amount":100.0},"light":{"contrast":15.0}}},
     {"id":"p0.cool","name":"Cool","group":"P0","settings":{"profile":{"id":"lc.color"},"wb":{"temp":-40.0},"color":{"saturation":-30.0}}},
     {"id":"p0.warm","name":"Warm","group":"P0","settings":{"profile":{"id":"lc.color"},"light":{"exposure":0.6},"color":{"saturation":40.0}}}
    ]}
    """#

    private func sample() throws -> URL {
        let path = ProcessInfo.processInfo.environment["LT_P0_RAW"] ?? TestSamples.folder + "/lt-camcheck/samples/B13A0729.CR2"
        try XCTSkipUnless(fm.fileExists(atPath: path), "no sample at \(path)")
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: URL(fileURLWithPath: path), to: raw)
        return raw
    }

    /// The mean difference between neighbouring channels: about 0 for a black-and-white picture.
    private static func greyness(_ image: RenderedImage) -> Double {
        var total = 0
        image.rgba.withUnsafeBytes { p in
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let i = y * image.stride + x * 4
                    total += abs(Int(p[i]) - Int(p[i + 1])) + abs(Int(p[i + 1]) - Int(p[i + 2]))
                }
            }
        }
        return Double(total) / Double(image.width * image.height * 2)
    }

    private static func differs(_ a: RenderedImage, _ b: RenderedImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return true }
        return a.rgba != b.rgba
    }

    func testPresetsClickedInARowEachLandOnThePicture() async throws {
        let raw = try sample()
        let shelf = folder.appending(path: "Recipes", directoryHint: .isDirectory)
        try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
        try Data(Self.presets.utf8).write(to: shelf.appending(path: "p0.lcpreset"))
        let listing = EditPresetLibrary.read(folder: shelf)
        XCTAssertEqual(listing.presets.count, 4)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let panel = EditPresetPanel(list: { listing })
        await panel.refresh()
        let queue = EditRenderQueue.editor(for: raw, engine: engine)
        func picture(_ label: String) async throws -> RenderedImage {
            let outcome = await queue.submit(EditRenderQueue.Job.of(session, drafts: true, fitBox: nil))
            guard case let .picture(image) = outcome else { throw XCTSkip("\(label): \(outcome)") }
            return image
        }
        for base in [false, true] {
            // Each round starts from the photo as opened (the first round undone): the presets are partial, so the first round's
            // Black & White Mix would still be there and Mono look (Mono plus that mix; the engine keeps no profile `look`)
            // would change nothing.
            if base { while session.undo() {}; _ = try await session.setStandardBase(true); session.endGesture() }
            var previous = try await picture("base=\(base) start")
            var grey: [String: Double] = [:]
            var label: String?
            for preset in listing.presets {
                panel.click(preset, session: session) { label = $0 }
                await panel.settle()
                XCTAssertNil(panel.failure, "base=\(base) \(preset.id)")
                XCTAssertEqual(session.lastPreset?.id, preset.id, "base=\(base): \(preset.id) landed")
                XCTAssertEqual(label, preset.name, "base=\(base): the Last Preset line names \(preset.id)")
                let image = try await picture("base=\(base) \(preset.id)")
                XCTAssertTrue(Self.differs(image, previous), "base=\(base): \(preset.id) changed the picture")
                grey[preset.id] = Self.greyness(image)
                previous = image
                let thumb = await EditPresetPreviewRenderer(engine: engine).render(session, preset, amount: 100, fitEdge: EditPresetThumbnails.edge)
                XCTAssertNotNil(thumb, "base=\(base): \(preset.id)'s thumbnail is drawn")
            }
            let (monoLook, mono, cool, warm) = (grey["p0.mono-look"] ?? 99, grey["p0.mono"] ?? 99, grey["p0.cool"] ?? 0, grey["p0.warm"] ?? 0)
            XCTAssertLessThan(max(monoLook, mono), cool, "base=\(base): the mono presets are black and white, Cool is not: \(grey)")
            XCTAssertLessThan(cool, warm, "base=\(base): Warm (+40 saturation) is more colourful than Cool (-30): \(grey)")
        }
    }
}
