//
//  AlphaTwentySixTests.swift
//  LightTableTests
//
//  Alpha 26, over throwaway galleries and status files in the temporary folder (never PhotoBomb's own file, a server
//  or the Keychain): channel names PhotoBomb adds later (Mastodon) read as plain text; only a LIVE publish records the
//  gallery path; the Publish sheet and publish_dev really pass the persona's release form into the publish; and a
//  persona's release form name is a bare file name.
//

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class AlphaTwentySixTests: XCTestCase {
    private var root: URL!
    private var finals: URL { root.appending(path: "Finals") }
    private var server: URL { root.appending(path: "server") }
    private var staging: URL { root.appending(path: "staging") }
    private var credentials: CredentialStore!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha26-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
    }

    override func tearDown() async throws {
        for job in PublishJob.publishing { job.stop() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func status(_ items: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": 1, "updatedAt": "2026-11-09T10:00:00Z", "items": items])
    }

    private func pdf(_ name: String = "blank.pdf") throws -> URL {
        let url = root.appending(path: name)
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: url)
        return url
    }

    private func jpeg(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func gallery(in folder: URL, release: Bool) throws -> Gallery {
        try jpeg(folder.appending(path: "IMG_0001.jpg"))
        let g = Gallery(folder: folder)
        g.name = "Alpha 26"
        g.proofCode = "ALPHA26"
        g.slug = "alpha-26"
        g.releaseRequired = release
        g.master.enabled = false
        g.profiles = [Profile(id: "anna", name: "Anna", email: "anna@example.com", pin: "222222")]
        credentials.store(g)
        return g
    }

    // MARK: 1. Channel names PhotoBomb adds later

    func testAMastodonPostWithALinkCountsAsPosted() throws {
        let items = try XCTUnwrap(PhotoBombStatus.parse(try status([
            ["path": "/x/a.jpg", "state": "posted",
             "channels": [["name": "mastodon", "state": "posted", "at": "2026-11-09T09:30:00Z", "link": "https://mastodon.social/@x/1"]]],
        ])))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].channels.map(\.name.label), ["Mastodon"])
        XCTAssertTrue(items[0].channels[0].publiclyPosted)
        let chip = PhotoBombStatus.chip(items[0])
        XCTAssertEqual(chip.label, "Posted to Mastodon")
        XCTAssertEqual(chip.tone, .done)
        XCTAssertEqual(items[0].reported, "posted")
        XCTAssertEqual(items[0].channels[0].name.rawValue, "mastodon", "Assistant gets the plain name")
    }

    func testKnownChannelsComeFirstThenNewOnesInTheOrderTheyAppear() throws {
        let items = try XCTUnwrap(PhotoBombStatus.parse(try status([
            ["path": "/x/a.jpg", "state": "posted", "channels": [
                ["name": "pixelfed", "state": "posted", "link": "https://pixelfed.example/p/1"],
                ["name": "mastodon", "state": "posted", "link": "https://mastodon.social/@x/1"],
                ["name": "mastodon", "state": "posted", "link": "https://mastodon.social/@x/2"],
                ["name": "reddit", "state": "posted", "link": "https://www.reddit.com/r/a/1"]]],
        ])))
        XCTAssertEqual(PhotoBombStatus.chip(items[0]).label,
                       "Posted to " + ListFormatter.localizedString(byJoining: ["Reddit", "Pixelfed", "Mastodon"]))
    }

    func testAHostileChannelNameIsPlainCutAndCapitalisedAndAnEmptyOneIsIgnored() throws {
        let hostile = "\u{202E}masto\u{0007}\u{200F}don\n" + String(repeating: "x", count: 200)
        let items = try XCTUnwrap(PhotoBombStatus.parse(try status([
            ["path": "/x/a.jpg", "state": "posted", "channels": [
                ["name": hostile, "state": "posted", "link": "https://evil.example/1"],
                ["name": "\u{200B}\u{0007}\u{202E}", "state": "posted", "link": "https://evil.example/2"],
                ["name": "   ", "state": "posted", "link": "https://evil.example/3"]]],
        ])))
        let channels = items[0].channels
        XCTAssertEqual(channels.count, 1, "a name with nothing left after stripping is ignored")
        let label = channels[0].name.label
        XCTAssertEqual(label.count, PhotoBombStatus.channelNameLength)
        XCTAssertTrue(label.hasPrefix("Mastodonxxx"), label)
        XCTAssertFalse(label.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) })
        XCTAssertFalse(channels[0].name.rawValue.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) })
        XCTAssertLessThanOrEqual(channels[0].name.rawValue.count, PhotoBombStatus.channelNameLength)
    }

    func testADryRunOnANewChannelNeverReadsAsPosted() throws {
        let items = try XCTUnwrap(PhotoBombStatus.parse(try status([
            ["path": "/x/dry.jpg", "state": "dry_run", "channels": [["name": "mastodon", "state": "dry_run"]]],
            ["path": "/x/old.jpg", "state": "posted", "channels": [["name": "mastodon", "state": "dry_run"]]],
            ["path": "/x/nolink.jpg", "state": "posted", "channels": [["name": "mastodon", "state": "posted"]]],
        ])))
        XCTAssertEqual(items.map { PhotoBombStatus.chip($0).label },
                       ["Dry run, not posted", "Marked posted, no link · Dry run on Mastodon", "Marked posted, no link"])
        XCTAssertEqual(items.map(\.reported), ["dry_run", "posted_no_link", "posted_no_link"])
        XCTAssertEqual(items.map { PhotoBombStatus.chip($0).tone }, [.quiet, .waiting, .waiting])
    }

    // MARK: 2. Only a LIVE publish records the gallery path

    func testADevPublishDoesNotChangeTheLiveGalleryPath() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery(in: finals, release: false)
        g.site = "gallery.example.com"
        let job = PublishJob(environment: .dev)
        await job.run(gallery: g, target: InstallPathTarget(inner: LocalFolderTarget(root: server), path: "/dev-galleries/", host: "dev.example.com"),
                      staging: staging, credentials: credentials, hasher: { "hash-\($0.count)" })
        XCTAssertEqual(job.phase, .done(URL(string: "https://dev.example.com/dev-galleries/alpha-26/")), "the DEV link uses the DEV path")
        XCTAssertNil(g.publishedPath)
        XCTAssertEqual(g.urlPath, GalleryPath.fallback)
        XCTAssertTrue(g.link(for: g.profiles[0]).hasPrefix("https://gallery.example.com/proofs/alpha-26/?k="))
        g.flush()
        XCTAssertNil(Gallery(folder: finals).publishedPath, "nothing in the sidecar")
    }

    func testALivePublishRecordsTheGalleryPathAndALaterDevPublishLeavesIt() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery(in: finals, release: false)
        g.site = "gallery.example.com"
        let live = PublishJob(environment: .live)
        await live.run(gallery: g, target: InstallPathTarget(inner: LocalFolderTarget(root: server, environment: .live), path: "/galleries/", host: "gallery.example.com"),
                       staging: staging, confirmedLive: true, credentials: credentials, hasher: { "hash-\($0.count)" })
        XCTAssertEqual(live.phase, .done(URL(string: "https://gallery.example.com/galleries/alpha-26/")))
        XCTAssertEqual(g.urlPath, "/galleries/")

        let dev = PublishJob(environment: .dev)
        await dev.run(gallery: g, target: InstallPathTarget(inner: LocalFolderTarget(root: root.appending(path: "dev")), path: "/dev-galleries/", host: "dev.example.com"),
                      staging: staging, credentials: credentials, hasher: { "hash-\($0.count)" })
        XCTAssertEqual(dev.phase, .done(URL(string: "https://dev.example.com/dev-galleries/alpha-26/")))
        XCTAssertEqual(g.urlPath, "/galleries/", "the LIVE path stays")
        XCTAssertTrue(g.link(for: g.profiles[0]).hasPrefix("https://gallery.example.com/galleries/alpha-26/?k="))
        g.flush()
        XCTAssertEqual(Gallery(folder: finals).urlPath, "/galleries/")
    }

    // MARK: 3. The release form really goes into the publish

    private func personaLibrary(form: Bool) throws -> (Library, Gallery, URL?) {
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let personas = PersonaRegistry(folder: data, keys: KeyStore.memory().store)
        var persona = personas.add(name: "Studio", id: "studio")
        persona.server.devPath = server.path
        persona.server.livePath = root.appending(path: "live").path
        personas.update(persona)
        if form { try personas.setReleaseForm(from: try pdf(), for: persona.id) }
        let library = Library(persist: false, showDemo: false, personas: personas)
        let folder = root.appending(path: "Gallery")
        try jpeg(folder.appending(path: "IMG_0001.jpg"))
        let g = library.add(folder, persona: persona.id)
        g.proofCode = "ALPHA26"
        g.slug = "alpha-26"
        g.releaseRequired = true
        g.master.pin = "111111"
        credentials.store(g)
        return (library, g, personas.persona(persona.id).flatMap(personas.releaseFormURL))
    }

    /// The very function the Publish sheet starts its job with (alpha 27); `testTheSheetAndGalleryDetailUseThatFunction`
    /// fails if either view stops going through it.
    private func sheetJob(_ library: Library, _ g: Gallery) -> PublishJob {
        library.publishJob(.dev, for: g)
    }

    /// The views are not compiled into the tests, so their source is read: the sheet makes every job through
    /// `library.publishJob` and nothing else, and GalleryDetail hands the sheet the library.
    func testTheSheetAndGalleryDetailUseThatFunction() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable/Views")
        let sheet = try String(contentsOf: views.appending(path: "PublishSheet.swift"), encoding: .utf8)
        XCTAssertTrue(sheet.contains("let new = library.publishJob(environment, for: gallery)"))
        XCTAssertFalse(sheet.contains("PublishJob(environment"), "the sheet makes no job of its own")
        XCTAssertTrue(sheet.contains("private var releaseForm: URL? { library.releaseForm(for: gallery) }"))
        let detail = try String(contentsOf: views.appending(path: "GalleryDetail.swift"), encoding: .utf8)
        let open = try XCTUnwrap(detail.range(of: "PublishSheet(gallery: gallery"))
        let call = detail[open.lowerBound...].prefix { $0 != "}" }
        XCTAssertTrue(call.contains("library: library"), String(call))
    }

    func testThePublishSheetPassesThePersonasFormIntoThePublish() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let (library, g, copy) = try personaLibrary(form: true)
        let form = try XCTUnwrap(copy)
        let job = sheetJob(library, g)
        XCTAssertEqual(job.releaseForm, form)
        let target = FormRecordingTarget(inner: LocalFolderTarget(root: server))
        await job.run(gallery: g, target: target, staging: staging, credentials: credentials, hasher: { "hash-\($0.count)" })
        XCTAssertEqual(job.phase, .done(nil))
        XCTAssertEqual(target.seen.all, [true], "release-form.pdf was in the upload")
        XCTAssertEqual(try Data(contentsOf: server.appending(path: "ALPHA26/release-form.pdf")), try Data(contentsOf: form))
    }

    func testThePublishSheetPassesNoFormWhenNoneIsChosen() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let (library, g, copy) = try personaLibrary(form: false)
        XCTAssertNil(copy)
        XCTAssertNil(library.releaseForm(for: g))
        let job = sheetJob(library, g)
        XCTAssertNil(job.releaseForm)
        let target = FormRecordingTarget(inner: LocalFolderTarget(root: server))
        await job.run(gallery: g, target: target, staging: staging, credentials: credentials, hasher: { "hash-\($0.count)" })
        XCTAssertEqual(job.phase, .done(nil))
        XCTAssertEqual(target.seen.all, [false])
    }

    private func publishDev(_ library: Library, _ g: Gallery, target: FormRecordingTarget) async throws -> PublishJob {
        let values = ArtemisSwitches.Values()
        let credentials = credentials!
        let staging = staging
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values),
                                 devTarget: { server in server.target(.dev).map { _ in target } },
                                 publisher: { job, g, target, stop in
                                     await job.run(gallery: g, target: target, staging: staging, credentials: credentials,
                                                   hasher: { "hash-\($0.count)" }, stopReason: stop)
                                 },
                                 publishWait: .seconds(30))
        let registry = try tools.makeRegistry()
        guard case .ok(let reply) = try await registry.tools["publish_dev"]!.run(["gallery": .string(ArtemisTools.id(of: g))]) else {
            throw ToolError("publish_dev asked for confirmation")
        }
        XCTAssertEqual(reply["status"], "published", "\(reply)")
        return try XCTUnwrap(g.artemisPublish)
    }

    func testPublishDevPassesThePersonasFormIntoThePublish() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let (library, g, copy) = try personaLibrary(form: true)
        let target = FormRecordingTarget(inner: LocalFolderTarget(root: server))
        let job = try await publishDev(library, g, target: target)
        XCTAssertEqual(job.releaseForm, try XCTUnwrap(copy))
        XCTAssertEqual(target.seen.all, [true])
    }

    func testPublishDevPassesNoFormWhenNoneIsChosen() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let (library, g, _) = try personaLibrary(form: false)
        let target = FormRecordingTarget(inner: LocalFolderTarget(root: server))
        let job = try await publishDev(library, g, target: target)
        XCTAssertNil(job.releaseForm)
        XCTAssertEqual(target.seen.all, [false])
    }

    func testACopyAlreadyOnTheServerIsLeftWhenAReleaseStopsBeingRequired() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let (library, g, _) = try personaLibrary(form: true)
        let first = sheetJob(library, g)
        await first.run(gallery: g, target: LocalFolderTarget(root: server), staging: staging, credentials: credentials, hasher: { "hash-\($0.count)" })
        let onServer = server.appending(path: "ALPHA26/release-form.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: onServer.path))

        g.releaseRequired = false
        let again = sheetJob(library, g)
        await again.run(gallery: g, target: LocalFolderTarget(root: server), staging: staging, credentials: credentials, hasher: { "hash-\($0.count)" })
        XCTAssertEqual(again.phase, .done(nil))
        XCTAssertTrue(FileManager.default.fileExists(atPath: onServer.path), "left on the server")

        // The rsync request: only the app-owned image folders are ever synced with --delete, never the gallery root.
        var s = WebServer(host: "gallery.example.com", user: "photos", port: 22)
        s.devPath = "public_html/dev/gallery"
        s.devAddress = "dev.example.com"
        let t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        let passes = t.passes(from: staging.appending(path: "upload"), code: "ALPHA26")
        let remoteRoot = "photos@gallery.example.com:public_html/dev/gallery/ALPHA26/"
        let images = try XCTUnwrap(passes.first)
        XCTAssertEqual(images.label, "Uploading images")
        XCTAssertFalse(images.arguments.contains("--delete"))
        XCTAssertEqual(images.arguments.last, remoteRoot)
        let deleting = passes.filter { $0.arguments.contains("--delete") }
        XCTAssertFalse(deleting.isEmpty, "the --delete passes are there, so this test checks them")
        XCTAssertEqual(Set(deleting.compactMap(\.arguments.last)), Set(AppOwned.folders.map { remoteRoot + $0 + "/" }))
        for pass in deleting {
            let remote = try XCTUnwrap(pass.arguments.last)
            XCTAssertNotEqual(remote, remoteRoot, "a --delete at the gallery root would remove release-form.pdf")
            XCTAssertTrue(AppOwned.folders.contains { remote == remoteRoot + $0 + "/" }, remote)
        }
        XCTAssertFalse(passes.flatMap(\.arguments).contains { $0.contains("delete-excluded") || $0.contains(ReleaseForm.fileName) })
    }

    // MARK: 4b. Escape in Home's search field

    func testEscapeInHomesSearchFieldLeavesItForHome() {
        XCTAssertEqual(NavigationMap.edges(from: .search).first { $0.input == .escape }?.outcome, .to(.home))
        // The field is being edited there, so the key monitor leaves Esc to the field's own onExitCommand.
        XCTAssertFalse(BackKeyRule(keyCode: BackKeyRule.escapeKeyCode, modifiers: [], inMainWindow: true, sheetOpen: false,
                                   editingText: true, loupeOpen: false, canGoBack: true).takesQuietEscape)
    }

    // MARK: 4c. The persona's release form name is a bare file name

    func testAReleaseFormNameThatIsNotABareFileNameIsIgnored() throws {
        let registry = PersonaRegistry(folder: root.appending(path: "Personas"), keys: KeyStore.memory().store)
        var persona = registry.add(name: "Studio", id: "studio")
        for name in ["../../secret.pdf", "sub/form.pdf", "/etc/hosts", "..", ".", ""] {
            persona.releaseFormFile = name
            XCTAssertNil(registry.releaseFormURL(for: persona), name)
        }
        persona.releaseFormFile = "release-form-1a2b3c4d.pdf"
        XCTAssertEqual(registry.releaseFormURL(for: persona), registry.assetFolder(persona.id).appending(path: "release-form-1a2b3c4d.pdf"))

        // Clearing a hand-edited name never removes anything outside the persona's folder.
        let outside = root.appending(path: "outside.pdf")
        try Data("%PDF-".utf8).write(to: outside)
        persona.releaseFormFile = "../../outside.pdf"
        registry.update(persona)
        registry.clearReleaseForm(for: persona.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
}

/// Reports `path` as install.php's gallery path, with links on `host`, around a local folder.
private struct InstallPathTarget: PublishTarget {
    let inner: LocalFolderTarget
    let path: String
    let host: String
    var environment: PublishEnvironment { inner.environment }
    func link(slug: String) -> URL? { link(slug: slug, path: GalleryPath.fallback) }
    func link(slug: String, path: String) -> URL? { URL(string: "https://\(host)\(path)\(slug)/") }
    func galleryPath() async -> String? { path }
    func engine() async throws -> EngineInfo { try await inner.engine() }
    func liveConfig(code: String) async throws -> Data? { try await inner.liveConfig(code: code) }
    func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws { try await inner.upload(folder, code: code, step: step) }
    func confirmApartFromLive(code: String) async throws {}
}

/// Records, at each upload, whether the staged folder holds the release form.
private struct FormRecordingTarget: PublishTarget {
    let inner: LocalFolderTarget
    let seen = Seen()
    var environment: PublishEnvironment { inner.environment }
    func link(slug: String) -> URL? { nil }
    func engine() async throws -> EngineInfo { try await inner.engine() }
    func liveConfig(code: String) async throws -> Data? { try await inner.liveConfig(code: code) }
    func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws {
        seen.add(FileManager.default.fileExists(atPath: folder.appending(path: ReleaseForm.fileName).path))
        try await inner.upload(folder, code: code, step: step)
    }
    func confirmApartFromLive(code: String) async throws {}
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    func add(_ value: Bool) { lock.withLock { values.append(value) } }
    var all: [Bool] { lock.withLock { values } }
}
