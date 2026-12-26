//
//  PresetsViewModeTests.swift
//  LightTableTests
//
//  PV1 (2026-11-30): the Presets box's Visual or List view is kept in preferences.json's `ui` map and survives a reread;
//  an unknown value reads as Visual and stays in the file; and both views group the presets by family, narrowed by the
//  family tab. Unique temporary folders only; nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class PresetsViewModeTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetsViewMode/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() { SaveNotice.shared.reset() }

    private var file: URL { folder.appending(path: PreferencesStore.fileName) }

    func testTheModesKeepTheirRawStrings() throws {
        XCTAssertEqual(PresetsViewMode.allCases, [.visual, .list])
        XCTAssertEqual(PresetsViewMode.visual.rawValue, "visual")
        XCTAssertEqual(PresetsViewMode.list.rawValue, "list")
        for mode in PresetsViewMode.allCases {
            let data = try JSONEncoder().encode([mode])
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"\(mode.rawValue)\"]")
            XCTAssertEqual(try JSONDecoder().decode([PresetsViewMode].self, from: data), [mode])
        }
    }

    func testTheModeIsVisualUntilChangedAndRoundTripsThroughTheFile() throws {
        let store = PreferencesStore(folder: folder)
        let ui = UISettings(store: store)
        XCTAssertEqual(ui.presetsViewMode, .visual, "the default")
        ui.presetsViewMode = .list
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).presetsViewMode, .list)
        let json = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual((json["ui"] as? [String: Any])?[UISettings.presetsViewModeKey] as? String, "list")
        ui.presetsViewMode = .visual
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).presetsViewMode, .visual)
    }

    func testAnUnknownModeReadsAsVisualAndStaysInTheFileBesideTheOtherSettings() throws {
        try Data(#"{"version":1,"ui":{"presetsViewMode":"filmstrip","tileSize":260}}"#.utf8).write(to: file)
        let store = PreferencesStore(folder: folder)
        let ui = UISettings(store: store)
        XCTAssertEqual(ui.presetsViewMode, .visual)
        ui.tileSize = 300
        let json = try XCTUnwrap(JSONFile.read(file))
        XCTAssertEqual((json["ui"] as? [String: Any])?[UISettings.presetsViewModeKey] as? String, "filmstrip", "left as it was")
        XCTAssertEqual(UISettings.kinds[UISettings.presetsViewModeKey].map { "\($0)" }, "text")
    }

    // MARK: Grouping by family

    private func preset(_ name: String, _ group: String) -> EditPreset {
        EditPreset(id: "\(group)/\(name)", name: name, group: group, file: URL(fileURLWithPath: "/presets/\(group).lcpreset"))
    }

    func testPresetsAreGroupedByFamilyThenNameWhateverOrderTheyCome() {
        let list = [preset("Warm", "Meadow"), preset("cool", "Fernhill"), preset("Amber", "Meadow"), preset("Bleach", "Fernhill"),
                    preset("Plain", EditPresetLibrary.defaultGroup)]
        let families = EditPresetPanel.families(list, filter: nil)
        XCTAssertEqual(families.map(\.name), ["Fernhill", "Meadow", EditPresetLibrary.defaultGroup].sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        })
        XCTAssertEqual(families.first { $0.name == "Fernhill" }?.presets.map(\.name), ["Bleach", "cool"])
        XCTAssertEqual(families.first { $0.name == "Meadow" }?.presets.map(\.name), ["Amber", "Warm"])
        XCTAssertEqual(families.flatMap(\.presets).count, list.count, "every preset under exactly one heading")
    }

    func testTheFamilyTabNarrowsToThatFamilyAndAnUnknownTabShowsThemAll() {
        let list = [preset("Warm", "Meadow"), preset("Bleach", "Fernhill")]
        XCTAssertEqual(EditPresetPanel.families(list, filter: "Meadow").map(\.name), ["Meadow"])
        XCTAssertEqual(EditPresetPanel.families(list, filter: "Gone").map(\.name), ["Fernhill", "Meadow"])
        XCTAssertEqual(EditPresetPanel.families([], filter: nil), [])
    }

    func testAFamilyFoldsAndUnfoldsWhileThePanelIsOpen() {
        let panel = EditPresetPanel(list: { EditPresetListing(presets: [], problems: []) })
        XCTAssertTrue(panel.collapsedFamilies.isEmpty)
        panel.toggleFamily("Meadow")
        XCTAssertEqual(panel.collapsedFamilies, ["Meadow"])
        panel.toggleFamily("Meadow")
        XCTAssertTrue(panel.collapsedFamilies.isEmpty)
    }

    /// BATCH3B: a family's presets sit further in than the family's name, at either nesting level.
    func testPresetsSitFurtherInThanTheirFamily() {
        for nested in [false, true] {
            let family = EditPresetPanel.familyIndent(nested: nested)
            XCTAssertGreaterThan(EditPresetPanel.presetIndent(nested: nested), family, "nested: \(nested)")
            XCTAssertGreaterThanOrEqual(EditPresetPanel.presetIndent(nested: nested), family + EditPresetPanel.familyNameInset)
        }
        XCTAssertEqual(EditPresetPanel.familyIndent(nested: false), 0, "a top-level family heading is not indented")
        XCTAssertGreaterThan(EditPresetPanel.familyIndent(nested: true), 0)
    }
}
