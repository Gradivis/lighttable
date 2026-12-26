//
//  AlphaFiftySevenTests.swift
//  LightTableTests
//
//  Alpha 57: star ratings and content flags on a photoshoot's images, in picks.json beside
//  the picks and flags, per side; older picks.json files load and re-save without loss; an unreadable, evicted or
//  odd-shaped one is never written over; the grid's filters; PhotoBomb gets the flags as data only. Fake photoshoots
//  in a temporary folder of the test's own; nothing is ever deleted or moved to the Trash.
//

import XCTest

@MainActor
final class AlphaFiftySevenTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha57-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func library() -> Library {
        let settings = root.appending(path: "Settings")
        return Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                       places: StoragePlaces(folder: settings))
    }

    private func shoot(_ name: String, picks fixture: String? = nil) throws -> Photoshoot {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if let fixture { try fm.copyItem(at: fixtures.appending(path: fixture), to: folder.appending(path: PhotoshootPicks.fileName)) }
        return Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-\(name.lowercased())", "name": name]))
    }

    private func json(_ shoot: Photoshoot) throws -> [String: Any] {
        try XCTUnwrap(JSONFile.read(shoot.folder.appending(path: PhotoshootPicks.fileName)))
    }

    private func entry(_ json: [String: Any], _ side: String, _ key: String) -> [String: Any]? {
        ((json["photos"] as? [String: Any])?[side] as? [String: Any])?[key] as? [String: Any]
    }

    // MARK: Stored in picks.json, per side, keeping everything else

    func testStarsAndContentFlagsAreSavedPerSideAndKeepEverythingElse() async throws {
        let library = library()
        let shoot = try shoot("Harbour")
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        let start: [String: Any] = [
            "version": 1, "photoshoot": "shoot-harbour", "zzTop": ["kept": true],
            "stages": ["editing": ["files": ["A.CR3": ["selected": "2026-11-15T12:00:00Z"]], "label": "Selected for editing"]],
            // Decision mode: stars take the flag for deletion off, so the flag kept here is on a photo not rated.
            "flags": ["deletion": ["files": ["C.CR3": ["flagged": "2026-11-15T16:00:00Z"]]]],
            "photos": ["originals": ["A.CR3": ["content": ["kink"], "zzNote": "theirs"]], "zzSide": ["x": ["rating": 9]]],
        ]
        try JSONSerialization.data(withJSONObject: start).write(to: url)
        await library.reloadPicks(of: shoot)

        try await library.mark(["A.CR3", "B.CR3"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["A.CR3"], .content(.nudity, true), side: .originals, in: shoot).value
        try await library.mark(["A.jpg"], .rating(5), side: .finals, in: shoot).value
        try await library.mark(["A.jpg"], .content(.explicit, true), side: .finals, in: shoot).value

        let saved = try json(shoot)
        XCTAssertEqual(saved["version"] as? Int, 1, "additive: still version 1")
        XCTAssertEqual(saved["zzTop"] as? [String: Bool], ["kept": true])
        XCTAssertEqual(NSDictionary(dictionary: saved["stages"] as? [String: Any] ?? [:]), NSDictionary(dictionary: start["stages"] as! [String: Any]))
        XCTAssertEqual(NSDictionary(dictionary: saved["flags"] as? [String: Any] ?? [:]), NSDictionary(dictionary: start["flags"] as! [String: Any]))
        let a = try XCTUnwrap(entry(saved, "originals", "A.CR3"))
        XCTAssertEqual(a["rating"] as? Int, 4)
        XCTAssertEqual(a["content"] as? [String], ["kink", "nudity"], "an unknown flag is kept, the new one added after it")
        XCTAssertEqual(a["zzNote"] as? String, "theirs")
        XCTAssertEqual(entry(saved, "originals", "B.CR3")?["rating"] as? Int, 4)
        XCTAssertEqual(entry(saved, "finals", "A.jpg")?["rating"] as? Int, 5, "Finals has its own marks, apart from Originals")
        XCTAssertEqual(entry(saved, "finals", "A.jpg")?["content"] as? [String], ["explicit"])
        XCTAssertEqual(((saved["photos"] as? [String: Any])?["zzSide"] as? [String: Any])?.count, 1, "a side this version does not know is kept")

        let read = try XCTUnwrap(PhotoshootPicks.readChecked(in: shoot.folder))
        XCTAssertEqual(read.ratings[.originals], ["A.CR3": 4, "B.CR3": 4])
        XCTAssertEqual(read.content[.originals], ["A.CR3": ["kink", "nudity"]])
        XCTAssertEqual(read.ratings[.finals], ["A.jpg": 5])
        XCTAssertEqual(read.names(.editing), ["A.CR3"])
        XCTAssertEqual(Set(read.flagged.keys), ["C.CR3"])
        XCTAssertEqual(library.ratings(.originals, of: shoot), ["A.CR3": 4, "B.CR3": 4], "the screen's marks are the file's")
        XCTAssertEqual(library.content(.finals, of: shoot), ["A.jpg": ["explicit"]])

        // Taking marks off: 0 stars removes the rating, the last flag removes `content`, an empty entry goes, one with
        // a key this version does not know stays.
        try await library.mark(["A.CR3", "B.CR3"], .rating(0), side: .originals, in: shoot).value
        try await library.mark(["A.CR3"], .content(.nudity, false), side: .originals, in: shoot).value
        try await library.mark(["A.jpg"], .content(.explicit, false), side: .finals, in: shoot).value
        let cleared = try json(shoot)
        XCTAssertNil(entry(cleared, "originals", "B.CR3"), "nothing left: the entry is removed")
        XCTAssertEqual(entry(cleared, "originals", "A.CR3")?["content"] as? [String], ["kink"])
        XCTAssertEqual(entry(cleared, "originals", "A.CR3")?["zzNote"] as? String, "theirs")
        XCTAssertNil(entry(cleared, "originals", "A.CR3")?["rating"])
        XCTAssertEqual(entry(cleared, "finals", "A.jpg")?["rating"] as? Int, 5)
        XCTAssertNil(entry(cleared, "finals", "A.jpg")?["content"])
        XCTAssertEqual(library.ratings(.originals, of: shoot), [:])
    }

    // MARK: Older files load and re-save without loss

    /// Alpha 35's picks.json (version 1, no `photos`) reads with no marks, and a rating is added with every field kept
    /// and no `.bak` (the version is the same). The alpha 57 fixture reads as written.
    func testAnOlderPicksJsonLoadsAndReSavesWithoutLoss() async throws {
        let library = library()
        let shoot = try shoot("Old", picks: "alpha35/picks.json")
        let before = try json(shoot)
        let read = try XCTUnwrap(PhotoshootPicks.readChecked(in: shoot.folder))
        XCTAssertEqual(read.ratings, [:])
        XCTAssertEqual(read.content, [:])
        await library.reloadPicks(of: shoot)
        try await library.mark(["IMG_0142.CR3"], .rating(3), side: .originals, in: shoot).value
        var after = try json(shoot)
        XCTAssertEqual(entry(after, "originals", "IMG_0142.CR3")?["rating"] as? Int, 3)
        after["photos"] = nil
        // As every picks.json writer does (alpha 40), the file takes the photoshoot's own id at its next write.
        XCTAssertEqual(after["photoshoot"] as? String, "shoot-old")
        after["photoshoot"] = before["photoshoot"]
        XCTAssertEqual(NSDictionary(dictionary: after), NSDictionary(dictionary: before), "every other field kept")
        XCTAssertFalse(fm.fileExists(atPath: shoot.folder.appending(path: "picks.json.v1.bak").path))

        let current = try XCTUnwrap(PhotoshootPicks.readChecked(in: fixtures.appending(path: "alpha57")))
        XCTAssertEqual(current.ratings[.originals], ["2026-11-14/IMG_0142.CR3": 4, "2026-11-14/IMG_0150.CR3": 2])
        XCTAssertEqual(current.content[.originals], ["2026-11-14/IMG_0142.CR3": ["nudity", "sexual"]])
        XCTAssertEqual(current.ratings[.finals], ["IMG_0142.jpg": 5])
        XCTAssertEqual(current.content[.finals], ["IMG_0142.jpg": ["nudity"]])
    }

    /// A picks.json with no version is copied to `picks.json.v1.bak`, byte for byte, before its first marks are written.
    func testAPicksJsonWithNoVersionIsCopiedBeforeItsFirstMarks() async throws {
        let library = library()
        let shoot = try shoot("NoVersion", picks: "noversion/picks.json")
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        let original = try Data(contentsOf: url)
        await library.reloadPicks(of: shoot)
        try await library.mark(["IMG_0142.CR3"], .content(.sexual, true), side: .originals, in: shoot).value
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: "picks.json.v1.bak")), original)
        let after = try json(shoot)
        XCTAssertEqual(after["version"] as? Int, 1)
        XCTAssertEqual(entry(after, "originals", "IMG_0142.CR3")?["content"] as? [String], ["sexual"])
        XCTAssertNotNil(((after["stages"] as? [String: Any])?["editing"] as? [String: Any])?["files"])
    }

    // MARK: Never written over when it could not be read

    func testGuardAnUnreadablePicksJsonIsNeverWrittenOver() async throws {
        let library = library()
        let shoot = try shoot("Broken")
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        let garbage = Data("not json {".utf8)
        try garbage.write(to: url)
        await library.reloadPicks(of: shoot)
        do {
            try await library.mark(["A.CR3"], .rating(5), side: .originals, in: shoot).value
            XCTFail("refused")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), garbage)
        XCTAssertNotNil(library.picksProblem(of: shoot), "said on the screen")
        XCTAssertEqual(library.ratings(.originals, of: shoot), [:])
    }

    func testGuardAnEvictedPicksJsonIsNeverWrittenOver() async throws {
        let library = library()
        let shoot = try shoot("Evicted", picks: "alpha57/picks.json")
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        let before = try Data(contentsOf: url)
        JSONFile.datalessProbe.pretend([url])
        await library.reloadPicks(of: shoot)
        do {
            try await library.mark(["2026-11-14/IMG_0150.CR3"], .rating(5), side: .originals, in: shoot).value
            XCTFail("refused while it downloads")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertTrue(library.picksDownloading(shoot))
        JSONFile.datalessProbe.download(url)
    }

    /// `photos` (or a side, or an entry) of another kind, another tool's: never replaced.
    func testMarksOfAnotherShapeAreNeverReplaced() async throws {
        let library = library()
        let shoot = try shoot("Other")
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try JSONSerialization.data(withJSONObject: ["version": 1, "photos": ["a list", "of theirs"]]).write(to: url)
        let before = try Data(contentsOf: url)
        await library.reloadPicks(of: shoot)
        do {
            try await library.mark(["A.CR3"], .rating(2), side: .originals, in: shoot).value
            XCTFail("refused")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), before)

        // Review fix 2: an entry of another kind refuses the save (said, never a quiet success that drops the mark).
        try JSONSerialization.data(withJSONObject: ["version": 1, "photos": ["originals": ["A.CR3": "theirs"]]]).write(to: url)
        let theirs = try Data(contentsOf: url)
        await library.reloadPicks(of: shoot)
        library.dismissPicksProblem(shoot)
        do {
            try await library.mark(["A.CR3", "B.CR3"], .rating(2), side: .originals, in: shoot).value
            XCTFail("refused")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), theirs, "left as it is, B.CR3 included")
        XCTAssertNotNil(library.picksProblem(of: shoot), "said on the screen")
        XCTAssertEqual(library.ratings(.originals, of: shoot), [:], "the marks shown are the file's")
    }

    /// Review fix 1: a rating this version can't read (a fraction, a string: another tool's) is left by "No Quality
    /// Rating"; a rating of 1 to 5 replaces it.
    func testARatingOfAnotherKindIsLeftByNoQualityRating() async throws {
        let library = library()
        let shoot = try shoot("Fraction")
        let url = shoot.folder.appending(path: PhotoshootPicks.fileName)
        try JSONSerialization.data(withJSONObject: ["version": 1, "photos": ["originals": ["A.CR3": ["rating": 4.5], "B.CR3": ["rating": "4"]]]])
            .write(to: url)
        await library.reloadPicks(of: shoot)
        try await library.mark(["A.CR3", "B.CR3"], .rating(0), side: .originals, in: shoot).value
        var saved = try json(shoot)
        XCTAssertEqual(entry(saved, "originals", "A.CR3")?["rating"] as? Double, 4.5)
        XCTAssertEqual(entry(saved, "originals", "B.CR3")?["rating"] as? String, "4")
        try await library.mark(["A.CR3"], .rating(3), side: .originals, in: shoot).value
        saved = try json(shoot)
        XCTAssertEqual(entry(saved, "originals", "A.CR3")?["rating"] as? Int, 3)
        XCTAssertEqual(entry(saved, "originals", "B.CR3")?["rating"] as? String, "4")
    }

    // MARK: Filters

    func testTheGridFiltersByStarsAndContent() {
        var filter = PhotoMarksFilter()
        XCTAssertTrue(filter.passes(rating: 0, content: []))
        filter.minRating = 3
        XCTAssertFalse(filter.passes(rating: 2, content: []))
        XCTAssertTrue(filter.passes(rating: 3, content: []))
        XCTAssertTrue(filter.passes(rating: 5, content: ["nudity"]))
        filter.content = .flag(.nudity)
        XCTAssertFalse(filter.passes(rating: 5, content: ["sexual"]))
        XCTAssertTrue(filter.passes(rating: 4, content: ["sexual", "nudity"]))
        XCTAssertFalse(filter.passes(rating: 1, content: ["nudity"]))
        filter = PhotoMarksFilter(minRating: 0, content: .unflagged)
        XCTAssertTrue(filter.passes(rating: 2, content: []))
        XCTAssertFalse(filter.passes(rating: 2, content: ["kink"]), "a flag this version does not know is still a flag")
        XCTAssertEqual(PhotoChange.toggle(.nudity, names: ["a", "b"], content: ["a": ["nudity"]]), .content(.nudity, true))
        XCTAssertEqual(PhotoChange.toggle(.nudity, names: ["a"], content: ["a": ["nudity"]]), .content(.nudity, false))
    }

    /// The flags are PhotoBomb's ratings by name and map to Bluesky's real self-labels as PhotoBomb posts them.
    func testFlagsArePhotoBombRatingsAndMapToBlueskySelfLabels() {
        XCTAssertEqual(ContentFlag.allCases.map(\.rawValue), ["nudity", "sexual", "explicit"], "PhotoBomb's Rating, less none (safe for work)")
        XCTAssertEqual(ContentFlag.allCases.map(\.blueskySelfLabel), ["nudity", "sexual", "porn"])
        XCTAssertEqual(Set(ContentFlag.blueskySelfLabels.keys), Set(ContentFlag.allCases), "every flag has its label")
        XCTAssertEqual(PhotoChange.rating(3).label, "Quality 3 Stars")
        XCTAssertEqual(PhotoChange.rating(0).label, "No Quality Rating")
    }

    // MARK: PhotoBomb gets the flags as data only

    func testPhotoBombIsGivenTheFinalsContentFlagsAsDataOnly() async throws {
        let library = library()
        let shootFolder = root.appending(path: "Sintra", directoryHint: .isDirectory)
        let finals = shootFolder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data([0xFF, 0xD8, 0xFF]).write(to: finals.appending(path: name)) }
        try JSONSerialization.data(withJSONObject: ["name": "Sintra", "type": "portfolio", "photos": ["b.jpg": ["flag": "reject"]]])
            .write(to: finals.appending(path: Gallery.sidecarName))
        try JSONSerialization.data(withJSONObject: [
            "version": 1, "id": "shoot-sintra", "name": "Sintra", "finalsPath": finals.path,
            "galleries": [["folder": "Finals", "sidecar": "Finals/gallery.json"]],
        ]).write(to: shootFolder.appending(path: PhotoshootRecord.fileName))
        let picks: [String: Any] = ["version": 1, "photos": ["finals": ["a.jpg": ["content": ["nudity", "explicit"]], "b.jpg": ["content": ["sexual"]]],
                                                          "originals": ["c.jpg": ["content": ["sexual"]]]]]
        try JSONSerialization.data(withJSONObject: picks).write(to: shootFolder.appending(path: PhotoshootPicks.fileName))
        let finalsBefore = try fm.contentsOfDirectory(atPath: finals.path).sorted()
        let gallerySidecar = try Data(contentsOf: finals.appending(path: Gallery.sidecarName))
        let gallery = library.add(finals)
        await library.refreshAll(.explicit)

        let content = library.contentFlags(of: gallery)
        XCTAssertEqual(content, ["a.jpg": ["nudity", "explicit"], "b.jpg": ["sexual"]], "the Finals side only, by the photo's path")
        let plan = PhotoBomb.plan(["a.jpg", "b.jpg", "c.jpg"], photos: gallery.photos, marks: gallery.marks, clientGallery: false,
                                  requirements: [], content: content)
        let a = try XCTUnwrap(plan.files.first { $0.lastPathComponent == "a.jpg" })
        XCTAssertEqual(plan.content, [a: ["explicit", "nudity"]], "rejected b.jpg is left out with its flags")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), finalsBefore, "nothing written into Finals")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: Gallery.sidecarName)), gallerySidecar, "never in gallery.json")
    }
}
