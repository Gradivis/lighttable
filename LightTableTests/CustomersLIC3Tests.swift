//
//  CustomersLIC3Tests.swift
//  LightTableTests
//
//  Slice LIC3, from the caller's side: a licensed photo whose drive is away shows LightTable's
//  cached preview of it (found by its recorded path, on either side), a placeholder only when there is no preview
//  either, which drive it is on, where clicking it opens, and Remove… on a customer (refused while anything names it,
//  a buyer taken out of licences.json, a client's folder moved to a Trash folder of the test's own). Everything in a
//  temporary folder of the test's own; the drive "going away" is a move, and nothing is deleted.
//

import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class CustomersLIC3Tests: XCTestCase {
    private var root: URL!
    private var savedRoot: URL!
    private let fm = FileManager.default
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableLIC3-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["iCloud/Photography/Studio", "iCloud/Photography/Clients", "Photo Dump Folder/Clients", "Clients/lic3-studio", "Trash"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        savedRoot = PreviewCache.root
        PreviewCache.root = root.appending(path: "Application Support/LightTable/Previews", directoryHint: .isDirectory)
        PreviewCache.forgetKeys()
        SaveNotice.shared.reset()
    }

    override func tearDown() {
        PreviewCache.root = savedRoot
        PreviewCache.forgetKeys()
        SaveNotice.shared.reset()
    }

    private var clientsFolder: URL { root.appending(path: "Clients/lic3-studio", directoryHint: .isDirectory) }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Studio", id: "lic3-studio")
        p.finalsFolder = FolderRef(root.appending(path: "iCloud/Photography/Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Photo Dump Folder"))
        p.clientsFolder = FolderRef(clientsFolder)
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(root.appending(path: "iCloud/Photography/Clients"))
        places.photoDumpClientsFolder = FolderRef(root.appending(path: "Photo Dump Folder/Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func jpeg(_ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.4, green: 0.3, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// One original and one final, with their previews made and listed in the photoshoot's manifest.
    private func photoshoot(_ library: Library) async throws -> (shoot: Photoshoot, original: URL, final: URL) {
        let p = try XCTUnwrap(library.personas.persona("lic3-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let original = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true).appending(path: "2026-11-14/IMG_0001.JPG")
        let final = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true).appending(path: "Rooftops-01.jpg")
        try jpeg(original)
        try jpeg(final)
        for side in PhotoshootSide.allCases {
            let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
            let plan = PreviewCache.plan(side, files: side.listing(of: shoot.record).files, listed: folder, shoot: shoot)
            try PreviewManifest.record(side, plan.entries, shoot: shoot)
            let job = PreviewJob()
            job.start(plan.work, side: side, shoot: shoot, concurrency: 1)
            await job.finished()
            XCTAssertEqual(job.made.count, 1)
        }
        return (shoot, original, final)
    }

    // MARK: Offline thumbnails

    func testAPhotoWhoseDriveIsAwayShowsItsCachedPreviewFoundByItsPath() async throws {
        let library = library()
        let (shoot, original, final) = try await photoshoot(library)
        let byOriginal = CustomerPhoto(key: sha, paths: [original.path], licences: [])
        let byFinal = CustomerPhoto(key: "path:" + final.path, paths: [final.path], licences: [])
        XCTAssertEqual(byOriginal.whereabouts(), .file(original), "online, the file itself")

        // The originals' drive goes away (moved, never deleted), and the Finals folder too.
        let away = root.appending(path: "Away", directoryHint: .isDirectory)
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        try fm.moveItem(atPath: shoot.record.photoDumpPath, toPath: away.appending(path: "Originals").path)
        try fm.moveItem(atPath: shoot.record.finalsPath, toPath: away.appending(path: "Finals").path)
        XCTAssertEqual(byOriginal.whereabouts(), .missing)

        let shoots = library.photoshoots
        let originalPreview = try XCTUnwrap(byOriginal.cachedPreview(in: shoots), "the original's preview, by its path in the Originals folder")
        let finalPreview = try XCTUnwrap(byFinal.cachedPreview(in: shoots), "the final's preview, by its path in the Finals folder")
        XCTAssertTrue(fm.fileExists(atPath: originalPreview.path))
        XCTAssertTrue(fm.fileExists(atPath: finalPreview.path))
        XCTAssertTrue(originalPreview.path.hasPrefix(PreviewCache.root.path), "from LightTable's own cache")
        XCTAssertNotEqual(originalPreview, finalPreview)

        // A path seen before a later one still finds it.
        XCTAssertEqual(CustomerPhoto(key: sha, paths: ["/Elsewhere/IMG_0001.JPG", original.path], licences: []).cachedPreview(in: shoots), originalPreview)
    }

    func testAPlaceholderOnlyWhenNoPreviewIsCachedEither() async throws {
        let library = library()
        let (shoot, _, _) = try await photoshoot(library)
        // In the photoshoot's Originals folder but never previewed, and outside every photoshoot.
        let unlisted = URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: "2026-11-14/IMG_0099.JPG").path
        XCTAssertNil(CustomerPhoto(key: sha, paths: [unlisted], licences: []).cachedPreview(in: library.photoshoots))
        XCTAssertNil(CustomerPhoto(key: sha, paths: ["/Elsewhere/One.jpg"], licences: []).cachedPreview(in: library.photoshoots))
        XCTAssertNil(CustomerPhoto(key: sha, paths: [], licences: []).cachedPreview(in: library.photoshoots))
    }

    func testAnUnmountedDriveIsNamed() {
        let photo = CustomerPhoto(key: sha, paths: ["/Volumes/RAW Workbench/Shoots/IMG_0001.CR3"], licences: [])
        XCTAssertEqual(photo.whereabouts(exists: { _ in false }), .offline(volume: "RAW Workbench"))
        XCTAssertEqual(CustomerPhotoWords.notConnected("RAW Workbench"), "On RAW Workbench, not connected")
        XCTAssertEqual(photo.whereabouts(exists: { $0 == "/Volumes/RAW Workbench" }), .missing, "mounted, but the file is gone")
        XCTAssertEqual(CustomerPhoto(key: sha, paths: ["/Elsewhere/One.jpg"], licences: []).whereabouts(exists: { _ in false }), .missing)
    }

    // MARK: Click-through

    func testALicensedPhotoOpensItsPhotoshoot() async throws {
        let library = library()
        let (shoot, original, final) = try await photoshoot(library)
        XCTAssertEqual(library.opening(photo: original)?.screen, .photoshoot(shoot.id))
        XCTAssertEqual(library.opening(photo: final)?.screen, .photoshoot(shoot.id))
        XCTAssertEqual(library.opening(photo: original)?.scope, .persona("lic3-studio"))
        XCTAssertNil(library.opening(photo: URL(fileURLWithPath: "/Elsewhere/One.jpg")))
    }

    // MARK: Removing a customer

    func testABuyerIsRemovedOnlyOnceNoLicenceNamesIt() async throws {
        let library = library()
        await library.reloadLicences()
        let named = LicenceFile.Buyer(id: "stock", name: "Stock Agency")
        let unnamed = LicenceFile.Buyer(id: "walk-in", name: "Walk In")
        for buyer in [named, unnamed] {
            let saved = await library.changeLicences(.saveBuyer(buyer))
            XCTAssertNil(saved)
        }
        let licence = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: "stock"), type: "Editorial")
        let licensed = await library.changeLicences(.save(licence, photo: LicencePhoto(hash: sha, path: "/Shoots/One.jpg")))
        XCTAssertNil(licensed)
        let before = try Data(contentsOf: LicenceFile.url(in: library.personas.folder))

        let refusal = try XCTUnwrap(library.removalRefusal(buyer: "stock"))
        XCTAssertTrue(refusal.contains("Stock Agency is named by a licence"), refusal)
        let refused = await library.remove(buyer: "stock")
        XCTAssertEqual(refused, refusal)
        XCTAssertEqual(try Data(contentsOf: LicenceFile.url(in: library.personas.folder)), before, "nothing written")

        XCTAssertNil(library.removalRefusal(buyer: "walk-in"))
        let removed = await library.remove(buyer: "walk-in")
        XCTAssertNil(removed)
        XCTAssertEqual(library.licences.buyers.map(\.id), ["stock"])
        XCTAssertEqual(library.licences.photos[sha]?.licences.map(\.id), [licence.id], "its licences untouched")
    }

    func testAClientFolderGoesToTheTrashOnlyOnceNothingNamesIt() async throws {
        let library = library()
        await library.reloadLicences()
        let anna = try library.createClient(Client(id: "anna", name: "Anna"), persona: "lic3-studio", in: clientsFolder)
        let folder = try XCTUnwrap(anna.folder)
        let trash = root.appending(path: "Trash", directoryHint: .isDirectory)
        var trashed: [URL] = []
        let toTrash = { (url: URL) throws -> URL? in
            let target = trash.appending(path: url.lastPathComponent)
            try self.fm.moveItem(at: url, to: target)
            trashed.append(url)
            return target
        }

        // Named by a licence: refused, the folder stays.
        let licence = Licence(customer: LicenceCustomer(kind: LicenceCustomer.client, id: "anna"), type: "Print")
        let photo = LicencePhoto(hash: sha, path: "/Shoots/One.jpg")
        let licensed = await library.changeLicences(.save(licence, photo: photo))
        XCTAssertNil(licensed)
        let byLicence = try XCTUnwrap(library.remove(client: anna, trash: toTrash))
        XCTAssertTrue(byLicence.contains("Anna is named by a licence"), byLicence)
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
        let unlicensed = await library.changeLicences(.remove(licenceID: licence.id, photo: photo))
        XCTAssertNil(unlicensed)

        // Named by a gallery of its persona: refused too.
        let galleryFolder = root.appending(path: "iCloud/Photography/Studio/Anna Finals", directoryHint: .isDirectory)
        try jpeg(galleryFolder.appending(path: "One.jpg"))
        let gallery = library.add(galleryFolder, persona: "lic3-studio")
        gallery.client = Client(id: "anna", name: "Anna")
        let byGallery = try XCTUnwrap(library.removalRefusal(client: anna))
        XCTAssertTrue(byGallery.contains("a gallery"), byGallery)
        XCTAssertNotNil(library.remove(client: anna, trash: toTrash))
        XCTAssertTrue(trashed.isEmpty)
        gallery.client = nil

        // Named by nothing: the folder goes to the Trash (here the test's own), never deleted, and the client is gone.
        XCTAssertTrue(library.removalConsequence(client: anna).contains("goes to the Trash"))
        XCTAssertNil(library.remove(client: anna, trash: toTrash))
        XCTAssertEqual(trashed, [folder])
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertTrue(fm.fileExists(atPath: trash.appending(path: folder.lastPathComponent).appending(path: ClientStore.recordURL(in: folder).lastPathComponent).path))
        XCTAssertNil(library.client("anna", in: .persona("lic3-studio")))
    }
}
