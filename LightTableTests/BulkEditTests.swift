//
//  BulkEditTests.swift
//  LightTableTests
//
//  BE1: bulk edit from the caller's side. Synthetic files only (a few bytes named .jpg, never a photo), all in the
//  test's own temporary folder; no model runs.
//

import XCTest

@MainActor
final class BulkEditTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var shootFolder: URL!
    private var finals: URL!
    private var originals: URL!
    private var library: Library!
    private var shoot: Photoshoot!
    private var captions: FinalsCaptions!

    private struct NoModel: PhotoDescriber {
        var model: String { "none" }
        func unavailable() async -> String? { "No model in tests." }
        func describe(_ photo: URL) async throws -> GeneratedCaption { throw AnalysisProblem(reason: "No model in tests.") }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    override func setUp() async throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableBE1-\(UUID().uuidString)", directoryHint: .isDirectory)
        shootFolder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        finals = shootFolder.appending(path: "Finals", directoryHint: .isDirectory)
        originals = shootFolder.appending(path: "Originals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try fm.createDirectory(at: originals, withIntermediateDirectories: true)
        let settings = root.appending(path: "Settings")
        library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                          places: StoragePlaces(folder: settings))
        shoot = Photoshoot(folder: shootFolder, record: PhotoshootRecord(json: ["id": "shoot-be1", "name": "Shoot"]))
        await library.reloadPicks(of: shoot)
        captions = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: NoModel(), vision: NoVision(), gate: Idle(), pause: .zero)
        let places = AnalysisPlaces(folders: [.init(finals: finals, store: shootFolder, shoot: shootFolder)])
        captions.places = { places }
    }

    // MARK: Fixtures

    private var analysisFile: URL { shootFolder.appending(path: ShootAnalysis.fileName) }
    private var picksFile: URL { shootFolder.appending(path: PhotoshootPicks.fileName) }

    private func final(_ name: String, caption: String = "", keywords: [String] = []) throws -> URL {
        let url = finals.appending(path: name)
        try Data("not a photo".utf8).write(to: url)
        if !caption.isEmpty || !keywords.isEmpty {
            try ShootAnalysis.update(analysisFile) { file in
                file.set(Caption(description: caption, keywords: keywords, descriptionSource: caption.isEmpty ? nil : .user,
                                 keywordsSource: keywords.isEmpty ? nil : .user), final: name, raw: nil)
            }
        }
        return url
    }

    private func stored(_ name: String) -> Caption {
        ShootAnalysis.load(analysisFile)?.entry(final: name, raw: nil) ?? Caption()
    }

    private func session(_ photos: [URL], side: PhotoshootSide = .finals) -> BulkEditSession {
        BulkEditSession(photos: photos, in: side == .finals ? finals : originals, side: side, shoot: shoot, library: library,
                        analysis: BulkCaptionAdapter(captions: captions))
    }

    private func rating(_ key: String, _ side: PhotoshootSide = .finals) -> Int { library.ratings(side, of: shoot)[key] ?? 0 }
    private func flags(_ key: String, _ side: PhotoshootSide = .finals) -> Set<String> { library.content(side, of: shoot)[key] ?? [] }

    // MARK: Shown

    func testAgreedValuesShowAndDifferingOnesShowMixed() async throws {
        let a = try final("A.jpg", caption: "Sea at dusk", keywords: ["sea", "beach"])
        let b = try final("B.jpg", caption: "Sea at dusk", keywords: ["sea"])
        try await library.mark(["A.jpg"], .rating(3), side: .finals, in: shoot).value
        try await library.mark(["B.jpg"], .rating(5), side: .finals, in: shoot).value
        try await library.mark(["A.jpg"], .content(.nudity, true), side: .finals, in: shoot).value
        try await library.mark(["A.jpg", "B.jpg"], .content(.sexual, true), side: .finals, in: shoot).value

        let editor = session([a, b]).editor
        XCTAssertEqual(editor.shownCaption, .agreed("Sea at dusk"))
        XCTAssertEqual(editor.shownRating, .mixed)
        XCTAssertEqual(editor.shownContent(.nudity), .mixed)
        XCTAssertEqual(editor.shownContent(.sexual), .agreed(true))
        XCTAssertEqual(editor.shownContent(.explicit), .agreed(false))
        XCTAssertEqual(editor.shownKeywords, [BulkKeyword(word: "sea", count: 2, partial: false), BulkKeyword(word: "beach", count: 1, partial: true)])

        let c = try final("C.jpg", caption: "Rocks")
        XCTAssertEqual(session([a, c]).editor.shownCaption, .mixed)
        XCTAssertNil(session([originals.appending(path: "A.CR3")], side: .originals).editor.shownCaption, "originals have no caption to edit")
    }

    // MARK: Only what changed is written

    func testUntouchedFieldsAreNeverWritten() async throws {
        let a = try final("A.jpg", caption: "One", keywords: ["sea"])
        let b = try final("B.jpg", caption: "Two", keywords: ["rock"])
        try await library.mark(["A.jpg"], .content(.nudity, true), side: .finals, in: shoot).value
        try await library.mark(["B.jpg"], .rating(2), side: .finals, in: shoot).value

        let analysisBefore = try Data(contentsOf: analysisFile)
        var stars = session([a, b])
        stars.editor.setRating(4)
        let starred = await stars.save()
        XCTAssertEqual(starred.written, ["A.jpg", "B.jpg"])
        XCTAssertEqual(try Data(contentsOf: analysisFile), analysisBefore, "stars only: analysis.json byte for byte")
        XCTAssertEqual(flags("A.jpg"), ["nudity"])
        XCTAssertEqual(flags("B.jpg"), [])

        let picksBefore = try Data(contentsOf: picksFile)
        var words = session([a, b])
        words.editor.setCaption("Both")
        let captioned = await words.save()
        XCTAssertEqual(captioned.written, ["A.jpg", "B.jpg"])
        XCTAssertEqual(try Data(contentsOf: picksFile), picksBefore, "caption only: picks.json byte for byte")
        XCTAssertEqual(stored("A.jpg").description, "Both")
        XCTAssertEqual(stored("A.jpg").keywords, ["sea"], "keywords untouched")
        XCTAssertEqual(stored("B.jpg").keywords, ["rock"])
        XCTAssertEqual(rating("A.jpg"), 4)
        XCTAssertEqual(rating("B.jpg"), 4)

        var same = session([a, b])
        same.editor.setRating(4)
        let nothing = await same.save()
        XCTAssertTrue(nothing.written.isEmpty, "a photo already holding the value is not written")
        XCTAssertNil(nothing.undo)
    }

    // MARK: Keywords

    func testKeywordAddAndRemoveKeepEachPhotosOwnWords() async throws {
        let a = try final("A.jpg", keywords: ["sea", "sunset", "boat"])
        let b = try final("B.jpg", keywords: ["sea", "rock"])
        var edit = session([a, b])
        edit.editor.addKeywords(["Beach"])
        edit.editor.removeKeywords(["sea"])
        XCTAssertEqual(edit.editor.shownKeywords.map(\.word), ["sunset", "boat", "beach", "rock"])
        XCTAssertEqual(edit.editor.shownKeywords.first { $0.word == "beach" }?.partial, false)
        XCTAssertEqual(edit.editor.shownKeywords.first { $0.word == "rock" }?.partial, true)

        let report = await edit.save()
        XCTAssertEqual(report.written, ["A.jpg", "B.jpg"])
        XCTAssertEqual(stored("A.jpg").keywords, ["sunset", "boat", "beach"])
        XCTAssertEqual(stored("B.jpg").keywords, ["rock", "beach"])
        XCTAssertEqual(stored("A.jpg").keywordsSource, .user)
    }

    // MARK: Compare and set

    func testAPhotoChangedUnderneathIsSkippedAndReported() async throws {
        let a = try final("A.jpg", keywords: ["sea"])
        let b = try final("B.jpg", keywords: ["sea"])
        let c = try final("C.jpg", keywords: ["sea"])
        var edit = session([a, b, c])
        edit.editor.addKeywords(["beach"])
        edit.editor.setRating(4)

        // The idle analysis pass fills B's keywords, and a star lands on C from elsewhere, while the editor is open.
        try ShootAnalysis.update(analysisFile) { file in
            file.set(Caption(description: "Generated.", keywords: ["sea", "wave"], descriptionSource: .generated, keywordsSource: .generated,
                             model: "idle"), final: "B.jpg", raw: nil)
        }
        try await library.mark(["C.jpg"], .rating(1), side: .finals, in: shoot).value

        let report = await edit.save()
        XCTAssertEqual(report.written, ["A.jpg"])
        XCTAssertEqual(report.changedUnderneath, ["B.jpg", "C.jpg"])
        XCTAssertEqual(stored("B.jpg").keywords, ["sea", "wave"], "never written over")
        XCTAssertEqual(stored("B.jpg").keywordsSource, .generated)
        XCTAssertEqual(rating("B.jpg"), 0, "a skipped photo is skipped whole")
        XCTAssertEqual(rating("C.jpg"), 1)
        XCTAssertEqual(stored("C.jpg").keywords, ["sea"])
        XCTAssertEqual(stored("A.jpg").keywords, ["sea", "beach"])
        XCTAssertEqual(rating("A.jpg"), 4)
    }

    // MARK: Undo

    func testOneUndoPutsEveryPhotoBack() async throws {
        let a = try final("A.jpg", caption: "One", keywords: ["sea", "boat"])
        let b = try final("B.jpg", caption: "Two", keywords: ["rock"])
        let c = try final("C.jpg")
        try await library.mark(["A.jpg"], .rating(2), side: .finals, in: shoot).value
        try await library.mark(["B.jpg"], .content(.explicit, true), side: .finals, in: shoot).value
        let before = ["A.jpg", "B.jpg", "C.jpg"].map { (stored($0), rating($0), flags($0)) }

        var edit = session([a, b, c])
        edit.editor.setCaption("All three")
        edit.editor.addKeywords(["beach"])
        edit.editor.removeKeywords(["boat"])
        edit.editor.setRating(5)
        edit.editor.setContent(.nudity, true)
        edit.editor.setContent(.explicit, false)
        let report = await edit.save()
        XCTAssertEqual(report.written, ["A.jpg", "B.jpg", "C.jpg"])
        XCTAssertEqual(flags("B.jpg"), ["nudity"])
        let undo = try XCTUnwrap(report.undo)

        let undone = await edit.undo(undo)
        XCTAssertEqual(undone.written, ["A.jpg", "B.jpg", "C.jpg"])
        XCTAssertTrue(undone.changedUnderneath.isEmpty)
        for (index, name) in ["A.jpg", "B.jpg", "C.jpg"].enumerated() {
            XCTAssertEqual(stored(name).description, before[index].0.description, name)
            XCTAssertEqual(stored(name).keywords, before[index].0.keywords, name)
            XCTAssertEqual(rating(name), before[index].1, name)
            XCTAssertEqual(flags(name), before[index].2, name)
        }
        XCTAssertEqual(PhotoshootPicks.read(in: shootFolder).ratings[.finals]?["A.jpg"], 2, "the file too, not only memory")
    }

    // MARK: Stars and flags

    func testStarsAndFlagsInBulkOnOriginalsTouchOnlyPicks() async throws {
        let photos = ["A.CR3", "B.CR3", "C.CR3"].map { originals.appending(path: $0) }
        try await library.mark(["A.CR3"], .content(.explicit, true), side: .originals, in: shoot).value
        try await library.mark(["C.CR3"], .content(.sexual, true), side: .originals, in: shoot).value

        var edit = session(photos, side: .originals)
        edit.editor.setRating(2)
        edit.editor.setContent(.nudity, true)
        edit.editor.setContent(.explicit, false)
        let report = await edit.save()

        XCTAssertEqual(report.written, ["A.CR3", "B.CR3", "C.CR3"])
        XCTAssertEqual(flags("A.CR3", .originals), ["nudity"])
        XCTAssertEqual(flags("B.CR3", .originals), ["nudity"])
        XCTAssertEqual(flags("C.CR3", .originals), ["nudity", "sexual"], "a flag not changed here stays")
        let file = PhotoshootPicks.read(in: shootFolder)
        XCTAssertEqual(file.ratings[.originals], ["A.CR3": 2, "B.CR3": 2, "C.CR3": 2])
        XCTAssertEqual(file.content[.originals]?["C.CR3"], ["nudity", "sexual"])
        XCTAssertFalse(fm.fileExists(atPath: analysisFile.path), "originals never touch analysis.json")
    }
}
