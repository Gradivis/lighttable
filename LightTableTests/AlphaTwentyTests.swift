//
//  AlphaTwentyTests.swift
//  LightTableTests
//
//  Alpha 20, from the review of alpha 19: the gallery's own `<DEV>/<CODE>` resolved on the server too, the failed-login
//  latch on publish_dev, no publish_dev with a server and no LIVE folder or into a mounted DEV folder, a stopped
//  publish held until its run returns, and one Don't Send cooldown for every gallery. Stand-ins only (FakeServer): no
//  login anywhere, no network.
//

import XCTest

final class GalleryFolderApartTests: XCTestCase {
    private func target(_ fake: FakeServer, live: String = "public_html/proofs") throws -> RsyncTarget {
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        s.livePath = live
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = { fake.run($0, $1) }
        return t
    }

    private func refusal(_ fake: FakeServer, live: String = "public_html/proofs") async throws -> String? {
        let t = try target(fake, live: live)
        defer { XCTAssertEqual(fake.calls.count, 1, "one ssh call, never retried") }
        do { try await t.confirmApartFromLive(code: "ONEX"); return nil } catch { return error.localizedDescription }
    }

    func testTheFourLineAnswerWithTheGalleryFolderInPlaceIsAllowed() async throws {
        let fake = FakeServer()
        let fine = try await refusal(fake)
        XCTAssertNil(fine)
        XCTAssertEqual(fake.commands.first,
                       "cd && pwd -P && realpath -m -- 'dev.example.com/proofs' 'public_html/proofs' 'dev.example.com/proofs/ONEX'")
        let noLive = FakeServer()
        let alsoFine = try await refusal(noLive, live: "")
        XCTAssertNil(alsoFine, "three lines with no LIVE folder")
    }

    func testAGalleryFolderThatIsALinkIsRefused() async throws {
        for target in ["/home/gallery/public_html/proofs/ONEX", "/home/gallery/elsewhere/ONEX", "/home/gallery/dev.example.com/proofs/OTHER"] {
            let fake = FakeServer()
            fake.links = ["/home/gallery/dev.example.com/proofs/ONEX": target]
            let message = try await refusal(fake)
            XCTAssertTrue(message?.contains("leads somewhere else") == true, "\(target): \(message ?? "allowed")")
            XCTAssertTrue(message?.contains("Nothing was uploaded or deleted") == true)
        }
    }

    func testAWrongLineCountOrAGarbledGalleryLineIsRefused() async throws {
        let answers = [
            "/home/gallery\n/home/gallery/dev.example.com/proofs\n/home/gallery/public_html/proofs\n",
            "/home/gallery\n/home/gallery/dev.example.com/proofs\n/home/gallery/public_html/proofs\n/home/gallery/dev.example.com/proofs/ONEX\n/x\n",
            "/home/gallery\n/home/gallery/dev.example.com/proofs\n/home/gallery/public_html/proofs\n/home/gallery/dev.example.com/proofs/ONEX/.\n",
            "/home/gallery\n/home/gallery/dev.example.com/proofs\n/home/gallery/public_html/proofs\ndev.example.com/proofs/ONEX\n",
            "/home/gallery\n/home/gallery/dev.example.com/proofs\n/home/gallery/public_html/proofs\n/home/gallery/dev.example.com/proofs/onex\n",
            "garbage\n\n\n\n",
        ]
        for answer in answers {
            let fake = FakeServer()
            fake.apartAnswer = .init(status: 0, stdout: answer)
            let message = try await refusal(fake)
            XCTAssertNotNil(message, answer)
        }
    }

    func testATildeUserNameMayNotStartWithADash() {
        XCTAssertNil(RsyncTarget.remoteWord("~-x/proofs"))
        XCTAssertNil(RsyncTarget.remoteWord("~-"))
        XCTAssertEqual(RsyncTarget.remoteWord("~a-b/proofs"), "~a-b/'proofs'")
        XCTAssertEqual(RsyncTarget.remoteWord("~"), "~")
    }

    func testAMountedLocalDevFolderIsRefusedForTheSheetAndArtemisAlike() {
        let duck = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Mountain Duck/Volumes.noindex/Test.localized/proofs")
        for path in ["/Volumes/Server/proofs", "/volumes/x", duck] {
            var s = WebServer()
            s.devPath = path
            guard case let .failure(problem) = s.target(.dev) else { return XCTFail(path) }
            XCTAssertTrue(problem.message.contains("mounted"), problem.message)
        }
        let local = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha20-local").path
        XCTAssertNotNil(WebServer.mountedFolderProblem(local, volumeIsLocal: { _ in false }), "a network volume")
        XCTAssertNil(WebServer.mountedFolderProblem(local, volumeIsLocal: { _ in true }))
        var s = WebServer()
        s.devPath = local
        XCTAssertNotNil(try? s.target(.dev).get(), "the temporary folder is on this Mac")
    }

    // Alpha 21, from the review of alpha 20.

    func testAFolderWhoseVolumeCannotBeReadIsRefused() {
        let local = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha21-local").path
        let problem = WebServer.mountedFolderProblem(local, volumeIsLocal: { _ in nil })
        XCTAssertTrue(problem?.contains("mounted") == true, problem ?? "allowed")
    }

    func testATildeMustBeFollowedByAUserNameNotADot() {
        for bad in ["~..", "~../x", "~./proofs", "~.hidden/proofs"] { XCTAssertNil(RsyncTarget.remoteWord(bad), bad) }
        XCTAssertEqual(RsyncTarget.remoteWord("~"), "~")
        XCTAssertEqual(RsyncTarget.remoteWord("~gallery"), "~gallery")
        XCTAssertEqual(RsyncTarget.remoteWord("~_svc.a-b/proofs"), "~_svc.a-b/'proofs'")
    }
}

@MainActor
final class AlphaTwentyPublishTests: XCTestCase {
    private var root: URL!
    private var library: Library!
    private var navigator: Navigator!
    private var values: ArtemisSwitches.Values!
    private var gallery: Gallery!
    private var other: Gallery!
    private var credentials: CredentialStore!
    private let opener = ArtemisSliceThreeTests.StubOpener()

    override func setUpWithError() throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        LoginLatch.sheetPublishFinished(.done(nil))
        PhotoBomb.declinedAt = nil
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha20-\(UUID().uuidString)")
        for name in ["One/A.jpg", "Two/C.jpg"] { try AlphaNineteenFixtures.jpeg(root.appending(path: name)) }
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
    }

    override func tearDown() async throws {
        for job in PublishJob.publishing { job.stop() }
        for _ in 0..<500 where !PublishJob.publishing.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        LoginLatch.sheetPublishFinished(.done(nil))
        PhotoBomb.declinedAt = nil
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func rsync(_ fake: FakeServer) throws -> RsyncTarget {
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        s.livePath = "public_html/proofs"
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = { fake.run($0, $1) }
        return t
    }

    private func tools(target: PublishTarget? = nil, wait: Duration = .seconds(30)) -> ArtemisTools {
        let staging = root.appending(path: "staging"), credentials = credentials!
        return ArtemisTools(library: library, navigator: navigator, switches: ArtemisSwitches(values: values), photoBomb: opener,
                            devTarget: { server in server.target(.dev).map { local in target ?? local } },
                            publisher: { job, g, target, stop in
                                await job.run(gallery: g, target: target, staging: staging.appending(path: g.proofCode),
                                              credentials: credentials, hasher: { "hash-\($0.count)" }, stopReason: stop)
                            },
                            publishWait: wait)
    }

    private func publishDev(_ tools: ArtemisTools, _ g: Gallery) async throws -> JSON {
        guard case let .ok(reply) = try await tools.makeRegistry().tools["publish_dev"]!.run(["gallery": .string(ArtemisTools.id(of: g))]) else {
            throw ToolError("needs confirmation")
        }
        return reply
    }

    private func refusal(_ tools: ArtemisTools, _ g: Gallery) async -> String? {
        do { _ = try await publishDev(tools, g); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    func testAGalleryFolderLinkedIntoLiveStopsThePublishWithNothingUploaded() async throws {
        let fake = FakeServer()
        fake.links = ["/home/gallery/dev.example.com/proofs/ONEX": "/home/gallery/public_html/proofs/ONEX"]
        let job = PublishJob(environment: .dev)
        await job.run(gallery: gallery, target: try rsync(fake), staging: root.appending(path: "linked"), credentials: credentials,
                      hasher: { "hash-\($0.count)" })
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("Nothing was uploaded or deleted"), message)
        XCTAssertEqual(fake.calls.count, 1, "only the check: no engine, no config read, no rsync")
        XCTAssertEqual(fake.rsyncCalls, 0)
        XCTAssertFalse(LoginLatch.tripped, "a refusal is not a failed login")
    }

    // MARK: The failed-login latch

    func testARefusedLoginLatchesPublishDevUntilASuccessfulSheetPublish() async throws {
        let refused = FakeServer()
        refused.apartAnswer = .init(status: 255, stderr: "gallery@gallery.example.com: Permission denied (publickey).")
        let first = try await publishDev(tools(target: try rsync(refused)), gallery)
        XCTAssertEqual(first["status"], "failed", "\(first)")
        XCTAssertTrue(LoginLatch.tripped)

        let fine = FakeServer()
        let second = await refusal(tools(target: try rsync(fine)), other)
        XCTAssertTrue(second?.contains("Do not retry") == true, second ?? "allowed")
        XCTAssertEqual(fine.calls.count, 0, "no second login was tried")
        XCTAssertEqual(refused.calls.count, 1)

        LoginLatch.sheetPublishFinished(.failed("x"))
        LoginLatch.sheetPublishFinished(.stopped("x"))
        XCTAssertTrue(LoginLatch.tripped, "only a successful sheet publish clears it")
        LoginLatch.sheetPublishFinished(.done(nil))
        let third = try await publishDev(tools(target: try rsync(fine)), other)
        XCTAssertEqual(third["status"], "published", "\(third)")
    }

    func testWhatCountsAsAFailedLogin() {
        XCTAssertTrue(LoginLatch.isLoginFailure(.init(status: 255)))
        XCTAssertTrue(LoginLatch.isLoginFailure(.init(status: 12, stderr: "rsync: connection unexpectedly closed (0 bytes received so far)")))
        XCTAssertTrue(LoginLatch.isLoginFailure(.init(status: 1, stderr: "Control socket connect(/tmp/lighttable-ssh-x): Connection refused")))
        XCTAssertFalse(LoginLatch.isLoginFailure(.init(status: 0)))
        XCTAssertFalse(LoginLatch.isLoginFailure(.init(status: 23, stderr: "rsync: some files could not be transferred")))
        XCTAssertFalse(LoginLatch.isLoginFailure(.init(status: -1, stderr: "\nStopped.")), "Stop is not a failed login")
    }

    func testTheSheetsOwnPublishIsNotBlockedByTheLatch() async throws {
        LoginLatch.trip()
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.run(gallery: gallery, target: try rsync(fake), staging: root.appending(path: "sheet"), credentials: credentials,
                      hasher: { "hash-\($0.count)" })
        XCTAssertEqual(job.phase, .done(nil), "\(job.phase)")
        LoginLatch.sheetPublishFinished(job.phase)
        XCTAssertFalse(LoginLatch.tripped)
    }

    // MARK: Low items

    func testAServerWithNoLiveFolderIsRefusedForPublishDev() {
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        let message = ArtemisTools.devProblem(s)
        XCTAssertTrue(message?.contains("no LIVE folder") == true, message ?? "allowed")
        s.host = ""
        s.devPath = "/tmp/dev-proofs"
        XCTAssertNil(ArtemisTools.devProblem(s), "a folder on this Mac has no LIVE beside it")
    }

    func testAStoppedPublishStaysPublishingUntilItsRunReturns() async throws {
        let target = SlowToStopTarget()
        let job = PublishJob(environment: .dev)
        job.task = Task { await job.run(gallery: gallery, target: target, staging: root.appending(path: "slow"), credentials: credentials,
                                        hasher: { "hash-\($0.count)" }) }
        for _ in 0..<500 where job.phase != .engine { try? await Task.sleep(for: .milliseconds(10)) }
        job.stop()
        guard case .stopped = job.phase else { return XCTFail("shown as stopped at once: \(job.phase)") }
        XCTAssertTrue(job.stopping)
        XCTAssertTrue(PublishJob.publishing.contains { $0 === job }, "still winding down")

        let refused = await refusal(tools(), gallery)
        XCTAssertTrue(refused?.contains("still stopping") == true, refused ?? "allowed")
        let sheet = PublishJob(environment: .dev)
        await sheet.run(gallery: gallery, target: target, staging: root.appending(path: "slow"), credentials: credentials,
                        hasher: { "hash-\($0.count)" })
        XCTAssertEqual(sheet.phase, .failed(PublishJob.stillStopping))

        target.release()
        await job.task?.value
        XCTAssertFalse(PublishJob.publishing.contains { $0 === job })
        let reply = try await publishDev(tools(), gallery)
        XCTAssertEqual(reply["status"], "published", "\(reply)")
    }

    /// Alpha 21: a run that never returns after Stop is let go of after the deadline, saying so.
    func testAStopThatNeverWindsDownIsGivenUpOnAfterTheDeadline() async throws {
        let saved = PublishJob.stopDeadline
        PublishJob.stopDeadline = .milliseconds(200)
        defer { PublishJob.stopDeadline = saved }
        let target = SlowToStopTarget()
        let job = PublishJob(environment: .dev)
        job.task = Task { await job.run(gallery: gallery, target: target, staging: root.appending(path: "never"), credentials: credentials,
                                        hasher: { "hash-\($0.count)" }) }
        for _ in 0..<500 where job.phase != .engine { try? await Task.sleep(for: .milliseconds(10)) }
        job.stop()
        XCTAssertTrue(job.stopping)
        for _ in 0..<300 where job.stopping { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(job.stopping, "given up on after the deadline")
        XCTAssertEqual(job.phase, .stopped(PublishJob.gaveUpWaiting))
        XCTAssertFalse(PublishJob.publishing.contains { $0 === job })
        let reply = try await publishDev(tools(), gallery)
        XCTAssertEqual(reply["status"], "published", "neither still stopping nor one at a time: \(reply)")

        target.release()
        await job.task?.value
    }

    /// Held at the engine step, ignoring cancellation, until released: a child process slow to end.
    final class SlowToStopTarget: PublishTarget, @unchecked Sendable {
        let environment = PublishEnvironment.dev
        private let lock = NSLock()
        private var released = false
        func release() { lock.withLock { released = true } }
        func link(slug: String) -> URL? { nil }
        func engine() async throws -> EngineInfo {
            // Thread.sleep, not Task.sleep: a cancelled Task.sleep returns at once and this would spin.
            while !lock.withLock({ released }) { Thread.sleep(forTimeInterval: 0.01); await Task.yield() }
            return EngineInfo(contract: 1...1)
        }
        func liveConfig(code: String) async throws -> Data? { nil }
        func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws {}
        func confirmApartFromLive(code: String) async throws {}
    }

    func testDontSendHoldsArtemisBackInEveryGallery() async throws {
        gallery.type = .portfolio
        other.type = .portfolio
        navigator.choose(.persona("test"))
        navigator.go(.gallery(gallery.id, .photos))
        let t = tools()
        let registry = try t.makeRegistry()
        guard case .needsConfirmation = try await registry.tools["send_to_photobomb"]!.run(["gallery": .string(ArtemisTools.id(of: gallery)), "photos": ["A.jpg"]]) else { return XCTFail() }
        PhotoBombSender(opener: opener).dismiss(try XCTUnwrap(gallery.photoBombRequest), in: gallery)
        navigator.go(.gallery(other.id, .photos))
        do {
            _ = try await registry.tools["send_to_photobomb"]!.run(["gallery": .string(ArtemisTools.id(of: other)), "photos": ["C.jpg"]])
            XCTFail("asked about another gallery straight after Don't Send")
        } catch let error as ToolError {
            XCTAssertTrue(error.message.contains("Don't Send"), error.message)
        }
        XCTAssertNil(other.photoBombRequest)
        PhotoBomb.declinedAt = Date().addingTimeInterval(-(PhotoBomb.askAgainAfter + 1))
        guard case .needsConfirmation = try await registry.tools["send_to_photobomb"]!.run(["gallery": .string(ArtemisTools.id(of: other)), "photos": ["C.jpg"]]) else { return XCTFail() }
        XCTAssertTrue(opener.opened.isEmpty)
    }
}
