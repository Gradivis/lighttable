//
//  NoOverwriteBTests.swift
//  LightTableTests
//
//  No-overwrite B: nothing is ever overwritten. Add an Existing Photoshoot lists a gallery.json already in Finals as it
//  is (no persona given to it, no merged save), and Create refuses a folder already there, leaving its files as they
//  are. Every folder is a fake one in a temporary folder, left in place (tests never delete anything).
//

import XCTest

@MainActor
final class NoOverwriteBTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableNoOverwriteB-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        registry.add(name: "Fixture Studio", id: "fx-studio")
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    /// A photoshoot folder with a Finals folder holding one photo and `sidecar` as its gallery.json.
    private func shoot(_ name: String, sidecar: Data) throws -> URL {
        let folder = root.appending(path: "Photography/\(name)", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: "Shoot-01.jpg"))
        try sidecar.write(to: finals.appending(path: "gallery.json"))
        return folder
    }

    func testRegisteringKeepsAGalleryJsonAlreadyThereByteForByte() async throws {
        let sidecars = [
            "no persona": #"{ "version":1,  "name" : "By hand", "laterKey": {"nested": [1, 2]}, "zz_unknown": "kept" }"#,
            "another persona": #"{"persona": "other-studio",   "name": "Theirs", "contract_version": 1, "futureField": true}"#,
        ]
        let library = library()
        for (name, text) in sidecars {
            let bytes = Data((text + "\n\t").utf8)
            let folder = try shoot(name, sidecar: bytes)
            let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
            let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
            let plan = ExistingPhotoshootPlan.make(folder: folder, name: name, kind: .portfolio, persona: persona, client: nil,
                                                   originals: nil, finals: finals, addGallery: true,
                                                   listed: library.isListedPhotoshoot(folder))
            XCTAssertTrue(plan.keepsGallerySidecar, name)
            XCTAssertEqual(plan.writes.map(\.path), [folder.appending(path: "photoshoot.json").path], name)

            let (_, gallery) = try library.addExistingPhotoshoot(plan)
            // Past the gallery's save delay, so a change waiting to be saved would have reached the file.
            try await Task.sleep(for: .milliseconds(900))

            XCTAssertEqual(try Data(contentsOf: finals.appending(path: "gallery.json")), bytes, "\(name): gallery.json byte for byte")
            XCTAssertEqual(gallery?.folder.standardizedFileURL.path, finals.standardizedFileURL.path, name)
            XCTAssertTrue(library.galleries.contains { $0.folder.standardizedFileURL.path == finals.standardizedFileURL.path }, "\(name): listed")
            XCTAssertTrue(fm.fileExists(atPath: folder.appending(path: "photoshoot.json").path), "\(name): photoshoot.json written")
        }
    }

    func testCreateOverAFolderAlreadyThereIsRefusedAndItsFilesAreUnchanged() throws {
        let icloud = root.appending(path: "iCloud/Photography/Fixture Studio", directoryHint: .isDirectory)
        let dump = root.appending(path: "Photo Dump Folder", directoryHint: .isDirectory)
        let existing = icloud.appending(path: "Headshots", directoryHint: .isDirectory)
        try fm.createDirectory(at: existing.appending(path: "Finals"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dump, withIntermediateDirectories: true)
        let files: [String: Data] = [
            "notes.txt": Data("Already here, by hand.\n".utf8),
            "Finals/gallery.json": Data(#"{"persona":"someone-else","odd":[true]}"#.utf8),
            "Finals/Headshots-01.jpg": Data([0xFF, 0xD8, 0x00, 0x7F, 0xFF, 0xD9]),
        ]
        for (path, bytes) in files { try bytes.write(to: existing.appending(path: path)) }
        var persona = Persona(id: "fx-studio", name: "Fixture Studio")
        persona.finalsFolder = FolderRef(icloud)
        persona.photoDumpFolder = FolderRef(dump)
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        let plan = PhotoshootPlan.make(name: "Headshots", kind: .portfolio, persona: persona, client: nil, places: places)

        XCTAssertThrowsError(try PhotoshootMaker.create(plan))

        for (path, bytes) in files {
            XCTAssertEqual(try Data(contentsOf: existing.appending(path: path)), bytes, path)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: existing.path).sorted(), ["Finals", "notes.txt"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: existing.appending(path: "Finals").path).sorted(),
                       ["Headshots-01.jpg", "gallery.json"])
        XCTAssertFalse(fm.fileExists(atPath: dump.appending(path: "Headshots").path), "nothing else was made")
    }
}
