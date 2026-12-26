//
//  CLISaveRefusalTests.swift
//  LightTableTests
//
//  #2687 on the CLI path ("CLI narrow refusal"): a save is refused only for a straightened
//  Lightroom crop (non-zero CropAngle) with no `lc:settings`, by the same detector and gate as the crop commands, and it
//  lifts by itself once `lc:settings` is in the sidecar. Every file is in this run's own temporary folder; the CLI is a
//  fake that counts its saves; there is no document (the CLI path).
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

private final class CountingCLI: @unchecked Sendable {
    // @unchecked: the field is behind the lock.
    private let lock = NSLock()
    private var _saves = 0
    var saves: Int { lock.withLock { _saves } }

    var environment: EditSession.Environment {
        EditSession.Environment(settings: { [self] _, _ in
            lock.withLock { _saves += 1 }
            return #"{"light":{"exposure":1}}"#
        }, base: { _ in [:] }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600)).withLightroomCropGates()
    }
}

@MainActor
final class CLISaveRefusalTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableCLIRefusalTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var photo: URL { folder.appending(path: "IMG_0001.jpg") }
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private func names() throws -> [String] { try fm.contentsOfDirectory(atPath: folder.path).sorted() }

    private func lightroom(_ attributes: String) -> String {
        #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \#(attributes)/></rdf:RDF></x:xmpmeta>"#
    }

    /// A made-up 60 x 40 grey JPEG (upright: no EXIF orientation).
    private func writePhoto(xmp: String? = nil) throws {
        var pixels = [UInt8](repeating: 128, count: 60 * 40)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 60,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let made = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(made, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var bytes = made as Data
        if let xmp {
            let payload = Data("http://ns.adobe.com/xap/1.0/\u{0}".utf8) + Data(xmp.utf8)
            let length = payload.count + 2
            bytes.insert(contentsOf: Data([0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)]) + payload, at: 2)
        }
        try bytes.write(to: photo)
    }

    private func open(_ cli: CountingCLI, sidecarText: String?) async throws -> EditSession {
        try writePhoto()
        if let sidecarText { try Data(sidecarText.utf8).write(to: sidecar) }
        let opened = try await EditSession.open(photo, catalogue: catalogue, environment: cli.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func slide(_ session: EditSession) {
        session.edit { $0.set(catalogue["light.exposure"]!, to: 1) }
    }

    // MARK: Refused

    func testAStraightenedCrsOnlyCropIsNotSavedAndWritesNothing() async throws {
        let cli = CountingCLI()
        let text = lightroom(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="3""#)
        let session = try await open(cli, sidecarText: text)
        XCTAssertNil(session.document, "the CLI path")
        slide(session)
        await session.save()
        XCTAssertEqual(session.saving, .notSaved(.cropFromLightroom(EditWords.notSavedCropFromLightroom)))
        XCTAssertEqual(EditPanel.line(session.saving).text, EditWords.notSavedCropFromLightroom)
        XCTAssertEqual(cli.saves, 0, "the CLI never asked to write")
        XCTAssertEqual(try String(contentsOf: sidecar, encoding: .utf8), text, "the sidecar is as it was")
        XCTAssertEqual(try names(), ["IMG_0001.jpg", "IMG_0001.xmp"], "no .bak")
        XCTAssertTrue(session.hasUnsavedEdits, "the edit is kept in memory")
        XCTAssertTrue(session.undo(), "the slider's own step")
        XCTAssertFalse(session.canUndo, "the refused save added no step of its own")
    }

    func testAnUnreadableAngleIsRefusedToo() async throws {
        let cli = CountingCLI()
        let session = try await open(cli, sidecarText: lightroom(#"crs:HasCrop="True" crs:CropAngle="tilted""#))
        slide(session)
        await session.save()
        XCTAssertEqual(session.saving, .notSaved(.cropFromLightroom(EditWords.notSavedCropFromLightroom)))
        XCTAssertEqual(cli.saves, 0)
    }

    func testAStraightenedCropInTheFilesOwnXMPWithNoSidecarIsRefusedAndMakesNothing() async throws {
        let cli = CountingCLI()
        try writePhoto(xmp: lightroom(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="3""#))
        let before = try Data(contentsOf: photo)
        let opened = try await EditSession.open(photo, catalogue: catalogue, environment: cli.environment) { true }
        let session = try XCTUnwrap(opened)
        slide(session)
        await session.save()
        XCTAssertEqual(session.saving, .notSaved(.cropFromLightroom(EditWords.notSavedCropFromLightroom)))
        XCTAssertEqual(cli.saves, 0)
        XCTAssertEqual(try names(), ["IMG_0001.jpg"], "no sidecar made, no .bak")
        XCTAssertEqual(try Data(contentsOf: photo), before, "the file is as it was")
    }

    func testARefusedEditStaysCountedAsUnsavedAndAnEngineSwitchIsHeldUntilItIsUndone() async throws {
        let cli = CountingCLI()
        try writePhoto()
        try Data(lightroom(#"crs:HasCrop="True" crs:CropAngle="3""#).utf8).write(to: sidecar)
        let sessions = EditSessions()
        let opened = try await sessions.open(photo, catalogue: catalogue, environment: cli.environment, engine: "cli") { true }
        let session = try XCTUnwrap(opened)
        slide(session)
        await sessions.flushAll()
        XCTAssertEqual(sessions.unsaved, 1, "still held after the refused save")
        await sessions.flushAll()
        XCTAssertEqual(sessions.unsaved, 1, "and after another try")
        do {
            _ = try await sessions.open(photo, catalogue: catalogue, environment: cli.environment, engine: "embedded") { true }
            XCTFail("the other engine is held off while edits are in memory")
        } catch {}
        XCTAssertEqual(sessions.unsaved, 1)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(sessions.unsaved, 0, "undone to what is on disk: nothing left to save")
        XCTAssertEqual(cli.saves, 0)
    }

    func testKeepMineOnAStillCrsOnlySidecarIsRefusedAgainWithNoWrite() async throws {
        let cli = CountingCLI()
        let session = try await open(cli, sidecarText: nil)
        slide(session)
        let theirs = lightroom(#"crs:HasCrop="True" crs:CropAngle="3""#)
        try Data(theirs.utf8).write(to: sidecar)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("a sidecar that appeared since opening: \(session.saving)") }
        await session.keepMine()
        XCTAssertEqual(session.saving, .notSaved(.cropFromLightroom(EditWords.notSavedCropFromLightroom)))
        XCTAssertEqual(cli.saves, 0)
        XCTAssertEqual(try String(contentsOf: sidecar, encoding: .utf8), theirs)
        XCTAssertEqual(try names(), ["IMG_0001.jpg", "IMG_0001.xmp"], "no .bak")
    }

    // MARK: Not refused

    private func assertSaves(_ sidecarText: String?, _ why: String) async throws {
        folder = folder.deletingLastPathComponent().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let cli = CountingCLI()
        let session = try await open(cli, sidecarText: sidecarText)
        slide(session)
        await session.save()
        XCTAssertEqual(session.saving, .saved, why)
        XCTAssertEqual(cli.saves, 1, why)
        XCTAssertNotNil(SidecarReader.read(sidecar)?.lcSettings, why)
    }

    func testEveryOtherCaseStillSavesOnTheCLIPath() async throws {
        try await assertSaves(lightroom(#"crs:HasCrop="True" crs:CropTop="0.1" crs:CropAngle="0""#), "a crop at angle 0")
        try await assertSaves(lightroom(#"crs:HasCrop="True" crs:CropTop="0.1""#), "a crop with no angle")
        try await assertSaves(lightroom(#"crs:Exposure2012="+0.25""#), "no HasCrop and no angle")
        try await assertSaves(lightroom(#"crs:HasCrop="False" crs:CropAngle="0""#), "HasCrop false, angle 0")
        try await assertSaves(lightroom(#"crs:HasCrop="True" crs:CropAngle="3" lc:settings="{}" xmlns:lc="http://ns.lightcraft.app/lc/1.0/""#), "lc:settings present")
        try await assertSaves(LightCraftSidecarFixture.edited, "a LightCraft sidecar")
        try await assertSaves(nil, "no sidecar")
    }

    // MARK: Lifts

    func testTheRefusalLiftsOnceLcSettingsIsInTheSidecar() async throws {
        let cli = CountingCLI()
        let session = try await open(cli, sidecarText: lightroom(#"crs:HasCrop="True" crs:CropAngle="3""#))
        slide(session)
        await session.save()
        XCTAssertEqual(session.saving, .notSaved(.cropFromLightroom(EditWords.notSavedCropFromLightroom)))
        // Another route (the embedded engine, LightCraft) saves the photo: `lc:settings` is in the sidecar now.
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
        await session.save()
        guard case .conflict = session.saving else { return XCTFail("the sidecar changed elsewhere is the conflict now, not the refusal: \(session.saving)") }
        XCTAssertEqual(cli.saves, 1, "asked this time (the writer's stamp check is what refused)")
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(cli.saves, 2)
        XCTAssertNotNil(SidecarReader.read(sidecar)?.lcSettings)
    }

    func testASidecarLightroomChangedAgainStaysRefusedUntilItHoldsLcSettings() async throws {
        let cli = CountingCLI()
        let session = try await open(cli, sidecarText: lightroom(#"crs:HasCrop="True" crs:CropAngle="3""#))
        slide(session)
        try Data(lightroom(#"crs:HasCrop="True" crs:CropAngle="4""#).utf8).write(to: sidecar)
        await session.save()
        XCTAssertEqual(session.saving, .notSaved(.cropFromLightroom(EditWords.notSavedCropFromLightroom)), "the gate comes before the stamp check")
        XCTAssertEqual(cli.saves, 0)
    }

    func testAnEmbeddedStyleSessionWithADocumentIsNotGatedHere() async throws {
        let cli = CountingCLI()
        var environment = cli.environment
        environment.document = { _ in #"{"crop":{"angle":0}}"# }
        try writePhoto()
        try Data(lightroom(#"crs:HasCrop="True" crs:CropAngle="3""#).utf8).write(to: sidecar)
        let opened = try await EditSession.open(photo, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        slide(session)
        await session.save()
        XCTAssertEqual(session.saving, .saved, "a session with a document is the embedded path, unchanged")
    }

    // MARK: The detector on its own

    func testTheNarrowRuleIsTheCropGateRestrictedToANonZeroAngle() throws {
        func reader(_ attributes: String) throws -> SidecarReader {
            try XCTUnwrap(SidecarReader.read(Data(lightroom(attributes).utf8)))
        }
        let upright = LightroomCropReading.Photo(aspect: 1.5, upright: true)
        XCTAssertEqual(EditSession.cliSaveRefusal(try reader(#"crs:HasCrop="True" crs:CropAngle="3""#), photo: upright), EditWords.notSavedCropFromLightroom)
        XCTAssertEqual(EditSession.cliSaveRefusal(try reader(#"crs:HasCrop="True" crs:CropAngle="3""#), photo: nil), EditWords.notSavedCropFromLightroom)
        XCTAssertNil(EditSession.cliSaveRefusal(try reader(#"crs:HasCrop="True" crs:CropAngle="0""#), photo: nil), "angle 0, even with no photo to read")
        XCTAssertNil(EditSession.cliSaveRefusal(nil, photo: upright), "no XMP")
    }

    // MARK: The readout zero guard

    func testTheReadoutNeverDividesByZero() {
        XCTAssertEqual(CropShape.readout(for: nil), EditWords.cropShapeFree)
        XCTAssertEqual(CropShape.readout(for: (0, 0)), EditWords.cropShapeFree)
        XCTAssertEqual(CropShape.readout(for: (0, 5)), EditWords.cropShapeFree)
        XCTAssertEqual(CropShape.readout(for: (5, 0)), EditWords.cropShapeFree)
        XCTAssertEqual(CropShape.readout(for: (-4, 5)), EditWords.cropShapeFree)
        XCTAssertEqual(CropShape.readout(for: (400, 500)), "4:5")
    }
}
