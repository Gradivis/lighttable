import XCTest
@testable import LightTableKit

final class EditPresetTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "EditPresetTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appending(path: name)) }

    private let one = #"{"format":"lightcraft.preset","version":1,"presets":[{"id":"warm","name":"Warm","group":"Looks","settings":{"light":{"exposure":0.5}}}]}"#

    func testAFolderOfPresetFilesGivesPresetsSortedByGroupThenName() throws {
        try write(one, "a.lcpreset")
        try write(#"[{"id":"b2","name":"Zed","settings":{}},{"id":"b1","name":"Alpha","group":"Looks","settings":{}}]"#, "b.LCPRESET")
        try write("not a preset", "notes.txt")
        try write(one, ".hidden.lcpreset")
        let listing = EditPresetLibrary.read(folder: folder)
        XCTAssertEqual(listing.presets.map(\.id), ["b1", "warm", "b2"], "Looks (Alpha, Warm) then the default group")
        XCTAssertEqual(listing.presets.last?.group, EditPresetLibrary.defaultGroup)
        XCTAssertEqual(listing.presets.first?.file.lastPathComponent, "b.LCPRESET")
        XCTAssertEqual(listing.problems, [])
    }

    func testABareObjectIsOnePreset() throws {
        try write(#"{"id":"solo","name":"Solo","settings":{}}"#, "solo.lcpreset")
        XCTAssertEqual(EditPresetLibrary.read(folder: folder).presets.map(\.id), ["solo"])
    }

    func testBrokenFilesAreListedWithAReasonAndTheRestStillLoad() throws {
        try write(one, "good.lcpreset")
        try write("{ nope", "bad.lcpreset")
        try write(#"{"format":"something.else","presets":[]}"#, "other.lcpreset")
        try write(#"{"presets":[{"name":"No id"},{"id":"x"}]}"#, "partial.lcpreset")
        let listing = EditPresetLibrary.read(folder: folder)
        XCTAssertEqual(listing.presets.map(\.id), ["warm"])
        XCTAssertEqual(Set(listing.problems.map(\.file)), ["bad.lcpreset", "other.lcpreset", "partial.lcpreset"])
        XCTAssertEqual(listing.problems.filter { $0.file == "partial.lcpreset" }.count, 2, "each unusable preset is named")
    }

    func testARepeatedIdKeepsTheFirstAndReportsTheRest() throws {
        try write(one, "a.lcpreset")
        try write(one, "b.lcpreset")
        let listing = EditPresetLibrary.read(folder: folder)
        XCTAssertEqual(listing.presets.count, 1)
        XCTAssertEqual(listing.presets.first?.file.lastPathComponent, "a.lcpreset")
        XCTAssertEqual(listing.problems.map(\.file), ["b.lcpreset"])
    }

    func testAMissingFolderIsAnEmptyListAndNothingIsWritten() {
        let missing = folder.appending(path: "nope")
        XCTAssertEqual(EditPresetLibrary.read(folder: missing), EditPresetListing())
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
    }

    func testThePresetFilesAreNeverChanged() throws {
        try write(one, "a.lcpreset")
        let before = try Data(contentsOf: folder.appending(path: "a.lcpreset"))
        _ = EditPresetLibrary.read(folder: folder)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "a.lcpreset")), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["a.lcpreset"])
    }

    // MARK: What a preset does to the edits

    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
        Control(id: "color.vibrance", label: "Vibrance", section: "color", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])

    func testOnlyTheControlsThePresetMovedChange() {
        let start = EditSettings(base: ["light.exposure": 1], overrides: ["color.vibrance": 30])
        // The CLI's answer: every control's value after the preset (exposure and contrast moved, vibrance is untouched).
        let result = start.applyingPreset(["light.exposure": 1.5, "light.contrast": 20, "color.vibrance": 30], in: catalogue)
        XCTAssertEqual(result.overrides, ["light.exposure": 1.5, "light.contrast": 20, "color.vibrance": 30])
        XCTAssertEqual(result.base, start.base)
    }

    func testAPresetThatEndsAtThePhotosOwnValueDropsTheEdit() {
        let start = EditSettings(base: ["light.exposure": 1], overrides: ["light.exposure": 2])
        XCTAssertEqual(start.applyingPreset(["light.exposure": 1], in: catalogue).overrides, [:])
    }

    func testAZeroAmountChangesNothing() {
        let start = EditSettings(overrides: ["light.contrast": 10])
        XCTAssertEqual(start.applyingPreset(["light.contrast": 10, "light.exposure": 0, "color.vibrance": 0], in: catalogue), start)
    }

    func testValuesAreHeldToTheirRangeAndUnknownControlsAreIgnored() {
        let result = EditSettings().applyingPreset(["light.contrast": 400, "nonsense.control": 1], in: catalogue)
        XCTAssertEqual(result.overrides, ["light.contrast": 100])
    }

    // MARK: SP-SAVE: a new preset is written whole, by rename, and never over another file

    func testANewPresetArrivesWholeAndLeavesNoTemporaryFile() throws {
        let file = try EditPresetWriter.write(name: "Warm", group: "Mine", settings: ["light": ["exposure": 0.5]], to: folder)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["Warm.lcpreset"], "no hidden temporary file is left")
        guard case let .success(presets, problems) = EditPresetLibrary.parse(try Data(contentsOf: file), file: file) else { return XCTFail("parses") }
        XCTAssertEqual(presets.map(\.name), ["Warm"])
        XCTAssertEqual(problems, [])
    }

    func testANameClashIsRefusedAndTheOtherFileIsUntouched() throws {
        try write(one, "Warm.lcpreset")
        let before = try Data(contentsOf: folder.appending(path: "Warm.lcpreset"))
        XCTAssertThrowsError(try EditPresetWriter.write(name: "Warm", group: "Mine", settings: [:], to: folder)) {
            XCTAssertEqual($0 as? EditPresetWriter.Failure, .exists(folder.appending(path: "Warm.lcpreset")))
        }
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Warm.lcpreset")), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["Warm.lcpreset"], "the temporary file is taken away again")
    }
}
