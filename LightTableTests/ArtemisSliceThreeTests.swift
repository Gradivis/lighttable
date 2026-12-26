//
//  ArtemisSliceThreeTests.swift
//  LightTableTests
//
//  publish_dev and send_to_photobomb through the registry, over throwaway galleries in the temporary folder. The DEV
//  target is a stand-in that holds the publish at the engine step until released and records what it is asked, and
//  PhotoBomb is a stand-in opener, so nothing touches the network, a server, the Keychain or another app. The publish
//  itself is the real PublishJob (variants made with cwebp, PINs in memory), so its own checks run.
//

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ArtemisSliceThreeTests: XCTestCase {
    private var root: URL!
    private var library: Library!
    private var navigator: Navigator!
    private var values: ArtemisSwitches.Values!
    private var personaID = "test"
    private var wedding: Gallery!
    private var portraits: Gallery!
    private var registry: ToolRegistry!
    private var opener: StubOpener!
    private var gate: Gate!
    private var recorder: Recorder!
    private var targetEnvironment: PublishEnvironment = .dev
    private var credentials: CredentialStore!

    // MARK: Stand-ins

    final class StubOpener: PhotoBombOpener {
        var app: URL? = URL(fileURLWithPath: "/Applications/PhotoBomb.app")
        private(set) var opened: [[URL]] = []
        func appURL() -> URL? { app }
        func open(_ files: [URL], with app: URL) async throws { opened.append(files) }
    }

    /// Holds a publish at the engine step until released.
    actor Gate {
        private var open = false
        func release() { open = true }
        func wait() async { while !open { try? await Task.sleep(for: .milliseconds(10)) } }
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        func note(_ event: String) { lock.withLock { events.append(event) } }
        var all: [String] { lock.withLock { events } }
    }

    struct HeldTarget: PublishTarget {
        let environment: PublishEnvironment
        let gate: Gate
        let recorder: Recorder
        func link(slug: String) -> URL? { URL(string: "https://dev.example.com/proofs/\(slug)/") }
        func engine() async throws -> EngineInfo {
            recorder.note("engine")
            await gate.wait()
            return EngineInfo(contract: 1...1, reservedSlugs: nil)
        }
        func liveConfig(code: String) async throws -> Data? { nil }
        func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws { recorder.note("upload \(code)") }
        func confirmApartFromLive(code: String) async throws { recorder.note("apart") }
    }

    override func setUp() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        // Both are app-wide since alpha 20; another test's Don't Send or failed login must not carry over.
        PhotoBomb.declinedAt = nil
        LoginLatch.sheetPublishFinished(.done(nil))
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableArtemis3-\(UUID().uuidString)")
        for (folder, names) in [("Wedding", ["Ceremony/A.jpg", "Ceremony/B.jpg", "Party/C.jpg"]), ("Portraits", ["P1.jpg", "P2.jpg"])] {
            for (index, name) in names.enumerated() { try jpeg(root.appending(path: "\(folder)/\(name)"), shade: CGFloat(index) / 3) }
        }
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let personas = PersonaRegistry(folder: data, keys: KeyStore.memory().store)
        var persona = personas.add(name: "Test Studio", id: personaID)
        persona.server.devPath = root.appending(path: "dev-server").path
        persona.server.livePath = root.appending(path: "live-server").path
        personas.update(persona)
        library = Library(persist: false, showDemo: false, personas: personas)
        wedding = library.add(root.appending(path: "Wedding"), persona: personaID)
        portraits = library.add(root.appending(path: "Portraits"), persona: personaID)
        for (g, code) in [(wedding!, "WEDDINGX"), (portraits!, "PORTRAITX")] {
            g.proofCode = code
            g.slug = code.lowercased()
            g.master.pin = "111111"
        }
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        navigator = Navigator(start: .personas)
        values = ArtemisSwitches.Values()
        opener = StubOpener()
        gate = Gate()
        recorder = Recorder()
        registry = try makeTools().makeRegistry()
    }

    override func tearDown() async throws {
        await gate?.release()
        // One publish at a time is app-wide (PublishJob.publishing): never leave one running into the next test.
        for job in PublishJob.publishing { job.stop() }
    }

    private func makeTools(wait: Duration = .milliseconds(200)) -> ArtemisTools {
        let staging = root.appending(path: "staging")
        let credentials = credentials!
        return ArtemisTools(library: library, navigator: navigator, switches: ArtemisSwitches(values: values), photoBomb: opener,
                            devTarget: { [unowned self] server in
                                server.target(.dev).map { _ -> PublishTarget in HeldTarget(environment: targetEnvironment, gate: gate, recorder: recorder) }
                            },
                            publisher: { job, g, target, stop in
                                await job.run(gallery: g, target: target, staging: staging.appending(path: g.proofCode),
                                              credentials: credentials, hasher: { "hash-of-\($0.count)" }, stopReason: stop)
                            },
                            publishWait: wait)
    }

    private func jpeg(_ url: URL, shade: CGFloat) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: shade, green: 0.5, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func id(_ g: Gallery) -> JSON { .string(ArtemisTools.id(of: g)) }

    private func invoke(_ name: String, _ arguments: [String: JSON]) async throws -> ToolResult {
        guard let tool = registry.tools[name] else { throw ToolError("no tool \(name)") }
        return try await tool.run(arguments)
    }

    private func run(_ name: String, _ arguments: [String: JSON]) async throws -> JSON {
        guard case .ok(let content) = try await invoke(name, arguments) else { throw ToolError("needs confirmation") }
        return content
    }

    /// The ToolError message, or nil when the tool did not refuse.
    private func refusal(_ name: String, _ arguments: [String: JSON]) async -> String? {
        do { _ = try await invoke(name, arguments); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private var uploads: [String] { recorder.all.filter { $0.hasPrefix("upload") } }

    // MARK: Catalogue

    func testTheCatalogueAddsOnlyTheTwoSliceThreeTools() {
        XCTAssertEqual(Set(registry.tools.keys), Set(ArtemisTools.readTools + ArtemisTools.actionTools + ArtemisTools.sliceThreeTools + ArtemisTools.storageActionTools
                                                     + ArtemisTools.ingestToolNames + ArtemisTools.backupToolNames + ArtemisTools.licenceToolNames
                                                     + ArtemisTools.editExportToolNames + ArtemisTools.localWorkbenchToolNames + ArtemisTools.presetImportToolNames
                                  + ArtemisTools.finalMetaToolNames + ArtemisTools.renameToolNames + ArtemisTools.viewToolNames + ArtemisTools.marksToolNames + ArtemisTools.checkToolNames + ArtemisTools.collageClientToolNames))
        XCTAssertEqual(registry.tools.count, 84) // TOOLS2: open_view, set_presentation, set_original_marks, send_finals_to_gallery, check_licence, get_culling_hints, make_collage, list_clients, create_client; LIC-SYNC: licensing_status, request_licensing_sync; LT-PHOTOSHOOT-RENAME: rename_photoshoot; LT-EXPORT-ROWS: record_unrecorded_finals; FINAL-META: set_final_metadata, export_finals_meta; MATCH1: match_to_frame; LOCAL-WB-MCP: compare_workbench; WB-TOOLS: plan_backup; MCP-VERSIONS-REARRANGE: arrange_versions; MCP-LRPRESET: preview_lightroom_presets, import_lightroom_presets; LOCAL-WB: checkout_photoshoot, sync_back, get_checkout_status; MCP-DUP: duplicate_photos; MCP-EDIT: get_edit_settings, set_edit_settings, export_photos; Alpha 56: list_registrations; alpha 61: list_finals_matching; combined pass: three reads, nine asks; MCP slice 1: three, slice 2: three; slice 3: set_photoshoot_about; MCP-RAWWB and MCP-COUNTS: two; MCP-BACKUP: two; MCP-LICENCE: four; MCP-MEMORY: get_engine_memory; MCP-PREVIEWS: get_previews; ASK-UX-d: get_request; MIGRATE-WB: migrate_originals; MCP-ADD and MCP-MOVE: add_existing_photoshoot, copy_originals_named
        XCTAssertFalse(ToolRegistry.isSensitiveName("publish_dev"))
        XCTAssertFalse(ToolRegistry.isSensitiveName("send_to_photobomb"))
        XCTAssertEqual(registry.tools["send_to_photobomb"]?.mayNeedConfirmation, true)
        XCTAssertEqual(registry.tools["publish_dev"]?.mayNeedConfirmation, false)
    }

    // MARK: publish_dev

    func testPublishDevRunsThePipelineAndAnswersWithoutSecrets() async throws {
        await gate.release()
        registry = try makeTools(wait: .seconds(30)).makeRegistry()
        let reply = try await run("publish_dev", ["gallery": id(portraits)])
        XCTAssertEqual(reply["status"], "published", "\(reply)")
        XCTAssertEqual(reply["photos"], 2)
        XCTAssertEqual(uploads, ["upload PORTRAITX"])
        XCTAssertEqual(portraits.state, .dev)
        let text = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
        for secret in ["111111", "https://", root.path, "hash-of"] { XCTAssertFalse(text.contains(secret), secret) }
    }

    func testTheSwitchIsReadInsideTheTool() async throws {
        values.set[ArtemisSwitches.devPublishKey] = false
        let message = await refusal("publish_dev", ["gallery": id(portraits)])
        XCTAssertEqual(message, "DEV publishing is switched off in Settings")
        XCTAssertTrue(recorder.all.isEmpty)
        values.set[ArtemisSwitches.devPublishKey] = true
        await gate.release()
        registry = try makeTools(wait: .seconds(30)).makeRegistry()
        let reply = try await run("publish_dev", ["gallery": id(portraits)])
        XCTAssertEqual(reply["status"], "published", "the switch is read live, not cached")
    }

    func testSwitchingOffMidFlightStopsBeforeTheUpload() async throws {
        let reply = try await run("publish_dev", ["gallery": id(portraits)])
        XCTAssertEqual(reply["status"], "running")
        await waitUntil { recorder.all.contains("engine") }
        values.set[ArtemisSwitches.devPublishKey] = false
        await gate.release()
        let job = try XCTUnwrap(portraits.artemisPublish)
        await waitUntil { job.phase.finished }
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("switched off"), message)
        XCTAssertTrue(uploads.isEmpty, "nothing was uploaded")
        let status = try await run("get_publish_status", ["gallery": id(portraits)])
        XCTAssertEqual(status["artemis_publish"]?["status"], "failed")
    }

    func testAllowArtemisOffMidFlightAlsoStops() async throws {
        _ = try await run("publish_dev", ["gallery": id(portraits)])
        await waitUntil { recorder.all.contains("engine") }
        values.set[ArtemisSwitches.enabledKey] = false
        await gate.release()
        let job = try XCTUnwrap(portraits.artemisPublish)
        await waitUntil { job.phase.finished }
        XCTAssertTrue(uploads.isEmpty)
    }

    func testOnlyTheGalleryIDIsAccepted() async throws {
        for extra: (String, JSON) in [("target", "live"), ("path", "/tmp/x"), ("host", "example.com"), ("slug", "x"), ("environment", "live")] {
            let message = await refusal("publish_dev", ["gallery": id(portraits), extra.0: extra.1])
            XCTAssertNotNil(message, extra.0)
        }
        do { let refused = await refusal("publish_dev", ["gallery": .string(root.appending(path: "Portraits").path)]); XCTAssertNotNil(refused, "a path is not an id") }
        XCTAssertTrue(recorder.all.isEmpty)
    }

    func testALiveTargetIsRefused() async throws {
        targetEnvironment = .live
        let message = await refusal("publish_dev", ["gallery": id(portraits)])
        XCTAssertTrue(message?.contains("not DEV") == true, message ?? "")
        XCTAssertTrue(recorder.all.isEmpty)
        XCTAssertNil(portraits.artemisPublish)
    }

    func testEmptySameNestedOrAmbiguousDevFoldersAreRefused() async throws {
        let base = root.appending(path: "srv").path
        let cases: [(dev: String, live: String, devAddress: String, site: String)] = [
            ("", base + "/live", "", ""),
            ("   ", base + "/live", "", ""),
            (base + "/proofs ", base + "/live", "", ""),
            (base + "/proofs", base + "/proofs", "", ""),
            (base + "/proofs", base + "/proofs/", "", ""),
            (base + "/proofs", base + "/PROOFS", "", ""),
            (base + "/proofs/dev", base + "/proofs", "", ""),
            (base + "/proofs", base + "/proofs/live", "", ""),
            (base + "/dev", base + "/live", "gallery.example.com", "https://Gallery.example.com"),
        ]
        for c in cases {
            var server = WebServer()
            server.devPath = c.dev
            server.livePath = c.live
            server.devAddress = c.devAddress
            server.siteAddress = c.site
            XCTAssertNotNil(ArtemisTools.devProblem(server), "\(c)")
        }
        var fine = WebServer()
        fine.devPath = base + "/dev"
        fine.livePath = base + "/live"
        fine.devAddress = "dev.example.com"
        fine.siteAddress = "gallery.example.com"
        XCTAssertNil(ArtemisTools.devProblem(fine))

        var persona = try XCTUnwrap(library.personas.persona(personaID))
        persona.server.devPath = persona.server.livePath
        library.personas.update(persona)
        let message = await refusal("publish_dev", ["gallery": id(portraits)])
        XCTAssertNotNil(message)
        XCTAssertFalse(message?.contains(root.path) ?? true, "no full path in the refusal")
        XCTAssertTrue(recorder.all.isEmpty)
    }

    func testTheAppsOwnPrePublishChecksStillApply() async throws {
        portraits.slug = "engine"
        let reserved = await refusal("publish_dev", ["gallery": id(portraits)])
        XCTAssertTrue(reserved?.contains("used by the gallery engine") == true, reserved ?? "")
        portraits.slug = "portraitx"
        portraits.master.pin = String(repeating: "9", count: 80)
        let long = await refusal("publish_dev", ["gallery": id(portraits)])
        XCTAssertTrue(long?.contains("72 bytes") == true, long ?? "")
        XCTAssertFalse(long?.contains("999999") ?? true, "the PIN is never shown")
        XCTAssertTrue(recorder.all.isEmpty)
    }

    func testASecondCallForTheSameGalleryIsRefusedWhileOneRuns() async throws {
        let first = try await run("publish_dev", ["gallery": id(portraits)])
        XCTAssertEqual(first["status"], "running")
        let job = try XCTUnwrap(portraits.artemisPublish)
        let second = await refusal("publish_dev", ["gallery": id(portraits)])
        XCTAssertTrue(second?.contains("already publishing") == true, second ?? "")
        XCTAssertTrue(portraits.artemisPublish === job, "the running job is kept, never replaced")
        await gate.release()
        await waitUntil { job.phase.finished }
        XCTAssertEqual(uploads, ["upload PORTRAITX"], "published once")
    }

    func testOnlyOnePublishRunsAtATime() async throws {
        _ = try await run("publish_dev", ["gallery": id(portraits)])
        let other = await refusal("publish_dev", ["gallery": id(wedding)])
        XCTAssertTrue(other?.contains("one publish at a time") == true, other ?? "")
        XCTAssertNil(wedding.artemisPublish)
        await gate.release()
        let job = try XCTUnwrap(portraits.artemisPublish)
        await waitUntil { job.phase.finished }
        registry = try makeTools(wait: .seconds(30)).makeRegistry()
        let next = try await run("publish_dev", ["gallery": id(wedding)])
        XCTAssertEqual(next["status"], "published", "free again once the first has finished")
    }

    func testNothingIsPublishedUnderASheet() async throws {
        let tools = ArtemisTools(library: library, navigator: navigator, switches: ArtemisSwitches(values: values), underSheet: { true },
                                 photoBomb: opener)
        let registry = try tools.makeRegistry()
        do {
            _ = try await registry.tools["publish_dev"]!.run(["gallery": id(portraits)])
            XCTFail("published under a sheet")
        } catch {
            XCTAssertTrue(error is ToolError)
        }
    }

    func testMessagesLoseToolOutputPathsAndAddresses() {
        let scrubbed = ArtemisTools.scrubbed("Uploading images failed at /Users/someone/Finals/x.jpg and ~/dev.example.com/proofs for https://dev.example.com/proofs/x/?k=abc\nrsync: secret detail")
        XCTAssertFalse(scrubbed.contains("/Users"))
        XCTAssertFalse(scrubbed.contains("dev.example.com/proofs"))
        XCTAssertFalse(scrubbed.contains("k=abc"))
        XCTAssertFalse(scrubbed.contains("secret"))
        XCTAssertEqual(ArtemisTools.scrubbed("Set the DEV folder in Settings › Web Server first."), "Set the DEV folder in Settings › Web Server first.")
    }

    // MARK: send_to_photobomb

    /// The wedding on screen, as the user's own portfolio gallery unless a test makes it a client's.
    private func showWedding() {
        wedding.type = .portfolio
        navigator.choose(.persona(personaID))
        navigator.go(.gallery(wedding.id, .photos))
    }

    private var requirements: [RequirementItem] {
        library.requirements(for: wedding, requires: PhotoBomb.required(wedding.requiredDocuments))
    }

    func testSendAsksFirstAndNothingIsSentUntilConfirmed() async throws {
        showWedding()
        wedding.toggleFlag(.reject, for: ["Ceremony/B.jpg"])
        let result = try await invoke("send_to_photobomb", ["gallery": id(wedding), "photos": ["Party/C.jpg", "Ceremony/A.jpg", "Ceremony/B.jpg"]])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("sent without asking") }
        XCTAssertTrue(pending.summary.contains("2 photos"), pending.summary)
        XCTAssertTrue(pending.summary.contains("1 rejected photo was left out"), pending.summary)
        XCTAssertTrue(opener.opened.isEmpty, "nothing opened before the click")
        let asked = try XCTUnwrap(wedding.photoBombRequest)
        XCTAssertEqual(asked.id, pending.id)
        XCTAssertEqual(asked.photos, ["Ceremony/A.jpg", "Party/C.jpg"], "gallery order, rejected left out")

        let again = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]])
        XCTAssertTrue(again?.contains("already waiting") == true, again ?? "")

        let sender = PhotoBombSender(opener: opener)
        await sender.confirm(asked, in: wedding, requirements: requirements)
        XCTAssertNil(wedding.photoBombRequest)
        XCTAssertEqual(opener.opened.map { $0.map(\.lastPathComponent) }, [["A.jpg", "C.jpg"]], "the originals, at their own paths")
        XCTAssertEqual(opener.opened.first?.first?.resolvingSymlinksInPath(), wedding.folder.appending(path: "Ceremony/A.jpg").resolvingSymlinksInPath())
    }

    /// ASK-UX-f: with Settings › Modules › PhotoBomb off, send_to_photobomb refuses plainly and asks nothing; on again, it asks.
    func testPhotoBombSwitchedOffRefusesWithoutAskingAndOnAgainAsks() async throws {
        showWedding()
        XCTAssertTrue(ArtemisSwitches(values: values).photoBomb, "on until he turns it off")
        values.set[ModuleSwitch.photoBomb.key] = false
        let refused = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]])
        XCTAssertEqual(refused, "PhotoBomb is switched off in Settings › Modules.")
        XCTAssertNil(wedding.photoBombRequest, "nothing asked")
        XCTAssertTrue(opener.opened.isEmpty)
        values.set[ModuleSwitch.photoBomb.key] = true
        guard case .needsConfirmation = try await invoke("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]]) else {
            return XCTFail("on again, it asks")
        }
        XCTAssertEqual(wedding.photoBombRequest?.photos, ["Ceremony/A.jpg"])
    }

    /// ASK-UX-f: the app's switches read the Modules switch from preferences.json's `ui` map, as UISettings writes it.
    func testTheAppsSwitchesReadPhotoBombFromTheUIMap() throws {
        let store = PreferencesStore(folder: root.appending(path: "prefs", directoryHint: .isDirectory))
        XCTAssertTrue(ArtemisSwitches(preferences: store).photoBomb)
        UISettings(store: store).set(.photoBomb, on: false)
        XCTAssertFalse(ArtemisSwitches(preferences: store).photoBomb)
    }

    func testDontSendSendsNothing() async throws {
        showWedding()
        _ = try await invoke("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]])
        let asked = try XCTUnwrap(wedding.photoBombRequest)
        let sender = PhotoBombSender(opener: opener)
        sender.dismiss(asked, in: wedding)
        await sender.confirm(asked, in: wedding, requirements: requirements)
        XCTAssertTrue(opener.opened.isEmpty)
        XCTAssertNil(wedding.photoBombRequest)
    }

    func testWithNoPhotosNamedTheGridsSelectionIsUsed() async throws {
        showWedding()
        do { let refused = await refusal("send_to_photobomb", ["gallery": id(wedding)]); XCTAssertNotNil(refused, "nothing selected") }
        wedding.shownSelection = ["Party/C.jpg"]
        _ = try await invoke("send_to_photobomb", ["gallery": id(wedding)])
        XCTAssertEqual(wedding.photoBombRequest?.photos, ["Party/C.jpg"])
    }

    func testOnlyRejectedOffScreenOrNotInstalledAsksNothing() async throws {
        do { let refused = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]]); XCTAssertNotNil(refused, "not on screen") }
        showWedding()
        wedding.toggleFlag(.reject, for: ["Ceremony/A.jpg"])
        do { let refused = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]]); XCTAssertNotNil(refused, "only rejected") }
        opener.app = nil
        do { let refused = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["Party/C.jpg"]]); XCTAssertNotNil(refused, "not installed") }
        do { let refused = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["../Portraits/P1.jpg"]]); XCTAssertNotNil(refused, "not a photo of the gallery") }
        XCTAssertNil(wedding.photoBombRequest)
        XCTAssertTrue(opener.opened.isEmpty)
    }

    func testASymlinkOrAFileOutsideTheFolderIsRefusedAtSendTime() async throws {
        showWedding()
        let outside = root.appending(path: "elsewhere.jpg")
        try jpeg(outside, shade: 0.2)
        _ = try await invoke("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]])
        let asked = try XCTUnwrap(wedding.photoBombRequest)
        // Swapped for a link after asking, before the click.
        let photo = wedding.folder.appending(path: "Ceremony/A.jpg")
        try FileManager.default.removeItem(at: photo)
        try FileManager.default.createSymbolicLink(at: photo, withDestinationURL: outside)
        let sender = PhotoBombSender(opener: opener)
        await sender.confirm(asked, in: wedding, requirements: requirements)
        XCTAssertTrue(opener.opened.isEmpty)
        XCTAssertEqual(sender.notice, PhotoBomb.strayRefusal)

        // A folder of the gallery that is a link to elsewhere: the file itself is ordinary, its real path is not inside.
        let party = wedding.folder.appending(path: "Party")
        let away = root.appending(path: "away")
        try FileManager.default.moveItem(at: party, to: away)
        try FileManager.default.createSymbolicLink(at: party, withDestinationURL: away)
        XCTAssertEqual(PhotoBomb.strayFiles([party.appending(path: "C.jpg")], in: wedding.folder).count, 1)
        let refused = await refusal("send_to_photobomb", ["gallery": id(wedding), "photos": ["Party/C.jpg"]])
        XCTAssertTrue(refused?.contains("not ordinary files") == true, refused ?? "")
        XCTAssertFalse(refused?.contains(root.path) ?? true)
    }

    func testAClientGalleryStillAsksAboutItsDocumentsAsASecondHumanClick() async throws {
        showWedding()
        wedding.type = .client
        _ = try await invoke("send_to_photobomb", ["gallery": id(wedding), "photos": ["Ceremony/A.jpg"]])
        let asked = try XCTUnwrap(wedding.photoBombRequest)
        XCTAssertTrue(asked.summary.contains("not all signed"), asked.summary)
        let sender = PhotoBombSender(opener: opener)
        await sender.confirm(asked, in: wedding, requirements: requirements)
        XCTAssertTrue(opener.opened.isEmpty, "Send alone does not accept the documents question")
        XCTAssertNotNil(sender.pending)
        await sender.sendAnyway()
        XCTAssertEqual(opener.opened.count, 1)
    }
}
