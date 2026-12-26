//
//  LightroomPresetImportTests.swift
//  LightTableTests
//
//  MCP-LRPRESET: preview_lightroom_presets and import_lightroom_presets from Artemis's side (a tool call in, the
//  Presets folder's files out), the group rule, the repeatable states (new, unchanged, changed), the report, and the
//  Presets panel's nesting with flat groups as before. Fixtures live in this run's temporary folder; a stand-in engine
//  answers as lightcraft-cli does, and one test runs the real one (skipped where it is missing). Nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class LightroomPresetImportTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var presets: URL!
    private var values: ArtemisSwitches.Values!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableLRPreset/\(UUID().uuidString)", directoryHint: .isDirectory)
        presets = root.appending(path: "Presets", directoryHint: .isDirectory)
        try fm.createDirectory(at: presets, withIntermediateDirectories: true)
        values = ArtemisSwitches.Values()
    }

    // MARK: Stand-in engine

    /// Each preset the stand-in engine finds: its file, name and the exposure it carries.
    private final class Shelf: @unchecked Sendable {
        // @unchecked: every field is behind the lock.
        private let lock = NSLock()
        private var all: [(file: String, name: String, exposure: Double, unmapped: [String])] = []
        func set(_ list: [(String, String, Double, [String])]) { lock.withLock { all = list.map { ($0.0, $0.1, $0.2, $0.3) } } }
        var list: [(file: String, name: String, exposure: Double, unmapped: [String])] { lock.withLock { all } }
    }

    private func bridge(_ shelf: Shelf) -> EditCLIBridge {
        EditCLIBridge(cli: "/fake/lightcraft-cli") { _, arguments in
            let list = shelf.list
            let rows = list.enumerated().map { i, p in
                ["file": p.file, "group": "Imported Presets", "id": "user.xmp.\(i)", "name": p.name, "profile": NSNull(), "unmapped": p.unmapped] as [String: Any]
            }
            if let path = arguments.first(where: { $0.hasPrefix("path=") })?.dropFirst(5) {
                let exported: [String: Any] = ["format": "lightcraft.preset", "version": 1, "presets": list.enumerated().map { i, p in
                    ["id": "user.xmp.\(i)", "name": p.name, "group": "Imported Presets", "settings": ["light": ["exposure": p.exposure]]] as [String: Any]
                }]
                try? JSONSerialization.data(withJSONObject: exported).write(to: URL(fileURLWithPath: String(path)))
            }
            let answer: [String: Any] = ["command": "preset.import", "ok": true,
                                         "result": ["imported": rows, "failed": [["/x/Broken.xmp", "not a preset"]], "effects": [], "skipped": 0]]
            let text = String(decoding: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data(), as: UTF8.self)
            return .init(status: 0, stdout: text)
        }
    }

    private func library(_ shelf: Shelf) -> Library {
        let library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: root.appending(path: "Registry"), keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: root.appending(path: "Settings")))
        let (bridge, presets) = (bridge(shelf), presets!)
        library.artemisPresetSeam = { (bridge, presets) }
        return library
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ tool: String, _ a: [String: JSON]) async throws -> ToolResult {
        try await XCTUnwrap(registry.tools[tool]).run(a)
    }

    /// Lightroom's own layout: a folder per group, the files in it.
    private func lightroomFolder() throws -> URL {
        let source = root.appending(path: "Exported", directoryHint: .isDirectory)
        for group in ["B&W", "Cinematic"] { try fm.createDirectory(at: source.appending(path: group), withIntermediateDirectories: true) }
        return source
    }

    private func shelf(_ source: URL, cinematicExposure: Double = 0.5) -> Shelf {
        let shelf = Shelf()
        shelf.set([(source.appending(path: "B&W/Mono 01.xmp").path, "Mono 01", 0.1, []),
                   (source.appending(path: "Cinematic/Teal.xmp").path, "Teal", cinematicExposure, ["ColorVariance"]),
                   (source.appending(path: "B&W/Same.xmp").path, "Same", 0.2, []),
                   (source.appending(path: "Cinematic/Same.xmp").path, "Same", 0.3, []),
                   (source.appending(path: "Loose.xmp").path, "Loose", 0.4, [])])
        return shelf
    }

    private func files() throws -> [String] { try fm.contentsOfDirectory(atPath: presets.path).filter { $0.hasSuffix(".lcpreset") }.sorted() }

    // MARK: Group rule

    func testTheGroupIsTheSourceAndTheFolderUnderTheChosenOne() {
        let chosen = URL(fileURLWithPath: "/p/Exported")
        XCTAssertEqual(LightroomPresetImport.group(source: "Lightroom", folder: "B&W"), "Lightroom/B&W")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Exported/B&W/x.xmp"), engineGroup: "", roots: [chosen]), "B&W")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Exported/Set/Mobile/x.xmp"), engineGroup: "", roots: [chosen]), "Set",
                       "the first folder under the chosen one")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Exported/x.xmp"), engineGroup: "", roots: [chosen]), "Exported")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Film/x.lrtemplate"), engineGroup: "", roots: [URL(fileURLWithPath: "/p/Film/x.lrtemplate")]), "Film",
                       "a file chosen by itself: its own folder")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Exported/Style- Cinematic/x.xmp"), engineGroup: "Style: Cinematic", roots: [chosen]),
                       "Style: Cinematic", "the preset's own Group wins over its folder")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Exported/x.xmp"), engineGroup: "A/B", roots: [chosen]), "A-B", "one level only")
        XCTAssertEqual(LightroomPresetImport.fileName(group: "Lightroom/Style: Cinematic", name: "Teal"), "Lightroom - Style: Cinematic - Teal")
        XCTAssertEqual(EditPresetWriter.file(named: "Lightroom - Style: Cinematic - Teal", in: URL(fileURLWithPath: "/p"))?.lastPathComponent,
                       "Lightroom - Style- Cinematic - Teal.lcpreset")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Pack.zip"), engineGroup: "Moody", roots: [chosen]), "Moody")
        XCTAssertEqual(LightroomPresetImport.folderName(of: URL(fileURLWithPath: "/p/Pack.zip"), engineGroup: "Imported Presets", roots: [chosen]), "Pack")
    }

    // MARK: Tools

    func testPreviewSaysWhatEachWouldBeAndWritesNothing() async throws {
        let source = try lightroomFolder()
        let registry = try registry(library(shelf(source)))
        guard case let .ok(out) = try await run(registry, "preview_lightroom_presets", ["paths": [.string(source.path)]]) else { return XCTFail("asked") }
        let items = try XCTUnwrap(out["presets"]?.arrayValue)
        XCTAssertEqual(items.map { $0["group"]?.stringValue }, ["Lightroom/B&W", "Lightroom/Cinematic", "Lightroom/B&W", "Lightroom/Cinematic", "Lightroom/Exported"])
        XCTAssertEqual(items.map { $0["state"]?.stringValue }, ["new", "new", "new", "new", "new"], "one name in two groups is two presets")
        XCTAssertEqual(items[1]["result"], "with_drops")
        XCTAssertEqual(items[1]["dropped"], ["ColorVariance"])
        XCTAssertEqual(items[0]["result"], "clean")
        XCTAssertEqual(out["counts"]?["presets"], 5)
        XCTAssertEqual(out["counts"]?["failed"], 1)
        XCTAssertEqual(out["failed"]?.arrayValue?.first?["reason"], "not a preset")
        XCTAssertEqual(out["groups"]?["Lightroom/B&W"], 2)
        XCTAssertEqual(try files(), [])
        XCTAssertFalse(fm.fileExists(atPath: presets.appending(path: LightroomPresetImport.reportsFolder).path))
    }

    func testImportAsksOnceThenWritesIntoNestedGroupsAndARerunChangesNothing() async throws {
        let source = try lightroomFolder()
        let library = library(shelf(source))
        let registry = try registry(library)
        let result = try await run(registry, "import_lightroom_presets", ["paths": [.string(source.path)], "source": "Corinna"])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("ran without asking") }
        XCTAssertTrue(pending.summary.contains("5 Lightroom presets"), pending.summary)
        XCTAssertEqual(library.artemisRequest?.safety, .listing, "orange")
        XCTAssertEqual(try files(), [], "nothing written before Do It")

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(library.artemisOutcomes[pending.id]?.state, .done)
        XCTAssertTrue(library.artemisOutcomes[pending.id]?.note?.contains("5 imported") ?? false, "\(String(describing: library.artemisOutcomes[pending.id]))")
        XCTAssertEqual(try files(), ["Corinna - B&W - Mono 01.lcpreset", "Corinna - B&W - Same.lcpreset", "Corinna - Cinematic - Same.lcpreset",
                                     "Corinna - Cinematic - Teal.lcpreset", "Corinna - Exported - Loose.lcpreset"])
        let listing = EditPresetLibrary.read(folder: presets)
        XCTAssertEqual(listing.problems, [])
        XCTAssertEqual(Set(listing.presets.map(\.group)), ["Corinna/B&W", "Corinna/Cinematic", "Corinna/Exported"])
        let profile = try preset("Corinna - Cinematic - Teal.lcpreset")["profile"] as? [String: Any]
        XCTAssertEqual(profile?["standard_base"] as? Bool, true, "converted as the menu converts it")

        guard case let .ok(again) = try await run(registry, "preview_lightroom_presets", ["paths": [.string(source.path)], "source": "Corinna"]) else { return XCTFail() }
        XCTAssertEqual(again["counts"]?["unchanged"], 5)
        do {
            _ = try await run(registry, "import_lightroom_presets", ["paths": [.string(source.path)], "source": "Corinna"])
            XCTFail("asked with nothing to write")
        } catch let error as ToolError {
            XCTAssertTrue(error.message.contains("5 unchanged"), error.message)
        }
    }

    func testAChangedPresetIsReplacedOnlyWhenAskedAndEveryRunKeepsItsOwnReport() async throws {
        let source = try lightroomFolder()
        let first = shelf(source)
        let library = library(first)
        let registry = try registry(library)
        guard case .needsConfirmation = try await run(registry, "import_lightroom_presets", ["paths": [.string(source.path)]]) else { return XCTFail() }
        _ = await library.confirmArtemisRequest()
        let teal = "Lightroom - Cinematic - Teal.lcpreset"
        let before = try Data(contentsOf: presets.appending(path: teal))

        first.set(shelf(source, cinematicExposure: 0.9).list.map { ($0.file, $0.name, $0.exposure, $0.unmapped) })
        guard case let .ok(preview) = try await run(registry, "preview_lightroom_presets", ["paths": [.string(source.path)]]) else { return XCTFail() }
        XCTAssertEqual(preview["counts"]?["changed"], 1)
        XCTAssertEqual(preview["counts"]?["unchanged"], 4)
        do {
            _ = try await run(registry, "import_lightroom_presets", ["paths": [.string(source.path)]])
            XCTFail("a changed preset is never replaced unasked")
        } catch is ToolError {}
        XCTAssertEqual(try Data(contentsOf: presets.appending(path: teal)), before)

        guard case .needsConfirmation = try await run(registry, "import_lightroom_presets", ["paths": [.string(source.path)], "replace_changed": true]) else { return XCTFail() }
        XCTAssertEqual(library.artemisRequest?.safety, .destructive, "replacing is red")
        let replaced = await library.confirmArtemisRequest()
        XCTAssertNil(replaced)
        XCTAssertEqual((try preset(teal)["light"] as? [String: Any])?["exposure"] as? Double, 0.9)

        let reports = try fm.contentsOfDirectory(atPath: presets.appending(path: LightroomPresetImport.reportsFolder).path).sorted()
        XCTAssertEqual(reports.count, 2, "\(reports)")
        let texts = try reports.map { try String(contentsOf: presets.appending(path: "\(LightroomPresetImport.reportsFolder)/\($0)"), encoding: .utf8) }
        let text = try XCTUnwrap(texts.first { $0.contains("replaced: 1") }, "\(texts)")
        XCTAssertTrue(text.contains("- Teal (Teal.xmp): changed, dropped ColorVariance"), text)
        XCTAssertTrue(text.contains("- Broken.xmp: not a preset"), text)
        XCTAssertEqual(EditPresetLibrary.read(folder: presets).presets.count, 5, "the report is not read as a preset")
    }

    func testBadArgumentsAreRefusedBeforeTheEngine() async throws {
        let registry = try registry(library(Shelf()))
        for a: [String: JSON] in [["paths": []], ["paths": ["relative/path"]], ["paths": [.string(root.appending(path: "missing").path)]],
                                  ["paths": [.string(root.path)], "source": "A/B"], ["paths": [.string(root.path)], "extra": true]] {
            do {
                _ = try await run(registry, "preview_lightroom_presets", a)
                XCTFail("\(a)")
            } catch is ToolError {}
        }
        XCTAssertEqual(registry.tools["preview_lightroom_presets"]?.mayNeedConfirmation, false)
        XCTAssertEqual(registry.tools["import_lightroom_presets"]?.mayNeedConfirmation, true)
    }

    // MARK: LRPRESET-MENU: File › Import Lightroom Preset… on the same code

    func testTheMenuImportsAFolderIntoSourceGroupsAndARerunSkipsTheUnchanged() async throws {
        let source = try lightroomFolder()
        let shelf = shelf(source)
        let model = PresetImportModel()
        XCTAssertEqual(model.source, "Lightroom", "the default source")
        model.source = " Corinna "
        await model.read([source], bridge: bridge(shelf), folder: presets)
        let plan = try XCTUnwrap(model.plan)
        XCTAssertEqual(plan.items.map(\.group), ["Corinna/B&W", "Corinna/Cinematic", "Corinna/B&W", "Corinna/Cinematic", "Corinna/Exported"])
        XCTAssertEqual(model.chosen.count, 5, "every new preset ticked")
        XCTAssertTrue(model.canImport)
        XCTAssertEqual(try files(), [], "reading writes nothing")

        model.importChosen(folder: presets)
        XCTAssertEqual(model.outcome?.written.count, 5)
        XCTAssertEqual(try files(), ["Corinna - B&W - Mono 01.lcpreset", "Corinna - B&W - Same.lcpreset", "Corinna - Cinematic - Same.lcpreset",
                                     "Corinna - Cinematic - Teal.lcpreset", "Corinna - Exported - Loose.lcpreset"])
        let report = try XCTUnwrap(model.outcome?.report)
        XCTAssertEqual(report.deletingLastPathComponent().lastPathComponent, LightroomPresetImport.reportsFolder)
        XCTAssertEqual((try preset("Corinna - Cinematic - Teal.lcpreset")["profile"] as? [String: Any])?["standard_base"] as? Bool, true)

        let again = PresetImportModel()
        again.source = "Corinna"
        await again.read([source], bridge: bridge(shelf), folder: presets)
        XCTAssertEqual(again.plan?.count(.unchanged), 5)
        XCTAssertTrue(again.chosen.isEmpty)
        XCTAssertFalse(again.canImport, "nothing to import on a rerun")
        XCTAssertFalse(again.plan?.items.contains { PresetImportModel.offered($0) } ?? true)
    }

    func testTheMenuReplacesAChangedPresetOnlyWhenTicked() async throws {
        let source = try lightroomFolder()
        let shelf = shelf(source)
        let first = PresetImportModel()
        await first.read([source], bridge: bridge(shelf), folder: presets)
        first.importChosen(folder: presets)
        let teal = "Lightroom - Cinematic - Teal.lcpreset"
        let before = try Data(contentsOf: presets.appending(path: teal))

        shelf.set(self.shelf(source, cinematicExposure: 0.9).list.map { ($0.file, $0.name, $0.exposure, $0.unmapped) })
        let model = PresetImportModel()
        await model.read([source], bridge: bridge(shelf), folder: presets)
        let changed = try XCTUnwrap(model.plan?.items.first { $0.state == .changed })
        XCTAssertEqual(changed.file, teal)
        XCTAssertTrue(PresetImportModel.offered(changed))
        XCTAssertTrue(model.chosen.isEmpty, "a changed preset is not ticked unasked")
        XCTAssertFalse(model.canImport)
        XCTAssertEqual(try Data(contentsOf: presets.appending(path: teal)), before)

        model.chosen.insert(teal)
        model.importChosen(folder: presets)
        XCTAssertEqual(model.outcome?.replaced, ["Teal"])
        XCTAssertEqual(model.outcome?.written, [])
        XCTAssertEqual((try preset(teal)["light"] as? [String: Any])?["exposure"] as? Double, 0.9)
    }

    func testTheMenuSourceIsAPlainNameAndAChangedOneIsReadAgain() async throws {
        for bad in ["", "   ", "A/B", String(repeating: "x", count: 61), "a\nb"] {
            XCTAssertNil(LightroomPresetImport.checkedSource(bad), bad)
        }
        XCTAssertEqual(LightroomPresetImport.checkedSource("  Film Pack "), "Film Pack")
        let source = try lightroomFolder()
        let shelf = shelf(source)
        let model = PresetImportModel()
        await model.read([source], bridge: bridge(shelf), folder: presets)
        XCTAssertTrue(model.canImport)
        model.source = "Pack/One"
        XCTAssertNotNil(model.sourceProblem)
        XCTAssertFalse(model.canImport)
        model.source = "Pack"
        XCTAssertTrue(model.stale, "the groups were read for another source")
        XCTAssertFalse(model.canImport)
        await model.reread(bridge: bridge(shelf), folder: presets)
        XCTAssertFalse(model.stale)
        XCTAssertEqual(Set(model.plan?.items.map(\.group) ?? []), ["Pack/B&W", "Pack/Cinematic", "Pack/Exported"])
        XCTAssertTrue(model.canImport)
    }

    private func preset(_ file: String) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: presets.appending(path: file))) as? [String: Any]
        return try XCTUnwrap((json?["presets"] as? [[String: Any]])?.first?["settings"] as? [String: Any])
    }

    // MARK: The Presets panel

    private func p(_ name: String, _ group: String) -> EditPreset {
        EditPreset(id: "\(group)-\(name)", name: name, group: group, file: URL(fileURLWithPath: "/p/\(name).lcpreset"))
    }

    func testFlatGroupsAreGroupedExactlyAsBefore() {
        let list = [p("Cool", "Meadow"), p("Warm", "Fernhill"), p("Soft", "Meadow")]
        let groups = EditPresetPanel.groups(list)
        XCTAssertEqual(groups.map(\.name), ["Fernhill", "Meadow"])
        XCTAssertEqual(groups.map(\.parent), [nil, nil])
        XCTAssertEqual(groups.map(\.leaf), ["Fernhill", "Meadow"])
        XCTAssertEqual(groups[1].presets.map(\.name), ["Cool", "Soft"])
        XCTAssertEqual(EditPresetPanel.families(list, filter: "Meadow").map(\.name), ["Meadow"])
        XCTAssertEqual(EditPresetPanel.families(list, filter: "Nope").map(\.name), ["Fernhill", "Meadow"])
    }

    func testNestedGroupsSitUnderTheirParentAndItsTab() async {
        let list = [p("Teal", "Lightroom/Cinematic"), p("Mono", "Lightroom/B&W"), p("Cool", "Meadow"), p("Extra", "Lightroom Extra")]
        let groups = EditPresetPanel.groups(list)
        XCTAssertEqual(groups.map(\.name), ["Lightroom/B&W", "Lightroom/Cinematic", "Lightroom Extra", "Meadow"], "a parent's families together")
        let lightroom = groups.filter { $0.parent == "Lightroom" }
        XCTAssertEqual(lightroom.map(\.leaf), ["B&W", "Cinematic"])
        XCTAssertEqual(EditPresetPanel.count(under: "Lightroom", in: groups), 2)
        XCTAssertEqual(EditPresetPanel.families(list, filter: "Lightroom").map(\.name), ["Lightroom/B&W", "Lightroom/Cinematic"])
        let panel = EditPresetPanel(list: { EditPresetListing(presets: list) })
        await panel.refresh()
        panel.category = "Lightroom"
        await panel.refresh()
        XCTAssertEqual(panel.category, "Lightroom", "a parent's tab stays while its families are listed")
        XCTAssertEqual(Set(panel.categories), ["Lightroom", "Lightroom Extra", "Meadow"])
        XCTAssertEqual(Set(panel.saveFamilies), ["Lightroom/B&W", "Lightroom/Cinematic", "Lightroom Extra", "Meadow"], "saving keeps the whole group")
    }

    /// The stored form is the one `group` string: older builds' flat read (and the iPhone's, which groups by the same
    /// string) see "Lightroom/Cinematic" as a family of its own, and old files read as before.
    func testANestedGroupIsOneFlatStringToTheReader() throws {
        let data = try EditPresetWriter.data(id: "t", name: "Teal", group: "Lightroom/Cinematic", settings: ["light": ["exposure": 0.1]])
        guard case let .success(read, problems) = EditPresetLibrary.parse(data, file: URL(fileURLWithPath: "/p/t.lcpreset")) else { return XCTFail() }
        XCTAssertEqual(problems, [])
        XCTAssertEqual(read.map(\.group), ["Lightroom/Cinematic"])
        let old = Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"a","name":"Cool","group":"Meadow","settings":{}}]}"#.utf8)
        guard case let .success(flat, _) = EditPresetLibrary.parse(old, file: URL(fileURLWithPath: "/p/a.lcpreset")) else { return XCTFail() }
        XCTAssertEqual(flat.map(\.group), ["Meadow"])
    }

    // MARK: Real engine

    private static func xmp(name: String, group: String? = nil) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           crs:PresetType="Normal" crs:UUID="\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))" crs:SupportsAmount="True"
           crs:Version="15.0" crs:ProcessVersion="11.0" crs:Exposure2012="+0.30" crs:Contrast2012="-12" crs:ColorVariance="1" crs:HasSettings="True">
           <crs:Name><rdf:Alt><rdf:li xml:lang="x-default">\(name)</rdf:li></rdf:Alt></crs:Name>
        \(group.map { #"   <crs:Group><rdf:Alt><rdf:li xml:lang="x-default">\#($0)</rdf:li></rdf:Alt></crs:Group>"# } ?? "")
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    private static let lrtemplate = """
    s = {
    \tid = "5C7A3B0E-0000-4000-8000-000000000001",
    \tinternalName = "Old Warm",
    \ttitle = "Old Warm",
    \ttype = "Develop",
    \tvalue = {
    \t\tsettings = {
    \t\t\tExposure2012 = 0.25,
    \t\t\tVibrance = 10,
    \t\t},
    \t\tuuid = "5C7A3B0E-0000-4000-8000-000000000001",
    \t},
    \tversion = 0,
    }
    """

    /// A real dump of Lightroom's own presets, named by LT_LR_DUMP (read only). Imports into this run's Presets folder.
    func testTheRealDumpPreviewsAndImportsIntoNestedGroupsRepeatably() async throws {
        let cli = try RealSample.cli()
        guard let path = ProcessInfo.processInfo.environment["LT_LR_DUMP"] else { throw XCTSkip("LT_LR_DUMP is not set") }
        let dump = URL(fileURLWithPath: path)
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)
        let plan = try await LightroomPresetImport.plan([dump], source: "Lightroom", bridge: bridge, folder: presets)
        let byGroup = Dictionary(grouping: plan.items, by: \.group).mapValues(\.count)
        let dropped = Dictionary(plan.items.flatMap { Set($0.dropped) }.map { ($0, 1) }, uniquingKeysWith: +).sorted { $0.value > $1.value }
        print("LRDUMP presets \(plan.items.count) failed \(plan.failed.count) clean \(plan.items.filter(\.clean).count) with_drops \(plan.items.filter { !$0.clean }.count) repeats \(plan.count(.repeats)) groups \(byGroup.count)")
        print("LRDUMP top dropped \(dropped.prefix(12).map { "\($0.key) \($0.value)" }.joined(separator: "; "))")
        XCTAssertEqual(byGroup["Lightroom/Style: Cinematic"], 10)
        XCTAssertEqual(byGroup["Lightroom/Subject: Travel II"], 8)
        XCTAssertTrue(plan.items.allSatisfy { $0.group.hasPrefix("Lightroom/") })

        let outcome = LightroomPresetImport.run(plan, replace: false, folder: presets)
        XCTAssertEqual(outcome.written.count, plan.count(.new), "\(outcome.skipped.prefix(5))")
        let listing = EditPresetLibrary.read(folder: presets)
        XCTAssertEqual(listing.problems, [])
        XCTAssertEqual(listing.presets.count, plan.count(.new))
        let groups = EditPresetPanel.groups(listing.presets)
        XCTAssertTrue(groups.allSatisfy { $0.parent == "Lightroom" })
        let again = try await LightroomPresetImport.plan([dump], source: "Lightroom", bridge: bridge, folder: presets)
        XCTAssertEqual(again.count(.unchanged), plan.count(.new), "a rerun skips what it imported")
        XCTAssertEqual(again.count(.new), 0)
    }

    func testTheRealEngineReadsFoldersTemplatesAndAZip() async throws {
        let cli = try RealSample.cli()
        let source = try lightroomFolder()
        try Data(Self.xmp(name: "Mono 01").utf8).write(to: source.appending(path: "B&W/Mono 01.xmp"))
        try Data(Self.xmp(name: "Teal").utf8).write(to: source.appending(path: "Cinematic/Teal.xmp"))
        try Data(Self.lrtemplate.utf8).write(to: source.appending(path: "Cinematic/Old Warm.lrtemplate"))
        try fm.createDirectory(at: source.appending(path: "Style- Cinematic"), withIntermediateDirectories: true)
        try Data(Self.xmp(name: "Cine 01", group: "Style: Cinematic").utf8).write(to: source.appending(path: "Style- Cinematic/Cine 01.xmp"))
        let pack = root.appending(path: "Pack", directoryHint: .isDirectory)
        try fm.createDirectory(at: pack.appending(path: "Moody"), withIntermediateDirectories: true)
        try Data(Self.xmp(name: "Dusk").utf8).write(to: pack.appending(path: "Moody/Dusk.xmp"))
        let zip = root.appending(path: "Pack.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", pack.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()

        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)
        let plan = try await LightroomPresetImport.plan([source, zip], source: "Lightroom", bridge: bridge, folder: presets)
        let groups = Dictionary(plan.items.map { ($0.name, $0.group) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(groups["Mono 01"], "Lightroom/B&W", "\(plan.items.map { ($0.name, $0.group, $0.source) }) \(plan.failed)")
        XCTAssertEqual(groups["Teal"], "Lightroom/Cinematic")
        XCTAssertEqual(groups["Old Warm"], "Lightroom/Cinematic", ".lrtemplate is read")
        XCTAssertEqual(groups["Dusk"], "Lightroom/Moody", "a zip keeps its inner folder")
        XCTAssertEqual(groups["Cine 01"], "Lightroom/Style: Cinematic", "the preset's own Group, not its folder")
        XCTAssertTrue(plan.items.first { $0.name == "Teal" }?.dropped.contains("ColorVariance") ?? false)
        XCTAssertEqual(try files(), [], "planning writes nothing")

        let outcome = LightroomPresetImport.run(plan, replace: false, folder: presets)
        XCTAssertEqual(outcome.written.count, 5, "\(outcome)")
        let written = try files()
        XCTAssertTrue(written.contains("Lightroom - Style- Cinematic - Cine 01.lcpreset"), "\(written)")
        XCTAssertTrue(EditPresetLibrary.read(folder: presets).presets.contains { $0.group == "Lightroom/Style: Cinematic" })
        let again = try await LightroomPresetImport.plan([source, zip], source: "Lightroom", bridge: bridge, folder: presets)
        XCTAssertEqual(again.items.map(\.state), Array(repeating: .unchanged, count: 5), "\(again.items.map { ($0.name, $0.state) })")
    }
}
