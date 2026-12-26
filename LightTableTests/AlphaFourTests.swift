//
//  AlphaFourTests.swift
//  LightTableTests
//
//  Client folders and documents: client.json and documents.json round trips that keep unknown keys, the move from an
//  alpha 2 sidecar client that changes no gallery, copying a PDF in without touching the original, slugs and their
//  collisions, the gallery's `requires` field, the requirement checklist and the Publish warning.
//

import XCTest

final class AlphaFourTests: XCTestCase {
    private var root: URL!
    private let today = Gallery.day.date(from: "2026-11-04")!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func json(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func write(_ object: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private func day(_ text: String) -> Date { Gallery.day.date(from: text)! }

    // MARK: client.json

    func testClientRecordRoundTripKeepsUnknownKeys() throws {
        let clients = root.appending(path: "Clients")
        var client = Client(name: "Anna Ferreira", email: "anna@example.com", notes: "Sintra")
        client.phone = "+44 20 7946 0018"
        client.crmSlug = "anna-ferreira"
        client.persona = "studio"
        let made = try ClientStore.create(client, in: clients)
        let folder = try XCTUnwrap(made.folder)
        XCTAssertEqual(folder.lastPathComponent, "anna-ferreira")

        var object = try json(ClientStore.recordURL(in: folder))
        XCTAssertEqual(object["crmSlug"] as? String, "anna-ferreira")
        XCTAssertEqual(object["persona"] as? String, "studio")
        XCTAssertNotNil(object["created"] as? String)
        object["pronouns"] = "she/her"
        object["billing"] = ["vat": "PT000000000"]
        try write(object, to: ClientStore.recordURL(in: folder))

        var read = try XCTUnwrap(ClientStore.read(folder: folder))
        XCTAssertEqual(read.name, "Anna Ferreira")
        XCTAssertEqual(read.phone, "+44 20 7946 0018")
        XCTAssertEqual(read.created.map { Int($0.timeIntervalSince1970) }, made.created.map { Int($0.timeIntervalSince1970) })
        read.email = ""
        read.notes = "Sintra, June"
        try ClientStore.write(read)

        let after = try json(ClientStore.recordURL(in: folder))
        XCTAssertEqual(after["pronouns"] as? String, "she/her", "unknown keys survive a write")
        XCTAssertEqual((after["billing"] as? [String: Any])?["vat"] as? String, "PT000000000")
        XCTAssertNil(after["email"], "an emptied field is removed")
        XCTAssertEqual(after["notes"] as? String, "Sintra, June")
        XCTAssertEqual(after["created"] as? String, object["created"] as? String, "the created date never changes")
        XCTAssertEqual(ClientStore.load(from: clients).map(\.id), ["anna-ferreira"])
    }

    func testSlugsAndFolderCollisions() throws {
        XCTAssertEqual(Gallery.uniqueSlug(for: "Anna Ferreira", taken: [], fallback: "client"), "anna-ferreira")
        XCTAssertEqual(Gallery.uniqueSlug(for: "Anna Ferreira", taken: ["anna-ferreira", "anna-ferreira-2"], fallback: "client"), "anna-ferreira-3")
        XCTAssertEqual(Gallery.uniqueSlug(for: "!!!", taken: [], fallback: "client"), "client")
        XCTAssertEqual(Gallery.uniqueSlug(for: "Café São João", taken: [], fallback: "client"), "cafe-sao-joao")

        let clients = root.appending(path: "Clients")
        try FileManager.default.createDirectory(at: clients.appending(path: "Anna-Ferreira"), withIntermediateDirectories: true)
        let first = try ClientStore.create(Client(name: "Anna Ferreira"), in: clients)
        XCTAssertEqual(first.folder?.lastPathComponent, "anna-ferreira-2", "an existing folder of any case is never reused")
        let second = try ClientStore.create(Client(name: "Anna Ferreira"), in: clients)
        XCTAssertEqual(second.folder?.lastPathComponent, "anna-ferreira-3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: clients.appending(path: "Anna-Ferreira").path), "nothing already there is touched")
    }

    // MARK: Migration from a sidecar client

    func testAdoptingASidecarClientChangesNoGallery() throws {
        let finals = root.appending(path: "Finals")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try write(["name": "Sintra", "client": ["id": "anna", "name": "Anna", "email": "anna@example.com", "notes": "Sintra", "extra": 1]],
                  to: finals.appending(path: "gallery.json"))
        let before = try Data(contentsOf: finals.appending(path: "gallery.json"))

        let named = try XCTUnwrap(Gallery(folder: finals, scan: false).client)
        let record = try ClientStore.adopt(named, persona: "studio", in: root.appending(path: "Clients"))
        XCTAssertEqual(record.id, "anna", "the id is kept, so galleries match with no rewrite")
        let read = try XCTUnwrap(ClientStore.read(folder: XCTUnwrap(record.folder)))
        XCTAssertEqual([read.name, read.email, read.notes], ["Anna", "anna@example.com", "Sintra"])
        XCTAssertEqual(read.persona, "studio")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "gallery.json")), before, "gallery.json is untouched")

        // An older plain-string client keeps its derived id, and gets an id in its sidecar only on an explicit change.
        let old = root.appending(path: "Old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try write(["name": "Old", "client": "Harbour Café"], to: old.appending(path: "gallery.json"))
        let gallery = Gallery(folder: old, scan: false)
        XCTAssertEqual(gallery.client?.id, "harbour-cafe")
        gallery.name = "Old gallery"
        gallery.save()
        XCTAssertEqual(try json(old.appending(path: "gallery.json"))["client"] as? String, "Harbour Café")
        gallery.client = Client(id: "harbour-cafe", name: "Harbour Café")
        gallery.save()
        XCTAssertEqual((try json(old.appending(path: "gallery.json"))["client"] as? [String: Any])?["id"] as? String, "harbour-cafe")
    }

    // MARK: documents.json

    func testDocumentsRoundTripKeepsUnknownKeys() throws {
        let folder = root.appending(path: "anna")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let contract = ClientDocument(id: "doc-1", type: .contract, title: "Wedding contract", status: .signed,
                                      sent: day("2026-09-01"), signed: day("2026-09-10"), file: "Wedding contract.pdf")
        let release = ClientDocument(id: "doc-2", type: .release, title: "Release", status: .needed, gallery: "SINTRA")
        try DocumentStore.write([contract, release], in: folder)

        var object = try json(DocumentStore.registryURL(folder))
        object["owner_note"] = "kept"
        var entries = try XCTUnwrap(object["documents"] as? [[String: Any]])
        entries[0]["signature_ref"] = "abc123"
        object["documents"] = entries
        try write(object, to: DocumentStore.registryURL(folder))

        var read = DocumentStore.read(folder)
        XCTAssertEqual(read, [contract, release])
        read[1].set(.sent, today: today)
        XCTAssertEqual(read[1].sent, today, "marking sent fills in today")
        try DocumentStore.write(read, in: folder)

        let after = try json(DocumentStore.registryURL(folder))
        XCTAssertEqual(after["owner_note"] as? String, "kept")
        let list = try XCTUnwrap(after["documents"] as? [[String: Any]])
        XCTAssertEqual(list[0]["signature_ref"] as? String, "abc123", "an entry keeps keys the app doesn't know")
        XCTAssertEqual(list[0]["signed"] as? String, "2026-09-10")
        XCTAssertEqual(list[1]["status"] as? String, "sent")
        XCTAssertNil(list[1]["file"])

        try DocumentStore.write([read[1]], in: folder)
        XCTAssertEqual(DocumentStore.read(folder).map(\.id), ["doc-2"], "a removed entry is dropped")
    }

    func testCopyingAPDFLeavesTheOriginalAlone() throws {
        let source = root.appending(path: "Downloads/Release.pdf")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4 test".utf8).write(to: source)
        let modified = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
        let client = root.appending(path: "Clients/anna")

        XCTAssertEqual(try DocumentStore.copyIn(source, to: client), "Release.pdf")
        XCTAssertEqual(try DocumentStore.copyIn(source, to: client), "Release-2.pdf", "a taken name gets -2, never \" 2\"")
        XCTAssertEqual(try Data(contentsOf: source), Data("%PDF-1.4 test".utf8))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date, modified)
        XCTAssertEqual(try Data(contentsOf: client.appending(path: "documents/Release.pdf")), Data("%PDF-1.4 test".utf8))
        XCTAssertEqual(DocumentStore.guessType("Photo release v2.pdf"), .release)
        XCTAssertEqual(DocumentStore.guessType("Image consent form.pdf"), .consent)
        XCTAssertEqual(DocumentStore.guessType("Wedding contract.pdf"), .contract)
        XCTAssertEqual(DocumentStore.guessType("Invoice.pdf"), .other)
    }

    // MARK: Requirements

    func testRequiresIsDerivedUntilEditedAndKeptBesideTheSwitches() throws {
        let finals = root.appending(path: "Finals")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try write(["name": "Sintra", "release": ["required": true], "consent": false], to: finals.appending(path: "gallery.json"))
        let gallery = Gallery(folder: finals, scan: false)
        XCTAssertNil(gallery.requires)
        XCTAssertEqual(gallery.requiredDocuments, ["release"])
        gallery.name = "Sintra wedding"
        gallery.save()
        XCTAssertNil(try json(finals.appending(path: "gallery.json"))["requires"], "not written until edited")

        gallery.requires = ["contract", "Venue permit"]
        gallery.consent = true
        gallery.save()
        XCTAssertEqual(try json(finals.appending(path: "gallery.json"))["requires"] as? [String], ["contract", "Venue permit", "consent"],
                       "turning on image consent adds it to an edited list")
        XCTAssertEqual(Gallery(folder: finals, scan: false).requiredDocuments, ["contract", "Venue permit", "consent"])
    }

    func testChecklistStatuses() {
        let documents = [
            ClientDocument(type: .contract, title: "Contract", status: .signed, signed: day("2026-01-10"), expires: day("2026-11-01")),
            ClientDocument(type: .release, title: "Release", status: .sent, sent: day("2026-10-30")),
            ClientDocument(type: .consent, title: "Consent", status: .needed, gallery: "OTHER"),
            ClientDocument(type: .other, title: "Venue Permit", status: .signed),
        ]
        let items = Requirements.checklist(requires: ["contract", "release", "consent", "venue permit", "Model release"],
                                           documents: documents, galleryCode: "SINTRA", today: today)
        XCTAssertEqual(items.map(\.status), [.expired, .sent, .missing, .signed, .missing],
                       "past its expiry date, sent, only for another gallery, a custom name, nothing at all")

        let renewed = documents + [ClientDocument(type: .contract, title: "Contract 2026", status: .needed, gallery: "sintra")]
        XCTAssertEqual(Requirements.checklist(requires: ["contract"], documents: renewed, galleryCode: "SINTRA", today: today).first?.status,
                       .needed, "one made for this gallery counts before one for all of them")
        let two = [ClientDocument(type: .release, title: "A", status: .needed), ClientDocument(type: .release, title: "B", status: .signed)]
        XCTAssertEqual(Requirements.checklist(requires: ["release"], documents: two, galleryCode: "X", today: today).first?.document?.title,
                       "B", "otherwise the furthest along wins")
        XCTAssertEqual(ClientDocument(type: .release, title: "R", status: .signed, expires: today).status(on: today), .signed,
                       "an expiry date of today still counts")
        XCTAssertEqual(ClientDocument(type: .release, title: "R", status: .needed, expires: day("2026-01-01")).status(on: today), .needed,
                       "something never sent doesn't expire")
        XCTAssertEqual(Requirements.derived(release: true, consent: true), ["release", "consent"])
    }

    func testPublishWarningsAndSummary() {
        let items = Requirements.checklist(requires: ["release", "contract", "consent"],
                                           documents: [ClientDocument(type: .contract, title: "C", status: .signed),
                                                       ClientDocument(type: .release, title: "R", status: .sent)],
                                           galleryCode: "X", today: today)
        XCTAssertEqual(Requirements.warnings(items), ["Photo release was sent but isn't signed yet.", "Image consent is missing."])
        let summary = Requirements.summary(items)
        XCTAssertEqual(summary?.signed, 1)
        XCTAssertEqual(summary?.total, 3)
        XCTAssertEqual(summary?.worst, .missing)
        XCTAssertNil(Requirements.summary([]), "no chip for a gallery that needs nothing")
        XCTAssertEqual(Requirements.warnings(Requirements.checklist(requires: ["contract"], documents: [ClientDocument(type: .contract, title: "C", status: .signed)],
                                                                    galleryCode: "X", today: today)), [])
    }
}
