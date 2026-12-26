//
//  AlphaTwoTests.swift
//  LightTableTests
//
//  The client link in the sidecar, the window's history, app settings on disk, and the connection test's command,
//  run with a stub in place of ssh so nothing ever touches the network.
//

import XCTest

final class AlphaTwoTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func sidecar() throws -> [String: Any] {
        let data = try Data(contentsOf: root.appending(path: Gallery.sidecarName))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func writeSidecar(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: root.appending(path: Gallery.sidecarName))
    }

    // MARK: Client link

    func testClientRoundTripKeepsUnknownFieldsInAndAroundIt() throws {
        try writeSidecar(["name": "Wedding", "persona": "il", "client": ["id": "anna", "name": "Anna", "crm": "later"]])
        let gallery = Gallery(folder: root)
        XCTAssertEqual(gallery.client, Client(id: "anna", name: "Anna"))

        gallery.client?.email = "anna@example.com"
        gallery.client?.notes = "Sintra"
        gallery.save()
        var out = try sidecar()
        XCTAssertEqual(out["persona"] as? String, "il")
        var client = try XCTUnwrap(out["client"] as? [String: Any])
        XCTAssertEqual(client["id"] as? String, "anna")
        XCTAssertEqual(client["email"] as? String, "anna@example.com")
        XCTAssertEqual(client["notes"] as? String, "Sintra")
        XCTAssertEqual(client["crm"] as? String, "later", "a key inside client the app doesn't know survives")

        XCTAssertEqual(Gallery(folder: root).client, Client(id: "anna", name: "Anna", email: "anna@example.com", notes: "Sintra"))

        gallery.client = Client(id: "press-co", name: "Press Co")
        gallery.save()
        client = try XCTUnwrap(try sidecar()["client"] as? [String: Any])
        XCTAssertNil(client["crm"], "a different client starts clean")
        XCTAssertNil(client["email"])

        gallery.client = nil
        gallery.save()
        out = try sidecar()
        XCTAssertNil(out["client"])
        XCTAssertEqual(out["persona"] as? String, "il")
    }

    func testNoClientWritesNoClientField() throws {
        let gallery = Gallery(folder: root)
        gallery.name = "Untouched"
        gallery.save()
        XCTAssertNil(try sidecar()["client"])
    }

    func testLegacyStringClientIsReadButOnlyRewrittenWhenChanged() throws {
        try writeSidecar(["name": "Old", "client": "Anna Ferreira"])
        let gallery = Gallery(folder: root)
        XCTAssertEqual(gallery.client?.name, "Anna Ferreira")
        XCTAssertEqual(gallery.client?.id, "anna-ferreira")
        gallery.name = "Old, renamed"
        gallery.save()
        XCTAssertEqual(try sidecar()["client"] as? String, "Anna Ferreira")

        gallery.client?.email = "anna@example.com"
        gallery.save()
        let client = try XCTUnwrap(try sidecar()["client"] as? [String: Any])
        XCTAssertEqual(client["name"] as? String, "Anna Ferreira")
        XCTAssertEqual(client["email"] as? String, "anna@example.com")
    }

    // MARK: History

    func testHistoryBackForwardAndBranching() {
        let a = URL(fileURLWithPath: "/tmp/a"), b = URL(fileURLWithPath: "/tmp/b")
        let nav = Navigator()
        XCTAssertFalse(nav.canGoBack)
        nav.go(.gallery(a, .photos))
        nav.go(.gallery(a, .settings))
        nav.go(.gallery(a, .settings))
        XCTAssertEqual(nav.history.count, 3, "going where you already are adds nothing")

        nav.back()
        XCTAssertEqual(nav.current, .gallery(a, .photos))
        nav.back()
        XCTAssertEqual(nav.current, .home)
        nav.back()
        XCTAssertEqual(nav.current, .home)
        XCTAssertTrue(nav.canGoForward)
        nav.forward()
        XCTAssertEqual(nav.current, .gallery(a, .photos))

        nav.go(.clients)
        XCTAssertFalse(nav.canGoForward, "going somewhere new drops what was ahead")
        XCTAssertEqual(nav.history, [.home, .gallery(a, .photos), .clients])

        nav.go(.gallery(b, .photos))
        nav.back()
        nav.back()
        XCTAssertEqual(nav.current, .gallery(a, .photos))
    }

    func testForgettingAGalleryTakesItOutOfHistory() {
        let a = URL(fileURLWithPath: "/tmp/a"), b = URL(fileURLWithPath: "/tmp/b")
        let nav = Navigator()
        nav.go(.clients)
        nav.go(.gallery(a, .photos))
        nav.go(.clients)
        nav.go(.gallery(b, .photos))
        nav.back()
        nav.forget(a)
        XCTAssertEqual(nav.history, [.home, .clients, .gallery(b, .photos)], "the two Clients either side of it merge")
        XCTAssertEqual(nav.current, .clients)

        nav.forward()
        nav.forget(b)
        XCTAssertEqual(nav.current, .home, "forgetting the gallery on screen goes home")
        XCTAssertFalse(nav.history.contains { $0.galleryID == b })
    }

    // MARK: App settings

    func testSettingsPersistAndOlderFilesStillOpen() throws {
        let settings = AppSettings(folder: root)
        settings.data.businessName = "Example Studio"
        settings.data.tagline = "Portraits"
        settings.data.accentHex = "#123456"
        settings.data.server = WebServer(host: "gallery.example.com", user: "photos", port: 2222, keyPath: "~/.ssh/id_ed25519", siteAddress: "gallery.example.com")

        let reopened = AppSettings(folder: root)
        XCTAssertEqual(reopened.data, settings.data)

        let text = try String(contentsOf: root.appending(path: "settings.json"), encoding: .utf8)
        XCTAssertFalse(text.lowercased().contains("api"), "no API key field ever reaches the file")

        try Data(#"{"businessName":"Old"}"#.utf8).write(to: root.appending(path: "settings.json"))
        let old = AppSettings(folder: root)
        XCTAssertEqual(old.data.businessName, "Old")
        XCTAssertEqual(old.data.server.port, 22)
    }

    func testLogoIsCopiedNotReferenced() throws {
        let source = root.appending(path: "source-logo.PNG")
        try Data([0x89, 0x50]).write(to: source)
        let settings = AppSettings(folder: root.appending(path: "support"))
        try settings.setLogo(from: source)
        XCTAssertEqual(settings.data.logoFile, "logo.png")
        try FileManager.default.removeItem(at: source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(settings.logoURL).path))
    }

    // MARK: Connection test

    private let server = WebServer(host: "gallery.example.com", user: "photos", port: 2222, keyPath: "", siteAddress: "")

    func testCommandIsReadOnlyBatchModeAndRunsOnlyTrue() {
        XCTAssertEqual(ConnectionTest.arguments(for: server),
                       ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-p", "2222", "--", "photos@gallery.example.com", "true"])
        var keyed = server
        keyed.keyPath = "~/.ssh/id_ed25519"
        let args = ConnectionTest.arguments(for: keyed)
        XCTAssertEqual(args[6], "-i")
        XCTAssertEqual(args[7], NSHomeDirectory() + "/.ssh/id_ed25519")
        XCTAssertEqual(args.suffix(3), ["--", "photos@gallery.example.com", "true"])
        XCTAssertTrue(ConnectionTest.commandLine(for: keyed).contains(" -i ~/.ssh/id_ed25519 "), "the shown command never spells out the home folder")
        XCTAssertFalse(ConnectionTest.commandLine(for: keyed).contains(NSHomeDirectory()))
    }

    func testRunsOnceAndReportsSuccessOrTheExactFailure() async {
        var calls: [[String]] = []
        let ok = await ConnectionTest.run(server) { exe, args in
            XCTAssertEqual(exe, "/usr/bin/ssh")
            calls.append(args)
            return .init(status: 0)
        }
        guard case .success = ok else { return XCTFail("expected success") }

        let failed = await ConnectionTest.run(server) { _, args in
            calls.append(args)
            return .init(status: 255, stderr: "photos@gallery.example.com: Permission denied (publickey).\n")
        }
        XCTAssertEqual(failed, .failure("ssh exited with status 255:\nphotos@gallery.example.com: Permission denied (publickey)."))
        XCTAssertEqual(calls.count, 2, "one run per press, no retry")
    }

    func testBadSettingsNeverRunSSH() async {
        for bad in [WebServer(host: "", user: "photos"), WebServer(host: "-oProxyCommand=x", user: "photos"),
                    WebServer(host: "example.com", user: "a b"), WebServer(host: "example.com", user: "me", port: 0)] {
            let outcome = await ConnectionTest.run(bad) { _, _ in
                XCTFail("ssh must not run")
                return .init(status: 0)
            }
            guard case .invalid = outcome else { return XCTFail("expected invalid for \(bad)") }
        }
    }
}
