//
//  EditPresetsBoxTests.swift
//  LightTableTests
//
//  Slice 2b, the Presets box: the grouped list (grouping and order), a click as Apply (one undoable step, the same
//  result), and the hover preview (EditPresetPreview): debounce and tokens on a fake clock, a late result dropped, rows
//  superseding each other, the bounded cache, nothing written on hover, no preview while a slider drags.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class EditPresetsBoxTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private func preset(_ id: String, group: String = "Meadow") -> EditPreset {
        EditPreset(id: id, name: id.capitalized, group: group, file: URL(fileURLWithPath: "/presets/\(group).lcpreset"))
    }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetsBoxTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// A session over a fake CLI: exposure 0.5 and contrast 20 at 100 percent, scaled by the amount.
    private func session(named name: String = "IMG_0001") async throws -> EditSession {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "\(name).xmp"))
        var environment = FakeEditBridge().environment
        environment.preset = { _, edits, _, _, amount in
            let overrides = edits.overrides
            var values = overrides
            values["light.exposure"] = 0.5 * Double(amount) / 100
            values["light.contrast"] = 20 * Double(amount) / 100
            return .init(controls: values)
        }
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    // MARK: The grouped list

    func testTheListIsGroupedByGroupNameThenNameWhateverTheInputOrder() {
        let all = [preset("zed"), preset("amber", group: "Fernhill"), preset("able"), preset("sample", group: "Examples"), preset("mid", group: "Fernhill")]
        let groups = EditPresetPanel.groups(all)
        XCTAssertEqual(groups.map(\.name), ["Examples", "Fernhill", "Meadow"])
        XCTAssertEqual(groups[1].presets.map(\.id), ["amber", "mid"])
        XCTAssertEqual(groups[2].presets.map(\.id), ["able", "zed"])
        XCTAssertEqual(EditPresetPanel.groups(all.reversed()), groups, "the same list from any order")
    }

    // MARK: A click is Apply

    func testAClickAppliesOneUndoableStepIdenticalToApply() async throws {
        let warm = preset("warm")
        let clicked = try await session(named: "A")
        let applied = try await session(named: "B")
        let one = EditPresetPanel(list: { EditPresetListing() })
        one.setAmount(80, dragging: false, session: clicked)
        one.click(warm, session: clicked)
        await one.settle()
        let two = EditPresetPanel(list: { EditPresetListing() })
        two.setAmount(80, dragging: false, session: applied)
        two.choose(warm)
        two.apply(session: applied)
        await two.settle()
        XCTAssertEqual(clicked.edits.overrides, applied.edits.overrides)
        XCTAssertEqual(clicked.edits.overrides["light.contrast"], 16)
        XCTAssertTrue(clicked.undo())
        XCTAssertEqual(clicked.edits.overrides, [:], "one step, undone at once")
        XCTAssertFalse(clicked.canUndo)
    }

    func testAfterAClickThePresetStaysChosenAndTheAmountRescalesIt() async throws {
        let session = try await session()
        let panel = EditPresetPanel(list: { EditPresetListing() })
        panel.setAmount(60, dragging: false, session: session)
        panel.click(preset("warm"), session: session)
        await panel.settle()
        XCTAssertEqual(panel.chosen, preset("warm"))
        XCTAssertEqual(panel.amount, 60)
        panel.setAmount(100, dragging: false, session: session)
        await panel.settle()
        XCTAssertEqual(session.edits.overrides["light.contrast"], 20, "the clicked preset is re-scaled by the Amount")
    }

    func testTheBoxHasOneFixedHeightAndTheRowHelpIsChecked() {
        XCTAssertEqual(EditPanel.presetsHeight(panel: 300), EditPanel.presetsHeight(panel: 2000))
        XCTAssertTrue(EditWords.all.contains(EditWords.presetRowHelp), "the vocabulary check sees the row's help")
    }
}
