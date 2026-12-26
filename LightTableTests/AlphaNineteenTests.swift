//
//  AlphaNineteenTests.swift
//  LightTableTests
//
//  Alpha 19, from the review of slice 3: the server's own view of DEV and LIVE before any DEV publish, with a stand-in
//  for ssh that answers as `cd && pwd -P && realpath -m` would on a server with a made-up home and links, so nothing
//  here logs in anywhere or uses the network.
//

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Stands in for ssh and rsync: answers the apart check as the server would, the engine and config reads as a fresh
/// engine does, and records every call.
final class FakeServer: @unchecked Sendable {
    let home = "/home/gallery"
    /// Links on the "server": a folder (absolute) that resolves to another.
    var links: [String: String] = [:]
    /// When set, the apart check's answer instead of resolving.
    var apartAnswer: ConnectionTest.Output?
    private let lock = NSLock()
    private var recorded: [(String, [String])] = []

    var calls: [(String, [String])] { lock.withLock { recorded } }
    var commands: [String] { calls.compactMap { $0.0.hasSuffix("ssh") ? $0.1.last : "rsync" } }
    var rsyncCalls: Int { calls.filter { $0.0.hasSuffix("rsync") }.count }

    /// What the remote shell and realpath -m would make of one word of the command.
    func resolve(_ word: String) -> String {
        var w = word
        var path: String
        if w.hasPrefix("~") {
            let slash = w.firstIndex(of: "/") ?? w.endIndex
            let user = String(w[w.index(after: w.startIndex)..<slash])
            w = String(w[slash...])
            path = (user.isEmpty || user == "gallery" ? home : "/home/" + user) + w.replacingOccurrences(of: "'", with: "")
        } else {
            w = w.replacingOccurrences(of: "'", with: "")
            path = w.hasPrefix("/") ? w : home + "/" + w
        }
        path = (path as NSString).standardizingPath
        for (link, target) in links where path == link || path.hasPrefix(link + "/") { path = target + path.dropFirst(link.count) }
        return path
    }

    func run(_ executable: String, _ arguments: [String]) -> ConnectionTest.Output {
        lock.withLock { recorded.append((executable, arguments)) }
        guard executable.hasSuffix("ssh"), let command = arguments.last else { return .init(status: 0) }
        if command.hasPrefix("cd && pwd -P && realpath -m -- ") {
            if let apartAnswer { return apartAnswer }
            let words = command.dropFirst("cd && pwd -P && realpath -m -- ".count).split(separator: " ").map(String.init)
            return .init(status: 0, stdout: ([home] + words.map(resolve)).joined(separator: "\n") + "\n")
        }
        if command.contains("version.php") { return .init(status: 0, stdout: #"{"engine":"1.0.0","contract":{"min":1,"max":1}}"#) }
        if command.contains("config.json") { return .init(status: RsyncTarget.noConfigStatus) }
        return .init(status: 1, stderr: "unexpected")
    }
}

final class DevApartFromLiveTests: XCTestCase {
    private func server(dev: String, live: String) -> WebServer {
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = dev
        s.livePath = live
        s.devAddress = "dev.example.com"
        s.siteAddress = "gallery.example.com"
        return s
    }

    private func target(_ s: WebServer, _ fake: FakeServer) throws -> RsyncTarget {
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = { fake.run($0, $1) }
        return t
    }

    /// The check's message, or nil when it let the pair through. Exactly one ssh call either way: never a retry.
    private func refusal(dev: String, live: String, _ fake: FakeServer = FakeServer()) async throws -> String? {
        let t = try target(server(dev: dev, live: live), fake)
        defer { XCTAssertEqual(fake.calls.count, 1, "\(dev) | \(live): one ssh call, never retried") }
        do { try await t.confirmApartFromLive(code: "ONEX"); return nil } catch { return error.localizedDescription }
    }

    func testTheCommandQuotesFoldersAndLeavesOnlyALeadingTildeBare() {
        XCTAssertEqual(RsyncTarget.apartCommand(dev: "public_html/dev/proofs", live: "public_html/proofs", code: "ONEX"),
                       "cd && pwd -P && realpath -m -- 'public_html/dev/proofs' 'public_html/proofs' 'public_html/dev/proofs/ONEX'")
        XCTAssertEqual(RsyncTarget.remoteWord("~/public_html/proofs"), "~/'public_html/proofs'")
        XCTAssertEqual(RsyncTarget.remoteWord("~gallery/public_html/proofs"), "~gallery/'public_html/proofs'")
        XCTAssertEqual(RsyncTarget.remoteWord("~"), "~")
        XCTAssertEqual(RsyncTarget.remoteWord("~/"), "~/")
        XCTAssertEqual(RsyncTarget.remoteWord("/"), "'/'")
        XCTAssertEqual(RsyncTarget.remoteWord("-x"), "'-x'", "after --, and quoted")
        for bad in ["", "a b", "a;rm", "../x", "a/../b", "$(x)", "~a~b/x", "a'b"] { XCTAssertNil(RsyncTarget.remoteWord(bad), bad) }
        XCTAssertNil(RsyncTarget.apartCommand(dev: "dev", live: "live folder", code: "ONEX"))
        XCTAssertEqual(RsyncTarget.apartCommand(dev: "dev", live: nil, code: "ONEX"), "cd && pwd -P && realpath -m -- 'dev' 'dev/ONEX'")
    }

    func testFoldersTheServerResolvesApartAreAllowed() async throws {
        let fine = try await refusal(dev: "dev.example.com/proofs", live: "public_html/proofs")
        XCTAssertNil(fine)
        let alsoFine = try await refusal(dev: "~/public_html/dev-proofs", live: "/home/gallery/public_html/proofs")
        XCTAssertNil(alsoFine)
    }

    func testMixedFormsThatResolveToOneFolderAreRefused() async throws {
        let pairs = [("/home/gallery/public_html/proofs", "public_html/proofs"),
                     ("~gallery/public_html/proofs", "public_html/proofs"),
                     ("./public_html/proofs", "/home/gallery/public_html//proofs"),
                     ("/home/gallery/public_html/proofs/dev", "public_html/proofs"),
                     ("public_html", "~gallery/public_html/proofs")]
        for (dev, live) in pairs {
            XCTAssertNil(ArtemisTools.devProblem(server(dev: dev, live: live)), "\(dev) | \(live): the strings alone can't tell")
            let message = try await refusal(dev: dev, live: live)
            XCTAssertNotNil(message, "\(dev) | \(live)")
            XCTAssertTrue(message?.contains("Nothing was uploaded or deleted") == true, message ?? "")
        }
    }

    func testADevFolderThatIsALinkIntoLiveIsRefused() async throws {
        let fake = FakeServer()
        fake.links = ["/home/gallery/dev.example.com/proofs": "/home/gallery/public_html/proofs/staging"]
        let message = try await refusal(dev: "dev.example.com/proofs", live: "public_html/proofs", fake)
        XCTAssertTrue(message?.contains("inside the other") == true, message ?? "")
        let same = FakeServer()
        same.links = ["/home/gallery/dev.example.com": "/home/gallery/public_html"]
        let equal = try await refusal(dev: "dev.example.com/proofs", live: "public_html/proofs", same)
        XCTAssertTrue(equal?.contains("is the LIVE folder") == true, equal ?? "")
    }

    func testTheRootTheHomeFolderAndAnythingHoldingItAreRefused() async throws {
        for dev in ["/", "~", ".", "~/", "/home/gallery", "/home", "~gallery"] {
            let message = try await refusal(dev: dev, live: "public_html/proofs")
            XCTAssertNotNil(message, dev)
        }
        let liveHome = try await refusal(dev: "dev/proofs", live: "~")
        XCTAssertNotNil(liveHome)
    }

    func testAnUnexpectedAnswerAFailureOrATimeoutRefusesFailingClosed() async throws {
        let answers: [ConnectionTest.Output] = [
            .init(status: 0, stdout: "garbage"),
            .init(status: 0, stdout: ""),
            .init(status: 0, stdout: "/home/gallery\n/home/gallery/dev\n"),
            .init(status: 0, stdout: "/home/gallery\n/home/gallery/dev\n/home/gallery/live\n/extra\n"),
            .init(status: 0, stdout: "/home/gallery\nhome/gallery/dev\n/home/gallery/live\n"),
            .init(status: 0, stdout: "/home/gallery\n/home/gallery/x/../live\n/home/gallery/live\n"),
            .init(status: 0, stdout: "/home/gallery\n/home/gallery//dev\n/home/gallery/live\n"),
            .init(status: 0, stdout: "/home/gallery\n/home/gallery/dev/\n/home/gallery/live\n"),
            .init(status: 15, stderr: "\nNo answer after 30 seconds, so LightTable stopped waiting."),
            .init(status: 255, stderr: "gallery@gallery.example.com: Permission denied (publickey)."),
            .init(status: 127, stderr: "realpath: command not found"),
        ]
        for answer in answers {
            let fake = FakeServer()
            fake.apartAnswer = answer
            let message = try await refusal(dev: "dev/proofs", live: "public_html/proofs", fake)
            XCTAssertNotNil(message, "\(answer)")
        }
    }

    func testWithNoLiveFolderOnlyTheRootAndHomeAreRefused() async throws {
        let fake = FakeServer()
        let fine = try await refusal(dev: "dev/proofs", live: "", fake)
        XCTAssertNil(fine)
        XCTAssertEqual(fake.commands.first, "cd && pwd -P && realpath -m -- 'dev/proofs' 'dev/proofs/ONEX'")
        let home = try await refusal(dev: "~", live: "")
        XCTAssertNotNil(home)
    }

    func testTheStringChecksCatchTheRootTheHomeAndATildeAlone() {
        for (dev, live) in [("/", "public_html/proofs"), (".", "public_html/proofs"), ("~", "public_html/proofs"), ("~/", "x"),
                            ("public_html/proofs", "/"), ("dev", "."), ("dev", "~"), ("~gallery", "x"),
                            ("/srv/proofs/dev", "/srv/proofs"), ("~/a/b", "a")] {
            XCTAssertNotNil(ArtemisTools.devProblem(server(dev: dev, live: live)), "\(dev) | \(live)")
        }
        XCTAssertNil(ArtemisTools.devProblem(server(dev: "dev.example.com/proofs", live: "public_html/proofs")))
        XCTAssertEqual(WebServer.remoteKey("./public_html//proofs/"), "~/public_html/proofs")
        XCTAssertEqual(WebServer.remoteKey("~"), "~")
        XCTAssertEqual(WebServer.remoteKey("/"), "/")
        XCTAssertEqual(WebServer.remoteKey("~user/x/"), "~user/x")
        XCTAssertTrue(server(dev: "~", live: ".").devAndLiveAreOneFolder)
        XCTAssertFalse(server(dev: "/", live: ".").devAndLiveAreOneFolder, "the root is not the home folder")
    }
}

/// The apart check inside the publish itself, for the sheet's publish and Artemis's alike: refused means nothing is
/// asked of the engine and nothing is uploaded or deleted.
@MainActor
final class DevApartPublishTests: XCTestCase {
    private var root: URL!
    private var credentials: CredentialStore!

    override func setUpWithError() throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha19-\(UUID().uuidString)")
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func gallery() throws -> Gallery {
        let finals = root.appending(path: "Finals")
        try AlphaNineteenFixtures.jpeg(finals.appending(path: "A.jpg"))
        let g = Gallery(folder: finals)
        g.proofCode = "APARTX"
        g.slug = "apartx"
        g.master.pin = "111111"
        credentials.store(g)
        return g
    }

    private func publish(dev: String, live: String, _ fake: FakeServer) async throws -> PublishJob {
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = dev
        s.livePath = live
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = { fake.run($0, $1) }
        let job = PublishJob(environment: .dev)
        await job.run(gallery: try gallery(), target: t, staging: root.appending(path: "staging"), credentials: credentials,
                      hasher: { "hash-\($0.count)" })
        return job
    }

    func testARefusedPairStopsBeforeTheEngineAndUploadsNothing() async throws {
        for fake in [FakeServer(), { let f = FakeServer(); f.apartAnswer = .init(status: 255, stderr: "Permission denied"); return f }()] {
            let job = try await publish(dev: "/home/gallery/public_html/proofs", live: "public_html/proofs", fake)
            guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
            XCTAssertTrue(message.contains("Nothing was uploaded or deleted"), message)
            XCTAssertEqual(fake.calls.count, 1, "only the check: no engine, no config read, no rsync")
            XCTAssertEqual(fake.rsyncCalls, 0)
        }
    }

    func testAPairApartIsCheckedFirstThenPublished() async throws {
        let fake = FakeServer()
        let job = try await publish(dev: "dev.example.com/proofs", live: "public_html/proofs", fake)
        XCTAssertEqual(job.phase, .done(nil), "\(job.phase)")
        XCTAssertTrue(fake.commands.first?.hasPrefix("cd && pwd -P && realpath -m -- ") == true, "\(fake.commands)")
        XCTAssertTrue(fake.commands[1].contains("version.php"))
        XCTAssertEqual(fake.rsyncCalls, 4)
    }
}

// MARK: Stop, timeouts and one publish at a time

@MainActor
final class PublishStopTests: XCTestCase {
    private var root: URL!
    private var library: Library!
    private var navigator: Navigator!
    private var values: ArtemisSwitches.Values!
    private var gallery: Gallery!
    private var other: Gallery!
    private var credentials: CredentialStore!
    private var audit: MemoryAudit!
    private let opener = ArtemisSliceThreeTests.StubOpener()

    final class MemoryAudit: AuditLog, @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [AuditEntry] = []
        func record(_ entry: AuditEntry) { lock.withLock { lines.append(entry) } }
        var entries: [AuditEntry] { lock.withLock { lines } }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha19Stop-\(UUID().uuidString)")
        PhotoBomb.declinedAt = nil
        LoginLatch.sheetPublishFinished(.done(nil))
        for name in ["One/A.jpg", "One/B.jpg", "Two/C.jpg"] { try AlphaNineteenFixtures.jpeg(root.appending(path: name)) }
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let personas = PersonaRegistry(folder: data, keys: KeyStore.memory().store)
        var persona = personas.add(name: "Test Studio", id: "test")
        persona.server.devPath = root.appending(path: "dev-server").path
        persona.server.livePath = root.appending(path: "live-server").path
        personas.update(persona)
        library = Library(persist: false, showDemo: false, personas: personas)
        gallery = library.add(root.appending(path: "One"), persona: "test")
        other = library.add(root.appending(path: "Two"), persona: "test")
        for (g, code) in [(gallery!, "ONEX"), (other!, "TWOX")] {
            g.proofCode = code
            g.slug = code.lowercased()
            g.master.pin = "111111"
        }
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        navigator = Navigator(start: .personas)
        values = ArtemisSwitches.Values()
        audit = MemoryAudit()
    }

    override func tearDownWithError() throws {
        for job in PublishJob.publishing { job.stop() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func tools(target: PublishTarget? = nil, publisher: DevPublisher? = nil, wait: Duration = .milliseconds(200)) -> ArtemisTools {
        let staging = root.appending(path: "staging"), credentials = credentials!
        let tools = ArtemisTools(library: library, navigator: navigator, switches: ArtemisSwitches(values: values), photoBomb: opener,
                                 devTarget: { server in server.target(.dev).map { local in target ?? local } },
                                 publisher: publisher ?? { job, g, target, stop in
                                     await job.run(gallery: g, target: target, staging: staging.appending(path: g.proofCode),
                                                   credentials: credentials, hasher: { "hash-\($0.count)" }, stopReason: stop)
                                 },
                                 publishWait: wait)
        tools.audit = audit
        return tools
    }

    private func publishDev(_ tools: ArtemisTools, _ g: Gallery) async throws -> JSON {
        let registry = try tools.makeRegistry()
        guard case let .ok(reply) = try await registry.tools["publish_dev"]!.run(["gallery": .string(ArtemisTools.id(of: g))]) else {
            throw ToolError("needs confirmation")
        }
        return reply
    }

    private func refusal(_ tools: ArtemisTools, _ g: Gallery) async -> String? {
        do { _ = try await publishDev(tools, g); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Held at the engine step until cancelled, as a server that never answers would hold it.
    struct HangingTarget: PublishTarget {
        let environment = PublishEnvironment.dev
        let uploads: FakeServer
        func link(slug: String) -> URL? { nil }
        func engine() async throws -> EngineInfo {
            try await Task.sleep(for: .seconds(3600))
            return EngineInfo(contract: 1...1)
        }
        func liveConfig(code: String) async throws -> Data? { nil }
        func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws { _ = uploads.run("rsync", [code]) }
        func confirmApartFromLive(code: String) async throws {}
    }

    func testEveryPipelineSSHAndRsyncGivesUpOnASilentServer() {
        var s = WebServer(host: "gallery.example.com", user: "photos", port: 22)
        s.devPath = "dev/proofs"
        let t = try! XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        for option in ["ConnectTimeout=8", "ServerAliveInterval=15", "ServerAliveCountMax=4", "BatchMode=yes"] {
            XCTAssertTrue(t.sshOptions.contains(option), option)
            XCTAssertTrue(t.remoteShell.contains(option), "rsync's ssh too: \(option)")
        }
        for pass in t.passes(from: URL(fileURLWithPath: "/stage"), code: "X") { XCTAssertTrue(pass.arguments.contains("--timeout=60")) }
    }

    func testCancellingEndsTheChildAtOnce() async {
        let started = Date()
        let running = Task { await ConnectionTest.process("/bin/sleep", ["30"], timeout: 60) }
        try? await Task.sleep(for: .milliseconds(200))
        running.cancel()
        let output = await running.value
        XCTAssertNotEqual(output.status, 0)
        XCTAssertTrue(output.stderr.contains("Stopped"), output.stderr)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let never = Task { () -> ConnectionTest.Output in
            withUnsafeCurrentTask { $0?.cancel() }
            return await ConnectionTest.process("/bin/sleep", ["30"], timeout: 60)
        }
        let output2 = await never.value
        XCTAssertTrue(output2.stderr.contains("Stopped before it started"), output2.stderr)
    }

    func testStopBeforeTheUploadSendsNothingAndLeavesTheGalleryAsItWas() async throws {
        let server = FakeServer()
        let t = tools(target: HangingTarget(uploads: server))
        let reply = try await publishDev(t, gallery)
        XCTAssertEqual(reply["status"], "running")
        let job = try XCTUnwrap(gallery.artemisPublish)
        await waitUntil { job.phase == .engine }
        job.stop()
        guard case .stopped = job.phase else { return XCTFail("\(job.phase)") }
        try await Task.sleep(for: .milliseconds(200))
        guard case .stopped = job.phase else { return XCTFail("stays stopped: \(job.phase)") }
        XCTAssertEqual(server.calls.count, 0, "nothing uploaded")
        XCTAssertEqual(gallery.state, .draft)
        let status = try await tools().makeRegistry().tools["get_publish_status"]!.run(["gallery": .string(ArtemisTools.id(of: gallery))])
        guard case let .ok(content) = status else { return XCTFail() }
        XCTAssertEqual(content["artemis_publish"]?["status"], "stopped")
    }

    func testStopDuringTheUploadEndsTheRunningRsync() async throws {
        let server = FakeServer()
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        s.livePath = "public_html/proofs"
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        // rsync stands in as a real child that never finishes, as an upload to a server gone quiet would.
        t.runner = { executable, arguments in
            if executable.hasSuffix("rsync") {
                _ = server.run(executable, arguments)
                return await ConnectionTest.process("/bin/sleep", ["30"], timeout: 60)
            }
            return server.run(executable, arguments)
        }
        let job = PublishJob(environment: .dev)
        let started = Date()
        job.task = Task { await job.run(gallery: gallery, target: t, staging: root.appending(path: "staging"), credentials: credentials,
                                        hasher: { "hash-\($0.count)" }) }
        await waitUntil { server.rsyncCalls == 1 }
        XCTAssertEqual(server.rsyncCalls, 1)
        job.stop()
        await job.task?.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "the sleeping rsync was ended, not waited for")
        guard case .stopped = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertEqual(server.rsyncCalls, 1, "no pass after the stop")
        XCTAssertEqual(gallery.state, .draft, "not marked published")
        XCTAssertTrue(PublishJob.publishing.isEmpty)
    }

    func testAHungPublishStoppedFreesArtemisForTheNextOne() async throws {
        // A publisher that never returns and ignores cancellation: the worst a hang could be.
        let hung = tools(publisher: { _, _, _, _ in await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } })
        _ = try await publishDev(hung, gallery)
        let job = try XCTUnwrap(gallery.artemisPublish)
        let again = await refusal(hung, gallery)
        XCTAssertTrue(again?.contains("already publishing") == true, again ?? "")
        let another = await refusal(hung, other)
        XCTAssertTrue(another?.contains("one publish at a time") == true, another ?? "")
        job.stop()
        let reply = try await publishDev(tools(wait: .seconds(30)), gallery)
        XCTAssertEqual(reply["status"], "published", "\(reply)")
    }

    func testTheSheetsPublishCountsForOnePublishAtATime() async throws {
        let server = FakeServer()
        let sheetJob = PublishJob(environment: .dev)
        sheetJob.task = Task { await sheetJob.run(gallery: other, target: HangingTarget(uploads: server), staging: root.appending(path: "sheet"),
                                                  credentials: credentials, hasher: { "hash-\($0.count)" }) }
        await waitUntil { sheetJob.phase == .engine }
        let mine = await refusal(tools(), other)
        XCTAssertTrue(mine?.contains("already publishing") == true, mine ?? "")
        let any = await refusal(tools(), gallery)
        XCTAssertTrue(any?.contains("one publish at a time") == true, any ?? "")
        XCTAssertNil(gallery.artemisPublish)
        sheetJob.stop()
        await sheetJob.task?.value
        let reply = try await publishDev(tools(wait: .seconds(30)), gallery)
        XCTAssertEqual(reply["status"], "published")
    }

    // MARK: The Send to PhotoBomb question

    private func invoke(_ tools: ArtemisTools, _ name: String, _ arguments: [String: JSON]) async throws -> ToolResult {
        try await tools.makeRegistry().tools[name]!.run(arguments)
    }

    private func refused(_ tools: ArtemisTools, _ name: String, _ arguments: [String: JSON]) async -> String? {
        do { _ = try await invoke(tools, name, arguments); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private var galleryID: JSON { .string(ArtemisTools.id(of: gallery)) }

    func testAfterDontSendArtemisCannotAskAgainForAMinute() async throws {
        gallery.type = .portfolio
        navigator.choose(.persona("test"))
        navigator.go(.gallery(gallery.id, .photos))
        let t = tools()
        guard case .needsConfirmation = try await invoke(t, "send_to_photobomb", ["gallery": galleryID, "photos": ["A.jpg"]]) else { return XCTFail() }
        let asked = try XCTUnwrap(gallery.photoBombRequest)
        PhotoBombSender(opener: opener).dismiss(asked, in: gallery)
        let again = await refused(t, "send_to_photobomb", ["gallery": galleryID, "photos": ["A.jpg"]])
        XCTAssertTrue(again?.contains("Don't Send") == true, again ?? "")
        XCTAssertNil(gallery.photoBombRequest)
        PhotoBomb.declinedAt = Date().addingTimeInterval(-(PhotoBomb.askAgainAfter + 1))
        guard case .needsConfirmation = try await invoke(t, "send_to_photobomb", ["gallery": galleryID, "photos": ["A.jpg"]]) else { return XCTFail() }
        XCTAssertTrue(opener.opened.isEmpty)
    }

    func testControlFormatAndBidiCharactersNeverReachAName() async throws {
        let t = tools()
        await library.grantArtemisEdits(gallery)
        _ = try await invoke(t, "set_gallery_field", ["gallery": galleryID, "field": "name", "value": "Ann\u{202E}gpj.exe\u{2066}x\u{200B}\u{2069}\tY\u{0007}"])
        XCTAssertEqual(gallery.name, "Anngpj.exexY")
        for bad in ["\u{202E}\u{2069}", "\u{200B}", "One\nTwo", "One\u{2028}Two"] {
            let message = await refused(t, "set_gallery_field", ["gallery": galleryID, "field": "name", "value": .string(bad)])
            XCTAssertNotNil(message, bad.debugDescription)
        }
        XCTAssertEqual(gallery.name, "Anngpj.exexY")

        // A name typed in the window can still hold them; the question shows it plain, quoted and cut.
        gallery.name = "Evil\u{202E}fdp.jpg " + String(repeating: "x", count: 100)
        gallery.type = .portfolio
        navigator.choose(.persona("test"))
        navigator.go(.gallery(gallery.id, .photos))
        _ = try await invoke(t, "send_to_photobomb", ["gallery": galleryID, "photos": ["A.jpg"]])
        let summary = try XCTUnwrap(gallery.photoBombRequest?.summary)
        let lines = summary.split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines {
            XCTAssertFalse(line.unicodeScalars.contains { $0.properties.generalCategory == .format || $0.properties.generalCategory == .control }, String(line).debugDescription)
        }
        let galleryLine = try XCTUnwrap(lines.first { $0.hasPrefix("Gallery: ") }, summary)
        XCTAssertTrue(galleryLine.hasPrefix("Gallery: Evilfdp.jpg xxx"), String(galleryLine))
        XCTAssertTrue(galleryLine.hasSuffix("…"), String(galleryLine))
        XCTAssertEqual(PhotoBomb.shownName(String(repeating: "y", count: 200)).count, PhotoBomb.shownNameLength + 2)
        XCTAssertEqual(PhotoBomb.shownName("Short"), "“Short”")
    }

    func testAHardLinkedPhotoIsAStrayFile() throws {
        let photo = gallery.folder.appending(path: "A.jpg")
        XCTAssertTrue(PhotoBomb.strayFiles([photo], in: gallery.folder).isEmpty)
        try FileManager.default.linkItem(at: photo, to: root.appending(path: "elsewhere.jpg"))
        XCTAssertEqual(PhotoBomb.strayFiles([photo], in: gallery.folder), [photo], "another name for it may be outside the folder")
    }

    // MARK: Audit and scrubbing

    func testAFinishedPublishWritesOneAuditLineWithNoPathOrMessage() async throws {
        let reply = try await publishDev(tools(wait: .seconds(30)), gallery)
        XCTAssertEqual(reply["status"], "published")
        _ = try await publishDev(tools(target: HangingTarget(uploads: FakeServer())), other)
        try XCTUnwrap(other.artemisPublish).stop()
        let finished = audit.entries
        XCTAssertEqual(finished.map(\.resultCode), ["published", "stopped"])
        XCTAssertEqual(finished.map(\.tool), ["publish_dev", "publish_dev"])
        XCTAssertEqual(finished.first?.arguments, ["gallery": galleryID, "event": "finished"])
        let text = String(decoding: try JSONEncoder().encode(finished), as: UTF8.self)
        XCTAssertFalse(text.contains(root.path))
        XCTAssertFalse(text.contains("Stopped in"), "no message, only the outcome")
        XCTAssertEqual(ArtemisTools.outcome(.failed("x")), "failed")
    }

    func testTheScrubberTakesOutSSHLoginsAndTheFolderAfterThem() {
        for message in ["Uploading images failed: gallery@gallery.example.com:public_html/proofs/X/ refused",
                        "gallery@gallery.example.com: Permission denied (publickey).",
                        "rsync to gallery@10.0.0.2:dev/x failed"] {
            let scrubbed = ArtemisTools.scrubbed(message)
            for secret in ["gallery", "public_html", "gallery.example.com", "10.0.0.2", "dev/x"] {
                XCTAssertFalse(scrubbed.contains(secret), "\(secret) in \(scrubbed)")
            }
            XCTAssertTrue(scrubbed.contains("[login]"), scrubbed)
        }
        XCTAssertEqual(ArtemisTools.scrubbed("Set the DEV folder in Settings › Web Server first."), "Set the DEV folder in Settings › Web Server first.")
    }
}

enum AlphaNineteenFixtures {
    static func jpeg(_ url: URL, shade: CGFloat = 0.4) throws {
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
}
