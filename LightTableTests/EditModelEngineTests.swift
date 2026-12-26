//
//  EditModelEngineTests.swift
//  LightTableTests
//
//  E0 on the linked-in engine, with the real-format fixture sidecar beside a copy of the
//  approved raw sample (as EmbeddedRenderEngineTests: skipped where the sample is missing, the sample only read, every
//  file in this run's own temporary folder, nothing deleted). An existing sidecar opens and saves with nothing changed
//  but the edit, a crop held in the document is one undo step and goes through SidecarWriter, and renders follow it.
//  `develop.merge` stands in for the crop commands, which the wrapper does not allow yet.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class EditModelEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableE0Engine/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
    }

    private var raw: URL { folder.appending(path: "IMG.CR2") }
    private var sidecar: URL { folder.appending(path: "IMG.xmp") }

    private func object(_ text: String?) throws -> NSMutableDictionary {
        let text = try XCTUnwrap(text)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8), options: .mutableContainers) as? NSMutableDictionary)
    }

    private func written() throws -> NSMutableDictionary { try object(SidecarReader.read(sidecar)?.lcSettings) }

    private func session(_ original: URL? = nil) async throws -> (EditSession, EmbeddedRenderEngine) {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original ?? raw, catalogue: catalogue, environment: environment) { true }
        return (try XCTUnwrap(opened), engine)
    }

    private static let crop = #"{"settings":{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0.2,"x1":0.8,"y1":0.9},"angle":2.5}}}}"#

    func testAnExistingSidecarOpensUnchangedAndSavesNothingButTheEdit() async throws {
        let (session, _) = try await session()
        let opened = try object(session.document)
        let fixture = try object(SidecarReader.read(Data(LightCraftSidecarFixture.edited.utf8))?.lcSettings)
        XCTAssertEqual(opened.value(forKeyPath: "light.contrast") as? Double, 22, "the sidecar's own settings")
        XCTAssertEqual(opened.value(forKeyPath: "wb.temp") as? Double, 5200)
        XCTAssertEqual(opened.value(forKeyPath: "mixer.blue.sat") as? Double, 25)
        XCTAssertEqual(session.renderArguments, [], "unedited: the arguments are what they were")
        XCTAssertFalse(session.hasUnsavedEdits)

        let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 0.4) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let saved = try written()
        XCTAssertEqual(saved.value(forKeyPath: "light.exposure") as? Double, 0.4)
        saved.setValue(-0.3, forKeyPath: "light.exposure")
        XCTAssertEqual(saved, opened, "every other key and value is the sidecar's own")
        // The engine's reading keeps every key the fixture has, with the same values.
        for key in fixture.allKeys as! [String] {
            XCTAssertEqual(opened[key] as? NSObject, fixture[key] as? NSObject, key)
        }
        XCTAssertEqual(try Data(contentsOf: SidecarWriter.backupURL(sidecar)), Data(LightCraftSidecarFixture.edited.utf8), ".bak is the sidecar as found")
        XCTAssertEqual(SidecarReader.read(sidecar)?.lt["editor"], EditApp.lightCraft.rawValue)
    }

    func testACropInTheDocumentIsOneUndoStepAndIsSavedThroughTheWriter() async throws {
        let (session, engine) = try await session()
        let opened = try XCTUnwrap(session.document)
        let changed = try await session.perform("develop.merge", params: Self.crop)
        XCTAssertTrue(changed)
        let geometry = try XCTUnwrap(EditGeometry(settings: try XCTUnwrap(session.document), source: CGSize(width: 5760, height: 3840)))
        XCTAssertEqual(geometry.angle, 2.5)
        XCTAssertEqual(geometry.crop.minX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(geometry.crop.maxY, 0.9, accuracy: 1e-9)
        XCTAssertEqual(session.edits.value(try XCTUnwrap(session.catalogue["crop.angle"])), 2.5, "the Angle control is the engine's after it")

        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.angle") as? Double, 2.5)
        XCTAssertEqual(try written().value(forKeyPath: "light.contrast") as? Double, 22, "the rest is the sidecar's")

        // A render made from the session's arguments has the crop; so does the engine's own copy of the settings.
        let photo = try await engine.open(raw)
        try await engine.setEdits(session.renderArguments, of: photo)
        let rendered = try await engine.settings(of: photo)
        XCTAssertEqual(try object(rendered).value(forKeyPath: "crop.geometry.angle") as? Double, 2.5)

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        try await engine.setEdits(session.renderArguments, of: photo)
        let undone = try await engine.settings(of: photo)
        XCTAssertEqual(try object(undone).value(forKeyPath: "crop.geometry.angle") as? Double, 0,
                       "the disk holds the crop, the picture does not")
        await engine.closePhoto(photo)
        await session.save()
        XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.angle") as? Double, 0, "the undo is written")
        XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.rect.x0") as? Double, 0)
        XCTAssertEqual(session.renderArguments, [])
    }

    /// FB3: Basic tone copied from the edited photo onto a copy with no sidecar, on the linked-in engine: only that group
    /// arrives, as one undo step, and the save writes it through SidecarWriter.
    func testPastingBasicToneCarriesOnlyThatGroupAndIsSaved() async throws {
        let (source, _) = try await session()
        let exposure = try XCTUnwrap(source.catalogue["light.exposure"])
        source.edit { $0.set(exposure, to: 0.4) }
        _ = try await source.perform("develop.merge", params: Self.crop)
        var clip = try await source.copySnapshot()
        clip.groups = ["light"]

        let other = folder.appending(path: "OTHER.CR2")
        try fm.copyItem(at: raw, to: other)
        let (target, _) = try await session(other)
        let before = target.history.current
        let pasted = try await target.paste(clip)
        XCTAssertTrue(pasted)
        let document = try object(target.document)
        XCTAssertEqual(document.value(forKeyPath: "light.exposure") as? Double, 0.4)
        XCTAssertEqual(document.value(forKeyPath: "light.contrast") as? Double, 22)
        XCTAssertNotEqual(document.value(forKeyPath: "mixer.blue.sat") as? Double, 25, "the mixer was not ticked")
        XCTAssertEqual(document.value(forKeyPath: "crop.geometry.angle") as? Double ?? 0, 0, "nor the crop")
        await target.save()
        XCTAssertEqual(target.saving, .saved)
        let written = try object(SidecarReader.read(other.deletingPathExtension().appendingPathExtension("xmp"))?.lcSettings)
        XCTAssertEqual(written.value(forKeyPath: "light.contrast") as? Double, 22)
        XCTAssertTrue(target.undo())
        XCTAssertEqual(target.history.current, before)
    }

    /// The fixture with Remove Hot Pixels on (`detail.nr_outliers`, which the engine leaves out while it is off).
    private static func withHotPixels(_ text: String) -> String {
        text.replacingOccurrences(of: #""nr_color_smoothness":50.0}"#, with: #""nr_color_smoothness":50.0,"nr_outliers":true}"#)
    }

    func testKeepMineTurnsOffASwitchTheEngineLeavesOutWhenOff() async throws {
        // E0b: opened with the switch on, turned off by a command (so left out of my document), while another app
        // changed the contrast. Keep mine writes the switch off and their contrast.
        try Data(Self.withHotPixels(LightCraftSidecarFixture.edited).utf8).write(to: sidecar)
        let (session, _) = try await session()
        XCTAssertEqual(try object(session.document).value(forKeyPath: "detail.nr_outliers") as? Bool, true)
        let changed = try await session.perform("develop.merge", params: #"{"settings":{"detail":{"nr_outliers":false}}}"#)
        XCTAssertTrue(changed)
        XCTAssertNil(try object(session.document).value(forKeyPath: "detail.nr_outliers"), "off is left out")

        let theirs = Self.withHotPixels(LightCraftSidecarFixture.edited)
            .replacingOccurrences(of: #""contrast":22.0"#, with: #""contrast":40.0"#)
            .replacingOccurrences(of: "<lc:flag>none</lc:flag>", with: "<lc:flag>none</lc:flag>\n   <xmp:Label>Red</xmp:Label>")
        try Data(theirs.utf8).write(to: sidecar)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        let saved = try written()
        XCTAssertNotEqual(saved.value(forKeyPath: "detail.nr_outliers") as? Bool, true, "mine: off")
        XCTAssertEqual(saved.value(forKeyPath: "light.contrast") as? Double, 40, "theirs")
        XCTAssertEqual(saved.value(forKeyPath: "wb.temp") as? Double, 5200, "the rest as it was")
        XCTAssertEqual(SidecarReader.read(sidecar)?.lt["editor"], EditApp.lightCraft.rawValue)
    }

    /// Masks step 1: each side added a mask, so both have an id 1. Both survive the save and a reopen, and Lens Blur
    /// still focuses on the one I chose.
    func testKeepMineWithAMaskAddedOnEachSideKeepsBothThroughAReopen() async throws {
        func mask(_ name: String, x: Double) -> String {
            #"{"id":1,"name":"\#(name)","visible":true,"on_photo":true,"adjust":{"exposure":1},"components":[{"shape":{"kind":"radial","center":{"x":\#(x),"y":0.5},"rx":0.1,"ry":0.1,"angle":0,"feather":50,"invert":false}}]}"#
        }
        let original = LightCraftSidecarFixture.edited
        XCTAssertTrue(original.contains(#""masks":[]"#))
        let (session, _) = try await session()
        let added = try await session.perform("develop.merge",
                                              params: #"{"settings":{"masks":[\#(mask("Mine", x: 0.2))],"lens_blur":{"focus_mask":1}}}"#)
        XCTAssertTrue(added)
        let theirs = original.replacingOccurrences(of: #""masks":[]"#, with: #""masks":[\#(mask("Theirs", x: 0.8))]"#)
            .replacingOccurrences(of: "<lc:flag>none</lc:flag>", with: "<lc:flag>none</lc:flag>\n   <xmp:Label>Red</xmp:Label>")
        try Data(theirs.utf8).write(to: sidecar)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)

        let (reopened, _) = try await self.session()
        for document in [try written(), try object(reopened.document)] {
            let masks = try XCTUnwrap(document["masks"] as? [NSDictionary])
            XCTAssertEqual(masks.map { $0["name"] as? String }, ["Theirs", "Mine"])
            XCTAssertEqual(masks.map { $0["id"] as? Int }, [1, 2])
            XCTAssertEqual(masks.map { (($0["components"] as? [NSDictionary])?.first?.value(forKeyPath: "shape.center.x") as? Double) }, [0.8, 0.2])
            XCTAssertEqual(document.value(forKeyPath: "lens_blur.focus_mask") as? Int, 2, "mine, under its new id")
        }
    }

    /// SM1: Remove Hot Pixels is the engine's on/off `detail.nr_outliers`, set through `develop.merge`, one undo step each.
    func testRemoveHotPixelsTurnsOnAndOffAsOneUndoStep() async throws {
        let (session, _) = try await session()
        XCTAssertEqual(session.removesHotPixels, false, "the fixture leaves it out: off")
        let on = try await session.setRemovesHotPixels(true)
        XCTAssertTrue(on)
        XCTAssertEqual(session.removesHotPixels, true)
        XCTAssertEqual(try object(session.document).value(forKeyPath: "detail.nr_outliers") as? Bool, true)
        XCTAssertEqual(try object(session.document).value(forKeyPath: "light.contrast") as? Double, 22, "nothing else changes")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.removesHotPixels, false)
        XCTAssertTrue(session.redo())
        let off = try await session.setRemovesHotPixels(false)
        XCTAssertTrue(off)
        XCTAssertNil(try object(session.document).value(forKeyPath: "detail.nr_outliers"), "off is left out")
    }

    /// SM1: Auto straighten changes only the angle (or nothing, when the engine finds no lines), as one undo step.
    func testAutoStraightenChangesOnlyTheAngleAsOneUndoStep() async throws {
        let (session, _) = try await session()
        _ = await session.settledCropRefusal()
        let before = session.document
        let changed = try await session.autoStraighten()
        if changed {
            let (was, now) = (try object(before), try object(session.document))
            XCTAssertNotEqual(now.value(forKeyPath: "crop.geometry.angle") as? Double, was.value(forKeyPath: "crop.geometry.angle") as? Double)
            XCTAssertEqual(now.value(forKeyPath: "light.contrast") as? Double, 22)
            XCTAssertTrue(session.undo())
        }
        XCTAssertEqual(session.document, before)
    }

    /// The fixture with HDR on (`hdr`, which the engine leaves out whole while it is the default).
    private static func withHDR(_ text: String, sdrContrast: Double = 0) -> String {
        text.replacingOccurrences(of: #","curve":{"#, with: #","hdr":{"enabled":true,"sdr_contrast":\#(sdrContrast)},"curve":{"#)
    }

    func testKeepMineAfterAnHDRResetTurnsItOffAndKeepsTheirOtherChanges() async throws {
        // S-A (the HDR gate): reset HDR whole (left out of my document) while another app changed the contrast and an
        // HDR value. The engine reads theirs with every HDR key, all of which I opened with, so HDR comes off; the
        // keep-their-added-keys rule itself is pinned in EditStateTests (an engine reading never has extra keys).
        try Data(Self.withHDR(LightCraftSidecarFixture.edited).utf8).write(to: sidecar)
        let (session, _) = try await session()
        XCTAssertEqual(try object(session.document).value(forKeyPath: "hdr.enabled") as? Bool, true)
        let reset = try await session.perform("develop.merge", params: #"{"settings":{"hdr":{"enabled":false}}}"#)
        XCTAssertTrue(reset)
        XCTAssertNil(try object(session.document)["hdr"], "the default is left out whole")

        let theirs = Self.withHDR(LightCraftSidecarFixture.edited, sdrContrast: 20)
            .replacingOccurrences(of: #""contrast":22.0"#, with: #""contrast":40.0"#)
            .replacingOccurrences(of: "<lc:flag>none</lc:flag>", with: "<lc:flag>none</lc:flag>\n   <xmp:Label>Red</xmp:Label>")
        try Data(theirs.utf8).write(to: sidecar)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("refused: \(session.saving)") }

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        let saved = try written()
        XCTAssertNotEqual(saved.value(forKeyPath: "hdr.enabled") as? Bool, true, "mine: HDR off")
        XCTAssertEqual(saved.value(forKeyPath: "light.contrast") as? Double, 40, "theirs")
        XCTAssertEqual(saved.value(forKeyPath: "wb.temp") as? Double, 5200, "the rest as it was")
    }

    func testTheEnginesOwnUndoIsRefusedBeforeItReachesTheEngine() async throws {
        let (session, _) = try await session()
        _ = try await session.perform("develop.merge", params: Self.crop)
        do {
            _ = try await session.perform("edit.undo")
            XCTFail("refused")
        } catch {}
        XCTAssertEqual(try object(session.document).value(forKeyPath: "crop.geometry.angle") as? Double, 2.5, "nothing changed")
    }

    // MARK: Crop slice (a) step 2a: #2687, crop commands refused on a straightened Lightroom crop

    /// A sidecar as Lightroom Classic writes it (crs: attributes, no `lc:settings`), made for this test.
    private static func lightroom(angle: String?) -> String {
        let crop = angle.map { #"crs:HasCrop="True" crs:CropTop="0.1" crs:CropLeft="0.2" crs:CropBottom="0.9" crs:CropRight="0.8" crs:CropAngle="\#($0)""# } ?? ""
        return #"""
        <?xpacket begin="\#u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            crs:Version="15.0" crs:ProcessVersion="11.0" crs:HasSettings="True"
            \#(crop) crs:CropConstrainToWarp="0" crs:Exposure2012="+0.25"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """#
    }

    private static let cropIDs = [
        ("crop.set", #"{"rect":[0.1,0.1,0.9,0.9]}"#), ("crop.drag", #"{"handle":"topLeft","from":[0,0],"to":[0.2,0.2]}"#),
        ("crop.straighten", #"{"angle":4}"#), ("crop.aspect", #"{"aspect":"1x1"}"#), ("crop.rotateAspect", "{}"),
        ("crop.autoStraighten", "{}"), ("crop.reset", "{}"),
    ]

    /// FIN1: Lightroom's crop is no longer read, so a straightened one refuses nothing: the photo opens uncropped and
    /// takes crop commands, and a save keeps every `crs:` value as Lightroom left it. (The old #2687 refusal is
    /// tested with its gate put back, `withLightroomCropGates`.)
    func testAStraightenedLightroomCropIsIgnoredAndRefusesNoCropCommand() async throws {
        try Data(Self.lightroom(angle: "tilted").utf8).write(to: sidecar)
        let before = try Data(contentsOf: sidecar)
        let (session, _) = try await session()
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        XCTAssertNil(session.cropRefusal)
        assertCrop(try object(session.document), .init(x0: 0, y0: 0, x1: 1, y1: 1, angle: 0), "opened uncropped")
        let changed = try await session.perform("crop.set", params: #"{"rect":[0.1,0.1,0.9,0.9]}"#)
        XCTAssertTrue(changed)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.rect.x0") as? Double ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try crs(SidecarReader.read(sidecar)), try crs(SidecarReader.read(before)), "every crs: value as Lightroom left it")
    }

    func testCropCommandsWorkWhenTheSidecarHasLCSettingsEvenWithALightroomCropAngle() async throws {
        let withAngle = LightCraftSidecarFixture.edited.replacingOccurrences(
            of: "<xmp:Rating>0</xmp:Rating>",
            with: #"<xmp:Rating>0</xmp:Rating>\#n   <crs:CropAngle xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">3</crs:CropAngle>"#)
        for text in [LightCraftSidecarFixture.edited, withAngle] {
            try Data(text.utf8).write(to: sidecar)
            let (session, _) = try await session()
            _ = await session.settledCropRefusal()
            XCTAssertTrue(session.cropEditsAllowed)
            _ = await session.settledCropRefusal()
            XCTAssertNil(session.cropRefusal)
            let changed = try await session.perform("crop.straighten", params: #"{"angle":4}"#)
            XCTAssertTrue(changed)
            await session.save()
            XCTAssertEqual(session.saving, .saved)
            XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.angle") as? Double, 4, "saved through the writer")
            XCTAssertEqual(try written().value(forKeyPath: "light.contrast") as? Double, 22, "the rest is the sidecar's")
        }
    }

    func testCropCommandsWorkOnALightroomSidecarWithNoStraightenedCrop() async throws {
        for angle in ["0", nil] {
            try Data(Self.lightroom(angle: angle).utf8).write(to: sidecar)
            let (session, _) = try await session()
            _ = await session.settledCropRefusal()
            XCTAssertTrue(session.cropEditsAllowed, "CropAngle \(angle ?? "absent")")
            let changed = try await session.perform("crop.set", params: #"{"rect":[0.1,0.1,0.9,0.9]}"#)
            XCTAssertTrue(changed)
            await session.save()
            XCTAssertEqual(session.saving, .saved)
            XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.rect.x0") as? Double ?? 0, 0.1, accuracy: 1e-9)
        }
    }

    func testCropCommandsWorkOnAPhotoWithNoSidecarAndMakeItsFirstOne() async throws {
        let bare = folder.appending(path: "BARE.CR2")
        try fm.copyItem(at: raw, to: bare)
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(bare, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        let changed = try await session.perform("crop.straighten", params: #"{"angle":-2}"#)
        XCTAssertTrue(changed)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let made = folder.appending(path: "BARE.xmp")
        XCTAssertEqual(try object(SidecarReader.read(made)?.lcSettings).value(forKeyPath: "crop.geometry.angle") as? Double, -2)
    }

    // MARK: Crop slice (a) step 2a-ii: #2687 corrected (LightroomCropReading)

    private func assertCrop(_ settings: NSDictionary, _ want: LightroomCrop.Geometry, _ label: String, line: UInt = #line) {
        for (key, value) in [("rect.x0", want.x0), ("rect.y0", want.y0), ("rect.x1", want.x1), ("rect.y1", want.y1), ("angle", want.angle)] {
            XCTAssertEqual(settings.value(forKeyPath: "crop.geometry.\(key)") as? Double ?? .nan, value, accuracy: 1e-9, "\(label): \(key)", line: line)
        }
    }

    /// The document's crop (`crop` as a whole: geometry, aspect lock, flips).
    private func crop(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try object(text)["crop"] as? NSDictionary)
    }

    /// Every `crs:` value and the crop's, as a reader sees them: what must be the same after a save.
    private func crs(_ reader: SidecarReader?) throws -> [String] {
        let reader = try XCTUnwrap(reader)
        return [reader.crsDigest] + reader.crsCrop.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    }

    func testAStraightenedLightroomCropOpensCorrectedAndASliderSaveWritesTheCorrectedCrop() async throws {
        for hasCrop in ["True", "1"] {
            let text = Self.lightroom(angle: "3").replacingOccurrences(of: #"crs:HasCrop="True""#, with: #"crs:HasCrop="\#(hasCrop)""#)
            try Data(text.utf8).write(to: sidecar)
            let before = try Data(contentsOf: sidecar)
            // FIN1: Lightroom's crop is not read; the engine's own reading (the #2687 canary) still takes it as stored.
            let want = LightroomCrop.Geometry(x0: 0, y0: 0, x1: 1, y1: 1, angle: 0)
            let (session, engine) = try await session()
            _ = await session.settledCropRefusal()
            XCTAssertTrue(session.cropEditsAllowed, "HasCrop \(hasCrop): no Lightroom crop, so crop commands are allowed")
            _ = await session.settledCropRefusal()
            XCTAssertNil(session.cropRefusal)
            assertCrop(try object(session.document), want, "the document as opened")
            assertCrop(try object(try await engine.engineLook(of: raw)), .init(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 3), "the engine's own reading is unchanged")
            let angle = try XCTUnwrap(session.catalogue["crop.angle"])
            XCTAssertEqual(session.edits.value(angle), 0, accuracy: 1e-9, "the Angle slider starts from the untouched photo")

            let photo = try await engine.open(raw)
            let picture = try await engine.render(RenderRequest(photo: photo, width: 1200, height: 1200, requestID: 1))
            XCTAssertEqual(Double(picture.width) / Double(picture.height),
                           (want.x1 - want.x0) * 5760 / ((want.y1 - want.y0) * 3840), accuracy: 0.01, "the render is the whole frame")
            await engine.closePhoto(photo)

            let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
            session.edit { $0.set(exposure, to: 0.4) }
            await session.save()
            XCTAssertEqual(session.saving, .saved)
            let saved = try written()
            assertCrop(saved, want, "lc:settings after a slider save")
            XCTAssertEqual(saved.value(forKeyPath: "light.exposure") as? Double, 0.4)
            XCTAssertEqual(try crs(SidecarReader.read(sidecar)), try crs(SidecarReader.read(before)), "every crs: value as Lightroom left it")
            XCTAssertEqual(try Data(contentsOf: SidecarWriter.backupURL(sidecar)), before, ".bak is the sidecar as found")
            _ = await session.close()
            try fm.moveItem(at: SidecarWriter.backupURL(sidecar), to: folder.appending(path: "IMG.\(hasCrop).bak-kept"))
        }
    }

    func testACorrectedLightroomCropTakesCropCommandsAndSavesThem() async throws {
        try Data(Self.lightroom(angle: "3").utf8).write(to: sidecar)
        let (session, _) = try await session()
        let changed = try await session.perform("crop.straighten", params: #"{"angle":-5}"#)
        XCTAssertTrue(changed)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(try written().value(forKeyPath: "crop.geometry.angle") as? Double ?? 0, -5, accuracy: 1e-9)
    }

    func testAnUnstraightenedLightroomCropIsReadAsTheEngineReadsIt() async throws {
        try Data(Self.lightroom(angle: "0").utf8).write(to: sidecar)
        let (session, engine) = try await session()
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        // FIN1: the engine's own reading takes Lightroom's crop as stored; the photo opens without it.
        assertCrop(try object(try await engine.engineLook(of: raw)), .init(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 0), "the engine's reading")
        assertCrop(try object(session.document), .init(x0: 0, y0: 0, x1: 1, y1: 1, angle: 0), "opened uncropped")
    }

    func testAPhotoWithNoSidecarAndNoXMPIsReadAsTheEngineReadsIt() async throws {
        let bare = folder.appending(path: "BARE2.CR2")
        try fm.copyItem(at: raw, to: bare)
        let (session, engine) = try await session(bare)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        let look = try await engine.engineLook(of: bare)
        XCTAssertEqual(try crop(session.document), try crop(look))
    }

    // The embedded-XMP path: a made-up JPEG with no sidecar, Lightroom's settings in its own XMP (as Lightroom writes
    // into a JPEG or DNG).

    /// A made-up 600 x 400 grey JPEG, with `xmp` as its APP1 XMP packet when given.
    private func jpeg(_ name: String, xmp: String?) throws -> URL {
        let (w, h) = (600, 400)
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { pixels[y * w + x] = UInt8(40 + 175 * x / (w - 1)) } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let made = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(made, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var bytes = made as Data
        if let xmp {
            let payload = Data("http://ns.adobe.com/xap/1.0/\u{0}".utf8) + Data(xmp.utf8)
            let length = payload.count + 2
            bytes.insert(contentsOf: Data([0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)]) + payload, at: 2)
        }
        let url = folder.appending(path: name)
        try bytes.write(to: url)
        return url
    }

    func testAStraightenedLightroomCropInAJPEGsOwnXMPIsCorrectedAndTheFirstSaveMakesASidecarWithIt() async throws {
        let photo = try jpeg("LR.jpg", xmp: Self.lightroom(angle: "3"))
        // FIN1: the JPEG's own crs: are not read either; the first save makes a sidecar without Lightroom's crop.
        let want = LightroomCrop.Geometry(x0: 0, y0: 0, x1: 1, y1: 1, angle: 0)
        let (session, engine) = try await session(photo)
        assertCrop(try object(try await engine.engineLook(of: photo)), .init(x0: 0.2, y0: 0.1, x1: 0.8, y1: 0.9, angle: 3), "the engine reads the JPEG's crs:")
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        assertCrop(try object(session.document), want, "the document as opened")
        let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 0.4) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let made = folder.appending(path: "LR.xmp")
        assertCrop(try object(SidecarReader.read(made)?.lcSettings), want, "the new sidecar's lc:settings")
        XCTAssertFalse(fm.fileExists(atPath: SidecarWriter.backupURL(made).path), "a new sidecar has no .bak")
    }

    func testAJPEGsOwnXMPWithLCSettingsIsNotTouched() async throws {
        let lc = #"{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0.1,"x1":0.9,"y1":0.9},"angle":3}}}"#
        let xmp = Self.lightroom(angle: "3").replacingOccurrences(
            of: #"xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/""#,
            with: #"xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:lc="http://ns.lightcraft.app/lc/1.0/" lc:settings="\#(lc.replacingOccurrences(of: "\"", with: "&quot;"))""#)
        let photo = try jpeg("LC.jpg", xmp: xmp)
        let (session, engine) = try await session(photo)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        let look = try await engine.engineLook(of: photo)
        XCTAssertEqual(try crop(session.document), try crop(look), "lc:settings is read as it is")
        assertCrop(try object(session.document), .init(x0: 0.1, y0: 0.1, x1: 0.9, y1: 0.9, angle: 3), "its own crop")
    }

    func testAJPEGWithNoXMPIsReadAsTheEngineReadsIt() async throws {
        let photo = try jpeg("PLAIN.jpg", xmp: nil)
        let (session, engine) = try await session(photo)
        _ = await session.settledCropRefusal()
        XCTAssertTrue(session.cropEditsAllowed)
        let look = try await engine.engineLook(of: photo)
        XCTAssertEqual(try crop(session.document), try crop(look))
    }

    // MARK: EYE1 section eyes

    /// The photo as the saved sidecar renders it (the path export, finals and grid previews take: the engine opens the file).
    private func renderFromDisk(_ engine: EmbeddedRenderEngine) async throws -> Data {
        let photo = try await engine.open(raw)
        defer { Task { await engine.closePhoto(photo) } }
        return try await engine.render(RenderRequest(photo: photo, width: 240, height: 240, requestID: 1)).rgba
    }

    /// Hiding Calibration keeps its values in the document and the sidecar, is one undo step, and the photo renders as if
    /// the section were at its defaults; showing it again brings the look back.
    func testHidingASectionKeepsItsValuesAndRendersWithout() async throws {
        let (session, engine) = try await session()
        let plain = try await renderFromDisk(engine)
        let blueSat = try XCTUnwrap(session.catalogue["calibration.blueSat"])
        session.edit { $0.set(blueSat, to: 100) }
        await session.save()
        let shown = try await renderFromDisk(engine)
        XCTAssertNotEqual(shown, plain, "the calibration shows")
        XCTAssertEqual(session.sectionOn("calibration"), true)

        let hid = try await session.setSection("calibration", on: false)
        XCTAssertTrue(hid)
        XCTAssertEqual(session.sectionOn("calibration"), false)
        XCTAssertEqual(session.edits.value(blueSat), 100, "the value is kept")
        await session.save()
        XCTAssertEqual(try written()["disabled_sections"] as? [String], ["calibration"])
        XCTAssertEqual(try written().value(forKeyPath: "calibration.blue_sat") as? Double, 100, "the sidecar keeps the value")
        let hidden = try await renderFromDisk(engine)
        XCTAssertEqual(hidden, plain, "hidden: rendered as without it")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.sectionOn("calibration"), true, "the switch is one undo step")
        XCTAssertEqual(session.edits.value(blueSat), 100)
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.sectionOn("calibration"), false)
        let shownAgain = try await session.setSection("calibration", on: true)
        XCTAssertTrue(shownAgain)
        await session.save()
        let back = try await renderFromDisk(engine)
        XCTAssertEqual(back, shown)
    }

    /// Setting a control in a hidden section shows the section again, as its own undo step after the edit.
    func testMovingAControlInAHiddenSectionShowsItAgain() async throws {
        let (session, _) = try await session()
        _ = try await session.setSection("geometry", on: false)
        let vertical = try XCTUnwrap(session.catalogue["geometry.vertical"])
        session.edit { $0.set(vertical, to: 20) }
        session.controlMovedInSection(vertical.id)
        for _ in 0..<200 where session.sectionOn("geometry") == false { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(session.sectionOn("geometry"), true)
        XCTAssertEqual(session.edits.value(vertical), 20, "the edit is kept")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.sectionOn("geometry"), false, "undo hides it again first")
        XCTAssertEqual(session.edits.value(vertical), 20)
    }
}
