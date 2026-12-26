//
//  EditModelTests.swift
//  LightTableKitTests
//
//  S3a step 1: the control catalogue (a snapshot of LightCraft 0.22.0's engine, plus a contract test against the live CLI),
//  EditSettings and EditHistory.
//

import XCTest
@testable import LightTableKit

final class EditModelTests: XCTestCase {
    /// The LightCraft release the snapshot was taken from (the engine LightTable links).
    private static let snapshotVersion = "0.22.0"

    private func snapshot() throws -> ControlCatalogue {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "controls-\(Self.snapshotVersion)", withExtension: "json", subdirectory: "Fixtures"))
        return try ControlCatalogue.decode(Data(contentsOf: url))
    }

    // MARK: Catalogue

    func testTheSnapshotHolds126ControlsInTheCLIsSections() throws {
        let catalogue = try snapshot()
        XCTAssertEqual(catalogue.controls.count, 126)
        XCTAssertEqual(Set(catalogue.sections).count, 15)
        XCTAssertEqual(catalogue.sections.first, "profile")
        XCTAssertEqual(catalogue.controls(in: "light").count, 13)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        XCTAssertEqual([exposure.min, exposure.max, exposure.defaultValue, exposure.step], [-5, 5, 0, 0.01])
        XCTAssertEqual(exposure.decimals, 2)
        XCTAssertEqual(exposure.track, "centered")
    }

    func testControlValuesAreHeldToRangeAndDecimalsAndWrittenForTheCLI() throws {
        let exposure = try XCTUnwrap(try snapshot()["light.exposure"])
        XCTAssertEqual(exposure.clamped(9), 5)
        XCTAssertEqual(exposure.clamped(-9), -5)
        XCTAssertEqual(exposure.clamped(0.123456), 0.12)
        XCTAssertEqual(exposure.text(0.5), "0.50")
        let temp = try XCTUnwrap(try snapshot()["wb.temp"])
        XCTAssertEqual(temp.text(5200.4), "5200")
    }

    func testDifferenceNamesMissingChangedAndAddedControls() throws {
        let catalogue = try snapshot()
        var live = catalogue.controls
        let dropped = live.removeFirst()
        live[0].max += 1
        live.append(Control(id: "new.control", label: "New", section: "light", min: 0, max: 1, defaultValue: 0, step: 1, decimals: 0, track: "plain"))
        let difference = catalogue.difference(from: ControlCatalogue(live))
        XCTAssertEqual(difference.missing, [dropped.id])
        XCTAssertEqual(difference.changed, [live[0].id])
        XCTAssertEqual(difference.added, ["new.control"])
        XCTAssertFalse(difference.isCompatible)
        XCTAssertTrue(catalogue.difference(from: catalogue).isCompatible)
    }

    /// The contract: the CLI on this machine still lists every snapshot control with the same range. Read only (it
    /// opens no photo). Skipped where lightcraft-cli is not installed. Additions are reported, not failures.
    func testTheLiveCLIStillListsEverySnapshotControlWithTheSameRange() throws {
        let cli = "/opt/homebrew/bin/lightcraft-cli"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli), "lightcraft-cli is not installed here")
        // Only a CLI of the snapshot's own release is the contract: an older one lacks what its release added.
        let version = Process()
        version.executableURL = URL(fileURLWithPath: cli)
        version.arguments = ["--version"]
        let versionPipe = Pipe()
        version.standardOutput = versionPipe
        version.standardError = FileHandle.nullDevice
        try version.run()
        let said = String(decoding: versionPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        version.waitUntilExit()
        try XCTSkipUnless(said.trimmingCharacters(in: .whitespacesAndNewlines) == "lightcraft-cli \(Self.snapshotVersion)",
                          "lightcraft-cli here is \(said.trimmingCharacters(in: .whitespacesAndNewlines)), the snapshot is \(Self.snapshotVersion)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["controls", "--json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let difference = try snapshot().difference(from: ControlCatalogue.decode(data))
        XCTAssertEqual(difference.missing, [], "controls removed by a LightCraft release")
        XCTAssertEqual(difference.changed, [], "controls whose range, default or decimals moved")
        if !difference.added.isEmpty { print("note: lightcraft-cli lists controls not in the snapshot: \(difference.added)") }
    }

    // MARK: EditSettings

    func testSettingAControlStoresOnlyWhatDiffersFromThePhotosOwnValue() throws {
        let catalogue = try snapshot()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        var edits = EditSettings(base: ["light.exposure": 0.3])
        XCTAssertEqual(edits.value(exposure), 0.3)
        XCTAssertTrue(edits.set(exposure, to: 0.8))
        XCTAssertEqual(edits.overrides, ["light.exposure": 0.8])
        XCTAssertEqual(edits.value(exposure), 0.8)
        XCTAssertFalse(edits.set(exposure, to: 0.8), "no change")
        XCTAssertTrue(edits.set(exposure, to: 0.3), "back to the photo's own value")
        XCTAssertTrue(edits.isEmpty)
        let contrast = try XCTUnwrap(catalogue["light.contrast"])
        XCTAssertEqual(EditSettings().value(contrast), 0, "an unedited photo shows the default")
    }

    func testResetAControlOrASectionGoesBackToThePhotosOwnValues() throws {
        let catalogue = try snapshot()
        let (exposure, contrast, vibrance) = try (XCTUnwrap(catalogue["light.exposure"]), XCTUnwrap(catalogue["light.contrast"]), XCTUnwrap(catalogue["color.vibrance"]))
        var edits = EditSettings()
        edits.set(exposure, to: 1)
        edits.set(contrast, to: 20)
        edits.set(vibrance, to: 30)
        XCTAssertTrue(edits.reset(exposure))
        XCTAssertFalse(edits.reset(exposure))
        XCTAssertTrue(edits.reset(section: "light", in: catalogue))
        XCTAssertEqual(edits.overrides, ["color.vibrance": 30])
        XCTAssertFalse(edits.reset(section: "light", in: catalogue))
    }

    func testResetToDefaultGoesToTheControlsDefaultAndUndoBringsTheOldValueBack() throws {
        let catalogue = try snapshot()
        let (exposure, temp) = try (XCTUnwrap(catalogue["light.exposure"]), XCTUnwrap(catalogue["wb.temp"]))
        var edits = EditSettings(base: ["light.exposure": 0.3, "wb.temp": 5000])
        XCTAssertFalse(edits.isAtDefault(exposure))
        var history = EditHistory(edits)
        XCTAssertTrue(history.apply { $0.resetToDefault(exposure) })
        XCTAssertEqual(history.current.value(exposure), exposure.defaultValue, "not the photo's own 0.3")
        XCTAssertTrue(history.current.isAtDefault(exposure))
        XCTAssertEqual(history.current.overrides[exposure.id], exposure.defaultValue, "kept as an edit against the photo's own value")
        XCTAssertFalse(history.apply { $0.resetToDefault(exposure) }, "already at the default: no step")
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.value(exposure), 0.3, "undo brings the old value back")
        // A control already at its default, and one edited away from it with no photo value, behave as before.
        edits = EditSettings()
        edits.set(temp, to: temp.defaultValue + 100)
        XCTAssertTrue(edits.resetToDefault(temp))
        XCTAssertTrue(edits.isEmpty)
    }

    func testResetToDefaultByIdsTakesEveryNamedControlToItsDefault() throws {
        let catalogue = try snapshot()
        let (exposure, vibrance) = try (XCTUnwrap(catalogue["light.exposure"]), XCTUnwrap(catalogue["color.vibrance"]))
        var edits = EditSettings(base: ["light.exposure": 0.3])
        edits.set(vibrance, to: 30)
        XCTAssertTrue(edits.resetToDefault(ids: ["light.exposure", "color.vibrance", "no.such.control"], in: catalogue))
        XCTAssertEqual(edits.value(exposure), exposure.defaultValue)
        XCTAssertEqual(edits.value(vibrance), vibrance.defaultValue)
        XCTAssertFalse(edits.resetToDefault(ids: ["light.exposure", "color.vibrance"], in: catalogue), "nothing left to reset")
    }

    func testResetByIdsGoesBackForTheNamedControlsOnly() throws {
        let catalogue = try snapshot()
        let (exposure, temp, vibrance) = try (XCTUnwrap(catalogue["light.exposure"]), XCTUnwrap(catalogue["wb.temp"]), XCTUnwrap(catalogue["color.vibrance"]))
        var edits = EditSettings(base: ["wb.temp": 5000])
        edits.set(exposure, to: 1)
        edits.set(temp, to: 6000)
        edits.set(vibrance, to: 30)
        XCTAssertTrue(edits.reset(ids: ["light.exposure", "wb.temp", "no.such.control"]), "across catalogue sections")
        XCTAssertEqual(edits.overrides, ["color.vibrance": 30])
        XCTAssertEqual(edits.value(temp), 5000, "back to the photo's own value, not the default")
        XCTAssertFalse(edits.reset(ids: ["light.exposure"]), "nothing left to reset")
        XCTAssertFalse(edits.reset(ids: [String]()))
        var history = EditHistory(edits)
        XCTAssertTrue(history.apply { $0.reset(ids: ["color.vibrance"]) })
        XCTAssertTrue(history.current.isEmpty)
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.overrides, ["color.vibrance": 30])
    }

    func testCLIArgumentsAreSortedAndFormattedByTheControlsDecimals() throws {
        let catalogue = try snapshot()
        var edits = EditSettings()
        edits.set(try XCTUnwrap(catalogue["light.exposure"]), to: 0.5)
        edits.set(try XCTUnwrap(catalogue["color.vibrance"]), to: 20)
        XCTAssertEqual(edits.cliArguments(in: catalogue), ["--set", "color.vibrance=20", "--set", "light.exposure=0.50"])
        XCTAssertEqual(EditSettings().cliArguments(in: catalogue), [])
    }

    func testMergeLaysTheOthersEditsOverAndIgnoresUnknownControls() throws {
        let catalogue = try snapshot()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        var mine = EditSettings()
        mine.set(exposure, to: 1)
        mine.merge(EditSettings(overrides: ["light.exposure": 2, "no.such.control": 3]), in: catalogue)
        XCTAssertEqual(mine.overrides, ["light.exposure": 2])
    }

    // MARK: History

    func testADragIsOneUndoStep() throws {
        let exposure = try XCTUnwrap(try snapshot()["light.exposure"])
        var history = EditHistory()
        for value in [0.1, 0.4, 0.9] { history.apply(gesture: "light.exposure") { $0.set(exposure, to: value) } }
        history.endGesture()
        XCTAssertEqual(history.current.value(exposure), 0.9)
        XCTAssertTrue(history.undo())
        XCTAssertTrue(history.current.isEmpty, "the whole drag is undone at once")
        XCTAssertFalse(history.undo())
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current.value(exposure), 0.9)
        XCTAssertFalse(history.redo())
    }

    func testADragThatEndsWhereItStartedLeavesNoStep() throws {
        let exposure = try XCTUnwrap(try snapshot()["light.exposure"])
        var history = EditHistory()
        history.apply(gesture: "light.exposure") { $0.set(exposure, to: 0.5) }
        history.apply(gesture: "light.exposure") { $0.set(exposure, to: 0) }
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.current.isEmpty)
    }

    func testAnotherControlOrAnEndedGestureStartsANewStepAndANewEditClearsRedo() throws {
        let catalogue = try snapshot()
        let (exposure, contrast) = try (XCTUnwrap(catalogue["light.exposure"]), XCTUnwrap(catalogue["light.contrast"]))
        var history = EditHistory()
        history.apply(gesture: "light.exposure") { $0.set(exposure, to: 0.5) }
        history.apply(gesture: "light.contrast") { $0.set(contrast, to: 10) }
        history.endGesture()
        history.apply(gesture: "light.contrast") { $0.set(contrast, to: 20) }
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.overrides["light.contrast"], 10)
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.overrides["light.exposure"], 0.5)
        XCTAssertNil(history.current.overrides["light.contrast"])
        XCTAssertTrue(history.canRedo)
        history.apply { $0.set(contrast, to: 5) }
        XCTAssertFalse(history.canRedo, "a new edit drops redo")
    }

    func testResetsAreUndoableSteps() throws {
        let catalogue = try snapshot()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        var history = EditHistory()
        history.apply { $0.set(exposure, to: 1) }
        XCTAssertTrue(history.apply { $0.reset(section: "light", in: catalogue) })
        XCTAssertTrue(history.current.isEmpty)
        history.undo()
        XCTAssertEqual(history.current.value(exposure), 1)
        XCTAssertFalse(history.apply { $0.reset(section: "color", in: catalogue) }, "nothing to reset, no step")
    }

    // MARK: Profile picker

    func testAProfilePickIsOneStepUndoneAndRedoneAndTheOwnProfileDropsTheEdit() throws {
        var history = EditHistory(EditSettings(baseProfile: "lc.film.warm-print"))
        XCTAssertEqual(history.current.profile, "lc.film.warm-print")
        XCTAssertTrue(history.current.isEmpty)
        XCTAssertTrue(history.apply { $0.setProfile("lc.mono") })
        XCTAssertEqual(history.current.profile, "lc.mono")
        XCTAssertFalse(history.current.isEmpty)
        XCTAssertFalse(history.apply { $0.setProfile("lc.mono") }, "the same pick is no step")
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current.profile, "lc.film.warm-print")
        XCTAssertFalse(history.canUndo, "one pick is one step")
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current.profile, "lc.mono")
        XCTAssertTrue(history.apply { $0.setProfile("lc.film.warm-print") })
        XCTAssertNil(history.current.profileEdit, "back to the photo's own profile is no edit")
        XCTAssertTrue(history.current.isEmpty)
    }

    func testTheProfileGoesBeforeTheNumericSetsAndOnlyWhenPicked() throws {
        let catalogue = try snapshot()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let amount = try XCTUnwrap(catalogue["profile.amount"])
        var edits = EditSettings()
        edits.set(exposure, to: 0.5)
        XCTAssertEqual(edits.cliArguments(in: catalogue), ["--set", "light.exposure=0.50"], "an unpicked profile adds nothing: as before")
        edits.setProfile("lc.vivid")
        edits.set(amount, to: 60)
        XCTAssertEqual(edits.cliArguments(in: catalogue), ["--profile", "lc.vivid", "--set", "light.exposure=0.50", "--set", "profile.amount=60"])
        var other = edits
        other.setProfile("lc.mono")
        XCTAssertNotEqual(edits.cliArguments(in: catalogue), other.cliArguments(in: catalogue), "the render key differs by profile id")
    }

    func testAnUnknownBaseProfileIsNeverNamedAndCannotBePicked() throws {
        // S-A follow-up: the photo's profile could not be read. Nothing can be picked, so nothing is ever sent for it.
        let catalogue = try snapshot()
        var edits = EditSettings(baseProfile: EditSettings.unknownProfile)
        XCTAssertFalse(edits.baseProfileKnown)
        XCTAssertEqual(edits.cliArguments(in: catalogue, forcingProfile: true), [], "no assumed profile is forced")
        XCTAssertFalse(edits.setProfile(EditSettings.defaultProfile), "not even lc.color: a saved pick could never be undone to the photo's own")
        XCTAssertFalse(edits.setProfile("lc.mono"))
        XCTAssertFalse(edits.setProfile(EditSettings.unknownProfile))
        XCTAssertEqual(edits.cliArguments(in: catalogue, forcingProfile: true), [])
        XCTAssertEqual(edits.profile, EditSettings.unknownProfile)
        XCTAssertNil(EditSettings(baseProfile: "lc.mono", profileEdit: EditSettings.unknownProfile).profileEdit)
        XCTAssertTrue(EditSettings(baseProfile: "lc.mono").baseProfileKnown)
    }

    func testAPickSurvivesRebasingAndMerging() throws {
        let catalogue = try snapshot()
        var edits = EditSettings(baseProfile: "lc.color")
        edits.setProfile("lc.mono")
        XCTAssertEqual(edits.rebased(onto: [:], profile: "lc.vivid", in: catalogue).profile, "lc.mono")
        XCTAssertNil(edits.rebased(onto: [:], profile: "lc.mono", in: catalogue).profileEdit, "now the photo's own")
        var base = EditSettings()
        base.merge(edits, in: catalogue)
        XCTAssertEqual(base.profile, "lc.mono")
    }

    func testProfileChoicesKeepTheEnginesOrderAndGroups() {
        let list: [[String: Any]] = [["id": "lc.color", "name": "Color", "group": "Basic"], ["id": "lc.film.a", "name": "A", "group": "Film"],
                                     ["id": "lc.mono", "name": "Monochrome", "group": "Basic"], ["name": "no id"], ["id": "x"]]
        let choices = ProfileChoice.decode(list)
        XCTAssertEqual(choices.map(\.id), ["lc.color", "lc.film.a", "lc.mono", "x"])
        XCTAssertEqual(choices.last?.name, "x")
        XCTAssertEqual(choices.last?.group, "Other")
        let groups = ProfileChoice.grouped(choices)
        XCTAssertEqual(groups.map(\.group), ["Basic", "Film", "Other"])
        XCTAssertEqual(groups[0].choices.map(\.id), ["lc.color", "lc.mono"])
    }
}
