//
//  AlphaTwentyNineTests.swift
//  LightTableTests
//
//  Alpha 29, from the review of alpha 28, over throwaway client folders and galleries in the temporary folder, a
//  Keychain in memory and a stand-in for ssh and rsync (never a server, the network or the user's data): a failed
//  login stops a publish before any further ssh or rsync, a title made from a file name never goes up, every item id
//  fits the engine's pattern, and a client page code is refused when too long or another client's too.
//

import XCTest

@MainActor
final class AlphaTwentyNineTests: XCTestCase {
    private var root: URL!
    private var credentials: CredentialStore!
    private let today = Gallery.day.date(from: "2026-11-13")!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha29-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        LoginLatch.sheetPublishFinished(.done(nil))
    }

    override func tearDown() async throws {
        for job in PublishJob.publishing { job.stop() }
        LoginLatch.sheetPublishFinished(.done(nil))
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func client(_ folderName: String = "anna-ferreira", name: String = "Anna Ferreira") throws -> Client {
        var c = Client(id: Gallery.slugify(folderName), name: name, email: "", notes: "")
        let folder = root.appending(path: "Clients/\(folderName)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        c.folder = folder
        try ClientStore.write(c)
        return c
    }

    private func devTarget(_ runner: @escaping ConnectionTest.Runner) throws -> RsyncTarget {
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        s.livePath = "public_html/proofs"
        s.devAddress = "dev.example.com"
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = runner
        return t
    }

    /// The fake server, except that call number `failing` (from 0) is a refused login.
    private func refusing(at failing: Int, _ fake: FakeServer) -> ConnectionTest.Runner {
        { executable, arguments in
            let index = fake.calls.count
            let output = fake.run(executable, arguments)
            return index == failing ? .init(status: 255, stderr: "gallery@gallery.example.com: Permission denied (publickey).") : output
        }
    }

    // MARK: 1. A failed login stops the publish

    func testAClientPageStopsAtTheFirstRefusedLoginWithNoFurtherSSHOrRsync() async throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        // The ssh steps in order: the apart check, version.php, install.php; then the one rsync.
        for step in 0..<3 {
            LoginLatch.sheetPublishFinished(.done(nil))
            let fake = FakeServer()
            let target = LoginLatch.watching(try devTarget(refusing(at: step, fake)))
            let job = PublishJob(environment: .dev)
            await job.runClientPage(client: c, code: "ANNA-FERREIRA", galleries: [], documents: [], needs: [], allGalleryCodes: [],
                                    otherClients: [], path: "/proofs/", target: target, staging: root.appending(path: "staging"),
                                    credentials: credentials, hasher: { _ in "$2y$10$standin" })
            guard case .failed = job.phase else { return XCTFail("step \(step): \(job.phase)") }
            XCTAssertEqual(fake.calls.count, step + 1, "step \(step): nothing after the refused login")
            XCTAssertEqual(fake.rsyncCalls, 0, "step \(step): no rsync")
            XCTAssertTrue(LoginLatch.tripped, "step \(step)")
        }
    }

    func testAnInstallPHPLoginFailureIsNotTakenForNoPathEvenUnwatched() async throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.runClientPage(client: c, code: "ANNA-FERREIRA", galleries: [], documents: [], needs: [], allGalleryCodes: [],
                                otherClients: [], path: "/proofs/", target: try devTarget(refusing(at: 2, fake)),
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "h" })
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("install.php"), message)
        XCTAssertEqual(fake.rsyncCalls, 0)
    }

    func testAClientPageIsRefusedWithNoSSHWhileTheLatchIsTripped() async throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        LoginLatch.trip()
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.runClientPage(client: c, code: "ANNA-FERREIRA", galleries: [], documents: [], needs: [], allGalleryCodes: [],
                                otherClients: [], path: "/proofs/", target: try devTarget { fake.run($0, $1) },
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "h" })
        XCTAssertEqual(job.phase, .failed(PublishJob.loginFailed))
        XCTAssertEqual(fake.calls.count, 0)
    }

    private func gallery() throws -> Gallery {
        let finals = root.appending(path: "Finals")
        try AlphaNineteenFixtures.jpeg(finals.appending(path: "A.jpg"))
        let g = Gallery(folder: finals)
        g.proofCode = "ANNAWED"
        g.slug = "anna-wed"
        g.master.pin = "111111"
        credentials.store(g)
        return g
    }

    func testAGalleryPublishStopsAtARefusedInstallPHPLoginWithNoRsync() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery()
        // The sheet's target is not watched: the login failure itself must stop it.
        for watched in [false, true] {
            LoginLatch.sheetPublishFinished(.done(nil))
            let fake = FakeServer()
            let plain = try devTarget(refusing(at: 3, fake))  // apart check, version.php, config.json, then install.php
            let job = PublishJob(environment: .dev)
            await job.run(gallery: g, target: watched ? LoginLatch.watching(plain) : plain, staging: root.appending(path: "staging"),
                          credentials: credentials, hasher: { "h\($0.count)" })
            guard case .failed = job.phase else { return XCTFail("watched \(watched): \(job.phase)") }
            XCTAssertTrue(fake.commands[3].contains("install.php"), fake.commands[3])
            XCTAssertEqual(fake.calls.count, 4, "watched \(watched): nothing after the refused login")
            XCTAssertEqual(fake.rsyncCalls, 0)
        }
    }

    func testTheSheetsGalleryPublishIsNotBlockedByALatchAnEarlierPublishTripped() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery()
        LoginLatch.trip()
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.run(gallery: g, target: try devTarget { fake.run($0, $1) }, staging: root.appending(path: "staging"),
                      credentials: credentials, hasher: { "h\($0.count)" })
        XCTAssertEqual(job.phase, .done(URL(string: "https://dev.example.com/proofs/anna-wed/")), "\(job.phase)")
        XCTAssertGreaterThan(fake.rsyncCalls, 0)
    }

    // MARK: 2. A title from a file name never goes up

    func testATitleMadeFromAFileNameIsFlaggedAndSentAsTheTypesLabel() throws {
        let c = try client()
        let source = root.appending(path: "in/Anna  Ferreira release.pdf")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: source)
        let library = Library(persist: false, showDemo: false)
        try library.addDocuments(from: [source, source], for: c)
        let added = library.documents(for: c)
        XCTAssertEqual(added.map(\.file), ["Anna  Ferreira release.pdf", "Anna  Ferreira release-2.pdf"])
        XCTAssertEqual(added.map(\.titleFromFile), [true, true])
        XCTAssertEqual(added.map { ServerDocuments.title($0) }, ["Photo release", "Photo release"])
        let saved = try XCTUnwrap(JSONFile.read(DocumentStore.registryURL(c.folder!))?["documents"] as? [[String: Any]])
        XCTAssertEqual(saved.map { $0["title_from_file"] as? Bool }, [true, true])
        let json = String(decoding: try ServerDocuments.data(ServerDocuments.clientFile(
            name: c.name, code: "ANNA-FERREIRA", pinHash: "h", credentialRev: 1, galleries: [], documents: added, needs: [])), as: UTF8.self)
        XCTAssertFalse(json.contains("Ferreira release"), json)
    }

    func testEditingTheTitleMakesItTheUsersAndLeavingItKeepsTheFlag() {
        let original = ClientDocument(type: .release, title: "Anna Ferreira release", file: "Anna Ferreira release.pdf", titleFromFile: true)
        var edited = original
        edited.status = .sent
        XCTAssertTrue(DocumentStore.saved(edited, from: original).titleFromFile, "only the status changed")
        edited.title = "Wedding day release"
        let mine = DocumentStore.saved(edited, from: original)
        XCTAssertFalse(mine.titleFromFile)
        XCTAssertEqual(ServerDocuments.title(mine), "Wedding day release")
    }

    func testDocumentsFromBeforeTheFlagAreMigratedFromTheirFileNames() throws {
        let c = try client()
        let entries: [[String: Any]] = [
            ["id": "doc-00000001", "type": "contract", "title": "Anna Ferreira contract", "file": "Anna Ferreira contract-2.pdf"],
            ["id": "doc-00000002", "type": "contract", "title": "Anna  ferreira   CONTRACT", "file": "Anna Ferreira contract.pdf"],
            ["id": "doc-00000003", "type": "release", "file": "Anna Ferreira.pdf"],
            ["id": "doc-00000004", "type": "contract", "title": "Wedding contract", "file": "scan.pdf"],
            ["id": "doc-00000005", "type": "contract", "title": "Anna Ferreira", "file": "Anna Ferreira.pdf", "title_from_file": false],
        ]
        try JSONFile.write(DocumentStore.registryURL(c.folder!), version: DocumentStore.version) { _ in ["version": 1, "documents": entries] }
        let read = DocumentStore.read(c.folder!)
        XCTAssertEqual(read.map(\.titleFromFile), [true, true, true, false, false])
        XCTAssertEqual(read.map { ServerDocuments.title($0) }, ["Contract", "Contract", "Photo release", "Wedding contract", "Contract"],
                       "a title that still reads as its file's name is never sent, flag or not")
    }

    // MARK: 3. Item ids fit the engine's pattern

    func testEveryItemIdFitsTheEnginesPatternAndNoneIsDropped() throws {
        let long = "Signed venue permit from the parish council for the ceremony"
        let alike = "Signed venue permit from the parish council for the reception"
        let checklist = Requirements.checklist(requires: [long, alike, "release"], documents: [], galleryCode: "ANNAWED", today: today)
        let items = ServerDocuments.hubItems(documents: [], galleries: ["ANNAWED"], needs: [.init(code: "ANNAWED", checklist: checklist)], today: today)
        let ids = items.compactMap { $0["id"] as? String }
        XCTAssertEqual(ids.count, 3)
        for id in ids { XCTAssertNotNil(id.range(of: ServerDocuments.idPattern, options: .regularExpression), id) }
        XCTAssertEqual(Set(ids).count, 3, "two long requirements that start alike still differ: \(ids)")
        XCTAssertEqual(ids[2], "need-annawed-release")
        XCTAssertTrue(ids[0].hasPrefix("need-annawed-signed-venue"), ids[0])

        // A hand-edited documents.json: an id the engine would drop goes as a stable hashed one instead.
        let odd = ClientDocument(id: "doc with spaces/../and far too long to be any id the engine takes", type: .other, title: "Odd")
        let sent = ServerDocuments.clientFile(name: "A", code: "A", pinHash: "h", credentialRev: 1, galleries: [], documents: [odd], needs: [])
        let id = try XCTUnwrap((sent["documents"] as? [[String: Any]])?.first?["id"] as? String)
        XCTAssertNotNil(id.range(of: ServerDocuments.idPattern, options: .regularExpression), id)
        XCTAssertEqual(id, ServerDocuments.serverID(odd.id), "stable")
        XCTAssertEqual(ServerDocuments.serverID("doc-1a2b3c4d"), "doc-1a2b3c4d", "a good id is sent as it is")
    }

    // MARK: 4 and 5. Client codes

    func testAClientCodeOverSixtyCharactersIsRefused() {
        let sixty = String(repeating: "A", count: 60)
        XCTAssertNil(ClientHub.codeProblem(sixty, galleryCodes: [], otherClients: []))
        let problem = ClientHub.codeProblem(sixty + "B", galleryCodes: [], otherClients: [])
        XCTAssertTrue(problem?.contains("Rename the client's folder") ?? false, problem ?? "nil")
    }

    func testTwoClientFoldersWithOneCodeAreRefusedAcrossPersonas() async throws {
        let library = Library(persist: false, showDemo: false)
        var studio = library.personas.add(name: "Studio")
        var portfolio = library.personas.add(name: "Portfolio")
        studio.clientsFolder = FolderRef(root.appending(path: "Studio"))
        portfolio.clientsFolder = FolderRef(root.appending(path: "Portfolio"))
        library.personas.update(studio)
        library.personas.update(portfolio)
        func make(_ folder: URL, _ name: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var c = Client(id: Gallery.slugify(folder.lastPathComponent), name: name, email: "", notes: "")
            c.folder = folder
            try ClientStore.write(c)
        }
        try make(root.appending(path: "Studio/Anna Ferreira"), "Anna Ferreira")
        try make(root.appending(path: "Portfolio/anna_ferreira"), "Anna F")
        try make(root.appending(path: "Portfolio/ben"), "Ben")
        library.reloadClients()
        let anna = try XCTUnwrap(library.records.first { $0.folder?.lastPathComponent == "Anna Ferreira" })
        let others = library.otherClientCodes(than: anna)
        XCTAssertEqual(Set(others.map(\.code)), ["ANNA-FERREIRA", "BEN"], "every other folder, not this one")
        let problem = try XCTUnwrap(ClientHub.codeProblem("ANNA-FERREIRA", galleryCodes: [], otherClients: others))
        XCTAssertTrue(problem.contains("\"anna_ferreira\" (Portfolio)"), problem)

        try ClientPIN.set("123456", for: anna, store: credentials)
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.runClientPage(client: anna, code: ClientHub.code(for: anna), galleries: [], documents: [], needs: [], allGalleryCodes: [],
                                otherClients: others, path: "/proofs/", target: try devTarget { fake.run($0, $1) },
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "h" })
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("anna_ferreira"), message)
        XCTAssertEqual(fake.calls.count, 0, "refused before any ssh")
    }

    // MARK: Documents only on the client page

    func testAGalleryPublishCarriesNoDocumentsDataAndDeletesNothingOnTheServer() async throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        let g = try gallery()
        g.releaseRequired = true
        g.requires = ["release", "contract", "Venue permit"]
        let server = root.appending(path: "server"), staging = root.appending(path: "staging")
        // What alpha 28 left behind: one staged for the next upload, and one already on the server.
        try FileManager.default.createDirectory(at: staging.appending(path: "upload"), withIntermediateDirectories: true)
        try Data(#"{"version":1,"items":[]}"#.utf8).write(to: staging.appending(path: "upload/documents.json"))
        try FileManager.default.createDirectory(at: server.appending(path: "ANNAWED"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: server.appending(path: "ANNAWED/documents.json"))
        let form = root.appending(path: "Blank release.pdf")
        try Data("%PDF-1.4 blank".utf8).write(to: form)
        let library = Library(persist: false, showDemo: false)
        let job = library.publishJob(.dev, for: g)
        job.releaseForm = form
        await job.run(gallery: g, target: LocalFolderTarget(root: server), staging: staging, credentials: credentials, hasher: { "h\($0.count)" })
        XCTAssertEqual(job.phase, .done(nil), "\(job.phase)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.appending(path: "upload/documents.json").path), "nothing stale staged")
        XCTAssertEqual(try String(contentsOf: server.appending(path: "ANNAWED/documents.json"), encoding: .utf8), "old",
                       "the old copy on the server is neither replaced nor deleted")
        let staged = try FileManager.default.contentsOfDirectory(atPath: staging.appending(path: "upload").path).sorted()
        XCTAssertEqual(staged, ["config.json", "full", "img", "manifest.json", ReleaseForm.fileName],
                       "the same run that clears documents.json keeps the required release form")
        XCTAssertEqual(try Data(contentsOf: server.appending(path: "ANNAWED/\(ReleaseForm.fileName)")), try Data(contentsOf: form))
        for name in ["config.json", "manifest.json"] {
            let text = try String(contentsOf: staging.appending(path: "upload/\(name)"), encoding: .utf8)
            for word in ["Venue permit", "documents", "need-"] { XCTAssertFalse(text.contains(word), "\(word) in \(name)") }
        }
    }

    func testTheClientPageCarriesEveryGallerysNeedsTaggedWithItsGallery() {
        let release = ClientDocument(id: "doc-00000001", type: .release, title: "Photo release", status: .signed, gallery: "ANNAWED")
        let contract = ClientDocument(id: "doc-00000002", type: .contract, title: "Wedding contract", status: .sent)
        let wedding = Requirements.checklist(requires: ["release", "contract", "consent"], documents: [release, contract], galleryCode: "ANNAWED", today: today)
        let portrait = Requirements.checklist(requires: ["release"], documents: [release, contract], galleryCode: "ANNAPORT", today: today)
        let items = ServerDocuments.hubItems(documents: [release, contract], galleries: ["ANNAWED", "ANNAPORT"],
                                             needs: [.init(code: "ANNAWED", checklist: wedding), .init(code: "ANNAPORT", checklist: portrait)], today: today)
        XCTAssertEqual(items.map { $0["id"] as? String }, ["doc-00000001", "doc-00000002", "need-annawed-consent", "need-annaport-release"])
        XCTAssertEqual(items.map { $0["gallery"] as? String }, ["ANNAWED", nil, "ANNAWED", "ANNAPORT"])
        XCTAssertTrue(items[1]["gallery"] is NSNull, "a document for all their galleries goes once, with a null gallery")
        XCTAssertEqual(items[3]["status"] as? String, "needed")
    }

    func testDocumentsForADraftAnotherPersonasOrAnUnusableGalleryAreNotSent() async throws {
        let allOf = ClientDocument(id: "doc-00000001", type: .contract, title: "Wedding contract", status: .sent)
        let published = ClientDocument(id: "doc-00000002", type: .release, title: "Photo release", gallery: "annawed")
        let draft = ClientDocument(id: "doc-00000003", type: .release, title: "Draft release", gallery: "ANNADRAFT")
        let elsewhere = ClientDocument(id: "doc-00000004", type: .consent, title: "Other persona", gallery: "PORTFOLIOX")
        let unusable = ClientDocument(id: "doc-00000005", type: .other, title: "Odd", gallery: "ANNA-WED/" + String(repeating: "Z", count: 50))
        let documents = [allOf, published, draft, elsewhere, unusable]
        let items = ServerDocuments.hubItems(documents: documents, galleries: ["ANNAWED"], needs: [], today: today)
        XCTAssertEqual(items.map { $0["id"] as? String }, ["doc-00000001", "doc-00000002"])
        XCTAssertEqual(items.map { $0["gallery"] as? String }, [nil, "ANNAWED"])
        let json = String(decoding: try ServerDocuments.data(ServerDocuments.clientFile(
            name: "A", code: "A", pinHash: "h", credentialRev: 1, galleries: ["ANNAWED"], documents: documents, needs: [])), as: UTF8.self)
        for word in ["ANNADRAFT", "PORTFOLIOX", "ZZZZ", "Draft release"] { XCTAssertFalse(json.contains(word), "\(word) went up") }

        // Every gallery tag that does go up passes the hub's pattern; the client page publish checks them with the rest.
        XCTAssertNil(ClientHub.galleriesProblem(ServerDocuments.hubDocuments(documents, galleries: ["ANNAWED"]).compactMap(\.gallery)))
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let long = String(repeating: "B", count: 41)
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.runClientPage(client: c, code: "ANNA-FERREIRA", galleries: [long],
                                documents: [ClientDocument(type: .release, title: "Photo release", gallery: long)], needs: [],
                                allGalleryCodes: [], otherClients: [], path: "/proofs/", target: try devTarget { fake.run($0, $1) },
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "h" })
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains(long), message)
        XCTAssertEqual(fake.calls.count, 0)
    }

    func testTheFirstRsyncPassExcludesDocumentsJsonAndTheEnginesOwnNames() {
        let t = RsyncTarget(server: WebServer(host: "h", user: "u", port: 22), environment: .dev, base: "dev", address: "")
        let passes = t.passes(from: URL(fileURLWithPath: "/tmp/up"), code: "ANNAWED")
        for name in ["documents.json", "favourites/", "release-state.json", "release/", "selection-consent.json", "consents/", "logs/"] {
            XCTAssertTrue(passes[0].arguments.contains("--exclude=/" + name), name)
        }
        XCTAssertFalse(passes[0].arguments.contains("--exclude=/release-form.pdf"), "the release form still goes up in the first pass")
        XCTAssertFalse(passes[0].arguments.contains("--exclude=/img/"))
        XCTAssertFalse(passes.dropFirst().contains { $0.arguments.contains { $0.contains("documents.json") } })
    }

    func testAnOldDocumentWithNoFileLeftIsSentAsItsTypesName() throws {
        let c = try client()
        let entries: [[String: Any]] = [
            ["id": "doc-00000001", "type": "release", "title": "Anna Ferreira release"],
            ["id": "doc-00000002", "type": "contract", "title": "Anna Ferreira wedding", "title_from_file": false],
        ]
        try JSONFile.write(DocumentStore.registryURL(c.folder!), version: DocumentStore.version) { _ in ["version": 1, "documents": entries] }
        let read = DocumentStore.read(c.folder!)
        XCTAssertEqual(read.map(\.titleFromFile), [true, false], "no file and no flag: can't be told, so taken as from the file")
        XCTAssertEqual(read.map { ServerDocuments.title($0) }, ["Photo release", "Anna Ferreira wedding"])
        var edited = read[0]
        edited.title = "Signed release"
        XCTAssertEqual(ServerDocuments.title(DocumentStore.saved(edited, from: read[0])), "Signed release", "an edited title is the user's")

        // A document added from a PDF since alpha 29, whose PDF then went to the Trash, keeps its flag.
        let library = Library(persist: false, showDemo: false)
        let source = root.appending(path: "in/Anna Ferreira consent.pdf")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: source)
        try library.setDocuments([], for: c)
        try library.addDocuments(from: [source], for: c)
        let added = try XCTUnwrap(library.documents(for: c).first)
        var trashed = added
        trashed.file = nil
        try library.changeDocument(trashed, for: c)
        let after = try XCTUnwrap(DocumentStore.read(c.folder!).first)
        XCTAssertNil(after.file)
        XCTAssertEqual(ServerDocuments.title(after), "Image consent")
    }

    func testTheLibraryGivesTheClientPageEachPublishedGallerysNeeds() throws {
        let library = Library(persist: false, showDemo: false)
        var studio = library.personas.add(name: "Studio")
        studio.clientsFolder = FolderRef(root.appending(path: "Studio"))
        library.personas.update(studio)
        let folder = root.appending(path: "Studio/anna-ferreira")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var anna = Client(id: "anna-ferreira", name: "Anna Ferreira", email: "", notes: "")
        anna.folder = folder
        try ClientStore.write(anna)
        library.reloadClients()
        let record = try XCTUnwrap(library.records.first)
        func gallery(_ name: String, code: String, state: PublishState) throws -> Gallery {
            let finals = root.appending(path: name)
            try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
            let g = library.add(finals, persona: studio.id)
            g.proofCode = code
            g.client = record
            g.requires = ["release", "Venue permit"]
            g.state = state
            return g
        }
        _ = try gallery("Wedding", code: "ANNAWED", state: .dev)
        _ = try gallery("Draft", code: "ANNADRAFT", state: .draft)
        let needs = library.clientPageNeeds(of: record, in: .persona(studio.id), today: today)
        XCTAssertEqual(needs.map(\.code), ["ANNAWED"], "published galleries only, as `galleries` lists")
        XCTAssertEqual(needs.first?.checklist.map(\.requirement), ["release", "Venue permit"])
    }

    func testAGalleryCodeOverFortyCharactersIsRefused() async throws {
        let finals = root.appending(path: "Long")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        let g = Gallery(folder: finals)
        g.slug = "long"
        g.master.pin = "111111"
        g.proofCode = String(repeating: "A", count: 40)
        XCTAssertNoThrow(try PublishPlan.check(g))
        g.proofCode = String(repeating: "A", count: 41)
        XCTAssertThrowsError(try PublishPlan.check(g)) { XCTAssertTrue($0.localizedDescription.contains("at most 40"), $0.localizedDescription) }
        XCTAssertNil(ClientHub.galleriesProblem(["ANNAWED", String(repeating: "B", count: 40)]))
        XCTAssertNotNil(ClientHub.galleriesProblem([String(repeating: "B", count: 41)]))

        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let fake = FakeServer()
        let job = PublishJob(environment: .dev)
        await job.runClientPage(client: c, code: "ANNA-FERREIRA", galleries: [String(repeating: "B", count: 41)], documents: [], needs: [],
                                allGalleryCodes: [], otherClients: [], path: "/proofs/", target: try devTarget { fake.run($0, $1) },
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "h" })
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("shorter code"), message)
        XCTAssertEqual(fake.calls.count, 0)
    }

    // MARK: Small ones

    func testClientsAndCAreReservedGallerySlugs() {
        XCTAssertTrue(PublishPlan.reservedSlugs.isSuperset(of: ["clients", "c"]))
    }

    func testTheClientsNameIsSentWithoutControlOrBidiCharacters() {
        let file = ServerDocuments.clientFile(name: "Anna\u{202E}arierreF\u{202C}\u{0007}\n Ferreira\u{200B}", code: "A", pinHash: "h",
                                              credentialRev: 1, galleries: [], documents: [], needs: [])
        XCTAssertEqual(file["name"] as? String, "AnnaarierreF Ferreira")
    }

    func testABadClientsPathIsNotCalledAGalleryCode() throws {
        let t = RsyncTarget(server: WebServer(host: "h", user: "u", port: 22), environment: .dev, base: "dev", address: "")
        let client = try XCTUnwrap(t.problem(code: "clients/anna"))
        XCTAssertFalse(client.contains("gallery code"), client)
        XCTAssertTrue(client.contains("client page code"), client)
        XCTAssertTrue(try XCTUnwrap(t.problem(code: "anna")).contains("gallery code"))
    }
}
