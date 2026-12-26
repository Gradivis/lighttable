//
//  SpeedTests.swift
//  LightTableTests
//
//  SPEED: the parts PerfStutterTests does not time: what one pass of a large photoshoot's grid
//  works out per tile, reading a large photoshoot, how many pictures a slider drag really shows, and going back to a photo
//  edited a while ago. Measures and prints ("BENCH" lines), never asserts a budget. Skipped unless LT_SPEED=1 (pass it to
//  xcodebuild as TEST_RUNNER_LT_SPEED). The raws come from LT_PERF_RAW_DIR, hard linked into the run's own folder, as there.
//

import LightTableKit
import XCTest

@MainActor
final class SpeedTests: XCTestCase {
    private let fm = FileManager.default
    private let clock = ContinuousClock()
    private var run: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LT_SPEED"] == "1", "set LT_SPEED=1 to time the grid, a large photoshoot and a drag")
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        run = URL(fileURLWithPath: String(cString: real)).appending(path: "LightTableSpeed/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
    }

    private func ms(_ work: () throws -> Void) rethrows -> Double { try Self.ms(clock.measure(work)) }
    private static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
    private func median(_ runs: Int, _ work: () throws -> Void) rethrows -> Double {
        let all = try (0..<runs).map { _ in try ms(work) }.sorted()
        return all[all.count / 2]
    }
    private func bench(_ what: String, _ value: Double) { print(String(format: "BENCH %@ %.3f ms", what, value)) }

    // MARK: The grid

    /// A photoshoot of `count` originals, 300 picked for editing, a finals folder of 300.
    private struct Shoot {
        let folder = URL(fileURLWithPath: "/Users/Shared/speed-\(UUID().uuidString)/Originals", isDirectory: true)
        let keys: [String], files: [URL], picks: Set<String>, flags: Set<String>, matching: FinalsMatching
        init(_ count: Int) {
            let folder = folder
            keys = (0..<count).map { String(format: "2026-12-15/IMG_%04d.CR3", $0) }
            files = keys.map { folder.appending(path: $0) }
            picks = Set(keys.prefix(300))
            flags = Set(keys.suffix(60))
            matching = FinalsMatching(matched: Dictionary(uniqueKeysWithValues: keys.prefix(300).map { ("\($0.dropFirst(11).dropLast(4)).jpg", $0) }))
        }
        func inputs(_ filter: OriginalsFilter) -> ShownInputs {
            ShownInputs(files: files, folder: folder, filter: filter, picks: picks, flags: flags, notExported: [],
                        ratings: Dictionary(uniqueKeysWithValues: keys.prefix(300).map { ($0, 3) }), content: [:], licensed: [], pending: [],
                        marksFilter: PhotoMarksFilter(), cullFilter: CullFilter(), cullMarks: CullMarks(), cullHints: true, photoSort: .initial, scores: [:])
        }
    }

    /// One read of the grid's list with nothing changed, as `PhotoshootView.shown` makes it: its inputs gathered, then the memo.
    func testReadingTheGridsList() {
        let shoot = Shoot(2000)
        var kept = shoot.inputs(.all)
        let memo = ShownMemo()
        bench("list, worked out, 2000 photos", ms { _ = memo.shown(kept) })
        bench("list, worked out again", median(5) { _ = ShownList.compute(kept) })
        bench("list, read unchanged, unedited picks gathered", median(200) {
            kept.uneditedPicks = UneditedPicks.keys(picked: shoot.picks, matching: shoot.matching, rejected: shoot.flags)
            _ = memo.shown(kept)
        })
        kept.uneditedPicks = []
        _ = memo.shown(kept)
        bench("list, read unchanged, unedited picks left out", median(200) { _ = memo.shown(kept) })
    }

    /// What one tile of the grid works out: before GridPass each tile did all of this itself.
    func testOneTileOfTheGrid() {
        for count in [800, 2000] {
            let shoot = Shoot(count), memo = ShownMemo()
            for (filter, checkedCount) in [(OriginalsFilter.all, 0), (.all, 40), (.picked, 0), (.picked, 40)] {
                let inputs = shoot.inputs(filter)
                var checked = CheckedSet()
                for url in shoot.files.prefix(checkedCount) { checked.click(url, extending: false, shown: shoot.files) }
                let shown = memo.shown(inputs), tiles = shown.prefix(60), what = "\(count) photos, \(filter), \(checkedCount) checked"
                let old = median(3) { for url in tiles { _ = GridPassTests.tile(url, inputs, checked, shown: { memo.shown(inputs) }) } }
                let new = median(9) {
                    let pass = GridPassTests.pass(inputs, checked, shown: memo.shown(inputs))
                    for url in tiles { _ = GridPassTests.tile(url, inputs, checked, pass) }
                }
                bench("grid, 60 tiles, \(what): each tile on its own", old)
                bench("grid, 60 tiles, \(what): GridPass", new)
            }
        }
    }

    // MARK: A large photoshoot on disk

    /// In LT_SPEED_DIR when set: a photo's key is remembered except under /private, where the tests' own folder is.
    func testReadingALargePhotoshoot() throws {
        let run = ProcessInfo.processInfo.environment["LT_SPEED_DIR"].map { URL(fileURLWithPath: $0).appending(path: UUID().uuidString) } ?? self.run!
        let originals = run.appending(path: "Originals", directoryHint: .isDirectory), finals = run.appending(path: "Finals", directoryHint: .isDirectory)
        for day in 0..<4 {
            let folder = originals.appending(path: "2026-12-1\(day)", directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for n in 0..<500 { try Data([UInt8(n & 255)]).write(to: folder.appending(path: String(format: "IMG_%04d.CR3", day * 500 + n))) }
        }
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        for n in 0..<300 { try Data([1]).write(to: finals.appending(path: String(format: "IMG_%04d.jpg", n * 5))) }
        bench("list 2000 originals, first", ms { _ = Originals.list(originals.path) })
        bench("list 2000 originals", median(7) { _ = Originals.list(originals.path) })
        let shootFolder = run.appending(path: "Shoot", directoryHint: .isDirectory)
        try fm.createDirectory(at: shootFolder, withIntermediateDirectories: true)
        let look = { _ = FinalsWatch.read(finalsFolder: finals, workingCopy: originals, shootFolder: shootFolder, photoshoot: "speed", record: false) }
        bench("finals read after a change, 2000 originals, 300 finals", median(7, look))

        // The previews' plan, made each time the photoshoot opens: none made yet, then all there.
        let root = PreviewCache.root
        defer { PreviewCache.root = root }
        PreviewCache.root = run.appending(path: "Previews", directoryHint: .isDirectory)
        var record = PhotoshootRecord(json: [:])
        (record.id, record.photoDumpPath, record.finalsPath) = ("speed", originals.path, finals.path)
        let shoot = Photoshoot(folder: shootFolder, record: record)
        let files = Originals.list(originals.path).files
        var plan = PreviewPlan()
        bench("preview plan, 2000 originals, none made", median(3) { plan = PreviewCache.plan(.originals, files: files, listed: originals, shoot: shoot) })
        for work in plan.work {
            try fm.createDirectory(at: work.target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: work.target)
        }
        bench("preview plan, 2000 originals, all made", median(3) { plan = PreviewCache.plan(.originals, files: files, listed: originals, shoot: shoot) })
        XCTAssertEqual(plan.shown.count, 2000)
    }

    /// Launch's one read of the library: 60 photoshoots, each with 1,000 picks.
    func testLaunching() async throws {
        func library() -> Library {
            let registry = PersonaRegistry(folder: run.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
            var persona = registry.persona("speed") ?? registry.add(name: "Speed", id: "speed")
            for (path, set) in [("Finals", \Persona.finalsFolder), ("Dump", \.photoDumpFolder), ("Clients", \.clientsFolder)] {
                let folder = run.appending(path: path)
                try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                persona[keyPath: set] = FolderRef(folder)
            }
            registry.update(persona)
            return Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: run.appending(path: "Settings/Places")))
        }
        let first = library()
        let persona = try XCTUnwrap(first.personas.persona("speed"))
        var shoots: [URL] = [], galleries: [URL] = []
        let marks = Dictionary(uniqueKeysWithValues: (0..<1000).map { (String(format: "2026-12-15/IMG_%04d.CR3", $0), ["selected": "2026-12-15T10:00:00Z"]) })
        for n in 0..<60 {
            let (record, _) = try first.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Shoot \(n)", kind: .portfolio, persona: persona, client: nil, places: first.places))
            let shoot = try XCTUnwrap(first.photoshoots.first { $0.record.id == record.id })
            try JSONFile.write(shoot.folder.appending(path: PhotoshootPicks.fileName), version: PhotoshootPicks.version) { _ in
                ["version": 1, "photoshoot": record.id, "stages": ["editing": ["label": "Selected for editing", "files": marks]]]
            }
            shoots.append(shoot.folder)
            galleries += first.galleries(of: shoot).map(\.folder)
        }
        var opened = library()
        bench("launch: making the library (main thread)", median(5) { opened = library() })
        let start = clock.now
        await opened.launch(galleries: galleries, photoshoots: shoots)
        bench("launch: reading 60 photoshoots (off the main thread)", Self.ms(clock.now - start))
        XCTAssertEqual(opened.photoshoots.count, 60)
        bench("launch: the engine's start (off the main thread)", try ms { _ = try engine() })
    }

    // MARK: Editing

    private func raws() throws -> [URL] {
        guard let dir = ProcessInfo.processInfo.environment["LT_PERF_RAW_DIR"] else { throw XCTSkip("set LT_PERF_RAW_DIR to a folder of raws") }
        let found = try fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
        return try found.map { file in
            let link = run.appending(path: file.lastPathComponent)
            try fm.linkItem(at: file, to: link)
            return link
        }
    }

    private let box = FitRenderSize.box(view: CGSize(width: 1200, height: 860), scale: 2)

    private func editor(_ engine: EmbeddedRenderEngine, _ catalogue: ControlCatalogue) -> LoupeEditor {
        let history = run.appending(path: "History", directoryHint: .isDirectory)
        return LoupeEditor(sessions: EditSessions(), context: LoupeEditor.Context(catalogue: { catalogue }, environment: { catalogue in
            var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
            environment.history = { original in
                .photoshoot("speed", photo: LicencePhoto(hash: EditHistoryFile.hex(Data(original.path.utf8)), path: original.path), root: history)
            }
            return environment
        }, confirmLightroom: { true }), presets: EditPresetPanel(list: { EditPresetListing() }))
    }

    private func engine() throws -> EmbeddedRenderEngine {
        // LT_SPEED_ORIGINALS_MB: another budget for kept originals than the app's (0: one original, as before SPEED-KEEP).
        let kept = ProcessInfo.processInfo.environment["LT_SPEED_ORIGINALS_MB"].flatMap(Int.init) ?? EmbeddedRenderEngine.originalsBudgetMB()
        let engine = try EmbeddedRenderEngine(configFolder: run.appending(path: "engine", directoryHint: .isDirectory), originalsBudgetMB: kept)
        engine.importCameraProfilesBeforeOpening()
        EmbeddedRenderEngine.warmUp()
        return engine
    }

    private static func pixels(_ outcome: EditRenderQueue.Outcome) -> Data? {
        if case let .picture(picture) = outcome { picture.rgba } else { nil }
    }

    /// A 2 s drag committed 60 times a second, as `SliderDrag` commits it: how many pictures reach the screen while it
    /// moves, at fit and zoomed to 1:1, for a control the engine answers fast (exposure) and one it does not (noise
    /// reduction). Zoomed, each new value cancels the ask before it, as the loupe's `.task(id:)` does.
    func testADragShowsPictures() async throws {
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let editor = editor(engine, catalogue)
        for file in try raws() where file.lastPathComponent.contains("0.") {
            if editor.isOpen { await editor.follow(file) } else { await editor.open(file) }
            let session = try XCTUnwrap(editor.session)
            let full = try await engine.fullSize(file)
            let window = PixelRect(x: full.width / 4, y: full.height / 4, width: min(box.width, full.width / 2), height: min(box.height, full.height / 2))
            let zoomed = LoupeZoom.Region(frameWidth: full.width, frameHeight: full.height, window: window)
            for region in [nil, zoomed] {
                let queue = EditRenderQueue.editorBlending(for: file, engine: engine)
                let job = { EditRenderQueue.Job.of(session, drafts: true, region: region, fitBox: self.box, overlay: nil) }
                _ = await queue.submit(job())
                for (id, to) in [("light.exposure", 1.5), ("detail.nrLuminance", 60)] {
                    let control = try XCTUnwrap(catalogue[id])
                    var tasks: [Task<ContinuousClock.Instant?, Never>] = []
                    var asked = region
                    let start = clock.now
                    for tick in 0..<120 {
                        session.edit(gesture: id) { _ = $0.set(control, to: control.defaultValue + (to - control.defaultValue) * Double(tick) / 120) }
                        let job = job()
                        if region != nil { tasks.last?.cancel() }
                        let wait = region.map { LoupeZoom.settle($0, after: asked) } ?? .zero
                        asked = region
                        tasks.append(Task { @MainActor in
                            if wait > .zero { try? await Task.sleep(for: wait) }
                            guard region == nil || !Task.isCancelled else { return nil }
                            return Self.pixels(await queue.submit(job)) == nil ? nil : .now
                        })
                        try await Task.sleep(until: start + .microseconds(16_667 * (tick + 1)), clock: .continuous)
                    }
                    let end = clock.now
                    var shown: [ContinuousClock.Instant] = []
                    for task in tasks { if let at = await task.value, at <= end { shown.append(at) } }
                    let gaps = zip([start] + shown, shown + [end]).map { Self.ms($1 - $0) }
                    print(String(format: "BENCH %@ drag %@ %@: %d pictures in 2 s, longest without one %.0f ms", file.pathExtension, region == nil ? "at fit" : "at 1:1", id,
                                 shown.count, gaps.max() ?? 0))
                    session.endGesture()
                    session.edit { _ = $0.set(control, to: control.defaultValue) }
                    _ = await queue.submit(job())
                }
            }
        }
    }

    /// Back to a photo edited a while ago: three photos opened, ten changes to each, then back over them. The time to its
    /// own picture (what the next change waits for) and whether that is, byte for byte, the picture it was left with.
    func testGoingBackToAPhoto() async throws {
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let editor = editor(engine, catalogue)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let files = try raws().filter { !$0.lastPathComponent.contains("2.") }
        var left: [URL: Data] = [:]
        var previous: URL?
        for (pass, list) in [("first", files), ("back", files.reversed()), ("back again", files)] {
            for file in list {
                if let previous { _ = await editor.step(from: previous) }
                let start = clock.now
                if editor.isOpen { await editor.follow(file) } else { await editor.open(file) }
                let session = try XCTUnwrap(editor.session)
                let queue = EditRenderQueue.editorBlending(for: file, engine: engine)
                let picture = Self.pixels(await queue.submit(.of(session, drafts: true, fitBox: box, overlay: nil)))
                bench("\(file.lastPathComponent) \(pass): own picture", Self.ms(clock.now - start))
                if let left = left[file] { XCTAssertEqual(picture == left, true, "\(file.lastPathComponent) \(pass): not the picture it was left with") }
                if pass == "first" {
                    for step in 1...10 {
                        session.edit { _ = $0.set(exposure, to: Double(step) / 10) }
                        left[file] = Self.pixels(await queue.submit(.of(session, drafts: true, fitBox: box, overlay: nil)))
                    }
                }
                previous = file
            }
        }
        if let memory = await engine.memoryReading() { print("BENCH memory after going back: \(memory.stages.count) stage caches, \(memory.stages.bytes >> 20) MB, gpu \(memory.stages.gpuBytes >> 20) MB") }
        print("BENCH footprint after going back: \(Self.footprint().now) MB, peak \(Self.footprint().peak) MB")
    }

    /// The first change to the photo on screen, before and after its neighbours were rendered ahead (as they are once the
    /// loupe has been quiet a moment), and the step to one of those neighbours.
    func testTheFirstChangeAfterTheNeighboursWereMade() async throws {
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let editor = editor(engine, catalogue)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let files = try raws()
        for kind in ["CR2", "RAF"] {
            let set = files.filter { $0.pathExtension == kind }
            if let open = editor.session?.original { _ = await editor.step(from: open) }
            if editor.isOpen { await editor.follow(set[1]) } else { await editor.open(set[1]) }
            let session = try XCTUnwrap(editor.session)
            let queue = EditRenderQueue.editorBlending(for: set[1], engine: engine)
            func change(_ value: Double) async -> (ms: Double, pixels: Data?) {
                let start = clock.now
                session.edit { _ = $0.set(exposure, to: value) }
                let pixels = Self.pixels(await queue.submit(.of(session, drafts: true, fitBox: box, overlay: nil)))
                return (Self.ms(clock.now - start), pixels)
            }
            // Values never asked before: a repeated one comes from the engine's kept view renders.
            _ = await change(0.11)
            let before = await change(0.52)
            var ahead: [URL: Data] = [:]
            for neighbour in [set[2], set[0]] {
                let made = await NeighbourPrefetch.make(neighbour, box: box, engine: engine, ifStillWanted: { true })
                ahead[neighbour] = made?.picture.cgImage(forProposedRect: nil, context: nil, hints: nil)?.dataProvider?.data as Data?
            }
            let after = await change(0.53)
            _ = await change(0.31)
            let again = await change(0.53)
            bench("\(kind) a change, before the neighbours are made", before.ms)
            bench("\(kind) the first change after the neighbours are made", after.ms)
            XCTAssertEqual(again.pixels == after.pixels, true, "\(kind): the same change gives the same picture")
            _ = await editor.step(from: set[1])
            let start = clock.now
            await editor.follow(set[2])
            let next = try XCTUnwrap(editor.session)
            let picture = Self.pixels(await EditRenderQueue.editorBlending(for: set[2], engine: engine).submit(.of(next, drafts: true, fitBox: box, overlay: nil)))
            bench("\(kind) step to a neighbour made ahead: own picture", Self.ms(clock.now - start))
            XCTAssertEqual(picture == ahead[set[2]], true, "\(kind): the neighbour's picture is the one made ahead")
        }
        print("BENCH footprint with neighbours made: \(Self.footprint().now) MB, peak \(Self.footprint().peak) MB")
        // LT_SPEED_HOLD=<seconds>: stays there, so `vmmap -summary` can say what the memory is.
        if let hold = ProcessInfo.processInfo.environment["LT_SPEED_HOLD"].flatMap(Int.init) {
            print("BENCH holding, pid \(getpid())")
            try await Task.sleep(for: .seconds(hold))
            print("BENCH footprint after \(hold) s idle: \(Self.footprint().now) MB")
        }
    }

    /// The process's physical footprint now and at its highest, in MB, as Activity Monitor counts it.
    private static func footprint() -> (now: UInt64, peak: UInt64) {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? (info.ri_phys_footprint >> 20, info.ri_lifetime_max_phys_footprint >> 20) : (0, 0)
    }
}
