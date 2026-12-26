//
//  EditPresetAuditTests.swift
//  LightTableTests
//
//  Slice 4a (diagnosis, fixed by 4b: the app now adopts the engine's whole settings document, so every preset
//  matches the engine and only the engine's own no-ops remain): every preset the app can list, applied through the
//  app's own path (EditSession.applyPreset on the linked-in engine, as a click in the Presets box does) at the
//  default Amount (100) and at 50, rendered and
//  compared with the same photo and no preset. Beside it the engine's own answer (`preset.apply` on the settings
//  document, through `Environment.develop`) is rendered as the ground truth, and the saved settings of both are compared
//  key by key, so the keys the app drops are named. The presets are the two bundled examples, LightCraft 0.21.1's own
//  built-in presets (copied into a fixture under our own ids) and a few made up in the shape Lightroom B&W presets take
//  once imported. The photos are a made-up colour chart PNG and, where present, a copy of the approved CR2 sample.
//  Everything is made in this run's own temporary folder; nothing is deleted. The table is printed, attached and, with
//  LT_AUDIT_REPORT set, written there.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class EditPresetAuditTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    /// No-ops in LightCraft itself, not ours: a B&W mix does nothing while the treatment stays colour. Through the app's
    /// path (slice 4b: the engine's whole document is adopted) every other preset changes the picture.
    static let engineNoOps: Set<String> = ["audit.made.bw-mix-only"]

    nonisolated static let noOpMean = 0.5
    static let gapMean = 1.0

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePresetAudit/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Presets

    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }

    /// Shapes a Lightroom B&W preset takes once LightCraft has imported it (crs.rs): the treatment, the gray mixer, a
    /// point curve, a profile.
    static let madeUp = #"""
    {"format":"lightcraft.preset","version":1,"presets":[
     {"id":"audit.made.bw-only","name":"Treatment B&W only","group":"Made up","settings":{"treatment":"bw"}},
     {"id":"audit.made.bw-lightroom","name":"Lightroom-style B&W","group":"Made up","settings":{"treatment":"bw","bw_mix":{"red":20.0,"orange":10.0,"yellow":-10.0,"blue":-25.0},"curve":{"master":[{"x":0.0,"y":0.06},{"x":0.25,"y":0.2},{"x":0.75,"y":0.82},{"x":1.0,"y":0.96}]}}},
     {"id":"audit.made.bw-mix-only","name":"B&W mix only","group":"Made up","settings":{"bw_mix":{"red":40.0,"blue":-40.0}}},
     {"id":"audit.made.point-curve","name":"Point curve only","group":"Made up","settings":{"curve":{"master":[{"x":0.0,"y":0.1},{"x":0.25,"y":0.15},{"x":0.75,"y":0.88},{"x":1.0,"y":0.92}]}}},
     {"id":"audit.made.profile-mono","name":"Profile Monochrome only","group":"Made up","settings":{"profile":{"id":"lc.mono","amount":100.0}}},
     {"id":"audit.made.contrast","name":"Contrast only (control)","group":"Made up","settings":{"light":{"contrast":40.0}}}
    ]}
    """#

    private func presets() throws -> [EditPreset] {
        let shelf = folder.appending(path: "Recipes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
        for name in ["Example Brighter.lcpreset", "Example Moody.lcpreset"] {
            try fm.copyItem(at: repo.appending(path: "Resources/Presets/\(name)"), to: shelf.appending(path: name))
        }
        try fm.copyItem(at: repo.appending(path: "LightTableTests/Fixtures/recipe-audit/lightcraft-builtins-0.21.1.lcpreset"),
                        to: shelf.appending(path: "lightcraft-builtins.lcpreset"))
        try Data(Self.madeUp.utf8).write(to: shelf.appending(path: "made-up.lcpreset"))
        let listing = EditPresetLibrary.read(folder: shelf)
        XCTAssertEqual(listing.problems, [])
        return listing.presets
    }

    // MARK: Photos

    /// A colour chart: hue across, brightness down, a grey strip at the bottom.
    private func chart() throws -> URL {
        let (width, height) = (360, 240)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if y >= height - 40 {
                    let g = UInt8(255 * x / (width - 1))
                    (pixels[i], pixels[i + 1], pixels[i + 2]) = (g, g, g)
                    continue
                }
                let h = Double(x) / Double(width) * 6
                let v = 0.15 + 0.85 * (1 - Double(y) / Double(height - 40))
                let f = h - floor(h)
                let (p, q, t) = (0.15 * v, v * (1 - 0.85 * f), v * (1 - 0.85 * (1 - f)))
                let rgb: (Double, Double, Double) = switch Int(h) % 6 {
                case 0: (v, t, p)
                case 1: (q, v, p)
                case 2: (p, v, t)
                case 3: (p, q, v)
                case 4: (t, p, v)
                default: (v, p, q)
                }
                (pixels[i], pixels[i + 1], pixels[i + 2]) = (UInt8(rgb.0 * 255), UInt8(rgb.1 * 255), UInt8(rgb.2 * 255))
            }
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: "chart.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func raw() throws -> URL? {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        guard fm.fileExists(atPath: sample.path) else { return nil }
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        return raw
    }

    // MARK: Measuring

    struct Diff {
        var mean: Double
        var max: Int
        var noOp: Bool { mean < EditPresetAuditTests.noOpMean }
    }

    static func diff(_ a: RenderedImage, _ b: RenderedImage) -> Diff {
        guard a.width == b.width, a.height == b.height else { return Diff(mean: 255, max: 255) }
        var total = 0
        var most = 0
        a.rgba.withUnsafeBytes { pa in
            b.rgba.withUnsafeBytes { pb in
                for y in 0..<a.height {
                    for x in 0..<a.width {
                        for c in 0..<3 {
                            let d = abs(Int(pa[y * a.stride + x * 4 + c]) - Int(pb[y * b.stride + x * 4 + c]))
                            total += d
                            most = Swift.max(most, d)
                        }
                    }
                }
            }
        }
        return Diff(mean: Double(total) / Double(a.width * a.height * 3), max: most)
    }

    /// Every leaf of a settings document as `path=value`, so two documents can be compared key by key.
    static func leaves(_ text: String) -> [String: String] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return [:] }
        var out: [String: String] = [:]
        func walk(_ value: Any, _ path: String) {
            if let dict = value as? [String: Any] {
                for (key, inner) in dict { walk(inner, path.isEmpty ? key : "\(path).\(key)") }
            } else if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) {
                out[path] = String(decoding: data, as: UTF8.self)
            }
        }
        walk(object, "")
        return out
    }

    /// The keys whose value differs between two documents, numbers compared loosely (a float written back can move in
    /// its last digit).
    static func changedKeys(_ before: String, _ after: String) -> Set<String> {
        let (a, b) = (leaves(before), leaves(after))
        return Set(a.keys).union(b.keys).filter { key in
            guard let x = a[key], let y = b[key] else { return true }
            if let p = Double(x), let q = Double(y) { return abs(p - q) > 1e-6 }
            return x != y
        }
    }

    struct Row {
        var photo: String
        var preset: EditPreset
        var amount: Int
        var app: Diff
        var truth: Diff
        /// The app's picture against the engine's own.
        var gap = Diff(mean: 0, max: 0)
        var appKeys: Set<String>
        var truthKeys: Set<String>
        var error: String?
        var dropped: [String] { truthKeys.subtracting(appKeys).sorted() }
    }

    private var requestID: UInt64 = 0

    private func render(_ engine: EmbeddedRenderEngine, _ photo: PhotoID) async throws -> RenderedImage {
        requestID += 1
        return try await engine.render(RenderRequest(photo: photo, width: 320, height: 320, requestID: requestID), priority: .editor)
    }

    private func audit(_ original: URL, name: String, presets: [EditPreset], amounts: [Int]) async throws -> [Row] {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config-\(name)", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let photo = try await engine.open(original)
        try await engine.setEdits(session.renderArguments, of: photo)
        let before = try await render(engine, photo)
        let document = try await environment.settings(original, .init())
        var rows: [Row] = []
        for preset in presets {
            for amount in amounts {
                session.endGesture()
                session.startPresetOver()
                var row = Row(photo: name, preset: preset, amount: amount, app: Diff(mean: 0, max: 0), truth: Diff(mean: 0, max: 0), appKeys: [], truthKeys: [])
                do {
                    let changed = try await session.applyPreset(preset, amount: amount)
                    try await engine.setEdits(session.renderArguments, of: photo)
                    let applied = try await render(engine, photo)
                    row.app = Self.diff(before, applied)
                    let saved = try await environment.settings(original, .init(document: session.document, overrides: session.edits.overrides, profile: session.edits.profileEdit))
                    row.appKeys = Self.changedKeys(document, saved)
                    if changed { session.endGesture(); XCTAssertTrue(session.undo()) }
                    XCTAssertTrue(session.edits.isEmpty, "back to no preset before the next")

                    let params = String(decoding: try JSONSerialization.data(withJSONObject: ["id": preset.id, "amount": amount]), as: UTF8.self)
                    let developed = try await environment.develop(original, .init(), .init(id: "preset.apply", params: params))
                    try await engine.setEdits(values: [:], document: developed.document, of: photo)
                    let truth = try await render(engine, photo)
                    row.truth = Self.diff(before, truth)
                    row.gap = Self.diff(applied, truth)
                    row.truthKeys = Self.changedKeys(document, developed.document)
                    try await engine.setEdits(session.renderArguments, of: photo)
                } catch {
                    row.error = "\(error)"
                }
                rows.append(row)
            }
        }
        await engine.closePhoto(photo)
        return rows
    }

    private func table(_ rows: [Row]) -> String {
        func f(_ d: Diff) -> String { String(format: "%6.2f/%3d", d.mean, d.max) }
        var lines = ["photo | preset (id) | amount | app mean/max | engine mean/max | app vs engine | app no-op | keys the engine changes that the app drops"]
        for row in rows {
            let words = row.error.map { " ERROR \($0)" } ?? ""
            lines.append("\(row.photo) | \(row.preset.group) / \(row.preset.name) (\(row.preset.id)) | \(row.amount) | \(f(row.app)) | \(f(row.truth)) | \(f(row.gap)) | "
                         + "\(row.app.noOp ? "YES" : "no") | \(row.dropped.joined(separator: ", "))\(words)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: The audit

    func testEveryPresetChangesThePictureThroughTheAppsOwnPath() async throws {
        let presets = try presets()
        XCTAssertEqual(presets.count, 2 + 41 + 6)
        var rows = try await audit(try chart(), name: "chart", presets: presets, amounts: [EditPresetPanel.defaultAmount, 50])
        if let raw = try raw() {
            rows += try await audit(raw, name: "cr2", presets: presets, amounts: [EditPresetPanel.defaultAmount])
        }
        let text = table(rows)
        print("PRESET AUDIT\n" + text)
        let attachment = XCTAttachment(string: text)
        attachment.name = "recipe-audit.txt"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["LT_AUDIT_REPORT"] {
            try? Data(text.utf8).write(to: URL(fileURLWithPath: path))
        }

        XCTAssertEqual(rows.compactMap(\.error), [], "every preset applies without an error")
        let chartDefault = rows.filter { $0.photo == "chart" && $0.amount == EditPresetPanel.defaultAmount }
        XCTAssertEqual(Set(chartDefault.filter(\.app.noOp).map(\.preset.id)), Self.engineNoOps, "the app's no-ops are the engine's own")
        XCTAssertEqual(Set(chartDefault.filter(\.truth.noOp).map(\.preset.id)), Self.engineNoOps, "the engine's own preset.apply changes every other picture")
        // At both Amounts, on the chart and (when the sample is there) the raw, the app's picture is the engine's own.
        XCTAssertEqual(rows.filter { $0.gap.mean >= Self.gapMean }.map { "\($0.photo) \($0.preset.id) \($0.amount)" }, [],
                       "the app's picture is the engine's own for every preset")
    }
}

// MARK: Slice 4b: the preset's whole document is adopted

extension EditPresetAuditTests {
    private struct Bench {
        var engine: EmbeddedRenderEngine
        var environment: EditSession.Environment
        var session: EditSession
        var photo: PhotoID
        var original: URL
    }

    private func bench(_ original: URL, name: String) async throws -> Bench {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config-\(name)", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        return Bench(engine: engine, environment: environment, session: session, photo: try await engine.open(original), original: original)
    }

    private func picture(_ bench: Bench) async throws -> RenderedImage {
        try await bench.engine.setEdits(bench.session.renderArguments, of: bench.photo)
        return try await render(bench.engine, bench.photo)
    }

    private func preset(_ id: String) throws -> EditPreset {
        try XCTUnwrap(try presets().first { $0.id == id })
    }

    /// The mean gap between a picture's channels: 0 when it is grey.
    private static func greyness(_ image: RenderedImage) -> Double {
        var total = 0
        image.rgba.withUnsafeBytes { p in
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let i = y * image.stride + x * 4
                    total += abs(Int(p[i]) - Int(p[i + 1])) + abs(Int(p[i + 1]) - Int(p[i + 2]))
                }
            }
        }
        return Double(total) / Double(image.width * image.height * 2)
    }

    private func treatment(of document: String?) -> String? {
        let object = document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        return object?["treatment"] as? String
    }

    func testABlackAndWhitePresetMakesAGreyPictureAndSavesItsTreatment() async throws {
        let bench = try await bench(try chart(), name: "bw")
        let before = try await picture(bench)
        XCTAssertGreaterThan(Self.greyness(before), 5, "the chart is in colour")
        let changed = try await bench.session.applyPreset(try preset("audit.made.bw-only"), amount: 100)
        XCTAssertTrue(changed)
        bench.session.endGesture()
        let after = try await picture(bench)
        XCTAssertLessThan(Self.greyness(after), 1, "R=G=B within a tolerance")
        XCTAssertEqual(treatment(of: bench.session.document), "bw", "the document the sidecar's lc:settings is written from")

        await bench.session.flush()
        let sidecar = try XCTUnwrap(LightCraft.sidecar(of: bench.original))
        let saved = try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)
        XCTAssertEqual(treatment(of: saved), "bw", "lc:settings carries the treatment")

        let reopened = try await EditSession.open(bench.original, catalogue: try await bench.engine.catalogue(), environment: bench.environment) { true }
        let again = try XCTUnwrap(reopened)
        XCTAssertEqual(treatment(of: again.document), "bw", "a reopened photo shows the same result")
        await bench.engine.closePhoto(bench.photo)
        let photo = try await bench.engine.open(bench.original)
        try await bench.engine.setEdits(again.renderArguments, of: photo)
        let reread = try await render(bench.engine, photo)
        XCTAssertLessThan(Self.diff(after, reread).mean, Self.noOpMean)
    }

    func testAPointCurveAloneAndAMonochromeProfileAloneChangeThePicture() async throws {
        for id in ["audit.made.point-curve", "audit.made.profile-mono"] {
            let bench = try await bench(try chart(), name: id)
            let before = try await picture(bench)
            let changed = try await bench.session.applyPreset(try preset(id), amount: 100)
            XCTAssertTrue(changed)
            let after = try await picture(bench)
            XCTAssertFalse(Self.diff(before, after).noOp, "\(id) changes the picture")
            await bench.engine.closePhoto(bench.photo)
        }
    }

    func testUndoReturnsExactlyToTheDocumentBeforeThePreset() async throws {
        let bench = try await bench(try chart(), name: "undo")
        let documentBefore = bench.session.document
        let before = try await picture(bench)
        let changed = try await bench.session.applyPreset(try preset("audit.made.bw-lightroom"), amount: 100)
        XCTAssertTrue(changed)
        XCTAssertNotEqual(bench.session.document, documentBefore)
        bench.session.endGesture()
        XCTAssertTrue(bench.session.undo())
        XCTAssertEqual(bench.session.document, documentBefore)
        XCTAssertTrue(bench.session.edits.isEmpty)
        XCTAssertFalse(bench.session.undo(), "one step for the preset")
        let undone = try await picture(bench)
        XCTAssertEqual(Self.diff(before, undone).mean, 0)
        XCTAssertTrue(bench.session.redo())
        XCTAssertEqual(treatment(of: bench.session.document), "bw")
    }

    func testAnAmountDragStartsFromBeforeThePresetAndNeverStacks() async throws {
        let preset = try preset("audit.made.bw-lightroom")
        let dragged = try await bench(try chart(), name: "drag")
        let documentBefore = dragged.session.document
        for amount in [100, 80, 50] { try await dragged.session.applyPreset(preset, amount: amount) }
        let draggedPicture = try await picture(dragged)
        dragged.session.endGesture()

        let once = try await bench(try chart(), name: "once")
        try await once.session.applyPreset(preset, amount: 50)
        let oncePicture = try await picture(once)
        XCTAssertEqual(Self.diff(draggedPicture, oncePicture).mean, 0, "the same as asking for 50 from the start")

        XCTAssertTrue(dragged.session.undo())
        XCTAssertEqual(dragged.session.document, documentBefore, "the whole drag is one undo step")
        XCTAssertFalse(dragged.session.undo())
    }

    /// CURVE1 (closes the gap slice 4b left): the CLI path takes the preset's whole settings document, as the embedded
    /// engine does, so a preset's treatment, profile, point curves and `wb.scale` are no longer dropped.
    func testTheCLIPathKeepsTheWholeDocumentAPresetLeaves() async throws {
        let id = "audit.made.bw-lightroom"
        let document = #"{"curve":{"master":[{"x":0,"y":0.06}]},"treatment":"bw"}"#
        let lines = #"{"command":"develop.get","ok":true,"result":\#(document)}"# + "\n"
            + #"{"command":"develop.controls","ok":true,"result":[{"id":"light.contrast","value":7.0}]}"# + "\n"
        let asked = Asked()
        let bridge = EditCLIBridge(cli: "/fake/lightcraft-cli", runner: { _, arguments in
            asked.add(arguments)
            return .init(status: 0, stdout: lines)
        })
        let catalogue = try await EmbeddedRenderEngine(configFolder: folder.appending(path: "config-cli", directoryHint: .isDirectory)).catalogue()
        let environment = EditSession.Environment.cli(bridge, catalogue: catalogue)
        XCTAssertFalse(environment.runsCommands)
        let start = #"{"treatment":"color"}"#
        let answer = try await environment.preset(try chart(), .init(document: start), try preset(id).file, id, 100)
        XCTAssertEqual(Self.leaves(try XCTUnwrap(answer.document))["treatment"], #""bw""#)
        XCTAssertEqual(Self.points(Self.leaves(try XCTUnwrap(answer.document))["curve.master"]), [0, 0.06])
        XCTAssertEqual(answer.controls, ["light.contrast": 7])
        let sent = try XCTUnwrap(asked.all.last)
        XCTAssertEqual(Array(sent[3...4]), ["develop.merge", "settings=\(start)"], "the start's document goes in first")
        XCTAssertEqual(Array(sent.suffix(2)), ["develop.get", "develop.controls"])
    }

    /// CURVE1, real CLI and the linked-in engine on copies of the approved CR2, each beside the same Lightroom sidecar:
    /// a preset with a point curve, a profile, a treatment and a white balance applied through the CLI path saves the same
    /// `lc:settings` as through the embedded path, the CLI's export (Export to Finals' arguments, at 512 px) of both
    /// sidecars is the same picture, Lightroom's `crs:` values are left exactly as they were, and an undo saved after it
    /// takes the curve out again. Everything is made in this run's own folder; the sample itself is only read.
    func testAPresetThroughTheCLIPathSavesWhatTheEmbeddedPathSaves() async throws {
        let cli = try RealSample.cli()
        let sample = try RealSample.cr2()
        let file = folder.appending(path: "curve1.lcpreset")
        try Data(Self.curvePreset.utf8).write(to: file)
        let preset = try XCTUnwrap(EditPresetLibrary.read(folder: folder).presets.first { $0.id == "curve1.full" })

        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config-curve1", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)
        let viaCLI = try copy(sample, into: "cli")
        let viaEngine = try copy(sample, into: "embedded")
        let untouched = try copy(sample, into: "untouched")
        let crsBefore = try XCTUnwrap(SidecarReader.read(sidecar(of: viaCLI))?.crsValues)
        XCTAssertFalse(crsBefore.isEmpty)

        var saved: [String] = []
        for (original, environment) in [(viaCLI, EditSession.Environment.cli(bridge, catalogue: catalogue, idle: .seconds(600))),
                                        (viaEngine, EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600)))] {
            let opening = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
            let session = try XCTUnwrap(opening)
            let applied = try await session.applyPreset(preset, amount: 100)
            XCTAssertTrue(applied)
            session.endGesture()
            await session.save()
            XCTAssertEqual(session.saving, .saved)
            saved.append(try XCTUnwrap(SidecarReader.read(sidecar(of: original))?.lcSettings))
            _ = await session.close()
        }
        let (cliSaved, engineSaved) = (saved[0], saved[1])
        // The two engines already differ on some keys for the photo as opened (the process, below): those are not the
        // preset's and are left out.
        let openedCLI = try await bridge.document(of: untouched)
        let openedEngine = try await engine.settings(of: untouched, overrides: [:])
        let apart = Self.changedKeys(openedEngine, openedCLI)
        XCTAssertEqual(Self.changedKeys(engineSaved, cliSaved).subtracting(apart).sorted(), [], "the CLI path saves what the embedded path saves")
        let leaves = Self.leaves(cliSaved)
        XCTAssertEqual(leaves["treatment"], #""bw""#)
        XCTAssertEqual(leaves["profile.id"], #""lc.mono""#)
        XCTAssertEqual(leaves["wb.scale"], #""kelvin""#)
        XCTAssertEqual(leaves["wb.temp"].flatMap(Double.init), 5600)
        XCTAssertEqual(Self.points(leaves["curve.master"]), [0, 0.1, 0.5, 0.6, 1, 0.95])
        for original in [viaCLI, viaEngine] {
            XCTAssertEqual(SidecarReader.read(sidecar(of: original))?.crsValues.sorted(), crsBefore.sorted(), "Lightroom's values are kept as they were")
            XCTAssertTrue(try String(contentsOf: sidecar(of: original), encoding: .utf8).contains(#"crs:Exposure2012="+0.35""#))
        }

        // `process` differs (PIN1): the CLI path runs Homebrew lightcraft-cli, still 0.22.0 (upstream has not released
        // past it), which opens new photos at process 14, while the embedded engine at 6b3b7ea opens them at 17. Processes
        // 15 to 17 change only brush flow, brush feather and ProRAW tone, so the picture comparison below is enough.
        // The lens profile no longer differs (LENS1): both engines read lensfun's database and turn it on for this CR2.
        // UP23 (CP2, process V1004): a new raw on the embedded engine also starts on the Adobe-like base, luminance NR 20
        // and sharpening 35; the 0.22.0 CLI keeps 40 and neither, and its export ignores the base, so the pictures below
        // still compare.
        XCTAssertEqual(apart, ["process", "detail.sharpen_amount", "profile.standard_base", "detail.nr_luminance"], "the only keys the engines read differently for this photo")

        let pictureCLI = try await export(viaCLI, cli: cli)
        let pictureEngine = try await export(viaEngine, cli: cli)
        let pictureUntouched = try await export(untouched, cli: cli)
        XCTAssertLessThan(Self.diff(pictureCLI, pictureEngine).mean, Self.gapMean, "the same export from either sidecar")
        XCTAssertGreaterThan(Self.diff(pictureCLI, pictureUntouched).mean, 5, "the preset is in the export")
        XCTAssertLessThan(Self.greyness(pictureCLI), 1, "black and white")

        // An undo, saved, puts the photo's own settings back: the curve, profile and treatment go with it.
        let opened = openedCLI
        let opening = try await EditSession.open(untouched, catalogue: catalogue, environment: .cli(bridge, catalogue: catalogue, idle: .seconds(600))) { true }
        let session = try XCTUnwrap(opening)
        XCTAssertNil(session.document, "the CLI's document is never handed to the tools")
        let applied = try await session.applyPreset(preset, amount: 100)
        XCTAssertTrue(applied)
        session.endGesture()
        await session.save()
        XCTAssertEqual(Self.leaves(try XCTUnwrap(SidecarReader.read(sidecar(of: untouched))?.lcSettings))["treatment"], #""bw""#)
        XCTAssertTrue(session.undo())
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let undone = try XCTUnwrap(SidecarReader.read(sidecar(of: untouched))?.lcSettings)
        XCTAssertEqual(Self.leaves(undone)["curve.master"], "[]")
        XCTAssertEqual(Self.changedKeys(opened, undone).sorted(), [], "back to the photo's own settings")
        XCTAssertEqual(SidecarReader.read(sidecar(of: untouched))?.crsValues.sorted(), crsBefore.sorted())
        _ = await session.close()
    }

    static let curvePreset = #"""
    {"format":"lightcraft.preset","version":1,"presets":[{"id":"curve1.full","name":"Curve, profile, treatment","group":"CURVE1","settings":{"treatment":"bw","profile":{"id":"lc.mono","amount":100.0},"light":{"contrast":30.0},"wb":{"mode":"custom","temp":5600.0,"tint":5.0,"scale":"kelvin"},"curve":{"master":[{"x":0.0,"y":0.1},{"x":0.5,"y":0.6},{"x":1.0,"y":0.95}]}}}]}
    """#

    /// A sidecar as Lightroom leaves one: `crs:` settings only.
    static let lightroomSidecar = """
    <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Version="15.4" crs:ProcessVersion="11.0"
        crs:Exposure2012="+0.35" crs:Contrast2012="-12" crs:Vibrance="+15" crs:HasSettings="True"/>
     </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """

    private func copy(_ sample: URL, into name: String) throws -> URL {
        let place = folder.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: place, withIntermediateDirectories: true)
        let raw = place.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        try Data(Self.lightroomSidecar.utf8).write(to: place.appending(path: "IMG.xmp"))
        return raw
    }

    /// A point curve's numbers in order (x, y, x, y ...), so a float written back in its last digit still compares.
    static func points(_ text: String?) -> [Double] {
        guard let text, let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Double]] else { return [] }
        return list.flatMap { [(($0["x"] ?? .nan) * 1e6).rounded() / 1e6, (($0["y"] ?? .nan) * 1e6).rounded() / 1e6] }
    }

    private func sidecar(of original: URL) -> URL { original.deletingPathExtension().appendingPathExtension("xmp") }

    /// The CLI's export of the original with its sidecar, with Export to Finals' own arguments, at 512 px.
    private func export(_ original: URL, cli: String) async throws -> RenderedImage {
        let output = original.deletingLastPathComponent().appending(path: "export.jpg")
        let ran = await LightCraft.runner(cli, LightCraft.renderArguments(original, to: output) + ["--size", "512"])
        XCTAssertEqual(ran.status, 0, ran.stdout)
        return try XCTUnwrap(CLIRenderEngine.rgba(output, width: 512, height: 512, requestID: 0))
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String]] = []
    func add(_ arguments: [String]) { lock.withLock { list.append(arguments) } }
    var all: [[String]] { lock.withLock { list } }
}

// MARK: The user's own presets (opt-in)

extension EditPresetAuditTests {
    /// Opt-in: with LT_RECIPES_DIR naming a read-only copy of a presets folder, every preset in it goes through the same
    /// app-versus-engine comparison on the chart at the default Amount. Only preset names, picture differences and the
    /// names of the settings keys the engine changes are printed; the copy is never written to and nothing is deleted.
    /// Skips when LT_RECIPES_DIR is unset (never defaulted, so a plain run cannot reach a real presets folder). To run it,
    /// on the read-only copy only: TEST_RUNNER_LT_RECIPES_DIR=/path/to/presets-copy xcodebuild test ...
    /// When it runs it is a gate: no preset errors, every gap under the sibling test's gapMean, and no dropped keys.
    func testAPresetsFolderGivenByTheEnvironmentMatchesTheEngine() async throws {
        guard let path = ProcessInfo.processInfo.environment["LT_RECIPES_DIR"] else { throw XCTSkip("LT_RECIPES_DIR is not set") }
        let listing = EditPresetLibrary.read(folder: URL(fileURLWithPath: path, isDirectory: true))
        XCTAssertEqual(listing.problems, [])
        let rows = try await audit(try chart(), name: "chart", presets: listing.presets, amounts: [EditPresetPanel.defaultAmount])
        var lines = ["preset | app vs engine mean/max | app no-op | keys the engine changes | of which the app dropped"]
        for row in rows {
            let gap = String(format: "%6.2f/%3d", row.gap.mean, row.gap.max)
            lines.append("\(row.preset.name) | \(gap) | \(row.app.noOp ? "YES" : "no") | \(row.truthKeys.sorted().joined(separator: ", ")) | "
                         + "\(row.dropped.joined(separator: ", "))\(row.error.map { " ERROR \($0)" } ?? "")")
        }
        let text = lines.joined(separator: "\n")
        print("OWN PRESETS AUDIT\n" + text)
        let attachment = XCTAttachment(string: text)
        attachment.name = "own-presets-audit.txt"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(rows.compactMap(\.error), [], "every preset in the folder applies without an error")
        XCTAssertEqual(rows.filter { $0.gap.mean >= Self.gapMean }.map { "\($0.preset.name) \($0.gap.mean)" }, [],
                       "the app's picture is the engine's own for every preset in the folder")
        XCTAssertEqual(rows.filter { !$0.dropped.isEmpty }.map { "\($0.preset.name): \($0.dropped.joined(separator: ", "))" }, [],
                       "the app drops none of the keys the engine changes")
    }
}
