//
//  AIDefringeTests.swift
//  LightTableTests
//
//  DF1: Lens Corrections › AI Defringe with a model put in LightTable's own folder. The model is
//  the engine's own synthetic defringe network (`lightcraft_denoise::synthetic::defringe_onnx([0.3, -0.3, 4.0])`, 1260
//  bytes), written only into this run's temporary engine folder, never the real Application Support. The engine test
//  needs the approved raw sample (skipped where it is missing; the sample is only read).
//

import LightTableKit
import XCTest

@MainActor
final class AIDefringeTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    static let syntheticModel = "CAg64wkKOgoEZGF0YQoHd2VpZ2h0cwoEYmlhcxIGcGxhbmVzIgRDb252KhUKDGtlcm5lbF9zaGFwZUABQAGgAQcKRAoGcGxhbmVzEgpkZWx0YV9nYXRlIgxEZXB0aFRvU3BhY2UqEAoJYmxvY2tzaXplGAKgAQIqDgoEbW9kZSIDQ1JEoAEDKtYHCAwIFAgBCAEQAUIHd2VpZ2h0c0rABwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACo8CAwQAUIEYmlhc0owmpmZPpqZmT6amZk+mpmZPpqZmb6amZm+mpmZvpqZmb4AAIBAAACAQAAAgEAAAIBAWiAKBGRhdGESGAoWCAESEgoCCAEKAggUCgMIgAEKAwiAAWImCgpkZWx0YV9nYXRlEhgKFggBEhIKAggBCgIIAwoDCIACCgMIgAJCAhAN"

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableAIDefringe/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func object(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    // MARK: The switch

    func testTheSwitchReadsAsTheEngineDoes() {
        XCTAssertNil(AIDefringe.isOn(nil), "no document: the CLI path")
        XCTAssertEqual(AIDefringe.isOn(#"{"light":{}}"#), false)
        XCTAssertEqual(AIDefringe.isOn(#"{"optics":{"ai_defringe":40}}"#), true, "no switch: on while the Amount is above 0")
        XCTAssertEqual(AIDefringe.isOn(#"{"optics":{"ai_defringe":40,"ai_defringe_on":false}}"#), false)
        XCTAssertEqual(AIDefringe.isOn(#"{"optics":{"ai_defringe_on":true}}"#), true)
    }

    func testSwitchingOnTheFirstTimeStartsAt100AndOffKeepsTheAmount() throws {
        XCTAssertEqual(try object(AIDefringe.mergeParams(on: true, document: "{}")).value(forKeyPath: "settings.optics") as? NSDictionary,
                       ["ai_defringe_on": true, "ai_defringe": 100])
        XCTAssertEqual(try object(AIDefringe.mergeParams(on: true, document: #"{"optics":{"ai_defringe":30,"ai_defringe_on":false}}"#))
            .value(forKeyPath: "settings.optics") as? NSDictionary, ["ai_defringe_on": true], "the Amount stays where it was")
        XCTAssertEqual(try object(AIDefringe.mergeParams(on: false, document: #"{"optics":{"ai_defringe":30}}"#))
            .value(forKeyPath: "settings.optics") as? NSDictionary, ["ai_defringe_on": false])
    }

    // MARK: Never in a Preset

    func testSavingAPresetLeavesAIDefringeOutAndKeepsTheRestOfLensCorrections() throws {
        let document = #"{"light":{"exposure":0.5},"optics":{"ai_defringe":80,"ai_defringe_on":true,"remove_ca":true}}"#
        let groups = EditCopyGroups.known
        let settings = try XCTUnwrap(EditCopyGroups.presetSettings(document, keys: EditCopyGroups.documentKeys(of: ["optics", "light"], groups: groups)))
        XCTAssertEqual(settings["optics"] as? NSDictionary, ["remove_ca": true])
        XCTAssertEqual(settings["light"] as? NSDictionary, ["exposure": 0.5])
        let only = try XCTUnwrap(EditCopyGroups.presetSettings(#"{"optics":{"ai_defringe":80,"ai_defringe_on":true}}"#,
                                                               keys: EditCopyGroups.documentKeys(of: ["optics"], groups: groups)))
        XCTAssertTrue(only.isEmpty, "Lens corrections holding only AI Defringe adds nothing")
    }

    func testApplyingAPresetKeepsThePhotosOwnAIDefringe() throws {
        let amount = Control(id: AIDefringe.amountID, label: "Amount", section: "optics", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain")
        let exposure = Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered")
        let catalogue = ControlCatalogue([exposure, amount])
        let start = EditState(document: #"{"optics":{"ai_defringe":30,"ai_defringe_on":false,"remove_ca":true}}"#,
                              controls: EditSettings(base: [AIDefringe.amountID: 30]))
        let answer = EditSession.EditPresetAnswer(document: #"{"light":{"exposure":1},"optics":{"ai_defringe":100,"ai_defringe_on":true}}"#,
                                                  controls: ["light.exposure": 1, AIDefringe.amountID: 100])
        let kept = AIDefringe.keepingPhotos(answer, from: start, catalogue: catalogue)
        XCTAssertEqual(try object(kept.document).value(forKeyPath: "optics") as? NSDictionary, ["ai_defringe": 30, "ai_defringe_on": false])
        XCTAssertEqual(try object(kept.document).value(forKeyPath: "light.exposure") as? Double, 1, "the rest of the Preset lands")
        XCTAssertEqual(kept.controls, ["light.exposure": 1, AIDefringe.amountID: 30])

        let none = EditState(document: #"{"light":{}}"#, controls: EditSettings())
        let cleared = AIDefringe.keepingPhotos(answer, from: none, catalogue: catalogue)
        XCTAssertNil(try object(cleared.document)["optics"], "a photo without it stays without it")
        XCTAssertEqual(cleared.controls[AIDefringe.amountID], 0)
    }

    // MARK: Where it is drawn, and the model line

    func testTheAmountSitsInLensCorrectionsUnderAIDefringeAboveTheManualDefringe() throws {
        let catalogue = try ControlCatalogue.decode(Data(contentsOf: Self.controlsFixture))
        let lens = try XCTUnwrap(LightroomLayout.panels(for: catalogue).first { $0.id == "lensCorrections" })
        let titles = lens.groups.map(\.title)
        let at = try XCTUnwrap(titles.firstIndex(of: AIDefringeWords.title))
        XCTAssertEqual(lens.groups[at].ids, [AIDefringe.amountID])
        XCTAssertEqual(titles[at + 1], "Defringe")
        XCTAssertFalse(LightroomLayout.isHidden(AIDefringe.amountID))
    }

    private static var controlsFixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
    }

    func testTheLineSaysWhereAModelGoesOrWhyItCouldNotBeUsed() {
        let home = NSHomeDirectory()
        let empty = AIDefringeStatus.parse(["runtime": true, "model": NSNull(), "dir": home + "/Engine/Defringe Models", "error": NSNull()])
        XCTAssertFalse(empty.available)
        XCTAssertEqual(empty.note, "No defringe model: put its .onnx file in ~/Engine/Defringe Models")
        let broken = AIDefringeStatus.parse(["runtime": true, "model": NSNull(), "dir": "/x", "error": "not a network"])
        XCTAssertEqual(broken.note, "The defringe model could not be used: not a network")
        let ready = AIDefringeStatus.parse(["runtime": true, "model": ["name": "Mine"], "dir": "/x"])
        XCTAssertTrue(ready.available)
        XCTAssertNil(ready.note)
        XCTAssertFalse(AIDefringeStatus.parse(["runtime": false, "model": ["name": "Mine"]]).available, "a build that can't run one has none")
        XCTAssertFalse(AIDefringeStatus.parse([:]).available)
    }

    // MARK: The linked-in engine

    func testADroppedModelCorrectsTheEditorsPictureAndAPresetNeverTouchesIt() async throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG.xmp"))
        let config = folder.appending(path: "config", directoryHint: .isDirectory)
        let engine = try EmbeddedRenderEngine(configFolder: config)
        let models = EmbeddedRenderEngine.defringeModelFolder(in: config)

        let before = await engine.aiDefringeStatus()
        XCTAssertFalse(before.available)
        XCTAssertEqual(before.folder, models.path, "LightTable's own folder, never LightCraft's")
        try XCTUnwrap(Data(base64Encoded: Self.syntheticModel)).write(to: models.appending(path: "Synthetic.onnx"))
        let after = await engine.aiDefringeStatus()
        XCTAssertEqual(after.modelName, "Synthetic", "installed from the folder at the next ask")
        XCTAssertNil(after.note)

        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertEqual(session.aiDefringeOn, false)
        let switched = try await session.setAIDefringe(true)
        XCTAssertTrue(switched)
        XCTAssertEqual(session.aiDefringeOn, true)
        XCTAssertEqual(try object(session.document).value(forKeyPath: "optics.ai_defringe") as? Double, 100, "first switch on: 100")
        let onDocument = try XCTUnwrap(session.document)

        let photo = try await engine.open(raw)
        try await engine.setEdits(values: [:], document: onDocument, of: photo)
        let on = try await engine.render(RenderRequest(photo: photo, width: 640, height: 640, requestID: 1), priority: .editor)
        try await session.setAIDefringe(false)
        XCTAssertEqual(session.aiDefringeOn, false)
        XCTAssertEqual(try object(session.document).value(forKeyPath: "optics.ai_defringe") as? Double, 100, "off keeps the Amount")
        try await engine.setEdits(values: [:], document: session.document, of: photo)
        let off = try await engine.render(RenderRequest(photo: photo, width: 640, height: 640, requestID: 2), priority: .editor)
        XCTAssertEqual(on.width, off.width)
        XCTAssertNotEqual(on.rgba, off.rgba, "the editor's picture is corrected while it is on")
        await engine.closePhoto(photo)

        // A Preset that would switch it on at 40 changes the exposure and nothing of AI Defringe.
        let file = try EditPresetWriter.write(name: "Fringe", group: "Test", settings: [
            "light": ["exposure": 0.8], "optics": ["ai_defringe": 40, "ai_defringe_on": true],
        ], to: folder)
        let written = try object(String(data: Data(contentsOf: file), encoding: .utf8))
        let id = try XCTUnwrap((written["presets"] as? [NSDictionary])?.first?["id"] as? String)
        let landed = try await session.applyPreset(EditPreset(id: id, name: "Fringe", group: "Test", file: file), amount: 100)
        XCTAssertTrue(landed)
        XCTAssertEqual(try object(session.document).value(forKeyPath: "light.exposure") as? Double ?? 0, 0.8, accuracy: 1e-6)
        XCTAssertEqual(session.aiDefringeOn, false)
        XCTAssertEqual(try object(session.document).value(forKeyPath: "optics.ai_defringe") as? Double, 100)
        XCTAssertEqual(session.edits.value(try XCTUnwrap(catalogue[AIDefringe.amountID])), 100)
    }
}
