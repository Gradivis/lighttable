//
//  PerfStutterTests.swift
//  LightTableTests
//
//  PERF0: measures, never asserts a budget. The editor path the loupe drives, without the view: a
//  LoupeEditor on the linked-in engine, the loupe's EditRenderQueue, Thumbnails.large for the first picture. Two
//  symptoms: (A) an edit and then a step to the next photo; (B) an edit slow to show. Phases come from Perf intervals
//  (the same os_signposts Instruments sees); main-thread stalls from a 1 ms heartbeat on the main queue.
//
//  Skipped unless one of these is set (pass to xcodebuild as TEST_RUNNER_<name>):
//  - LT_PERF_RAW_DIR: a folder of raw files (searched below too), only read. Each gets a hard link (never a copy; the
//    app refuses symbolic links as originals) in this run's temporary folder under a neutral name, so sidecars and
//    history are written there, never beside the originals; removing the run folder removes only the links. Same volume.
//    Output names them only by kind and number ("CR2 #1").
//  - LT_PERF=1: the public CR2 (RealSample.publicCR2) and two copies with one trailing byte changed.
//  LT_PERF_LIMIT caps the number of photos; LT_PERF_VIEW is the loupe's picture area in points (default 1200x860, at 2x).
//

import Darwin
import LightTableKit
import XCTest

@MainActor
final class PerfStutterTests: XCTestCase {
    private struct Source {
        let label: String
        let kind: String
        let url: URL
    }

    private let fm = FileManager.default
    private var run: URL!

    override func setUpWithError() throws {
        run = fm.testTemporaryDirectory.appending(path: "LightTablePerf/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
    }

    override func tearDown() {
        Perf.recorder = nil
    }

    private static let rawKinds: Set<String> = ["cr2", "cr3", "raf", "nef", "arw", "dng", "orf", "rw2"]

    private func sources() throws -> [Source] {
        let env = ProcessInfo.processInfo.environment
        let limit = env["LT_PERF_LIMIT"].flatMap(Int.init) ?? .max
        var found: [Source] = []
        if let dir = env["LT_PERF_RAW_DIR"], !dir.isEmpty {
            // A photoshoot keeps its raws in dated folders: every raw below the folder, in path order.
            let walk = fm.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            let files = (walk?.allObjects as? [URL] ?? [])
                .filter { Self.rawKinds.contains($0.pathExtension.lowercased()) }
                .sorted { $0.path < $1.path }
            var counts: [String: Int] = [:]
            for (index, file) in files.enumerated() {
                let kind = file.pathExtension.uppercased()
                counts[kind, default: 0] += 1
                let link = run.appending(path: "p\(index).\(file.pathExtension)")
                try fm.linkItem(at: file, to: link)
                found.append(Source(label: "\(kind) #\(counts[kind]!)", kind: kind, url: link))
            }
        } else if env["LT_PERF"] == "1" {
            try XCTSkipUnless(fm.fileExists(atPath: RealSample.publicCR2), "no public CR2 at \(RealSample.publicCR2)")
            let bytes = try Data(contentsOf: URL(fileURLWithPath: RealSample.publicCR2))
            for index in 0..<3 {
                let copy = run.appending(path: "p\(index).CR2")
                try (bytes + Data(repeating: 0, count: index)).write(to: copy)
                found.append(Source(label: "public CR2 #\(index + 1)", kind: "CR2", url: copy))
            }
        } else {
            throw XCTSkip("set LT_PERF_RAW_DIR (a folder of raws) or LT_PERF=1 (the public CR2) to run the perf harness")
        }
        try XCTSkipIf(found.count < 2, "the harness needs two photos or more")
        return Array(found.prefix(limit))
    }

    private var box: FitRenderSize.Box {
        let parts = (ProcessInfo.processInfo.environment["LT_PERF_VIEW"] ?? "1200x860").split(separator: "x").compactMap { Double($0) }
        let view = parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : CGSize(width: 1200, height: 860)
        return FitRenderSize.box(view: view, scale: 2)
    }

    // MARK: The app's pieces

    private struct Rig {
        let engine: EmbeddedRenderEngine
        let catalogue: ControlCatalogue
        let editor: LoupeEditor
    }

    private func rig() async throws -> Rig {
        let engine = try EmbeddedRenderEngine(configFolder: run.appending(path: "engine", directoryHint: .isDirectory))
        engine.importCameraProfilesBeforeOpening()
        EmbeddedRenderEngine.warmUp()
        let catalogue = try await engine.catalogue()
        let historyRoot = run.appending(path: "History", directoryHint: .isDirectory)
        let context = LoupeEditor.Context(catalogue: { catalogue }, environment: { catalogue in
            var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
            environment.history = { original in
                .photoshoot("perf", photo: LicencePhoto(hash: EditHistoryFile.hex(Data(original.path.utf8)), path: original.path), root: historyRoot)
            }
            return environment
        }, confirmLightroom: { true })
        let editor = LoupeEditor(sessions: EditSessions(), context: context, presets: EditPresetPanel(list: { EditPresetListing() }))
        return Rig(engine: engine, catalogue: catalogue, editor: editor)
    }

    /// One picture as the loupe makes it: the queue's outcome turned into the NSImage it shows.
    private struct Drawn {
        var at: ContinuousClock.Instant
        var drawn: Bool
    }

    private static func draw(_ outcome: EditRenderQueue.Outcome) -> Bool { picture(outcome) != nil }

    private static func picture(_ outcome: EditRenderQueue.Outcome) -> (image: NSImage, cost: Int)? {
        guard case let .picture(rendered) = outcome, let image = EditPanel.image(rendered) else { return nil }
        return (NSImage(cgImage: image, size: NSSize(width: rendered.width, height: rendered.height)), image.bytesPerRow * image.height)
    }

    // MARK: Measurements

    func testEditThenSwitchAndSliderDrag() async throws {
        let sources = try sources()
        let recorder = Perf.Recorder()
        Perf.recorder = recorder
        let rig = try await rig()
        let box = self.box
        let exposure = try XCTUnwrap(rig.catalogue["light.exposure"])
        let singles = Self.singleControls(rig.catalogue)
        print("PERF setup: \(sources.count) photos, box \(box.width)x\(box.height), machine \(Self.machine()), single-change controls \(singles.map(\.id))")

        var report = Report()
        var previous: (source: Source, queue: EditRenderQueue, drag: [Task<Drawn, Never>])?
        // PERF3: each grid refresh, from its ask to its JPEG (it may wait out the loupe, but must land).
        var grids: [Task<Double, Never>] = []

        // PERF1: the loupe's LastRenders, fed and sealed as OriginalLoupe does (each full render; the step's save).
        let renders = Renders()
        // Cold: each photo's first visit in this process. Warm: back over the first few of each kind, opened once already.
        let warm = Array(Dictionary(grouping: sources, by: \.kind).values.flatMap { $0.prefix(3) }.sorted { $0.url.path < $1.url.path }.reversed())
        for (pass, list) in [("cold", sources), ("warm", warm)] {
            for (index, source) in list.enumerated() {
                // Every other cold step also re-develops the photo left, as the grid's developed preview does after a save
                // (PhotoshootView.refreshDeveloped: DevelopedOriginals.render, EmbeddedRenderEngine.develop at 3000 px), its
                // JPEG written into this run's folder.
                let grid = pass == "cold" && index % 2 == 0
                let label = grid ? "cold+grid" : pass
                let heartbeat = Heartbeat()
                recorder.reset()
                heartbeat.start()
                let start = ContinuousClock.now
                var tail: Task<Double, Never>?
                var saved = 0.0
                if let previous, let session = rig.editor.session {
                    // The loupe asks the full picture of the photo it is leaving as soon as the drag ends (its render task
                    // is keyed by `drafting`), and the step's save ends the drag first.
                    session.endGesture()
                    let leavingJob = EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)
                    let leftKey = previous.source.url.path
                    let before = LastRenders<NSImage>.Stamp.of(previous.source.url, version: nil)
                    let leaving = Task { @MainActor in
                        let picture = Self.picture(await previous.queue.submit(leavingJob))
                        if let picture { renders.store.landed(picture.image, cost: picture.cost, for: leftKey, job: leavingJob, base: before) }
                        return Drawn(at: .now, drawn: picture != nil)
                    }
                    let free = await rig.editor.step(from: previous.source.url)
                    XCTAssertTrue(free)
                    renders.store.left(leftKey, job: leavingJob, before: before, after: .of(previous.source.url, version: nil))
                    saved = Self.ms(start, .now)
                    if grid {
                        let (engine, left) = (rig.engine, previous.source.url)
                        let target = run.appending(path: "grid/\(index).jpg")
                        grids.append(Task.detached {
                            let asked = ContinuousClock.now
                            await Perf.measure("grid.refresh") {
                                try? await engine.develop(left, to: target, maxPixelSize: Thumbnails.loupePixelSize)
                            }
                            return Self.ms(asked, .now)
                        })
                    }
                    let tails = previous.drag + [leaving]
                    tail = Task { @MainActor in
                        var last = start
                        for task in tails {
                            let done = await task.value.at
                            last = max(last, done)
                        }
                        return Self.ms(start, last)
                    }
                }
                let preview = Task { () -> Double in
                    _ = await Thumbnails.large(for: source.url, box: box)
                    return Self.ms(start, .now)
                }
                // PERF1: the switch frame, before the session opens: the photo's last render if it still applies.
                let early = renders.store.picture(for: source.url.path, session: .closed, stamp: .of(source.url, version: nil)) != nil ? Self.ms(start, .now) : nil
                if rig.editor.isOpen { await rig.editor.follow(source.url) } else { await rig.editor.open(source.url) }
                let opened = Self.ms(start, .now)
                let session = try XCTUnwrap(rig.editor.session, "\(source.label): \(rig.editor.phase)")
                let firstJob = EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)
                // Once open, the session's own job must agree (else the early picture was stale).
                let agreed = early == nil || renders.store.picture(for: source.url.path, session: .open(firstJob, unsaved: session.hasUnsavedEdits), stamp: .of(source.url, version: nil)) != nil
                XCTAssertTrue(agreed, "\(source.label): early picture disagrees with the opened session")
                let queue = EditRenderQueue.editorBlending(for: source.url, engine: rig.engine)
                let firstPicture = Self.picture(await queue.submit(firstJob))
                if let firstPicture { renders.store.landed(firstPicture.image, cost: firstPicture.cost, for: source.url.path, job: firstJob, base: .of(source.url, version: nil)) }
                let first = firstPicture != nil
                let developed = Self.ms(start, .now)
                let previewAt = await preview.value
                let gaps = heartbeat.stop()
                // When the old photo's last render ended (it held the one engine slot meanwhile).
                let oldTail = await tail?.value
                XCTAssertTrue(first, "\(source.label): no first picture")
                let phases = recorder.intervals
                report.switches.append(.init(pass: label, kind: source.kind, label: source.label, step: previous == nil ? nil : saved,
                                             preview: previewAt, early: early, session: opened, developed: developed, oldTail: oldTail,
                                             maxGap: gaps.max() ?? 0, hitch: gaps.filter { $0 > 8.3 }.reduce(0, +),
                                             phases: Self.totals(phases, after: start)))
                print("PERF switch \(label) \(source.label): " + report.switches.last!.line)
                Self.trace("switch \(label) \(source.label)", phases, from: start)

                if pass == "cold" {
                    // (B) one change of a control, as a typed value or a click: from the change to its full picture.
                    for control in singles {
                        let value = min(control.max, control.defaultValue + (control.max - control.min) * 0.1)
                        let changeStart = ContinuousClock.now
                        session.edit { _ = $0.set(control, to: value) }
                        _ = Self.draw(await queue.submit(EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)))
                        report.singles[control.id, default: [:]][source.kind, default: []].append(Self.ms(changeStart, .now))
                        session.edit { _ = $0.set(control, to: control.defaultValue) }
                    }
                    _ = Self.draw(await queue.submit(EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)))

                    // (B) a 1.5 s drag at 120 Hz, then its release.
                    recorder.reset()
                    let drag = await Self.drag(session, queue: queue, control: exposure, box: box, seconds: 1.5, from: 0)
                    let dragPhases = recorder.intervals
                    Self.trace("drag \(source.label)", dragPhases, from: dragPhases.map(\.start).min() ?? .now)
                    let release = ContinuousClock.now
                    session.endGesture()
                    _ = Self.draw(await queue.submit(EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)))
                    report.drags.append(.init(kind: source.kind, latencies: drag.latencies, intervals: drag.intervals, drawn: drag.drawn,
                                              asked: drag.asked, release: Self.ms(release, .now), phases: Self.perCall(dragPhases)))
                    print("PERF drag \(source.label): " + report.drags.last!.line)
                }

                // (A) a short drag left going, then straight on to the next photo.
                let going = await Self.drag(session, queue: queue, control: exposure, box: box, seconds: 0.4, from: 0.6, wait: false)
                previous = (source, queue, going.tasks)
            }
        }
        var landed: [Double] = []
        for task in grids { landed.append(await task.value) }
        let jpegs = (try? fm.contentsOfDirectory(atPath: run.appending(path: "grid").path))?.count ?? 0
        print("PERF grid refreshes: \(jpegs)/\(grids.count) written; ask to written ms " + landed.map { String(format: "%.0f", $0) }.joined(separator: " "))
        report.print()
    }

    /// PERF2: a step to the next photo (a forward walk over the first third) and to the previous one (a backward walk over
    /// the second third), each photo opened, its first full picture landed and the loupe quiet first. Three modes in turn:
    /// "off" (as main: no render ahead), "on" (the neighbour rendered ahead and done before the step, as after a dwell),
    /// and "collide" (a render ahead of a photo from the last third started, then the step 150 ms into it: the worst case,
    /// since a started render cannot be stopped). Every photo is cold when stepped onto. Also checks that a picture made
    /// ahead is the picture the loupe then renders (bytes that differ, largest difference).
    func testStepToNeighbourWithPrefetch() async throws {
        let sources = try sources()
        try XCTSkipIf(sources.count < 6, "the prefetch walk needs six photos or more")
        let recorder = Perf.Recorder()
        Perf.recorder = recorder
        let rig = try await rig()
        let box = self.box
        let third = sources.count / 3
        let forward = Array(sources[0..<third])
        let backward = Array(sources[third..<(2 * third)].reversed())
        var spares = Array(sources[(2 * third)...])
        var store = LastRenders<NSImage>()
        var peak = 0
        var rows: [(mode: String, dir: String, first: Double, developed: Double, slot: Double, ahead: Double?)] = []
        print("PERF2 setup: \(sources.count) photos, box \(box.width)x\(box.height), machine \(Self.machine())")

        for (dir, walk) in [("next", forward), ("previous", backward)] {
            var previous: URL?
            for (index, source) in walk.enumerated() {
                if let previous { _ = await rig.editor.step(from: previous) }
                let mode = index == 0 ? "start" : ["off", "on", "collide"][(index - 1) % 3]
                recorder.reset()
                let start = ContinuousClock.now
                let early = store.picture(for: source.url.path, session: .closed, stamp: .of(source.url, version: nil)) != nil ? Self.ms(start, .now) : nil
                let preview = Task { () -> Double in
                    _ = await Thumbnails.large(for: source.url, box: box)
                    return Self.ms(start, .now)
                }
                if rig.editor.isOpen { await rig.editor.follow(source.url) } else { await rig.editor.open(source.url) }
                let session = try XCTUnwrap(rig.editor.session, "\(source.label): \(rig.editor.phase)")
                let job = EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)
                let queue = EditRenderQueue.editorBlending(for: source.url, engine: rig.engine)
                let picture = Self.picture(await queue.submit(job))
                let developed = Self.ms(start, .now)
                let shown = await preview.value
                let first = early ?? shown
                let slot = recorder.intervals.filter { $0.name == "slot.wait" && ($0.note == "editor" || $0.note == "open") }.reduce(0) { $0 + $1.milliseconds }
                XCTAssertNotNil(picture, "\(source.label): no first picture")
                if let made = store.picture(for: source.url.path, session: .closed, stamp: .of(source.url, version: nil)), let picture {
                    let (differ, largest) = Self.difference(made, picture.image)
                    print("PERF2 same \(source.label): \(differ) bytes differ, largest \(largest)")
                    XCTAssertEqual(differ, 0, "\(source.label): the picture made ahead is not the loupe's")
                }
                if let picture { store.landed(picture.image, cost: picture.cost, for: source.url.path, job: job, base: .of(source.url, version: nil)) }
                peak = max(peak, store.bytes)
                if index > 0 { rows.append((mode, dir, first, developed, slot, nil)) }
                print("PERF2 step \(dir) \(mode) \(source.label): first \(Int(first)) ms, developed \(Int(developed)) ms, editor slot wait \(Int(slot)) ms")
                previous = source.url

                // Quiet on the photo (the dwell), then the mode of the next step.
                try await Task.sleep(for: NeighbourPrefetch.dwell)
                guard index + 1 < walk.count else { continue }
                let nextMode = ["off", "on", "collide"][index % 3]
                if nextMode == "on" {
                    let target = walk[index + 1].url
                    let asked = ContinuousClock.now
                    if let made = await NeighbourPrefetch.make(target, box: box, engine: rig.engine, ifStillWanted: { true }) {
                        store.prefetched(made.picture, cost: made.cost, for: target.path, job: made.job, stamp: made.stamp)
                        peak = max(peak, store.bytes)
                    }
                    let took = Self.ms(asked, .now)
                    print("PERF2 ahead \(walk[index + 1].label): \(Int(took)) ms")
                    rows.append(("ahead", dir, 0, took, 0, took))
                } else if nextMode == "collide", !spares.isEmpty {
                    let target = spares.removeFirst().url
                    let (engine, box) = (rig.engine, box)
                    Task { @MainActor in _ = await NeighbourPrefetch.make(target, box: box, engine: engine, ifStillWanted: { true }) }
                    try await Task.sleep(for: .milliseconds(150))
                }
            }
            if let previous { _ = await rig.editor.step(from: previous) }
        }
        for mode in ["off", "on", "collide"] {
            for dir in ["next", "previous"] {
                let set = rows.filter { $0.mode == mode && $0.dir == dir }
                guard !set.isEmpty else { continue }
                func p(_ values: [Double]) -> String { String(format: "%.0f/%.0f", Self.percentile(values, 50), Self.percentile(values, 95)) }
                print("PERF2 \(mode) \(dir) (\(set.count)): first \(p(set.map(\.first))), developed \(p(set.map(\.developed))), editor slot wait \(p(set.map(\.slot)))")
            }
        }
        let ahead = rows.compactMap(\.ahead)
        if !ahead.isEmpty { print(String(format: "PERF2 ahead render (%d): %.0f/%.0f ms", ahead.count, Self.percentile(ahead, 50), Self.percentile(ahead, 95))) }
        print("PERF2 peak developed bytes kept: \(peak >> 20) MB of \(store.limit >> 20) MB")
    }

    /// Bytes that differ between two pictures of one size, and the largest difference (count -1: not the same size).
    private static func difference(_ one: NSImage, _ other: NSImage) -> (Int, Int) {
        func bytes(_ image: NSImage) -> (Int, Int, [UInt8])? {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let data = cg.dataProvider?.data as Data? else { return nil }
            return (cg.width, cg.height, [UInt8](data))
        }
        guard let a = bytes(one), let b = bytes(other), a.0 == b.0, a.1 == b.1, a.2.count == b.2.count else { return (-1, 0) }
        var differ = 0
        var largest = 0
        for (x, y) in zip(a.2, b.2) where x != y {
            differ += 1
            largest = max(largest, abs(Int(x) - Int(y)))
        }
        return (differ, largest)
    }

    /// The XCTest metric form of the drag: the queue's render interval as Instruments records it, and the wall clock.
    /// Synchronous on purpose: `measure` blocks, and only a test that is not itself a main-actor job lets the run loop
    /// serve the main actor while it waits.
    func testSliderDragSignpostMetric() throws {
        let source = try sources()[0]
        let box = self.box
        var prepared: (EditSession, EditRenderQueue, Control, Rig)?
        let ready = expectation(description: "open")
        Task { @MainActor in
            defer { ready.fulfill() }
            guard let rig = try? await rig() else { return }
            await rig.editor.open(source.url)
            guard let session = rig.editor.session, let exposure = rig.catalogue["light.exposure"] else { return }
            let queue = EditRenderQueue.editorBlending(for: source.url, engine: rig.engine)
            _ = await queue.submit(EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil))
            prepared = (session, queue, exposure, rig)
        }
        wait(for: [ready], timeout: 120)
        let (session, queue, exposure, _) = try XCTUnwrap(prepared)
        let metrics: [XCTMetric] = [XCTOSSignpostMetric(subsystem: "com.hyperhumans.lighttable", category: "perf", name: "queue.render"),
                                    XCTClockMetric()]
        measure(metrics: metrics) {
            let done = expectation(description: "drag")
            Task { @MainActor in
                _ = await Self.drag(session, queue: queue, control: exposure, box: box, seconds: 1, from: 0)
                done.fulfill()
            }
            wait(for: [done], timeout: 60)
        }
    }

    // MARK: The drag driver

    private struct Drag {
        var latencies: [Double] = []
        var intervals: [Double] = []
        var drawn = 0
        var asked = 0
        var tasks: [Task<Drawn, Never>] = []
    }

    /// Moves `control` 120 times a second for `seconds`, as a slider does: each value is an edit, and the loupe asks its
    /// picture at once (the queue drops the ones a newer value supersedes). With `wait`, every ask is waited for.
    private static func drag(_ session: EditSession, queue: EditRenderQueue, control: Control, box: FitRenderSize.Box,
                             seconds: Double, from: Double, wait: Bool = true) async -> Drag {
        var drag = Drag()
        var inputs: [ContinuousClock.Instant] = []
        let ticks = Int(seconds * 120)
        for tick in 0..<ticks {
            let value = from + Double(tick) / Double(ticks) * 1.5
            session.edit(gesture: control.id) { _ = $0.set(control, to: value) }
            let job = EditRenderQueue.Job.of(session, drafts: true, fitBox: box, overlay: nil)
            let input = ContinuousClock.now
            inputs.append(input)
            drag.tasks.append(Task { @MainActor in
                let drawn = draw(await queue.submit(job))
                return Drawn(at: drawn ? .now : input, drawn: drawn)
            })
            drag.asked += 1
            try? await Task.sleep(until: input + .microseconds(8333), clock: .continuous)
        }
        guard wait else { return drag }
        var times: [ContinuousClock.Instant] = []
        for (input, task) in zip(inputs, drag.tasks) {
            let result = await task.value
            guard result.drawn else { continue }
            drag.drawn += 1
            times.append(result.at)
            drag.latencies.append(ms(input, result.at))
        }
        times.sort()
        drag.intervals = zip(times.dropFirst(), times).map { ms($1, $0) }
        return drag
    }

    // MARK: Statistics and output

    private static func singleControls(_ catalogue: ControlCatalogue) -> [Control] {
        ["light.exposure", "contrast", "clarity", "texture", "dehaze", "sharpen", "luminance", "vignette", "grain", "denoise"]
            .compactMap { word in catalogue.controls.first { $0.id == word || ($0.id.lowercased().contains(word) && !word.contains(".")) } }
            .reduce(into: [Control]()) { list, control in if !list.contains(where: { $0.id == control.id }) { list.append(control) } }
    }

    nonisolated static func ms(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Double {
        let d = to - from
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    nonisolated static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    /// Per phase name (with its note): total ms, count, and the ms of it spent on the main thread.
    private static func totals(_ intervals: [Perf.Interval], after start: ContinuousClock.Instant) -> [String: (ms: Double, count: Int, main: Double)] {
        intervals.filter { $0.start >= start }.reduce(into: [:]) { out, interval in
            let key = interval.note.map { "\(interval.name)[\($0)]" } ?? interval.name
            var entry = out[key] ?? (0, 0, 0)
            entry.ms += interval.milliseconds
            entry.count += 1
            if interval.onMain { entry.main += interval.milliseconds }
            out[key] = entry
        }
    }

    /// LT_PERF_TRACE=1: every interval of 2 ms or more, in start order, as offsets from `from`.
    private static func trace(_ title: String, _ intervals: [Perf.Interval], from: ContinuousClock.Instant) {
        guard ProcessInfo.processInfo.environment["LT_PERF_TRACE"] == "1" else { return }
        let lines = intervals.filter { $0.milliseconds >= 2 }.sorted { $0.start < $1.start }.map {
            String(format: "+%.0f %@%@ %.1fms%@", ms(from, $0.start), $0.name, $0.note.map { "[\($0)]" } ?? "", $0.milliseconds, $0.onMain ? " main" : "")
        }
        print("PERF TRACE \(title): " + lines.joined(separator: " | "))
    }

    /// Per phase name: every call's ms.
    private static func perCall(_ intervals: [Perf.Interval]) -> [String: [Double]] {
        intervals.reduce(into: [:]) { out, interval in
            out[interval.note.map { "\(interval.name)[\($0)]" } ?? interval.name, default: []].append(interval.milliseconds)
        }
    }

    private static func machine() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return "\(String(cString: model)), \(ProcessInfo.processInfo.activeProcessorCount) cores, \(ProcessInfo.processInfo.physicalMemory >> 30) GB"
    }

    private struct Report {
        struct Switch {
            var pass, kind, label: String
            var step: Double?
            var preview: Double
            /// PERF1: first pixels from LastRenders (nil: none applied, the preview path is the first picture).
            var early: Double?
            var session, developed: Double
            var oldTail: Double?
            var maxGap, hitch: Double
            var phases: [String: (ms: Double, count: Int, main: Double)]

            var line: String {
                let top = phases.sorted { $0.value.ms > $1.value.ms }.prefix(9)
                    .map { "\($0.key) \(String(format: "%.0f", $0.value.ms))ms x\($0.value.count)" + ($0.value.main > 1 ? " main \(String(format: "%.0f", $0.value.main))" : "") }
                return String(format: "save+step %@ early %@ preview %.0f session %.0f developed %.0f oldTail %@ maxGap %.1f hitch %.0f | ",
                              step.map { String(format: "%.0f", $0) } ?? "-", early.map { String(format: "%.0f", $0) } ?? "-", preview, session, developed,
                              oldTail.map { String(format: "%.0f", $0) } ?? "-", maxGap, hitch) + top.joined(separator: ", ")
            }
        }

        struct DragResult {
            var kind: String
            var latencies, intervals: [Double]
            var drawn, asked: Int
            var release: Double
            var phases: [String: [Double]]

            var line: String {
                let calls = phases.sorted { $0.value.reduce(0, +) > $1.value.reduce(0, +) }.prefix(10)
                    .map { "\($0.key) n\($0.value.count) p50 \(String(format: "%.1f", percentile($0.value, 0.5))) p95 \(String(format: "%.1f", percentile($0.value, 0.95)))" }
                return String(format: "drawn %d/%d latency p50 %.0f p95 %.0f frame interval p50 %.0f p95 %.0f release-to-full %.0f | ", drawn, asked,
                              percentile(latencies, 0.5), percentile(latencies, 0.95), percentile(intervals, 0.5), percentile(intervals, 0.95), release)
                    + calls.joined(separator: ", ")
            }
        }

        var switches: [Switch] = []
        var drags: [DragResult] = []
        var singles: [String: [String: [Double]]] = [:]

        func print() {
            let row = { (name: String, values: [Double]) -> String in
                String(format: "%@ p50 %.0f p95 %.0f (n %d)", name, percentile(values, 0.5), percentile(values, 0.95), values.count)
            }
            for kind in Set(switches.map(\.kind)).sorted() {
                for pass in ["cold", "cold+grid", "warm"] {
                    let list = switches.filter { $0.kind == kind && $0.pass == pass && $0.step != nil }
                    guard !list.isEmpty else { continue }
                    Swift.print("PERF SUMMARY switch \(kind) \(pass): " + [
                        row("save+step", list.compactMap(\.step)), row("first preview", list.map(\.preview)),
                        row("early (hits)", list.compactMap(\.early)), row("first pixels", list.map { $0.early ?? $0.preview }),
                        row("session open", list.map(\.session)), row("developed", list.map(\.developed)),
                        row("old in-flight tail", list.compactMap(\.oldTail)), row("max main gap", list.map(\.maxGap)),
                        row("main hitch total", list.map(\.hitch)),
                    ].joined(separator: "; "))
                }
                let first = switches.filter { $0.kind == kind && $0.step == nil }
                if !first.isEmpty { Swift.print("PERF SUMMARY first open \(kind): " + row("developed", first.map(\.developed))) }
                let drags = self.drags.filter { $0.kind == kind }
                if !drags.isEmpty {
                    Swift.print("PERF SUMMARY drag \(kind): " + [
                        row("frame latency", drags.flatMap(\.latencies)), row("frame interval", drags.flatMap(\.intervals)),
                        row("release-to-full", drags.map(\.release)),
                        "drawn \(drags.map(\.drawn).reduce(0, +))/\(drags.map(\.asked).reduce(0, +))",
                    ].joined(separator: "; "))
                    var merged: [String: [Double]] = [:]
                    for drag in drags { merged.merge(drag.phases) { $0 + $1 } }
                    for (name, values) in merged.sorted(by: { $0.value.reduce(0, +) > $1.value.reduce(0, +) }).prefix(12) {
                        Swift.print("PERF SUMMARY drag phase \(kind) " + row(name, values) + String(format: " total %.0f", values.reduce(0, +)))
                    }
                }
                for (id, byKind) in singles.sorted(by: { $0.key < $1.key }) {
                    if let values = byKind[kind] { Swift.print("PERF SUMMARY single change \(kind) " + row(id, values)) }
                }
            }
        }
    }
}

/// The harness's LastRenders, shared with the leaving render's task as the loupe's @State is.
@MainActor
private final class Renders {
    var store = LastRenders<NSImage>()
}

/// Gaps in a 1 ms tick on the main queue: how long the main thread was held (minus the tick itself).
private final class Heartbeat: @unchecked Sendable {
    // @unchecked: every field is touched on the main queue only.
    private var timer: DispatchSourceTimer?
    private var last = ContinuousClock.now
    private var gaps: [Double] = []

    func start() {
        last = .now
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(1), leeway: .nanoseconds(0))
        timer.setEventHandler { [self] in
            let now = ContinuousClock.now
            gaps.append(max(0, PerfStutterTests.ms(last, now) - 1))
            last = now
        }
        timer.resume()
        self.timer = timer
    }

    func stop() -> [Double] {
        timer?.cancel()
        timer = nil
        let now = ContinuousClock.now
        gaps.append(max(0, PerfStutterTests.ms(last, now) - 1))
        return gaps
    }
}
