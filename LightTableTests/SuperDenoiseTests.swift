//
//  SuperDenoiseTests.swift
//  LightTableTests
//
//  Slice RF1, Super Denoise: tqdm parsing and the expected total, the argument arrays, the paths, the setup plan, and
//  the runner against a fake launcher (no Python, no network, no real photos; temporary folders only, nothing deleted).
//

import Foundation
import ImageIO
import LightTableKit
import XCTest

final class SuperDenoiseTests: XCTestCase {
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    // MARK: Tiles and progress

    func testTileCountMatchesRawForgeOnTheTestPhoto() {
        // The spike's 5D Mark III CR2: 5796 x 3870 visible, and tqdm ended on 300it for all three models.
        XCTAssertEqual(SuperDenoiseTiles.tiles(along: 5796), 30)
        XCTAssertEqual(SuperDenoiseTiles.tiles(along: 3870), 20)
        XCTAssertEqual(SuperDenoiseTiles.expectedCount(width: 5796, height: 3870), 300)
    }

    func testTilesAlongASideFollowTheTilingModule() {
        XCTAssertEqual(SuperDenoiseTiles.tiles(along: 100), 1)
        XCTAssertEqual(SuperDenoiseTiles.tiles(along: 256), 1)
        XCTAssertEqual(SuperDenoiseTiles.tiles(along: 448), 2)
        XCTAssertEqual(SuperDenoiseTiles.tiles(along: 449), 3)
        XCTAssertEqual(SuperDenoiseTiles.expectedCount(width: 449, height: 256), 2)
        XCTAssertNil(SuperDenoiseTiles.expectedCount(width: 0, height: 3870))
    }

    func testLastCountReadsTheNewestTqdmLineAndSkipsWarnings() {
        let stderr = "2026-11-30 01:34:41.823 Python[543:7933838] [W:onnxruntime:, coreml_execution_provider.cc:141] 20 nodes\n\n"
            + "0it [00:00, ?it/s]\r4it [00:00, 32.00it/s]\r8it [00:00, 33.93it/s]"
        XCTAssertEqual(SuperDenoiseTiles.lastCount(in: stderr), 8)
        XCTAssertEqual(SuperDenoiseTiles.lastCount(in: "300it [00:11,  5.04it/s]\r300it [00:11, 26.00it/s]\n"), 300)
        XCTAssertNil(SuperDenoiseTiles.lastCount(in: "[W:onnxruntime:, 21 nodes supported]\n"))
        XCTAssertNil(SuperDenoiseTiles.lastCount(in: ""))
    }

    func testFractionIsClampedAndIndeterminateWithoutATotal() {
        XCTAssertEqual(SuperDenoiseTiles.fraction(count: 150, expected: 300), 0.5)
        XCTAssertEqual(SuperDenoiseTiles.fraction(count: 400, expected: 300), 1)
        XCTAssertEqual(SuperDenoiseTiles.fraction(count: 0, expected: 300), 0)
        XCTAssertNil(SuperDenoiseTiles.fraction(count: 10, expected: nil))
        XCTAssertNil(SuperDenoiseTiles.fraction(count: nil, expected: 300))
        XCTAssertNil(SuperDenoiseTiles.fraction(count: 10, expected: 0))
    }

    // MARK: Commands

    func testDenoiseCommandIsAnArgumentArrayWithTheChosenModel() {
        let venv = URL(fileURLWithPath: "/Engine/RawForge/venv")
        let raw = URL(fileURLWithPath: "/Photos/A shoot day/IMG 1.CR2")
        let out = URL(fileURLWithPath: "/Photos/A shoot day/.IMG 1.tmp.dng")
        let light = SuperDenoiseCommand.denoise(venv: venv, raw: raw, output: out, quality: .light)
        XCTAssertEqual(light.executable.path, "/Engine/RawForge/venv/bin/rawforgeonnx")
        XCTAssertEqual(light.arguments, ["TreeNetDenoiseLight", "/Photos/A shoot day/IMG 1.CR2", "/Photos/A shoot day/.IMG 1.tmp.dng",
                                         "--cfa", "--device", "cpu", "--tile_size", "256"])
        XCTAssertEqual(SuperDenoiseCommand.denoise(venv: venv, raw: raw, output: out, quality: .high).arguments.first, "TreeNetDenoise")
        XCTAssertFalse(SuperDenoiseQuality.allCases.map { $0.model(for: .bayer) }.contains("TreeNetDenoiseHeavy"))
    }

    func testFinishCommandRunsTheScriptIsolatedWithTheVenvPython() {
        let venv = URL(fileURLWithPath: "/Engine/RawForge/venv")
        let finish = SuperDenoiseCommand.finish(venv: venv, script: URL(fileURLWithPath: "/App/RawForge/finish_dng.py"),
                                                raw: URL(fileURLWithPath: "/P/a.CR2"), denoised: URL(fileURLWithPath: "/P/.a.d.dng"),
                                                output: URL(fileURLWithPath: "/P/.a.f.dng"))
        XCTAssertEqual(finish.executable.path, "/Engine/RawForge/venv/bin/python3")
        XCTAssertEqual(finish.arguments, ["-I", "/App/RawForge/finish_dng.py", "/P/a.CR2", "/P/.a.d.dng", "/P/.a.f.dng"])
        let coloured = SuperDenoiseCommand.finish(venv: venv, script: URL(fileURLWithPath: "/App/RawForge/finish_dng.py"),
                                                  raw: URL(fileURLWithPath: "/P/a.CR2"), denoised: URL(fileURLWithPath: "/P/.a.d.dng"),
                                                  output: URL(fileURLWithPath: "/P/.a.f.dng"), colour: URL(fileURLWithPath: "/P/.a.c.dng"))
        XCTAssertEqual(coloured.arguments.last, "/P/.a.c.dng", "ND-TONE: the engine's DNG of the RAW, for its colour tags")
    }

    func testChildEnvironmentAddsHomebrewAndDropsPythonSettings() {
        let child = SuperDenoiseCommand.environment(from: ["PATH": "/usr/bin:/bin", "PYTHONPATH": "/x", "PYTHONHOME": "/y", "HOME": "/Users/a"])
        XCTAssertEqual(child["PATH"], "/usr/bin:/bin:/opt/homebrew/bin")
        XCTAssertNil(child["PYTHONPATH"])
        XCTAssertNil(child["PYTHONHOME"])
        XCTAssertEqual(child["HOME"], "/Users/a")
        XCTAssertEqual(SuperDenoiseCommand.environment(from: ["PATH": "/opt/homebrew/bin:/usr/bin"])["PATH"], "/opt/homebrew/bin:/usr/bin")
        XCTAssertNotNil(SuperDenoiseCommand.environment(from: [:])["PATH"])
    }

    // MARK: Paths

    func testDerivedDNGSitsBesideTheRaw() {
        let raw = URL(fileURLWithPath: "/Photos/Day one/IMG_0001.CR2")
        XCTAssertEqual(SuperDenoisePaths.derived(for: raw).path, "/Photos/Day one/IMG_0001.superdenoise.dng")
        let temporary = SuperDenoisePaths.temporary(for: raw, stage: "denoised", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        XCTAssertEqual(temporary.deletingLastPathComponent().path, "/Photos/Day one")
        XCTAssertEqual(temporary.lastPathComponent, ".IMG_0001.superdenoise-00000000-0000-0000-0000-000000000001.denoised.dng")
        XCTAssertNotEqual(SuperDenoisePaths.temporary(for: raw, stage: "denoised"), SuperDenoisePaths.temporary(for: raw, stage: "denoised"))
    }

    func testVenvLivesInLightTablesOwnEngineFolder() {
        let config = URL(fileURLWithPath: "/Support/LightTable/Engine", isDirectory: true)
        XCTAssertEqual(SuperDenoisePaths.venv(in: config).path, "/Support/LightTable/Engine/RawForge/venv")
        // Tests get a throwaway engine folder, never the real Application Support.
        XCTAssertTrue(EmbeddedRenderEngine.configFolder.path.hasPrefix(fm.testTemporaryDirectory.path))
    }

    func testTheFinishingScriptIsInTheRepoAndBundledAsAFolder() throws {
        let script = repo.appending(path: "Resources/RawForge/finish_dng.py")
        let text = try String(contentsOf: script, encoding: .utf8)
        XCTAssertTrue(text.contains("def main(argv)"))
        XCTAssertTrue(text.contains("return 3"), "exit status 3 is the runner's unsupported photo")
        XCTAssertTrue(text.contains("FINISH_MARK = \"\(SuperDenoisePaths.finishMark)\""), "the script marks what the runner checks")
        let spec = try String(contentsOf: repo.appending(path: "project.yml"), encoding: .utf8)
        XCTAssertTrue(spec.contains("- path: Resources/RawForge"))
    }

    // MARK: Setup

    func testFindPythonPrefersThreeTwelveThenHomebrew() {
        func only(_ paths: String...) -> (String) -> Bool { { paths.contains($0) } }
        XCTAssertEqual(SuperDenoiseSetup.findPython(path: "/usr/local/bin:/usr/bin",
                                                    isExecutable: only("/usr/local/bin/python3.11", "/opt/homebrew/bin/python3.12"))?.path,
                       "/opt/homebrew/bin/python3.12")
        XCTAssertEqual(SuperDenoiseSetup.findPython(path: "/usr/local/bin", isExecutable: only("/usr/local/bin/python3.11"))?.path,
                       "/usr/local/bin/python3.11")
        XCTAssertEqual(SuperDenoiseSetup.findPython(path: nil, isExecutable: only("/opt/homebrew/bin/python3.11"))?.path,
                       "/opt/homebrew/bin/python3.11")
        XCTAssertNil(SuperDenoiseSetup.findPython(path: "/usr/bin", isExecutable: only("/usr/bin/python3")))
    }

    func testSetupCommandsPinRawForge() {
        let python = URL(fileURLWithPath: "/opt/homebrew/bin/python3.12")
        let venv = URL(fileURLWithPath: "/E/RawForge/venv")
        XCTAssertEqual(SuperDenoiseSetup.command(.createVenv, python: python, venv: venv),
                       SuperDenoiseCommand(executable: python, arguments: ["-m", "venv", "/E/RawForge/venv"]))
        XCTAssertEqual(SuperDenoiseSetup.command(.installPackages, python: python, venv: venv),
                       SuperDenoiseCommand(executable: URL(fileURLWithPath: "/E/RawForge/venv/bin/pip"),
                                           arguments: ["install", "--disable-pip-version-check", "rawforgeonnx[cpu]==0.3.4", "rawpy"]))
        XCTAssertEqual(SuperDenoiseSetup.command(.checkVersion, python: python, venv: venv).arguments, ["show", "rawforgeonnx"])
        XCTAssertEqual(SuperDenoiseSetup.version(fromPipShow: "Name: rawforgeonnx\nVersion: 0.3.4\nSummary: x\n"), "0.3.4")
        XCTAssertNil(SuperDenoiseSetup.version(fromPipShow: "WARNING: Package(s) not found: rawforgeonnx\n"))
    }

    // MARK: Runner

    func testRunDenoisesThenFinishesAndMovesTheResultIntoPlace() async throws {
        let bed = try TestBed()
        let progress = Recorder<SuperDenoiseProgress>()
        let launcher = FakeLauncher { command, stderr in
            if command.executable.lastPathComponent == "rawforgeonnx" {
                for piece in ["0it [00:00, ?it/s]", "\r150it [00:05, 30it/s]", "\r300it [00:11, 26.00it/s]"] { stderr(piece) }
            }
            return try FakeLauncher.writeOutput(of: command)
        }
        let runner = bed.runner(launcher)
        let result = try await runner.run(raw: bed.raw, quality: .high, size: (5796, 3870)) { progress.add($0) }

        XCTAssertEqual(result, SuperDenoisePaths.derived(for: bed.raw))
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "finished")
        let commands = launcher.commands
        XCTAssertEqual(commands.map(\.executable.lastPathComponent), ["rawforgeonnx", "python3"])
        XCTAssertEqual(commands[0].arguments[0], "TreeNetDenoise")
        XCTAssertEqual(commands[1].arguments[1], bed.script.path)
        XCTAssertEqual(commands[1].arguments[3], commands[0].arguments[2], "the finish reads what RawForge wrote")
        let colour = URL(fileURLWithPath: commands[1].arguments[5])
        XCTAssertTrue(colour.lastPathComponent.hasSuffix(".colour.dng"), "and the engine's DNG of the RAW (ND-TONE)")
        XCTAssertEqual(bed.colours.items, [bed.raw])
        // The denoised and colour temporaries went to the (test) Trash; nothing hidden is left beside the RAW.
        XCTAssertEqual(bed.trashed.items.map(\.lastPathComponent),
                       [URL(fileURLWithPath: commands[0].arguments[2]).lastPathComponent, colour.lastPathComponent])
        XCTAssertEqual(try bed.hiddenFilesBesideRaw(), [])

        let steps = progress.items
        XCTAssertEqual(steps.first, SuperDenoiseProgress(phase: .denoising, fraction: 0))
        XCTAssertTrue(steps.contains(SuperDenoiseProgress(phase: .denoising, fraction: 0.5 * SuperDenoiseRunner.denoiseShare)))
        XCTAssertEqual(steps.last, SuperDenoiseProgress(phase: .finishing, fraction: 1))
        XCTAssertEqual(steps.last?.text, "Finishing")
    }

    func testWithoutASizeTheBarIsIndeterminateWhileDenoising() async throws {
        let bed = try TestBed()
        let progress = Recorder<SuperDenoiseProgress>()
        let launcher = FakeLauncher { command, stderr in
            stderr("120it [00:05, 30it/s]")
            return try FakeLauncher.writeOutput(of: command)
        }
        try await bed.runner(launcher).run(raw: bed.raw) { progress.add($0) }
        XCTAssertTrue(progress.items.filter { $0.phase == .denoising }.allSatisfy { $0.fraction == nil })
    }

    func testAFreshResultIsReturnedWithoutRunning() async throws {
        let bed = try TestBed()
        let derived = SuperDenoisePaths.derived(for: bed.raw)
        try Self.writeTIFF(to: derived, description: SuperDenoisePaths.finishMark)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: bed.raw.path)
        let launcher = FakeLauncher { command, _ in try FakeLauncher.writeOutput(of: command) }
        let result = try await bed.runner(launcher).run(raw: bed.raw)
        XCTAssertEqual(result, derived)
        XCTAssertEqual(launcher.commands, [])
    }

    /// ND-TONE: a result finished before the RAW's colour was carried over develops darker and off-white: made again.
    func testAResultWithoutTheFinishMarkIsMadeAgain() async throws {
        let bed = try TestBed()
        let derived = SuperDenoisePaths.derived(for: bed.raw)
        try Self.writeTIFF(to: derived, description: "{\"shape\": [4, 4]}")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: bed.raw.path)
        XCTAssertFalse(SuperDenoiseRunner.isFresh(derived, for: bed.raw))
        let launcher = FakeLauncher { command, _ in try FakeLauncher.writeOutput(of: command) }
        try await bed.runner(launcher).run(raw: bed.raw)
        XCTAssertEqual(launcher.commands.count, 2)
        XCTAssertEqual(try String(contentsOf: derived, encoding: .utf8), "finished")
    }

    func testAFailedColourReadStopsBeforeFinishingAndLeavesNothingBehind() async throws {
        let bed = try TestBed()
        let launcher = FakeLauncher { command, _ in try FakeLauncher.writeOutput(of: command) }
        let runner = bed.runner(launcher, python: bed.python, colour: { _, _ in throw RenderEngineError.other("no engine") })
        await assertThrows(SuperDenoiseError.failed(step: "reading the photo's colour", status: 1, detail: #"other("no engine")"#)) {
            try await runner.run(raw: bed.raw)
        }
        XCTAssertEqual(launcher.commands.map(\.executable.lastPathComponent), ["rawforgeonnx"])
        XCTAssertFalse(fm.fileExists(atPath: SuperDenoisePaths.derived(for: bed.raw).path))
        XCTAssertEqual(try bed.hiddenFilesBesideRaw(), [])
    }

    func testAStaleResultIsReplaced() async throws {
        let bed = try TestBed()
        let derived = SuperDenoisePaths.derived(for: bed.raw)
        try Data("old".utf8).write(to: derived)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: derived.path)
        let launcher = FakeLauncher { command, _ in try FakeLauncher.writeOutput(of: command) }
        try await bed.runner(launcher).run(raw: bed.raw)
        XCTAssertEqual(launcher.commands.count, 2)
        XCTAssertEqual(try String(contentsOf: derived, encoding: .utf8), "finished")
    }

    func testMissingPythonVenvOrScriptAreClearErrors() async throws {
        let bed = try TestBed(venv: false)
        let launcher = FakeLauncher { command, _ in try FakeLauncher.writeOutput(of: command) }
        await assertThrows(SuperDenoiseError.notSetUp) { try await bed.runner(launcher).run(raw: bed.raw) }
        await assertThrows(SuperDenoiseError.pythonMissing) { try await bed.runner(launcher, python: nil).run(raw: bed.raw) }
        await assertThrows(SuperDenoiseError.pythonMissing) { try await bed.runner(launcher, python: nil).setUp() }
        let scriptless = SuperDenoiseRunner(launcher: launcher, configFolder: bed.config, script: bed.folder.appending(path: "none.py"),
                                            python: { nil }, discard: { _ in })
        await assertThrows(SuperDenoiseError.scriptMissing) { try await scriptless.run(raw: bed.raw) }
        XCTAssertEqual(launcher.commands, [])
    }

    func testAnUnsupportedPhotoLeavesNothingBehind() async throws {
        let bed = try TestBed()
        let launcher = FakeLauncher { command, _ in
            let exit = try FakeLauncher.writeOutput(of: command)
            return command.executable.lastPathComponent == "python3"
                ? SuperDenoiseExit(status: 3, standardErrorTail: "unsupported: CFA layout differs") : exit
        }
        await assertThrows(SuperDenoiseError.unsupportedPhoto("unsupported: CFA layout differs")) { try await bed.runner(launcher).run(raw: bed.raw) }
        XCTAssertFalse(fm.fileExists(atPath: SuperDenoisePaths.derived(for: bed.raw).path))
        XCTAssertEqual(try bed.hiddenFilesBesideRaw(), [])
        XCTAssertEqual(bed.trashed.items.count, 3)
    }

    func testAFailedDenoiseReportsItsStderr() async throws {
        let bed = try TestBed()
        let launcher = FakeLauncher { _, _ in SuperDenoiseExit(status: 1, standardErrorTail: "Traceback: out of memory") }
        await assertThrows(SuperDenoiseError.failed(step: "denoising", status: 1, detail: "Traceback: out of memory")) {
            try await bed.runner(launcher).run(raw: bed.raw)
        }
        XCTAssertEqual(launcher.commands.count, 1)
    }

    func testCancelStopsTheRunAndTrashesThePartialFile() async throws {
        let bed = try TestBed()
        let launcher = FakeLauncher.blocking()
        let runner = bed.runner(launcher)
        let job = Task { try await runner.run(raw: bed.raw) }
        try await launcher.waitForStart()
        await runner.cancel()
        do {
            _ = try await job.value
            XCTFail("a cancelled run returned")
        } catch is CancellationError {}
        XCTAssertFalse(fm.fileExists(atPath: SuperDenoisePaths.derived(for: bed.raw).path))
        XCTAssertEqual(try bed.hiddenFilesBesideRaw(), [])
        XCTAssertEqual(bed.trashed.items.count, 1)
    }

    // MARK: DENOISE-EXPORT: one at a time, in turn, and shared

    func testAnotherPhotoWaitsItsTurn() async throws {
        let bed = try TestBed()
        let (gate, other) = (Gate(), try bed.another("IMG_0002.CR2"))
        let launcher = FakeLauncher.gated(gate)
        let runner = bed.runner(launcher)
        let first = Task { try await runner.run(raw: bed.raw) }
        try await launcher.waitForStart()
        let second = Task { try await runner.run(raw: other) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(launcher.commands.count, 1, "the second waits, it is neither refused nor run beside the first")
        gate.open()
        let made = [try await first.value, try await second.value]
        XCTAssertEqual(made, [bed.raw, other].map { SuperDenoisePaths.derived(for: $0) })
        XCTAssertEqual(launcher.commands.map(\.executable.lastPathComponent), ["rawforgeonnx", "python3", "rawforgeonnx", "python3"],
                       "the first is finished before the second starts")
    }

    func testCancellingAWaitingJobLeavesTheRunningOneAlone() async throws {
        let bed = try TestBed()
        let (gate, other) = (Gate(), try bed.another("IMG_0002.CR2"))
        let launcher = FakeLauncher.gated(gate)
        let runner = bed.runner(launcher)
        let first = Task { try await runner.run(raw: bed.raw) }
        try await launcher.waitForStart()
        let second = Task { try await runner.run(raw: other) }
        try await Task.sleep(for: .milliseconds(100))
        second.cancel()
        await assertCancelled { _ = try await second.value }
        gate.open()
        _ = try await first.value
        XCTAssertEqual(launcher.commands.count, 2, "the cancelled one never started")
        XCTAssertFalse(fm.fileExists(atPath: SuperDenoisePaths.derived(for: other).path))
    }

    /// The editor's row and an export on the same photo: leaving the photo doesn't take the export's file away.
    func testTheSamePhotoIsOneJobThatOutlivesTheFirstToLeave() async throws {
        let bed = try TestBed()
        let gate = Gate()
        let launcher = FakeLauncher.gated(gate)
        let runner = bed.runner(launcher)
        let row = Task { try await runner.run(raw: bed.raw) }
        try await launcher.waitForStart()
        let heard = Recorder<SuperDenoiseProgress>()
        let export = Task { try await runner.run(raw: bed.raw) { heard.add($0) } }
        for _ in 0..<500 where heard.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(heard.items.isEmpty, "one who joins late hears where the job is")
        row.cancel()
        await assertCancelled { _ = try await row.value }
        gate.open()
        let made = try await export.value
        XCTAssertEqual(try String(contentsOf: made, encoding: .utf8), "finished")
        XCTAssertEqual(launcher.commands.count, 2, "denoised once")
    }

    func testTheLastToLeaveStopsTheRun() async throws {
        let bed = try TestBed()
        let launcher = FakeLauncher.blocking()
        let runner = bed.runner(launcher)
        let job = Task { try await runner.run(raw: bed.raw) }
        try await launcher.waitForStart()
        job.cancel()
        await assertCancelled { _ = try await job.value }
        XCTAssertEqual(try bed.hiddenFilesBesideRaw(), [], "its partial file is in the Trash before the caller hears back")
        XCTAssertEqual(bed.trashed.items.count, 1)
    }

    func testAnExportMakesAMissingFileAndRemakesAStaleOne() async throws {
        let bed = try TestBed()
        let text = SuperDenoiseSettings(on: true, amount: 46).json
        let derived = SuperDenoisePaths.derived(for: bed.raw)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: bed.raw.path)
        let launcher = FakeLauncher { command, _ in
            let exit = try FakeLauncher.writeOutput(of: command)
            if command.executable.lastPathComponent == "python3" {
                try SuperDenoiseTests.writeTIFF(to: URL(fileURLWithPath: command.arguments[4]), description: SuperDenoisePaths.finishMark)
            }
            return exit
        }
        let runner = bed.runner(launcher)
        for state in ["missing", "stale"] {
            if state == "stale" { try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: derived.path) }
            guard case .make = await SuperDenoiseExportPlan.live(bed.raw, text: text) else { return XCTFail("\(state): to be made") }
            let made = await SuperDenoiseExport.make(bed.raw, runner: runner, size: { _ in nil })
            XCTAssertEqual(made, .made, state)
            let plan = await SuperDenoiseExportPlan.live(bed.raw, text: text)
            XCTAssertEqual(plan, .blend(derived: derived, t: 0.46), state)
        }
        XCTAssertEqual(launcher.commands.count, 4)
    }

    func testAnExportWaitsForAnotherPhotoAndItsCancelLeavesThatAlone() async throws {
        let bed = try TestBed()
        let (gate, other) = (Gate(), try bed.another("IMG_0002.CR2"))
        let launcher = FakeLauncher.gated(gate)
        let runner = bed.runner(launcher)
        let row = Task { try await runner.run(raw: bed.raw) }
        try await launcher.waitForStart()
        let run = ExportRun()
        let export = Task { await ExportRun.$current.withValue(run) { await SuperDenoiseExport.make(other, runner: runner, size: { _ in nil }) } }
        for _ in 0..<500 where run.words == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(run.words, "Denoising IMG_0002.CR2…")
        run.stop()
        let made = await export.value
        XCTAssertEqual(made, .stopped)
        XCTAssertTrue(run.stoppedDenoising)
        XCTAssertNil(run.words)
        gate.open()
        _ = try await row.value
        XCTAssertEqual(launcher.commands.count, 2, "only the row's photo was denoised, and to the end")
    }

    func testAFailedDenoiseIsSaidPlainlyAndNotTriedTwiceInOneExport() async throws {
        let bed = try TestBed()
        let launcher = FakeLauncher { _, _ in SuperDenoiseExit(status: 1, standardErrorTail: "MemoryError") }
        let runner = bed.runner(launcher)
        let made = await ExportRun.$current.withValue(ExportRun()) {
            [await SuperDenoiseExport.make(bed.raw, runner: runner, size: { _ in nil }),
             await SuperDenoiseExport.make(bed.raw, runner: runner, size: { _ in nil })]
        }
        let words = "Neural Denoise ran out of memory. Close other apps and try again."
        XCTAssertEqual(made, [.failed(words), .failed(words)])
        XCTAssertEqual(launcher.commands.count, 1)
    }

    func testSetUpMakesTheVenvInstallsAndChecksTheVersion() async throws {
        let bed = try TestBed(venv: false)
        let progress = Recorder<SuperDenoiseProgress>()
        let launcher = FakeLauncher { command, _ in
            SuperDenoiseExit(status: 0, standardOutput: command.arguments.first == "show" ? "Name: rawforgeonnx\nVersion: 0.3.4\n" : "")
        }
        try await bed.runner(launcher).setUp { progress.add($0) }
        let venv = SuperDenoisePaths.venv(in: bed.config)
        XCTAssertEqual(launcher.commands, SuperDenoiseSetup.Step.allCases.map { SuperDenoiseSetup.command($0, python: bed.python, venv: venv) })
        XCTAssertTrue(progress.items.allSatisfy { $0.phase == .settingUp && $0.text == "Setting up" })
        XCTAssertEqual(progress.items.last?.fraction, 1)
    }

    func testSetUpRefusesAnotherRawForgeVersion() async throws {
        let bed = try TestBed(venv: false)
        let launcher = FakeLauncher { command, _ in
            SuperDenoiseExit(status: 0, standardOutput: command.arguments.first == "show" ? "Version: 0.3.3\n" : "")
        }
        await assertThrows(SuperDenoiseError.wrongVersion("0.3.3")) { try await bed.runner(launcher).setUp() }
    }


    // MARK: ND-XT: X-Trans (Fujifilm RAF) and readable failures

    func testModelChoiceFollowsTheSensor() {
        XCTAssertEqual(SuperDenoiseQuality.light.model(for: .bayer), "TreeNetDenoiseLight")
        XCTAssertEqual(SuperDenoiseQuality.high.model(for: .bayer), "TreeNetDenoise")
        XCTAssertEqual(SuperDenoiseQuality.light.model(for: .xTrans), "TreeNetDenoiseXTrans")
        XCTAssertEqual(SuperDenoiseQuality.high.model(for: .xTrans), "TreeNetDenoiseXTrans")
        let venv = URL(fileURLWithPath: "/E/venv")
        let raf = URL(fileURLWithPath: "/P/DSCF6996.RAF")
        let out = URL(fileURLWithPath: "/P/.out.dng")
        XCTAssertEqual(SuperDenoiseCommand.denoise(venv: venv, raw: raf, output: out, quality: .light, sensor: .xTrans).arguments,
                       ["TreeNetDenoiseXTrans", "/P/DSCF6996.RAF", "/P/.out.dng", "--cfa", "--device", "cpu", "--tile_size", "256"])
        XCTAssertEqual(SuperDenoiseCommand.probe(venv: venv, script: URL(fileURLWithPath: "/R/finish_dng.py"), raw: raf),
                       SuperDenoiseCommand(executable: URL(fileURLWithPath: "/E/venv/bin/python3"),
                                           arguments: ["-I", "/R/finish_dng.py", "--cfa", "/P/DSCF6996.RAF"]))
    }

    func testOnlyFujifilmAndDNGFilesAreProbedAndTheProbeIsRead() {
        XCTAssertTrue(SuperDenoiseSensor.needsProbe(URL(fileURLWithPath: "/P/DSCF6996.RAF")))
        XCTAssertTrue(SuperDenoiseSensor.needsProbe(URL(fileURLWithPath: "/P/a.raf")))
        XCTAssertTrue(SuperDenoiseSensor.needsProbe(URL(fileURLWithPath: "/P/a.dng")))
        for name in ["5DM39758.CR2", "a.NEF", "a.ARW", "a.CR3"] {
            XCTAssertFalse(SuperDenoiseSensor.needsProbe(URL(fileURLWithPath: "/P/\(name)")), name)
        }
        XCTAssertEqual(SuperDenoiseSensor(probeOutput: "{\"cfa\": [6, 6]}\n"), .xTrans)
        XCTAssertEqual(SuperDenoiseSensor(probeOutput: "noise\n{\"cfa\": [2, 2]}"), .bayer)
        XCTAssertNil(SuperDenoiseSensor(probeOutput: "{\"cfa\": [4, 4]}"))
        XCTAssertNil(SuperDenoiseSensor(probeOutput: ""))
        // The X-T2 RAF: 6032 x 4032 visible, 32 x 21 tiles, one tile per tqdm count (RawForge printed 672it).
        XCTAssertEqual(SuperDenoiseTiles.expectedCount(width: 6032, height: 4032, sensor: .xTrans), 672)
        XCTAssertEqual(SuperDenoiseTiles.expectedCount(width: 6032, height: 4032, sensor: .bayer), 336)
    }

    func testARAFIsProbedAndDenoisedWithTheXTransModel() async throws {
        let bed = try TestBed(rawName: "DSCF6996.RAF")
        let progress = Recorder<SuperDenoiseProgress>()
        let launcher = FakeLauncher { command, stderr in
            if command.executable.lastPathComponent == "rawforgeonnx" { stderr("336it [00:10, 31it/s]") }
            return try FakeLauncher.writeOutput(of: command, cfa: [6, 6])
        }
        let result = try await bed.runner(launcher).run(raw: bed.raw, quality: .high, size: (6032, 4032)) { progress.add($0) }
        XCTAssertEqual(result, SuperDenoisePaths.derived(for: bed.raw))
        let commands = launcher.commands
        XCTAssertEqual(commands.map(\.executable.lastPathComponent), ["python3", "rawforgeonnx", "python3"])
        XCTAssertEqual(commands[0].arguments, ["-I", bed.script.path, "--cfa", bed.raw.path])
        XCTAssertEqual(commands[1].arguments[0], "TreeNetDenoiseXTrans")
        XCTAssertTrue(progress.items.contains(SuperDenoiseProgress(phase: .denoising, fraction: 0.5 * SuperDenoiseRunner.denoiseShare)),
                      "the bar counts one tile per step for X-Trans")
    }

    func testABayerRAFKeepsTheBayerModel() async throws {
        let bed = try TestBed(rawName: "DSCF0001.RAF")
        let launcher = FakeLauncher { command, _ in try FakeLauncher.writeOutput(of: command, cfa: [2, 2]) }
        try await bed.runner(launcher).run(raw: bed.raw)
        XCTAssertEqual(launcher.commands.map { $0.arguments.first }, ["-I", "TreeNetDenoiseLight", "-I"])
    }

    func testAnUnsupportedSensorStopsBeforeDenoising() async throws {
        let bed = try TestBed(rawName: "DSCF0001.RAF")
        let launcher = FakeLauncher { _, _ in
            SuperDenoiseExit(status: 3, standardErrorTail: "unsupported: only Bayer (2x2) and X-Trans (6x6) sensors are supported")
        }
        let expected = SuperDenoiseError.unsupportedPhoto("unsupported: only Bayer (2x2) and X-Trans (6x6) sensors are supported")
        await assertThrows(expected) { try await bed.runner(launcher).run(raw: bed.raw) }
        XCTAssertEqual(launcher.commands.count, 1)
        XCTAssertEqual(expected.errorDescription,
                       "Neural Denoise cannot finish this photo: only Bayer (2x2) and X-Trans (6x6) sensors are supported.")
    }

    /// RawForge 0.3.4's real stderr when a Bayer model meets a RAF (DSCF6996.RAF, before ND-XT).
    static let bayerPatternTraceback = """
        Traceback (most recent call last):
          File "/venv/bin/rawforgeonnx", line 8, in <module>
            sys.exit(main())
          File "/venv/lib/python3.12/site-packages/RawHandler/RawHandler.py", line 268, in __new__
            raise ValueError("Unsupported Bayer pattern")
        ValueError: Unsupported Bayer pattern
        """

    /// RawForge 0.3.4's real stderr for XFormerXTrans2 (an onnxruntime type error).
    static let onnxTraceback = """
        Traceback (most recent call last):
          File "/venv/lib/python3.12/site-packages/RawForge/application/InferenceWorker.py", line 78, in _tile_process
            output = self.model.run(["output"], filtered_inputs)
        onnxruntime.capi.onnxruntime_pybind11_state.InvalidArgument: [ONNXRuntimeError] : 2 : INVALID_ARGUMENT : Unexpected input \
        data type. Actual: (tensor(float16)) , expected: (tensor(float))
        """

    func testATracebackBecomesAShortMessage() {
        let cases: [(SuperDenoiseError, String)] = [
            (.failed(step: "denoising", status: 1, detail: Self.bayerPatternTraceback),
             "Neural Denoise does not support this camera's sensor."),
            (.failed(step: "denoising", status: 1, detail: Self.onnxTraceback),
             "Neural Denoise failed while denoising. The details are in the Neural Denoise log."),
            (.failed(step: "finishing", status: 1, detail: "Traceback (most recent call last):\nMemoryError"),
             "Neural Denoise ran out of memory. Close other apps and try again."),
            (.failed(step: "denoising", status: 0, detail: "Downloading TreeNetDenoiseXTrans...\nFailed to download model."),
             "Neural Denoise could not download what it needs. Check the internet connection and try again."),
            (.failed(step: "setting up (installPackages)", status: 1, detail: "ERROR: Could not find a version that satisfies the requirement"),
             "Neural Denoise could not download what it needs. Check the internet connection and try again."),
            (.failed(step: "setting up (createVenv)", status: 1, detail: "Error: [Errno 13] Permission denied"),
             "Neural Denoise could not be set up. The details are in the Neural Denoise log."),
            (.failed(step: "reading the photo", status: 1, detail: "rawpy._rawpy.LibRawFileUnsupportedError: b'Unsupported file format or not RAW file'"),
             "Neural Denoise cannot read this RAW file."),
            (.unsupportedPhoto("Traceback (most recent call last):\nValueError: x"), "Neural Denoise cannot finish this photo."),
        ]
        for (error, words) in cases {
            XCTAssertEqual(error.errorDescription, words)
            XCTAssertFalse(words.contains("Traceback") || words.contains("File \""), words)
        }
        var state = SuperDenoiseRowState.idle
        state.failed(SuperDenoiseError.failed(step: "denoising", status: 1, detail: Self.onnxTraceback))
        XCTAssertEqual(state.text, "Neural Denoise failed while denoising. The details are in the Neural Denoise log.")
    }

    func testAFailureKeepsTheWholeTracebackInTheLog() async throws {
        let bed = try TestBed(rawName: "DSCF6996.RAF")
        let launcher = FakeLauncher { command, _ in
            if command.executable.lastPathComponent == "rawforgeonnx" {
                return SuperDenoiseExit(status: 1, standardErrorTail: Self.bayerPatternTraceback)
            }
            return try FakeLauncher.writeOutput(of: command, cfa: [6, 6])
        }
        await assertThrows(.failed(step: "denoising", status: 1, detail: Self.bayerPatternTraceback)) {
            try await bed.runner(launcher).run(raw: bed.raw)
        }
        let logged = try String(contentsOf: bed.log, encoding: .utf8)
        XCTAssertTrue(logged.contains("DSCF6996.RAF: failed while denoising (status 1)"), logged)
        XCTAssertTrue(logged.contains(Self.bayerPatternTraceback), logged)
    }

    /// The real thing, end to end: RawForge from a venv already set up (read only) on copies of the sample RAF and CR2
    /// in the test run folder, finished with the colour of a real engine. Opt-in: LT_RAWFORGE_ENGINE names the folder
    /// that holds the venv; skipped without it or without a sample.
    /// Prints the time for each. LT_RAF_SAMPLE / LT_RAW_SAMPLE (TEST_RUNNER_ on the xcodebuild line, as
    /// AlphaSixtyEightTests) point at other copies of the RAF and CR2.
    /// ND-TONE: the result develops as the RAW does (same settings, the RAW's own as-shot white): the mean of each
    /// colour within 3 levels of 255 and the as-shot white within 1% and 2 tint. Before ND-TONE the RAF's mean fell
    /// from 172 to 151 and its white read 5263/-9 against 5091/+7; the CR2's 48 to 42, 5361/+6 against 4854/-10.
    func testRealDenoiseOfTheSampleRAFAndCR2() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let engineFolder = environment["LT_RAWFORGE_ENGINE"] else {
            throw XCTSkip("Neural Denoise was NOT checked for real: set LT_RAWFORGE_ENGINE to a folder with RawForge set up in it")
        }
        let venvConfig = URL(fileURLWithPath: engineFolder, isDirectory: true)
        let samples = [environment["LT_RAF_SAMPLE"].map { URL(fileURLWithPath: $0) }
                       ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raf-sample/DSCF6996.RAF"),
                       environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
                       ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")]
        guard SuperDenoiseSetup.isSetUp(venv: SuperDenoisePaths.venv(in: venvConfig)) else { throw XCTSkip("Neural Denoise was NOT checked for real: no RawForge venv in \(engineFolder)") }
        let present = samples.filter { fm.fileExists(atPath: $0.path) }
        guard !present.isEmpty else { throw XCTSkip("Neural Denoise was NOT checked for real: no sample RAW") }
        let folder = fm.testTemporaryDirectory.appending(path: "SuperDenoiseReal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let trash = folder.appending(path: "Trash", directoryHint: .isDirectory)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let runner = SuperDenoiseRunner(configFolder: venvConfig, script: repo.appending(path: "Resources/RawForge/finish_dng.py"),
                                        discard: { url in
                                            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                                            try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
                                        }, colour: { try await engine.writeCameraColourDng(of: $0, to: $1) },
                                        log: folder.appending(path: SuperDenoiseFailureWords.logName))
        for sample in present {
            let raw = folder.appending(path: sample.lastPathComponent)
            try fm.copyItem(at: sample, to: raw)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
            let started = Date()
            let result = try await runner.run(raw: raw)
            let seconds = Date().timeIntervalSince(started)
            print("ND-XT real denoise \(sample.lastPathComponent): \(String(format: "%.1f", seconds)) s -> \(result.path)")
            XCTAssertEqual(result, SuperDenoisePaths.derived(for: raw))
            XCTAssertGreaterThan(try result.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 10_000_000)
            XCTAssertTrue(SuperDenoiseRunner.isFresh(result, for: raw), "marked as finished with the RAW's colour")

            let before = try await Self.developed(raw, on: engine)
            let after = try await Self.developed(result, on: engine)
            print("ND-TONE \(sample.lastPathComponent): RAW mean \(before.mean) WB \(before.temp)/\(before.tint); "
                  + "Neural DNG mean \(after.mean) WB \(after.temp)/\(after.tint)")
            for k in 0..<3 {
                XCTAssertEqual(after.mean[k], before.mean[k], accuracy: 3, "\(sample.lastPathComponent) channel \(k)")
            }
            XCTAssertEqual(after.temp, before.temp, accuracy: before.temp * 0.01, sample.lastPathComponent)
            XCTAssertEqual(after.tint, before.tint, accuracy: 2, sample.lastPathComponent)
        }
    }

    /// The finishing script on a made-up 128 x 128 Bayer sensor, no photo: LibRaw says the camera clips at 15488, but the
    /// samples stop at 15334 and the engine's white is 15276 (a 5D Mark III at some ISOs). The right half is a sky with
    /// green and blue clipped and red not. It must keep the RAW's own 15334: with clipping judged by LibRaw's level alone
    /// it was never found, and RawForge's lower ceiling (12800 here) stayed, which whitens the sky.
    /// Needs the RawForge venv's numpy and tifffile, so opt-in as the test above: LT_RAWFORGE_ENGINE.
    func testAClippedSkyKeepsTheRawsValuesWhenLibRawsWhiteIsTooHigh() async throws {
        guard let engineFolder = ProcessInfo.processInfo.environment["LT_RAWFORGE_ENGINE"] else {
            throw XCTSkip("The finishing script's clipped highlights were NOT checked: set LT_RAWFORGE_ENGINE to a folder with RawForge set up in it")
        }
        let venv = SuperDenoisePaths.venv(in: URL(fileURLWithPath: engineFolder, isDirectory: true))
        guard SuperDenoiseSetup.isSetUp(venv: venv) else { throw XCTSkip("The finishing script's clipped highlights were NOT checked: no RawForge venv in \(engineFolder)") }
        let folder = fm.testTemporaryDirectory.appending(path: "FinishClip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // -B: no __pycache__ beside the script, whose folder is bundled.
        let command = SuperDenoiseCommand(executable: venv.appending(path: "bin/python3"),
                                          arguments: ["-I", "-B", "-c", Self.clippedSkyDriver,
                                                      repo.appending(path: "Resources/RawForge/finish_dng.py").path, folder.path])
        let exit = try await SuperDenoiseProcessLauncher().run(command) { _ in }
        XCTAssertEqual(exit.status, 0, exit.standardErrorTail)
        let sky = try JSONDecoder().decode([String: [Int]].self, from: Data(exit.standardOutput.utf8))
        XCTAssertEqual(sky["G"], [15334, 15334], "clipped green, lowest and highest")
        XCTAssertEqual(sky["B"], [15334, 15334], "clipped blue")
        let red = try XCTUnwrap(sky["R"])
        XCTAssertEqual(Double(red[0]), 9000, accuracy: 20, "red was not clipped: it stays as denoised")
        XCTAssertEqual(Double(red[1]), 9000, accuracy: 20)
        XCTAssertEqual(sky["white"], [15276], "the result declares the engine's white")
    }

    /// Runs `finish` with a stand-in for rawpy (the sensor), the engine's white and no exiftool; prints the finished sky's
    /// lowest and highest value per colour.
    private static let clippedSkyDriver = """
    import contextlib, importlib.util, json, os, sys, types
    import numpy as np
    import tifffile

    script, folder = sys.argv[1:]
    BLACK, LIBRAW_WHITE, SENSOR_CLIP, ENGINE_WHITE, SIDE = 2047, 15488, 15334, 15276, 128
    RED, RAWFORGE_CEILING = 9000, 0.8
    # Left half: a mid-tone ramp, the same in both files. Right half: the sky.
    fraction = np.tile(np.linspace(0.1, 0.6, SIDE)[:, None], (1, SIDE))
    visible = np.rint(BLACK + fraction * (LIBRAW_WHITE - BLACK))
    red = np.zeros((SIDE, SIDE), dtype=bool)
    red[0::2, 0::2] = True
    sky = np.zeros((SIDE, SIDE), dtype=bool)
    sky[:, SIDE // 2:] = True
    visible[sky] = SENSOR_CLIP
    visible[sky & red] = RED
    denoised = fraction.copy()
    denoised[sky] = RAWFORGE_CEILING
    denoised[sky & red] = (RED - BLACK) / (LIBRAW_WHITE - BLACK)
    denoised_path, out_path = os.path.join(folder, "denoised.dng"), os.path.join(folder, "out.dng")
    tifffile.imwrite(denoised_path, np.rint(denoised * 65535).astype(np.uint16), photometric="minisblack")

    raw = types.SimpleNamespace(
        raw_image_visible=visible.astype(np.uint16), color_desc=b"RGBG", raw_pattern=np.array([[0, 1], [3, 2]]),
        black_level_per_channel=[BLACK] * 4, white_level=LIBRAW_WHITE, rgb_xyz_matrix=np.eye(4, 3),
        camera_whitebalance=[2.0, 1.0, 1.5, 0.0],
        sizes=types.SimpleNamespace(left_margin=0, top_margin=0, crop_left_margin=0, crop_top_margin=0,
                                    crop_width=SIDE, crop_height=SIDE, flip=0))
    sys.modules["rawpy"] = types.SimpleNamespace(imread=lambda path: contextlib.nullcontext(raw))
    spec = importlib.util.spec_from_file_location("finish_dng", script)
    finish_dng = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(finish_dng)
    finish_dng.camera_colour = lambda path: ([], float(ENGINE_WHITE))
    finish_dng.copy_metadata = lambda original, out: "skipped"
    summary = finish_dng.finish("made-up.CR2", denoised_path, out_path, "made-up.colour.dng")

    out = tifffile.imread(out_path)
    right = SIDE // 2
    greens = np.concatenate([out[0::2, right + 1::2].ravel(), out[1::2, right::2].ravel()])
    ends = lambda values: [int(values.min()), int(values.max())]
    print(json.dumps({"R": ends(out[0::2, right::2]), "G": ends(greens), "B": ends(out[1::2, right + 1::2]),
                      "white": [int(summary["white"])]}))
    """

    /// A photo opened as the loupe opens it (no sidecar): its mean R, G and B (0...255) at a 1024 px long edge, and the
    /// as-shot white the engine reads it with.
    private static func developed(_ file: URL, on engine: EmbeddedRenderEngine) async throws
        -> (mean: [Double], temp: Double, tint: Double) {
        let photo = try await engine.open(file)
        let image = try await engine.render(RenderRequest(photo: photo, width: 1024, height: 1024, requestID: 1), priority: .editor)
        let settings = try await engine.settings(of: photo)
        await engine.closePhoto(photo)
        var sums = [0.0, 0.0, 0.0]
        image.rgba.withUnsafeBytes { bytes in
            for y in 0..<image.height {
                for x in 0..<image.width {
                    for k in 0..<3 { sums[k] += Double(bytes[y * image.stride + x * 4 + k]) }
                }
            }
        }
        let count = Double(image.width * image.height)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any])
        let wb = try XCTUnwrap(object["wb"] as? [String: Any], settings)
        return (sums.map { ($0 / count * 10).rounded() / 10 },
                try XCTUnwrap(wb["temp"] as? Double), try XCTUnwrap(wb["tint"] as? Double))
    }

    /// A 4 x 4 grey TIFF whose ImageDescription is `description`.
    fileprivate static func writeTIFF(to url: URL, description: String) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil))
        let properties = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: description]] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    // MARK: Helpers

    private func assertCancelled(file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("it was not cancelled", file: file, line: line)
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
        }
    }

    private func assertThrows(_ expected: SuperDenoiseError, file: StaticString = #filePath, line: UInt = #line,
                              _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as SuperDenoiseError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("expected \(expected), got \(error)", file: file, line: line)
        }
    }
}

/// A temporary folder with a RAW (a few bytes, not a photo), a fake engine folder and a fake script.
private struct TestBed {
    let folder: URL
    let config: URL
    let raw: URL
    let script: URL
    let python = URL(fileURLWithPath: "/opt/homebrew/bin/python3.12")
    let trashed = Recorder<URL>()
    let colours = Recorder<URL>()

    init(venv: Bool = true, rawName: String = "IMG_0001.CR2") throws {
        let fm = FileManager.default
        folder = fm.testTemporaryDirectory.appending(path: "SuperDenoiseTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        config = folder.appending(path: "Engine", directoryHint: .isDirectory)
        let photos = folder.appending(path: "Photos", directoryHint: .isDirectory)
        try fm.createDirectory(at: photos, withIntermediateDirectories: true)
        raw = photos.appending(path: rawName)
        try Data("raw".utf8).write(to: raw)
        script = folder.appending(path: "finish_dng.py")
        try Data("# fake".utf8).write(to: script)
        if venv {
            let bin = SuperDenoisePaths.venv(in: config).appending(path: "bin", directoryHint: .isDirectory)
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            for name in ["rawforgeonnx", "python3"] {
                let file = bin.appending(path: name)
                try Data("#!/bin/sh\n".utf8).write(to: file)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
        }
    }

    func runner(_ launcher: FakeLauncher) -> SuperDenoiseRunner { runner(launcher, python: python) }

    func runner(_ launcher: FakeLauncher, python: URL?) -> SuperDenoiseRunner {
        let colours = self.colours
        return runner(launcher, python: python) { raw, target in
            colours.add(raw)
            try Data("colour".utf8).write(to: target)
        }
    }

    func runner(_ launcher: FakeLauncher, python: URL?, colour: @escaping SuperDenoiseRunner.ColourWriter) -> SuperDenoiseRunner {
        let trash = folder.appending(path: "Trash", directoryHint: .isDirectory)
        let trashed = self.trashed
        return SuperDenoiseRunner(launcher: launcher, configFolder: config, script: script, python: { python }, discard: { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
            trashed.add(url)
        }, colour: colour, log: log)
    }

    /// Another RAW beside the first.
    func another(_ name: String) throws -> URL {
        let url = raw.deletingLastPathComponent().appending(path: name)
        try Data("raw".utf8).write(to: url)
        return url
    }

    var log: URL { folder.appending(path: SuperDenoiseFailureWords.logName) }

    func hiddenFilesBesideRaw() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: raw.deletingLastPathComponent().path).filter { $0.hasPrefix(".") }.sorted()
    }
}

private final class Recorder<Item: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Item] = []

    func add(_ item: Item) {
        lock.lock()
        stored.append(item)
        lock.unlock()
    }

    var items: [Item] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    var isOpen: Bool { lock.withLock { opened } }
    func open() { lock.withLock { opened = true } }
}

private final class FakeLauncher: SuperDenoiseLauncher, @unchecked Sendable {
    typealias Behaviour = @Sendable (SuperDenoiseCommand, @escaping @Sendable (String) -> Void) async throws -> SuperDenoiseExit
    private let behaviour: Behaviour
    private let recorded = Recorder<SuperDenoiseCommand>()

    init(_ behaviour: @escaping Behaviour) { self.behaviour = behaviour }

    var commands: [SuperDenoiseCommand] { recorded.items }

    func run(_ command: SuperDenoiseCommand, standardError: @escaping @Sendable (String) -> Void) async throws -> SuperDenoiseExit {
        recorded.add(command)
        return try await behaviour(command, standardError)
    }

    /// Writes the file the real program would: RawForge's third argument, the finishing script's last; the CFA probe
    /// (`--cfa`) answers `cfa`.
    static func writeOutput(of command: SuperDenoiseCommand, cfa: [Int] = [2, 2]) throws -> SuperDenoiseExit {
        if command.executable.lastPathComponent == "python3", command.arguments.contains("--cfa") { return SuperDenoiseExit(status: 0, standardOutput: "{\"cfa\": \(cfa)}\n") }
        let denoise = command.executable.lastPathComponent == "rawforgeonnx"
        let output = URL(fileURLWithPath: denoise ? command.arguments[2] : command.arguments[4])
        try Data((denoise ? "denoised" : "finished").utf8).write(to: output)
        return SuperDenoiseExit(status: 0)
    }

    /// RawForge that writes a partial file, then runs until its task is cancelled.
    static func blocking() -> FakeLauncher {
        FakeLauncher { command, _ in
            try Data("partial".utf8).write(to: URL(fileURLWithPath: command.arguments[2]))
            while !Task.isCancelled { try await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        }
    }

    /// RawForge that waits for `gate`, then writes what the real one would.
    static func gated(_ gate: Gate) -> FakeLauncher {
        FakeLauncher { command, _ in
            while !gate.isOpen { try await Task.sleep(for: .milliseconds(5)) }
            return try writeOutput(of: command)
        }
    }

    func waitForStart() async throws {
        for _ in 0..<500 where commands.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(commands.isEmpty, "the fake launcher never started")
    }
}
