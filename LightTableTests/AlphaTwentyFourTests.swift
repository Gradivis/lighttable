//
//  AlphaTwentyFourTests.swift
//  LightTableTests
//
//  Alpha 24 closes four contract gaps on the app side, over throwaway galleries in the temporary folder and stand-ins
//  for ssh (never the network, a real server or the user's data): the blank release form (a persona's PDF, uploaded as
//  release-form.pdf only when a release is required), the shared-consent warning, the gallery path read from the
//  engine's install.php (falling back to /proofs/), and the invitation request, built but never sent.
//

import CoreGraphics
import ImageIO
import XCTest

@MainActor
final class AlphaTwentyFourTests: XCTestCase {
    private var root: URL!
    private var finals: URL { root.appending(path: "Finals") }
    private var server: URL { root.appending(path: "server") }
    private var staging: URL { root.appending(path: "staging") }
    private var credentials: CredentialStore!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha24-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func pdf(_ name: String = "blank.pdf", bytes: Data = Data("%PDF-1.4\n% PLACEHOLDER, wording to be supplied by the user\n%%EOF\n".utf8)) throws -> URL {
        let url = root.appending(path: name)
        try bytes.write(to: url)
        return url
    }

    private func gallery(release: Bool) throws -> Gallery {
        let photo = finals.appending(path: "IMG_0001.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let g = Gallery(folder: finals)
        g.name = "Release Test"
        g.proofCode = "RELTEST"
        g.slug = "release-test"
        g.releaseRequired = release
        g.master.enabled = false
        g.profiles = [Profile(id: "anna", name: "Anna", email: "anna@example.com", pin: "222222")]
        credentials.store(g)
        return g
    }

    private func publish(_ g: Gallery, releaseForm: URL?, target: PublishTarget? = nil) async -> PublishJob {
        let target = target ?? LocalFolderTarget(root: server)
        let job = PublishJob(environment: target.environment)
        job.releaseForm = releaseForm
        await job.run(gallery: g, target: target, staging: staging, confirmedLive: target.environment == .live,
                      credentials: credentials, hasher: { "hash-\($0.count)" })
        return job
    }

    // MARK: Gap 1: the blank release form

    func testAPersonaKeepsItsOwnCopyOfABlankReleaseForm() throws {
        let registry = PersonaRegistry(folder: root.appending(path: "Personas"), keys: KeyStore.memory().store)
        let persona = registry.add(name: "Studio")
        let source = try pdf()
        try registry.setReleaseForm(from: source, for: persona.id)
        let copy = try XCTUnwrap(registry.releaseFormURL(for: try XCTUnwrap(registry.persona(persona.id))))
        XCTAssertNotEqual(copy.path, source.path, "copied, never referred to where it was")
        XCTAssertTrue(copy.path.hasPrefix(registry.assetFolder(persona.id).path))
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the original is untouched")

        let reread = PersonaRegistry(folder: root.appending(path: "Personas"), keys: KeyStore.memory().store)
        XCTAssertEqual(reread.persona(persona.id).flatMap(reread.releaseFormURL)?.path, copy.path, "kept in personas.json")

        registry.clearReleaseForm(for: persona.id)
        XCTAssertNil(registry.persona(persona.id).flatMap(registry.releaseFormURL))
    }

    func testOnlyAReadablePDFOfAtMost15MBIsAccepted() throws {
        XCTAssertNil(ReleaseForm.problem(with: try pdf()))
        XCTAssertNotNil(ReleaseForm.problem(with: try pdf("note.pdf", bytes: Data("not a pdf".utf8))), "sniffed, not judged by its name")
        XCTAssertNotNil(ReleaseForm.problem(with: try pdf("empty.pdf", bytes: Data())))
        XCTAssertNotNil(ReleaseForm.problem(with: root.appending(path: "missing.pdf")))
        XCTAssertNotNil(ReleaseForm.problem(with: root), "a folder is not a form")
        var big = Data("%PDF-".utf8)
        big.append(Data(count: ReleaseForm.maxBytes))
        XCTAssertNotNil(ReleaseForm.problem(with: try pdf("big.pdf", bytes: big)))

        let registry = PersonaRegistry(folder: root.appending(path: "Personas"), keys: KeyStore.memory().store)
        let persona = registry.add(name: "Studio")
        XCTAssertThrowsError(try registry.setReleaseForm(from: try pdf("note.pdf", bytes: Data("not a pdf".utf8)), for: persona.id))
        XCTAssertNil(registry.persona(persona.id).flatMap(registry.releaseFormURL))
    }

    func testTheFormIsUploadedWithTheImagesOnlyWhenAReleaseIsRequired() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let form = try pdf()
        let g = try gallery(release: true)
        let job = await publish(g, releaseForm: form)
        XCTAssertEqual(job.phase, .done(nil))
        let uploaded = server.appending(path: "RELTEST/release-form.pdf")
        XCTAssertEqual(try Data(contentsOf: uploaded), try Data(contentsOf: form))

        // Not required any more: nothing new goes up, and the copy already there is left (the engine ignores it).
        g.releaseRequired = false
        let again = await publish(g, releaseForm: form)
        XCTAssertEqual(again.phase, .done(nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.appending(path: "upload/release-form.pdf").path), "not staged")
    }

    func testARequiredReleaseWithNoFormPublishesAndIsWarnedAbout() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery(release: true)
        XCTAssertNotNil(ReleaseForm.warning(for: g, form: nil))
        XCTAssertNil(ReleaseForm.warning(for: g, form: try pdf()))
        g.releaseRequired = false
        XCTAssertNil(ReleaseForm.warning(for: g, form: nil), "no release, nothing to warn about")
        g.releaseRequired = true
        let job = await publish(g, releaseForm: nil)
        XCTAssertEqual(job.phase, .done(nil), "a reminder, never a block")
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "RELTEST/release-form.pdf").path))
    }

    func testAFormThatIsNoLongerAPDFStopsThePublishBeforeAnythingGoesUp() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery(release: true)
        let job = await publish(g, releaseForm: try pdf("swapped.pdf", bytes: Data("<html>".utf8)))
        guard case let .failed(message) = job.phase else { return XCTFail("expected a failure, got \(job.phase)") }
        XCTAssertTrue(message.contains("release form"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "RELTEST").path), "nothing uploaded")
    }

    // MARK: Gap 2: consent shared across profiles

    func testConsentSharedByMoreThanOneVisitorIsWarnedAboutWithPlaceholderWording() throws {
        let g = Gallery(folder: finals)
        g.consent = true
        g.master.enabled = false
        g.profiles = [Profile(id: "anna", name: "Anna", pin: "222222")]
        XCTAssertNil(PublishPlan.consentWarning(g), "one profile and no Master PIN shares with nobody")
        g.master.enabled = true
        XCTAssertNotNil(PublishPlan.consentWarning(g), "the Master PIN can read the ticks")
        g.master.enabled = false
        g.profiles.append(Profile(id: "ben", name: "Ben", pin: "333333"))
        let warning = try XCTUnwrap(PublishPlan.consentWarning(g))
        XCTAssertTrue(warning.contains("Anna") && warning.contains("Ben"), warning)
        XCTAssertTrue(warning.contains(Placeholder.marker), "what visitors are told is the user's to word")
        g.consent = false
        XCTAssertNil(PublishPlan.consentWarning(g))
    }

    // MARK: Gap 3: the gallery path from install.php

    func testTheGalleryPathComesFromBaseURLThenCookiePathThenProofs() {
        let both = """
        <?php
        // 'base_url' => 'https://commented.example.com/nope',
        return [
            'base_url'    => 'https://gallery.example.com/galleries',
            'cookie_path' => '/proofs/',
        ];
        """
        XCTAssertEqual(GalleryPath.fromInstallPHP(both), "/galleries/")
        XCTAssertEqual(GalleryPath.fromInstallPHP(#"return ["base_url" => "https://g.example.com/", "cookie_path" => "/x/"];"#), "/")
        // intrepidlibertine.com's install.php: base_url left unset, so the engine (and the app) use cookie_path.
        XCTAssertEqual(GalleryPath.fromInstallPHP("<?php\nreturn [\n    'cookie_path'   => '/proofs/',\n];"), "/proofs/")
        XCTAssertEqual(GalleryPath.fromInstallPHP("return ['cookie_path' => '/client-galleries'];"), "/client-galleries/")
        XCTAssertEqual(GalleryPath.fromInstallPHP("return ['base_url' => getenv('X'), 'cookie_path' => '/p/'];"), "/p/", "only literal values")
        for unusable in ["", "<?php return [];", "return ['base_url' => 'http://g.example.com/x'];",
                         "return ['cookie_path' => 'proofs/'];", "return ['cookie_path' => '/a/../b/'];",
                         "return ['cookie_path' => '/a b/'];", "return ['base_url' => 'https://g.example.com/<x>'];"] {
            XCTAssertNil(GalleryPath.fromInstallPHP(unusable), unusable)
        }
        XCTAssertEqual(GalleryPath.fallback, "/proofs/")
    }

    func testTheRsyncTargetReadsInstallPHPReadOnlyAndFallsBackOnAnyFailure() async throws {
        var s = WebServer(host: "gallery.example.com", user: "photos", port: 22)
        s.devPath = "public_html/dev/gallery"
        s.devAddress = "dev.example.com"
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        XCTAssertEqual(RsyncTarget.installCommand(base: "public_html/dev/gallery"),
                       "cd && if [ -e public_html/dev/gallery/install.php ] || [ -L public_html/dev/gallery/install.php ];"
                       + " then head -c 65536 -- public_html/dev/gallery/install.php; else exit 44; fi")

        let calls = Calls()
        var answer = ConnectionTest.Output(status: 0, stdout: "<?php return ['cookie_path' => '/galleries/'];")
        t.runner = { executable, arguments in calls.add(arguments.last ?? ""); return answer }
        let path = try await t.galleryPath()
        XCTAssertEqual(path, "/galleries/")
        XCTAssertEqual(calls.all, [RsyncTarget.installCommand(base: "public_html/dev/gallery")], "one read, nothing else")
        XCTAssertEqual(t.link(slug: "anna", path: "/galleries/"), URL(string: "https://dev.example.com/galleries/anna/"))
        XCTAssertEqual(t.link(slug: "anna"), URL(string: "https://dev.example.com/proofs/anna/"), "the fallback")

        for failing in [ConnectionTest.Output(status: RsyncTarget.noConfigStatus), .init(status: 1, stderr: "no such file"),
                        .init(status: 0, stdout: "garbage")] {
            answer = failing
            let none = try await t.galleryPath()
            XCTAssertNil(none, "\(failing): the caller falls back to /proofs/")
        }
        // Alpha 29: a failed login is never taken for "no path"; it stops the publish.
        answer = .init(status: 255, stderr: "refused")
        do { _ = try await t.galleryPath(); XCTFail("a failed login must throw") } catch {
            XCTAssertTrue(error.localizedDescription.contains("not retried"), error.localizedDescription)
        }
    }

    func testALivePublishRecordsTheGalleryPathAndProfileLinksUseIt() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery(release: false)
        g.site = "gallery.example.com"
        XCTAssertTrue(g.link(for: g.profiles[0]).hasPrefix("https://gallery.example.com/proofs/release-test/?k="), "before any publish")

        // LIVE since alpha 26: a DEV publish no longer records it (AlphaTwentySixTests).
        let job = await publish(g, releaseForm: nil, target: PathTarget(inner: LocalFolderTarget(root: server, environment: .live), path: "/galleries/"))
        XCTAssertEqual(job.phase, .done(URL(string: "https://dev.example.com/galleries/release-test/")))
        XCTAssertEqual(g.urlPath, "/galleries/")
        XCTAssertTrue(g.link(for: g.profiles[0]).hasPrefix("https://gallery.example.com/galleries/release-test/?k="))

        g.flush()
        let sidecar = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: finals.appending(path: "gallery.json"))) as? [String: Any])
        XCTAssertEqual((sidecar["publish"] as? [String: Any])?["url_path"] as? String, "/galleries/")
        XCTAssertEqual(Gallery(folder: finals).urlPath, "/galleries/", "read back")

        var hand = sidecar
        hand["publish"] = ["state": "dev", "url_path": "javascript:alert(1)"]
        try JSONSerialization.data(withJSONObject: hand).write(to: finals.appending(path: "gallery.json"))
        XCTAssertEqual(Gallery(folder: finals).urlPath, GalleryPath.fallback, "a hand-edited path that is not a path is ignored")
    }

    // MARK: Gap 4: invitations, built and never sent

    func testAnInvitationIsAlwaysADryRunWithThePlaintextOnlyOnStdin() throws {
        XCTAssertFalse(Invitation.sendsEmail)
        let request = try XCTUnwrap(Invitation.request(base: "public_html/proofs", code: "RELTEST",
                                                       profile: Profile(id: "anna", name: "Anna", email: "anna@example.com",
                                                                        pin: "222222", linkToken: "ab12"),
                                                       galleryBase: "https://gallery.example.com/proofs/"))
        XCTAssertEqual(request.command, "cd && php -d log_errors=0 public_html/proofs/bin/invite.php RELTEST anna --dry-run")
        XCTAssertFalse(request.command.contains("222222") || request.command.contains("ab12"), "never in argv")
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: request.input) as? [String: String])
        XCTAssertEqual(input, ["pin": "222222", "link_token": "ab12", "base_url": "https://gallery.example.com/proofs"])

        XCTAssertNil(Invitation.request(base: "public_html/proofs", code: "RELTEST",
                                        profile: Profile(id: "ben", name: "Ben", pin: "333333"), galleryBase: "https://g.example.com/proofs/"),
                     "no email")
        XCTAssertNil(Invitation.request(base: "public_html/proofs", code: "RELTEST",
                                        profile: Profile(id: "cat", name: "Cat", email: "cat@example.com"), galleryBase: "https://g.example.com/proofs/"),
                     "neither PIN nor link")
        XCTAssertNil(Invitation.request(base: "a b", code: "RELTEST",
                                        profile: Profile(id: "anna", name: "Anna", email: "anna@example.com", pin: "1"), galleryBase: "https://g.example.com/"),
                     "a folder that can't go to a remote shell")
        XCTAssertNil(Invitation.request(base: "public_html/proofs", code: "rel test",
                                        profile: Profile(id: "anna", name: "Anna", email: "anna@example.com", pin: "1"), galleryBase: "https://g.example.com/"))
    }

    func testTheSummaryNamesWhoWouldBeInvitedAndWhyOthersWouldNot() {
        let g = Gallery(folder: finals)
        g.profiles = [Profile(id: "anna", name: "Anna", email: "anna@example.com", pin: "222222"),
                      Profile(id: "ben", name: "Ben", pin: "333333"),
                      Profile(id: "cat", name: "Cat", email: "not an address", pin: "444444")]
        let summary = Invitation.summary(for: g)
        XCTAssertEqual(summary.ready, ["Anna"])
        XCTAssertEqual(summary.skipped.map(\.name), ["Ben", "Cat"])
        XCTAssertTrue(summary.text.contains(Placeholder.marker), summary.text)
        XCTAssertTrue(summary.text.contains("not sent"), summary.text)
    }
}

/// A target that reports `path` as install.php's gallery path and a DEV address, around a local folder.
private struct PathTarget: PublishTarget {
    let inner: LocalFolderTarget
    let path: String
    var environment: PublishEnvironment { inner.environment }
    func link(slug: String) -> URL? { link(slug: slug, path: GalleryPath.fallback) }
    func link(slug: String, path: String) -> URL? { URL(string: "https://dev.example.com\(path)\(slug)/") }
    func galleryPath() async -> String? { path }
    func engine() async throws -> EngineInfo { try await inner.engine() }
    func liveConfig(code: String) async throws -> Data? { try await inner.liveConfig(code: code) }
    func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws { try await inner.upload(folder, code: code, step: step) }
    func confirmApartFromLive(code: String) async throws {}
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    func add(_ command: String) { lock.withLock { recorded.append(command) } }
    var all: [String] { lock.withLock { recorded } }
}
