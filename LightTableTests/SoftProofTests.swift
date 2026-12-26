//
//  SoftProofTests.swift
//  LightTableTests
//
//  SP1, from the caller: the proof against the generic printer profile flags colours the printer
//  cannot hold and leaves the ones it can; the warning paints only those; Simulate Paper & Ink shows the ink's black;
//  black point compensation is relative colorimetric only; a file that is not a profile is refused with a reason; the
//  settings are kept in preferences.json and the switch never is; and toggling the proof never touches the edit, its undo
//  stack or any file. Unique temporary folders only; nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class SoftProofTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    /// sRGB colours a generic CMYK press cannot print, and ones it can.
    private let outside: [SIMD3<Float>] = [[0, 0, 1], [0, 1, 0], [1, 0, 0]]
    private let inside: [SIMD3<Float>] = [[0.5, 0.5, 0.5], [0.8, 0.6, 0.5], [0.3, 0.4, 0.6], [0.2, 0.5, 0.3]]

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableSoftProof/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveNotice.shared.reset()
    }

    override func tearDown() { SaveNotice.shared.reset() }

    private func settings(_ intent: ProofIntent = .relative, bpc: Bool = true, paperInk: Bool = false, warning: Bool = false) -> SoftProofSettings {
        var made = SoftProofSettings()
        (made.intent, made.blackPointCompensation, made.simulatePaperInk, made.gamutWarning) = (intent, bpc, paperInk, warning)
        return made
    }

    /// One row of pixels, one per colour, 8-bit sRGB.
    private func strip(_ colours: [SIMD3<Float>]) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: colours.count, height: 1, bitsPerComponent: 8, bytesPerRow: colours.count * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for (i, colour) in colours.enumerated() {
            for k in 0..<3 { pixels[i * 4 + k] = UInt8((colour[k] * 255).rounded()) }
            pixels[i * 4 + 3] = 255
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func rgb(_ image: CGImage) throws -> [SIMD3<Int>] {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: 1, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: 1))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.width).map { SIMD3(Int(pixels[$0 * 4]), Int(pixels[$0 * 4 + 1]), Int(pixels[$0 * 4 + 2])) }
    }

    // MARK: The conversion

    func testTheGenericProfileIsThePrinterProfileMacOSShips() throws {
        XCTAssertTrue(fm.fileExists(atPath: SoftProofSettings.genericProfile.path))
        XCTAssertNil(SoftProofSettings().profilePath)
        XCTAssertEqual(SoftProofSettings().profile, SoftProofSettings.genericProfile)
        XCTAssertEqual(try SoftProofTransform(settings: SoftProofSettings()).profileName, "Generic CMYK Profile")
    }

    func testOutOfGamutColoursAreFlaggedAndInGamutOnesAreNotWithEitherIntent() throws {
        for intent in ProofIntent.allCases {
            let proof = try SoftProofTransform(settings: settings(intent))
            for colour in outside { XCTAssertFalse(proof.proof(colour).inGamut, "\(colour) is beyond the press (\(intent))") }
            for colour in inside { XCTAssertTrue(proof.proof(colour).inGamut, "\(colour) prints (\(intent))") }
        }
    }

    func testTheWarningPaintsOnlyTheOutOfGamutPixels() throws {
        let colours = outside + inside
        let warned = try rgb(try XCTUnwrap(try SoftProofTransform(settings: settings(warning: true)).apply(to: strip(colours))))
        let plain = try rgb(try XCTUnwrap(try SoftProofTransform(settings: settings()).apply(to: strip(colours))))
        for (i, colour) in colours.enumerated() {
            let original = SIMD3<Int>(Int((colour.x * 255).rounded()), Int((colour.y * 255).rounded()), Int((colour.z * 255).rounded()))
            if i < outside.count {
                XCTAssertEqual(warned[i], [255, 0, 0], "\(colour) is painted")
                XCTAssertNotEqual(plain[i], original, "without the warning \(colour) shows as the press would print it")
            } else {
                XCTAssertEqual(warned[i], plain[i], "\(colour) is never painted")
                let moved = warned[i] &- original
                XCTAssertLessThanOrEqual(max(abs(moved.x), abs(moved.y), abs(moved.z)), 12, "\(colour) prints close to itself: \(warned[i])")
            }
        }
    }

    func testSimulatePaperAndInkShowsTheInksBlackGreyerThanTheScreens() throws {
        let black = SIMD3<Float>.zero
        let screen = try SoftProofTransform(settings: settings()).proof(black).rgb
        let ink = try SoftProofTransform(settings: settings(paperInk: true)).proof(black).rgb
        // The generic profile's ink is very deep (L* about 3.5), so the two are close; sRGB's curve magnifies both near 0.
        XCTAssertLessThan(screen.max(), 0.05, "off: the ink's black is stretched to the screen's")
        XCTAssertGreaterThan(ink.min(), screen.max() + 0.01, "on: the print's black is lighter than the screen's: \(ink) against \(screen)")
    }

    /// SP4: Simulate Paper & Ink never shows the paper's colour; its white stays the screen's white.
    func testSimulatePaperAndInkKeepsThePaperWhiteNeutral() throws {
        for intent in [ProofIntent.relative, .perceptual] {
            for bpc in [true, false] {
                let white = try SoftProofTransform(settings: settings(intent, bpc: bpc, paperInk: true)).proof(SIMD3(repeating: 1)).rgb
                XCTAssertGreaterThan(white.min(), 0.99, "\(intent) bpc \(bpc): white stays white, not the paper's yellow: \(white)")
                XCTAssertLessThan(white.max() - white.min(), 0.005, "\(intent) bpc \(bpc): neutral: \(white)")
            }
        }
    }

    func testBlackPointCompensationOnlyChangesRelativeColorimetric() throws {
        XCTAssertEqual(try SoftProofTransform(settings: settings(.perceptual, bpc: true)).table,
                       try SoftProofTransform(settings: settings(.perceptual, bpc: false)).table)
        XCTAssertNotEqual(try SoftProofTransform(settings: settings(.relative, bpc: true)).table,
                          try SoftProofTransform(settings: settings(.relative, bpc: false)).table)
    }

    func testAFileThatIsNotAProfileIsRefusedWithAReason() throws {
        let file = folder.appending(path: "not a profile.icc")
        try Data("not a colour profile".utf8).write(to: file)
        var chosen = SoftProofSettings()
        chosen.profilePath = file.path
        XCTAssertThrowsError(try SoftProofTransform(settings: chosen)) { error in
            XCTAssertEqual(error as? SoftProofError, SoftProofError(message: SoftProofWords.unreadable("not a profile.icc")))
        }
        let model = SoftProofModel(ui: UISettings(store: PreferencesStore(folder: folder)))
        model.useProfile(at: file)
        XCTAssertNil(model.transform)
        XCTAssertEqual(model.problem, SoftProofWords.unreadable("not a profile.icc"))
        model.useGenericProfile()
        XCTAssertNotNil(model.transform)
        XCTAssertNil(model.problem)
        // A display profile is accepted (an RGB device can stand for a printer); a Lab one is not a device at all.
        chosen.profilePath = "/System/Library/ColorSync/Profiles/Generic Lab Profile.icc"
        XCTAssertThrowsError(try SoftProofTransform(settings: chosen))
    }

    // MARK: Kept and not kept

    func testTheSettingsAreKeptAndTheSwitchNeverIs() throws {
        let model = SoftProofModel(ui: UISettings(store: PreferencesStore(folder: folder)))
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(model.settings, SoftProofSettings(), "the defaults")
        XCTAssertEqual(model.settings.intent, .perceptual)
        model.toggle()
        model.settings = settings(.relative, bpc: false, paperInk: true, warning: true)
        model.useProfile(at: URL(fileURLWithPath: "/Library/ColorSync/Profiles/Mine.icc"))

        let again = SoftProofModel(ui: UISettings(store: PreferencesStore(folder: folder)))
        XCTAssertFalse(again.isOn, "the switch starts off at every launch")
        XCTAssertEqual(again.settings, model.settings)
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        let text = try XCTUnwrap((json["ui"] as? [String: Any])?[UISettings.softProofKey] as? String)
        XCTAssertEqual(text, #"{"blackPointCompensation":false,"gamutWarning":true,"intent":"relative","profilePath":"\/Library\/ColorSync\/Profiles\/Mine.icc","simulatePaperInk":true}"#)
        XCTAssertFalse(text.contains("isOn"))
        XCTAssertEqual(UISettings.kinds[UISettings.softProofKey].map { "\($0)" }, "text")
    }

    func testUnreadableSettingsReadAsTheDefaultsAndStayInTheFile() throws {
        let file = folder.appending(path: PreferencesStore.fileName)
        try Data(#"{"version":1,"ui":{"softProof":"not json","tileSize":260}}"#.utf8).write(to: file)
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertEqual(ui.softProof, SoftProofSettings())
        ui.tileSize = 300
        XCTAssertEqual((try XCTUnwrap(JSONFile.read(file))["ui"] as? [String: Any])?[UISettings.softProofKey] as? String, "not json")
        // A field of another shape, or an intent a newer LightTable knows, reads as its default; the others are kept.
        XCTAssertEqual(SoftProofSettings(text: #"{"intent":"saturation","gamutWarning":true,"blackPointCompensation":"yes","later":1}"#),
                       settings(.perceptual, bpc: true, warning: true))
        XCTAssertNil(SoftProofSettings(text: "[1]"))
    }

    // MARK: View only

    func testTogglingNeverChangesTheEditItsUndoStackOrAnyFile() async throws {
        let raw = folder.appending(path: "IMG_0001.CR2")
        try Data("fake raw".utf8).write(to: raw)
        let catalogue = ControlCatalogue([
            Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        ])
        let environment = EditSession.Environment(settings: { _, _ in "{}" }, base: { _ in [:] }, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertTrue(session.pickProfile("lc.mono"))
        session.edit { _ = $0.set(catalogue["light.exposure"]!, to: 0.7) }
        let (history, revision, unsaved, job) = (session.history, session.revision, session.hasUnsavedEdits, EditRenderQueue.Job.of(session, drafts: false))
        let preferences = folder.appending(path: "Preferences", directoryHint: .isDirectory)
        try fm.createDirectory(at: preferences, withIntermediateDirectories: true)
        let filesBefore = try fm.contentsOfDirectory(atPath: folder.path).sorted()

        let model = SoftProofModel(ui: UISettings(store: PreferencesStore(folder: preferences)))
        model.toggle()
        for intent in ProofIntent.allCases {
            model.settings = settings(intent, bpc: false, paperInk: true, warning: true)
            let transform = try XCTUnwrap(model.transform)
            let image = NSImage(cgImage: try strip(outside + inside), size: NSSize(width: 7, height: 1))
            let proofed = await SoftProofModel.proofed(image, with: transform)
            XCTAssertEqual(proofed?.size, image.size)
        }
        model.toggle()

        XCTAssertFalse(model.isOn)
        XCTAssertEqual(session.history, history, "the undo stack is as it was")
        XCTAssertEqual(session.revision, revision)
        XCTAssertEqual(session.hasUnsavedEdits, unsaved)
        XCTAssertEqual(EditRenderQueue.Job.of(session, drafts: false), job, "the engine is asked for the same render")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), filesBefore, "no sidecar, no picks.json, nothing beside the photo")
    }
}
