//
//  ExportPresetsEXP1Tests.swift
//  LightTableTests
//
//  EXP1: export presets read from the customer's record. From the caller's side: the export
//  sheet's model with a preset chosen (FakeFinalExporter for the runs), Library's seeding and saving, and the linked-in
//  engine for the real Print master and Agencia files. Made-up files and settings in a folder of the test's own; the
//  real Application Support and preferences are never opened, and nothing is deleted.
//

import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ExportPresetsEXP1Tests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var defaults: PreferencesStore!
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableEXP1-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = PreferencesStore(folder: nil)
        ExportCredits.save(ExampleCredits.records, in: defaults)
    }

    private var settings: URL { root.appending(path: "Settings", directoryHint: .isDirectory) }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    private func library() -> Library {
        Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                places: StoragePlaces(folder: settings))
    }

    private let agencia = ExportPreset(owner: .buyer(id: "agencia"), name: "Agencia", target: ExportPresetSeeds.agencia)
    private let marketplace = ExportPreset(owner: .buyer(id: "marketplace-art"), name: "Marketplace Art", target: ExportPresetSeeds.marketplaceArt)
    private let printMaster = ExportPreset(owner: .own(id: "print-master"), name: "Print master", target: ExportPresetSeeds.printMaster)

    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [(URL, ExportSettings)] = []
        var files: [(URL, ExportSettings)] { lock.withLock { all } }
        func add(_ url: URL, _ settings: ExportSettings) { lock.withLock { all.append((url, settings)) } }
    }

    /// A sheet whose runner writes `bytes` bytes at `<folder>/<stem>.<ext>` (a version: `<stem>-<name>`), recording each.
    private func model(_ files: [URL], pixels: @escaping @Sendable (URL) -> (width: Int, height: Int)?, made: Made = Made(),
                       versions: [URL: PhotoVersion] = [:], document: @escaping @Sendable (URL) -> String? = { _ in nil },
                       bytes: Int = 3, presets: [ExportPreset]? = nil) -> ExportSheetModel {
        let write: @Sendable (URL, String, URL, ExportSettings) -> ExportResult = { original, stem, folder, settings in
            let target = folder.appending(path: stem + "." + settings.format.fileExtension)
            try? Data(count: bytes).write(to: target)
            made.add(target, settings)
            return .done
        }
        return ExportSheetModel(request: ExportAsk(files: files, persona: "dinidh", versions: versions), preferences: defaults, year: 2031,
                                runner: { original, folder, settings, _, _ in write(original, original.deletingPathExtension().lastPathComponent, folder, settings) },
                                pixels: pixels, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none },
                                versionRunner: { original, version, folder, settings, _, _, _, _ in
                                    write(original, VersionNaming.exportStem(original, versionName: version.name), folder, settings)
                                }, versionCheck: { _, _ in .none },
                                presets: presets ?? [agencia, marketplace, printMaster], document: document)
    }

    // MARK: Choosing a preset

    func testChoosingAPresetFillsInItsSettings() throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        let sheet = model([photo], pixels: { _ in (6000, 4000) })
        sheet.presetID = printMaster.id
        XCTAssertEqual(sheet.settings, ExportSettings(format: .tiff, longEdge: nil, colourSpace: .adobeRGB, bitDepth: 16, compression: .lzw))
        XCTAssertTrue(sheet.addCredit)
        sheet.presetID = agencia.id
        XCTAssertEqual(sheet.settings, ExportSettings(format: .jpeg, quality: 98, colourSpace: .sRGB, bitDepth: 8))
        sheet.presetID = marketplace.id
        XCTAssertEqual(sheet.settings.quality, 98)
        XCTAssertEqual(ExportPresetWords.pickerName(marketplace), "Marketplace Art (requirements not confirmed)")
        XCTAssertEqual(ExportPresetWords.pickerName(agencia), "Agencia")
    }

    func testPrintHasNoPresets() throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        var ask = ExportAsk(files: [photo], persona: "dinidh")
        ask.forPrint = true
        XCTAssertTrue(ExportSheetModel(request: ask, preferences: defaults, planDelay: .zero, presets: [printMaster]).presets.isEmpty)
    }

    // MARK: Agencia blocks under its made-up 5,432 px

    func testAgenciaBlocksUnder5432PxAndNothingIsMade() async throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        let made = Made()
        let sheet = model([photo], pixels: { _ in (5400, 3600) }, made: made)
        sheet.chooseDestination(try folder("Out"))
        sheet.presetID = agencia.id
        await sheet.settled()
        XCTAssertTrue(sheet.presetBlocks)
        XCTAssertEqual(sheet.startBlocker, "Export is off: Agencia needs more. IMG_1.jpg: its long side is 5,400 px, under 5,432 px.")
        XCTAssertEqual(sheet.settingRemark, sheet.startBlocker, "said once in the footer")
        XCTAssertFalse(sheet.canStart)
        await sheet.run()
        XCTAssertTrue(made.files.isEmpty, "nothing exported")
    }

    func testAgenciaAt5432PxGoesAndALongEdgeBelowItBlocks() async throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        let sheet = model([photo], pixels: { _ in (5432, 3621) })
        sheet.chooseDestination(try folder("Out"))
        sheet.presetID = agencia.id
        await sheet.settled()
        XCTAssertFalse(sheet.presetBlocks)
        XCTAssertEqual(sheet.presetLine, "Every photo meets Agencia's requirements.")
        XCTAssertNil(sheet.startBlocker)
        XCTAssertEqual(sheet.settingRemark, sheet.presetLine)
        sheet.fullSize = false
        sheet.longEdgeText = "3000"
        await sheet.settled()
        XCTAssertTrue(sheet.presetBlocks, "the rule follows the settings as they are")
    }

    func testAgenciaReadsTheCropOfTheVersionAndOfTheSidecar() async throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        // A 0.7-wide crop of 6000 px leaves 4,200 px.
        let cropped = #"{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0.2,"x1":0.8,"y1":0.9}}}}"#
        let sidecarCrop = model([photo], pixels: { _ in (6000, 4000) }, document: { _ in cropped })
        sidecarCrop.chooseDestination(try folder("Out"))
        sidecarCrop.presetID = agencia.id
        await sidecarCrop.settled()
        XCTAssertTrue(sidecarCrop.presetBlocks, "version 1: the sidecar's crop")

        let version = PhotoVersion(id: "v2", name: "Agencia", created: "", basedOn: nil, basedOnName: nil, edit: VersionEdit(document: "{}"))
        let uncroppedVersion = model([photo], pixels: { _ in (6000, 4000) }, versions: [photo: version], document: { _ in cropped })
        uncroppedVersion.chooseDestination(try folder("Out2"))
        uncroppedVersion.presetID = agencia.id
        await uncroppedVersion.settled()
        XCTAssertFalse(uncroppedVersion.presetBlocks, "a version 2+: its own document, not the sidecar's")
    }

    func testAnUnknownSizeBlocksAgenciaButOnlyWarnsMarketplace() async throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        let sheet = model([photo], pixels: { _ in nil })
        sheet.chooseDestination(try folder("Out"))
        sheet.presetID = agencia.id
        await sheet.settled()
        XCTAssertTrue(sheet.presetBlocks)
        sheet.presetID = marketplace.id
        await sheet.settled()
        XCTAssertFalse(sheet.presetBlocks)
        XCTAssertTrue(sheet.presetUnmet)
    }

    // MARK: Marketplace Art warns

    func testMarketplaceWarnsUnder1234By2345AndStillExports() async throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        let made = Made()
        let sheet = model([photo], pixels: { _ in (2300, 1200) }, made: made)
        sheet.chooseDestination(try folder("Out"))
        sheet.presetID = marketplace.id
        await sheet.settled()
        XCTAssertFalse(sheet.presetBlocks)
        XCTAssertEqual(sheet.presetLine, "Marketplace Art: IMG_1.jpg: its long side is 2,300 px, under 2,345 px; its short side is 1,200 px, under 1,234 px.")
        XCTAssertNil(sheet.startBlocker)
        XCTAssertEqual(sheet.settingRemark, sheet.presetLine, "a warning shows in the footer though Export is on")
        await sheet.run()
        XCTAssertEqual(made.files.count, 1)
    }

    func testMarketplaceChecksTheEstimateBeforeAndTheRealFileAfter() async throws {
        XCTAssertEqual(ExportRequirementCheck.unmet(ExportPresetSeeds.marketplaceArt, sides: (6000, 4000), bytes: 78_000_000),
                       [.tooLarge(bytes: 78_000_000, maxMegabytes: 77)])
        XCTAssertEqual(ExportRequirementCheck.unmet(ExportPresetSeeds.marketplaceArt, sides: (6000, 4000), bytes: 76_000_000), [])
        XCTAssertFalse(ExportRequirementCheck.blocks([.tooLarge(bytes: 78_000_000, maxMegabytes: 77)], target: ExportPresetSeeds.agencia),
                       "a size cap never blocks, even under a blocking preset")

        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        var tiny = marketplace
        tiny.target.maxMegabytes = 0.000_01
        let sheet = model([photo], pixels: { _ in (6000, 4000) }, bytes: 20, presets: [tiny])
        sheet.chooseDestination(try folder("Out"))
        sheet.presetID = tiny.id
        await sheet.run()
        guard case let .finished(summary) = sheet.phase else { return XCTFail("not finished") }
        XCTAssertEqual(summary.exported, 1)
        XCTAssertEqual(summary.noted.map(\.words), ["it is 0.0 MB, over Marketplace Art's 0.0 MB"])
    }

    // MARK: Version naming and the last folder

    func testAVersionIsExportedAsStemDashName() async throws {
        let photo = try file("5DM03933.CR2", in: try folder("Originals"))
        let version = PhotoVersion(id: "v2", name: "Agencia", created: "", basedOn: nil, basedOnName: nil, edit: VersionEdit(document: "{}"))
        let made = Made()
        let out = try folder("Out")
        let sheet = model([photo], pixels: { _ in (6000, 4000) }, made: made, versions: [photo: version])
        sheet.chooseDestination(out)
        sheet.presetID = agencia.id
        await sheet.run()
        XCTAssertEqual(made.files.map(\.0.lastPathComponent), ["5DM03933-agencia.jpg"])
    }

    func testAPresetKeepsTheLastChosenFolder() async throws {
        let photo = try file("IMG_1.CR2", in: try folder("Originals"))
        let out = try folder("Uploads")
        model([photo], pixels: { _ in (6000, 4000) }).chooseDestination(out)
        let again = model([photo], pixels: { _ in (6000, 4000) })
        again.presetID = agencia.id
        XCTAssertEqual(again.destination?.path, out.path, "the last chosen folder, preset or not")
        again.presetID = printMaster.id
        XCTAssertEqual(again.destination?.path, out.path)
    }

    // MARK: The records: round trip, old files, seeding

    func testTheTargetRoundTripsAndKeepsUnknownKeys() throws {
        let target = ExportTarget(format: .tiff, quality: 90, colourSpace: .adobeRGB, bitDepth: 16, longEdge: 8000, credit: false,
                                  minLongSide: 5432, minShortSide: 1234, maxMegabytes: 76.5, blocks: true, confirmed: false)
        var json = target.json(over: ["laterRule": "kept"])
        XCTAssertEqual(ExportTarget(json: json), target)
        XCTAssertEqual(json["laterRule"] as? String, "kept")
        json["format"] = "webp"
        XCTAssertNil(ExportTarget(json: json), "another build's format reads as none")
        var object: [String: Any] = [ExportTarget.key: json]
        ExportTarget.write(nil, into: &object)
        XCTAssertEqual((object[ExportTarget.key] as? [String: Any])?["format"] as? String, "webp", "an unreadable value is never taken off unasked")
        var plain: [String: Any] = ["name": "A"]
        ExportTarget.write(nil, into: &plain)
        XCTAssertNil(plain[ExportTarget.key], "no target, no key")
    }

    func testAClientJsonAndABuyerWithoutAPresetAreWrittenAsBefore() throws {
        let clients = try folder("Clients")
        let client = try ClientStore.create(Client(name: "Old Customer"), in: clients)
        let url = ClientStore.recordURL(in: try XCTUnwrap(client.folder))
        XCTAssertNil(JSONFile.read(url)?[ExportTarget.key])
        var edited = try XCTUnwrap(ClientStore.read(folder: try XCTUnwrap(client.folder)))
        XCTAssertNil(edited.exportTarget)
        edited.notes = "edited"
        try ClientStore.write(edited)
        XCTAssertNil(JSONFile.read(url)?[ExportTarget.key])
        edited.exportTarget = ExportPresetSeeds.agencia
        try ClientStore.write(edited)
        XCTAssertEqual(ClientStore.read(folder: try XCTUnwrap(client.folder))?.exportTarget, ExportPresetSeeds.agencia)

        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(id: "plain", name: "Plain")), in: settings)
        let buyer = try XCTUnwrap(LicenceFile.read(in: settings).buyer("plain"))
        XCTAssertNil(buyer.exportTarget)
        let raw = try XCTUnwrap((JSONFile.read(LicenceFile.url(in: settings))?["buyers"] as? [String: Any])?["plain"] as? [String: Any])
        XCTAssertNil(raw[ExportTarget.key])
    }

    func testTheEXP1FixtureReadsItsPresetsAndARewriteKeepsThem() throws {
        let clientFolder = try folder("agencia-client")
        try fm.copyItem(at: fixtures.appending(path: "alpha-exp1/client.json"), to: ClientStore.recordURL(in: clientFolder))
        let client = try XCTUnwrap(ClientStore.read(folder: clientFolder))
        XCTAssertEqual(client.exportTarget, ExportPresetSeeds.agencia)
        try ClientStore.write(client)
        let target = try XCTUnwrap(JSONFile.read(ClientStore.recordURL(in: clientFolder))?[ExportTarget.key] as? [String: Any])
        XCTAssertEqual(target["laterRule"] as? String, "kept by every rewrite")

        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appending(path: "alpha-exp1/licences.json"), to: LicenceFile.url(in: settings))
        let contents = LicenceFile.read(in: settings)
        XCTAssertEqual(contents.buyer("marketplace-art")?.exportTarget, ExportPresetSeeds.marketplaceArt)
        XCTAssertEqual(contents.seededExportTargets, ["Agencia", "Marketplace Art"])
        let presets = ExportPreset.all(clients: [client], buyers: contents.buyers, own: OwnExportPreset.seeded)
        XCTAssertEqual(presets.map(\.name), ["Agencia", "Marketplace Art", "Print master"])
    }

    func testOwnPresetsAreSeededOnceAndRoundTripInPreferences() {
        XCTAssertEqual(OwnExportPreset.records(in: defaults).map(\.name), ["Print master"])
        var edited = OwnExportPreset.seeded[0]
        edited.target.longEdge = 9000
        OwnExportPreset.save(edited, in: defaults)
        XCTAssertEqual(OwnExportPreset.records(in: defaults).first?.target.longEdge, 9000)
        var stored = defaults.object(forKey: OwnExportPreset.key) as? [String: Any] ?? [:]
        var entry = stored["print-master"] as? [String: Any] ?? [:]
        entry["laterField"] = true
        stored["print-master"] = entry
        defaults.set(stored, forKey: OwnExportPreset.key)
        OwnExportPreset.save(edited, in: defaults)
        XCTAssertEqual(((defaults.object(forKey: OwnExportPreset.key) as? [String: Any])?["print-master"] as? [String: Any])?["laterField"] as? Bool, true)
        OwnExportPreset.remove(id: "print-master", in: defaults)
        XCTAssertTrue(OwnExportPreset.records(in: defaults).isEmpty, "removed stays removed: no second seeding")
    }

    func testSeedingPutsTheRequirementsOnTheCustomersOnceAndARemovedOneStaysRemoved() async throws {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        await library.seedExportPresets()
        XCTAssertEqual(library.licences.buyer("agencia")?.exportTarget, ExportPresetSeeds.agencia)
        XCTAssertEqual(library.licences.buyer("marketplace-art")?.exportTarget, ExportPresetSeeds.marketplaceArt)
        XCTAssertEqual(library.licences.buyer("marketplace-art")?.category, .agency)
        XCTAssertEqual(library.exportPresets(in: defaults).map(\.name), ["Agencia", "Marketplace Art", "Print master"])

        ok(await library.saveExportTarget(nil, for: .buyer(id: "agencia")))
        await library.seedExportPresets()
        XCTAssertNil(library.licences.buyer("agencia")?.exportTarget, "not seeded again")
        XCTAssertEqual(library.licences.buyer("agencia")?.rfExcludesFreeSites, true, "the rest of the record kept")

        var edited = ExportPresetSeeds.marketplaceArt
        edited.confirmed = true
        ok(await library.saveExportTarget(edited, for: .buyer(id: "marketplace-art")))
        XCTAssertEqual(LicenceFile.read(in: settings).buyer("marketplace-art")?.exportTarget?.confirmed, true)
    }

    func testMakeFolderCarriesTheBuyersPresetAndTheClientsWins() async throws {
        let library = library()
        await library.reloadLicences()
        await library.seedExclusiveAgencies()
        await library.seedExportPresets()
        let buyer = try XCTUnwrap(library.licences.buyer("agencia"))
        let made = try library.makeFolder(for: buyer, persona: "dinidh", in: try folder("Clients"))
        XCTAssertEqual(made.exportTarget, ExportPresetSeeds.agencia)
        var mine = made
        mine.exportTarget?.minLongSide = 5000
        let listed = ExportPreset.all(clients: [mine], buyers: library.licences.buyers, own: [])
        XCTAssertEqual(listed.filter { $0.name == "Agencia" }.map(\.target.minLongSide), [5000], "listed once, as the client")
    }

    private func ok(_ problem: String?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(problem, file: file, line: line)
    }

    // MARK: Real files from the presets (the linked-in engine)

    /// A JPEG original carrying GPS and a place name, as a camera's might.
    private func locatedOriginal(_ url: URL, width: Int = 96, height: Int = 64) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "LtCityMark"],
        ]
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    func testPrintMasterMakesA16BitAdobeRGBTiffAndNoPresetFileCarriesALocation() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let original = try folder("copy").appending(path: "IMG_1.JPG")
        try locatedOriginal(original)
        let credit = ExportMetadata(artist: "LTEXP1Artist", copyright: "LTEXP1Copyright", website: "LTEXP1Site")
        for preset in [printMaster, agencia, marketplace] {
            let sheet = model([original], pixels: { _ in (96, 64) })
            sheet.presetID = preset.id
            let out = try folder("Out-\(preset.name)")
            let made = await EmbeddedFinalExporter(engine: engine, settings: sheet.settings, protectedFolders: [])
                .exportAll([original], into: out, metadata: credit)
            XCTAssertEqual(made.outcomes.first?.result, .done, preset.name)
            let target = out.appending(path: "IMG_1." + preset.target.format.fileExtension)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil), preset.name)
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            XCTAssertNil(props[kCGImagePropertyGPSDictionary], "\(preset.name): GPS")
            let text = String(decoding: try Data(contentsOf: target), as: UTF8.self)
            for place in ["LtCityMark", "GPSLatitude"] { XCTAssertFalse(text.contains(place), "\(preset.name) carries \(place)") }
            XCTAssertTrue(text.contains("LTEXP1Artist"), "\(preset.name): the credit")
            let profile = props[kCGImagePropertyProfileName] as? String ?? ""
            if preset.target.format == .tiff {
                XCTAssertEqual(ExportCreditWriter.storage(try Data(contentsOf: target))?.depth, 16)
                XCTAssertTrue(profile.contains("Adobe"), "Print master profile: \(profile)")
            } else {
                XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, 8)
                XCTAssertTrue(profile.contains("sRGB"), "\(preset.name) profile: \(profile)")
            }
        }
    }
}
