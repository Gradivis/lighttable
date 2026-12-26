//
//  EditPresetRemoveTests.swift
//  LightTableTests
//
//  LRPRESET-REMOVE (2026-12-18): deleting brought-in Presets from the Presets panel, a whole family or one Preset, as
//  The user would after a big Lightroom bring-in. From the panel's side: a fixture Presets folder in this run's own
//  temporary folder, a stand-in Trash beside it (nothing is deleted by a test: "the Trash" is a folder here) and the
//  real RecordMirror copying to a stand-in iCloud Recipes folder. Nothing touches the real Presets folder or iCloud.
//

import LightTableKit
import XCTest

@MainActor
final class EditPresetRemoveTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var home: URL!
    private var presets: URL!
    private var recipes: URL!
    private var trash: URL!
    private let cinematic = "Lightroom/Style: Cinematic"
    private let builtIn: Set<String> = ["Example Brighter.lcpreset"]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "lt-presetremove-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = root.appending(path: "AppSupport/LightTable", directoryHint: .isDirectory)
        presets = home.appending(path: "Presets", directoryHint: .isDirectory)
        recipes = root.appending(path: "iCloud Drive/Photos/LightTable/Recipes", directoryHint: .isDirectory)
        trash = root.appending(path: "Trash", directoryHint: .isDirectory)
        for folder in [presets, recipes, trash] { try fm.createDirectory(at: folder!, withIntermediateDirectories: true) }

        try write("Cinematic A", [("lr.cine.a", "Teal", cinematic)])
        try write("Cinematic B", [("lr.cine.b", "Amber", cinematic)])
        try write("Pack", [("lr.cine.c", "Night", cinematic), ("lr.bw.a", "Silver", "Lightroom/B&W")])
        try write("Mine", [("user.mine", "Warm", "Mine")])
        try write("Example Brighter", [("example.brighter", "Brighter", "Examples")])
    }

    override func tearDown() {
        RecordMirror.current = nil
        RecordStore.current = nil
        super.tearDown()
    }

    // MARK: Helpers

    private func write(_ name: String, _ entries: [(id: String, name: String, group: String)]) throws {
        let list = entries.map { ["id": $0.id, "name": $0.name, "group": $0.group, "settings": ["exposure": 0.1]] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: ["format": "lightcraft.preset", "version": 1, "presets": list], options: [.sortedKeys])
        try data.write(to: presets.appending(path: "\(name).lcpreset"))
    }

    private func panel() -> EditPresetPanel {
        let folder = presets!
        let bin = trash!
        return EditPresetPanel(list: { EditPresetLibrary.read(folder: folder) }, builtIn: builtIn,
                               trash: { url in try FileManager.default.moveItem(at: url, to: bin.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")) })
    }

    private func mirror() throws -> RecordMirror {
        let store = try RecordStore(root: home.appending(path: "Records", directoryHint: .isDirectory))
        let mirror = RecordMirror(store: store, home: home, iCloudFolder: recipes.deletingLastPathComponent(),
                                  iCloudDrive: root.appending(path: "iCloud Drive", directoryHint: .isDirectory),
                                  debounce: 3600, presets: presets, bundledPresetNames: builtIn)
        RecordMirror.current = mirror
        return mirror
    }

    private func names(_ folder: URL) throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }) }

    private func ids(_ file: URL) throws -> [String] {
        guard case let .success(found, _) = EditPresetLibrary.parse(try Data(contentsOf: file), file: file) else { return [] }
        return found.map(\.id).sorted()
    }

    // MARK: The caller's view

    func testDeletingAFamilyTrashesItsPresetsAndASyncNeverBringsThemBack() async throws {
        let mirror = try mirror()
        mirror.reconcile()
        XCTAssertTrue(try names(recipes).isSuperset(of: ["Cinematic A.lcpreset", "Cinematic B.lcpreset", "Pack.lcpreset"]))

        let panel = panel()
        await panel.refresh()
        let plan = try XCTUnwrap(panel.deletion([.family(cinematic)]))
        XCTAssertEqual(plan.presets.map(\.id).sorted(), ["lr.cine.a", "lr.cine.b", "lr.cine.c"])
        XCTAssertEqual(DeletePresetWords.title(plan), "Delete 3 Presets?")
        XCTAssertTrue(DeletePresetWords.message(plan).contains("\u{201C}Style: Cinematic\u{201D}"), DeletePresetWords.message(plan))

        let deleted = await panel.delete(plan)
        XCTAssertTrue(deleted)
        XCTAssertNil(panel.note, "no warning after a clean delete")

        // The Presets folder: two whole files gone; the pack keeps its other preset, written in place.
        XCTAssertEqual(try names(presets), ["Pack.lcpreset", "Mine.lcpreset", "Example Brighter.lcpreset"])
        XCTAssertEqual(try ids(presets.appending(path: "Pack.lcpreset")), ["lr.bw.a"])
        XCTAssertFalse(panel.groups.contains { $0.name == cinematic })
        // Everything that went is in the Trash, the pack as it was before (all three presets back if put back).
        let bin = try fm.contentsOfDirectory(atPath: trash.path)
        XCTAssertEqual(bin.count, 3, "\(bin)")
        XCTAssertTrue(bin.contains { $0.hasSuffix("-Cinematic A.lcpreset") })
        XCTAssertTrue(bin.contains { $0.hasSuffix("-Cinematic B.lcpreset") })
        let before = try XCTUnwrap(bin.first { $0.contains("Pack") })
        XCTAssertEqual(try ids(trash.appending(path: before)), ["lr.bw.a", "lr.cine.c"])

        // The mirror carries the delete through and a later pass never puts them back.
        XCTAssertTrue(mirror.flush())
        mirror.reconcile()
        mirror.reconcile()
        let cloud = try names(recipes)
        XCTAssertFalse(cloud.contains("Cinematic A.lcpreset"))
        XCTAssertFalse(cloud.contains("Cinematic B.lcpreset"))
        XCTAssertEqual(try ids(recipes.appending(path: "Pack.lcpreset")), ["lr.bw.a"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: recipes.appending(path: ".removed").path).count, 2, "set aside, never deleted")
        XCTAssertFalse(EditPresetLibrary.read(folder: presets).presets.contains { $0.group == cinematic })
    }

    func testBuiltInPresetsAreNeverDeleted() async throws {
        let panel = panel()
        await panel.refresh()
        let example = try XCTUnwrap(panel.listing?.presets.first { $0.id == "example.brighter" })
        XCTAssertTrue(panel.isBuiltIn(example))
        XCTAssertNil(panel.deletion([.preset(example.id)]), "nothing to delete")
        XCTAssertNil(panel.deletion([.family("Examples")]))
        XCTAssertFalse(panel.canDelete(family: "Examples"))
        XCTAssertTrue(panel.canDelete(family: "Mine"))

        // Asked alongside others, the built-in one stays and the question says so.
        let plan = try XCTUnwrap(panel.deletion([.family("Examples"), .family("Mine")]))
        XCTAssertEqual(plan.presets.map(\.id), ["user.mine"])
        XCTAssertEqual(plan.keptBuiltIn, 1)
        XCTAssertTrue(DeletePresetWords.message(plan).contains("built-in"), DeletePresetWords.message(plan))
        let deleted = await panel.delete(plan)
        XCTAssertTrue(deleted)
        XCTAssertTrue(fm.fileExists(atPath: presets.appending(path: "Example Brighter.lcpreset").path))
        XCTAssertFalse(fm.fileExists(atPath: presets.appending(path: "Mine.lcpreset").path))
    }

    func testAParentHeadingTakesEveryFamilyUnderItAndAWholePackGoesAsOneFile() async throws {
        let panel = panel()
        await panel.refresh()
        let plan = try XCTUnwrap(panel.deletion([.family("Lightroom")]))
        XCTAssertEqual(plan.presets.count, 4)
        XCTAssertEqual(DeletePresetWords.title(plan), "Delete 4 Presets?")
        let deleted = await panel.delete(plan)
        XCTAssertTrue(deleted)
        XCTAssertEqual(try names(presets), ["Mine.lcpreset", "Example Brighter.lcpreset"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).count, 3, "three whole files, no extra copy")
    }

    func testOnePresetOutOfAPack() async throws {
        let panel = panel()
        await panel.refresh()
        let plan = try XCTUnwrap(panel.deletion([.preset("lr.cine.c")]))
        XCTAssertEqual(DeletePresetWords.title(plan), "Delete 1 Preset?")
        XCTAssertTrue(DeletePresetWords.message(plan).contains("\u{201C}Night\u{201D}"), DeletePresetWords.message(plan))
        let deleted = await panel.delete(plan)
        XCTAssertTrue(deleted)
        XCTAssertEqual(try ids(presets.appending(path: "Pack.lcpreset")), ["lr.bw.a"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).count, 1)
    }

    func testAPresetChangedSinceTheQuestionLeavesEverythingAsItWas() async throws {
        let panel = panel()
        await panel.refresh()
        let plan = try XCTUnwrap(panel.deletion([.family(cinematic)]))
        try fm.moveItem(at: presets.appending(path: "Cinematic B.lcpreset"), to: root.appending(path: "Cinematic B.lcpreset"))
        let deleted = await panel.delete(plan)
        XCTAssertFalse(deleted)
        XCTAssertEqual(panel.note?.warning, true)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path), [], "checked first, nothing moved")
        XCTAssertEqual(try ids(presets.appending(path: "Pack.lcpreset")), ["lr.bw.a", "lr.cine.c"])
        XCTAssertTrue(fm.fileExists(atPath: presets.appending(path: "Cinematic A.lcpreset").path))
    }
}
