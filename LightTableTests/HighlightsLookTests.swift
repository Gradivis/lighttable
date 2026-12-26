//
//  HighlightsLookTests.swift
//  LightTableTests
//
//  HIGHLIGHTS-MENU: which highlights a raw is drawn with, which photos have the choice, and what Update to Current
//  Process, Copy Settings and Save as Preset do with it. A made-up engine that merges `profile`;
//  the test that saves a preset runs on the linked-in one, over a made-up grey PNG in this run's own temporary folder.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HighlightsLookTests: XCTestCase {
    private var folder: URL!
    private var raw: URL { folder.appending(path: "IMG_0001.CR3") }
    private var jpeg: URL { folder.appending(path: "IMG_0001.jpg") }

    /// Made-up files: a session opens only an original that is there.
    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableHighlightsLook/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fake raw".utf8).write(to: raw)
        try Data("fake jpeg".utf8).write(to: jpeg)
    }

    private func document(_ process: Int, _ highlights: String? = nil) -> String {
        var profile: [String: Any] = ["id": "lc.color"]
        profile["highlights"] = highlights
        return EditState.canonical(["process": process, "profile": profile, "light": ["exposure": 0.5]])!
    }

    /// `keeps` false: an engine that does not know `profile.highlights` and drops it.
    private func session(_ original: URL, _ document: String, keeps: Bool = true) async throws -> EditSession {
        var environment = EditSession.Environment(
            settings: { _, edits in edits.document ?? document }, base: { _ in [:] }, idle: .seconds(600), document: { _ in document },
            develop: { _, edits, command in
                let text = edits.document ?? document
                var object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
                if command?.id == "develop.updateProcess" { object["process"] = EmbeddedRenderEngine.currentProcess }
                if keeps, command?.id == "develop.merge",
                   let params = try JSONSerialization.jsonObject(with: Data(command!.params.utf8)) as? [String: Any],
                   let changes = (params["settings"] as? [String: Any])?["profile"] as? [String: Any] {
                    object["profile"] = (object["profile"] as? [String: Any] ?? [:]).merging(changes) { _, new in new }
                }
                return .init(document: EditState.canonical(object)!, controls: [:])
            })
        environment.cropRefusal = { _, _, _ in nil }
        let opened = try await EditSession.open(original, catalogue: ControlCatalogue([]), environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    func testTheProcessSaysTheLookUntilOneIsNamed() {
        for (process, look) in [(4, HighlightsLook.smooth), (5, .vividLights), (1006, .vividLights), (1007, .smooth)] {
            XCTAssertEqual(HighlightsLook.shown(inSettings: document(process)), look, "process \(process)")
            XCTAssertEqual(HighlightsLook.needsNaming(inSettings: document(process)), look == .vividLights, "process \(process)")
        }
        XCTAssertEqual(HighlightsLook.shown(inSettings: document(1006, "smooth")), .smooth)
        XCTAssertEqual(HighlightsLook.shown(inSettings: document(1007, "vivid_lights")), .vividLights)
        XCTAssertFalse(HighlightsLook.needsNaming(inSettings: document(1006, "smooth")), "a choice already made is never replaced")
        XCTAssertFalse(HighlightsLook.needsNaming(inSettings: document(1006, "later")), "nor one a newer build made")
    }

    func testOnlyARawThatIsNotAppleProRAWHasTheChoice() {
        XCTAssertTrue(HighlightsLook.applies(to: raw, make: { _ in XCTFail("only a DNG is read"); return nil }))
        XCTAssertFalse(HighlightsLook.applies(to: jpeg, make: { _ in nil }))
        let dng = URL(fileURLWithPath: "/nowhere/IMG_0001.DNG")
        XCTAssertFalse(HighlightsLook.applies(to: dng, make: { _ in "Apple" }))
        XCTAssertTrue(HighlightsLook.applies(to: dng, make: { _ in "Canon" }))
        XCTAssertTrue(HighlightsLook.applies(to: dng, make: { _ in nil }))
    }

    func testAChoiceIsOneUndoStepAndAJPEGHasNone() async throws {
        let session = try await session(raw, document(1007))
        XCTAssertEqual(session.highlights, .smooth, "a new raw starts smooth")
        let changed = try await session.setHighlights(.vividLights)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.document, document(1007, "vivid_lights"))
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, document(1007))

        for process in [5, 1006] {
            let old = try await self.session(raw, document(process))
            XCTAssertEqual(old.highlights, .vividLights, "process \(process) is drawn so today")
            let switched = try await old.setHighlights(.smooth)
            XCTAssertTrue(switched)
            XCTAssertEqual(old.highlights, .smooth)
            XCTAssertEqual(old.document, document(process, "smooth"), "with no process update")
        }

        let ancient = try await self.session(raw, document(4))
        XCTAssertNil(ancient.highlights, "every look is drawn the same there, so none is offered")
        let early = try await ancient.setHighlights(.smooth)
        XCTAssertFalse(early)
        XCTAssertEqual(ancient.document, document(4))

        let picture = try await self.session(jpeg, document(1007))
        XCTAssertNil(picture.highlights)
        let refused = try await picture.setHighlights(.vividLights)
        XCTAssertFalse(refused)
        XCTAssertEqual(picture.document, document(1007))
    }

    func testUpdateToCurrentProcessNamesVividLightsForARawThatHadThemInOneStep() async throws {
        let current = EmbeddedRenderEngine.currentProcess
        for (original, before, after) in [(raw, document(1006), document(current, "vivid_lights")),
                                          (raw, document(1006, "smooth"), document(current, "smooth")),
                                          (raw, document(4), document(current)),
                                          (jpeg, document(1006), document(current))] {
            let session = try await session(original, before)
            let updated = try await session.updateProcess()
            XCTAssertTrue(updated, before)
            XCTAssertEqual(session.document, after)
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.document, before, "one undo step")
        }
    }

    func testAnEngineThatDropsTheChoiceLeavesTheProcessWhereItWas() async throws {
        let session = try await session(raw, document(1006), keeps: false)
        do {
            _ = try await session.updateProcess()
            XCTFail("the light trail would have turned smooth")
        } catch {
            XCTAssertEqual(error as? RenderEngineError, .other(EditWords.highlightsNotKept))
        }
        XCTAssertEqual(session.document, document(1006))
    }

    func testAPasteKeepsTheSourcesHighlightsAcrossProcesses() async throws {
        for (from, onto, want) in [(document(1006), document(1007), document(1007, "vivid_lights")),
                                   (document(1007), document(1006), document(1006, "smooth")),
                                   (document(1007), document(1007, "vivid_lights"), document(1007)),
                                   (document(1007, "vivid_lights"), document(1007), document(1007, "vivid_lights"))] {
            var clip = try await session(raw, from).copySnapshot()
            clip.groups = ["profile"]
            let target = try await session(raw, onto)
            _ = try await target.paste(clip)
            XCTAssertEqual(target.document, want, "\(from) onto \(onto)")
        }
        XCTAssertTrue(MatchFrame.groups.contains("profile"), "Match to This Frame carries it the same way")
    }

    func testAPresetSavedWithTheProfileCarriesTheChoice() {
        let settings = EditCopyGroups.presetSettings(document(1007, "vivid_lights"), keys: ["profile"])
        XCTAssertEqual((settings?["profile"] as? [String: Any])?["highlights"] as? String, "vivid_lights")
        let plain = EditCopyGroups.presetSettings(document(1007), keys: ["profile"])
        XCTAssertNotNil(plain?["profile"])
        XCTAssertNil((plain?["profile"] as? [String: Any])?["highlights"], "none is made up")
    }

    /// On the linked-in engine, whose own merge is what is asked about. Skipped while the pinned engine drops the field.
    func testAPresetWithNoHighlightsLeavesThePhotosChoiceAndOneSavedFromAVividPhotoCarriesIt() async throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableHighlights/\(UUID().uuidString)", directoryHint: .isDirectory)
        let presets = folder.appending(path: "presets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: presets, withIntermediateDirectories: true)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        var opened: [EditSession] = []
        for name in ["vivid.png", "plain.png"] {
            let session = try await EditSession.open(try grey(folder.appending(path: name)), catalogue: catalogue, environment: environment) { true }
            opened.append(try XCTUnwrap(session))
        }
        let (vivid, plain) = (opened[0], opened[1])
        try await vivid.perform("develop.merge", params: HighlightsLook.vividLights.mergeParams)
        guard vivid.document.flatMap(HighlightsLook.stored) == .vividLights else { throw XCTSkip("the pinned engine has no profile.highlights yet") }

        func preset(_ name: String, from session: EditSession) throws -> EditPreset {
            var settings = try XCTUnwrap(EditCopyGroups.presetSettings(try XCTUnwrap(session.document), keys: ["profile"]))
            settings["light"] = ["exposure": 0.5]
            let file = try EditPresetWriter.write(name: name, group: "Test", settings: settings, to: presets)
            let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            let id = try XCTUnwrap((written?["presets"] as? [[String: Any]])?.first?["id"] as? String)
            return EditPreset(id: id, name: name, group: "Test", file: file)
        }
        let (without, with) = (try preset("Without", from: plain), try preset("With", from: vivid))

        let kept = try await vivid.applyPreset(without, amount: 100)
        XCTAssertTrue(kept, "the preset landed")
        XCTAssertEqual(vivid.document.flatMap(HighlightsLook.stored), .vividLights, "a preset that names none leaves the photo's choice")
        let carried = try await plain.applyPreset(with, amount: 100)
        XCTAssertTrue(carried)
        XCTAssertEqual(plain.document.flatMap(HighlightsLook.stored), .vividLights)
    }

    private func grey(_ url: URL) throws -> URL {
        var pixels = [UInt8](repeating: 120, count: 60 * 40)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 60,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        // Each its own bytes: the engine takes two files with the same ones for one photo.
        context.setFillColor(gray: url.lastPathComponent == "vivid.png" ? 0.2 : 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}
