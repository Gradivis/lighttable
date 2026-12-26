//
//  FinalsFIN1Tests.swift
//  LightTableTests
//
//  FIN1, from the caller, with the real engine (and the real lightcraft-cli where a test says
//  so) on copies of a Canon CR2 and a Fuji RAF in this run's own folder; the samples themselves are only read:
//  - Export to Finals makes the export sheet's JPEG (q98, 4:4:4, the same pixels), with ICC, EXIF and XMP;
//  - Update finals checks the new file, keeps the old final as .bak and swaps them in one step;
//  - a failed check, encode or swap leaves the old final exactly as it was;
//  - Lightroom's `crs:` (crop, lens profile, exposure) is ignored on both engine paths, which agree;
//  - a LightTable save keeps every `crs:` key byte for byte;
//  - HIST2's Original is the opened state of a crs-only photo (no "Before history" row).
//

import LightTableKit
import XCTest

@MainActor
final class FinalsFIN1Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableFIN1/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: Samples

    private static func sample(_ variable: String, _ fallback: String) throws -> URL {
        let path = ProcessInfo.processInfo.environment[variable] ?? TestSamples.folder + fallback
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no sample at \(path): set \(variable)")
        return URL(fileURLWithPath: path)
    }

    private static func cr2() throws -> URL { try sample("LT_RAW_SAMPLE", "/rawforge-spike/5DM39758.CR2") }
    private static func raf() throws -> URL { try sample("LT_RAF_SAMPLE", "/lt-raf-sample/DSCF6996.RAF") }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A copy of `sample` named `IMG.<ext>` in its own folder, with `sidecar` beside it when given.
    private func copy(_ sample: URL, into name: String, sidecar: String? = nil) throws -> URL {
        let place = try folder(name)
        let raw = place.appending(path: "IMG." + sample.pathExtension)
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        if let sidecar { try Data(sidecar.utf8).write(to: place.appending(path: "IMG.xmp")) }
        return raw
    }

    private func engine(_ name: String = "config") throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: root.appending(path: name, directoryHint: .isDirectory))
    }

    /// A sidecar as Lightroom leaves one, with a crop, the lens profile on and an exposure: `crs:` settings only.
    static let lightroomSidecar = """
    <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Version="15.4" crs:ProcessVersion="11.0"
        crs:Exposure2012="+0.85" crs:Contrast2012="-12" crs:Vibrance="+15" crs:HasSettings="True"
        crs:LensProfileEnable="1" crs:HasCrop="True" crs:CropTop="0.1" crs:CropLeft="0.12" crs:CropBottom="0.9"
        crs:CropRight="0.85" crs:CropAngle="0"/>
     </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """

    // MARK: JPEG bytes

    private func segments(_ url: URL) throws -> [FinalCheck.Segment] {
        try XCTUnwrap(FinalCheck.segments(try Data(contentsOf: url)), "\(url.lastPathComponent)'s markers")
    }

    /// The baseline frame's three components' sampling factors (0x11 each: 4:4:4).
    private func sampling(_ url: URL) throws -> [UInt8] {
        let frame = try XCTUnwrap(try segments(url).first { $0.marker == 0xC0 }, "a baseline frame")
        return (0..<3).map { frame.payload[frame.payload.startIndex + 7 + $0 * 3] }
    }

    private func tables(_ url: URL) throws -> [Data] { try segments(url).filter { $0.marker == 0xDB }.map(\.payload) }

    private func pixels(_ url: URL, _ size: Int = 512) throws -> RenderedImage {
        try XCTUnwrap(CLIRenderEngine.rgba(url, width: size, height: size, requestID: 0), "\(url.lastPathComponent) decodes")
    }

    private func inode(_ url: URL) throws -> UInt64 {
        try XCTUnwrap((try fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    private func size(_ url: URL) throws -> (Int, Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int), try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int))
    }

    private func bytes(_ url: URL) -> Int { (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }

    private func visible(_ folder: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: folder.path).sorted() }

    // MARK: Export to Finals: the export sheet's encoder

    func testExportToFinalsMakesTheExportSheetsJPEGWithItsMetadata() async throws {
        for sample in [try Self.cr2(), try Self.raf()] {
            let kind = sample.pathExtension
            let engine = try engine("config-\(kind)")
            let raw = try copy(sample, into: "photos-\(kind)")
            let (finals, sheet) = (try folder("Finals-\(kind)"), try folder("sheet-\(kind)"))
            let export = FinalsExport()
            await export.run([raw], finals: finals, settings: LightCraftSettings(), runner: { _, _ in XCTFail("no CLI"); return .init(status: 1, stdout: "") },
                             exists: { _ in false }, maker: .engine(EmbeddedFinalExporter.forFinals(engine: engine, protectedFolders: [raw.deletingLastPathComponent()])))
            XCTAssertEqual(export.summary, "Exported 1", "\(kind): \(export.failures) \(export.notes)")
            let final = finals.appending(path: "IMG.jpg")
            XCTAssertEqual(try visible(finals), ["IMG.jpg"], "\(kind): no temp is left")

            // The export sheet's own JPEG of the same photo, at its defaults.
            let sheetExporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(), protectedFolders: [])
            let made = await sheetExporter.export(raw, to: sheet.appending(path: "IMG.jpg"), expecting: nil, metadata: .none)
            XCTAssertEqual(made, .done)
            let sheetFile = sheet.appending(path: "IMG.jpg")

            let (w, h) = try size(final)
            XCTAssertEqual(try size(sheetFile).0, w)
            XCTAssertNil(FinalCheck.problem(final, width: w, height: h), "\(kind): a whole JPEG with ICC, EXIF and XMP")
            let markers = try segments(final)
            XCTAssertTrue(markers.contains { $0.marker == 0xE2 && $0.starts("ICC_PROFILE\0") }, "ICC")
            XCTAssertTrue(markers.contains { $0.marker == 0xE1 && $0.starts("Exif\0\0") }, "EXIF")
            XCTAssertTrue(markers.contains { $0.marker == 0xE1 && $0.starts("http://ns.adobe.com/xap/1.0/\0") }, "XMP")
            XCTAssertEqual(try sampling(final), [0x11, 0x11, 0x11], "\(kind): 4:4:4")
            XCTAssertEqual(try tables(final), try tables(sheetFile), "\(kind): the export sheet's tables at 98")
            XCTAssertEqual(EditPresetAuditTests.diff(try pixels(final), try pixels(sheetFile)).max, 0, "\(kind): the export sheet's pixels")
            XCTAssertEqual(ExportSettings.defaultQuality, 98)

            // Before FIN1: lightcraft-cli at 100 (only measured, for the record).
            if let cli = try? RealSample.cli() {
                let before = try folder("cli-\(kind)")
                let old = await CLIFinalExporter(cli: cli, runner: LightCraft.runner).export(raw, to: before.appending(path: "IMG.jpg"), expecting: nil)
                XCTAssertEqual(old, .done)
                print("FIN1 size \(kind) \(w)x\(h): CLI q100 \(bytes(before.appending(path: "IMG.jpg"))) bytes, FIN1 q98 \(bytes(final)) bytes")
            }
        }
    }

    // MARK: Update finals: check, .bak, one swap

    private final class Renames: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [UInt32] = []
        var fail: Int32? = nil
        func add(_ flags: UInt32) { lock.withLock { list.append(flags) } }
        var all: [UInt32] { lock.withLock { list } }
    }

    private func finalsExporter(_ engine: EmbeddedRenderEngine, _ raw: URL, renames: Renames? = nil) -> EmbeddedFinalExporter {
        var exporter = EmbeddedFinalExporter.forFinals(engine: engine, protectedFolders: [raw.deletingLastPathComponent()])
        if let renames {
            exporter.rename = { from, to, flags in
                renames.add(flags)
                if flags == UInt32(RENAME_SWAP), let fail = renames.fail { errno = fail; return -1 }
                return renamex_np(from, to, flags)
            }
        }
        return exporter
    }

    private func expected(_ url: URL) throws -> ExpectedFinal {
        let stamp = try XCTUnwrap(FileStamp.of(url))
        return ExpectedFinal(size: stamp.size, modified: stamp.modified)
    }

    func testUpdateFinalsKeepsTheOldFinalAsBakAndSwapsInOneStep() async throws {
        let engine = try engine()
        let raw = try copy(try Self.cr2(), into: "photos")
        let finals = try folder("Finals")
        let target = finals.appending(path: "IMG.jpg")
        let renames = Renames()
        let exporter = finalsExporter(engine, raw, renames: renames)
        let first = await exporter.exportWritten(raw, to: target, expecting: nil, metadata: .none)
        XCTAssertEqual(first.result, .done)
        XCTAssertEqual(first.written, target)
        let (oldBytes, oldInode) = (try Data(contentsOf: target), try inode(target))

        let second = await exporter.exportWritten(raw, to: target, expecting: try expected(target), metadata: .none)
        XCTAssertEqual(second.result, .done)
        XCTAssertEqual(second.written, target)
        let bak = finals.appending(path: "IMG.jpg.bak")
        XCTAssertEqual(try visible(finals), ["IMG.jpg", "IMG.jpg.bak"], "the old final kept once, no hidden file left")
        XCTAssertEqual(try Data(contentsOf: bak), oldBytes)
        XCTAssertEqual(try inode(bak), oldInode, "the .bak is the old final itself, never a copy")
        XCTAssertNotEqual(try inode(target), oldInode, "the final is the new file")
        let (w, h) = try size(target)
        XCTAssertNil(FinalCheck.problem(target, width: w, height: h))
        XCTAssertEqual(try sampling(target), [0x11, 0x11, 0x11])
        XCTAssertEqual(renames.all.last, UInt32(RENAME_SWAP), "the new final and the old one change places in one step")

        // Through Update finals' own run: a recorded final, replaced, and finals.json says which engine made it.
        let place = FinalsExport.Place(shootFolder: try folder("shoot"), workingCopy: raw.deletingLastPathComponent(), photoshoot: "FIN1")
        let export = FinalsExport()
        await export.run([raw], finals: finals, settings: LightCraftSettings(), runner: { _, _ in .init(status: 1, stdout: "") }, exists: { _ in false },
                         record: place, expected: ["IMG.jpg": try XCTUnwrap(FileStamp.of(target))], replacing: true, maker: .engine(exporter))
        XCTAssertEqual(export.summary, "Exported 1", "\(export.failures)")
        XCTAssertEqual(try visible(finals), ["IMG.jpg", "IMG.jpg.bak", "IMG.jpg.bak2"])
        let record = try XCTUnwrap(FinalsRecord.read(in: place.shootFolder).records["IMG.jpg"])
        XCTAssertEqual(record.engine, EmbeddedFinalExporter.finalsEngine)
        XCTAssertTrue(record.finalStamp.same(FileStamp.of(target)))
    }

    func testAFailedCheckEncodeOrSwapLeavesTheOldFinalUntouched() async throws {
        let engine = try engine()
        let raw = try copy(try Self.cr2(), into: "photos")
        let finals = try folder("Finals")
        let target = finals.appending(path: "IMG.jpg")
        let made = await finalsExporter(engine, raw).export(raw, to: target, expecting: nil, metadata: .none)
        XCTAssertEqual(made, .done)
        let (oldBytes, oldInode) = (try Data(contentsOf: target), try inode(target))
        func untouched(_ why: String) throws {
            XCTAssertEqual(try visible(finals), ["IMG.jpg"], "\(why): no .bak, no hidden file")
            XCTAssertEqual(try Data(contentsOf: target), oldBytes, why)
            XCTAssertEqual(try inode(target), oldInode, why)
        }

        // The check says no.
        var refused = finalsExporter(engine, raw)
        refused.check = { _, _, _ in "a test says no" }
        let no = await refused.export(raw, to: target, expecting: try expected(target), metadata: .none)
        guard case let .failed(words) = no else { return XCTFail("\(no)") }
        XCTAssertTrue(words.contains("failed its check (a test says no)"), words)
        try untouched("refused by the check")

        // A truncated encode, found by the real check.
        var truncated = finalsExporter(engine, raw)
        truncated.check = { file, w, h in
            if let handle = try? FileHandle(forWritingTo: file) {
                try? handle.truncate(atOffset: 100_000)
                try? handle.close()
            }
            return FinalCheck.problem(file, width: w, height: h)
        }
        let cut = await truncated.export(raw, to: target, expecting: try expected(target), metadata: .none)
        guard case let .failed(cutWords) = cut else { return XCTFail("\(cut)") }
        XCTAssertTrue(cutWords.contains("it isn't a whole JPEG"), cutWords)
        try untouched("a truncated file")

        // The encode can't happen: the sidecar can't be read, so nothing is made without its edits.
        let sidecar = raw.deletingPathExtension().appendingPathExtension("xmp")
        try Data("not xmp <<<".utf8).write(to: sidecar)
        let unread = await finalsExporter(engine, raw).export(raw, to: target, expecting: try expected(target), metadata: .none)
        guard case let .failed(unreadWords) = unread else { return XCTFail("\(unread)") }
        XCTAssertTrue(unreadWords.contains("can't be read"), unreadWords)
        try untouched("an unreadable sidecar")
        try fm.trashItem(at: sidecar, resultingItemURL: nil)

        // The swap itself fails.
        let renames = Renames()
        renames.fail = EIO
        let swap = await finalsExporter(engine, raw, renames: renames).export(raw, to: target, expecting: try expected(target), metadata: .none)
        guard case let .failed(swapWords) = swap else { return XCTFail("\(swap)") }
        XCTAssertTrue(swapWords.contains("the old final is as it was"), swapWords)
        try untouched("a failed swap")

        // The final changed since it was recorded.
        let stale = ExpectedFinal(size: Int64(oldBytes.count) + 1, modified: 0)
        let left = await finalsExporter(engine, raw).export(raw, to: target, expecting: stale, metadata: .none)
        guard case .left = left else { return XCTFail("\(left)") }
        try untouched("a final that changed")
    }

    // MARK: Lightroom's crs: ignored on both paths, which agree

    func testLightroomSettingsAreIgnoredOnBothEnginePathsAndThePathsAgree() async throws {
        let cli = try RealSample.cli()
        // The CLI keeps its own config folder, which has none of LightTable's bundled camera profiles and lenses: without the
        // same ones the pictures differ by the camera's look (CR2 mean 9.0, RAF 15.4 even from the pinned engine's own CLI).
        let config = try folder("cli-config")
        BundledCameraProfiles.install(into: config)
        BundledLensDatabase.install(into: config)
        let runner: LightCraft.Runner = { cli, arguments in
            await LightCraft.runner("/usr/bin/env", ["LIGHTCRAFT_CONFIG_DIR=\(config.path)", cli] + arguments)
        }
        for sample in [try Self.cr2(), try Self.raf()] {
            let kind = sample.pathExtension
            let engine = try engine("config-\(kind)")
            let bare = try copy(sample, into: "bare-\(kind)")
            let lightroom = try copy(sample, into: "lightroom-\(kind)", sidecar: Self.lightroomSidecar)
            let sidecarBefore = try Data(contentsOf: lightroom.deletingPathExtension().appendingPathExtension("xmp"))

            // The linked-in engine: the same document as with no sidecar at all, which is HIST2's Original.
            let embeddedBare = try await engine.settings(of: bare, overrides: [:])
            let embeddedLightroom = try await engine.settings(of: lightroom, overrides: [:])
            XCTAssertEqual(embeddedLightroom, embeddedBare, "\(kind): crs: ignored by the linked-in engine")
            let original = try await engine.untouchedSettings(of: lightroom)
            XCTAssertEqual(original, embeddedLightroom, "\(kind): opened is the Original")
            let leaves = EditPresetAuditTests.leaves(embeddedLightroom)
            XCTAssertEqual(leaves["light.exposure"].flatMap(Double.init), 0, kind)
            XCTAssertEqual(leaves["profile.id"], #""\#(EmbeddedRenderEngine.startingProfile)""#, kind)

            // The CLI: its own reading ignores crs: too, and with LightTable's start it is the linked-in engine's.
            let own = EditCLIBridge(cli: cli, runner: runner)
            let ownBare = try await own.document(of: bare)
            let ownLightroom = try await own.document(of: lightroom)
            XCTAssertEqual(ownLightroom, ownBare, "\(kind): crs: ignored by the CLI")
            let started = EditCLIBridge(cli: cli, runner: runner) { original in try? await engine.untouchedSettings(of: original) }
            let cliLightroom = try await started.document(of: lightroom)
            // `profile.standard_base` is LightTable's fork's own key (BASE1), on for a new raw since UP23: a lightcraft-cli of
            // upstream's drops it, asked for or not. That one key is left out for such a CLI only; one built from the pinned
            // fork (LT_CLI) must agree on every key.
            let asked = try await own.settings(of: bare, overrides: [:], document: #"{"profile":{"standard_base":true}}"#, catalogue: try await engine.catalogue())
            let knowsBase = EditPresetAuditTests.leaves(asked)["profile.standard_base"] == "true"
            XCTAssertEqual(leaves["profile.standard_base"], "true", "\(kind): LightTable's start is on the Adobe-like base")
            XCTAssertEqual(EditPresetAuditTests.changedKeys(embeddedLightroom, cliLightroom).sorted(), knowsBase ? [] : ["profile.standard_base"],
                           "\(kind): the two paths open the photo alike")
            print("FIN1 \(kind): the CLI's own start differs from LightTable's in \(EditPresetAuditTests.changedKeys(embeddedLightroom, ownBare).sorted())")

            // Pictures: crs: changes nothing on either path, and the two paths agree.
            let out = try folder("pictures-\(kind)")
            func embedded(_ original: URL, _ name: String) async throws -> RenderedImage {
                try await engine.develop(original, to: out.appending(path: name), maxPixelSize: 512)
                return try pixels(out.appending(path: name))
            }
            let renderer = CLIRenderEngine(cli: cli, runner: runner, temporary: try folder("cli-temp-\(kind)")) { original in
                try? await engine.untouchedSettings(of: original)
            }
            func viaCLI(_ original: URL, _ name: String) async throws -> RenderedImage {
                try await renderer.develop(original, to: out.appending(path: name), maxPixelSize: 512)
                return try pixels(out.appending(path: name))
            }
            let (eBare, eLightroom) = (try await embedded(bare, "e-bare.jpg"), try await embedded(lightroom, "e-lr.jpg"))
            let (cBare, cLightroom) = (try await viaCLI(bare, "c-bare.jpg"), try await viaCLI(lightroom, "c-lr.jpg"))
            XCTAssertEqual(EditPresetAuditTests.diff(eBare, eLightroom).max, 0, "\(kind): the linked-in engine's picture")
            XCTAssertEqual(EditPresetAuditTests.diff(cBare, cLightroom).max, 0, "\(kind): the CLI's picture")
            XCTAssertEqual(eBare.width, cBare.width, "\(kind): the same frame (no Lightroom crop on either)")
            XCTAssertEqual(eBare.height, cBare.height, kind)
            // The engines are different builds (the CLI is lightcraft-cli, the linked-in one is pinned) and scale to 512 px
            // their own ways, so the pictures are close, not equal: LightTable's start brings the CLI's to the linked-in
            // engine's, where its own start (lens profile on) is further away.
            let ownRenderer = CLIRenderEngine(cli: cli, runner: runner, temporary: try folder("cli-own-\(kind)"))
            try await ownRenderer.develop(lightroom, to: out.appending(path: "c-own.jpg"), maxPixelSize: 512)
            // The linked-in engine draws the document the CLI opened, so both draw the same settings: without the base when the
            // CLI has none (a different look, not a different path), LightTable's whole start when it has.
            let shared = out.appending(path: "e-shared.jpg")
            try await engine.develop(lightroom, document: cliLightroom, to: shared, maxPixelSize: 512)
            let eShared = try pixels(shared)
            if knowsBase { XCTAssertEqual(EditPresetAuditTests.diff(eShared, eLightroom).max, 0, "\(kind): the document is the whole start") }
            let apart = EditPresetAuditTests.diff(eShared, cLightroom)
            let ownApart = EditPresetAuditTests.diff(eShared, try pixels(out.appending(path: "c-own.jpg")))
            print("FIN1 \(kind): embedded against CLI at 512 px, mean \(apart.mean), max \(apart.max); CLI's own start: mean \(ownApart.mean)")
            // Measured 2026-12-22: Homebrew 0.22.0 CR2 1.89, RAF 4.73; a CLI built from the pinned engine 1.54 and 1.57, which is
            // the two ways of scaling to 512 px. The CLI's own start now differs only in sharpening, luminance NR and
            // `process`, which at 512 px move the mean by under 0.005 either way: 0.01 is that noise, not a look.
            XCTAssertLessThan(apart.mean, kind.uppercased() == "CR2" ? 3 : 5, "\(kind): the two paths make the same picture, within the engines' own difference")
            XCTAssertLessThanOrEqual(apart.mean, ownApart.mean + 0.01, "\(kind): LightTable's start brings the CLI's picture no further away")

            XCTAssertEqual(try Data(contentsOf: lightroom.deletingPathExtension().appendingPathExtension("xmp")), sidecarBefore, "\(kind): never written")
        }
    }

    // MARK: crs: kept byte for byte by a save

    private static func crsText(_ xmp: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"crs:[A-Za-z0-9]+="[^"]*""#)
        return regex.matches(in: xmp, range: NSRange(xmp.startIndex..., in: xmp)).map { String(xmp[Range($0.range, in: xmp)!]) }
    }

    func testALightTableSaveKeepsEveryCrsKeyByteForByte() async throws {
        let cli = try RealSample.cli()
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner) { original in try? await engine.untouchedSettings(of: original) }
        for (name, environment) in [("embedded", EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))),
                                    ("cli", EditSession.Environment.cli(bridge, catalogue: catalogue, idle: .seconds(600)))] {
            let raw = try copy(try Self.cr2(), into: "save-\(name)", sidecar: Self.lightroomSidecar)
            let sidecar = raw.deletingPathExtension().appendingPathExtension("xmp")
            let before = Self.crsText(try String(contentsOf: sidecar, encoding: .utf8))
            XCTAssertEqual(before.count, 13)
            let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
            let session = try XCTUnwrap(opened)
            XCTAssertEqual(session.edits.value(exposure), 0, "\(name): opened untouched, not at Lightroom's +0.85")
            session.edit { $0.set(exposure, to: 0.4) }
            await session.save()
            XCTAssertEqual(session.saving, .saved, name)
            _ = await session.close()
            let after = try String(contentsOf: sidecar, encoding: .utf8)
            XCTAssertEqual(Self.crsText(after), before, "\(name): every crs: key byte for byte, in order")
            let saved = try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings, name)
            XCTAssertEqual(EditPresetAuditTests.leaves(saved)["light.exposure"].flatMap(Double.init) ?? .nan, 0.4, accuracy: 1e-6, name)
            XCTAssertEqual(EditPresetAuditTests.leaves(saved)["crop.geometry.rect.x0"].flatMap(Double.init), 0, "\(name): no Lightroom crop saved")
        }
    }

    // MARK: HIST2: the Original is the opened state

    func testACrsOnlyPhotoOpensAtItsOriginalWithNoBeforeHistoryRow() async throws {
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let raw = try copy(try Self.cr2(), into: "history", sidecar: Self.lightroomSidecar)
        let location = EditHistoryLocation.photoshoot("shoot-fin1", photo: LicencePhoto(hash: "f1f1", path: raw.path), root: try folder("History"))
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        environment.history = { _ in location }
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertEqual(session.historySteps.map(\.label), ["Original"], "nothing between the Original and the photo as opened")
        XCTAssertEqual(session.originalState?.document, session.history.current.document)
        _ = await session.close()
    }
}
