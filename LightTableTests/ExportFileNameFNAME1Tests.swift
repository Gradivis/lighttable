//
//  ExportFileNameFNAME1Tests.swift
//  LightTableTests
//
//  FNAME1: the Export sheet's Prefix and Suffix: the pure name, the sheet's list and example, the low-res copy, and
//  the kept values. Made-up files in a folder of the test's own; nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class ExportFileNameFNAME1Tests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var defaults: PreferencesStore!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFNAME1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = PreferencesStore(folder: nil)
        defaults.set(nil, forKey: ExportCredits.key)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    private func model(_ files: [URL], versions: [URL: PhotoVersion] = [:], fake: FakeFinalExporter = FakeFinalExporter()) -> ExportSheetModel {
        let ask = ExportAsk(files: files, persona: "dinidh", startFolder: nil, protectedFolders: [], versions: versions)
        return ExportSheetModel(request: ask, preferences: defaults, year: 2031, runner: { original, folder, settings, metadata, _ in
            let target = folder.appending(path: ExportFileName.name(of: original, versionName: nil, settings: settings))
            return await fake.export(original, to: target, expecting: nil, metadata: metadata)
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero)
    }

    private func name(_ stem: String, _ prefix: String = "", _ suffix: String = "", ext: String = "jpg") -> String {
        ExportFileName.name(stem: stem, prefix: prefix, suffix: suffix, ext: ext)
    }

    // MARK: The pure name

    func testEmptyPrefixAndSuffixGiveTodaysNamesExactly() throws {
        let photos = ["IMG_0042", "5DM03933", "a b", ".hidden", "ünï💡", String(repeating: "x", count: 300), ""]
        for stem in photos {
            for ext in ["jpg", "png", "tif", "jxl"] {
                XCTAssertEqual(name(stem, ext: ext), stem + "." + ext, "byte for byte as before: \(stem.prefix(12))")
            }
        }
        let original = URL(fileURLWithPath: "/x/IMG_0042.CR2")
        for version in [nil, PhotoVersion(id: "v", name: "Web edit", created: "t", basedOn: nil, basedOnName: nil, edit: VersionEdit(document: "{}"))] as [PhotoVersion?] {
            XCTAssertEqual(ExportFileName.name(of: original, versionName: version?.name, settings: ExportSettings()),
                           VersionNaming.exportStem(original, versionName: version?.name) + ".jpg")
        }
    }

    func testPrefixOnlySuffixOnlyAndBoth() {
        XCTAssertEqual(name("IMG_0042", "Islander_"), "Islander_IMG_0042.jpg")
        XCTAssertEqual(name("IMG_0042", "", "_web"), "IMG_0042_web.jpg")
        XCTAssertEqual(name("IMG_0042", "Islander_", "_web"), "Islander_IMG_0042_web.jpg")
        XCTAssertEqual(name("IMG_0042", "A_", "_B", ext: "tif"), "A_IMG_0042_B.tif", "the suffix is before the extension")
    }

    func testVersionNamesKeepTheirHyphenAndTheAffixesGoOutsideThem() {
        let original = URL(fileURLWithPath: "/x/5DM03933.cr2")
        var settings = ExportSettings(namePrefix: "Islander_", nameSuffix: "_web")
        XCTAssertEqual(ExportFileName.name(of: original, versionName: "Agencia crop", settings: settings), "Islander_5DM03933-agencia-crop_web.jpg")
        settings.format = .png
        XCTAssertEqual(ExportFileName.example(original: original, versionName: nil, settings: settings), "Islander_5DM03933_web.png")
        XCTAssertNil(ExportFileName.example(original: nil, versionName: nil, settings: settings))
    }

    func testBadCharactersAreMadeSafe() {
        XCTAssertEqual(name("a", "x/y:z"), "x-y-za.jpg", "a / or : typed becomes -")
        XCTAssertEqual(name("a", "", "a/b\u{0}c\n"), "aa-bc.jpg", "control characters go")
        XCTAssertEqual(name("a", "  web_ ", " _x  "), "web_a_x.jpg", "the ends are trimmed of spaces")
        XCTAssertEqual(name("a", "..hidden-", ""), "hidden-a.jpg", "never a hidden file")
        XCTAssertEqual(name("a", "...", ""), "a.jpg")
        XCTAssertEqual(name("a", "/", "/"), "-a-.jpg", "a name is never a path")
        XCTAssertEqual(name("a", " ", " "), "a.jpg", "only spaces: as if empty")
    }

    func testTheCapTrimsTheStemThenTheSuffixThenThePrefixNeverTheExtension() {
        func bytes(_ s: String) -> Int { s.utf8.count }
        let long = String(repeating: "x", count: 300)
        let a = name(long, "P_", "_S")
        XCTAssertEqual(bytes(a), 255)
        XCTAssertTrue(a.hasPrefix("P_x") && a.hasSuffix("x_S.jpg"), "the stem gave way: \(a.suffix(12))")
        // Multibyte: a character is never cut in half; the name stays within 255 bytes.
        let emoji = String(repeating: "💡", count: 80)
        let b = name(emoji, "é_", "_ü", ext: "tif")
        XCTAssertLessThanOrEqual(bytes(b), 255)
        XCTAssertTrue(b.hasPrefix("é_💡") && b.hasSuffix("💡_ü.tif"))
        XCTAssertEqual(bytes(b), 254, "61 whole 4-byte characters fit between the 3-byte ends; none is cut in half")
        // Prefix and suffix alone too long: the stem goes first, then the suffix's end, then the prefix's.
        let c = name("stem", String(repeating: "p", count: 200), String(repeating: "s", count: 200))
        XCTAssertEqual(bytes(c), 255)
        XCTAssertTrue(c.hasPrefix(String(repeating: "p", count: 200) + "s") && c.hasSuffix(".jpg"))
        let d = name("stem", String(repeating: "p", count: 400))
        XCTAssertEqual(bytes(d), 255)
        XCTAssertTrue(d.hasSuffix("p.jpg"))
        // Within the limit: nothing is cut.
        let exact = String(repeating: "x", count: 255 - 4 - 4 - 1 - 3)
        XCTAssertEqual(name(exact, "abcd", "wxyz"), "abcd" + exact + "wxyz.jpg")
        XCTAssertEqual(bytes(name(exact, "abcd", "wxyz")), 255)
        XCTAssertEqual(name(exact + "q", "abcd", "wxyz"), "abcd" + exact + "wxyz.jpg", "one over: the stem loses its last character")
    }

    // MARK: The sheet

    func testTheExampleFollowsWhatIsTypedAndTheFormat() throws {
        let a = try file("IMG_0042.cr2", in: try folder("In"))
        let m = model([a, try file("IMG_0043.cr2", in: try folder("In2"))])
        XCTAssertEqual(m.fileNameExample, "IMG_0042.jpg")
        m.namePrefix = "Islander_"
        m.nameSuffix = "_web"
        XCTAssertEqual(m.fileNameExample, "Islander_IMG_0042_web.jpg")
        m.format = .png
        XCTAssertEqual(m.fileNameExample, "Islander_IMG_0042_web.png")
        XCTAssertEqual(ExportWords.fileNameExample(m.fileNameExample), "File name: Islander_IMG_0042_web.png")
        XCTAssertEqual(ExportWords.fileNameExample(" "), " ", "no photo: a space, the line keeps its height")
        XCTAssertEqual(model([]).fileNameExample, " ")
    }

    func testEveryFileInAQueueGetsThePrefixAndSuffixAndTheExporterIsAskedForThem() async throws {
        let shoot = try folder("In")
        let files = [try file("a.cr2", in: shoot), try file("b.cr2", in: shoot), try file("c.cr2", in: shoot)]
        let out = try folder("Out")
        let fake = FakeFinalExporter()
        let m = model(files, fake: fake)
        m.chooseDestination(out)
        m.namePrefix = "Islander_"
        m.nameSuffix = "_web"
        await m.settled()
        XCTAssertEqual(m.plan.compactMap(\.target).map(\.lastPathComponent), ["Islander_a_web.jpg", "Islander_b_web.jpg", "Islander_c_web.jpg"])
        await m.run()
        guard case let .finished(summary) = m.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.exported, 3)
        XCTAssertEqual(fake.calls.map(\.target.lastPathComponent), ["Islander_a_web.jpg", "Islander_b_web.jpg", "Islander_c_web.jpg"], "the exporter is asked for these names")
    }

    func testNoPrefixOrSuffixPlansTodaysNames() async throws {
        let shoot = try folder("In")
        let m = model([try file("a.cr2", in: shoot), try file("b.cr2", in: shoot)])
        m.chooseDestination(try folder("Out"))
        await m.settled()
        XCTAssertEqual(m.plan.compactMap(\.target).map(\.lastPathComponent), ["a.jpg", "b.jpg"])
    }

    func testTwoPhotosWithTheSameFinalNameAreNumberedAndATakenNameIsNeverReplaced() async throws {
        let a = try folder("A"), b = try folder("B")
        let out = try folder("Out")
        let taken = out.appending(path: "x_web.jpg")
        try Data([9]).write(to: taken)
        let m = model([try file("IMG.cr2", in: a), try file("img.cr2", in: b), try file("IMG.dng", in: b)])
        m.chooseDestination(out)
        m.nameSuffix = "_web"
        await m.settled()
        XCTAssertEqual(m.plan.compactMap(\.target).map(\.lastPathComponent), ["IMG_web.jpg", "img_web-2.jpg", "IMG_web-3.jpg"],
                       "the same name in a queue is numbered after the suffix, as without one")
        // Empty stems: a prefix alone can make two names the same.
        let n = model([try file("a.cr2", in: a), try file("A.cr2", in: b)])
        n.chooseDestination(try folder("Out2"))
        n.namePrefix = "P_"
        await n.settled()
        XCTAssertEqual(n.plan.compactMap(\.target).map(\.lastPathComponent), ["P_a.jpg", "P_A-2.jpg"])
        // A file already there under the final name: the new one is numbered, the old one untouched.
        let o = model([try file("x.cr2", in: a)])
        o.chooseDestination(out)
        o.nameSuffix = "_web"
        await o.settled()
        XCTAssertEqual(o.plan.compactMap(\.target).map(\.lastPathComponent), ["x_web-2.jpg"])
        await o.run()
        XCTAssertEqual(try Data(contentsOf: taken), Data([9]), "never overwritten")
    }

    func testTheLowResCopyIsNamedLikeTheFile() {
        let low = ExportSheetModel.lowRes(named: ExportSettings(namePrefix: "P_", nameSuffix: "_S"))
        XCTAssertEqual(low.format, .png)
        XCTAssertEqual(ExportFileName.name(of: URL(fileURLWithPath: "/x/a.cr2"), versionName: nil, settings: low), "P_a_S.png")
        XCTAssertEqual(ExportSheetModel.lowRes(named: ExportSettings()), ExportSheetModel.lowResSettings)
    }

    func testPrintRenderKeepsTheNaming() {
        let render = PrintJob.renderSettings(ExportSettings(namePrefix: "P_", nameSuffix: "_S"))
        XCTAssertEqual(ExportFileName.name(of: URL(fileURLWithPath: "/x/a.cr2"), versionName: nil, settings: render), "P_a_S.tif")
    }

    // MARK: Kept values

    func testTheLastPrefixAndSuffixUsedAreKept() async throws {
        let shoot = try folder("In")
        let files = [try file("a.cr2", in: shoot)]
        XCTAssertEqual(model(files).namePrefix, "", "none until typed")
        let m = model(files)
        m.chooseDestination(try folder("Out"))
        m.namePrefix = "Islander_"
        m.nameSuffix = "_web"
        await m.settled()
        await m.run()
        let next = model(files)
        XCTAssertEqual(next.namePrefix, "Islander_")
        XCTAssertEqual(next.nameSuffix, "_web")
    }

    func testTheExportButtonRemembersThePrefixAndSuffixToo() async throws {
        let shoot = try folder("In")
        let files = [try file("a.cr2", in: shoot)]
        let m = model(files)
        m.chooseDestination(try folder("Out"))
        m.namePrefix = "Islander_"
        m.nameSuffix = "_web"
        await m.settled()
        m.start()
        let next = model(files)
        XCTAssertEqual(next.namePrefix, "Islander_")
        XCTAssertEqual(next.nameSuffix, "_web")
    }

    func testKeptValuesLeaveOddStoredThingsAlone() {
        defaults.set("not a dictionary", forKey: ExportFileName.key)
        ExportFileName.remember(prefix: "a", suffix: "b", in: defaults)
        XCTAssertEqual(defaults.string(ExportFileName.key), "not a dictionary", "left as it is")
        XCTAssertEqual(ExportFileName.last(in: defaults).prefix, "")
        defaults.set(["prefix": "p", "suffix": "s", "other": 1], forKey: ExportFileName.key)
        ExportFileName.remember(prefix: "q", suffix: "t", in: defaults)
        let stored = defaults.object(forKey: ExportFileName.key) as? [String: Any]
        XCTAssertEqual(stored?["prefix"] as? String, "q")
        XCTAssertEqual(stored?["other"] as? Int, 1, "another key loses nothing")
        XCTAssertTrue(PreferencesStore.fileOnlyKeys.contains(ExportFileName.key))
    }
}
