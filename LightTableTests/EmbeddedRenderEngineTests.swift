//
//  EmbeddedRenderEngineTests.swift
//  LightTableTests
//
//  S3b-1: the linked-in engine on a copy of the public pixls.us CR2 (RealSample.publicCR2, or
//  LT_RAW_SAMPLE), copied into this run's own temporary folder first; skipped where the sample is missing. The original
//  sample is only ever read, nothing is deleted. The first test in the class is the measurement one, so its first
//  render is the process's first (GPU device and kernels cold); it prints MEASURE lines for
// 
//

import Darwin
import LightTableKit
import XCTest

final class EmbeddedRenderEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: RealSample.publicCR2)
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableEmbeddedEngine/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: sample, to: folder.appending(path: "IMG.CR2"))
        // The sample is read-only; the copies are scratch files the tests may append to.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: folder.appending(path: "IMG.CR2").path)
    }

    private var raw: URL { folder.appending(path: "IMG.CR2") }
    private var sidecar: URL { folder.appending(path: "IMG.xmp") }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: folder.deletingLastPathComponent().appending(path: "config-\(UUID().uuidString)"))
    }

    private func edited(exposure: String = "-0.3") throws {
        try Data(LightCraftSidecarFixture.edited.replacingOccurrences(of: #""exposure":-0.3"#, with: #""exposure":\#(exposure)"#).utf8)
            .write(to: sidecar)
    }

    private func millis(_ start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    private static func peakRSS() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576 // bytes on macOS
    }

    /// SPEED-KEEP: the photo on screen and its neighbours stay decoded on a Mac with the memory for it.
    func testTheOriginalsKeptFollowTheMacsMemory() {
        let gb: UInt64 = 1 << 30
        XCTAssertEqual(EmbeddedRenderEngine.originalsBudgetMB(memory: 8 * gb), 0, "one original, as the engine keeps by itself")
        XCTAssertEqual(EmbeddedRenderEngine.originalsBudgetMB(memory: 16 * gb), 0)
        XCTAssertEqual(EmbeddedRenderEngine.originalsBudgetMB(memory: 18 * gb), 2304)
        XCTAssertEqual(EmbeddedRenderEngine.originalsBudgetMB(memory: 48 * gb), 3072)
    }

    /// While the system says memory is short, only the photo rendered last keeps its original and stages; its picture is
    /// the same, and the others are kept again once memory is not short.
    func testOnlyTheLastOriginalIsKeptWhileMemoryIsShort() async throws {
        defer { MemoryPressure.shared.set(short: false) }
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory), originalsBudgetMB: 2048)
        let files = try (0..<3).map { n in
            let file = folder.appending(path: "copy\(n).CR2")
            try (Data(contentsOf: raw) + Data(repeating: 0, count: n + 1)).write(to: file)
            return file
        }
        func kept() async -> Int? { await engine.memoryReading()?.stages.count }
        func settles(at count: Int) async throws -> Bool {
            for _ in 0..<400 { if await kept() == count { return true }; try await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        var pictures: [Data] = []
        for file in files { pictures.append(try await picture(file, engine)) }
        var count = await kept()
        XCTAssertEqual(count, 3)
        MemoryPressure.shared.set(short: true)
        let trimmed = try await settles(at: 1)
        XCTAssertTrue(trimmed)
        let last = try await picture(files[2], engine)
        XCTAssertEqual(last, pictures[2])
        MemoryPressure.shared.set(short: false)
        for (file, before) in zip(files, pictures) {
            let again = try await picture(file, engine)
            XCTAssertEqual(again, before)
        }
        count = await kept()
        XCTAssertEqual(count, 3)
    }

    // MARK: Measurements (first: the process's first render)

    func test01FirstPreviewThenOneSliderChangeAt2048And1024() async throws {
        try edited()
        let engine = try engine()
        let photo = try await engine.open(raw)

        var start = ContinuousClock.now
        let first = try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, requestID: 1), priority: .editor)
        let cold = millis(start)
        XCTAssertEqual(max(first.width, first.height), 2048)
        XCTAssertEqual(first.rgba.count, first.stride * first.height)

        start = .now
        _ = try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, requestID: 2), priority: .editor)
        let same = millis(start)

        var at2048: [Double] = [], at1024: [Double] = [], drafts: [Double] = []
        var last = first
        for (step, exposure) in [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7].enumerated() {
            try await engine.setEdits(["--set", "light.exposure=\(exposure)"], of: photo)
            start = .now
            last = try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, requestID: UInt64(10 + step)), priority: .editor)
            at2048.append(millis(start))
        }
        XCTAssertNotEqual(last.rgba, first.rgba, "the exposure change shows")
        for (step, exposure) in [0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75].enumerated() {
            try await engine.setEdits(["--set", "light.exposure=\(exposure)"], of: photo)
            start = .now
            let small = try await engine.render(RenderRequest(photo: photo, width: 1024, height: 1024, requestID: UInt64(30 + step)), priority: .editor)
            at1024.append(millis(start))
            XCTAssertEqual(max(small.width, small.height), 1024)
        }
        for (step, exposure) in [0.2, 0.4, 0.6, 0.8, 1.0, 1.2, 1.4].enumerated() {
            try await engine.setEdits(["--set", "light.exposure=\(exposure)"], of: photo)
            start = .now
            _ = try await engine.render(RenderRequest(photo: photo, width: 2048, height: 2048, flags: [.applyCrop, .draft],
                                                      requestID: UInt64(50 + step)), priority: .editor)
            drafts.append(millis(start))
        }

        // A second original (another copy, one byte longer so the engine does not take it for the same photo): its first
        // picture with the GPU already warm, so decoding only.
        let second = folder.appending(path: "IMG2.CR2")
        try fm.copyItem(at: raw, to: second)
        let handle = try FileHandle(forWritingTo: second)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        let other = try await engine.open(second)
        start = .now
        _ = try await engine.render(RenderRequest(photo: other, width: 2048, height: 2048, requestID: 1), priority: .editor)
        let warmFirst = millis(start)

        print(String(format: "MEASURE first render cold 2048: %.1f ms", cold))
        print(String(format: "MEASURE same settings again 2048: %.1f ms", same))
        print(String(format: "MEASURE exposure change full 2048: median %.1f ms (min %.1f, max %.1f)", median(at2048), at2048.min()!, at2048.max()!))
        print(String(format: "MEASURE exposure change full 1024: median %.1f ms (min %.1f, max %.1f)", median(at1024), at1024.min()!, at1024.max()!))
        print(String(format: "MEASURE exposure change draft 2048: median %.1f ms (min %.1f, max %.1f)", median(drafts), drafts.min()!, drafts.max()!))
        print(String(format: "MEASURE second original first render, GPU warm, 2048: %.1f ms", warmFirst))
        print(String(format: "MEASURE peak RSS of the test process: %.0f MB", Self.peakRSS()))
        XCTAssertLessThan(median(at2048), 100, "the success bar")
    }

    // MARK: Behaviour

    func testTheSidecarIsTheSourceOfTruthAndIsReadAgainAtEveryOpen() async throws {
        try edited()
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        XCTAssertEqual(catalogue.controls.count, 148)
        let base = try await engine.baseValues(of: raw, catalogue: catalogue)
        XCTAssertEqual(base["light.exposure"], -0.3)
        XCTAssertEqual(base["light.contrast"], 22)
        // Another app (or LightTable's own SidecarWriter) changes the sidecar: the next open shows it, the engine's
        // earlier reading of the file counts for nothing.
        try edited(exposure: "0.7")
        let again = try await engine.baseValues(of: raw, catalogue: catalogue)
        XCTAssertEqual(again["light.exposure"], 0.7)
    }

    /// HIST2: the Original is the untouched RAW: the engine's reading with no sidecar settings at all (Color start),
    /// whatever `lc:settings` the sidecar holds, and the sidecar is only read.
    func testTheUntouchedReadingIgnoresTheSidecarAndWritesNothing() async throws {
        try edited(exposure: "1.7")
        let before = try Data(contentsOf: sidecar)
        let engine = try engine()
        let untouched = try await engine.untouchedSettings(of: raw)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(untouched.utf8)) as? NSDictionary)
        XCTAssertEqual((object.value(forKeyPath: "light.exposure") as? Double) ?? 0, 0, "the sidecar's exposure is not read")
        XCTAssertEqual(object.value(forKeyPath: "profile.id") as? String, EmbeddedRenderEngine.startingProfile)
        let opened = try await engine.settings(of: raw, overrides: [:])
        XCTAssertEqual((try XCTUnwrap(JSONSerialization.jsonObject(with: Data(opened.utf8)) as? NSDictionary)).value(forKeyPath: "light.exposure") as? Double, 1.7,
                       "an ordinary open still reads the sidecar")
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
    }

    func testSettingsForSaveAndPresetsComeFromTheEngine() async throws {
        try edited()
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        let json = try await environment.settings(raw, .init(overrides: ["light.exposure": 0.5]))
        let settings = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((settings["light"] as? [String: Any])?["exposure"] as? Double, 0.5)
        XCTAssertEqual((settings["light"] as? [String: Any])?["contrast"] as? Double, 22, "the sidecar's own edits are kept")
        XCTAssertEqual(settings["process"] as? Int, 8)

        let file = folder.appending(path: "warm.lcpreset")
        try Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"warm-test","name":"Warm test","group":"Presets","settings":{"light":{"exposure":0.5,"contrast":20}}}]}"#.utf8).write(to: file)
        let full = try await environment.preset(raw, .init(overrides: [:]), file, "warm-test", 100)
        XCTAssertEqual(full.controls["light.exposure"], 0.5)
        XCTAssertEqual(full.controls["light.contrast"], 20)
        let none = try await environment.preset(raw, .init(overrides: [:]), file, "warm-test", 0)
        XCTAssertEqual(none.controls["light.exposure"], -0.3, "at 0 percent the photo is as it was")
        let over = try await environment.preset(raw, .init(overrides: ["light.exposure": 2]), file, "warm-test", 100)
        XCTAssertEqual(over.controls["light.exposure"], 0.5, "the edits in progress are the starting point")
        // The preset changed only the engine's copy: the next save is the edits again, not the preset.
        let after = try await environment.settings(raw, .init(overrides: [:]))
        let light = (try JSONSerialization.jsonObject(with: Data(after.utf8)) as? [String: Any])?["light"] as? [String: Any]
        XCTAssertEqual(light?["exposure"] as? Double, -0.3)
    }

    func testTheEngineWritesNoSidecar() async throws {
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        let listing = { try self.fm.contentsOfDirectory(atPath: self.folder.path).sorted() }

        // No sidecar: none appears, whatever the editor asks.
        let photo = try await engine.open(raw)
        try await engine.setEdits(["--set", "light.exposure=0.8"], of: photo)
        _ = try await engine.render(RenderRequest(photo: photo, width: 512, height: 512, requestID: 1), priority: .editor)
        _ = try await environment.settings(raw, .init(overrides: ["light.exposure": 0.8]))
        _ = try await environment.base(raw)
        XCTAssertEqual(try listing(), ["IMG.CR2"])

        // A sidecar: its bytes and date stay as they were.
        try edited()
        let before = try Data(contentsOf: sidecar)
        let date = try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date
        let again = try await engine.open(raw)
        try await engine.setEdits(["--set", "light.exposure=1.1"], of: again)
        _ = try await engine.render(RenderRequest(photo: again, width: 512, height: 512, requestID: 2), priority: .editor)
        _ = try await environment.settings(raw, .init(overrides: ["light.exposure": 1.1]))
        await engine.closePhoto(again)
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
        XCTAssertEqual(try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date, date)
        XCTAssertEqual(try listing(), ["IMG.CR2", "IMG.xmp"])
    }

    /// HEAL-UX-i2: a neural fill's region, from the real engine, on a straightened photo: the frame is the size the crop-off
    /// full-size picture comes back at, and the region is that picture's own pixels there.
    func testANeuralRegionIsThatPartOfTheCropOffFullSizePicture() async throws {
        let engine = try engine()
        let photo = try await engine.open(raw)
        try await engine.setEdits(["--set", "light.exposure=0.50", "--set", "crop.angle=2.5"], of: photo)
        let whole = try await engine.fullSize(of: photo, cropTool: true)
        let asked = FillRect(x: whole.width / 3, y: whole.height / 4, width: 300, height: 200)
        let made = try await engine.region(of: photo) { frame in
            frame == NeuralStroke.Size(w: whole.width, h: whole.height) ? asked : nil
        }
        let region = try XCTUnwrap(made, "the frame size is the full-size picture's")
        XCTAssertEqual(region.at, asked)
        let mine = try XCTUnwrap(NeuralFillInput.pixels(of: region.image))
        let theirs = try XCTUnwrap(NeuralFillInput.pixels(of: whole)).cropped(to: asked)
        XCTAssertEqual(mine.width, theirs.width)
        let worst = zip(mine.rgb, theirs.rgb).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(worst, 3, "the region render matches the whole one (strip exports allow 3 levels)")
        await engine.closePhoto(photo)
    }

    /// Masks step 2: the photo's settings with one hard-edged radial mask of `radius` at `centre` (its own frame).
    private func document(maskAt centre: CGPoint, radius: Double, over edits: [String: Double] = [:],
                          _ engine: EmbeddedRenderEngine) async throws -> String {
        let params = #"{"kind":"radial","center":[\#(centre.x),\#(centre.y)],"rx":\#(radius),"ry":\#(radius),"feather":0}"#
        return try await engine.developed(of: raw, overrides: edits, profile: nil, document: nil, command: ("mask.add", params)).document
    }

    private func colour(_ image: RenderedImage, _ x: Int, _ y: Int) -> [Int] {
        (0..<3).map { Int(image.rgba[y * image.stride + x * 4 + $0]) }
    }

    func testAMaskIsShownOverTheFitPictureAndAWindowAndNeverStaysInTheNormalOnes() async throws {
        let engine = try engine()
        let photo = try await engine.open(raw)
        try await engine.setEdits(values: [:], document: try await document(maskAt: CGPoint(x: 0.5, y: 0.5), radius: 0.1, engine), of: photo)
        let window = PixelRect(x: 600, y: 400, width: 600, height: 400)
        for (width, height, region, number) in [(900, 600, nil, UInt64(1)), (1800, 1200, window, 2)] {
            let request = RenderRequest(photo: photo, width: width, height: height, requestID: number, region: region)
            let normal = try await engine.render(request, priority: .editor)
            let shown = try await engine.renderShowingMask(1, request)
            // The photo's middle is the middle of the fit picture, and 300, 200 of the window.
            let (x, y) = region == nil ? (normal.width / 2, normal.height / 2) : (300, 200)
            for (was, (now, tint)) in zip(colour(normal, x, y), zip(colour(shown, x, y), [230, 30, 40])) {
                XCTAssertEqual(Double(now), Double(was + tint) / 2, accuracy: 1.5)
            }
            XCTAssertEqual(colour(shown, 5, 5), colour(normal, 5, 5), "outside the mask")
            let after = try await engine.render(request, priority: .editor)
            XCTAssertEqual(after.rgba, normal.rgba)
            do {
                _ = try await engine.renderShowingMask(2, request)
                XCTFail("a mask the photo has not got was shown")
            } catch let error as RenderEngineError {
                XCTAssertEqual(error, .other("no mask 2"))
            }
        }
        await engine.closePhoto(photo)
    }

    /// Masks step 2: a point of the edited picture, moved to the mask's frame, is where a mask put there is drawn.
    func testMaskPointsAreWhereTheMaskIsDrawn() async throws {
        let engine = try engine()
        let photo = try await engine.open(raw)
        let edits = ["crop.angle": 3.0, "optics.distortion": 30, "geometry.vertical": 20]
        try await engine.setEdits(values: edits, of: photo)
        let want = CGPoint(x: 0.7, y: 0.3)
        let asked = try await engine.maskPoints([want, CGPoint(x: -0.05, y: 0.5)], to: .mask, of: photo)
        let on = try XCTUnwrap(asked.first ?? nil)
        XCTAssertGreaterThan(hypot(on.x - want.x, on.y - want.y), 0.005, "the edits move it")

        try await engine.setEdits(values: [:], document: try await document(maskAt: on, radius: 0.02, over: edits, engine), of: photo)
        let request = RenderRequest(photo: photo, width: 1200, height: 1200, requestID: 1)
        let normal = try await engine.render(request, priority: .editor)
        let shown = try await engine.renderShowingMask(1, request)
        var (x, y, count) = (0.0, 0.0, 0.0)
        for row in 0..<normal.height {
            for column in 0..<normal.width where colour(normal, column, row) != colour(shown, column, row) {
                (x, y, count) = (x + Double(column) + 0.5, y + Double(row) + 0.5, count + 1)
            }
        }
        XCTAssertGreaterThan(count, 200)
        XCTAssertEqual(x / count, want.x * Double(normal.width), accuracy: 1)
        XCTAssertEqual(y / count, want.y * Double(normal.height), accuracy: 1)

        // Back again; and one the lens correction has no place for is nil.
        let back = try await engine.maskPoints([on, CGPoint(x: 90, y: 90)], to: .picture, of: photo)
        XCTAssertEqual(back.count, 2)
        let found = try XCTUnwrap(back[0])
        XCTAssertEqual(found.x, want.x, accuracy: 1e-6)
        XCTAssertEqual(found.y, want.y, accuracy: 1e-6)
        XCTAssertNil(back[1])
        await engine.closePhoto(photo)
    }

    func testAnOlderRequestIsDroppedOnceANewerOneIsMade() async throws {
        let engine = try engine()
        let photo = try await engine.open(raw)
        let busy = try await engine.open(raw)
        // The slot is held by a full-size render; 1 and then 2 queue behind it, so 1 is not the newest when its turn comes.
        let hold = Task { try await engine.fullSize(of: busy) }
        try await Task.sleep(for: .milliseconds(30))
        let older = Task { try await engine.render(RenderRequest(photo: photo, width: 512, height: 512, requestID: 1), priority: .editor) }
        try await Task.sleep(for: .milliseconds(30))
        let newer = Task { try await engine.render(RenderRequest(photo: photo, width: 512, height: 512, requestID: 2), priority: .editor) }
        _ = try await hold.value
        do {
            _ = try await older.value
            XCTFail("the older request was drawn")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .cancelled)
        }
        let picture = try await newer.value
        XCTAssertEqual(picture.requestID, 2)
    }

    /// PERF2: a neighbour rendered ahead is exactly the picture the loupe's first render of its saved edits draws.
    @MainActor
    func testAPictureMadeAheadIsTheLoupesPictureOfTheSavedEdits() async throws {
        try edited()
        let engine = try engine()
        let box = FitRenderSize.Box(square: 512)
        let ahead = try await engine.prefetch(raw, width: box.width, height: box.height, ifStillWanted: { true })
        let catalogue = try await engine.catalogue()
        let history = folder.appending(path: "History", directoryHint: .isDirectory)
        let context = LoupeEditor.Context(catalogue: { catalogue }, environment: { catalogue in
            var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
            environment.history = { original in
                .photoshoot("perf2", photo: LicencePhoto(hash: EditHistoryFile.hex(Data(original.path.utf8)), path: original.path), root: history)
            }
            return environment
        }, confirmLightroom: { true })
        let editor = LoupeEditor(sessions: EditSessions(), context: context, presets: EditPresetPanel(list: { EditPresetListing() }))
        await editor.open(raw)
        let session = try XCTUnwrap(editor.session)
        XCTAssertFalse(session.hasUnsavedEdits)
        let outcome = await EditRenderQueue.editorBlending(for: raw, engine: engine)
            .submit(EditRenderQueue.Job.of(session, drafts: false, fitBox: box, overlay: nil))
        guard case let .picture(loupe) = outcome else { return XCTFail("no loupe picture: \(outcome)") }
        XCTAssertEqual(ahead.width, loupe.width)
        XCTAssertEqual(ahead.height, loupe.height)
        XCTAssertTrue(ahead.rgba == loupe.rgba, "the picture made ahead differs from the loupe's")
        XCTAssertNil(NeighbourPrefetch.photo(painted: false, unsaved: false, version: nil, layered: NeighbourPrefetch.layered(sidecar)))
    }

    /// PERF2: a render ahead no longer wanted by its turn never runs, at its open or at its render.
    func testARenderAheadNoLongerWantedIsDroppedAtItsTurn() async throws {
        let engine = try engine()
        do {
            _ = try await engine.prefetch(raw, width: 256, height: 256, ifStillWanted: { false })
            XCTFail("an unwanted render ahead was drawn")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .cancelled)
        }
        let busy = try await engine.open(raw)
        let wanted = Wanted()
        // The slot is held by a full-size render; the render ahead waits behind it, and the user acts meanwhile.
        let hold = Task { try await engine.fullSize(of: busy) }
        try await Task.sleep(for: .milliseconds(30))
        let ahead = Task { try await engine.prefetch(raw, width: 256, height: 256, ifStillWanted: { wanted.value }) }
        try await Task.sleep(for: .milliseconds(30))
        wanted.value = false
        _ = try await hold.value
        do {
            _ = try await ahead.value
            XCTFail("an unwanted render ahead was drawn")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    /// The same raw in two places (a card copy and the workbench, say): the engine sees one photo, LightTable two, each
    /// with its own sidecar's settings.
    func testTwoPathsWithTheSameBytesBothOpenWithTheirOwnSettings() async throws {
        try edited()
        let twin = folder.appending(path: "twin", directoryHint: .isDirectory)
        try fm.createDirectory(at: twin, withIntermediateDirectories: true)
        try fm.copyItem(at: raw, to: twin.appending(path: "IMG.CR2"))
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let here = try await engine.baseValues(of: raw, catalogue: catalogue)
        let there = try await engine.baseValues(of: twin.appending(path: "IMG.CR2"), catalogue: catalogue)
        XCTAssertEqual(here["light.exposure"], -0.3)
        XCTAssertNil(there["light.exposure"], "no sidecar there: the camera's own settings")
        let photo = try await engine.open(twin.appending(path: "IMG.CR2"))
        let picture = try await engine.render(RenderRequest(photo: photo, width: 256, height: 256, requestID: 1), priority: .editor)
        XCTAssertEqual(max(picture.width, picture.height), 256)
    }

    func testDraftAndFullBothFitTheBox() async throws {
        let engine = try engine()
        let photo = try await engine.open(raw)
        let full = try await engine.render(RenderRequest(photo: photo, width: 1024, height: 1024, requestID: 1), priority: .editor)
        let draft = try await engine.render(RenderRequest(photo: photo, width: 1024, height: 1024, flags: [.applyCrop, .draft], requestID: 2),
                                            priority: .editor)
        XCTAssertEqual(max(full.width, full.height), 1024)
        XCTAssertEqual(draft.width, full.width)
        XCTAssertEqual(draft.height, full.height)
        XCTAssertNotNil(EmbeddedRenderEngine.cgImage(draft))
    }

    func testAnUnreachableOriginalIsRefusedAndRefusedCommandsStayRefused() async throws {
        let engine = try engine()
        do {
            _ = try await engine.open(folder.appending(path: "gone.CR2"))
            XCTFail("opened a missing original")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(folder.appending(path: "gone.CR2").path))
        }
        XCTAssertEqual(EmbeddedRenderEngine.values(["--set", "light.exposure=0.5", "--set", "color.vibrance=-10"]),
                       ["light.exposure": 0.5, "color.vibrance": -10])
    }

    // MARK: Hardening (2026-11-20 review)

    private func lightroom(exposure: String, at url: URL, encoding: String.Encoding = .utf8) throws {
        let packet = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">
        <crs:ProcessVersion>15.4</crs:ProcessVersion><crs:Exposure2012>\(exposure)</crs:Exposure2012>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        try XCTUnwrap(packet.data(using: encoding)).write(to: url)
    }

    private func twin() throws -> URL {
        let folder = folder.appending(path: "twin", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: raw, to: folder.appending(path: "IMG.CR2"))
        return folder.appending(path: "IMG.CR2")
    }

    private func assertFails<T>(_ what: String, _ work: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("\(what) went ahead", file: file, line: line)
        } catch {
            guard case let .other(text)? = error as? RenderEngineError else { return XCTFail("\(what): \(error)", file: file, line: line) }
            XCTAssertTrue(text.contains("can't be shown with its edits"), "\(what): \(text)", file: file, line: line)
        }
    }

    /// Finding 2: a sidecar that is there but can't be read is never a fresh start from the camera's defaults, which a
    /// save would write over its real settings; and the sidecar is left exactly as it was.
    func testAnUnreadableSidecarFailsClosedAndNothingCanSaveOverIt() async throws {
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        let preset = folder.appending(path: "warm.lcpreset")
        try Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"warm-test","name":"Warm test","group":"Presets","settings":{"light":{"exposure":0.5}}}]}"#.utf8).write(to: preset)
        let lightCraft = Data(LightCraftSidecarFixture.edited.utf8)
        let cases: [(name: String, bytes: Data, locked: Bool)] = [
            ("not XML", Data("this is not XMP <<<".utf8), false),
            ("no permission to read", lightCraft, true),
            ("LightCraft settings that are not JSON",
             Data(LightCraftSidecarFixture.edited.replacingOccurrences(of: #""exposure":-0.3"#, with: #""exposure":"#).utf8), false),
        ]
        for (name, bytes, locked) in cases {
            try bytes.write(to: sidecar)
            let date = try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date
            if locked { try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sidecar.path) }
            await assertFails("\(name): open") { try await engine.open(self.raw) }
            await assertFails("\(name): the settings a save writes") { try await environment.settings(self.raw, .init(overrides: ["light.exposure": 0.5])) }
            await assertFails("\(name): base values") { try await environment.base(self.raw) }
            await assertFails("\(name): a preset") { try await environment.preset(self.raw, .init(overrides: [:]), preset, "warm-test", 100) }
            await assertFails("\(name): the developed preview") {
                try await engine.develop(self.raw, to: self.folder.appending(path: "preview.jpg"), maxPixelSize: 256)
            }
            await assertFails("\(name): click to zoom") { try await engine.fullSize(self.raw) }
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sidecar.path)
            XCTAssertEqual(try Data(contentsOf: sidecar), bytes, name)
            XCTAssertEqual(try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date, date, name)
        }
        XCTAssertFalse(fm.fileExists(atPath: folder.appending(path: "preview.jpg").path))
        // Fixed, it opens again with its own settings.
        try edited()
        let base = try await engine.baseValues(of: raw, catalogue: catalogue)
        XCTAssertEqual(base["light.exposure"], -0.3)
    }

    /// Finding 3: the engine's folder stays in this process (the engine reads it for as long as it runs) and never
    /// reaches a child: lightcraft-cli (Export to Finals, the CLI engine) and LightCraft keep their own.
    /// Review note: a CONFIG_DIR the user set himself is passed on untouched while the engine is not in use, and given back
    /// (not stripped) once it is; with none set, children get none.
    func testAUserSetConfigFolderIsKeptForChildrenWithAndWithoutTheEngine() {
        let saved = LightCraft.swapEngineConfigDirStateForTests((false, nil))
        defer { LightCraft.swapEngineConfigDirStateForTests(saved) }
        let mine = ["LIGHTCRAFT_CONFIG_DIR": "/Users/someone/lc", "HOME": "/h"]
        XCTAssertEqual(LightCraft.childEnvironment(mine), mine, "engine not in use: untouched")

        LightCraft.engineWillSetConfigDir(mine)
        let engineSet = ["LIGHTCRAFT_CONFIG_DIR": "/engine", "HOME": "/h"]
        XCTAssertEqual(LightCraft.childEnvironment(engineSet), mine, "engine in use: his own value is given back")
        LightCraft.engineWillSetConfigDir(engineSet)
        XCTAssertEqual(LightCraft.childEnvironment(engineSet), mine, "a second engine does not overwrite what was remembered")

        LightCraft.swapEngineConfigDirStateForTests((false, nil))
        LightCraft.engineWillSetConfigDir(["HOME": "/h"])
        XCTAssertEqual(LightCraft.childEnvironment(engineSet), ["HOME": "/h"], "none set before: none for children")
    }

    func testTheEnginesFolderNeverReachesAChildProcess() async throws {
        let config = folder.deletingLastPathComponent().appending(path: "config-\(UUID().uuidString)")
        _ = try EmbeddedRenderEngine(configFolder: config)
        XCTAssertEqual(ProcessInfo.processInfo.environment["LIGHTCRAFT_CONFIG_DIR"], config.path, "the engine's own folder")
        XCTAssertNotEqual(LightCraft.childEnvironment()["LIGHTCRAFT_CONFIG_DIR"], config.path, "never the engine's folder")
        XCTAssertNotNil(LightCraft.childEnvironment()["HOME"], "the rest is passed on")
        let child = await LightCraft.process("/usr/bin/env", [])
        XCTAssertEqual(child.status, 0)
        XCTAssertTrue(child.stdout.contains("HOME="))
        XCTAssertFalse(child.stdout.contains("LIGHTCRAFT_CONFIG_DIR"), "the runner every lightcraft-cli call goes through")
        let ssh = await ConnectionTest.process("/usr/bin/env", [])
        XCTAssertFalse(ssh.stdout.contains("LIGHTCRAFT_CONFIG_DIR"))
    }

    /// Finding 4: byte-identical copies are one engine photo, but each path gets its own sidecar's look, whichever is
    /// opened first.
    /// FIN1: Lightroom's look is no longer read, so each byte-identical copy opens untouched, whichever opens first.
    func testByteIdenticalCopiesWithLightroomSidecarsEachOpenUntouchedInEitherOrder() async throws {
        let other = try twin()
        try lightroom(exposure: "+1.00", at: sidecar)
        try lightroom(exposure: "-1.00", at: other.deletingPathExtension().appendingPathExtension("xmp"))
        for order in [[raw, other], [other, raw]] {
            let engine = try engine()
            let catalogue = try await engine.catalogue()
            var seen: [URL: Double] = [:]
            for original in order { seen[original] = try await engine.baseValues(of: original, catalogue: catalogue)["light.exposure"] ?? 0 }
            XCTAssertEqual(seen[raw], 0, "\(order.map(\.path))")
            XCTAssertEqual(seen[other], 0, "\(order.map(\.path))")
            let again = try await engine.baseValues(of: order[0], catalogue: catalogue)["light.exposure"]
            XCTAssertNil(again)
        }
    }

    /// Finding 4: the engine reads one copy's file for both; when that file goes, the other copy still opens and renders.
    func testWhenTheFirstCopyGoesItsTwinStillRenders() async throws {
        let other = try twin()
        let engine = try engine()
        let first = try await engine.open(raw)
        let second = try await engine.open(other)
        let away = folder.appending(path: "away", directoryHint: .isDirectory)
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        try fm.moveItem(at: raw, to: away.appending(path: "IMG.CR2"))
        let picture = try await engine.render(RenderRequest(photo: second, width: 256, height: 256, requestID: 1), priority: .editor)
        XCTAssertEqual(max(picture.width, picture.height), 256)
        do {
            _ = try await engine.render(RenderRequest(photo: first, width: 256, height: 256, requestID: 1), priority: .editor)
            XCTFail("rendered a moved original")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(raw.path))
        }
    }

    // MARK: A file replaced at its path

    /// A small JPEG photograph of one colour, by `camera`.
    private func jpeg(_ red: CGFloat, camera: String, width: Int = 600) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0.4, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 400))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: camera],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func picture(_ original: URL, _ engine: EmbeddedRenderEngine) async throws -> Data {
        let photo = try await engine.open(original)
        let picture = try await engine.render(RenderRequest(photo: photo, width: 300, height: 300, requestID: 1), priority: .editor)
        await engine.closePhoto(photo)
        return picture.rgba
    }

    /// SPEED-KEEP: with several originals kept decoded, another file put at a photo's path is read afresh, its pixels and
    /// its camera both; a byte-identical copy of the first file elsewhere keeps the first one's.
    func testAFileReplacedAtItsPathIsReadAfresh() async throws {
        let (photo, twin) = (folder.appending(path: "a.jpg"), folder.appending(path: "twin.jpg"))
        let (first, second) = (try jpeg(0.9, camera: "First Camera"), try jpeg(0.1, camera: "Second Camera", width: 900))
        try first.write(to: photo)
        try first.write(to: twin)
        let engine = try engine()
        let before = try await picture(photo, engine)
        let twinBefore = try await picture(twin, engine)
        XCTAssertEqual(before, twinBefore, "one engine photo")
        let held = try await engine.open(photo)

        try second.write(to: photo, options: .atomic)
        let fresh = try self.engine()
        let wanted = try await picture(photo, fresh)
        XCTAssertNotEqual(wanted, before)
        let after = try await picture(photo, engine)
        XCTAssertEqual(after, wanted, "the file that is there now")
        let stillOpen = try await engine.render(RenderRequest(photo: held, width: 300, height: 300, requestID: 2), priority: .editor)
        XCTAssertEqual(stillOpen.rgba, wanted, "a photo opened before too")
        let twinAfter = try await picture(twin, engine)
        XCTAssertEqual(twinAfter, before, "the copy's own file has not changed")
    }

    /// The same for an export, straight after the first file was on screen: the new file's size, pixels and camera.
    func testAnExportAfterAFileWasReplacedIsTheNewFiles() async throws {
        let photo = folder.appending(path: "a.jpg")
        try jpeg(0.9, camera: "First Camera").write(to: photo)
        let engine = try engine()
        _ = try await picture(photo, engine)
        try jpeg(0.1, camera: "Second Camera", width: 900).write(to: photo, options: .atomic)
        let out = folder.deletingLastPathComponent().appending(path: "out-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let reply = try await engine.export(photo, to: out.appending(path: "a.jpg"), settings: ExportSettings(format: .jpeg), protect: [])
        let source = try XCTUnwrap(reply.written.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }, reply.error ?? "no file")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual([image.width, image.height], [900, 400])
        let red = try XCTUnwrap(image.dataProvider?.data as Data?)[image.bytesPerRow * 200 + image.bitsPerPixel / 8 * 200]
        XCTAssertLessThan(red, 90, "the new file is dark, the first bright")
        let tiff = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel] as? String, "Second Camera", "the new file's own camera")
    }

    /// A file only touched, and one put back as it was, are the photo they were: nothing is opened twice.
    func testAFileTouchedOrPutBackIsTheSamePhoto() async throws {
        let photo = folder.appending(path: "a.jpg")
        let (first, second) = (try jpeg(0.9, camera: "First Camera"), try jpeg(0.1, camera: "Second Camera"))
        try first.write(to: photo)
        let engine = try engine()
        let before = try await picture(photo, engine)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: photo.path)
        let touched = try await picture(photo, engine)
        XCTAssertEqual(touched, before)
        var known = await engine.memoryReading()?.photosKnown
        XCTAssertEqual(known, 1)
        try second.write(to: photo, options: .atomic)
        let replaced = try await picture(photo, engine)
        XCTAssertNotEqual(replaced, before)
        try first.write(to: photo, options: .atomic)
        let back = try await picture(photo, engine)
        XCTAssertEqual(back, before)
        known = await engine.memoryReading()?.photosKnown
        XCTAssertEqual(known, 1, "the photos its paths lead to")
    }

    /// Finding 4 (before FIN1): a Lightroom sidecar the engine could not read (UTF-16) failed the open after the import.
    /// FIN1: the engine never reads a sidecar without `lc:settings`, so such a photo opens untouched, then and after.
    func testALightroomSidecarTheEngineCouldNotReadOpensUntouched() async throws {
        try lightroom(exposure: "+1.00", at: sidecar, encoding: .utf16)
        XCTAssertNotNil(SidecarReader.read(sidecar), "LightTable's own reading passes")
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        _ = try await engine.open(raw)
        try lightroom(exposure: "+1.00", at: sidecar)
        let base = try await engine.baseValues(of: raw, catalogue: catalogue)
        XCTAssertNil(base["light.exposure"], "the untouched RAW, not Lightroom's look")
    }

    func testTheLinkedInEngineIsTheDefaultWhenNothingIsStored() {
        XCTAssertNil(UserDefaults.standard.object(forKey: EngineChoice.key), "the test run leaves the switch alone")
        XCTAssertTrue(EngineChoice.embedded)
        let expected = EmbeddedRenderEngine.shared == nil ? "cli:/opt/homebrew/bin/lightcraft-cli" : "embedded"
        XCTAssertEqual(EngineChoice.key(cli: "/opt/homebrew/bin/lightcraft-cli"), expected, "the CLI only when the engine can't start")
    }

    // MARK: S4, the starting profile

    private func savedProfile(_ engine: EmbeddedRenderEngine, overrides: [String: Double] = ["light.exposure": 0.5], profile: String? = nil) async throws -> String? {
        let json = try await engine.settings(of: raw, overrides: overrides, profile: profile)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return (object?["profile"] as? [String: Any])?["id"] as? String
    }

    func testAPhotoWithNoLookOfItsOwnStartsFromColorAndSavesWhatWasShown() async throws {
        let engine = try engine()
        let base = try await engine.baseProfile(of: raw)
        XCTAssertEqual(base, EmbeddedRenderEngine.startingProfile)
        XCTAssertEqual(base, "lc.color", "PROF1")
        let saved = try await savedProfile(engine)
        XCTAssertEqual(saved, "lc.color", "a save writes the profile the picture was drawn with")
        let picked = try await savedProfile(engine, profile: "lc.mono")
        XCTAssertEqual(picked, "lc.mono", "a pick still wins")
        XCTAssertFalse(fm.fileExists(atPath: sidecar.path), "nothing was written")
    }

    /// MCP-VERSIONS-REARRANGE: a profile pick (set_edit_settings' `profile`) saves `profile.id` and leaves the treatment
    /// as it was, so a version saved with treatment B&W stays black and white under lc.color.
    func testAProfilePickSavesItsIDAndLeavesTheTreatment() async throws {
        let engine = try engine()
        func saved(_ treatment: String, _ profile: String) async throws -> (id: String?, treatment: String?) {
            let json = try await engine.settings(of: raw, overrides: [:], profile: profile, document: #"{"treatment":"\#(treatment)"}"#)
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            return ((object?["profile"] as? [String: Any])?["id"] as? String, object?["treatment"] as? String)
        }
        let mono = try await saved("color", "lc.mono")
        XCTAssertEqual(mono.id, "lc.mono")
        XCTAssertEqual(mono.treatment, "color", "lc.mono does not switch the treatment")
        let colour = try await saved("bw", "lc.color")
        XCTAssertEqual(colour.id, "lc.color")
        XCTAssertEqual(colour.treatment, "bw", "lc.color does not switch it back either")
    }

    func testAProfileTheFilesNameIsNeverReplaced() async throws {
        let engine = try engine()
        for own in ["lc.color", "lc.mono"] {
            try Data(LightCraftSidecarFixture.edited.replacingOccurrences(of: #""id":"lc.color""#, with: #""id":"\#(own)""#).utf8).write(to: sidecar)
            let mine = try await engine.baseProfile(of: raw)
            XCTAssertEqual(mine, own, "lc:settings as saved, Color included")
            let mineSaved = try await savedProfile(engine)
            XCTAssertEqual(mineSaved, own)
        }
        try lightroom(exposure: "+1.00", at: sidecar)
        let lightroom = try await engine.baseProfile(of: raw)
        XCTAssertEqual(lightroom, "lc.color", "Lightroom's sidecar: the engine's own reading")
        let lightroomSaved = try await savedProfile(engine)
        XCTAssertEqual(lightroomSaved, "lc.color")
    }

    func testAnUnreadableSidecarStillFailsClosedWithTheStartingProfile() async throws {
        let engine = try engine()
        try Data("\u{0} not xml <<<".utf8).write(to: sidecar)
        await assertFails("base profile") { try await engine.baseProfile(of: raw) }
        await assertFails("save") { try await self.savedProfile(engine) }
    }

    /// G1c: a saved Film Grain (`lt:grain`) renders through `lt.grain`; an editor's `null` and a newer format render none.
    func testASavedFilmGrainRendersAndNullOrANewerOneDoNot() async throws {
        let engine = try engine()
        try edited()
        let plain = try Data(contentsOf: sidecar)
        let picture = { (requestID: UInt64, arguments: [String]?) async throws -> Data in
            let photo = try await engine.open(self.raw)
            defer { Task { await engine.closePhoto(photo) } }
            if let arguments { try await engine.setEdits(arguments, of: photo) }
            return try await engine.render(RenderRequest(photo: photo, width: 512, height: 512, requestID: requestID), priority: .editor).rgba
        }
        let without = try await picture(1, nil)
        let grain = GrainSettings(amount: 100, iso: 3200, seed: 7)
        let withGrain = { (text: String) in
            String(decoding: plain, as: UTF8.self).replacingOccurrences(of: "</rdf:Description>",
                with: "<lt:grain xmlns:lt=\"http://ns.lighttable.app/lt/1.0/\">\(text)</lt:grain></rdf:Description>", options: [], range: nil)
        }
        try Data(withGrain(grain.json).utf8).write(to: sidecar)
        let grained = try await picture(2, nil)
        XCTAssertNotEqual(grained, without, "the sidecar's Film Grain renders")
        let unnamed = try await picture(3, [])
        XCTAssertEqual(unnamed, grained, "edits that name none keep the opened one")
        let off = try await picture(4, EditSession.grainArguments(nil))
        XCTAssertEqual(off, without, "null: none")
        try Data(withGrain(#"{"amount":100,"iso":3200,"seed":7,"v":2}"#).utf8).write(to: sidecar)
        let newer = try await picture(5, nil)
        XCTAssertEqual(newer, without, "a newer format renders none")
    }
}

/// PERF3: the slot's turn order and hold-off, with the time passed in (no clock, no engine).
final class EngineSlotPolicyTests: XCTestCase {
    private let t0 = ContinuousClock.now
    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    func testBackgroundWaitsOutTheEditorsHoldOff() {
        var slot = EngineSlotPolicy()
        XCTAssertTrue(slot.ask(.editor, ticket: 1, now: at(0)))
        XCTAssertNil(slot.release(now: at(10)))
        // The grid's render asked 50 ms after the editor's last turn: held off, though the slot is free.
        XCTAssertFalse(slot.ask(.background, ticket: 2, now: at(60)))
        XCTAssertEqual(slot.wakeAt(now: at(60)), at(160))
        XCTAssertNil(slot.wake(now: at(100)))
        // The next photo's open arrives meanwhile: straight in, ahead of the grid.
        XCTAssertTrue(slot.ask(.editor, ticket: 3, now: at(120)))
        XCTAssertNil(slot.wakeAt(now: at(130)))
        XCTAssertNil(slot.release(now: at(150)), "the editor was just busy: the grid still waits")
        XCTAssertEqual(slot.wakeAt(now: at(150)), at(300))
        XCTAssertEqual(slot.wake(now: at(300)), 2)
        XCTAssertEqual(slot.holder, .background)
    }

    func testBackgroundStartsAtOnceWhenTheEditorIsQuiet() {
        var slot = EngineSlotPolicy()
        XCTAssertTrue(slot.ask(.background, ticket: 1, now: at(0)))
        XCTAssertFalse(slot.ask(.background, ticket: 2, now: at(5)))
        XCTAssertEqual(slot.release(now: at(20)), 2)
        XCTAssertNil(slot.release(now: at(40)))
        XCTAssertNil(slot.holder)
    }

    func testEditorJumpsTheQueueAndBackgroundResumesAfterTheHoldOff() {
        var slot = EngineSlotPolicy()
        XCTAssertTrue(slot.ask(.background, ticket: 1, now: at(0)))
        XCTAssertFalse(slot.ask(.background, ticket: 2, now: at(1)))
        XCTAssertFalse(slot.ask(.editor, ticket: 3, now: at(2)))
        XCTAssertEqual(slot.release(now: at(100)), 3)
        XCTAssertNil(slot.release(now: at(140)))
        XCTAssertEqual(slot.wake(now: at(290)), 2)
    }

    func testTheGridStillRefreshesUnderAStreamOfEditorWork() {
        var slot = EngineSlotPolicy()
        XCTAssertTrue(slot.ask(.editor, ticket: 1, now: at(0)))
        XCTAssertFalse(slot.ask(.background, ticket: 2, now: at(1)))
        var ticket = 3
        var now = 0
        // A drag: back-to-back editor renders, never quiet for the hold-off.
        while now < 2_900 {
            XCTAssertFalse(slot.ask(.editor, ticket: ticket, now: at(now + 1)))
            now += 30
            XCTAssertEqual(slot.release(now: at(now)), ticket)
            ticket += 1
        }
        // The drag ends: the grid's turn comes at the first pause as long as the hold-off.
        XCTAssertNil(slot.release(now: at(2_920)))
        XCTAssertEqual(slot.wakeAt(now: at(2_920)), at(3_070))
        XCTAssertNil(slot.wake(now: at(3_069)))
        XCTAssertEqual(slot.wake(now: at(3_070)), 2)
    }

    func testLatestWinsPerKey() {
        var asks = LatestWins<String>()
        let a1 = asks.take("a")
        let b1 = asks.take("b")
        let a2 = asks.take("a")
        XCTAssertFalse(asks.isLatest(a1, for: "a"))
        XCTAssertTrue(asks.isLatest(a2, for: "a"))
        XCTAssertTrue(asks.isLatest(b1, for: "b"))
        asks.finish(a1, for: "a")
        XCTAssertTrue(asks.isLatest(a2, for: "a"), "an older ask finishing leaves the newer one")
        asks.finish(a2, for: "a")
        XCTAssertFalse(asks.isLatest(a2, for: "a"))
    }
}

private final class Wanted: @unchecked Sendable {
    private let lock = NSLock()
    private var wanted = true
    var value: Bool {
        get { lock.withLock { wanted } }
        set { lock.withLock { wanted = newValue } }
    }
}
