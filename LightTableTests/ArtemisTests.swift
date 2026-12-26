//
//  ArtemisTests.swift
//  LightTableTests
//
//  The Artemis bridge's tools, called straight through the registry over throwaway galleries in the temporary
//  folder.
//

import XCTest

@MainActor
final class ArtemisTests: XCTestCase {
    private var root: URL!
    private var library: Library!
    private var navigator: Navigator!
    private var values: ArtemisSwitches.Values!
    private var sheetOpen = false
    private var registry: ToolRegistry!
    private var gallery: Gallery!

    override func setUp() async throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableArtemisTests-\(UUID().uuidString)")
        for path in ["Ceremony/A.jpg", "Ceremony/B.jpg", "Ceremony/C.jpg", "Party/D.jpg", "Party/E.jpg"] {
            let url = root.appending(path: "Wedding/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xFF, 0xD8, 0xFF]).write(to: url)
        }
        values = ArtemisSwitches.Values()
        library = Library(persist: false, showDemo: false)
        let persona = library.personas.add(name: "Test Studio", id: "test")
        gallery = library.add(root.appending(path: "Wedding"), persona: persona.id)
        navigator = Navigator(start: .personas)
        let tools = ArtemisTools(library: library, navigator: navigator, switches: ArtemisSwitches(values: values),
                                 underSheet: { [unowned self] in sheetOpen })
        registry = try tools.makeRegistry()
        // The edit tools run only inside the user's edit grant (ArtemisGalleryGrantTests checks the asking).
        await library.grantArtemisEdits(gallery)
        XCTAssertTrue(library.artemisMayEdit(gallery.id), "the grant is open for every test here")
    }


    private var id: JSON { .string(ArtemisTools.id(of: gallery)) }

    private func run(_ name: String, _ arguments: [String: JSON] = [:]) async throws -> JSON {
        guard let tool = registry.tools[name] else { throw ToolError("no tool \(name)") }
        guard case .ok(let content) = try await tool.run(arguments) else { throw ToolError("needs confirmation") }
        return content
    }

    private func refuses(_ name: String, _ arguments: [String: JSON]) async -> Bool {
        do { _ = try await run(name, arguments); return false } catch { return error is ToolError }
    }

    private func sidecar() throws -> [String: Any] {
        let data = try Data(contentsOf: gallery.sidecarURL)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Never started by a harness, both switches on by default

    func testTheBridgeStaysOffInEveryCheckSnapshotAndTest() {
        for flag in ["--check-navigation", "--check-top-bar", "--snapshot", "--snapshot-gallery",
                     "--publish-dev-test"] {
            XCTAssertTrue(ArtemisBridge.isHarness(["LightTable", flag]), flag)
        }
        XCTAssertFalse(ArtemisBridge.isHarness(["LightTable"]))
        XCTAssertTrue(ArtemisBridge.isHarnessLaunch, "unit tests are a harness launch")
    }

    // MARK: Bridge 0.2.0 layout

    func testEveryArtemisFileIsInTheArtemisSubfolder() {
        let data = root.appending(path: "data")
        let folder = ControlServer.artemisDirectory(in: data)
        XCTAssertEqual(folder.standardizedFileURL.path, data.appending(path: "artemis").standardizedFileURL.path)
        XCTAssertEqual(ArtemisBridge.socketName, "artemis.sock")
        XCTAssertEqual(ArtemisBridge.auditName, "artemis-audit.jsonl")
        let audit = JSONLinesAuditLog(fileURL: folder.appending(path: ArtemisBridge.auditName))
        XCTAssertEqual(audit.maxBytes, 1 << 20, "rotated at 1 MB")
        XCTAssertEqual(audit.keptFiles, 3)
    }

    func testTheArtemisFolderIsTightenedTo0700AndASymlinkIsRefused() throws {
        let folder = root.appending(path: "loose/artemis")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try ControlServer.securePrivateDirectory(folder)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o777, 0o700)
        let link = root.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertThrowsError(try ControlServer.securePrivateDirectory(link))
    }

    func testASecondCopyIsRefusedByTheLock() throws {
        let lock = root.appending(path: "artemis.lock").path
        let first = try ControlServer.takeLock(lock)
        XCTAssertThrowsError(try ControlServer.takeLock(lock)) { XCTAssertEqual($0 as? ControlServerError, .alreadyRunning) }
        close(first)
        let again = try ControlServer.takeLock(lock)
        close(again)
    }

    func testTheAuditKeepsNoLinksAndCapsRefusals() throws {
        let audit = JSONLinesAuditLog(fileURL: root.appending(path: "audit/artemis-audit.jsonl"), maxBytes: 400, keptFiles: 3)
        let link = "https://drive.proton.me/urls/SECRET#key"
        audit.record(AuditEntry(tool: "set_originals_url", arguments: Redactor.redactForAudit(["url": .string(link)]), resultCode: "ok"))
        for _ in 0..<20 { audit.record(AuditEntry(tool: "get_gallery", arguments: ["gallery": "g000000000000"], resultCode: "ok")) }
        let text = try String(contentsOf: audit.fileURL, encoding: .utf8)
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: audit.fileURL.path + ".1"), "rotated")
        XCTAssertFalse(FileManager.default.fileExists(atPath: audit.fileURL.path + ".3"), "at most three files")
        XCTAssertLessThanOrEqual(try audit.entries().count, 21)
    }

    func testBothSwitchesAreOnUntilTurnedOff() {
        let switches = ArtemisSwitches(values: values)
        XCTAssertTrue(switches.enabled)
        XCTAssertTrue(switches.devPublish)
        values.set[ArtemisSwitches.enabledKey] = false
        values.set[ArtemisSwitches.devPublishKey] = false
        XCTAssertFalse(switches.enabled)
        XCTAssertFalse(switches.devPublish)
    }

    // MARK: The catalogue

    func testTheCatalogueIsSlicesOneToThreeWithNothingSensitive() {
        let names = Set(registry.tools.keys)
        XCTAssertEqual(names, Set(ArtemisTools.readTools + ArtemisTools.actionTools + ArtemisTools.sliceThreeTools + ArtemisTools.storageActionTools
                                  + ArtemisTools.ingestToolNames + ArtemisTools.backupToolNames + ArtemisTools.licenceToolNames + ArtemisTools.editExportToolNames + ArtemisTools.localWorkbenchToolNames + ArtemisTools.presetImportToolNames
                                  + ArtemisTools.finalMetaToolNames + ArtemisTools.renameToolNames + ArtemisTools.viewToolNames + ArtemisTools.marksToolNames + ArtemisTools.checkToolNames + ArtemisTools.collageClientToolNames))
        XCTAssertEqual(names.count, 84) // TOOLS2: open_view, set_presentation, set_original_marks, send_finals_to_gallery, check_licence, get_culling_hints, make_collage, list_clients, create_client; LT-PHOTOSHOOT-RENAME: rename_photoshoot; LT-EXPORT-ROWS: record_unrecorded_finals; FINAL-META: set_final_metadata, export_finals_meta; MATCH1: match_to_frame; LOCAL-WB-MCP: compare_workbench; WB-TOOLS: plan_backup; MCP-VERSIONS-REARRANGE: arrange_versions; MCP-LRPRESET: preview_lightroom_presets, import_lightroom_presets; LOCAL-WB: checkout_photoshoot, sync_back, get_checkout_status; MCP-DUP: duplicate_photos; MCP-EDIT: get_edit_settings, set_edit_settings, export_photos; Alpha 56: list_registrations; alpha 61: list_finals_matching; combined pass D1: three reads, D2: nine asks; MCP slice 1: three, slice 2: three; slice 3: set_photoshoot_about; MCP-RAWWB and MCP-COUNTS: two; MCP-BACKUP: two; MCP-LICENCE: four; MCP-MEMORY: get_engine_memory; MCP-PREVIEWS: get_previews; ASK-UX-d: get_request; MIGRATE-WB: migrate_originals; MCP-ADD and MCP-MOVE: add_existing_photoshoot, copy_originals_named
        // Combined pass D2: every storage change only asks.
        for name in ArtemisTools.storageActionTools { XCTAssertEqual(registry.tools[name]?.mayNeedConfirmation, true, name) }
        // send_to_photobomb sends nothing itself (it asks the user); publish_dev is DEV only. Neither reads like publish-live.
        for name in names.subtracting(ArtemisTools.sliceThreeTools + ArtemisTools.storageActionTools) {
            XCTAssertFalse(ToolRegistry.isSensitiveName(name), name)
            // TOOLS2: the window's own name for making a local gallery; nothing leaves this Mac.
            let words = ToolRegistry.nameWords(name).filter { !(name == "send_finals_to_gallery" && $0 == "send") }
            XCTAssertTrue(words.allSatisfy { !["delete", "remove", "pin", "keychain", "switch", "live", "send"].contains($0) }, name)
        }
    }

    func testGalleryIDsAreStableAndNotPaths() {
        let first = ArtemisTools.id(of: gallery)
        XCTAssertEqual(first, ArtemisTools.id(of: Gallery(folder: gallery.folder, scan: false)))
        XCTAssertFalse(first.contains("/"))
        XCTAssertEqual(first.count, 13)
    }

    // MARK: Reading never shows a PIN or a path

    func testGetGalleryShowsNoPINLinkOrPath() async throws {
        gallery.originalsURL = "https://drive.proton.me/urls/ABC#key"
        let text = String(decoding: try JSONEncoder().encode(try await run("get_gallery", ["gallery": id])), as: UTF8.self)
        XCTAssertFalse(gallery.master.pin.isEmpty)
        XCTAssertFalse(text.contains(gallery.master.pin))
        XCTAssertFalse(text.contains("drive.proton.me/urls"))
        XCTAssertFalse(text.contains(root.path))
        let status = try await run("get_publish_status", ["gallery": id])
        XCTAssertEqual(status["originals_link_set"], true)
    }

    func testListPhotosFiltersBySetRatingAndFlag() async throws {
        gallery.setRating(3, for: ["Ceremony/B.jpg"])
        gallery.setFlag(.pick, for: ["Party/D.jpg"])
        let ceremony = try await run("list_photos", ["gallery": id, "set": "Ceremony"])
        XCTAssertEqual(ceremony["total"], 3)
        let rated = try await run("list_photos", ["gallery": id, "min_rating": 2])
        XCTAssertEqual(rated["photos"]?.arrayValue?.compactMap { $0["photo"]?.stringValue }, ["Ceremony/B.jpg"])
        let picks = try await run("list_photos", ["gallery": id, "flag": "pick"])
        XCTAssertEqual(picks["photos"]?.arrayValue?.compactMap { $0["photo"]?.stringValue }, ["Party/D.jpg"])
        let refused = await refuses("list_photos", ["gallery": id, "set": "Nope"])
        XCTAssertTrue(refused)
    }

    // MARK: Safe actions

    func testRatingAndFlagAreSavedAndSetFlagNeverToggles() async throws {
        _ = try await run("set_rating", ["gallery": id, "photos": ["Ceremony/A.jpg", "Party/E.jpg"], "rating": 5])
        _ = try await run("set_flag", ["gallery": id, "photos": ["Ceremony/A.jpg"], "flag": "reject"])
        let again = try await run("set_flag", ["gallery": id, "photos": ["Ceremony/A.jpg"], "flag": "reject"])
        XCTAssertEqual(again["unchanged"], 1)
        XCTAssertEqual(gallery.mark("Ceremony/A.jpg").flag, .reject)
        let marks = try XCTUnwrap(try sidecar()["photos"] as? [String: [String: Any]])
        XCTAssertEqual(marks["Ceremony/A.jpg"]?["rating"] as? Int, 5)
        XCTAssertEqual(marks["Party/E.jpg"]?["rating"] as? Int, 5)
        XCTAssertEqual(marks["Ceremony/A.jpg"]?["flag"] as? String, "reject")
        _ = try await run("set_flag", ["gallery": id, "photos": ["Ceremony/A.jpg"], "flag": "none"])
        XCTAssertNil(gallery.mark("Ceremony/A.jpg").flag)
        let badRating = await refuses("set_rating", ["gallery": id, "photos": ["Ceremony/A.jpg"], "rating": 6])
        let unknownPhoto = await refuses("set_rating", ["gallery": id, "photos": ["../secret.jpg"], "rating": 1])
        XCTAssertTrue(badRating)
        XCTAssertTrue(unknownPhoto)
    }

    func testReorderStaysInsideTheSet() async throws {
        _ = try await run("reorder", ["gallery": id, "photos": ["Ceremony/A.jpg"]])
        XCTAssertEqual(gallery.photos.map(\.id), ["Ceremony/B.jpg", "Ceremony/C.jpg", "Ceremony/A.jpg", "Party/D.jpg", "Party/E.jpg"])
        _ = try await run("reorder", ["gallery": id, "photos": ["Party/E.jpg"], "before": "Party/D.jpg"])
        XCTAssertEqual(gallery.photos.map(\.id).suffix(2), ["Party/E.jpg", "Party/D.jpg"])
        XCTAssertEqual(try sidecar()["order"] as? [String], gallery.photos.map(\.id))
        let mixed = await refuses("reorder", ["gallery": id, "photos": ["Ceremony/A.jpg", "Party/D.jpg"]])
        let otherSet = await refuses("reorder", ["gallery": id, "photos": ["Ceremony/A.jpg"], "before": "Party/D.jpg"])
        XCTAssertTrue(mixed)
        XCTAssertTrue(otherSet)
    }

    func testGalleryMoveKeepsTheMovedPhotosInOrder() {
        gallery.move(["Ceremony/C.jpg", "Ceremony/A.jpg"], before: "Ceremony/B.jpg")
        XCTAssertEqual(gallery.photos.map(\.id).prefix(3), ["Ceremony/A.jpg", "Ceremony/C.jpg", "Ceremony/B.jpg"])
        gallery.move(["Ceremony/A.jpg"], before: "Ceremony/A.jpg")
        XCTAssertEqual(gallery.photos.first?.id, "Ceremony/A.jpg")
        gallery.move(["Ceremony/A.jpg"], before: nil)
        XCTAssertEqual(gallery.photos.last?.id, "Ceremony/A.jpg")
    }

    func testTagsAndCover() async throws {
        _ = try await run("set_tags", ["gallery": id, "tags": ["Wedding", " wedding ", "Outdoor"]])
        XCTAssertEqual(gallery.tags, ["Wedding", "Outdoor"])
        _ = try await run("set_cover", ["gallery": id, "photo": "Party/E.jpg"])
        XCTAssertEqual(try sidecar()["cover"] as? String, "Party/E.jpg")
        _ = try await run("set_cover", ["gallery": id, "photo": .null])
        XCTAssertNil(gallery.coverKey)
        let unknown = await refuses("set_cover", ["gallery": id, "photo": "Nope.jpg"])
        XCTAssertTrue(unknown)
    }

    func testOriginalsLinkIsCheckedExactlyAsTheSettingsField() async throws {
        let refused = ["http://drive.proton.me/urls/x", "https://evil.com/x", "https://drive.proton.me.evil.com/x",
                       "https://proton.me@evil.com/x", "https://user@drive.proton.me/x", "https://drive.proton.me:444/x",
                       "https://evil.com\\@drive.proton.me/x", "https://xn--proton-9ua.me/x", "https://drive.proton.me./x",
                       "ftp://drive.proton.me/x", "drive.proton.me/urls/x", "https://drive.proton.me/x y",
                       "https://drive.proton.me/\"onmouseover=x", "https://drivé.proton.me/x"]
        for url in refused {
            XCTAssertNotNil(OriginalsLink.problem(url), url)
            let wasRefused = await refuses("set_originals_url", ["gallery": id, "url": .string(url)])
            XCTAssertTrue(wasRefused, url)
        }
        XCTAssertEqual(gallery.originalsURL, "")
        let result = try await run("set_originals_url", ["gallery": id, "url": "  https://drive.proton.me/urls/OK#key \n"])
        XCTAssertEqual(gallery.originalsURL, "https://drive.proton.me/urls/OK#key")
        XCTAssertEqual(try sidecar()["originals_url"] as? String, "https://drive.proton.me/urls/OK#key")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("OK#key"))
        _ = try await run("set_originals_url", ["gallery": id, "url": ""])
        XCTAssertEqual(gallery.originalsURL, "")
    }

    func testGalleryFieldChangesOnlyNameAndClient() async throws {
        _ = try await run("set_gallery_field", ["gallery": id, "field": "name", "value": "Smith Wedding"])
        XCTAssertEqual(try sidecar()["name"] as? String, "Smith Wedding")
        let blank = await refuses("set_gallery_field", ["gallery": id, "field": "name", "value": "  "])
        let twoLines = await refuses("set_gallery_field", ["gallery": id, "field": "name", "value": "a\nb"])
        let persona = await refuses("set_gallery_field", ["gallery": id, "field": "persona", "value": "other"])
        let client = await refuses("set_gallery_field", ["gallery": id, "field": "client", "value": "stranger"])
        XCTAssertTrue(blank && twoLines && persona && client)
    }

    // MARK: Navigation and selection

    func testNavigateFollowsTheMapAndStopsUnderASheet() async throws {
        let personas = await refuses("navigate", ["to": "clients"])
        XCTAssertTrue(personas, "no Clients from the first picker")
        _ = try await run("navigate", ["to": "home", "persona": "test"])
        XCTAssertEqual(navigator.current, .home)
        _ = try await run("navigate", ["to": "gallery", "gallery": id])
        XCTAssertEqual(navigator.current, .gallery(gallery.id, .photos))
        let skipToSettings = try await run("navigate", ["to": "gallery", "gallery": id, "section": "settings"])
        XCTAssertEqual(skipToSettings["gallery"]?["section"], "settings")
        sheetOpen = true
        let underSheet = await refuses("navigate", ["to": "back"])
        XCTAssertTrue(underSheet)
        XCTAssertEqual(navigator.current, .gallery(gallery.id, .settings))
        sheetOpen = false
        _ = try await run("navigate", ["to": "back"])
        XCTAssertEqual(navigator.current, .gallery(gallery.id, .photos))
    }

    func testSelectPhotosOnlyOnTheGalleryOnScreen() async throws {
        let offScreen = await refuses("select_photos", ["gallery": id, "photos": ["Ceremony/A.jpg"]])
        XCTAssertTrue(offScreen)
        navigator.choose(.persona("test"))
        navigator.go(.gallery(gallery.id, .photos))
        _ = try await run("select_photos", ["gallery": id, "photos": ["Party/D.jpg", "Party/D.jpg"]])
        XCTAssertEqual(gallery.selectionRequest, ["Party/D.jpg"])
    }
}
