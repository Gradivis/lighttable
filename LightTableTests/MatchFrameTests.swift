//
//  MatchFrameTests.swift
//  LightTableTests
//
//  MATCH1: Match to This Frame from a caller's view. Which photos a match goes to (the other
//  checked ones, else the whole photoshoot after a question; never Rejected or filtered-out ones), the frame's colour and
//  tone carried (207-A: and Classic Denoise, never Neural) and its framing, repairs, masks and sharpening never, exposure matched by the light each photo was given, the
//  frame left exactly as it was, a photo with no sidecar matched too, and the run undone as one batch. Every file is in
//  this run's own temporary folder (LightTestRunRoot); the engine is a stand-in keeping each photo's settings by path.
//

import LightTableKit
import XCTest

/// As PasteToSelectionTests' shelf engine: a save writes a photo's settings by path; two numeric controls,
/// `light.exposure` and `effects.clarity`, are read from the document.
private final class MatchShelfEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var disk: [String: [String: Any]] = [:]

    static let paths = ["light.exposure": ("light", "exposure"), "effects.clarity": ("effects", "clarity"), "enhance.denoise": ("enhance", "denoise")]

    func put(_ object: [String: Any], for file: URL) { lock.withLock { disk[file.path] = object } }
    func onDisk(_ file: URL) -> [String: Any] { lock.withLock { disk[file.path] ?? [:] } }

    static func controls(_ object: [String: Any]) -> [String: Double] {
        var values: [String: Double] = [:]
        for (id, path) in paths { values[id] = ((object[path.0] as? [String: Any])?[path.1] as? NSNumber)?.doubleValue ?? 0 }
        return values
    }

    private func developed(_ file: URL, _ edits: EditSession.EngineEdits) -> String {
        var object = (edits.document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]) ?? onDisk(file)
        for (id, value) in edits.overrides {
            guard let path = Self.paths[id] else { continue }
            var inner = object[path.0] as? [String: Any] ?? [:]
            inner[path.1] = value
            object[path.0] = inner
        }
        return EditState.canonical(object)!
    }

    var environment: EditSession.Environment {
        var environment = EditSession.Environment(
            settings: { [self] file, edits in
                let text = developed(file, edits)
                put((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:], for: file)
                return text
            },
            base: { [self] file in Self.controls(onDisk(file)).filter { $0.value != 0 } },
            idle: .seconds(600),
            document: { [self] file in EditState.canonical(onDisk(file)) },
            develop: { [self] file, edits, _ in
                let text = developed(file, edits)
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
                return .init(document: text, controls: Self.controls(object))
            })
        environment.cropRefusal = { _, _, _ in nil }
        return environment
    }
}

@MainActor
final class MatchFrameTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private let engine = MatchShelfEngine()
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "effects.clarity", label: "Clarity", section: "effects", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
        Control(id: "enhance.denoise", label: "Denoise", section: "detail", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain"),
    ])

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableMATCH1/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var context: LoupeEditor.Context {
        let (catalogue, engine) = (catalogue, engine)
        return LoupeEditor.Context(catalogue: { catalogue }, environment: { _ in engine.environment }, confirmLightroom: { true })
    }

    private func photo(_ name: String, _ settings: [String: Any], sidecar: Bool = true) throws -> URL {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        if sidecar { try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "\(name).xmp")) }
        engine.put(settings, for: raw)
        return raw
    }

    private func sidecarBytes(_ raw: URL) throws -> Data { try Data(contentsOf: raw.deletingPathExtension().appendingPathExtension("xmp")) }
    private func value(_ raw: URL, _ section: String, _ key: String) -> Double? {
        ((engine.onDisk(raw)[section] as? [String: Any])?[key] as? NSNumber)?.doubleValue
    }

    private static let crop: [String: Any] = ["left": 0.1, "top": 0.1, "right": 0.9, "bottom": 0.9]
    private static let otherCrop: [String: Any] = ["left": 0.2, "top": 0, "right": 1, "bottom": 0.8]

    /// The frame: exposure 0.5, clarity 30, a white balance, a point curve, a crop, a mask, spots, sharpening, and
    /// Classic Denoise 40 with raw details on.
    private func frame() throws -> URL {
        try photo("FRAME", ["light": ["exposure": 0.5], "effects": ["clarity": 30], "wb": ["mode": "custom", "temperature": 3200],
                            "curve": ["points": [[0, 0], [0.5, 0.7], [1, 1]]], "crop": Self.crop, "masks": [["id": "m1"]],
                            "spots": [["x": 0.5]], "detail": ["sharpness": 80], "enhance": ["denoise": 40, "raw_details": true]])
    }

    /// Shutter, aperture and ISO by photo name; FRAME at 1/125 s, f/4, ISO 100; A given a stop less light (1/250 s).
    private let exif: @Sendable (URL) -> PhotoDetails = { url in
        var d = PhotoDetails()
        switch url.deletingPathExtension().lastPathComponent {
        case "FRAME": d.exposureTime = 1.0 / 125; d.fNumber = 4; d.iso = 100
        case "A": d.exposureTime = 1.0 / 250; d.fNumber = 4; d.iso = 100
        default: break
        }
        return d
    }

    // MARK: Which photos

    func testOtherCheckedPhotosAreMatchedAtOnceInTheGridsOrder() {
        let (frame, a, b, c, hidden) = (URL(fileURLWithPath: "/s/F.CR3"), URL(fileURLWithPath: "/s/A.CR3"), URL(fileURLWithPath: "/s/B.CR3"),
                                        URL(fileURLWithPath: "/s/C.CR3"), URL(fileURLWithPath: "/s/H.CR3"))
        let plan = MatchFrame.plan(reference: frame, checked: [frame, c, a, hidden], shown: [frame, a, b, c], photoshoot: [frame, a, b, c, hidden], rejected: [])
        XCTAssertEqual(plan, .selected([a, c]), "the frame itself and a photo a filter hides are never targets")
        XCTAssertFalse(plan.asksFirst)
        XCTAssertEqual(MatchFrame.plan(reference: frame, checked: [a, b], shown: [frame, a, b], photoshoot: [frame, a, b], rejected: [b]), .selected([a]),
                       "a Rejected photo is never matched")
    }

    func testOnlyTheFrameCheckedAsksThenMatchesEveryPhotoButTheRejected() {
        let (frame, a, b, gone) = (URL(fileURLWithPath: "/s/F.CR3"), URL(fileURLWithPath: "/s/A.CR3"), URL(fileURLWithPath: "/s/B.CR3"), URL(fileURLWithPath: "/s/X.CR3"))
        let plan = MatchFrame.plan(reference: frame, checked: [frame], shown: [frame, a], photoshoot: [frame, a, b, gone], rejected: [gone])
        XCTAssertEqual(plan, .wholePhotoshoot([a, b]), "every photo in the photoshoot, not only those the filter shows")
        XCTAssertTrue(plan.asksFirst)
        XCTAssertEqual(MatchFrame.plan(reference: frame, checked: [], shown: [frame, a], photoshoot: [frame, a], rejected: []), .wholePhotoshoot([a]))
        XCTAssertEqual(MatchFrameWords.wholeQuestion, "This will match all photos in this photoshoot to this frame's editing. Are you sure?")
    }

    // MARK: Exposure

    func testExposureIsMovedByTheLightEachPhotoWasGiven() {
        func d(_ t: Double?, _ f: Double?, _ iso: Int?) -> PhotoDetails {
            var x = PhotoDetails()
            x.exposureTime = t
            x.fNumber = f
            x.iso = iso
            return x
        }
        let frame = d(1.0 / 125, 4, 100)
        XCTAssertEqual(MatchFrame.exposureShift(reference: frame, target: d(1.0 / 250, 4, 100)), 1)
        XCTAssertEqual(MatchFrame.exposureShift(reference: frame, target: d(1.0 / 125, 4, 400)), -2)
        XCTAssertEqual(MatchFrame.exposureShift(reference: frame, target: d(1.0 / 125, 5.6, 100)), 0.97, "f/5.6 is 0.97 of a stop less than f/4")
        XCTAssertEqual(MatchFrame.exposureShift(reference: frame, target: d(nil, 4, 100)), 0, "copied as it is when the metadata is missing")
        XCTAssertEqual(MatchFrame.exposureShift(reference: d(1, 4, nil), target: frame), 0)

        let control = catalogue["light.exposure"]
        let clip = EditClipboard(values: ["light.exposure": 4.5], document: #"{"light":{"exposure":4.5}}"#, groups: MatchFrame.groups)
        let moved = MatchFrame.clipboard(clip, shifted: 1, control: control)
        XCTAssertEqual(moved.values["light.exposure"], 5, "held to the slider's range")
        XCTAssertEqual(moved.document, EditState.canonical(["light": ["exposure": 5]]))
        XCTAssertEqual(MatchFrame.clipboard(clip, shifted: 0, control: control), clip)
    }

    // MARK: A run

    func testAMatchCarriesColourAndToneOnlyLeavesTheFrameAndIsUndoneAsOneBatch() async throws {
        let frame = try frame()
        let frameBefore = EditState.canonical(engine.onDisk(frame))
        let frameSidecar = try sidecarBytes(frame)
        let a = try photo("A", ["light": ["exposure": -1], "crop": Self.otherCrop])
        let b = try photo("B", ["effects": ["clarity": -20], "enhance": ["denoise": 10, "super_resolution": true]])
        let noSidecar = try photo("C", [:], sidecar: false)
        let befores = [a, b, noSidecar].map { EditState.canonical(engine.onDisk($0)) }
        let batch = BatchPaste()
        let sessions = EditSessions()

        let problem = await MatchFrame.run(reference: frame, targets: [frame, a, b, noSidecar], context: context, sessions: sessions,
                                           batch: batch, details: exif)
        XCTAssertNil(problem)
        XCTAssertEqual(batch.run?.kind, .match)
        XCTAssertEqual(batch.run?.changed, [a, b, noSidecar], "the frame is never one of the targets")
        XCTAssertEqual(batch.run?.skipped, [])

        XCTAssertEqual(value(a, "light", "exposure"), 1.5, "the frame's 0.5 plus the stop of light A was not given")
        XCTAssertEqual(value(b, "light", "exposure"), 0.5, "no metadata: the frame's exposure as it is")
        XCTAssertEqual(value(noSidecar, "light", "exposure"), 0.5, "a photo with no sidecar is matched too")
        for target in [a, b, noSidecar] {
            let disk = engine.onDisk(target)
            XCTAssertEqual(value(target, "effects", "clarity"), 30)
            XCTAssertEqual(((disk["wb"] as? [String: Any])?["temperature"] as? NSNumber)?.doubleValue, 3200)
            XCTAssertNotNil(disk["curve"])
            XCTAssertNil(disk["masks"], "masks are never carried")
            XCTAssertNil(disk["spots"], "spots are never carried")
            XCTAssertNil(disk["detail"], "sharpening and the Detail noise reduction are never carried")
            XCTAssertEqual(value(target, "enhance", "denoise"), 40, "207-A: Classic Denoise is carried")
            XCTAssertNil((disk["enhance"] as? [String: Any])?["raw_details"], "nothing else of enhance is carried")
        }
        XCTAssertEqual((engine.onDisk(b)["enhance"] as? [String: Any])?["super_resolution"] as? Bool, true, "B keeps its own super resolution")
        XCTAssertEqual(NSDictionary(dictionary: engine.onDisk(a)["crop"] as? [String: Any] ?? [:]), NSDictionary(dictionary: Self.otherCrop),
                       "A keeps its own crop")
        XCTAssertNil(engine.onDisk(b)["crop"], "the frame's crop is never carried")
        XCTAssertEqual(EditState.canonical(engine.onDisk(frame)), frameBefore, "the frame is never changed")
        XCTAssertEqual(try sidecarBytes(frame), frameSidecar)
        XCTAssertTrue(sessions.sessions.isEmpty, "every photo was saved and let go")
        XCTAssertTrue(batch.canUndo)

        await batch.undo()
        XCTAssertEqual([a, b, noSidecar].map { EditState.canonical(engine.onDisk($0)) }, befores, "one Undo puts every photo back")
        XCTAssertEqual(EditState.canonical(engine.onDisk(frame)), frameBefore)
    }

    func testAMissingFrameMatchesNothingAndSaysWhy() async throws {
        let a = try photo("A", ["light": ["exposure": -1]])
        let batch = BatchPaste()
        let problem = await MatchFrame.run(reference: folder.appending(path: "GONE.CR3"), targets: [a], context: context, sessions: EditSessions(),
                                           batch: batch, details: exif)
        XCTAssertNotNil(problem)
        XCTAssertNil(batch.run, "nothing was started")
        XCTAssertEqual(value(a, "light", "exposure"), -1)
        let none = await MatchFrame.run(reference: a, targets: [a], context: context, sessions: EditSessions(), batch: batch, details: exif)
        XCTAssertEqual(none, MatchFrameWords.nothingToMatch)
    }

    func testAnOfflineTargetIsSkippedWithWhyAndTheRestAreMatched() async throws {
        let frame = try frame()
        let a = try photo("A", [:])
        let gone = folder.appending(path: "GONE.CR3")
        let batch = BatchPaste()
        await MatchFrame.run(reference: frame, targets: [gone, a], context: context, sessions: EditSessions(), batch: batch, details: exif)
        XCTAssertEqual(batch.run?.changed, [a])
        XCTAssertEqual(batch.run?.skipped, [BatchPaste.Skip(file: gone, reason: EditWords.batchPasteOffline)])
        XCTAssertEqual(EditWords.batchPasteSummary(try XCTUnwrap(batch.run)), "Matched 1 photo to FRAME.CR3: Main 1. 1 skipped.")
    }

    // MARK: 207-A: Classic Denoise, Neural Denoise and which frame

    func testAPhotoWithNeuralDenoiseOnKeepsItsOwnDenoise() async throws {
        let raw = try photo("N", ["enhance": ["denoise": 0]])
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment) { true }
        let target = try XCTUnwrap(opened)
        target.setNeuralDenoise(SuperDenoiseSettings(on: true, amount: 50))
        var clip = EditClipboard(values: ["enhance.denoise": 40], document: #"{"enhance":{"denoise":40}}"#, groups: MatchFrame.groups)
        clip.classicDenoise = true
        _ = try await target.paste(clip)
        XCTAssertEqual(target.edits.value(try XCTUnwrap(catalogue["enhance.denoise"])), 0, "one denoise at a time: Neural stays, Classic is not carried")
        XCTAssertTrue(target.superDenoise.on)
        XCTAssertEqual(target.superDenoise.amount, 50, "Neural Denoise is never carried or changed")
    }

    func testTheMenuTheProgressAndTheQuestionNameTheFrameAndWarnAboutNeuralDenoise() {
        XCTAssertEqual(MatchFrameWords.menuItem("5DM01201.CR2"), "Match to This Frame (5DM01201.CR2)")
        XCTAssertEqual(PhotoMenuCommands(photoName: "5DM01201.CR2").entries.first { $0.id == "matchToFrame" }?.title, "Match to This Frame (5DM01201.CR2)")
        var run = BatchPaste.Run(kind: .match, total: 8, frame: "5DM01201.CR2")
        run.done = 2
        XCTAssertEqual(EditWords.batchPasteProgress(run), "Matching to 5DM01201.CR2: 2 of 8")
        XCTAssertEqual(BackgroundJob.batchPaste(run).name, "Matching to 5DM01201.CR2")
        let words = MatchFrameWords.wholeMessage("5DM01201.CR2")
        XCTAssertTrue(words.contains("Classic Denoise"), words)
        XCTAssertTrue(words.contains("Neural Denoise is not carried"), words)
        for word in ["\u{2014}", " shoot ", "working copy"] { XCTAssertFalse(words.lowercased().contains(word), word) }
    }
}
