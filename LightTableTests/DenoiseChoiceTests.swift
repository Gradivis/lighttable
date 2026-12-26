//
//  DenoiseChoiceTests.swift
//  LightTableTests
//
//  Slice DN2: Neural Denoise and Classic Denoise. Their names and Classic's default, one at a time (ticking one turns
//  the other off, with a note), the loupe's badge, and the loupe's picture showing Classic Denoise (on the linked-in
//  engine with a scratch copy of the approved CR2; skipped without it).
//

import LightTableKit
import XCTest

@MainActor
final class DenoiseChoiceTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "enhance.denoise", label: "Amount", section: "detail", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain"),
    ])
    private var classic: Control { catalogue["enhance.denoise"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableDN2/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func session() async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: FakeEditBridge().environment) { true }
        return try XCTUnwrap(opened)
    }

    // MARK: Names and the default

    func testTheNamesAndClassicDenoiseStartsAtZero() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        let live = try ControlCatalogue.decode(Data(contentsOf: url))
        XCTAssertEqual(live[DenoiseWords.classicID]?.defaultValue, 0, "Classic Denoise defaults to 0%")
        let basic = try XCTUnwrap(LightroomLayout.panels(for: live).first { $0.id == "basic" })
        let group = try XCTUnwrap(basic.groups.first { $0.ids == [DenoiseWords.classicID] })
        XCTAssertEqual(group.title, "Denoise")
        XCTAssertEqual(group.key, LightroomLayout.classicDenoiseKey, "the old key, so a starred or moved group is kept")
        XCTAssertEqual(DenoiseWords.neural, "Neural Denoise")
        XCTAssertEqual(SuperDenoiseRowState.denoising(0.5).text, "Generating preview…")
        XCTAssertEqual(SuperDenoiseRowState.settingUp(nil).text, "Setting up Neural Denoise (one time)")
        let detail = try XCTUnwrap(LightroomLayout.panels(for: live).first { $0.id == "detail" })
        XCTAssertFalse(detail.ids.contains(DenoiseWords.classicID), "Classic Denoise stays in Basic")
    }

    func testAnEditThatStoredClassicDenoiseKeepsIt() {
        let saved = EditSettings(base: ["enhance.denoise": 40], baseProfile: "lc.color")
        XCTAssertEqual(saved.value(classic), 40, "a value in the sidecar is the photo's own, whatever the default")
        XCTAssertFalse(saved.isAtDefault(classic))
        XCTAssertEqual(EditSettings(base: [:], baseProfile: "lc.color").value(classic), 0)
    }

    // MARK: One at a time

    func testTickingNeuralTurnsClassicOffWithANote() async throws {
        let session = try await session()
        session.edit { $0.set(classic, to: 40) }
        XCTAssertNil(session.denoiseNote)
        session.setNeuralDenoise(SuperDenoiseSettings(on: true, amount: 60))
        XCTAssertTrue(session.superDenoise.on)
        XCTAssertEqual(session.edits.value(classic), 0)
        XCTAssertEqual(session.denoiseNote, "Classic Denoise turned off: one denoise at a time.")
        XCTAssertTrue(session.undo(), "Classic's turn-off is an undo step")
        XCTAssertEqual(session.edits.value(classic), 40)
    }

    func testTickingNeuralWithClassicAtZeroSaysNothing() async throws {
        let session = try await session()
        session.setNeuralDenoise(SuperDenoiseSettings(on: true, amount: 30))
        XCTAssertTrue(session.superDenoise.on)
        XCTAssertNil(session.denoiseNote)
        XCTAssertTrue(session.canUndo, "HIST2: Neural Denoise is an undo step of its own")
        XCTAssertEqual(session.edits.value(classic), 0, "nothing else was changed in the edits")
        session.setNeuralDenoise(SuperDenoiseSettings(on: true, amount: 70))
        XCTAssertNil(session.denoiseNote, "a new Amount is not a turn-on")
    }

    func testMovingClassicTurnsNeuralOffWithANote() async throws {
        let session = try await session()
        session.setNeuralDenoise(SuperDenoiseSettings(on: true, amount: 60))
        session.edit { $0.set(classic, to: 0) }
        session.classicDenoiseMoved()
        XCTAssertTrue(session.superDenoise.on, "Classic at 0 is off: Neural stays")
        session.edit(gesture: classic.id) { $0.set(classic, to: 25) }
        session.classicDenoiseMoved()
        XCTAssertFalse(session.superDenoise.on)
        XCTAssertEqual(session.superDenoise.amount, 60, "its Amount is kept for when it is ticked again")
        XCTAssertEqual(session.edits.value(classic), 25)
        XCTAssertEqual(session.denoiseNote, "Neural Denoise turned off: one denoise at a time.")
        session.endGesture()
        session.setNeuralDenoise(SuperDenoiseSettings(on: true, amount: 60))
        XCTAssertEqual(session.edits.value(classic), 0, "and back the other way")
        XCTAssertEqual(session.denoiseNote, "Classic Denoise turned off: one denoise at a time.")
    }

    // MARK: The loupe's badge

    func testTheBadge() {
        let off = SuperDenoiseSettings()
        let neural = SuperDenoiseSettings(on: true, amount: 60)
        XCTAssertNil(DenoiseBadge.text(neural: off, neuralState: .idle, classic: 0, classicShown: false))
        XCTAssertEqual(DenoiseBadge.text(neural: neural, neuralState: .denoising(0.2), classic: 0, classicShown: false), "Denoising…")
        XCTAssertEqual(DenoiseBadge.text(neural: neural, neuralState: .needsSetup, classic: 0, classicShown: false), "Denoising…")
        XCTAssertEqual(DenoiseBadge.text(neural: neural, neuralState: .ready, classic: 0, classicShown: false), "Neural Denoise 60")
        XCTAssertNil(DenoiseBadge.text(neural: neural, neuralState: .failed("no"), classic: 0, classicShown: false), "not shown: no badge")
        XCTAssertNil(DenoiseBadge.text(neural: SuperDenoiseSettings(on: true, amount: 0), neuralState: .ready, classic: 0, classicShown: false))
        XCTAssertEqual(DenoiseBadge.text(neural: off, neuralState: .idle, classic: 40, classicShown: false), "Denoising…")
        XCTAssertEqual(DenoiseBadge.text(neural: off, neuralState: .idle, classic: 40, classicShown: true), "Classic Denoise 40")
    }

    // MARK: The loupe shows Classic Denoise

    func testTheLoupesPictureShowsClassicDenoise() async throws {
        let sample = try RealSample.cr2()
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let live = try await engine.catalogue()
        let control = try XCTUnwrap(live[DenoiseWords.classicID])
        let opened = try await EditSession.open(raw, catalogue: live, environment: .embedded(engine, catalogue: live, idle: .seconds(600))) { true }
        let session = try XCTUnwrap(opened)
        let queue = EditRenderQueue.editor(for: raw, engine: engine)
        func picture() async throws -> Data {
            var job = EditRenderQueue.Job.of(session, drafts: false)
            job.fitEdge = 256
            let outcome = await queue.submit(job)
            guard case let .picture(image) = outcome else {
                XCTFail("no picture: \(outcome)")
                return Data()
            }
            return image.rgba
        }
        let plain = try await picture()
        session.edit { $0.set(control, to: 100) }
        let denoised = try await picture()
        XCTAssertEqual(plain.count, denoised.count)
        XCTAssertNotEqual(plain, denoised, "the loupe's picture is denoised, no longer the same as at 0")
        session.edit { $0.set(control, to: 0) }
        let back = try await picture()
        XCTAssertEqual(back, plain, "back at 0 it is the plain picture")
    }
}
