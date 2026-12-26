//
//  ClosedSessionTests.swift
//  LightTableTests
//
//  P0-FIX (2026-12-10): the loupe's edits of the photo on screen were closed under the panel, and from then on every
//  preset and paste on that photo was dropped as "the photo was closed". A `leave` that saved first closed a session the
//  same photo had been opened with again while the save ran; a panel left holding a closed session never opened it again.
//  Fake engine; photos are fake files in this run's own folder; nothing is deleted.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class ClosedSessionTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private let warm = EditPreset(id: "warm", name: "Warm", group: "Color", file: URL(fileURLWithPath: "/presets/a.lcpreset"))
    private let cool = EditPreset(id: "cool", name: "Cool", group: "Color", file: URL(fileURLWithPath: "/presets/a.lcpreset"))

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableClosedSession/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func photo(_ n: Int) throws -> URL {
        let raw = folder.appending(path: String(format: "IMG_%04d.CR3", n))
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        return raw
    }

    /// Holds the engine's preset answer until released, so a test can act while it is worked out.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var held = false, inside = false
        func hold() { lock.withLock { held = true } }
        func release() { lock.withLock { held = false } }
        var entered: Bool { lock.withLock { inside } }
        func pass() async {
            lock.withLock { inside = true }
            while lock.withLock({ held }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// FakeEditBridge (its saves can be held) with presets: Warm sets exposure 0.5, Cool -0.5, each scaled by the amount,
    /// after a short wait (and the gate).
    private func environment(_ bridge: FakeEditBridge, gate: Gate = Gate()) -> EditSession.Environment {
        var environment = bridge.environment
        environment.preset = { _, edits, _, id, amount in
            await gate.pass()
            try await Task.sleep(for: .milliseconds(20))
            var values = edits.overrides
            values["light.exposure"] = (id == "cool" ? -0.5 : 0.5) * Double(amount) / 100
            return .init(controls: values)
        }
        return environment
    }

    private func clip(contrast: Double) -> EditClipboard {
        EditClipboard(values: ["light.contrast": contrast], profile: nil, document: nil, superDenoise: nil,
                      groups: Set(EditCopyGroups.groups(for: catalogue).map(\.id)))
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<600 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func untilSaving(_ bridge: FakeEditBridge, calls: Int) async {
        await until { bridge.settingsCalls.count >= calls }
    }

    private func editor(_ sessions: EditSessions, _ bridge: FakeEditBridge, gate: Gate = Gate()) -> LoupeEditor {
        let (catalogue, env) = (catalogue, environment(bridge, gate: gate))
        return LoupeEditor(sessions: sessions,
                           context: LoupeEditor.Context(catalogue: { catalogue }, environment: { _ in env }, confirmLightroom: { true }),
                           presets: EditPresetPanel(list: { EditPresetListing() }),
                           preference: EditPanelPreference(load: { false }, save: { _ in }),
                           favouritesStore: FavouritesStore(load: { nil }, save: { _ in }, keepUnreadable: { _ in }),
                           panelOrderStore: PreferencesStore(folder: nil))
    }

    private func exposure(_ editor: LoupeEditor) -> Double? { editor.session?.edits.overrides["light.exposure"] }

    /// Saved: the panel's session is flushed and the fake engine was asked to save this exposure.
    private func saved(_ editor: LoupeEditor, _ bridge: FakeEditBridge, exposure: Double) async -> Bool {
        _ = await editor.session?.flush()
        return bridge.settingsCalls.contains { $0["light.exposure"] == exposure }
    }

    // MARK: EditSessions.leave and an open while it saved

    func testALeaveWhoseSaveEndsAfterThePhotoWasOpenedAgainKeepsItOpen() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo(1)
        let env = environment(bridge)
        let opened = try await sessions.open(raw, catalogue: catalogue, environment: env) { true }
        let first = try XCTUnwrap(opened)
        first.edit { $0.set(catalogue["light.contrast"]!, to: 10) }
        bridge.hold()
        let leaving = Task { await sessions.leave(raw) }
        await untilSaving(bridge, calls: 1)
        // The photo is opened again (a filmstrip copy, a batch, the loupe coming back) while the save on leaving is out.
        let reopened = try await sessions.open(raw, catalogue: catalogue, environment: env) { true }
        let again = try XCTUnwrap(reopened)
        XCTAssertTrue(again === first, "the kept one is handed out")
        bridge.release()
        _ = await leaving.value
        XCTAssertTrue(sessions.session(for: raw) === again, "the session in use is never let go under it")
        let landed = try await again.applyPreset(warm, amount: 100)
        XCTAssertTrue(landed, "a preset lands")
        let pasted = try await again.paste(clip(contrast: 40))
        XCTAssertTrue(pasted, "and a paste lands, not dropped as closed (\(again.lastPasteDrop ?? "-"))")
        XCTAssertEqual(again.edits.overrides["light.contrast"], 40)
    }

    func testALeaveWithNoOneOpeningItAgainStillLetsItGo() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo(1)
        let opened = try await sessions.open(raw, catalogue: catalogue, environment: environment(bridge)) { true }
        let first = try XCTUnwrap(opened)
        first.edit { $0.set(catalogue["light.contrast"]!, to: 10) }
        let free = await sessions.leave(raw)
        XCTAssertTrue(free)
        XCTAssertNil(sessions.session(for: raw), "saved and let go, as before")
        XCTAssertEqual(bridge.settingsCalls.last?["light.contrast"], 10)
    }

    // MARK: The panel holding a closed session (the loupe stayed on the photo after a step saved it)

    func testAPresetClickedAfterAStepClosedThePhotoUnderThePanelLandsAndIsSaved() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo(1)
        let editor = editor(sessions, bridge)
        await editor.open(raw)
        let shown = try XCTUnwrap(editor.session)
        let free = await editor.step(from: raw)
        XCTAssertTrue(free)
        editor.presets.click(warm, session: shown)
        await until { exposure(editor) == 0.5 }
        await editor.presets.settle()
        XCTAssertEqual(exposure(editor), 0.5, "not dropped as closed")
        XCTAssertFalse(editor.session === shown, "made on the photo opened again")
        let isSaved = await saved(editor, bridge, exposure: 0.5)
        XCTAssertTrue(isSaved)
    }

    func testAPresetWhoseAnswerCameBackAfterAStepClosedThePhotoIsMadeAgainAndLands() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge(), gate = Gate()
        let raw = try photo(1)
        let editor = editor(sessions, bridge, gate: gate)
        await editor.open(raw)
        let shown = try XCTUnwrap(editor.session)
        gate.hold()
        editor.presets.click(warm, session: shown)
        await until { gate.entered }
        let free = await editor.step(from: raw)
        XCTAssertTrue(free)
        gate.release()
        await until { exposure(editor) == 0.5 }
        await editor.presets.settle()
        XCTAssertEqual(exposure(editor), 0.5, "the answer came back to a closed photo: made again, not dropped")
        let isSaved = await saved(editor, bridge, exposure: 0.5)
        XCTAssertTrue(isSaved)
    }

    func testAPresetClickedWhileALeaveIsClosingThePhotoLandsAndIsSaved() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo(1)
        let editor = editor(sessions, bridge)
        await editor.open(raw)
        let shown = try XCTUnwrap(editor.session)
        let stepping = Task { await editor.step(from: raw) }
        await until { sessions.session(for: raw) == nil }
        editor.presets.click(warm, session: shown)
        _ = await stepping.value
        await until { exposure(editor) == 0.5 }
        await editor.presets.settle()
        XCTAssertEqual(exposure(editor), 0.5, "never into a session being closed, where it would not be saved")
        let isSaved = await saved(editor, bridge, exposure: 0.5)
        XCTAssertTrue(isSaved)
    }

    func testASliderEditOnTheClosedSessionLandsOnThePhotoOpenedAgainAndIsSaved() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let raw = try photo(1)
        let editor = editor(sessions, bridge)
        await editor.open(raw)
        let shown = try XCTUnwrap(editor.session)
        let free = await editor.step(from: raw)
        XCTAssertTrue(free)
        // The slider still drawn over the closed session moves (before the loupe's watch has opened the photo again).
        shown.edit { $0.set(catalogue["light.contrast"]!, to: 22) }
        await until { editor.session.map { $0 !== shown && $0.edits.overrides["light.contrast"] == 22 } ?? false }
        XCTAssertFalse(editor.session === shown, "the photo was opened again")
        XCTAssertEqual(editor.session?.edits.overrides["light.contrast"], 22, "the edit landed there")
        _ = await editor.session?.flush()
        XCTAssertTrue(bridge.settingsCalls.contains { $0["light.contrast"] == 22 }, "and was saved")
    }

    // MARK: Stepping through photos and back

    /// A regression guard: it passes on the code before P0-FIX too (each `follow` attaches the photo again).
    func testSteppingThroughSevenPhotosAndBackEveryPresetAndPasteLands() async throws {
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let photos = try (1...7).map(photo)
        let editor = editor(sessions, bridge)
        await editor.open(photos[0])
        let route = Array(photos.indices) + photos.indices.reversed().dropFirst()
        for (step, index) in route.enumerated() {
            let file = photos[index]
            if editor.original != file, let from = editor.original {
                if step.isMultiple(of: 2) {
                    // The save on leaving is held, and the loupe comes back to the photo before it ends.
                    editor.session?.edit { $0.set(catalogue["light.contrast"]!, to: Double(step)) }
                    bridge.hold()
                    let leaving = Task { await editor.step(from: from) }
                    await untilSaving(bridge, calls: bridge.settingsCalls.count + 1)
                    await editor.follow(from)
                    bridge.release()
                    _ = await leaving.value
                }
                let free = await editor.step(from: from)
                XCTAssertTrue(free)
                await editor.follow(file)
            }
            let session = try XCTUnwrap(editor.session, "step \(step)")
            let preset = step.isMultiple(of: 2) ? warm : cool
            let wanted = step.isMultiple(of: 2) ? 0.5 : -0.5
            editor.presets.click(preset, session: session)
            await until { exposure(editor) == wanted }
            await editor.presets.settle()
            XCTAssertEqual(exposure(editor), wanted, "step \(step) on \(file.lastPathComponent): the preset landed")
            let live = try XCTUnwrap(editor.session)
            let pasted = try await live.paste(clip(contrast: Double(30 + step)))
            XCTAssertTrue(pasted, "step \(step) on \(file.lastPathComponent): the paste landed (\(live.lastPasteDrop ?? "-"))")
        }
    }
}
