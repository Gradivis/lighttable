//
//  LicenceDeliveryLIC4Tests.swift
//  LightTableTests
//
//  Slice LIC4, from the caller's side: exporting (plain or for print) a licensed photo notes
//  one delivery on each of its licences, per run, never per file made; an unlicensed photo leaves licences.json byte for
//  byte; publishing a gallery, DEV or LIVE, notes nothing (LIC5); a licence's release document round-trips and shows as not
//  found once moved. Everything in a temporary folder of the test's own; nothing is deleted.
//

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class LicenceDeliveryLIC4Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"
    private let other = "path:/Elsewhere/Other.jpg"

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableLIC4-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["iCloud/Photography/Studio", "iCloud/Photography/Clients", "Photo Dump Folder/Clients", "Clients/lic4-studio", "Out", "Moved"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        SaveNotice.shared.reset()
    }

    override func tearDown() async throws {
        for job in PublishJob.publishing { job.stop() }
        SaveNotice.shared.reset()
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Studio", id: "lic4-studio")
        p.finalsFolder = FolderRef(root.appending(path: "iCloud/Photography/Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Photo Dump Folder"))
        p.clientsFolder = FolderRef(root.appending(path: "Clients/lic4-studio"))
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(root.appending(path: "iCloud/Photography/Clients"))
        places.photoDumpClientsFolder = FolderRef(root.appending(path: "Photo Dump Folder/Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func jpeg(_ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.4, green: 0.3, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func licence(_ id: String, _ kind: String, _ customer: String) -> [String: Any] {
        ["id": id, "customer": ["kind": kind, "id": customer], "created": "2026-12-01T09:00:00Z", "type": "Commercial"]
    }

    /// A photoshoot whose IMG_0001 is recorded in originals.json (its hash is the licensed one) and whose IMG_0002 is not
    /// licensed; licences.json holds two licences of IMG_0001 (at an older path) and one of another photo.
    private func licensedShoot(_ library: Library) async throws -> (shoot: Photoshoot, gallery: Gallery, licensed: URL, unlicensed: URL) {
        let p = try XCTUnwrap(library.personas.persona("lic4-studio"))
        let (record, gallery) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let originals = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let licensed = originals.appending(path: "2026-11-14/IMG_0001.JPG"), unlicensed = originals.appending(path: "2026-11-14/IMG_0002.JPG")
        try jpeg(licensed)
        try jpeg(unlicensed)
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": ["2026-11-14/IMG_0001.JPG": ["sha256": sha, "size": 1]]])
            .write(to: shoot.folder.appending(path: OriginalsIndex.fileName))
        try write(["version": 1, "photos": [
            sha: ["paths": ["/Old place/IMG_0001.JPG"], "licences": [licence("l-1", "client", "acme-studio"), licence("l-2", "buyer", "b-1")]],
            other: ["paths": ["/Elsewhere/Other.jpg"], "licences": [licence("l-3", "client", "acme-studio")]],
        ]], library)
        return (shoot, gallery, licensed, unlicensed)
    }

    private func file(_ library: Library) -> URL { LicenceFile.url(in: library.personas.folder) }

    private func write(_ object: [String: Any], _ library: Library) throws {
        try fm.createDirectory(at: library.personas.folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: file(library))
    }

    private func places(_ library: Library, _ key: String, licence id: String) throws -> [[String: Any]] {
        let photos = try XCTUnwrap(JSONFile.read(file(library))?["photos"] as? [String: Any])
        let licences = try XCTUnwrap((photos[key] as? [String: Any])?["licences"] as? [[String: Any]])
        return try XCTUnwrap(licences.first { $0["id"] as? String == id })["publishedWhere"] as? [[String: Any]] ?? []
    }

    private func exporter(_ library: Library, _ ask: ExportAsk) -> ExportSheetModel {
        ExportSheetModel(request: ask, preferences: PreferencesStore(folder: nil), runner: { _, _, _, _, _ in .done },
                         pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none },
                         printRunner: { _, _, _, _, _, _ in .done }, delivered: { await library.recordExport($0, forPrint: $1) })
    }

    // MARK: Export

    func testExportingALicensedPhotoNotesOneDeliveryOnEachLicencePerRun() async throws {
        let library = library()
        let (shoot, _, licensed, unlicensed) = try await licensedShoot(library)
        await library.reloadLicences()
        let otherBefore = try XCTUnwrap((JSONFile.read(file(library))?["photos"] as? [String: Any])?[other] as? NSDictionary)
        let out = root.appending(path: "Out", directoryHint: .isDirectory)

        let plain = exporter(library, library.makeExportRequest(files: [licensed, unlicensed], of: shoot))
        plain.alsoLowRes = true
        plain.chooseDestination(out)
        await plain.run()
        guard case let .finished(summary) = plain.phase else { return XCTFail("\(plain.phase)") }
        XCTAssertEqual(summary.exported, 2)

        let today = LicenceFile.day(.now)
        for id in ["l-1", "l-2"] {
            let list = try places(library, sha, licence: id)
            XCTAssertEqual(list.count, 1, "\(id): one entry for the run, not one per file (the low-res copy too)")
            XCTAssertEqual(list.first?["kind"] as? String, "delivery")
            XCTAssertEqual(list.first?["channel"] as? String, "Export")
            XCTAssertEqual(list.first?["date"] as? String, today)
            let url = try XCTUnwrap(list.first?["url"] as? String)
            // FV2: a photoshoot's export carries the photoshoot's name before the file's.
            XCTAssertTrue(url.hasPrefix(out.path) && URL(fileURLWithPath: url).lastPathComponent.hasPrefix("Rooftops-IMG_0001"), url)
        }
        let photos = try XCTUnwrap(JSONFile.read(file(library))?["photos"] as? [String: Any])
        XCTAssertEqual(Set(photos.keys), [sha, other], "no record made for the unlicensed photo")
        XCTAssertEqual(photos[other] as? NSDictionary, otherBefore, "another photo's licence untouched")
        XCTAssertEqual((photos[sha] as? [String: Any])?["paths"] as? [String], ["/Old place/IMG_0001.JPG"], "nothing else rewritten")

        // Read back as the panel reads it.
        let read = LicenceFile.read(in: library.personas.folder).licences(for: LicencePhoto(hash: sha, path: licensed.path))
        XCTAssertEqual(read.map { $0.published.filter(\.delivered).count }, [1, 1])
        XCTAssertEqual(read.first.flatMap(DeliveryWords.newest), "Delivered: Export, \(today)")
        XCTAssertNil(read.first?.updated, "a delivery does not stamp the licence as edited")

        // Export for Print is its own run, noted as such.
        var ask = library.makeExportRequest(files: [licensed], of: shoot)
        ask.forPrint = true
        let print = exporter(library, ask)
        print.chooseDestination(out)
        await print.run()
        let list = try places(library, sha, licence: "l-1")
        XCTAssertEqual(list.map { $0["channel"] as? String }, ["Export", "Export for Print"])
    }

    func testExportingOnlyUnlicensedPhotosLeavesLicencesJsonByteForByte() async throws {
        let library = library()
        let (shoot, _, _, unlicensed) = try await licensedShoot(library)
        await library.reloadLicences()
        let before = try Data(contentsOf: file(library))
        let model = exporter(library, library.makeExportRequest(files: [unlicensed], of: shoot))
        model.chooseDestination(root.appending(path: "Out", directoryHint: .isDirectory))
        await model.run()
        XCTAssertEqual(try Data(contentsOf: file(library)), before)
    }

    func testAFinalIsKnownByItsRecordedOriginalAndAPathByTheRecordsRecentPaths() throws {
        let shootFolder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        let originals = root.appending(path: "Originals", directoryHint: .isDirectory)
        let finals = root.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: shootFolder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "originals": ["a/IMG_0001.JPG": ["sha256": sha, "size": 1]]])
            .write(to: shootFolder.appending(path: OriginalsIndex.fileName))
        try JSONSerialization.data(withJSONObject: ["version": 1, "finals": ["Rooftops-01.jpg": [
            "original": "a/IMG_0001.JPG", "originalSize": 1, "originalModified": 1_764_579_600,
            "finalSize": 1, "finalModified": 1_764_579_600, "exported": "2026-12-01T09:00:00Z", "source": "lighttable"]]])
            .write(to: shootFolder.appending(path: FinalsRecord.fileName))
        let shoots = [Library.DeliveryShoot(folder: shootFolder, originals: originals, finals: finals)]
        XCTAssertEqual(Library.deliveredPhoto(finals.appending(path: "Rooftops-01.jpg"), shoots: shoots).hash, sha, "the final's original's hash")
        XCTAssertEqual(Library.deliveredPhoto(originals.appending(path: "a/IMG_0001.JPG"), shoots: shoots).hash, sha)
        let loose = Library.deliveredPhoto(root.appending(path: "Gallery/IMG_0009.jpg"), shoots: shoots)
        XCTAssertNil(loose.hash)

        // A photo known only by a path its hashed record has shown it at gets the entry there.
        var photos: [String: Any] = [sha: ["paths": [loose.path], "licences": [licence("l-1", "client", "acme-studio")]]]
        XCTAssertTrue(try LicenceFile.deliver([.init(photo: loose, channel: "Gallery X", destination: "")], into: &photos, day: "2026-12-03"))
        let entry = try XCTUnwrap(((photos[sha] as? [String: Any])?["licences"] as? [[String: Any]])?.first?["publishedWhere"] as? [[String: Any]])
        XCTAssertEqual(entry.count, 1)
        XCTAssertNil(entry[0]["url"], "an empty destination is not written")
        XCTAssertFalse(try LicenceFile.deliver([.init(photo: LicencePhoto(path: "/Nowhere.jpg"), channel: "Export", destination: "")], into: &photos, day: "2026-12-03"))
    }

    // MARK: Publish

    private func publish(_ library: Library, _ gallery: Gallery, _ environment: PublishEnvironment) async throws -> PublishJob {
        let credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        gallery.proofCode = "LIC4ROOF"
        gallery.slug = "lic4-roof"
        gallery.master.pin = "111111"
        gallery.releaseRequired = false
        credentials.store(gallery)
        let job = library.publishJob(environment, for: gallery)
        let server = root.appending(path: "server-\(environment)", directoryHint: .isDirectory)
        try fm.createDirectory(at: server, withIntermediateDirectories: true)
        await job.run(gallery: gallery, target: LocalFolderTarget(root: server, environment: environment), staging: root.appending(path: "staging-\(environment)"),
                      confirmedLive: environment == .live, credentials: credentials, hasher: { "hash-\($0.count)" })
        return job
    }

    /// LIC5: gallery publishing never affects licences, LIVE included.
    func testPublishingAGalleryOfALicensedFinalNotesNothingDevOrLive() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let library = library()
        let (_, gallery, _, _) = try await licensedShoot(library)
        // The licensed photo's final, shown in the Finals panel at this path before.
        let final = gallery.folder.appending(path: "Rooftops-01.jpg")
        try jpeg(final)
        try write(["version": 1, "photos": [sha: ["paths": [Library.pathKey(final)], "licences": [licence("l-1", "client", "acme-studio")]]]], library)
        await library.reloadLicences()
        await gallery.refresh()

        let before = try Data(contentsOf: file(library))
        let dev = try await publish(library, gallery, .dev)
        guard case .done = dev.phase else { return XCTFail("\(dev.phase)") }
        XCTAssertEqual(try Data(contentsOf: file(library)), before, "a DEV publish is a check, not a delivery")

        let live = try await publish(library, gallery, .live)
        guard case .done = live.phase else { return XCTFail("\(live.phase)") }
        XCTAssertEqual(try Data(contentsOf: file(library)), before, "a LIVE publish is not a licence delivery either (LIC5)")
    }

    /// The views are not compiled into the tests, so their source is read: the one Export sheet notes its runs.
    func testTheExportSheetIsHandedTheDeliveryLog() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable/Views")
        let content = try String(contentsOf: views.appending(path: "ContentView.swift"), encoding: .utf8)
        // EDN1d: the sheet is also handed the sold-out check for print.
        XCTAssertTrue(content.contains("ExportSheet(request: request, presets: library.exportPresets(), soldOut: { await library.soldOutForPrint(request.files) }) { await library.recordExport($0, forPrint: $1) }"))
        let sheet = try String(contentsOf: views.appending(path: "ExportSheet.swift"), encoding: .utf8)
        XCTAssertTrue(sheet.contains("delivered: delivered"))
    }

    // MARK: Release link

    func testAReleaseLinkRoundTripsAndShowsNotFoundOnceMoved() throws {
        let settings = root.appending(path: "Settings/Licences", directoryHint: .isDirectory)
        let folder = root.appending(path: "Clients/lic4-studio/Acme Studio", directoryHint: .isDirectory)
        let document = folder.appending(path: "documents/Model release.pdf")
        try fm.createDirectory(at: document.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: document)
        var client = Client(id: "acme-studio", name: "Acme Studio")
        client.folder = folder
        client.fromBuyer = "b-1"

        let customer = LicenceCustomer(kind: LicenceCustomer.client, id: "acme-studio")
        XCTAssertEqual(ReleaseLink.folder(for: customer, clients: [client]), folder)
        XCTAssertEqual(ReleaseLink.folder(for: LicenceCustomer(kind: LicenceCustomer.buyer, id: "b-1"), clients: [client]), folder, "a buyer that became the client")
        XCTAssertNil(ReleaseLink.folder(for: LicenceCustomer(kind: LicenceCustomer.buyer, id: "b-2"), clients: [client]))
        XCTAssertEqual(ReleaseLink.reference(to: document, folder: folder), "documents/Model release.pdf", "relative inside the customer's folder")
        let elsewhere = root.appending(path: "Elsewhere/consent.pdf")
        XCTAssertEqual(ReleaseLink.reference(to: elsewhere, folder: folder), Library.pathKey(elsewhere), "absolute outside it")
        let listed = ClientDocument(type: .release, title: "Model release", status: .signed, file: "Model release.pdf")
        XCTAssertEqual(ReleaseLink.choices([listed, ClientDocument(type: .contract, title: "Still needed")], folder: folder).map(\.url), [document])

        var licence = Licence(customer: customer)
        licence.release = "signed on paper"
        licence.releaseFile = ReleaseLink.reference(to: document, folder: folder)
        let photo = LicencePhoto(hash: sha, path: "/Shoots/IMG_0001.jpg")
        try LicenceFile.apply(.save(licence, photo: photo), in: settings)
        let release = try XCTUnwrap((JSONFile.read(LicenceFile.url(in: settings))?["photos"] as? [String: Any]).flatMap {
            (($0[sha] as? [String: Any])?["licences"] as? [[String: Any]])?.first?["release"] as? [String: Any]
        })
        XCTAssertEqual(release["link"] as? String, "signed on paper", "the free text stays as it was")
        XCTAssertEqual(release["file"] as? String, "documents/Model release.pdf")

        let read = try XCTUnwrap(LicenceFile.read(in: settings).licences(for: photo).first)
        XCTAssertEqual(read.releaseFile, licence.releaseFile)
        XCTAssertEqual(ReleaseLink.state(of: read, folder: folder), .found(document))
        XCTAssertEqual(DeliveryWords.release("Model release.pdf"), "Release: Model release.pdf")

        // Moved away (never deleted): shown quietly as not found.
        try fm.moveItem(at: document, to: root.appending(path: "Moved/Model release.pdf"))
        XCTAssertEqual(ReleaseLink.state(of: read, folder: folder), .missing("Model release.pdf"))
        XCTAssertEqual(DeliveryWords.releaseMissing, "Release not found")

        // Unlinked: the key goes, the free text stays.
        var cleared = read
        cleared.releaseFile = ""
        try LicenceFile.apply(.save(cleared, photo: photo), in: settings)
        XCTAssertEqual(ReleaseLink.state(of: try XCTUnwrap(LicenceFile.read(in: settings).licences(for: photo).first), folder: folder), .none)
        XCTAssertEqual(LicenceFile.read(in: settings).licences(for: photo).first?.release, "signed on paper")
    }

    // MARK: Compatibility

    func testOldLicencesReadUnchangedAndTheLIC4FixtureReadsWithItsMeaning() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
        let old = LicenceFile.read(in: fixtures.appending(path: "alpha121"))
        let rooftop = old.licences(for: LicencePhoto(hash: sha, path: "/x"))
        XCTAssertTrue(rooftop.allSatisfy { $0.releaseFile.isEmpty && !$0.published.contains(where: \.delivered) })
        XCTAssertEqual(rooftop.first?.release, "documents/release-acme.pdf", "an older free-text release is left as text")

        let lic4 = try XCTUnwrap(LicenceFile.read(in: fixtures.appending(path: "alpha-lic4")).licences(for: LicencePhoto(hash: sha, path: "/x")).first)
        XCTAssertEqual(lic4.published.map(\.delivered), [false, true, true])
        XCTAssertEqual(lic4.releaseFile, "documents/Model release.pdf")
        XCTAssertEqual(lic4.release, "signed on paper")
        XCTAssertEqual(DeliveryWords.newest(lic4), "Delivered: Gallery Rooftops, 2026-12-04")
    }
}
