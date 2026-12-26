//
//  ArtemisGalleryGrantTests.swift
//  LightTableTests
//
//  The per-gallery edit grant: the gallery edit tools only ask until the user chooses Do It on "Artemis asks to edit
//  '<name>' for 10 minutes", then run for that gallery alone for 10 minutes. Throwaway galleries in the temporary
//  folder; time is passed as `now`, so nothing sleeps.
//

import XCTest

@MainActor
extension Library {
    /// Asks for each gallery and chooses Do It, as the user would, so a test can call the gallery edit tools.
    func grantArtemisEdits(_ galleries: Gallery..., at instant: ContinuousClock.Instant = .now) async {
        for g in galleries {
            let request = ArtemisRequest(id: UUID().uuidString, summary: "test grant", action: .allowGalleryEdits(g.id))
            XCTAssertNil(ask(request), "the grant could be asked for")
            let problem = await confirmArtemisRequest(at: instant)
            XCTAssertNil(problem, "Do It opened the grant")
        }
    }
}

@MainActor
final class ArtemisGalleryGrantTests: XCTestCase {
    private var root: URL!
    private var library: Library!
    private var registry: ToolRegistry!
    private var wedding: Gallery!
    private var portraits: Gallery!
    private var sheetOpen = false

    override func setUp() async throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableArtemisGrantTests-\(UUID().uuidString)")
        for path in ["Wedding/Ceremony/A.jpg", "Wedding/Ceremony/B.jpg", "Wedding/Party/C.jpg", "Portraits/P1.jpg", "Portraits/P2.jpg"] {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xFF, 0xD8, 0xFF]).write(to: url)
        }
        library = Library(persist: false, showDemo: false)
        let persona = library.personas.add(name: "Test Studio", id: "test")
        wedding = library.add(root.appending(path: "Wedding"), persona: persona.id)
        portraits = library.add(root.appending(path: "Portraits"), persona: persona.id)
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values()),
                                 underSheet: { [unowned self] in sheetOpen })
        registry = try tools.makeRegistry()
    }

    private func id(_ g: Gallery) -> JSON { .string(ArtemisTools.id(of: g)) }

    private func call(_ name: String, _ arguments: [String: JSON]) async throws -> ToolResult {
        try await XCTUnwrap(registry.tools[name]).run(arguments)
    }

    private func refusal(_ name: String, _ arguments: [String: JSON]) async -> String? {
        do { _ = try await call(name, arguments); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    /// Every file under the folder, by its path there, with its bytes.
    private func snapshot(_ folder: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let base = folder.standardizedFileURL.path
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)) {
            guard !url.hasDirectoryPath else { continue }
            files[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return files
    }

    /// One valid call of each of the eight edits on `g` (set_gallery_field twice: name and client).
    private func everyEdit(_ g: Gallery) -> [(String, [String: JSON])] {
        let first = JSON.string(g.photos[0].id), last = JSON.string(g.photos[g.photos.count - 1].id)
        return [("set_rating", ["gallery": id(g), "photos": [first], "rating": 5]),
                ("set_flag", ["gallery": id(g), "photos": [first], "flag": "pick"]),
                ("set_tags", ["gallery": id(g), "tags": ["Wedding"]]),
                ("reorder", ["gallery": id(g), "photos": [first]]),
                ("set_cover", ["gallery": id(g), "photo": last]),
                ("set_originals_url", ["gallery": id(g), "url": "https://drive.proton.me/urls/OK#key"]),
                ("set_gallery_field", ["gallery": id(g), "field": "name", "value": "Renamed"]),
                ("set_gallery_field", ["gallery": id(g), "field": "client", "value": .null])]
    }

    /// The user's question in the window.
    private func question(_ name: String, _ persona: String = "Test Studio") -> String {
        "Let the assistant edit \u{201C}\(name)\u{201D} for 10 minutes?\nGallery: \(name)\nPersona: \(persona)\nEdits: ratings, flags, tags, cover and fields\nDo It lets the assistant make these edits for 10 minutes. This answer changes nothing itself."
    }

    /// Artemis's answer: the question and what to do after Do It.
    private func answer(_ name: String, _ persona: String = "Test Studio") -> String {
        question(name, persona) + "\nAfter the user's Do It, call this tool again to make the edit."
    }

    // MARK: Without a grant

    func testEveryEditToolOnlyAsksWithoutAGrant() async throws {
        let before = try snapshot(wedding.folder)
        let state = (wedding.photos.map(\.id), wedding.tags, wedding.coverKey, wedding.originalsURL, wedding.name)
        for (name, arguments) in everyEdit(wedding) {
            XCTAssertEqual(registry.tools[name]?.mayNeedConfirmation, true, name)
            guard case .needsConfirmation(let pending) = try await call(name, arguments) else { XCTFail("\(name) ran without a grant"); continue }
            XCTAssertEqual(pending.summary, answer("Wedding"), name)
            XCTAssertEqual(library.artemisRequest?.summary, question("Wedding"), name)
            XCTAssertEqual(library.artemisRequest?.action, .allowGalleryEdits(wedding.id), name)
            _ = library.takeArtemisRequest() // put away without Don't, so the next call may ask
        }
        XCTAssertTrue(wedding.photos.allSatisfy { wedding.mark($0.id).isEmpty })
        XCTAssertEqual(state.0, wedding.photos.map(\.id))
        XCTAssertEqual(state.1, wedding.tags)
        XCTAssertEqual(state.2, wedding.coverKey)
        XCTAssertEqual(state.3, wedding.originalsURL)
        XCTAssertEqual(state.4, wedding.name)
        XCTAssertEqual(try snapshot(wedding.folder), before, "nothing on disk changed")
    }

    func testAnAskLeavesEveryFileByteForByteTheSame() async throws {
        let before = try snapshot(root)
        guard case .needsConfirmation = try await call("set_rating", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"], "rating": 3]) else {
            return XCTFail("ran without a grant")
        }
        XCTAssertEqual(try snapshot(root), before)
        XCTAssertFalse(library.artemisMayEdit(wedding.id))
    }

    func testReadToolsNeverAsk() async throws {
        for (name, arguments) in [("get_gallery", ["gallery": id(wedding)]), ("list_photos", ["gallery": id(wedding)]),
                                  ("get_publish_status", ["gallery": id(wedding)]), ("list_galleries", [:])] as [(String, [String: JSON])] {
            guard case .ok = try await call(name, arguments) else { XCTFail("\(name) asked"); continue }
            XCTAssertEqual(registry.tools[name]?.mayNeedConfirmation, false, name)
        }
        XCTAssertNil(library.artemisRequest, "nothing asked")
    }

    // MARK: Do It, per gallery, for 10 minutes

    func testDoItOpensTheGrantAndTheEditsThenRunAndReport() async throws {
        guard case .needsConfirmation = try await call("set_rating", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"], "rating": 4]) else {
            return XCTFail("ran without a grant")
        }
        XCTAssertFalse(ArtemisSwitches(values: ArtemisSwitches.Values()).ingest, "the ingest switch is off, and Do It does not look at it")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertTrue(library.artemisMayEdit(wedding.id))
        XCTAssertEqual(wedding.mark("Ceremony/A.jpg").rating, 0, "Do It opens the grant only; the asked edit is not done by it")
        guard case .ok(let content) = try await call("set_rating", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"], "rating": 4]) else {
            return XCTFail("asked inside the grant")
        }
        XCTAssertEqual(content["changed"]?.arrayValue?.first?["to"], 4)
        XCTAssertEqual(wedding.mark("Ceremony/A.jpg").rating, 4)
        let sidecar = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: wedding.sidecarURL)) as? [String: Any])
        XCTAssertEqual((sidecar["photos"] as? [String: [String: Any]])?["Ceremony/A.jpg"]?["rating"] as? Int, 4, "saved to gallery.json")
        for (name, arguments) in everyEdit(wedding) {
            guard case .ok = try await call(name, arguments) else { XCTFail("\(name) asked inside the grant"); continue }
        }
        XCTAssertEqual(wedding.name, "Renamed")
        XCTAssertNil(library.artemisRequest)
    }

    func testTheGrantIsForOneGalleryOnly() async throws {
        await library.grantArtemisEdits(wedding)
        guard case .ok = try await call("set_tags", ["gallery": id(wedding), "tags": ["Wedding"]]) else { return XCTFail("asked inside the grant") }
        guard case .needsConfirmation(let pending) = try await call("set_tags", ["gallery": id(portraits), "tags": ["Portrait"]]) else {
            return XCTFail("another gallery ran on the first one's grant")
        }
        XCTAssertEqual(pending.summary, answer("Portraits"))
        XCTAssertEqual(portraits.tags, [])
    }

    func testTheQuestionNamesThePersonaAndCutsTheName() async throws {
        let other = library.personas.add(name: "Other Studio", id: "other")
        let folder = root.appending(path: "Other/Wedding")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: folder.appending(path: "X.jpg"))
        let twin = library.add(folder, persona: other.id)
        guard case .needsConfirmation = try await call("set_tags", ["gallery": id(wedding), "tags": ["a"]]) else { return XCTFail("ran without a grant") }
        let first = try XCTUnwrap(library.takeArtemisRequest()?.summary)
        guard case .needsConfirmation = try await call("set_tags", ["gallery": id(twin), "tags": ["a"]]) else { return XCTFail("ran without a grant") }
        let second = try XCTUnwrap(library.takeArtemisRequest()?.summary)
        XCTAssertEqual(first, question("Wedding"))
        XCTAssertEqual(second, question("Wedding", "Other Studio"), "two galleries of one name in two personas read differently")

        // A long name with control and bidi characters: shown plain and cut as send_to_photobomb's question cuts it.
        wedding.name = "Evil\u{202E}fdp.jpg " + String(repeating: "x", count: 190)
        guard case .needsConfirmation(let pending) = try await call("set_tags", ["gallery": id(wedding), "tags": ["a"]]) else { return XCTFail("ran without a grant") }
        let cut = "Evilfdp.jpg " + String(repeating: "x", count: PhotoBomb.shownNameLength - 1 - 12) + "…"
        XCTAssertEqual(library.artemisRequest?.summary, question(cut))
        XCTAssertEqual(pending.summary, answer(cut))
        // ASK-UX-a: the only control character left is the line break between facts.
        XCTAssertFalse(pending.summary.unicodeScalars.contains { $0 != "\n" && ($0.properties.generalCategory == .format || $0.properties.generalCategory == .control) })
    }

    func testTheGrantRunsOnTheMonotonicClockNotTheWallClock() async throws {
        // Do It while the Mac's clock reads a day behind: the grant still lasts 10 minutes from now, no more, no less.
        XCTAssertNil(library.ask(ArtemisRequest(id: "g", summary: "s", action: .allowGalleryEdits(wedding.id))))
        let problem = await library.confirmArtemisRequest(now: Date().addingTimeInterval(-86_400))
        XCTAssertNil(problem)
        XCTAssertTrue(library.artemisMayEdit(wedding.id), "a wall clock set back does not end the grant")
        XCTAssertFalse(library.artemisMayEdit(wedding.id, at: .now.advanced(by: .seconds(ArtemisRequest.editGrant + 1))),
                       "nor stretch it past 10 minutes")
    }

    func testTheGrantEndsAfterTenMinutesAndARequestOlderThanThatOpensNone() async throws {
        let opened = ContinuousClock.now
        await library.grantArtemisEdits(wedding, at: opened)
        XCTAssertTrue(library.artemisMayEdit(wedding.id, at: opened.advanced(by: .seconds(ArtemisRequest.editGrant - 1))))
        XCTAssertFalse(library.artemisMayEdit(wedding.id, at: opened.advanced(by: .seconds(ArtemisRequest.editGrant + 1))))

        // Through the tools: a grant opened just over 10 minutes ago asks again.
        await library.grantArtemisEdits(portraits, at: opened.advanced(by: .seconds(-ArtemisRequest.editGrant - 1)))
        guard case .needsConfirmation = try await call("set_cover", ["gallery": id(portraits), "photo": "P2.jpg"]) else {
            return XCTFail("an expired grant still let it run")
        }
        XCTAssertNil(portraits.coverKey)
        _ = library.takeArtemisRequest()

        // Do It on a question that waited more than 10 minutes opens nothing: the expired grant above is left as it
        // was, not renewed (an opened grant would be live now).
        let before = library.artemisGalleryEdits[portraits.id]
        let asked = ArtemisRequest(id: "late", summary: "s", action: .allowGalleryEdits(portraits.id))
        XCTAssertNil(library.ask(asked))
        let late = await library.confirmArtemisRequest(now: Date().addingTimeInterval(ArtemisRequest.lifetime + 1))
        XCTAssertEqual(late, ArtemisRequest.expiredNote)
        XCTAssertEqual(library.artemisGalleryEdits[portraits.id], before, "the late Do It wrote no grant")
        XCTAssertFalse(library.artemisMayEdit(portraits.id))
    }

    // MARK: The shared request rules

    func testDontBlocksANewAskForAMinute() async throws {
        guard case .needsConfirmation = try await call("set_flag", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"], "flag": "reject"]) else {
            return XCTFail("ran without a grant")
        }
        library.declineArtemisRequest()
        XCTAssertFalse(library.artemisMayEdit(wedding.id))
        let again = await refusal("set_flag", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"], "flag": "reject"])
        XCTAssertTrue(again?.hasPrefix("The user said Don't a moment ago; nothing was asked.") == true, again ?? "asked")
        let other = await refusal("set_tags", ["gallery": id(portraits), "tags": ["x"]])
        XCTAssertTrue(other?.hasPrefix("The user said Don't a moment ago") == true, "the minute holds for every gallery: \(other ?? "asked")")
        XCTAssertNil(library.artemisRequest)
        XCTAssertNil(wedding.mark("Ceremony/A.jpg").flag)
        library.artemisDeclinedAt = Date().addingTimeInterval(-ArtemisRequest.askAgainAfter - 1)
        guard case .needsConfirmation = try await call("set_flag", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"], "flag": "reject"]) else {
            return XCTFail("positive control: after the minute it asks again")
        }
    }

    func testRequestsQueueWhateverAskedThem() async throws {
        guard case .needsConfirmation(let first) = try await call("set_cover", ["gallery": id(wedding), "photo": "Party/C.jpg"]) else {
            return XCTFail("ran without a grant")
        }
        // ASK-UX-b: another gallery's grant queues behind it; the same ask again is the same request.
        guard case .needsConfirmation(let second) = try await call("set_cover", ["gallery": id(portraits), "photo": "P2.jpg"]) else {
            return XCTFail("ran without a grant")
        }
        guard case .needsConfirmation(let again) = try await call("set_tags", ["gallery": id(portraits), "tags": ["x"]]) else {
            return XCTFail("ran without a grant")
        }
        XCTAssertEqual(again.id, second.id, "one grant request per gallery")
        XCTAssertTrue(again.summary.contains(ArtemisRequest.alreadyWaiting), again.summary)
        XCTAssertEqual(library.artemisRequest?.id, first.id, "the first still shows")
        XCTAssertEqual(library.artemisQueue.map(\.id), [second.id])

        // The check on a queued one does it, and leaves the one shown as it is.
        let problem = await library.approveQueuedArtemisRequest(id: second.id)
        XCTAssertNil(problem)
        XCTAssertTrue(library.artemisMayEdit(portraits.id))
        XCTAssertEqual(library.artemisRequest?.id, first.id)
        XCTAssertEqual(library.artemisOutcomes[second.id]?.state, .done)
        _ = library.takeArtemisRequest()

        // Under a sheet or alert it waits, and is shown once that closes.
        sheetOpen = true
        guard case .needsConfirmation(let held) = try await call("set_cover", ["gallery": id(wedding), "photo": "Party/C.jpg"]) else {
            return XCTFail("ran without a grant")
        }
        XCTAssertNil(library.artemisRequest)
        XCTAssertEqual(library.artemisQueue.map(\.id), [held.id])
        XCTAssertNil(wedding.coverKey)
    }

    func testTheQueueHoldsAHundredAndEachLivesSixHours() {
        // MULTI-b: 100 and 6 hours (were 50 and 2).
        XCTAssertEqual(ArtemisRequest.maxWaiting, 100)
        XCTAssertEqual(ArtemisRequest.lifetime, 6 * 60 * 60)
        XCTAssertTrue(ArtemisRequest.expiredNote.contains("6 hours"), ArtemisRequest.expiredNote)
        for n in 0..<ArtemisRequest.maxWaiting {
            XCTAssertNil(library.ask(ArtemisRequest(id: "r\(n)", summary: "s", action: .removeBackupDestination(id: "\(n)"))))
        }
        XCTAssertEqual(library.ask(ArtemisRequest(id: "over", summary: "s", action: .removeBackupDestination(id: "over"))), ArtemisRequest.full)
        XCTAssertEqual(library.waitingArtemisRequest(for: .removeBackupDestination(id: "7"))?.id, "r7", "the same ask is the one waiting")
        // Just short of six hours none has expired; past it every one has, queued or shown, and none is done.
        library.dropExpiredArtemisRequests(now: Date().addingTimeInterval(ArtemisRequest.lifetime - 60))
        XCTAssertEqual(library.artemisWaiting.count, ArtemisRequest.maxWaiting)
        library.dropExpiredArtemisRequests(now: Date().addingTimeInterval(ArtemisRequest.lifetime + 1))
        XCTAssertNil(library.artemisRequest)
        XCTAssertTrue(library.artemisQueue.isEmpty)
        XCTAssertEqual(library.artemisOutcomes["r0"]?.state, .expired)
        XCTAssertEqual(library.artemisOutcomes["r99"]?.state, .expired)
        // X on a queued one drops that one only.
        XCTAssertNil(library.ask(ArtemisRequest(id: "a", summary: "s", action: .removeBackupDestination(id: "a"))))
        XCTAssertNil(library.ask(ArtemisRequest(id: "b", summary: "s", action: .removeBackupDestination(id: "b"))))
        XCTAssertNil(library.ask(ArtemisRequest(id: "c", summary: "s", action: .removeBackupDestination(id: "c"))))
        library.declineQueuedArtemisRequest(id: "b")
        XCTAssertEqual(library.artemisWaiting.map(\.id), ["a", "c"])
        XCTAssertEqual(library.artemisOutcomes["b"]?.state, .declined)
    }

    /// MULTI-b: copy-only requests may be pre-ticked; listing and settings changes never are.
    func testApprovalsPreTickCopyOnlyAndCountTheRest() {
        let copy = ArtemisRequest(id: "copy", summary: "s", action: .setPhotoshootAbouts(AboutBatch(entries: [])))
        let backups = ArtemisRequest(id: "backups", summary: "s", action: .startBackups(BackupBatch(entries: [])))
        let grant = ArtemisRequest(id: "grant", summary: "s", action: .allowGalleryEdits(wedding.id))
        let remove = ArtemisRequest(id: "remove", summary: "s", action: .removeBackupDestination(id: "x"))
        let place = ArtemisRequest(id: "place", summary: "s", action: .storagePlace(.photographyVault, root))
        XCTAssertEqual([copy, backups].map(\.safety), [.copyOnly, .copyOnly])
        XCTAssertEqual([grant, remove, place].map(\.safety), [.listing, .listing, .listing])
        // Review fix: listing a photoshoot again is the inverse of forget, so a listing change too.
        XCTAssertEqual(ArtemisRequest(id: "r", summary: "s", action: .registerPhotoshoot(root)).safety, .listing)
        XCTAssertFalse(ArtemisRequest.Safety.destructive.preTicked)

        var approvals = ArtemisApprovals()
        approvals.sync([copy, grant, remove])
        XCTAssertEqual(approvals.ticked, ["copy"])
        XCTAssertEqual(approvals.confirmLabel([copy, grant, remove]), "Do It (1)")
        // A copy-only one arriving later is ticked; a listing one is not; one the user unticked stays unticked.
        approvals.toggle("copy")
        approvals.sync([copy, grant, remove, backups, place])
        XCTAssertEqual(approvals.ticked, ["backups"])
        approvals.toggle("grant")
        let all = [copy, grant, remove, backups, place]
        XCTAssertEqual(approvals.chosen(all).map(\.id), ["grant", "backups"], "list order")
        XCTAssertEqual(approvals.confirmLabel(all), "Do It (2, 1 needs a closer look)")
        approvals.selectAll()
        XCTAssertEqual(approvals.confirmLabel(all), "Do It (5, 3 need a closer look)")
        XCTAssertEqual(approvals.declineLabel(all), "Don't (5)")
        // Rows that leave the list leave the selection.
        approvals.sync([copy, place])
        XCTAssertEqual(approvals.ticked, ["copy", "place"])
        approvals.selectNone()
        XCTAssertTrue(approvals.chosen([copy, place]).isEmpty)
        approvals.toggle("gone")
        XCTAssertTrue(approvals.ticked.isEmpty, "a row not in the list can't be ticked")
    }

    /// ASK-UX-i: Return is Do It only when something is ticked and all of it is copy-only; else Later, never Don't.
    func testReturnIsDoItOnlyForCopyOnly() {
        XCTAssertEqual(ArtemisApprovals.returnKey([.copyOnly, .copyOnly], running: false), .doIt)
        XCTAssertEqual(ArtemisApprovals.returnKey([.copyOnly, .listing], running: false), .later)
        XCTAssertEqual(ArtemisApprovals.returnKey([.listing], running: false), .later)
        XCTAssertEqual(ArtemisApprovals.returnKey([.destructive], running: false), .later)
        XCTAssertEqual(ArtemisApprovals.returnKey([.copyOnly, .destructive], running: false), .later)
        XCTAssertEqual(ArtemisApprovals.returnKey([], running: false), .later)
        XCTAssertEqual(ArtemisApprovals.returnKey([.copyOnly], running: true), .none)
        // From the list's own ticks.
        let copy = ArtemisRequest(id: "copy", summary: "s", action: .setPhotoshootAbouts(AboutBatch(entries: [])))
        let grant = ArtemisRequest(id: "grant", summary: "s", action: .allowGalleryEdits(wedding.id))
        var approvals = ArtemisApprovals()
        approvals.sync([copy, grant])
        XCTAssertEqual(approvals.returnKey([copy, grant], running: false), .doIt)
        approvals.toggle("grant")
        XCTAssertEqual(approvals.returnKey([copy, grant], running: false), .later)
    }

    func testRowsSayAgeAndExpiry() {
        let asked = Date()
        let request = ArtemisRequest(id: "r", summary: "s", action: .allowGalleryEdits(wedding.id), asked: asked)
        XCTAssertEqual(request.age(at: asked.addingTimeInterval(30)), "asked just now")
        XCTAssertEqual(request.age(at: asked.addingTimeInterval(40 * 60)), "asked 40 m ago")
        XCTAssertEqual(request.expiry(at: asked.addingTimeInterval(40 * 60)), "expires in 5 h 20 m")
        XCTAssertEqual(request.expiry(at: asked.addingTimeInterval(ArtemisRequest.lifetime - 30)), "expires in under a minute")
        XCTAssertEqual(request.expiry(at: asked.addingTimeInterval(ArtemisRequest.lifetime + 30)), "expired")
        XCTAssertEqual(request.writes, "Lets the assistant edit the gallery for 10 minutes")
        let named = ArtemisRequest.galleryEditsQuestion(wedding.name, persona: nil)
        XCTAssertEqual(ArtemisRequest(id: "n", ask: named, action: .allowGalleryEdits(wedding.id)).photoshootName, PhotoBomb.cutName(wedding.name))
    }

    /// MULTI-b delta review: while a batch runs, a second batch and Don't wait. MULTI-c (ASK-UX-i): Later does not (the
    /// batch runs on behind it), and MULTI-c review: nor does expiry, since the batch's rows left the list at the click.
    func testWhileABatchRunsNothingElseActsOnTheList() async {
        XCTAssertNil(library.ask(ArtemisRequest(id: "a", summary: "s", action: .allowGalleryEdits(wedding.id))))
        XCTAssertNil(library.ask(ArtemisRequest(id: "b", summary: "s", action: .allowGalleryEdits(portraits.id))))
        library.artemisBatchRunning = true
        let problems = await library.approveArtemisRequests(["a", "b"])
        XCTAssertEqual(problems, [], "a second batch returns at once")
        XCTAssertNil(library.artemisOutcomes["a"])
        library.declineArtemisRequests(["a"])
        XCTAssertNil(library.artemisOutcomes["a"], "Don't is off")
        library.laterArtemisApprovals()
        XCTAssertTrue(library.artemisLater, "Later closes the list while it runs")
        library.artemisBatchRunning = false
    }

    /// MULTI-b delta review: a ticked row that is no longer waiting, or had expired when Do It was clicked, is reported.
    func testATickedRowNotDoneIsAlwaysReported() async {
        XCTAssertNil(library.ask(ArtemisRequest(id: "old", summary: "s", action: .allowGalleryEdits(wedding.id))))
        XCTAssertNil(library.ask(ArtemisRequest(id: "gone", summary: "s", action: .allowGalleryEdits(portraits.id))))
        library.declineArtemisRequests(["gone"])
        let problems = await library.approveArtemisRequests(["old", "gone", "never"], now: Date().addingTimeInterval(ArtemisRequest.lifetime + 1))
        XCTAssertEqual(problems, [ArtemisRequest.expiredNote, ArtemisRequest.noLongerWaiting, ArtemisRequest.noLongerWaiting])
        XCTAssertEqual(library.artemisBatchProblems, problems)
        XCTAssertFalse(library.artemisMayEdit(wedding.id))
        XCTAssertEqual(library.artemisOutcomes["old"]?.state, .expired)
    }

    /// Review fix: the last batch's problems go once the list has emptied and a new request arrives.
    func testOldProblemsNeverShowOnALaterList() {
        library.artemisBatchProblems = ["yesterday"]
        XCTAssertNil(library.ask(ArtemisRequest(id: "new", summary: "s", action: .allowGalleryEdits(wedding.id))))
        XCTAssertEqual(library.artemisBatchProblems, [])
        library.artemisBatchProblems = ["today"]
        XCTAssertNil(library.ask(ArtemisRequest(id: "more", summary: "s", action: .allowGalleryEdits(portraits.id))))
        XCTAssertEqual(library.artemisBatchProblems, ["today"], "kept while the list still has rows")
    }

    /// Review fix: the shown row left unticked stays shown; a queued one ticked is done through the queued path.
    func testDoItWithTheShownRowUnticked() async {
        XCTAssertNil(library.ask(ArtemisRequest(id: "shown", summary: "s", action: .allowGalleryEdits(wedding.id))))
        XCTAssertNil(library.ask(ArtemisRequest(id: "queued", summary: "s", action: .allowGalleryEdits(portraits.id))))
        let problems = await library.approveArtemisRequests(["queued"])
        XCTAssertEqual(problems, [])
        XCTAssertEqual(library.artemisRequest?.id, "shown")
        XCTAssertTrue(library.artemisQueue.isEmpty)
        XCTAssertTrue(library.artemisMayEdit(portraits.id))
        XCTAssertFalse(library.artemisMayEdit(wedding.id))
        XCTAssertEqual(library.artemisOutcomes["queued"]?.state, .done)
        XCTAssertNil(library.artemisOutcomes["shown"])
    }

    /// MULTI-b: Do It (n) runs each ticked one, in list order, through its own path; Don't (n) drops each; Later keeps
    /// them all waiting until Artemis (n) opens the list again.
    func testDoItAndDontAnswerTheTickedOnes() async {
        let first = ArtemisRequest(id: "first", summary: "s", action: .allowGalleryEdits(wedding.id))
        let second = ArtemisRequest(id: "second", summary: "s", action: .allowGalleryEdits(portraits.id))
        let gone = ArtemisRequest(id: "gone", summary: "s", action: .removeBackupDestination(id: "not-there"))
        let left = ArtemisRequest(id: "left", summary: "s", action: .removeBackupDestination(id: "left"))
        for request in [first, second, gone, left] { XCTAssertNil(library.ask(request)) }
        XCTAssertEqual(library.artemisRequest?.id, "first")

        // The ticks live in the Library: none of these is copy-only, so none is ticked, and a choice survives Later.
        XCTAssertTrue(library.artemisApprovals.ticked.isEmpty)
        library.artemisApprovals.selectAll()
        library.artemisApprovals.toggle("left")
        library.artemisLater = true
        XCTAssertEqual(library.artemisWaiting.count, 4, "Later answers nothing")
        library.showArtemisApprovals()
        XCTAssertFalse(library.artemisLater)
        XCTAssertEqual(library.artemisApprovals.chosen(library.artemisWaiting).map(\.id), ["first", "second", "gone"])

        let problems = await library.approveArtemisRequests(["first", "second", "gone"])
        XCTAssertEqual(problems, ["That backup destination is not there any more, so nothing was changed."])
        XCTAssertTrue(library.artemisMayEdit(wedding.id))
        XCTAssertTrue(library.artemisMayEdit(portraits.id))
        XCTAssertEqual(library.artemisOutcomes["first"]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes["second"]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes["gone"]?.state, .failed)
        XCTAssertEqual(library.artemisWaiting.map(\.id), ["left"])

        library.declineArtemisRequests(["left"])
        XCTAssertTrue(library.artemisWaiting.isEmpty)
        XCTAssertEqual(library.artemisOutcomes["left"]?.state, .declined)

        library.artemisApprovals.sync(library.artemisWaiting)
        XCTAssertTrue(library.artemisApprovals.ticked.isEmpty, "answered rows leave the ticks")

        // Later holds only the list it was pressed on: the first ask after it emptied opens the list again.
        library.artemisLater = true
        library.artemisDeclinedAt = nil
        XCTAssertNil(library.ask(ArtemisRequest(id: "new", summary: "s", action: .removeBackupDestination(id: "new"))))
        XCTAssertFalse(library.artemisLater)
    }

    /// ASK-UX-d: get_request follows a request from shown or queued to how it ended.
    func testGetRequestSaysWhatBecameOfARequest() async throws {
        func state(_ id: String) async throws -> JSON {
            guard case let .ok(out) = try await call("get_request", ["id": .string(id)]) else { XCTFail("get_request asked"); return .null }
            return out
        }
        guard case .needsConfirmation(let first) = try await call("set_cover", ["gallery": id(wedding), "photo": "Party/C.jpg"]),
              case .needsConfirmation(let second) = try await call("set_cover", ["gallery": id(portraits), "photo": "P2.jpg"]) else {
            return XCTFail("ran without a grant")
        }
        let shown = try await state(first.id)
        XCTAssertEqual(shown["state"]?.stringValue, "shown")
        XCTAssertEqual(shown["ahead"], 0)
        XCTAssertTrue(shown["question"]?.stringValue?.contains("Wedding") == true)
        XCTAssertNotNil(shown["expires_at"]?.stringValue)
        let queued = try await state(second.id)
        XCTAssertEqual(queued["state"]?.stringValue, "queued")
        XCTAssertEqual(queued["ahead"], 1)

        library.declineArtemisRequest()
        let declined = try await state(first.id), next = try await state(second.id)
        XCTAssertEqual(declined["state"]?.stringValue, "declined")
        XCTAssertEqual(next["state"]?.stringValue, "shown")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let done = try await state(second.id)
        XCTAssertEqual(done["state"]?.stringValue, "done")
        XCTAssertEqual(done["note"], .null)
        XCTAssertNotNil(done["at"]?.stringValue)
        let unknown = try await state("no-such-request")
        XCTAssertEqual(unknown["state"]?.stringValue, "unknown")
        let blank = await refusal("get_request", ["id": " "])
        XCTAssertNotNil(blank)
    }

    // MARK: MULTI-c: the runner

    /// Fake rows that end when the test says: each held row waits on its own gate.
    @MainActor
    private final class Gates {
        var log: [String] = []
        var held: Set<String> = []
        var ends: [String: ArtemisRunner.End] = [:]
        private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

        func run(_ request: ArtemisRequest) async -> ArtemisRunner.End {
            log.append("start " + request.id)
            if held.contains(request.id) { await withCheckedContinuation { waiting[request.id] = $0 } }
            log.append("end " + request.id)
            return ends[request.id] ?? .done
        }

        func release(_ id: String) { waiting.removeValue(forKey: id)?.resume() }
        var started: [String] { log.filter { $0.hasPrefix("start ") }.map { String($0.dropFirst(6)) } }
    }

    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    private let shootA = URL(fileURLWithPath: "/fake/a")
    private let shootB = URL(fileURLWithPath: "/fake/b")
    private let card = URL(fileURLWithPath: "/fake/card")

    private func vault(_ id: String) -> ArtemisRequest { ArtemisRequest(id: id, summary: id, action: .startBackups(BackupBatch(entries: []))) }
    private func ingest(_ id: String, _ shoot: URL) -> ArtemisRequest { ArtemisRequest(id: id, summary: id, action: .ingest(shoot: shoot, source: card)) }
    private func named(_ id: String, _ shoot: URL) -> ArtemisRequest {
        ArtemisRequest(id: id, summary: id, action: .copyOriginalsNamed(NamedCopy(shoot: shoot, source: card, names: ["x"], files: [])))
    }
    /// Copy-only and in no chain: runs at once.
    private func quick(_ id: String) -> ArtemisRequest { ArtemisRequest(id: id, summary: id, action: .setPhotoshootAbouts(AboutBatch(entries: []))) }
    /// A listing change: a barrier.
    private func listing(_ id: String) -> ArtemisRequest { ArtemisRequest(id: id, summary: id, action: .removeBackupDestination(id: id)) }
    private func backUp(_ id: String, _ shoot: URL) -> ArtemisRequest {
        ArtemisRequest(id: id, summary: id, action: .startBackup(shoot: shoot, destination: PhotographyVault.destinationID, going: [PhotographyVault.destinationID]))
    }

    func testChainKeys() {
        XCTAssertEqual(vault("v").chain, "vault")
        XCTAssertEqual(ArtemisRequest(id: "c", summary: "s", action: .completeToVault(shoot: shootA)).chain, "vault")
        XCTAssertEqual(ArtemisRequest(id: "b", summary: "s", action: .startBackup(shoot: shootA, destination: nil, going: [])).chain, "vault")
        XCTAssertEqual(ingest("i", shootA).chain, named("n", shootA).chain, "ingest and named copy share the photoshoot's chain")
        XCTAssertNotEqual(ingest("i", shootA).chain, ingest("j", shootB).chain)
        XCTAssertNil(quick("x").chain)
        XCTAssertNil(listing("l").chain)
        XCTAssertTrue(listing("l").isBarrier)
        XCTAssertFalse(quick("x").isBarrier)
        XCTAssertTrue(ArtemisRequest(id: "m", summary: "s", action: .migrateOriginals(shoot: shootA, destination: card)).isBarrier)
        XCTAssertNil(ArtemisRequest(id: "a", summary: "s", action: .setPhotoshootAbouts(AboutBatch(entries: []))).chain)
        XCTAssertNil(ArtemisRequest(id: "g", summary: "s", action: .allowGalleryEdits(wedding.id)).chain)
    }

    /// Rows of one chain wait for the one before to end; other chains and rows in none run at once.
    func testChainsRunInOrderAndSideBySide() async {
        let gates = Gates()
        gates.held = ["v1", "v2", "a1", "a2", "b1"]
        let runner = ArtemisRunner([vault("v1"), ingest("a1", shootA), quick("x"), vault("v2"), named("a2", shootA), ingest("b1", shootB)], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(Set(gates.started), ["v1", "a1", "x", "b1"], "one per chain, and the row in none")
        XCTAssertEqual(runner.row("x")?.state, .done)
        XCTAssertEqual(runner.row("v1")?.state, .running)
        XCTAssertEqual(runner.row("v2")?.state, .waiting)
        XCTAssertEqual(runner.row("a2")?.state, .waiting)
        XCTAssertEqual(runner.left, 5)

        gates.release("a1")
        await settle()
        XCTAssertEqual(runner.row("a2")?.state, .running, "the photoshoot's next starts once its ingest ends")
        XCTAssertEqual(runner.row("v2")?.state, .waiting, "the Vault chain still waits for its own")
        gates.release("v1")
        await settle()
        XCTAssertEqual(runner.row("v2")?.state, .running)
        XCTAssertLessThan(gates.log.firstIndex(of: "end v1")!, gates.log.firstIndex(of: "start v2")!)
        for id in ["v2", "a2", "b1"] { gates.release(id) }
        await done.value
        XCTAssertEqual(runner.rows.map(\.state), Array(repeating: .done, count: 6))
        XCTAssertEqual(runner.left, 0)
    }

    /// A failure stops only its own chain: the rows after it there are not started; other chains carry on.
    func testAFailureStopsOnlyItsOwnChain() async {
        let gates = Gates()
        gates.ends = ["v1": .failed("The Vault went offline."), "a1": .dropped("Nothing is left to copy.")]
        var skipped: [String] = []
        let runner = ArtemisRunner([vault("v1"), ingest("a1", shootA), vault("v2"), quick("x"), vault("v3"), named("a2", shootA)], run: gates.run)
        runner.skipped = { skipped.append($0.id) }
        await runner.start()
        XCTAssertEqual(runner.row("v1")?.state, .failed)
        XCTAssertEqual(runner.row("v2")?.state, .notStarted)
        XCTAssertEqual(runner.row("v3")?.state, .notStarted)
        XCTAssertEqual(runner.row("x")?.state, .done)
        XCTAssertEqual(runner.row("a1")?.state, .dropped)
        XCTAssertEqual(runner.row("a2")?.state, .done, "a dropped row (nothing to do) does not stop its chain")
        XCTAssertFalse(gates.started.contains("v2"))
        XCTAssertEqual(skipped, ["v2", "v3"])
        XCTAssertEqual(runner.problem("v1"), "The Vault went offline.")
        XCTAssertEqual(runner.problem("v2"), ArtemisRunner.notStarted(after: "v1"))
        XCTAssertNil(runner.problem("x"))
    }

    /// Quitting: nothing more starts; the rows still waiting are dropped and recorded.
    func testQuitDropsWhatHasNotStarted() async {
        let gates = Gates()
        gates.held = ["v1"]
        var skipped: [ArtemisRunner.Row] = []
        let runner = ArtemisRunner([vault("v1"), vault("v2"), vault("v3")], run: gates.run)
        runner.skipped = { skipped.append($0) }
        let done = Task { await runner.start() }
        await settle()
        runner.quit()
        XCTAssertEqual(skipped.map(\.id), ["v2", "v3"])
        XCTAssertEqual(skipped.map(\.state), [.dropped, .dropped])
        gates.release("v1")
        await done.value
        XCTAssertEqual(gates.started, ["v1"], "nothing more started")
        XCTAssertEqual(runner.row("v1")?.state, .done, "the one running carries on to its end")
        XCTAssertEqual(runner.problem("v2"), ArtemisRunner.quitNote)
    }

    /// Through the Library: the ticked rows leave the list at the click; get_request says approved, then running, then
    /// how it ended; Later stays open; the badge counts what still runs; problems in list order; quit records dropped.
    func testDoItRunsTheTickedRowsInTheBackground() async throws {
        let gates = Gates()
        gates.held = ["v1", "v2"]
        gates.ends = ["v1": .failed("It was stopped before the end.")]
        library.artemisRunSeam = { [unowned self] request in
            let end = await gates.run(request)
            switch end {
            case .done: self.library.finishArtemisRequest(request.id, .done, nil)
            case let .failed(note): self.library.finishArtemisRequest(request.id, .failed, note)
            case let .dropped(note): self.library.finishArtemisRequest(request.id, .dropped, note)
            }
            return end
        }
        for request in [vault("v1"), vault("v2"), listing("x"), listing("left")] { XCTAssertNil(library.ask(request)) }
        func state(_ id: String) async throws -> String? {
            guard case let .ok(out) = try await call("get_request", ["id": .string(id)]) else { return nil }
            return out["state"]?.stringValue
        }
        let batch = Task { await library.approveArtemisRequests(["v1", "v2", "x", "gone"]) }
        await settle()
        XCTAssertEqual(library.artemisWaiting.map(\.id), ["left"], "taken off the list at the click")
        let running = try await state("v1")
        let approved = try await state("v2")
        let shownLeft = try await state("left")
        XCTAssertEqual(running, "running")
        XCTAssertEqual(approved, "approved")
        XCTAssertEqual(shownLeft, "shown")
        XCTAssertEqual(library.artemisBadge, "Assistant (1 waiting, 1 running, 2 to start)")
        XCTAssertEqual(library.waitingArtemisRequest(for: vault("again").action)?.id, "v2", "the same ask again is the row approved, not the one running")
        library.laterArtemisApprovals()
        XCTAssertTrue(library.artemisLater, "Later while it runs")
        library.declineArtemisRequests(["left"])
        XCTAssertNil(library.artemisOutcomes["left"], "Don't waits for the batch")

        gates.release("v1")
        let problems = await batch.value
        XCTAssertEqual(problems, ["It was stopped before the end.", ArtemisRunner.notStarted(after: "v1"), ArtemisRequest.noLongerWaiting])
        XCTAssertEqual(library.artemisBatchProblems, problems)
        let failed = try await state("v1")
        let notStarted = try await state("v2")
        let done = try await state("x")
        XCTAssertEqual(failed, "failed")
        XCTAssertEqual(notStarted, "dropped")
        XCTAssertEqual(done, "done")
        XCTAssertEqual(library.artemisOutcomes["v2"]?.note, ArtemisRunner.notStarted(after: "v1"))
        XCTAssertEqual(library.artemisBadge, "Assistant (1)")
        XCTAssertFalse(gates.started.contains("v2"))
    }

    func testQuittingMidBatchRecordsTheUnstartedAsDropped() async {
        let gates = Gates()
        gates.held = ["v1"]
        library.artemisRunSeam = { await gates.run($0) }
        for request in [vault("v1"), vault("v2")] { XCTAssertNil(library.ask(request)) }
        let batch = Task { await library.approveArtemisRequests(["v1", "v2"]) }
        await settle()
        NotificationCenter.default.post(name: Library.willTerminate, object: nil)
        XCTAssertEqual(library.artemisOutcomes["v2"]?.state, .dropped)
        XCTAssertEqual(library.artemisOutcomes["v2"]?.note, ArtemisRunner.quitNote)
        gates.release("v1")
        let problems = await batch.value
        XCTAssertEqual(problems, [ArtemisRunner.quitNote])
    }

    /// Expiry is as before (one `now` at the click); MULTI-c delta review: the same ask again while its row runs is a
    /// new request (a backup asked again backs up what was added since).
    func testExpiryAndDedupeAreUnchangedByTheRunner() async {
        let gates = Gates()
        gates.held = ["v1"]
        library.artemisRunSeam = { await gates.run($0) }
        let old = ArtemisRequest(id: "old", summary: "s", action: .removeBackupDestination(id: "old"), asked: Date().addingTimeInterval(-ArtemisRequest.lifetime - 5))
        XCTAssertNil(library.ask(vault("v1"), holdBack: true))
        library.artemisQueue.insert(old, at: 0)
        let batch = Task { await library.approveArtemisRequests(["old", "v1"], now: Date()) }
        await settle()
        XCTAssertNil(library.waitingArtemisRequest(for: vault("v1").action), "running: asked again it is a new request")
        gates.release("v1")
        let problems = await batch.value
        XCTAssertEqual(problems, [ArtemisRequest.expiredNote])
        XCTAssertEqual(library.artemisOutcomes["old"]?.state, .expired)
        XCTAssertFalse(gates.started.contains("old"))
    }

    /// MULTI-c review: the expiry of what still waits goes on while a batch runs.
    func testWaitingRowsStillExpireWhileABatchRuns() {
        XCTAssertNil(library.ask(ArtemisRequest(id: "a", summary: "s", action: .allowGalleryEdits(wedding.id))))
        library.artemisBatchRunning = true
        library.dropExpiredArtemisRequests(now: Date().addingTimeInterval(ArtemisRequest.lifetime + 1))
        XCTAssertTrue(library.artemisWaiting.isEmpty)
        XCTAssertEqual(library.artemisOutcomes["a"]?.state, .expired)
        library.artemisBatchRunning = false
    }

    /// A listing or setting change is a barrier: it waits for every row before it, and every row after waits for it.
    func testABarrierWaitsForEverythingBeforeAndHoldsEverythingAfter() async {
        let gates = Gates()
        gates.held = ["v", "l"]
        let runner = ArtemisRunner([backUp("v", shootA), listing("l"), quick("q"), ingest("i", shootB)], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(gates.started, ["v"], "[backup A, forget or change a setting]: the change waits for the backup")
        gates.release("v")
        await settle()
        XCTAssertEqual(gates.started, ["v", "l"])
        XCTAssertEqual(runner.row("q")?.state, .waiting, "rows after a barrier wait for it")
        gates.release("l")
        await done.value
        XCTAssertEqual(gates.started, ["v", "l", "q", "i"], "then in list order")
    }

    /// [ingest A, back up A]: the backup waits for the ingest into A to end (else it is refused and takes the Vault
    /// chain with it); another photoshoot's backup does not.
    func testABackupWaitsForAnEarlierIngestOfItsPhotoshoot() async {
        let gates = Gates()
        gates.held = ["i"]
        let runner = ArtemisRunner([ingest("i", shootA), backUp("bb", shootB), backUp("ba", shootA)], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(Set(gates.started), ["i", "bb"])
        XCTAssertEqual(runner.row("ba")?.state, .waiting)
        gates.release("i")
        await done.value
        XCTAssertLessThan(gates.log.firstIndex(of: "end i")!, gates.log.firstIndex(of: "start ba")!)
        XCTAssertEqual(runner.rows.map(\.state), [.done, .done, .done])
    }

    /// [back up B, back up A, migrate A]: migrate (a barrier) waits for both backups.
    func testMigrateWaitsForTheBackupsBeforeIt() async {
        let gates = Gates()
        gates.held = ["bb", "ba"]
        let migrate = ArtemisRequest(id: "m", summary: "m", action: .migrateOriginals(shoot: shootA, destination: card))
        let runner = ArtemisRunner([backUp("bb", shootB), backUp("ba", shootA), migrate], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(gates.started, ["bb"], "the Vault chain: one at a time")
        gates.release("bb")
        await settle()
        XCTAssertEqual(gates.started, ["bb", "ba"])
        XCTAssertEqual(runner.row("m")?.state, .waiting)
        gates.release("ba")
        await done.value
        XCTAssertEqual(gates.started, ["bb", "ba", "m"])
    }

    /// Two copy-only rows of one photoshoot keep their order; copy-only rows of others run at once.
    func testCopyOnlyRowsOfOnePhotoshootKeepTheirOrder() async {
        let gates = Gates()
        gates.held = ["one"]
        let about = { (id: String, shoot: URL) in
            ArtemisRequest(id: id, summary: id, action: .setPhotoshootAbout(shoot: shoot, ArtemisRequest.AboutChange(name: .init(old: "x", new: id))))
        }
        let runner = ArtemisRunner([about("one", shootA), about("other", shootB), about("two", shootA)], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(gates.started, ["one", "other"])
        gates.release("one")
        await done.value
        XCTAssertEqual(gates.started, ["one", "other", "two"])
    }

    // MARK: MULTI-c delta review

    /// Stop backup and the edit grant are not barriers: [back up B, stop backup A, edit grant] stop and grant at once.
    func testStopBackupAndTheEditGrantDoNotWaitForUnrelatedRows() async {
        let gates = Gates()
        gates.held = ["bb"]
        let stop = ArtemisRequest(id: "stop", summary: "stop", action: .stopBackup(shoot: shootA, jobs: []))
        let grant = ArtemisRequest(id: "grant", summary: "grant", action: .allowGalleryEdits(wedding.id))
        XCTAssertFalse(stop.isBarrier)
        XCTAssertFalse(grant.isBarrier)
        XCTAssertEqual(stop.safety, .listing, "still orange in the list")
        let runner = ArtemisRunner([backUp("bb", shootB), stop, grant], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(gates.started, ["bb", "stop", "grant"])
        XCTAssertEqual(runner.row("stop")?.state, .done)
        gates.release("bb")
        await done.value
    }

    /// [ingest A fails, back up A]: the backup is not started; a barrier after the failure still runs.
    func testARowAfterAFailureOnItsPhotoshootIsNotStarted() async {
        let gates = Gates()
        gates.ends = ["i": .failed("The card went away during the copy.")]
        var skipped: [String] = []
        let runner = ArtemisRunner([ingest("i", shootA), backUp("ba", shootA), backUp("bb", shootB), listing("l")], run: gates.run)
        runner.skipped = { skipped.append($0.id) }
        await runner.start()
        XCTAssertEqual(runner.row("ba")?.state, .notStarted)
        XCTAssertEqual(runner.problem("ba"), ArtemisRunner.notStarted(after: "i"))
        XCTAssertEqual(runner.row("bb")?.state, .done, "another photoshoot carries on")
        XCTAssertEqual(runner.row("l")?.state, .done, "a barrier after a failure still runs")
        XCTAssertEqual(skipped, ["ba"])
    }

    /// Rows that would race on one record run one after another: licence changes, a new photoshoot's name.
    func testRowsOnOneRecordRunOneAfterAnother() async {
        let gates = Gates()
        gates.held = ["buyer", "new1"]
        let buyer = ArtemisRequest(id: "buyer", summary: "buyer", action: .ensureBuyer(name: "Acme", category: .agency))
        let grant = ArtemisRequest(id: "grant", summary: "grant", action: .grantLicences(LicenceBatch(groups: [])))
        let new = { (id: String) in
            ArtemisRequest(id: id, summary: id, action: .createPhotoshoot(.init(persona: "p", name: "Same Name", kind: .portfolio, client: nil, workbench: nil)))
        }
        let runner = ArtemisRunner([buyer, grant, new("new1"), new("new2")], run: gates.run)
        let done = Task { await runner.start() }
        await settle()
        XCTAssertEqual(gates.started, ["buyer", "new1"], "the grant waits for the buyer; the second photoshoot of that name for the first")
        gates.release("buyer")
        gates.release("new1")
        await done.value
        XCTAssertEqual(gates.started, ["buyer", "new1", "grant", "new2"])
    }

    // MARK: MULTI-c third review

    private func grantTo(_ id: String, _ buyer: String) -> ArtemisRequest {
        let ask = LicenceGrant.Ask(shoot: shootA, items: [], buyer: buyer, kind: "k", date: "2026-12-12")
        let grant = LicenceGrant(ask: ask, buyerID: nil, buyerName: buyer, buyerCategory: .agency, items: [])
        return ArtemisRequest(id: id, summary: id, action: .grantLicences(LicenceBatch(groups: [grant])))
    }

    /// A stop is never held back: not by an earlier failure on its photoshoot, nor by an earlier barrier.
    func testAStopRunsAfterAFailureAndPastABarrier() async {
        let gates = Gates()
        gates.ends = ["i": .failed("The card went away during the copy.")]
        let stopA = ArtemisRequest(id: "stop", summary: "stop", action: .stopBackup(shoot: shootA, jobs: []))
        let first = ArtemisRunner([ingest("i", shootA), stopA], run: gates.run)
        await first.start()
        XCTAssertEqual(first.row("stop")?.state, .done, "[ingest A fails, stop backup A]: the stop runs")

        let held = Gates()
        held.held = ["bb", "l"]
        let second = ArtemisRunner([backUp("bb", shootB), listing("l"), stopA], run: held.run)
        let done = Task { await second.start() }
        await settle()
        XCTAssertEqual(held.started, ["bb", "stop"], "[back up B, a setting, stop A]: the stop does not wait for the barrier")
        held.release("bb")
        await settle()
        held.release("l")
        await done.value
    }

    /// Barriers check their own failure keys: the Vault chain and their photoshoot; one with none still runs.
    func testABarrierAfterAFailureOnItsKeysIsNotStarted() async {
        let gates = Gates()
        gates.ends = ["ba": .failed("It was stopped before the end."), "i": .failed("The card went away during the copy.")]
        let sendB = ArtemisRequest(id: "sendB", summary: "sendB", action: .completeToVault(shoot: shootB))
        let migrateA = ArtemisRequest(id: "migrateA", summary: "migrateA", action: .migrateOriginals(shoot: shootA, destination: card))
        let first = ArtemisRunner([backUp("ba", shootA), sendB, listing("l")], run: gates.run)
        await first.start()
        XCTAssertEqual(first.row("sendB")?.state, .notStarted, "[back up A fails, Send Finals to Vault B]: the Vault chain stops")
        XCTAssertEqual(first.row("l")?.state, .done, "a barrier with no failure keys still runs")
        let second = ArtemisRunner([ingest("i", shootA), migrateA], run: gates.run)
        await second.start()
        XCTAssertEqual(second.row("migrateA")?.state, .notStarted, "[ingest A fails, migrate A]: no migrate of a partial ingest")
    }

    /// Failure keys are narrower than the ordering keys.
    func testFailureMarksOnlyWhatItCouldHaveBroken() async {
        let gates = Gates()
        let about = ArtemisRequest(id: "about", summary: "about", action: .setPhotoshootAbout(shoot: shootA, ArtemisRequest.AboutChange(name: .init(old: "a", new: "b"))))
        gates.ends = ["about": .failed("refused"), "gx": .failed("refused")]
        let first = ArtemisRunner([about, backUp("ba", shootA), ingest("ia", shootA)], run: gates.run)
        await first.start()
        XCTAssertEqual(first.rows.map(\.state), [.failed, .done, .done], "a refused About stops no backup or ingest")
        let second = ArtemisRunner([grantTo("gx", "Acme"), grantTo("gy", "Other"), grantTo("gx2", " ACME ")], run: gates.run)
        await second.start()
        XCTAssertEqual(second.row("gy")?.state, .done, "another buyer's grant carries on")
        XCTAssertEqual(second.row("gx2")?.state, .notStarted, "the same buyer's (trimmed, any case) does not")
    }

    /// A batch of backups marks only the photoshoots that failed in it (Library's `failed`), plus the Vault chain.
    func testAFailedBackupBatchMarksOnlyItsFailedPhotoshoots() async {
        let gates = Gates()
        gates.ends = ["batch": .failed("Stopped")]
        let entries = [shootA, shootB].map { BackupBatch.Entry(asked: $0.lastPathComponent, shoot: $0, destination: PhotographyVault.destinationID) }
        let batch = ArtemisRequest(id: "batch", summary: "batch", action: .startBackups(BackupBatch(entries: entries)))
        let runner = ArtemisRunner([batch, ingest("ia", shootA), ingest("ib", shootB)], run: gates.run)
        runner.failed = { _ in ["chain:vault", ArtemisRequest.folderKey(self.shootB)] }
        await runner.start()
        XCTAssertEqual(runner.row("ia")?.state, .done)
        XCTAssertEqual(runner.row("ib")?.state, .notStarted)
    }

    // MARK: MULTI nits

    private func batchOf(_ id: String, _ shoots: [URL]) -> ArtemisRequest {
        let entries = shoots.map { BackupBatch.Entry(asked: $0.lastPathComponent, shoot: $0, destination: PhotographyVault.destinationID) }
        return ArtemisRequest(id: id, summary: id, action: .startBackups(BackupBatch(entries: entries)))
    }

    /// The Library's own hook: a failed batch marks the photoshoots that failed and those never started after them,
    /// not the ones it backed up; any other request, or a batch with no sequence of its own, marks its failureKeys.
    func testTheLibrarysFailureHookMarksTheFailedAndTheNotRun() throws {
        let shootC = URL(fileURLWithPath: "/fake/c")
        let steps = [shootC, shootA, shootB].map { BackupSequence.Step(shoot: $0, destination: PhotographyVault.destinationID, going: []) }
        let notA = shootA
        let sequence = BackupSequence(request: "batch", steps: steps, start: { step in
            guard step.shoot != notA else { throw ToolError("A did not start.") }
            return UUID()
        }, busy: { _ in false })
        sequence.advance()
        sequence.ended(job: try XCTUnwrap(sequence.running?.job), failure: nil)
        XCTAssertEqual(sequence.done, [shootC])
        XCTAssertEqual(sequence.failed.map(\.shoot), [shootA])
        XCTAssertEqual(sequence.notRun.map(\.shoot), [shootB])
        library.artemisBackupSequence = sequence
        let batch = batchOf("batch", [shootC, shootA, shootB])
        XCTAssertEqual(library.artemisFailureMarks(batch), ["chain:vault", ArtemisRequest.folderKey(shootA), ArtemisRequest.folderKey(shootB)],
                       "C was backed up: not marked")
        let other = batchOf("other", [shootC, shootA, shootB])
        XCTAssertEqual(library.artemisFailureMarks(other), other.failureKeys, "not this sequence's batch: every key")
        XCTAssertEqual(library.artemisFailureMarks(ingest("i", shootA)), ingest("i", shootA).failureKeys)
        library.artemisBackupSequence = nil
        XCTAssertEqual(library.artemisFailureMarks(batch), batch.failureKeys, "no sequence: every key")
    }

    /// Through Do It (n): after that batch fails, rows on A and B are not started, a row on C runs.
    func testAFailedBatchStopsRowsOnItsNotRunPhotoshootsThroughTheLibrary() async {
        let shootC = URL(fileURLWithPath: "/fake/c")
        let sequence = BackupSequence(request: "batch", steps: [shootA, shootB].map { BackupSequence.Step(shoot: $0, destination: PhotographyVault.destinationID, going: []) },
                                      start: { _ in throw ToolError("did not start") }, busy: { _ in false })
        sequence.advance()
        library.artemisBackupSequence = sequence
        let gates = Gates()
        gates.ends = ["batch": .failed("A did not start.")]
        library.artemisRunSeam = { await gates.run($0) }
        for request in [batchOf("batch", [shootA, shootB, shootC]), ingest("ia", shootA), ingest("ib", shootB), ingest("ic", shootC)] {
            XCTAssertNil(library.ask(request))
        }
        _ = await library.approveArtemisRequests(["batch", "ia", "ib", "ic"])
        XCTAssertEqual(library.artemisRunner?.row("ia")?.state, .notStarted)
        XCTAssertEqual(library.artemisRunner?.row("ib")?.state, .notStarted, "never backed up: a not-run photoshoot is marked")
        XCTAssertEqual(library.artemisRunner?.row("ic")?.state, .done, "only a stand-in's steps; C is not in it")
    }

    /// The edit grant is never stopped by an earlier failure, even with every key marked.
    func testTheEditGrantIsNeverStoppedByAFailure() async {
        let gates = Gates()
        gates.ends = ["i": .failed("The card went away during the copy.")]
        let grant = ArtemisRequest(id: "grant", summary: "grant", action: .allowGalleryEdits(wedding.id))
        let runner = ArtemisRunner([ingest("i", shootA), grant], run: gates.run)
        let a = shootA
        runner.failed = { _ in ["chain:vault", "chain:photoshoot:" + a.path, ArtemisRequest.folderKey(a), "licences"] }
        await runner.start()
        XCTAssertEqual(runner.row("grant")?.state, .done)
    }

    /// The row keys are worked out once when the runner is made; a row's cached failure keys are its request's.
    func testRowsCarryTheirFailureKeys() {
        let rows = ArtemisRunner([ingest("i", shootA), backUp("b", shootB), quick("q")]) { _ in .done }.rows
        XCTAssertEqual(rows.map(\.failureKeys), [ingest("i", shootA).failureKeys, backUp("b", shootB).failureKeys, []])
    }

    func testNameAndFolderKeysAreNormalised() {
        XCTAssertEqual(ArtemisRequest.nameKey("  Café Shoot "), ArtemisRequest.nameKey("cafe\u{301} shoot"))
        XCTAssertEqual(ArtemisRequest.folderKey(URL(fileURLWithPath: "/fake/a/../a")), ArtemisRequest.folderKey(shootA))
    }

    /// The same ask again while its row is approved (taken by Do It, not yet started) says so.
    func testTheSameAskAgainWhileApprovedSaysApproved() async throws {
        let approved = ArtemisRequest(id: "approved", summary: "s", action: .allowGalleryEdits(portraits.id))
        library.artemisRunner = ArtemisRunner([approved]) { _ in .done }
        guard case .needsConfirmation(let again) = try await call("set_tags", ["gallery": id(portraits), "tags": ["x"]]) else {
            return XCTFail("ran without a grant")
        }
        XCTAssertEqual(again.id, "approved")
        XCTAssertTrue(again.summary.contains(ArtemisRequest.alreadyApproved), again.summary)
        XCTAssertFalse(again.summary.contains(ArtemisRequest.alreadyWaiting), again.summary)
    }
}
