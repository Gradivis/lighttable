//
//  PresetImportTests.swift
//  LightTableTests
//
//  PRE1b: File › Import Lightroom Preset… and Import LUT Profile…, from the caller's side.
//  Fake CLI runners pin what is asked and what is written; the real lightcraft-cli (skipped where missing) reads
//  synthetic Lightroom presets and LUTs written into the test's own temporary folder; the linked-in engine reads LUTs
//  from a temporary config folder. Never the real Presets folder or LightTable's Application Support.
//

import LightTableKit
import XCTest

final class PresetImportTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var presets: URL!
    private var scratch: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetImport/\(UUID().uuidString)", directoryHint: .isDirectory)
        presets = folder.appending(path: "Presets", directoryHint: .isDirectory)
        scratch = folder.appending(path: "scratch", directoryHint: .isDirectory)
        for made in [presets!, scratch!] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
    }

    // MARK: Fake CLI

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [[String]] = []
        func add(_ a: [String]) { lock.withLock { all.append(a) } }
        var list: [[String]] { lock.withLock { all } }
    }

    private static let dryAnswer = #"""
    {"command":"preset.import","ok":true,"result":{"effectDividers":[],"effects":[{"name":"Dodge","group":"Brushes","file":"/x/Dodge.xmp","unmapped":[]}],"failed":[["/x/Broken.xmp","not a preset"]],"imported":[
    {"file":"/x/Warm.xmp","group":"Film","id":"user.xmp.a","name":"Warm","profile":{"id":"lc.color","name":"Adobe Color"},"unmapped":["CameraProfile","ColorVariance"]},
    {"file":"/x/Cool.xmp","group":"Film","id":"user.xmp.b","name":"Cool","profile":null,"unmapped":["CameraProfile","Look"]},
    {"file":"/x/Plain.xmp","group":"","id":"user.xmp.c","name":"Plain","profile":null,"unmapped":[]},
    {"file":"/x/Warm2.xmp","group":"Other","id":"user.xmp.d","name":"Warm","profile":null,"unmapped":[]}],"skipped":0}}
    """#

    /// Answers the dry run with `dryAnswer`; a real run writes `presets` to the `preset.export` path it is given.
    private func fakeBridge(_ calls: Calls, presets: String) -> EditCLIBridge {
        EditCLIBridge(cli: "/fake/lightcraft-cli") { _, arguments in
            calls.add(arguments)
            if arguments.contains("dryRun=true") { return .init(status: 0, stdout: Self.dryAnswer.replacingOccurrences(of: "\n", with: "")) }
            if let path = arguments.first(where: { $0.hasPrefix("path=") })?.dropFirst(5) {
                try? Data(presets.utf8).write(to: URL(fileURLWithPath: String(path)))
            }
            return .init(status: 0, stdout: #"{"command":"preset.import","ok":true,"result":{"imported":[],"failed":[],"effects":[],"skipped":0}}"#)
        }
    }

    private static let exported = #"""
    {"format":"lightcraft.preset","version":1,"presets":[
    {"id":"user.xmp.a","name":"Warm","group":"Film","settings":{"light":{"exposure":0.3}},"favorite":false,"builtin":false},
    {"id":"user.xmp.b","name":"Cool","group":"Film","settings":{"light":{"exposure":-0.3}},"favorite":false,"builtin":false},
    {"id":"user.xmp.c","name":"Plain","group":"Presets","settings":{"color":{"vibrance":5}},"favorite":false,"builtin":false}]}
    """#

    func testTheDryRunShowsWhatCarriesOverAndWritesNothing() async throws {
        try Data("old".utf8).write(to: presets.appending(path: "Cool.lcpreset"))
        let calls = Calls()
        let preview = try await PresetImport.preview([folder.appending(path: "Warm.xmp")], bridge: fakeBridge(calls, presets: ""), folder: presets)

        XCTAssertEqual(calls.list.count, 1)
        XCTAssertEqual(calls.list[0].prefix(2), ["run", "preset.import"])
        XCTAssertTrue(calls.list[0].contains("dryRun=true"))
        XCTAssertFalse(calls.list[0].contains("preset.export"))
        XCTAssertEqual(preview.items.map(\.name), ["Warm", "Cool", "Plain", "Warm"])
        XCTAssertEqual(preview.items.map(\.group), ["Film", "Film", "Presets", "Other"], "an empty group is the default family")
        XCTAssertEqual(preview.items[0].profile, "Adobe Color")
        XCTAssertEqual(preview.items.map(\.exists), [false, true, false, false])
        XCTAssertEqual(preview.items.map(\.repeatsName), [false, false, false, true], "a second Warm would be the same file")
        // PP1: Cool's Look names no profile (the engine resolves every named one), so it is not reported.
        XCTAssertEqual(preview.unmappedCounts.map(\.field), ["CameraProfile", "ColorVariance"])
        XCTAssertEqual(preview.unmappedCounts.map(\.count), [2, 1])
        XCTAssertEqual(preview.failed, [.init(file: "Broken.xmp", reason: "not a preset")])
        XCTAssertEqual(preview.localPresets, ["Dodge"])
        XCTAssertEqual(preview.defaultChoice, ["user.xmp.a", "user.xmp.c"], "what is already there is not ticked")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: presets.path), ["Cool.lcpreset"])
        XCTAssertEqual(try String(contentsOf: presets.appending(path: "Cool.lcpreset"), encoding: .utf8), "old")
    }

    func testImportWritesTheTickedPresetsAndNeverReplacesOneUnasked() async throws {
        try Data("old".utf8).write(to: presets.appending(path: "Cool.lcpreset"))
        let calls = Calls()
        let bridge = fakeBridge(calls, presets: Self.exported)
        let preview = try await PresetImport.preview([folder.appending(path: "x")], bridge: bridge, folder: presets)

        let outcome = try await PresetImport.perform(preview, chosen: preview.defaultChoice.union(["user.xmp.d"]), bridge: bridge,
                                                     folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.written, ["Warm", "Plain"])
        XCTAssertEqual(outcome.replaced, [])
        XCTAssertEqual(try String(contentsOf: presets.appending(path: "Cool.lcpreset"), encoding: .utf8), "old", "not ticked: left")
        let real = calls.list.last ?? []
        XCTAssertTrue(real.contains("preset.export") && !real.contains("dryRun=true"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: scratch.path), [], "the engine's export file is removed")

        let listing = EditPresetLibrary.read(folder: presets)
        XCTAssertEqual(Set(listing.presets.map(\.name)), ["Warm", "Plain"], "\(listing.problems)")
        XCTAssertEqual(listing.presets.first { $0.name == "Warm" }?.group, "Film")
        let warm = try JSONSerialization.jsonObject(with: Data(contentsOf: presets.appending(path: "Warm.lcpreset"))) as? [String: Any]
        let settings = ((warm?["presets"] as? [[String: Any]])?.first?["settings"] as? [String: Any])?["light"] as? [String: Any]
        XCTAssertEqual(settings?["exposure"] as? Double, 0.3)
        let profile = ((warm?["presets"] as? [[String: Any]])?.first?["settings"] as? [String: Any])?["profile"] as? [String: Any]
        XCTAssertEqual(profile?["standard_base"] as? Bool, true, "BASE1: a Lightroom preset brings the Adobe-like base")
    }

    func testReplaceIsOnlyWhatIsTicked() async throws {
        try Data("old".utf8).write(to: presets.appending(path: "Cool.lcpreset"))
        let bridge = fakeBridge(Calls(), presets: Self.exported)
        let preview = try await PresetImport.preview([folder.appending(path: "x")], bridge: bridge, folder: presets)

        let outcome = try await PresetImport.perform(preview, chosen: ["user.xmp.b"], bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.replaced, ["Cool"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: presets.path), ["Cool.lcpreset"])
        XCTAssertEqual(EditPresetLibrary.read(folder: presets).presets.map(\.name), ["Cool"])
    }

    func testAPresetThatAppearedSinceTheCheckIsLeft() async throws {
        let bridge = fakeBridge(Calls(), presets: Self.exported)
        let preview = try await PresetImport.preview([folder.appending(path: "x")], bridge: bridge, folder: presets)
        try Data("theirs".utf8).write(to: presets.appending(path: "Warm.lcpreset"))

        let outcome = try await PresetImport.perform(preview, chosen: ["user.xmp.a"], bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.written, [])
        XCTAssertEqual(outcome.skipped.map(\.file), ["Warm"])
        XCTAssertEqual(try String(contentsOf: presets.appending(path: "Warm.lcpreset"), encoding: .utf8), "theirs")
    }

    func testNothingTickedRunsNothing() async throws {
        let calls = Calls()
        let bridge = fakeBridge(calls, presets: Self.exported)
        let preview = try await PresetImport.preview([folder.appending(path: "x")], bridge: bridge, folder: presets)
        let outcome = try await PresetImport.perform(preview, chosen: [], bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome, PresetImportOutcome())
        XCTAssertEqual(calls.list.count, 1, "only the dry run")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: presets.path), [])
    }

    // MARK: Real CLI

    private static func lightroomPreset(name: String, group: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           crs:PresetType="Normal" crs:UUID="\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))" crs:SupportsAmount="True"
           crs:Version="15.0" crs:ProcessVersion="11.0" crs:Exposure2012="+0.30" crs:Contrast2012="-12" crs:Vibrance="+10"
           crs:ColorVariance="1" crs:CameraProfile="Adobe Standard" crs:HasSettings="True">
           <crs:Name><rdf:Alt><rdf:li xml:lang="x-default">\(name)</rdf:li></rdf:Alt></crs:Name>
           <crs:Group><rdf:Alt><rdf:li xml:lang="x-default">\(group)</rdf:li></rdf:Alt></crs:Group>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    func testTheRealCLIImportsASyntheticLightroomPreset() async throws {
        let cli = try RealSample.cli()
        let source = folder.appending(path: "Warm Fade.xmp")
        try Data(Self.lightroomPreset(name: "Warm Fade", group: "Synthetic").utf8).write(to: source)
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)

        let preview = try await PresetImport.preview([source], bridge: bridge, folder: presets)
        XCTAssertEqual(preview.items.map(\.name), ["Warm Fade"])
        XCTAssertEqual(preview.items.first?.group, "Synthetic")
        // PP1: Adobe Standard carries over approximately, as LightCraft's Color.
        XCTAssertFalse(preview.items.first?.unmapped.contains("CameraProfile") ?? true, "\(preview.items)")
        XCTAssertEqual(preview.items.first?.mappedProfile, "lc.color")
        XCTAssertTrue(preview.items.first?.unmapped.contains("ColorVariance") ?? false, "\(preview.items)")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: presets.path), [], "the dry run wrote nothing")

        let outcome = try await PresetImport.perform(preview, chosen: preview.defaultChoice, bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(outcome.written, ["Warm Fade"])
        let file = presets.appending(path: "Warm Fade.lcpreset")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let preset = (json?["presets"] as? [[String: Any]])?.first
        XCTAssertEqual(json?["format"] as? String, "lightcraft.preset")
        XCTAssertEqual(((preset?["settings"] as? [String: Any])?["light"] as? [String: Any])?["exposure"] as? Double, 0.3)
        let profile = (preset?["settings"] as? [String: Any])?["profile"] as? [String: Any]
        XCTAssertEqual(profile?["standard_base"] as? Bool, true, "BASE1")
        XCTAssertEqual(profile?["id"] as? String, "lc.color")
        XCTAssertEqual(EditPresetLibrary.read(folder: presets).presets.map(\.group), ["Synthetic"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: scratch.path), [])

        let again = try await PresetImport.preview([source], bridge: bridge, folder: presets)
        XCTAssertEqual(again.items.map(\.exists), [true])
        XCTAssertEqual(again.defaultChoice, [])
        let before = try Data(contentsOf: file)
        _ = try await PresetImport.perform(again, chosen: again.defaultChoice, bridge: bridge, folder: presets, scratch: scratch)
        XCTAssertEqual(try Data(contentsOf: file), before, "not replaced unasked")
    }

    // MARK: LUTs

    /// A 2x2x2 `.cube` (red lifted), titled when `title` is given.
    private static func cube(_ title: String?) -> String {
        var text = title.map { "TITLE \"\($0)\"\n" } ?? ""
        text += "LUT_3D_SIZE 2\n"
        for b in [0, 1] { for g in [0, 1] { for r in ["0.2", "1"] { text += "\(r) \(g) \(b)\n" } } }
        return text
    }

    func testTheRealCLIChecksLutsAndInstallNeverOverwrites() async throws {
        let cli = try RealSample.cli()
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)
        let luts = folder.appending(path: "LUT Profiles", directoryHint: .isDirectory)
        let picked = folder.appending(path: "picked", directoryHint: .isDirectory)
        for made in [luts, picked] { try fm.createDirectory(at: made, withIntermediateDirectories: true) }
        try Data(Self.cube("Warm Test").utf8).write(to: luts.appending(path: "warm.cube"))
        let files: [(String, String)] = [("teal.cube", Self.cube("Teal Orange")), ("again.cube", Self.cube("Warm Test")),
                                         ("warm.cube", Self.cube("Other Title")), ("broken.cube", "not a lut"), ("notes.txt", "x")]
        for (name, text) in files { try Data(text.utf8).write(to: picked.appending(path: name)) }

        let check = try await LutImport.check(files.map { picked.appending(path: $0.0) }, folder: luts, bridge: bridge)
        XCTAssertEqual(check.ready.map(\.name), ["Teal Orange"])
        XCTAssertEqual(check.ready.map(\.id), ["lut:imported-teal-orange"])
        XCTAssertEqual(check.skipped.map(\.file), ["again.cube", "warm.cube", "broken.cube", "notes.txt"])
        XCTAssertEqual(check.skipped[0].reason, LutImportWords.nameTaken("Warm Test"))
        XCTAssertEqual(check.skipped[1].reason, LutImportWords.fileTaken)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: luts.path), ["warm.cube"], "the check wrote nothing")

        try Data("theirs".utf8).write(to: luts.appending(path: "teal.cube"))
        let raced = LutImport.install(check, into: luts)
        XCTAssertEqual(raced.copied, [])
        XCTAssertEqual(try String(contentsOf: luts.appending(path: "teal.cube"), encoding: .utf8), "theirs", "never over a file")
    }

    func testTheEngineListsAnImportedLutUnderImportedAndTakesItOnce() async throws {
        let config = folder.appending(path: "config", directoryHint: .isDirectory)
        let engine = try EmbeddedRenderEngine(configFolder: config)
        let luts = EmbeddedRenderEngine.lutProfileFolder(in: config)
        XCTAssertEqual(luts.lastPathComponent, "LUT Profiles")
        let picked = folder.appending(path: "Film Look.cube")
        try Data(Self.cube("PRE1b Film Look \(UUID().uuidString.prefix(6))").utf8).write(to: picked)
        let check = LutImportCheck(ready: [.init(file: picked, name: "Film Look", id: "")], skipped: [])

        XCTAssertEqual(LutImport.install(check, into: luts).copied, ["Film Look"])
        let first = await engine.importLutProfiles()
        XCTAssertEqual(first, 1)
        let again = await engine.importLutProfiles()
        XCTAssertEqual(again, 0, "a second ask adds nothing twice")
        let listed = try await engine.profiles().filter { $0.id.hasPrefix("lut:imported-pre1b") }
        XCTAssertEqual(listed.count, 1, "\(listed)")
        XCTAssertEqual(listed.first?.group, "Imported")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: luts.path), ["Film Look.cube"])
    }
}
