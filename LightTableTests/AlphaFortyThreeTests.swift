//
//  AlphaFortyThreeTests.swift
//  LightTableTests
//
//  Alpha 43: Edit in Lightroom Classic through a hand-off file and a small Lightroom plugin. Every command goes to a
//  recording runner that executes nothing, so no app is opened, quit or touched; every folder, including the pointer
//  hand-off's, is a fake one in a temporary folder. The plugin's Lua is only syntax-checked and, for the hand-off
//  reader alone, run with the plain `lua` interpreter (never Lightroom). The install script is checked, never run.
//

import XCTest

/// Records every command and answers from a script; never runs anything.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var commands: [[String]] = []
    var answer: (String, [String]) -> ConnectionTest.Output = { _, _ in ConnectionTest.Output(status: 0) }

    var runner: LightCraft.Runner {
        { [self] executable, arguments in
            let reply = lock.withLock { () -> (String, [String]) -> ConnectionTest.Output in
                commands.append([executable] + arguments)
                return answer
            }
            return reply(executable, arguments)
        }
    }
}

@MainActor
final class AlphaFortyThreeTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private var plugin: URL { repo.appending(path: "tools/lightroom/LightTable.lrdevplugin", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha43-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        try? fm.removeItem(at: root)
    }

    private func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ url: URL) throws -> URL {
        try Data("x".utf8).write(to: url)
        return url
    }

    private struct Setup {
        var shootFolder: URL, dump: URL, finals: URL, pointer: URL, record: Lightroom.Photoshoot
    }

    private func setup() throws -> Setup {
        let shootFolder = try folder("Finals/Wedding")
        let dump = try folder("Photo Dump/Wedding")
        let pointer = root.appending(path: "Application Support/LightTable/lightroom-handoff.txt")
        let record = Lightroom.Photoshoot(name: "Wedding", id: "3F2A-ID", finals: shootFolder.path, folder: shootFolder)
        return Setup(shootFolder: shootFolder, dump: dump, finals: shootFolder, pointer: pointer, record: record)
    }

    // MARK: Settings

    func testTheLightroomAppIsASettingFoundByNameAndKeptInPlacesJSON() throws {
        let places = StoragePlaces(folder: root)
        XCTAssertEqual(places.lightCraft.lightroom, "Adobe Lightroom Classic")
        places.lightCraft.lightroom = "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app"
        XCTAssertEqual(StoragePlaces(folder: root).lightCraft.lightroom, "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app")
        let old = try JSONDecoder().decode(LightCraftSettings.self, from: Data(#"{"app":"/Applications/LightCraft.app","port":7980}"#.utf8))
        XCTAssertEqual(old.lightroom, "Adobe Lightroom Classic", "an alpha 42 places.json keeps the default")
    }

    // MARK: The hand-off

    func testTheHandOffIsPlainKeyValueLines() throws {
        let s = try setup()
        let a = s.dump.appending(path: "IMG_0001.CR3"), b = s.dump.appending(path: "2026-11-15/IMG_0002.RAF")
        XCTAssertEqual(Lightroom.handoff(s.record, files: [a, b]), """
            version=2
            photoshoot=Wedding
            id=3F2A-ID
            collection=Wedding (LightTable)
            finals=\(s.finals.path)
            catalog=
            catalogNFD=
            file=\(a.path)
            file=\(b.path)

            """)
    }

    func testSendWritesTheHandOffBesideTheRecordAndAtThePointerThenOpensLightroom() async throws {
        let s = try setup()
        let a = try file(s.dump.appending(path: "IMG_0001.CR3")), b = try file(s.dump.appending(path: "IMG_0002.CR3"))
        let recorder = Recorder()
        let outcome = await Lightroom.send([a, b], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                           app: "Adobe Lightroom Classic", runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(outcome, .sent("Sent 2 files to Lightroom Classic. In Lightroom: Library › Plug-in Extras › Add LightTable selection."))
        XCTAssertEqual(recorder.commands, [["/usr/bin/open", "-a", "Adobe Lightroom Classic"]], "no files, never a quit")
        let own = s.shootFolder.appending(path: "lightroom-handoff.txt")
        XCTAssertEqual(try String(contentsOf: own, encoding: .utf8), Lightroom.handoff(s.record, files: [a, b]))
        XCTAssertEqual(try String(contentsOf: s.pointer, encoding: .utf8), Lightroom.handoff(s.record, files: [a, b]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: s.pointer.deletingLastPathComponent().path), ["lightroom-handoff.txt"],
                       "nothing else, no temporary file left")
        let one = await Lightroom.send([a], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                       app: "Adobe Lightroom Classic", runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(one, .sent("Sent 1 file to Lightroom Classic. In Lightroom: Library › Plug-in Extras › Add LightTable selection."))
        XCTAssertEqual(try String(contentsOf: s.pointer, encoding: .utf8), Lightroom.handoff(s.record, files: [a]), "replaced, not added to")
    }

    func testSendRefusesFilesOutsideTheWorkingCopyOrNoneAndWritesNothing() async throws {
        let s = try setup()
        let outside = try file(try folder("Elsewhere").appending(path: "IMG_9.CR3"))
        let recorder = Recorder()
        var outcome = await Lightroom.send([outside], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                           app: "Adobe Lightroom Classic", runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(outcome, .refused("IMG_9.CR3 is not in this photoshoot's RAW Workbench folder, so nothing was sent."))
        outcome = await Lightroom.send([], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                       app: "Adobe Lightroom Classic", runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(outcome, .refused("None of the checked originals is in the RAW Workbench now, so nothing was sent."))
        let odd = try file(s.dump.appending(path: "IMG\n1.CR3"))
        outcome = await Lightroom.send([odd], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                       app: "Adobe Lightroom Classic", runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(outcome, .refused("IMG\n1.CR3 has a line break in its name, so nothing was sent."))
        let a = try file(s.dump.appending(path: "IMG_0001.CR3"))
        outcome = await Lightroom.send([a], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                       app: "/Applications/Nowhere/Adobe Lightroom Classic.app", runner: recorder.runner,
                                       exists: { !$0.hasPrefix("/Applications/Nowhere") })
        XCTAssertEqual(outcome, .refused("Lightroom Classic isn't at /Applications/Nowhere/Adobe Lightroom Classic.app. Set where it is in Settings › Photoshoots."))
        XCTAssertEqual(recorder.commands, [])
        XCTAssertFalse(fm.fileExists(atPath: s.pointer.path))
        XCTAssertFalse(fm.fileExists(atPath: s.shootFolder.appending(path: "lightroom-handoff.txt").path))
    }

    func testWhenLightroomDoesNotOpenItSaysWhy() async throws {
        let s = try setup()
        let a = try file(s.dump.appending(path: "IMG_0001.CR3"))
        let recorder = Recorder()
        recorder.answer = { _, _ in ConnectionTest.Output(status: 1, stderr: "Unable to find application named 'Adobe Lightroom Classic'") }
        let outcome = await Lightroom.send([a], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                           app: "Adobe Lightroom Classic", runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(outcome, .refused("Lightroom Classic didn't open: Unable to find application named 'Adobe Lightroom Classic'. Set where it is in Settings › Photoshoots."))
        XCTAssertEqual(recorder.commands.count, 1, "asked once, never retried")
    }

    // MARK: The plugin

    private func tool(_ name: String) throws -> String {
        let path = "/opt/homebrew/bin/\(name)"
        guard fm.isExecutableFile(atPath: path) else { throw XCTSkip("\(name) is not installed") }
        return path
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testEveryPluginFileIsValidLua() throws {
        let luac = try tool("luac")
        let files = try fm.contentsOfDirectory(at: plugin, includingPropertiesForKeys: nil).filter { $0.pathExtension == "lua" }
        XCTAssertEqual(Set(files.map(\.lastPathComponent)), ["Info.lua", "Handoff.lua", "AddSelection.lua", "ExportToFinals.lua", "Finals.lua"])
        for lua in files {
            let result = try run(luac, ["-p", lua.path])
            XCTAssertEqual(result.status, 0, "\(lua.lastPathComponent): \(result.output)")
        }
    }

    func testThePluginReadsTheHandOffLightTableWrites() async throws {
        let lua = try tool("lua")
        let s = try setup()
        let a = try file(s.dump.appending(path: "IMG_0001.CR3")), b = try file(try folder("Photo Dump/Wedding/a=b").appending(path: "IMG 2.RAF"))
        let outcome = await Lightroom.send([a, b], workingCopy: s.dump, photoshoot: s.record, pointer: s.pointer,
                                           app: "Adobe Lightroom Classic", runner: Recorder().runner, exists: { _ in true })
        guard case .sent = outcome else { return XCTFail("\(outcome)") }
        let script = """
            package.path = arg[1] .. '/?.lua;' .. package.path
            local Handoff = require 'Handoff'
            local h, problem = Handoff.read(arg[2])
            if not h then print('PROBLEM ' .. problem) return end
            print(h.version, h.photoshoot, h.collection, h.finals, h.catalog, #h.files)
            for _, f in ipairs(h.files) do print(f) end
            local _, missing = Handoff.read(arg[1] .. '/none.txt')
            print(missing)
            local _, old = Handoff.parse('version=3\\nfile=/x\\n')
            print(old)
            """
        let ran = try run(lua, ["-", plugin.path, s.pointer.path], stdin: script)
        XCTAssertEqual(ran.status, 0, ran.output)
        XCTAssertEqual(ran.output, """
            2\tWedding\tWedding (LightTable)\t\(s.finals.path)\t\t2
            \(a.path)
            \(b.path)
            LightTable hasn't sent anything to Lightroom yet. In LightTable, check the originals and choose Edit in… › Lightroom Classic.
            This selection was sent by a newer LightTable (hand-off version 3). Update the LightTable plugin.

            """)
    }

    private func run(_ executable: String, _ arguments: [String], stdin: String) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testThePluginDeclaresItselfAndExportsOnlyIntoFinalsAsDecided() throws {
        let info = try String(contentsOf: plugin.appending(path: "Info.lua"), encoding: .utf8)
        for needed in ["LrToolkitIdentifier = 'com.hyperhumans.lighttable'", "LrPluginName = 'LightTable'", "LrSdkMinimumVersion = 6.0",
                       "LrLibraryMenuItems", "title = 'Add LightTable selection'", "title = 'Export LightTable collection to Finals'"] {
            XCTAssertTrue(info.contains(needed), needed)
        }
        let export = try String(contentsOf: plugin.appending(path: "ExportToFinals.lua"), encoding: .utf8)
        for needed in ["LR_export_destinationType = 'specificFolder'", "LR_export_destinationPathPrefix = temporary",
                       "LR_export_useSubfolder = false", "LR_format = 'JPEG'", "LR_jpeg_quality = Finals.jpegQuality", "LR_export_colorSpace = 'sRGB'",
                       "LR_export_bitDepth = 8", "LR_size_doConstrain = false", "LR_collisionHandling = 'rename'",
                       "LR_reimportExportedPhoto = false", "LR_removeLocationMetadata = false", "LR_export_postProcessing = 'doNothing'",
                       "LrFileUtils.exists(finals) ~= 'directory'"] {
            XCTAssertTrue(export.contains(needed), needed)
        }
        XCTAssertFalse(export.contains("withWriteAccessDo"), "exporting changes nothing in Lightroom's records")
        XCTAssertFalse(export.contains("'overwrite'"), "no-overwrite B: Lightroom never replaces a file")
        let add = try String(contentsOf: plugin.appending(path: "AddSelection.lua"), encoding: .utf8)
        // Alpha 46: a task with a failure handler, no longer a bare LrTasks.startAsyncTask.
        for needed in ["LrFunctionContext.postAsyncTaskWithContext", "withWriteAccessDo", "addPhoto", "findPhotoByPath", "createCollection"] {
            XCTAssertTrue(add.contains(needed), needed)
        }
        for lua in [info, export, add] {
            XCTAssertFalse(lua.contains(".lrcat"), "never names a catalogue file")
        }
    }

    func testTheInstallScriptIsValidRefusesWhileLightroomRunsAndCopiesOnlyThePlugin() throws {
        let script = repo.appending(path: "tools/lightroom/install-plugin.sh")
        XCTAssertTrue(fm.isExecutableFile(atPath: script.path))
        let checked = try run("/bin/sh", ["-n", script.path])
        XCTAssertEqual(checked.status, 0, checked.output)
        let text = try String(contentsOf: script, encoding: .utf8)
        XCTAssertTrue(text.contains(#"pgrep -x "Adobe Lightroom Classic""#))
        XCTAssertTrue(text.contains(#"$HOME/Library/Application Support/Adobe/Lightroom/Modules"#))
        XCTAssertTrue(text.contains("ditto"))
        for never in ["rm ", "lrcat", "kill", "osascript", "open "] { XCTAssertFalse(text.contains(never), never) }
    }
}
