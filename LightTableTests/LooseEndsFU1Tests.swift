//
//  LooseEndsFU1Tests.swift
//  LightTableTests
//
//  Slice FU1, from the caller's side: a licensed photo (or a search hit) opens its photoshoot
//  at that photo, on the side it is on, and the photoshoot's screen takes that once; a customer made inside the
//  licence sheet with "Royalty-free placements exclude free sites" on is held to it before it is saved, and keeps it.
//  Everything in a temporary folder of the test's own; nothing is deleted, and the real Application Support is never
//  opened.
//

import LightTableKit
import XCTest

@MainActor
final class LooseEndsFU1Tests: XCTestCase {
    private var root: URL!
    private var savedRoot: URL!
    private let fm = FileManager.default
    private let sha = "9f2c4e1a0b7d3c5e8f6a1b2c3d4e5f60718293a4b5c6d7e8f9a0b1c2d3e4f5a6"

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFU1-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["iCloud/Photography/Studio", "iCloud/Photography/Clients", "Photo Dump Folder/Clients", "Clients/fu1-studio"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        savedRoot = PreviewCache.root
        PreviewCache.root = root.appending(path: "Application Support/LightTable/Previews", directoryHint: .isDirectory)
        PreviewCache.forgetKeys()
    }

    override func tearDown() {
        PreviewCache.root = savedRoot
        PreviewCache.forgetKeys()
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Studio", id: "fu1-studio")
        p.finalsFolder = FolderRef(root.appending(path: "iCloud/Photography/Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Photo Dump Folder"))
        p.clientsFolder = FolderRef(root.appending(path: "Clients/fu1-studio"))
        registry.update(p)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        places.finalsClientsFolder = FolderRef(root.appending(path: "iCloud/Photography/Clients"))
        places.photoDumpClientsFolder = FolderRef(root.appending(path: "Photo Dump Folder/Clients"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    private func photoshoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fu1-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    // MARK: Open at a photo

    func testALicensedPhotoOpensItsPhotoshootAtThatPhotoOnItsSide() throws {
        let library = library()
        let shoot = try photoshoot(library)
        let original = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true).appending(path: "2026-11-14/IMG_0001.JPG")
        let final = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true).appending(path: "IMG_0001.jpg")

        XCTAssertEqual(library.opening(photo: original)?.reveal, PhotoReveal(shoot: shoot.id, side: .originals, key: "2026-11-14/IMG_0001.JPG"))
        XCTAssertEqual(library.opening(photo: final)?.reveal, PhotoReveal(shoot: shoot.id, side: .finals, key: "IMG_0001.jpg"))
        // A search hit (a final) opens the same way.
        XCTAssertEqual(library.opening(final: final)?.reveal, PhotoReveal(shoot: shoot.id, side: .finals, key: "IMG_0001.jpg"))
        XCTAssertNil(library.opening(photo: URL(fileURLWithPath: "/Elsewhere/One.jpg")))
    }

    func testGoingThereHandsThePhotoToThatPhotoshootsScreenOnce() throws {
        let library = library()
        let shoot = try photoshoot(library)
        let navigator = Navigator(start: .clients, scope: .persona("fu1-studio"))
        let final = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true).appending(path: "IMG_0002.jpg")
        let place = try XCTUnwrap(library.opening(photo: final))

        library.go(to: place, with: navigator)
        XCTAssertEqual(navigator.current, .photoshoot(shoot.id))
        XCTAssertEqual(navigator.scope, .persona("fu1-studio"))
        XCTAssertNil(library.takeReveal(for: root.appending(path: "Another Shoot", directoryHint: .isDirectory)), "another photoshoot's screen leaves it")
        XCTAssertEqual(library.takeReveal(for: shoot.id), PhotoReveal(shoot: shoot.id, side: .finals, key: "IMG_0002.jpg"))
        XCTAssertNil(library.takeReveal(for: shoot.id), "taken once")

        // Back on the customer page, a photo outside any photoshoot clears what was waiting.
        library.go(to: (.clients, .persona("fu1-studio"), nil), with: navigator)
        XCTAssertNil(library.reveal)
    }

    // MARK: New Customer in the licence sheet

    func testANewAgencyMadeInTheLicenceSheetIsHeldToTheFreeSitesRule() async throws {
        let library = library()
        await library.reloadLicences()
        let pexels = LicenceFile.Buyer(id: "pexels-site", name: "Pexels", category: .freeSite)
        let savedPexels = await library.changeLicences(.saveBuyer(pexels)); XCTAssertNil(savedPexels)
        let photo = LicencePhoto(hash: sha, path: "/Shoots/Shoot/Finals/Shot One.JPG")
        var free = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: pexels.id))
        free.type = "Free/CC License"
        var context = Exclusivity.Photo(channels: [], licensed: Exclusivity.Licensed(freeSites: [free.customer]), list: SalesChannel.examples)
        let savedFree = await library.changeLicences(.save(free, photo: photo), exclusivity: context); XCTAssertNil(savedFree)

        // As the sheet sends it: the new customer, its switch on, and a royalty-free licence to it.
        var made = LicenceFile.Buyer(name: "Lens Agency", category: .agency)
        made.rfExcludesFreeSites = true
        let customer = LicenceCustomer(kind: LicenceCustomer.buyer, id: made.id)
        var placed = Licence(customer: customer)
        placed.type = "Royalty-free"
        context.licensed = Exclusivity.Licensed(licences: library.licences.licences(for: photo),
                                                names: [customer: made.name, free.customer: "Pexels"], freeSites: [free.customer])
        context.licensed.include(newBuyer: made, as: customer)
        XCTAssertEqual(Exclusivity.blocker(for: .licence(placed), in: context),
                       "This photo is released free on Pexels, which never ends, so it can't be placed royalty-free with Lens Agency. A rights-managed licence to Lens Agency is still possible.")

        // Its switch off, it is not held to it.
        made.rfExcludesFreeSites = false
        context.licensed.rfExcludesFreeSites = []
        context.licensed.include(newBuyer: made, as: customer)
        XCTAssertNil(Exclusivity.blocker(for: .licence(placed), in: context))

        // Saved with the switch on, licences.json keeps it.
        made.rfExcludesFreeSites = true
        let savedMade = await library.changeLicences(.saveBuyer(made)); XCTAssertNil(savedMade)
        XCTAssertEqual(library.licences.buyer(made.id)?.rfExcludesFreeSites, true)
        XCTAssertEqual(library.customers(in: .unassigned).first { $0.name == "Lens Agency" }?.rfExcludesFreeSites, true)
    }
}
