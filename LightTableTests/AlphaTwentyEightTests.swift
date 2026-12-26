//
//  AlphaTwentyEightTests.swift
//  LightTableTests
//
//  Alpha 28, over throwaway client folders and galleries in the temporary folder, a Keychain in memory, a local folder
//  or a stand-in for ssh and rsync in place of a server (never the user's Templates folder, Keychain or a network):
//  the allow-lists of documents.json and the client page's client.json (no file name, email, phone, note, CRM slug or
//  PIN can appear), template seeding that never overwrites, contracts from templates that never replace a file, the
//  client code and its collisions, the client PIN, and whole publishes of both files.
//

import XCTest

@MainActor
final class AlphaTwentyEightTests: XCTestCase {
    private var root: URL!
    private var credentials: CredentialStore!
    private let today = Gallery.day.date(from: "2026-11-13")!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha28-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
    }

    override func tearDown() async throws {
        for job in PublishJob.publishing { job.stop() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func day(_ text: String) -> Date { Gallery.day.date(from: text)! }

    /// A client with every private field filled in and a folder of their own.
    private func client() throws -> Client {
        var c = Client(id: "anna-ferreira", name: "Anna Ferreira", email: "anna.private@example.com", notes: "Secret note about Anna")
        c.phone = "+351 999 000 111"
        c.crmSlug = "crm-anna-secret"
        let folder = root.appending(path: "Clients/anna-ferreira", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        c.folder = folder
        try ClientStore.write(c)
        return c
    }

    private var documents: [ClientDocument] {
        [ClientDocument(id: "doc-00000001", type: .release, title: "Photo release", status: .sent, sent: day("2026-11-01"),
                        gallery: "ANNAWED", file: "Anna_signed_SECRETFILE.pdf"),
         ClientDocument(id: "doc-00000002", type: .contract, title: "Scan 0042", status: .signed, sent: day("2026-10-01"),
                        signed: day("2026-10-03"), expires: day("2027-10-03"), file: "Scan 0042.pdf"),
         ClientDocument(id: "doc-00000003", type: .consent, title: "Image consent", status: .signed, signed: day("2026-01-01"),
                        expires: day("2026-06-01"), gallery: "ANNAWED", file: "/Users/someone/consent.pdf")]
    }

    private func text(_ object: [String: Any]) throws -> String { String(decoding: try ServerDocuments.data(object), as: UTF8.self) }

    private let secrets = ["anna.private@example.com", "Secret note", "+351", "crm-anna-secret", "SECRETFILE", "Scan 0042", ".pdf",
                           "/Users", "123456"]

    // MARK: The client page's items (alpha 29: the only place documents go)

    func testTheClientPagesItemsCarryOnlyTheirAllowListAndEveryGallerysNeeds() throws {
        let checklist = Requirements.checklist(requires: ["release", "contract", "consent", "Venue permit"], documents: documents,
                                               galleryCode: "ANNAWED", today: today)
        let items = ServerDocuments.hubItems(documents: documents, galleries: ["ANNAWED"], needs: [.init(code: "ANNAWED", checklist: checklist)], today: today)
        XCTAssertEqual(items.count, 4, "the three documents, then the one requirement no document meets")
        for item in items {
            XCTAssertEqual(Set(item.keys), ["id", "type", "title", "status", "sent", "signed", "expires", "action", "gallery"])
        }
        XCTAssertEqual(items.map { $0["action"] as? String }, ["release_form", "none", "consent", "none"])
        XCTAssertEqual(items.map { $0["status"] as? String }, ["sent", "signed", "expired", "needed"], "consent past its expiry goes as expired")
        XCTAssertEqual(items[1]["title"] as? String, "Contract", "a title that is only the file's name goes as the type's name")
        XCTAssertTrue(items[0]["signed"] is NSNull, "absent dates are null, not missing")
        XCTAssertEqual(items[3]["id"] as? String, "need-annawed-venue-permit")
        XCTAssertEqual(items[3]["type"] as? String, "other")
        XCTAssertEqual(items[3]["gallery"] as? String, "ANNAWED", "a gallery's need is tagged with its gallery")
        let json = try text(["items": items])
        for secret in secrets { XCTAssertFalse(json.contains(secret), "\(secret) leaked into the client page:\n\(json)") }
    }

    func testAClientWithNoDocumentsOrNeedsHasNoItems() {
        XCTAssertTrue(ServerDocuments.hubItems(documents: [], galleries: [], needs: [], today: today).isEmpty)
    }

    func testTitlesAreCleanedAndCut() {
        var d = ClientDocument(type: .other, title: "Venue\u{0007}permit\n\tsigned  ", file: "x.pdf")
        XCTAssertEqual(ServerDocuments.title(d), "Venue permit signed")
        d.title = String(repeating: "a", count: 500)
        XCTAssertEqual(ServerDocuments.title(d).count, ServerDocuments.maxTitle)
        d.title = "x.pdf"
        XCTAssertEqual(ServerDocuments.title(d), "Other")
    }

    // MARK: client.json

    func testTheClientFileCarriesOnlyItsAllowListAndNeverThePIN() throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let pin = try XCTUnwrap(try ClientPIN.hash(for: c, store: credentials, hasher: { _ in "$2y$10$standinhash" }))
        let file = ServerDocuments.clientFile(name: c.name, code: ClientHub.code(for: c), pinHash: pin.hash, credentialRev: pin.rev,
                                              galleries: ["ANNAWED"], documents: documents, needs: [], today: today)
        XCTAssertEqual(Set(file.keys), ["version", "name", "code", "pin_hash", "credential_rev", "galleries", "documents"])
        XCTAssertEqual(file["code"] as? String, "ANNA-FERREIRA")
        XCTAssertEqual(file["pin_hash"] as? String, "$2y$10$standinhash")
        XCTAssertEqual(file["credential_rev"] as? Int, 1)
        let items = try XCTUnwrap(file["documents"] as? [[String: Any]])
        for item in items {
            XCTAssertEqual(Set(item.keys), ["id", "type", "title", "status", "sent", "signed", "expires", "action", "gallery"])
        }
        XCTAssertEqual(items.map { $0["gallery"] as? String }, ["ANNAWED", nil, "ANNAWED"])
        XCTAssertTrue(items[1]["gallery"] is NSNull)
        let json = try text(file)
        for secret in secrets { XCTAssertFalse(json.contains(secret), "\(secret) leaked into client.json:\n\(json)") }
    }

    // MARK: Templates

    func testTheShippedTemplatesArePlaceholderShellsOnly() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Templates")
        let list = ContractTemplates.list(in: folder, seeding: nil)
        XCTAssertEqual(list.map(\.name), ["Boudoir", "Portraits", "Wedding"])
        for template in list {
            let body = try String(contentsOf: template.url, encoding: .utf8)
            for heading in ["## Parties", "## Services", "## Fee", "## Cancellation", "## Image use", "## Signatures"] {
                XCTAssertTrue(body.contains(heading), "\(template.name) lacks \(heading)")
            }
            // Every line with words in it is a heading or says PLACEHOLDER: no terms are written.
            for line in body.split(separator: "\n") where !line.hasPrefix("#") {
                XCTAssertTrue(line.hasPrefix("PLACEHOLDER"), "\(template.name): \(line)")
            }
        }
        XCTAssertEqual(list.first { $0.name == "Wedding" }?.contractTitle, "Wedding contract (PLACEHOLDER)")
    }

    func testSeedingFillsAMissingFolderOnceAndNeverOverwrites() throws {
        let source = root.appending(path: "bundle/Templates")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("# A\nPLACEHOLDER".utf8).write(to: source.appending(path: "Wedding.md"))
        let target = root.appending(path: "Support/Templates")
        XCTAssertEqual(ContractTemplates.list(in: target, seeding: source).map(\.name), ["Wedding"])
        // The user's own wording, a template he removed and one he added: all left as they are.
        try Data("The user's own wording".utf8).write(to: target.appending(path: "Wedding.md"))
        try Data("# B".utf8).write(to: source.appending(path: "Boudoir.md"))
        try Data("# Mine".utf8).write(to: target.appending(path: "Elopement.md"))
        XCTAssertFalse(ContractTemplates.seedIfMissing(target, from: source))
        XCTAssertEqual(ContractTemplates.list(in: target, seeding: source).map(\.name), ["Elopement", "Wedding"])
        XCTAssertEqual(try String(contentsOf: target.appending(path: "Wedding.md"), encoding: .utf8), "The user's own wording")
        try FileManager.default.removeItem(at: target.appending(path: "Wedding.md"))
        XCTAssertEqual(ContractTemplates.list(in: target, seeding: source).map(\.name), ["Elopement"], "not seeded again")
    }

    func testANewContractIsListedAsNeededAndNeverReplacesAFile() throws {
        let c = try client()
        let template = ContractTemplate(url: root.appending(path: "Wedding.md"))
        try Data("# Wedding\nPLACEHOLDER".utf8).write(to: template.url)
        let files = DocumentStore.filesFolder(c.folder!)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("already here".utf8).write(to: files.appending(path: "Wedding contract (PLACEHOLDER).md"))
        let library = Library(persist: false, showDemo: false)
        let made = try library.newContract(from: template, for: c, galleryCode: "ANNAWED")
        XCTAssertEqual(made.type, .contract)
        XCTAssertEqual(made.status, .needed)
        XCTAssertEqual(made.title, "Wedding contract (PLACEHOLDER)")
        XCTAssertEqual(made.gallery, "ANNAWED")
        XCTAssertEqual(made.file, "Wedding contract (PLACEHOLDER)-2.md")
        XCTAssertEqual(try String(contentsOf: files.appending(path: "Wedding contract (PLACEHOLDER).md"), encoding: .utf8), "already here")
        XCTAssertEqual(try String(contentsOf: files.appending(path: made.file!), encoding: .utf8), "# Wedding\nPLACEHOLDER")
        XCTAssertEqual(DocumentStore.read(c.folder!).map(\.id), [made.id])
        XCTAssertEqual(ClientStore.read(folder: c.folder!)?.email, "anna.private@example.com", "client.json untouched")
    }

    // MARK: Client code and PIN

    func testTheClientCodeIsTheFolderNameAsAnUpperCaseSlug() {
        XCTAssertEqual(ClientHub.code(forFolderName: "anna-ferreira"), "ANNA-FERREIRA")
        XCTAssertEqual(ClientHub.code(forFolderName: "José  O'Brien_2"), "JOSE-O-BRIEN-2")
        XCTAssertEqual(ClientHub.code(forFolderName: "../../etc"), "ETC")
        XCTAssertEqual(ClientHub.code(forFolderName: "#!"), "")
    }

    func testAClientCodeMayNotBeAGalleryCodeOrAReservedName() {
        XCTAssertNil(ClientHub.codeProblem("ANNA-FERREIRA", galleryCodes: ["ANNAWED"], otherClients: []))
        XCTAssertNotNil(ClientHub.codeProblem("ANNAWED", galleryCodes: ["annawed"], otherClients: []))
        XCTAssertNotNil(ClientHub.codeProblem("", galleryCodes: [], otherClients: []))
        XCTAssertNotNil(ClientHub.codeProblem("ANNA--X", galleryCodes: [], otherClients: []))
        for reserved in ["BIN", "ENGINE", "LOGS", "C", "CLIENTS"] {
            XCTAssertNotNil(ClientHub.codeProblem(reserved, galleryCodes: [], otherClients: []), reserved)
        }
        XCTAssertNotNil(ClientHub.codeProblem("NEWSLUG", galleryCodes: [], otherClients: [], reserved: ["newslug"]), "the engine's own list counts")
    }

    func testTheClientPINIsDigitsUpTo72BytesAndItsRevisionMovesOnEveryChange() throws {
        XCTAssertNotNil(ClientPIN.problem("123"))
        XCTAssertNotNil(ClientPIN.problem("12a456"))
        XCTAssertNotNil(ClientPIN.problem(String(repeating: "1", count: 73)))
        XCTAssertNil(ClientPIN.problem(String(repeating: "1", count: 72)))
        XCTAssertEqual(ClientPIN.generate().count, 6)
        let c = try client()
        XCTAssertThrowsError(try ClientPIN.set(String(repeating: "9", count: 73), for: c, store: credentials))
        XCTAssertNil(try ClientPIN.hash(for: c, store: credentials, hasher: { _ in XCTFail("no PIN, no hash"); return "" }))
        try ClientPIN.set("123456", for: c, store: credentials)
        var hashed = 0
        let hasher: (String) throws -> String = { hashed += 1; return "hash-\($0.count)" }
        XCTAssertEqual(try ClientPIN.hash(for: c, store: credentials, hasher: hasher)?.rev, 1)
        try ClientPIN.set("123456", for: c, store: credentials)
        XCTAssertEqual(try ClientPIN.hash(for: c, store: credentials, hasher: hasher)?.rev, 1, "the same PIN keeps its revision")
        XCTAssertEqual(hashed, 1, "the hash is made once and kept")
        try ClientPIN.set("654321", for: c, store: credentials)
        XCTAssertEqual(try ClientPIN.hash(for: c, store: credentials, hasher: hasher)?.rev, 2)
        XCTAssertEqual(ClientPIN.pin(for: c, store: credentials), "654321")
        XCTAssertTrue(credentials.secrets(for: c.folder!).master == nil, "never the folder's own entry, which a gallery could have")
        XCTAssertFalse(try String(contentsOf: ClientStore.recordURL(in: c.folder!), encoding: .utf8).contains("654321"))
    }

    func testTheClientPINIsHashedWithBcryptCostTen() throws {
        let hash = try PublishPlan.bcrypt("123456")
        XCTAssertTrue(hash.hasPrefix("$2y$10$"), hash)
        XCTAssertFalse(hash.contains("123456"))
    }

    // MARK: Publishing the client page

    private func runClientPage(_ c: Client, target: PublishTarget, galleryCodes: [String] = ["ANNAWED"]) async -> PublishJob {
        let job = PublishJob(environment: .dev)
        await job.runClientPage(client: c, code: ClientHub.code(for: c), galleries: ["ANNAWED"], documents: documents, needs: [],
                                allGalleryCodes: galleryCodes, otherClients: [], path: "/proofs/", target: target,
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "$2y$10$standin" })
        return job
    }

    func testAClientPagePublishesItsOneFileToALocalDevFolder() async throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let server = root.appending(path: "server")
        let job = await runClientPage(c, target: LocalFolderTarget(root: server))
        XCTAssertEqual(job.phase, .done(nil), "\(job.phase)")
        let written = try XCTUnwrap(JSONFile.read(server.appending(path: "clients/ANNA-FERREIRA/client.json")))
        XCTAssertEqual(written["name"] as? String, "Anna Ferreira")
        XCTAssertEqual(written["galleries"] as? [String], ["ANNAWED"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: server.path), ["clients"])
    }

    func testAClientPageGoesThroughTheServerCheckAndOneRsyncThatDeletesNothing() async throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let fake = FakeServer()
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        s.livePath = "public_html/proofs"
        s.devAddress = "dev.example.com"
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = { fake.run($0, $1) }
        let job = await runClientPage(c, target: t)
        XCTAssertEqual(job.phase, .done(URL(string: "https://dev.example.com/proofs/c/ANNA-FERREIRA/")), "\(job.phase)")
        XCTAssertTrue(fake.commands[0].hasSuffix("'dev.example.com/proofs/clients/ANNA-FERREIRA'"), fake.commands[0])
        XCTAssertTrue(fake.commands[1].contains("version.php"))
        XCTAssertEqual(fake.rsyncCalls, 1)
        let rsync = try XCTUnwrap(fake.calls.last?.1)
        XCTAssertFalse(rsync.contains { $0.hasPrefix("--delete") })
        XCTAssertEqual(Array(rsync.suffix(2)), [root.appending(path: "staging/clients").path, "gallery@gallery.example.com:dev.example.com/proofs/"])
        let staged = try FileManager.default.subpathsOfDirectory(atPath: root.appending(path: "staging/clients").path)
        XCTAssertEqual(staged.sorted(), ["ANNA-FERREIRA", "ANNA-FERREIRA/client.json"])
    }

    func testAClientPageIsRefusedBeforeAnySSHWithoutAPINOrWithACodeClash() async throws {
        let c = try client()
        let fake = FakeServer()
        var s = WebServer(host: "gallery.example.com", user: "gallery", port: 2222)
        s.devPath = "dev.example.com/proofs"
        s.livePath = "public_html/proofs"
        var t = try XCTUnwrap(s.target(.dev).get() as? RsyncTarget)
        t.runner = { fake.run($0, $1) }
        var job = await runClientPage(c, target: t)
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("Set a PIN"), message)
        try ClientPIN.set("123456", for: c, store: credentials)
        job = await runClientPage(c, target: t, galleryCodes: ["ANNA-FERREIRA"])
        guard case let .failed(clash) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(clash.contains("gallery's code"), clash)
        XCTAssertEqual(fake.calls.count, 0, "nothing reached the server")
    }

    func testAClientPageNeverGoesLive() async throws {
        let c = try client()
        try ClientPIN.set("123456", for: c, store: credentials)
        let job = PublishJob(environment: .live)
        await job.runClientPage(client: c, code: "ANNA-FERREIRA", galleries: [], documents: [], needs: [], allGalleryCodes: [], otherClients: [], path: "/proofs/",
                                target: LocalFolderTarget(root: root.appending(path: "server"), environment: .live),
                                staging: root.appending(path: "staging"), credentials: credentials, hasher: { _ in "h" })
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("DEV only"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "server").path))
    }

    func testOnlyAGalleryCodeOrAClientsFolderReachesTheRemoteShell() throws {
        let t = RsyncTarget(server: WebServer(host: "h", user: "u", port: 22), environment: .dev, base: "dev", address: "")
        XCTAssertNil(t.problem(code: "ANNAWED"))
        XCTAssertNil(t.problem(code: "clients/ANNA-FERREIRA"))
        for bad in ["clients/../LIVE", "clients/anna", "other/ANNA", "clients/ANNA/", "clients/-ANNA"] {
            XCTAssertNotNil(t.problem(code: bad), bad)
        }
    }

    // Alpha 28's documents.json on a gallery's publish was removed in alpha 29 (documents go only on the client page);
    // AlphaTwentyNineTests checks a gallery's publish carries none.

    // MARK: Navigation

    func testTheClientPageAndContractMenuAreInTheMap() {
        typealias Map = NavigationMap
        func outcome(_ place: Map.Place, _ input: Map.Input) -> Map.Outcome? {
            Map.edges.first { $0.from == place && $0.input == input }?.outcome
        }
        XCTAssertEqual(outcome(.client, .publishClientPage), .to(.clientPublish))
        XCTAssertEqual(outcome(.client, .generatePIN), .stays)
        XCTAssertEqual(outcome(.client, .setPIN), .stays)
        XCTAssertEqual(outcome(.client, .newContractMenu), .stays)
        // Alpha 30: in Gallery Settings the templates are in + Add document (AlphaThirtyTests).
        XCTAssertEqual(outcome(.gallerySettings, .addDocumentMenu), .stays)
        XCTAssertEqual(outcome(.clientPublish, .escape), .to(.client))
        XCTAssertEqual(outcome(.clientPublish, .cancelButton), .to(.client))
        XCTAssertEqual(outcome(.clientPublish, .delete), .stays)
        XCTAssertEqual(outcome(.clientPublish, .home), .stays)
        XCTAssertTrue(Map.Place.clientPublish.isSheet)
        // Alpha 37 adds an original's right-click menu.
        XCTAssertEqual(Map.Input.allCases.filter(\.opensMenu), [.originalMenu, .editInMenu, .newContractMenu, .clientOptionsMenu, .addDocumentMenu],
                       "alpha 42 adds Edit in…; alpha 45's Photoshoot Settings menu became a tab in alpha 48")
        XCTAssertFalse(Map.Input.newContractMenu.isKey)
        XCTAssertTrue(Map.reachable(from: .start) { !$0.isKey }.contains(.clientPublish))
    }
}
