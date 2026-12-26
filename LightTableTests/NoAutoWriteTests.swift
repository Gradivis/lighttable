//
//  NoAutoWriteTests.swift
//  LightTableTests
//
//  No automatic writes into gallery.json: launch, a scan, an old persona key, Open or drop from a persona's Home,
//  Re-point and a client edit leave it byte for byte as it is. A user's own change still saves, writing only the keys
//  it changed into the file as it is (unknown keys kept), with one untouched copy kept beside it the first time.
//  Every folder is a fake one in a temporary folder, left in place (tests never delete anything).
//

import XCTest

@MainActor
final class NoAutoWriteTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableNoAutoWrite-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        registry.add(name: "Fixture Studio", id: "fx-studio")
        let places = StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)"))
        return Library(persist: false, showDemo: false, personas: registry, places: places)
    }

    /// A Finals folder holding `photos` and `sidecar` as its gallery.json, written as given.
    private func finals(_ name: String, sidecar: String, photos: [String] = ["Shoot-01.jpg", "Shoot-02.jpg"]) throws -> (URL, Data) {
        let finals = root.appending(path: "Photography/\(name)/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        for photo in photos { try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: photo)) }
        let bytes = Data((sidecar + "\n\t").utf8)
        try bytes.write(to: finals.appending(path: Gallery.sidecarName))
        return (finals, bytes)
    }

    private func bytes(_ finals: URL) throws -> Data { try Data(contentsOf: finals.appending(path: Gallery.sidecarName)) }
    private func json(_ finals: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: bytes(finals)) as? [String: Any])
    }
    private func gallery(_ finals: URL, in library: Library) throws -> Gallery {
        try XCTUnwrap(library.galleries.first { Library.pathKey($0.folder) == Library.pathKey(finals) })
    }
    /// Past the gallery's 400 ms save delay, so a change waiting to be saved would have reached the file.
    private func pastSaveDelay() async throws { try await Task.sleep(for: .milliseconds(900)) }
    private func backups(_ finals: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: finals.path)) ?? []).filter { $0.hasSuffix(".bak") }
    }

    // MARK: Nothing automatic writes

    func testLaunchLeavesAVersionedGalleryJsonWithNoIDByteForByte() async throws {
        let (finals, before) = try finals("Launch", sidecar: #"{ "contract_version": 1,  "name" : "By hand", "zz_unknown": [1, {"a": null}] }"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(finals), before, "gallery.json byte for byte")
        XCTAssertEqual(backups(finals), [], "no .bak made")
        XCTAssertNil(try gallery(finals, in: library).galleryID, "the id waits for the first user save")
    }

    func testLaunchWithAnOldPersonaKeyKeepsTheFileAndListsUnderTheNewKey() async throws {
        let library = library()
        let new = try XCTUnwrap(library.personas.changeID("fx-studio", to: "fx-renamed"))
        let (finals, before) = try finals("Alias", sidecar: #"{"contract_version":1,"id":"abc-1","persona":"fx-studio","name":"Old key"}"#)
        await library.launch(galleries: [finals], photoshoots: [])
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(finals), before, "gallery.json byte for byte")
        let g = try gallery(finals, in: library)
        XCTAssertEqual(g.persona, "fx-studio", "the old key is kept in memory as on disk")
        XCTAssertEqual(library.scope(of: g), .persona(new), "listed under the new key")
        XCTAssertEqual(library.shownPersona(of: g), new, "the Settings picker shows the new key")
    }

    func testRefreshAfterAFinalsPhotoComesAndGoesKeepsTheFile() async throws {
        let (finals, before) = try finals("Scan", sidecar: #"{"contract_version":1,"id":"abc-2","order":["Shoot-02.jpg","Shoot-01.jpg"]}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        XCTAssertEqual(g.photos.map(\.id), ["Shoot-02.jpg", "Shoot-01.jpg"])

        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: "Shoot-03.jpg"))
        await g.refresh()
        XCTAssertEqual(g.photos.count, 3, "the new photo is shown")
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(finals), before, "after a photo came")

        let aside = root.appending(path: "Aside", directoryHint: .isDirectory)
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        try fm.moveItem(at: finals.appending(path: "Shoot-01.jpg"), to: aside.appending(path: "Shoot-01.jpg"))
        await g.refresh()
        XCTAssertEqual(g.photos.map(\.id), ["Shoot-02.jpg", "Shoot-03.jpg"], "the moved-out photo is gone")
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(finals), before, "after a photo went")
        XCTAssertEqual(backups(finals), [])
    }

    /// Open (pickAndAdd) and drop both add with `keepingExistingSidecar: true`; the panel can't run here, so the drop's
    /// list call and the single add Open makes are both used.
    func testOpenAndDropFromAPersonaHomeKeepTheFileWithAndWithoutAPersona() async throws {
        let library = library()
        let (none, noneBefore) = try finals("Dropped none", sidecar: #"{"name": "No persona", "laterKey": true}"#)
        let (other, otherBefore) = try finals("Dropped other", sidecar: #"{"contract_version":1,"persona":"someone-else"}"#)
        let (opened, openedBefore) = try finals("Opened none", sidecar: #"{"contract_version":1,"name":"Opened"}"#)

        XCTAssertNotNil(library.add([none, other], persona: "fx-studio"))
        _ = library.add(opened, persona: "fx-studio", keepingExistingSidecar: true)
        try await pastSaveDelay()

        XCTAssertEqual(try bytes(none), noneBefore, "dropped, no persona: byte for byte")
        XCTAssertEqual(try bytes(other), otherBefore, "dropped, another persona: byte for byte")
        XCTAssertEqual(try bytes(opened), openedBefore, "opened: byte for byte")
        XCTAssertEqual(backups(none) + backups(other) + backups(opened), [])
        XCTAssertEqual(library.scope(of: try gallery(none, in: library)), .persona("fx-studio"), "listed under the Home's persona, app-side")
        XCTAssertEqual(library.scope(of: try gallery(opened, in: library)), .persona("fx-studio"))
        XCTAssertEqual(try gallery(other, in: library).persona, "someone-else", "its own persona kept")
        XCTAssertNil(library.places.galleryPersona[Library.pathKey(other)])
    }

    func testAnAppSidePersonaFollowsAKeyRename() async throws {
        let library = library()
        let (dropped, before) = try finals("Dropped then renamed", sidecar: #"{"name":"No persona"}"#)
        _ = library.add([dropped], persona: "fx-studio")
        let new = try XCTUnwrap(library.personas.changeID("fx-studio", to: "fx-renamed"))
        let g = try gallery(dropped, in: library)
        XCTAssertEqual(library.shownPersona(of: g), new, "the picker shows the persona, not \"(no such persona)\"")
        XCTAssertEqual(library.scope(of: g), .persona(new))
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(dropped), before)
    }

    func testArtemisIsToldThePersonaTheGalleryIsListedUnder() async throws {
        let library = library()
        let new = try XCTUnwrap(library.personas.changeID("fx-studio", to: "fx-renamed"))
        let (finals, _) = try finals("Assistant persona", sidecar: #"{"contract_version":1,"id":"abc-46","persona":"fx-studio"}"#)
        await library.launch(galleries: [finals], photoshoots: [])
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas),
                                 switches: ArtemisSwitches(values: ArtemisSwitches.Values()), underSheet: { false })
        guard case .object(let summary) = tools.summary(try gallery(finals, in: library)) else { return XCTFail("not an object") }
        XCTAssertEqual(summary["persona"], .string(new), "the resolved key, as LightTable lists it")
    }

    func testRepointWithAnOldPersonaKeyKeepsTheFile() async throws {
        let library = library()
        let new = try XCTUnwrap(library.personas.changeID("fx-studio", to: "fx-renamed"))
        let (finals, before) = try finals("Repoint", sidecar: #"{"contract_version":1,"id":"abc-3","persona":"fx-studio"}"#)
        await library.launch(galleries: [finals], photoshoots: [])
        let moved = root.appending(path: "Moved", directoryHint: .isDirectory)
        try fm.moveItem(at: finals.deletingLastPathComponent(), to: moved)
        let newFinals = moved.appending(path: "Finals", directoryHint: .isDirectory)
        let check = await library.repointCheck(Registration(kind: .gallery, path: Library.pathKey(finals), state: .dead), to: newFinals)
        XCTAssertNil(check.problem)
        XCTAssertNil(library.repoint(check))
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(newFinals), before, "gallery.json byte for byte")
        XCTAssertEqual(library.scope(of: try gallery(newFinals, in: library)), .persona(new))
    }

    func testAClientEditLeavesItsGalleriesAndTheyShowTheNewClient() async throws {
        let library = library()
        var studio = try XCTUnwrap(library.personas.persona("fx-studio"))
        studio.clientsFolder = FolderRef(root.appending(path: "Clients"))
        library.personas.update(studio)
        let folder = root.appending(path: "Clients/anna", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var anna = Client(id: "anna", name: "Anna", email: "anna@example.com")
        anna.folder = folder
        anna.persona = "fx-studio"
        try ClientStore.write(anna)
        let sidecar = #"{"contract_version":1,"id":"abc-4","persona":"fx-studio","client":{"id":"anna","name":"Anna","email":"anna@example.com"}}"#
        let (one, oneBefore) = try finals("Client one", sidecar: sidecar)
        let (two, twoBefore) = try finals("Client two", sidecar: sidecar.replacingOccurrences(of: "abc-4", with: "abc-5"))
        await library.launch(galleries: [one, two], photoshoots: [])

        anna.name = "Anna Ferreira"
        anna.email = "a.ferreira@example.com"
        library.update(anna, in: .persona("fx-studio"))
        try await pastSaveDelay()

        XCTAssertEqual(try bytes(one), oneBefore, "gallery one byte for byte")
        XCTAssertEqual(try bytes(two), twoBefore, "gallery two byte for byte")
        XCTAssertEqual(try gallery(one, in: library).client?.name, "Anna Ferreira", "shown from client.json")
        XCTAssertEqual(try gallery(two, in: library).client?.email, "a.ferreira@example.com")
        XCTAssertEqual(ClientStore.read(folder: folder)?.name, "Anna Ferreira", "client.json has the edit")

        // A later rating on one of them writes only its photos, not the client.
        let g = try gallery(one, in: library)
        g.setRating(2, for: [try XCTUnwrap(g.photos.first).id])
        try await pastSaveDelay()
        XCTAssertEqual((try json(one)["client"] as? [String: Any])?["name"] as? String, "Anna", "the gallery's copy is left as it was")
    }

    // MARK: Review fixes

    func testAFolderlessClientEditIsSavedIntoItsGalleriesAndSurvivesAReload() async throws {
        let sidecar = #"{"contract_version":1,"id":"abc-11","client":{"id":"bob","name":"Bob","notes":"Prefers mornings","zz":"keep"}}"#
        let (one, oneBefore) = try finals("Bob one", sidecar: sidecar)
        let (two, _) = try finals("Bob two", sidecar: sidecar.replacingOccurrences(of: "abc-11", with: "abc-12"))
        let (other, otherBefore) = try finals("Not Bob", sidecar: #"{"contract_version":1,"id":"abc-13","client":{"id":"carol","name":"Carol"}}"#)
        let library = library()
        await library.launch(galleries: [one, two, other], photoshoots: [])

        library.update(Client(id: "bob", name: "Bob Smith", notes: "Prefers mornings"), in: .unassigned)
        try await pastSaveDelay()

        XCTAssertNotEqual(try bytes(one), oneBefore, "the edit is saved")
        for finals in [one, two] {
            let client = try XCTUnwrap(try json(finals)["client"] as? [String: Any])
            XCTAssertEqual(client["name"] as? String, "Bob Smith")
            XCTAssertEqual(client["notes"] as? String, "Prefers mornings")
            XCTAssertEqual(client["zz"] as? String, "keep", "the client's unknown key kept")
        }
        XCTAssertEqual(try bytes(other), otherBefore, "a gallery of another client is untouched")

        let reloaded = self.library()
        await reloaded.launch(galleries: [one, two], photoshoots: [])
        XCTAssertEqual(try gallery(one, in: reloaded).client?.name, "Bob Smith", "survives a reload")
        XCTAssertEqual(try gallery(two, in: reloaded).client?.name, "Bob Smith")
    }

    func testAnotherMacsChangeToAnotherPhotoAndAnotherSwitchSurvivesAUserSave() async throws {
        let (finals, _) = try finals("Two Macs", sidecar: #"{"contract_version":1,"id":"abc-14","photos":{"Shoot-02.jpg":{"rating":1}},"downloads":{"web":true,"full":false,"master":"none"}}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)

        // Another Mac, after this one read the file: a rating on another photo and the other download switch.
        let theirs = #"{"contract_version":1,"id":"abc-14","photos":{"Shoot-02.jpg":{"rating":5}},"downloads":{"web":true,"full":true,"master":"none"}}"#
        try Data(theirs.utf8).write(to: finals.appending(path: Gallery.sidecarName))

        g.setRating(3, for: ["Shoot-01.jpg"])
        g.downloads = DownloadLevel(web: false, full: false)
        try await pastSaveDelay()

        let out = try json(finals)
        let photos = try XCTUnwrap(out["photos"] as? [String: Any])
        XCTAssertEqual((photos["Shoot-01.jpg"] as? [String: Any])?["rating"] as? Int, 3, "this Mac's rating")
        XCTAssertEqual((photos["Shoot-02.jpg"] as? [String: Any])?["rating"] as? Int, 5, "the other Mac's rating survives")
        let downloads = try XCTUnwrap(out["downloads"] as? [String: Any])
        XCTAssertEqual(downloads["web"] as? Bool, false, "this Mac's switch")
        XCTAssertEqual(downloads["full"] as? Bool, true, "the other Mac's switch survives")
    }

    func testAFolderlessClientEditStaysInItsOwnPersona() async throws {
        let library = library()
        library.personas.add(name: "Other Studio", id: "fx-other")
        let (mine, _) = try finals("Anna here", sidecar: #"{"contract_version":1,"id":"abc-30","persona":"fx-studio","client":{"id":"anna","name":"Anna"}}"#)
        let (theirs, theirsBefore) = try finals("Anna there", sidecar: #"{"contract_version":1,"id":"abc-31","persona":"fx-other","client":{"id":"anna","name":"Anna"}}"#)
        await library.launch(galleries: [mine, theirs], photoshoots: [])
        library.update(Client(id: "anna", name: "Anna Ferreira"), in: .persona("fx-studio"))
        try await pastSaveDelay()
        XCTAssertEqual((try json(mine)["client"] as? [String: Any])?["name"] as? String, "Anna Ferreira")
        XCTAssertEqual(try bytes(theirs), theirsBefore, "another persona's Anna is another client: untouched")
        XCTAssertEqual(try gallery(theirs, in: library).client?.name, "Anna")
    }

    func testAnEditOfAClientWithAFolderIsNotShownOnAnotherPersonasSameNamedClient() async throws {
        let library = library()
        library.personas.add(name: "Other Studio", id: "fx-other")
        var studio = try XCTUnwrap(library.personas.persona("fx-studio"))
        studio.clientsFolder = FolderRef(root.appending(path: "Clients"))
        library.personas.update(studio)
        let folder = root.appending(path: "Clients/anna", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var anna = Client(id: "anna", name: "Anna", email: "anna@example.com")
        anna.folder = folder
        anna.persona = "fx-studio"
        try ClientStore.write(anna)
        let (theirs, theirsBefore) = try finals("Other Anna", sidecar: #"{"contract_version":1,"id":"abc-43","persona":"fx-other","client":{"id":"anna","name":"Anna B","email":"b@example.org"}}"#)
        await library.launch(galleries: [theirs], photoshoots: [])

        anna.name = "Anna Ferreira"
        library.update(anna, in: .persona("fx-studio"))
        try await pastSaveDelay()
        let g = try gallery(theirs, in: library)
        XCTAssertEqual(g.client?.name, "Anna B", "another persona's Anna keeps her own details")
        XCTAssertEqual(g.client?.email, "b@example.org")
        XCTAssertEqual(try bytes(theirs), theirsBefore)
    }

    /// Loads `sidecar`, lets "another Mac" write `theirs`, runs `edit` here, and returns what is on disk after the save.
    private func twoMacs(_ name: String, sidecar: String, theirs: String, photos: [String] = ["Shoot-01.jpg", "Shoot-02.jpg"],
                         edit: (Gallery) -> Void) async throws -> [String: Any] {
        let (finals, _) = try finals(name, sidecar: sidecar, photos: photos)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        try Data(theirs.utf8).write(to: finals.appending(path: Gallery.sidecarName))
        edit(g)
        try await pastSaveDelay()
        return try json(finals)
    }

    private func entry(_ out: [String: Any], _ photo: String) -> [String: Any]? { (out["photos"] as? [String: Any])?[photo] as? [String: Any] }

    func testWithNoPhotosKeyAtLoadAnotherMacsRatingsSurviveThisMacsFirstRating() async throws {
        let others = (2...11).map { "Shoot-\($0).jpg" }
        let theirs = #"{"contract_version":1,"id":"abc-20","photos":{"# + others.map { #""\#($0)":{"rating":4}"# }.joined(separator: ",") + "}}"
        let out = try await twoMacs("Two Macs A", sidecar: #"{"contract_version":1,"id":"abc-20"}"#, theirs: theirs,
                                    photos: ["Shoot-01.jpg"] + others) { $0.setRating(2, for: ["Shoot-01.jpg"]) }
        XCTAssertEqual(entry(out, "Shoot-01.jpg")?["rating"] as? Int, 2, "this Mac's rating")
        for photo in others { XCTAssertEqual(entry(out, photo)?["rating"] as? Int, 4, "\(photo): the other Mac's rating survives") }
    }

    func testClearingThisMacsOnlyRatingKeepsAnotherMacsRatings() async throws {
        let out = try await twoMacs("Two Macs B", sidecar: #"{"contract_version":1,"id":"abc-21","photos":{"Shoot-01.jpg":{"rating":3}}}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-21","photos":{"Shoot-01.jpg":{"rating":3},"Shoot-02.jpg":{"rating":5}}}"#) {
            $0.setRating(0, for: ["Shoot-01.jpg"])
        }
        XCTAssertNil(entry(out, "Shoot-01.jpg"), "this Mac's cleared rating, and its empty entry, are gone")
        XCTAssertEqual(entry(out, "Shoot-02.jpg")?["rating"] as? Int, 5, "the other Mac's rating survives")
    }

    func testAnotherMacsFlagSurvivesThisMacsFirstRatingOfTheSamePhoto() async throws {
        let out = try await twoMacs("Two Macs C", sidecar: #"{"contract_version":1,"id":"abc-22"}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-22","photos":{"Shoot-01.jpg":{"flag":"reject"}}}"#) {
            $0.setRating(1, for: ["Shoot-01.jpg"])
        }
        XCTAssertEqual(entry(out, "Shoot-01.jpg")?["rating"] as? Int, 1)
        XCTAssertEqual(entry(out, "Shoot-01.jpg")?["flag"] as? String, "reject", "the other Mac's flag survives")
    }

    func testRatingsAnotherMacClearedStayClearedWhenThisMacRatesAnotherPhoto() async throws {
        let out = try await twoMacs("Two Macs deleted level",
                                    sidecar: #"{"contract_version":1,"id":"abc-40","photos":{"a.jpg":{"rating":3},"b.jpg":{"rating":2}}}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-40"}"#, photos: ["a.jpg", "b.jpg", "c.jpg"]) {
            $0.setRating(1, for: ["c.jpg"])
        }
        XCTAssertEqual(entry(out, "c.jpg")?["rating"] as? Int, 1)
        XCTAssertNil(entry(out, "a.jpg"), "the other Mac's cleared rating does not come back")
        XCTAssertNil(entry(out, "b.jpg"))
    }

    func testAnEntryAnotherMacRemovedGetsOnlyThisMacsNewFlag() async throws {
        let out = try await twoMacs("Two Macs deleted entry",
                                    sidecar: #"{"contract_version":1,"id":"abc-41","photos":{"a.jpg":{"rating":3},"b.jpg":{"rating":4}}}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-41","photos":{"b.jpg":{"rating":4}}}"#, photos: ["a.jpg", "b.jpg"]) {
            $0.setFlag(.pick, for: ["a.jpg"])
        }
        XCTAssertEqual(entry(out, "a.jpg")?["flag"] as? String, "pick", "this Mac's flag")
        XCTAssertNil(entry(out, "a.jpg")?["rating"], "the rating the other Mac cleared does not come back")
        XCTAssertEqual(entry(out, "b.jpg")?["rating"] as? Int, 4)
    }

    func testProfilesAnotherMacRemovedStayRemovedWhenThisMacAddsOne() async throws {
        let out = try await twoMacs("Two Macs profiles gone",
                                    sidecar: #"{"contract_version":1,"id":"abc-42","profiles":[{"id":"p1","name":"Anna"},{"id":"p2","name":"Ben"}]}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-42"}"#) {
            $0.profiles.append(Profile(id: "p3", name: "Cleo"))
        }
        let profiles = try XCTUnwrap(out["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.map { $0["id"] as? String }, ["p3"], "only this Mac's new profile; the removed ones stay removed")
        XCTAssertEqual(profiles.first?["name"] as? String, "Cleo")
    }

    func testAnEditOfTheEarlierClientIsNotLaidOverTheClientAnotherMacChose() async throws {
        let (finals, _) = try finals("Two Macs client", sidecar: #"{"contract_version":1,"id":"abc-50","client":{"id":"anna","name":"Anna"}}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        let theirs = Data(#"{"contract_version":1,"id":"abc-50","client":{"id":"bob","name":"Bob"}}"#.utf8)
        try theirs.write(to: finals.appending(path: Gallery.sidecarName))
        library.update(Client(id: "anna", name: "Anna", email: "anna@new.example"), in: .unassigned)
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(finals), theirs, "never two clients in one record")
        XCTAssertEqual(g.client?.id, "bob", "the gallery now shows the client the file names")
        XCTAssertEqual(g.client?.email, "")
        XCTAssertTrue(g.saveProblem?.contains("Another Mac changed this gallery's client") == true, "said, not silent")
    }

    /// Loads a gallery with client Anna, lets "another Mac" write `theirs`, edits Anna's email here.
    private func editAnnaAfter(_ name: String, theirs: String) async throws -> (Gallery, Data, Data) {
        let (finals, _) = try finals(name, sidecar: #"{"contract_version":1,"id":"abc-60","client":{"id":"anna","name":"Anna"}}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        let data = Data(theirs.utf8)
        try data.write(to: finals.appending(path: Gallery.sidecarName))
        library.update(Client(id: "anna", name: "Anna", email: "anna@new.example"), in: .unassigned)
        try await pastSaveDelay()
        return (g, data, try bytes(finals))
    }

    func testAnEditOfAClientAnotherMacRemovedDoesNotPutItBack() async throws {
        let (g, theirs, after) = try await editAnnaAfter("Client removed", theirs: #"{"contract_version":1,"id":"abc-60"}"#)
        XCTAssertEqual(after, theirs, "the client stays removed")
        XCTAssertNil(g.client, "the gallery shows no client, as the file says")
        XCTAssertEqual(g.saveProblem, Gallery.removedClientProblem)
    }

    func testAnEditIsNotLaidOverAClientObjectWithNoID() async throws {
        let (g, theirs, after) = try await editAnnaAfter("Client no id", theirs: #"{"contract_version":1,"id":"abc-60","client":{"name":"Someone"}}"#)
        XCTAssertEqual(after, theirs, "never a mixed record")
        XCTAssertEqual(g.client?.name, "Someone")
        XCTAssertEqual(g.saveProblem, Gallery.otherClientProblem)
    }

    func testAnEditIsNotLaidOverAPlainNameClient() async throws {
        let (g, theirs, after) = try await editAnnaAfter("Client string", theirs: #"{"contract_version":1,"id":"abc-60","client":"Anna Plain"}"#)
        XCTAssertEqual(after, theirs)
        XCTAssertEqual(g.client?.name, "Anna Plain")
        XCTAssertEqual(g.saveProblem, Gallery.otherClientProblem)
    }

    func testAnEditOfAProfileAnotherMacRemovedIsNotAddedBack() async throws {
        let (finals, _) = try finals("Two Macs revoked", sidecar: #"{"contract_version":1,"id":"abc-51","profiles":[{"id":"p1","name":"Anna"},{"id":"p2","name":"Ben"}]}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        try Data(#"{"contract_version":1,"id":"abc-51","profiles":[{"id":"p1","name":"Anna"}]}"#.utf8).write(to: finals.appending(path: Gallery.sidecarName))
        g.profiles[1].name = "Ben B"
        try await pastSaveDelay()
        let profiles = try XCTUnwrap(try json(finals)["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.map { $0["id"] as? String }, ["p1"], "the revoked profile stays revoked")
        XCTAssertEqual(g.profiles.map(\.id), ["p1"])
        XCTAssertTrue(g.saveProblem?.contains("Another Mac removed a profile") == true, "said, not silent")
    }

    func testClearingAProfilesOwnDownloadsKeepsAnUnknownKeyAndReadsAsUnset() async throws {
        let (finals, _) = try finals("Profile downloads", sidecar: #"{"contract_version":1,"id":"abc-52","profiles":[{"id":"p1","name":"Anna","downloads":{"web":true,"full":true,"zz_later":"kept"}}]}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        XCTAssertNotNil(g.profiles.first?.downloads)
        g.profiles[0].downloads = nil
        try await pastSaveDelay()
        let entry = try XCTUnwrap((try json(finals)["profiles"] as? [[String: Any]])?.first)
        XCTAssertEqual((entry["downloads"] as? [String: Any])?["zz_later"] as? String, "kept", "the unknown key is kept")
        XCTAssertNil((entry["downloads"] as? [String: Any])?["web"])
        XCTAssertNil(Gallery(folder: finals, scan: false).profiles.first?.downloads, "read again, it is unset: the gallery's default")
    }

    func testProfilesAreMergedByIDSoAnotherMacsProfileChangesSurvive() async throws {
        let out = try await twoMacs("Two Macs profiles",
                                    sidecar: #"{"contract_version":1,"id":"abc-23","profiles":[{"id":"p1","name":"Anna"},{"id":"p2","name":"Ben"}]}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-23","profiles":[{"id":"p1","name":"Anna"},{"id":"p2","name":"Ben B","zz":1},{"id":"p3","name":"Cleo"}]}"#) {
            $0.profiles[0].name = "Anna F"
        }
        let profiles = try XCTUnwrap(out["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.map { $0["id"] as? String }, ["p1", "p2", "p3"])
        XCTAssertEqual(profiles.map { $0["name"] as? String }, ["Anna F", "Ben B", "Cleo"], "this Mac's rename and the other Mac's both kept")
        XCTAssertEqual(profiles[1]["zz"] as? Int, 1)
    }

    func testAPINChangeWithNoIDYetWritesTheIDAloneAndKeepsThePINsUnderIt() async throws {
        let (finals, before) = try finals("PIN only", sidecar: #"{"contract_version":1,"name":"PIN only","zz":true}"#)
        let original = try json(finals)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        g.master.pin = "4826"
        try await pastSaveDelay()
        var out = try json(finals)
        let id = try XCTUnwrap(out["id"] as? String, "the id is written for the PIN")
        out["id"] = nil
        XCTAssertTrue((out as NSDictionary).isEqual(to: original), "nothing but the id")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: Gallery.firstEditBackupName)), before)
        XCTAssertEqual(CredentialStore.shared.held(CredentialStore.idKey(id))?.master?.pin, "4826", "kept under the id")
    }

    func testAPINChangeAfterAnotherMacWroteAnIDIsKeptUnderThatID() async throws {
        let (finals, _) = try finals("PIN other id", sidecar: #"{"contract_version":1,"name":"PIN other id"}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        let theirs = Data(#"{"contract_version":1,"id":"their-id-44","name":"PIN other id"}"#.utf8)
        try theirs.write(to: finals.appending(path: Gallery.sidecarName))
        g.master.pin = "5937"
        try await pastSaveDelay()
        XCTAssertEqual(try bytes(finals), theirs, "nothing to write: the file is left as the other Mac wrote it")
        XCTAssertEqual(g.galleryID, "their-id-44")
        XCTAssertEqual(CredentialStore.shared.held(CredentialStore.idKey("their-id-44"))?.master?.pin, "5937", "kept under their id")
    }

    func testAFailedFirstWriteStillLeavesTheFirstEditCopyForLater() throws {
        let folder = root.appending(path: "Read only/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let g = Gallery(folder: folder, scan: false)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        g.name = "First try"
        g.save()
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertNotNil(g.saveProblem, "the first write failed")
        XCTAssertFalse(fm.fileExists(atPath: g.sidecarURL.path))

        // Another tool writes gallery.json; this gallery's next edit must keep an untouched copy of it.
        let theirs = Data(#"{"contract_version":1,"id":"abc-45","name":"Theirs"}"#.utf8)
        try theirs.write(to: g.sidecarURL)
        g.coverKey = "x.jpg"
        g.save()
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: Gallery.firstEditBackupName)), theirs)
    }

    func testAReorderRefusedWhileUnreadableIsNotWrittenByALaterEdit() async throws {
        let (finals, _) = try finals("Unreadable then read", sidecar: "{ not json")
        let g = Gallery(folder: finals)
        XCTAssertTrue(g.sidecarUnreadable)
        g.move(["Shoot-02.jpg"], before: "Shoot-01.jpg")
        g.save()
        XCTAssertEqual(g.saveProblem, Gallery.unreadSaveProblem, "refused while unreadable")

        try Data(#"{"contract_version":1,"id":"abc-53","name":"Readable now"}"#.utf8).write(to: g.sidecarURL)
        await g.refresh()
        XCTAssertFalse(g.sidecarUnreadable)
        g.coverKey = "Shoot-01.jpg"
        g.save()
        let out = try json(finals)
        XCTAssertEqual(out["cover"] as? String, "Shoot-01.jpg")
        XCTAssertNil(out["order"], "the refused reorder is not written by an unrelated edit")
    }

    /// Documents a known limit: lists (tags, requires, order) are written whole when changed here, so another Mac's
    /// change to the same list since is replaced. Objects and profiles are merged key by key; lists are not.
    func testTagsChangedHereReplaceAnotherMacsTagsWhole() async throws {
        let out = try await twoMacs("Two Macs tags", sidecar: #"{"contract_version":1,"id":"abc-54","tags":["Wedding"]}"#,
                                    theirs: #"{"contract_version":1,"id":"abc-54","tags":["Wedding","Outdoor"]}"#) {
            $0.tags = ["Wedding", "Studio"]
        }
        XCTAssertEqual(out["tags"] as? [String], ["Wedding", "Studio"], "this Mac's list, whole: the other Mac's Outdoor is replaced")
    }

    /// A gallery opened while its gallery.json can't be read, given `refused` (refused while unreadable), then the
    /// file is made readable as `readable` and read again.
    private func refusedThenRead(_ name: String, readable: String, refused: (Gallery) -> Void) async throws -> (Gallery, URL) {
        let (finals, _) = try finals(name, sidecar: "{ not json")
        let g = Gallery(folder: finals)
        refused(g)
        g.save()
        XCTAssertEqual(g.saveProblem, Gallery.unreadSaveProblem)
        try Data(readable.utf8).write(to: g.sidecarURL)
        await g.refresh()
        XCTAssertFalse(g.sidecarUnreadable)
        return (g, finals)
    }

    func testAStaleRefusedReorderNeverOverwritesAnotherMacsOrder() async throws {
        let (g, finals) = try await refusedThenRead("Stale reorder", readable: #"{"contract_version":1,"id":"abc-61","order":["Shoot-01.jpg","Shoot-02.jpg"]}"#) {
            $0.move(["Shoot-02.jpg"], before: "Shoot-01.jpg")
        }
        let theirs = #"{"contract_version":1,"id":"abc-61","order":["Shoot-02.jpg","Shoot-01.jpg"]}"#
        try Data(theirs.utf8).write(to: g.sidecarURL)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: "Shoot-03.jpg"))
        await g.refresh()
        g.coverKey = "Shoot-01.jpg"
        g.save()
        XCTAssertEqual(try json(finals)["order"] as? [String], ["Shoot-02.jpg", "Shoot-01.jpg"], "the other Mac's order stands")
    }

    func testAReorderToTheRefusedOrderAfterTheReadStillSaves() async throws {
        let (g, finals) = try await refusedThenRead("Reorder again", readable: #"{"contract_version":1,"id":"abc-62","order":["Shoot-01.jpg","Shoot-02.jpg"]}"#) {
            $0.move(["Shoot-02.jpg"], before: "Shoot-01.jpg")
        }
        XCTAssertEqual(g.photos.map(\.id), ["Shoot-01.jpg", "Shoot-02.jpg"], "the file's order is shown")
        g.move(["Shoot-02.jpg"], before: "Shoot-01.jpg")
        g.save()
        XCTAssertEqual(try json(finals)["order"] as? [String], ["Shoot-02.jpg", "Shoot-01.jpg"], "his reorder is saved")
    }

    func testRedoingARefusedMoveOfOnePhotoAfterTheReadStillSaves() async throws {
        let (finals, _) = try finals("Redo move", sidecar: "{ not json", photos: ["Shoot-01.jpg", "Shoot-02.jpg", "Shoot-03.jpg"])
        let g = Gallery(folder: finals)
        g.move(["Shoot-03.jpg"], before: "Shoot-01.jpg")
        g.save()
        XCTAssertEqual(g.saveProblem, Gallery.unreadSaveProblem)
        try Data(#"{"contract_version":1,"id":"abc-65","order":["Shoot-01.jpg","Shoot-02.jpg","Shoot-03.jpg"]}"#.utf8).write(to: g.sidecarURL)
        await g.refresh()
        XCTAssertEqual(g.photos.map(\.id), ["Shoot-01.jpg", "Shoot-02.jpg", "Shoot-03.jpg"])
        g.move(["Shoot-03.jpg"], before: "Shoot-01.jpg")
        g.save()
        XCTAssertEqual(try json(finals)["order"] as? [String], ["Shoot-03.jpg", "Shoot-01.jpg", "Shoot-02.jpg"],
                       "the baseline is the file's order, so the same move made again is a change and is saved")
    }

    func testAStaleRefusedClientPickNeverWritesAShownClient() async throws {
        let (g, finals) = try await refusedThenRead("Stale client", readable: #"{"contract_version":1,"id":"abc-63","client":{"id":"anna","name":"Anna"}}"#) {
            $0.client = Client(id: "carol", name: "Carol")
        }
        g.showClient(Client(id: "anna", name: "Anna From Her Record"))
        g.coverKey = "Shoot-01.jpg"
        g.save()
        XCTAssertEqual((try json(finals)["client"] as? [String: Any])?["name"] as? String, "Anna", "a shown client is never written")
    }

    func testAWriteThatFailsAfterAnEditWasLeftOutSaysBothAndPicksNothing() async throws {
        let (finals, _) = try finals("Refused then failed", sidecar: #"{"contract_version":1,"id":"abc-64","client":{"id":"anna","name":"Anna"}}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        try Data(#"{"contract_version":1,"id":"abc-64","client":{"id":"bob","name":"Bob"}}"#.utf8).write(to: g.sidecarURL)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: finals.path)
        library.update(Client(id: "anna", name: "Anna", email: "anna@new.example"), in: .unassigned)
        g.setRating(3, for: ["Shoot-01.jpg"])
        g.save()
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: finals.path)
        let problem = try XCTUnwrap(g.saveProblem)
        XCTAssertTrue(problem.contains(Gallery.otherClientProblem), "the left-out edit is still said: \(problem)")
        XCTAssertNotEqual(problem, Gallery.otherClientProblem, "and so is the failed write")
        XCTAssertEqual(g.client?.id, "bob")

        g.coverKey = "Shoot-02.jpg"
        g.save()
        let out = try json(finals)
        XCTAssertEqual((out["client"] as? [String: Any])?["name"] as? String, "Bob", "the adopted client is not his pick: never written")
        XCTAssertEqual(entry(out, "Shoot-01.jpg")?["rating"] as? Int, 3, "the rating the failed write held is saved now")
    }

    func testAnEditThatChangesNothingWritesNothing() async throws {
        let (finals, before) = try finals("No change", sidecar: #"{ "contract_version": 1, "name": "Same" }"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        g.name = "Same"
        g.setRating(2, for: ["Shoot-01.jpg"])
        g.setRating(0, for: ["Shoot-01.jpg"])
        try await pastSaveDelay()
        g.save()
        XCTAssertEqual(try bytes(finals), before, "no id, updated, contract_version or reformat")
        XCTAssertEqual(backups(finals), [], "no .bak")
        XCTAssertNil(g.galleryID)
    }

    func testADraftWithoutAContractVersionGetsOneBackupOnly() async throws {
        let (finals, before) = try finals("Draft", sidecar: #"{"name":"Draft","type":null}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        try gallery(finals, in: library).name = "Edited draft"
        try await pastSaveDelay()
        XCTAssertEqual(try json(finals)["name"] as? String, "Edited draft")
        XCTAssertEqual(backups(finals), ["gallery.json.v1.bak"], "one untouched copy, not two")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "gallery.json.v1.bak")), before)
    }

    func testADraftsSecondEditInANewSessionMakesNoSecondCopy() async throws {
        let (finals, before) = try finals("Draft twice", sidecar: #"{"name":"Draft","type":null}"#)
        let first = library()
        await first.launch(galleries: [finals], photoshoots: [])
        try gallery(finals, in: first).name = "Edited once"
        try await pastSaveDelay()
        let second = library()
        await second.launch(galleries: [finals], photoshoots: [])
        try gallery(finals, in: second).name = "Edited twice"
        try await pastSaveDelay()
        XCTAssertEqual(try json(finals)["name"] as? String, "Edited twice")
        XCTAssertEqual(backups(finals), ["gallery.json.v1.bak"], "the untouched copy only, no copy of LightTable's own write")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "gallery.json.v1.bak")), before)
    }

    // MARK: Positive controls: a user's own change still saves

    func testARatingAndACoverStillSave() async throws {
        let (finals, before) = try finals("Rating", sidecar: #"{"contract_version":1,"id":"abc-6","zz_unknown":"kept"}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        g.setRating(4, for: ["Shoot-01.jpg"])
        g.coverKey = "Shoot-02.jpg"
        try await pastSaveDelay()
        XCTAssertNotEqual(try bytes(finals), before, "the file was written")
        let out = try json(finals)
        XCTAssertEqual(((out["photos"] as? [String: Any])?["Shoot-01.jpg"] as? [String: Any])?["rating"] as? Int, 4)
        XCTAssertEqual(out["cover"] as? String, "Shoot-02.jpg")
        XCTAssertEqual(out["zz_unknown"] as? String, "kept")
    }

    func testAUserReorderStillSaves() async throws {
        let (finals, before) = try finals("Reorder", sidecar: #"{"contract_version":1,"id":"abc-7"}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        XCTAssertEqual(g.photos.map(\.id), ["Shoot-01.jpg", "Shoot-02.jpg"])
        g.move(["Shoot-02.jpg"], before: "Shoot-01.jpg")
        try await pastSaveDelay()
        XCTAssertNotEqual(try bytes(finals), before)
        XCTAssertEqual(try json(finals)["order"] as? [String], ["Shoot-02.jpg", "Shoot-01.jpg"])
    }

    func testAUserSavedNameStillSaves() async throws {
        let (finals, before) = try finals("Name", sidecar: #"{"contract_version":1,"id":"abc-8","name":"Before"}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        try gallery(finals, in: library).name = "After"
        try await pastSaveDelay()
        XCTAssertNotEqual(try bytes(finals), before)
        XCTAssertEqual(try json(finals)["name"] as? String, "After")
    }

    func testTheFirstUserSaveAddsTheIDAndKeepsOneUntouchedCopyNeverReplaced() async throws {
        let (finals, before) = try finals("First save", sidecar: #"{"contract_version":1,"name":"No id yet"}"#)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        let g = try gallery(finals, in: library)
        g.setRating(3, for: ["Shoot-01.jpg"])
        try await pastSaveDelay()
        let copy = finals.appending(path: Gallery.firstEditBackupName)
        XCTAssertNotNil(try json(finals)["id"] as? String, "the id is written at the first user save")
        XCTAssertEqual(try Data(contentsOf: copy), before, "the untouched copy")
        XCTAssertEqual(backups(finals), [Gallery.firstEditBackupName], "no other .bak")

        g.setRating(5, for: ["Shoot-01.jpg"])
        try await pastSaveDelay()
        XCTAssertEqual(((try json(finals)["photos"] as? [String: Any])?["Shoot-01.jpg"] as? [String: Any])?["rating"] as? Int, 5)
        XCTAssertEqual(try Data(contentsOf: copy), before, "never replaced by a later save")
    }

    func testAUserSaveKeepsUnknownKeysAndChangesOnlyTheChangedKey() async throws {
        let sidecar = #"{"contract_version":1,"id":"abc-9","type":null,"persona":"short","name":"Pipeline draft","slug":"Not A Slug","order":["Shoot-02.jpg"],"downloads":{"web":"yes"},"zz":{"deep":[1,2,{"x":"y"}]}}"#
        let (finals, _) = try finals("Only changed", sidecar: sidecar)
        let original = try json(finals)
        let library = library()
        await library.launch(galleries: [finals], photoshoots: [])
        try gallery(finals, in: library).coverKey = "Shoot-01.jpg"
        try await pastSaveDelay()
        let out = try json(finals)
        XCTAssertEqual(out["cover"] as? String, "Shoot-01.jpg", "the changed key")
        for (key, value) in original {
            XCTAssertTrue(Gallery.sameJSON(out[key], value), "\(key) unchanged")
        }
        XCTAssertEqual(Set(out.keys).subtracting(original.keys), ["cover", "created", "updated"], "nothing else added")
        XCTAssertTrue(out["type"] is NSNull, "a draft's null type is not turned into client")
    }
}
