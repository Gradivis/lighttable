//
//  ClientKeyMatrixTests.swift
//  LightTableTests
//
//  The one rule for gallery.json's `client` on a user save (Gallery.edits): the client as read here (any shape) against
//  the client on disk now, compared by Gallery.clientKey (an object with an id by its id, one without by its name, a
//  plain name by that name). Another Mac's change between the two is never undone.
//
//  Open (as read)   | Disk now                 | His action        | Result
//  -----------------|--------------------------|-------------------|-----------------------------------------------
//  plain name       | unchanged                | edit              | written whole, as an object
//  plain name       | another client / removed | edit              | refused: "changed" / "removed" notice, adopted
//  object with id   | unchanged                | edit              | patched: only the keys he changed
//  object with id   | edited elsewhere         | edit              | patched: their other keys kept
//  object with id   | another client / removed | edit              | refused: "changed" / "removed" notice, adopted
//  object, no id    | unchanged                | edit              | patched over it, no id added
//  object, no id    | another client           | edit              | refused: "changed" notice, adopted
//  object with id   | unchanged / edited       | picks another     | written whole (their added keys go too)
//  object, no id    | renamed here, then edited elsewhere | edit   | patched: unknown and their keys kept, no id
//  object with id   | another client           | picks another     | refused: "changed" notice, adopted
//  object with id   | unchanged                | removes it        | removed
//  object with id   | another client           | removes it        | refused: "changed" notice, adopted
//  object with id   | removed                  | removes it        | nothing to do: no write, no notice
//  none             | none                     | picks one         | written whole
//
//  Every folder is a fake one in a temporary folder, left in place (tests never delete anything).
//

import XCTest

@MainActor
final class ClientKeyMatrixTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableClientMatrix-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private static let anna = #"{"id":"anna","name":"Anna"}"#
    private static let bob = #"{"id":"bob","name":"Bob"}"#

    private func sidecar(_ client: String?) -> Data {
        Data((#"{"contract_version":1,"id":"matrix","name":"Matrix""# + (client.map { #","client":"# + $0 } ?? "") + "}").utf8)
    }

    /// Opens a gallery.json whose client is `open`, lets "another Mac" make it `now`, runs `act` here and saves.
    private func cell(_ name: String, open: String?, now: String?, act: (Gallery) -> Void) throws -> (g: Gallery, before: Data, after: [String: Any], bytes: Data) {
        let folder = root.appending(path: "\(name)/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: folder.appending(path: "Shoot-01.jpg"))
        try sidecar(open).write(to: folder.appending(path: Gallery.sidecarName))
        let g = Gallery(folder: folder)
        let theirs = sidecar(now)
        try theirs.write(to: g.sidecarURL)
        act(g)
        g.save()
        let bytes = try Data(contentsOf: g.sidecarURL)
        return (g, theirs, try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any]), bytes)
    }

    private func editEmail(_ g: Gallery) {
        guard let c = g.client else { return XCTFail("no client to edit") }
        g.editClient(Client(id: c.id, name: c.name, email: "new@example.com", notes: c.notes))
    }

    private func client(_ out: [String: Any]) -> [String: Any]? { out["client"] as? [String: Any] }

    // MARK: Edits

    func testPlainNameUnchangedEditIsWrittenWhole() throws {
        let r = try cell("S same", open: #""Anna Plain""#, now: #""Anna Plain""#, act: editEmail)
        XCTAssertEqual(client(r.after).map { $0 as NSDictionary },
                       ["id": "anna-plain", "name": "Anna Plain", "email": "new@example.com"] as NSDictionary, "the whole object")
        XCTAssertNil(r.g.saveProblem)
    }

    func testPlainNameThenAnotherClientRefuses() throws {
        let r = try cell("S other", open: #""Anna Plain""#, now: Self.bob, act: editEmail)
        XCTAssertEqual(r.bytes, r.before, "Bob is never wiped")
        XCTAssertEqual(r.g.saveProblem, Gallery.otherClientProblem)
        XCTAssertEqual(r.g.client?.id, "bob")
    }

    func testPlainNameThenRemovedRefuses() throws {
        let r = try cell("S removed", open: #""Anna Plain""#, now: nil, act: editEmail)
        XCTAssertEqual(r.bytes, r.before, "the removal is never undone")
        XCTAssertEqual(r.g.saveProblem, Gallery.removedClientProblem)
        XCTAssertNil(r.g.client)
    }

    func testObjectUnchangedEditIsPatched() throws {
        let r = try cell("O same", open: #"{"id":"anna","name":"Anna","zz":1}"#, now: #"{"id":"anna","name":"Anna","zz":1}"#, act: editEmail)
        XCTAssertEqual(client(r.after)?["email"] as? String, "new@example.com")
        XCTAssertEqual(client(r.after)?["zz"] as? Int, 1)
    }

    func testObjectEditedElsewhereKeepsTheirKeys() throws {
        let r = try cell("O edited", open: Self.anna, now: #"{"id":"anna","name":"Anna","notes":"Theirs"}"#, act: editEmail)
        XCTAssertEqual(client(r.after)?["email"] as? String, "new@example.com")
        XCTAssertEqual(client(r.after)?["notes"] as? String, "Theirs", "their edit to another key stands")
    }

    func testObjectThenAnotherClientRefuses() throws {
        let r = try cell("O other", open: Self.anna, now: Self.bob, act: editEmail)
        XCTAssertEqual(r.bytes, r.before)
        XCTAssertEqual(r.g.saveProblem, Gallery.otherClientProblem)
        XCTAssertEqual(r.g.client?.id, "bob", "shows the client the file names")
    }

    func testObjectThenRemovedRefuses() throws {
        let r = try cell("O removed", open: Self.anna, now: nil, act: editEmail)
        XCTAssertEqual(r.bytes, r.before)
        XCTAssertEqual(r.g.saveProblem, Gallery.removedClientProblem)
        XCTAssertNil(r.g.client, "shows no client, as the file says")
    }

    func testIDLessObjectUnchangedEditIsPatched() throws {
        let r = try cell("N same", open: #"{"name":"Someone","zz":1}"#, now: #"{"name":"Someone","zz":1}"#, act: editEmail)
        XCTAssertNil(r.g.saveProblem, "no false notice")
        XCTAssertEqual(client(r.after)?["email"] as? String, "new@example.com", "his edit is written")
        XCTAssertEqual(client(r.after)?["name"] as? String, "Someone")
        XCTAssertNil(client(r.after)?["id"], "patched, not written whole: no id added")
        XCTAssertEqual(client(r.after)?["zz"] as? Int, 1, "patched, not written whole: the unknown key survives")
    }

    func testIDLessObjectThenAnotherClientRefuses() throws {
        let r = try cell("N other", open: #"{"name":"Someone"}"#, now: #"{"name":"Someone Else"}"#, act: editEmail)
        XCTAssertEqual(r.bytes, r.before)
        XCTAssertEqual(r.g.saveProblem, Gallery.otherClientProblem)
    }

    // MARK: Picks and removals

    func testPickWithTheClientUnchangedIsWrittenWhole() throws {
        // Anna, with a key another Mac added that a patch would keep: a whole write leaves only Carol.
        let r = try cell("Pick same", open: Self.anna, now: #"{"id":"anna","name":"Anna","notes":"Theirs"}"#) {
            $0.client = Client(id: "carol", name: "Carol")
        }
        XCTAssertEqual(client(r.after).map { $0 as NSDictionary }, ["id": "carol", "name": "Carol"] as NSDictionary, "written whole")
    }

    func testPickAfterAnotherMacChoseAnotherClientRefuses() throws {
        let r = try cell("Pick other", open: Self.anna, now: Self.bob) { $0.client = Client(id: "carol", name: "Carol") }
        XCTAssertEqual(r.bytes, r.before, "Bob, whom he never saw, is never replaced")
        XCTAssertEqual(r.g.saveProblem, Gallery.otherClientProblem)
        XCTAssertEqual(r.g.client?.id, "bob", "shows the client the file names")
    }

    func testRemovalWithTheClientUnchangedRemovesIt() throws {
        let r = try cell("Remove same", open: Self.anna, now: Self.anna) { $0.client = nil }
        XCTAssertNil(r.after["client"])
    }

    func testRemovalAfterAnotherMacChoseAnotherClientRefuses() throws {
        let r = try cell("Remove other", open: Self.anna, now: Self.bob) { $0.client = nil }
        XCTAssertEqual(r.bytes, r.before, "his removal of Anna never removes Bob")
        XCTAssertEqual(r.g.saveProblem, Gallery.otherClientProblem)
        XCTAssertEqual(r.g.client?.id, "bob")
    }

    func testRemovalAfterAnotherMacRemovedItIsNothingToDo() throws {
        let r = try cell("Remove removed", open: Self.anna, now: nil) { $0.client = nil }
        XCTAssertEqual(r.bytes, r.before)
        XCTAssertNil(r.g.saveProblem)
    }

    func testAPickAfterBothRemovedTheClientIsWrittenWhole() throws {
        let r = try cell("Removed both then pick", open: Self.anna, now: nil) { $0.client = nil }
        XCTAssertEqual(r.bytes, r.before, "nothing to do")
        r.g.client = Client(id: "carol", name: "Carol")
        r.g.save()
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: r.g.sidecarURL)) as? [String: Any])
        XCTAssertNil(r.g.saveProblem, "no false removed notice")
        XCTAssertEqual(client(out)?["id"] as? String, "carol", "his pick is written")
        XCTAssertEqual(r.g.client?.id, "carol", "and still shown")
    }

    func testAPickWithNoClientEitherSideIsWrittenWhole() throws {
        let r = try cell("Pick none", open: nil, now: nil) { $0.client = Client(id: "carol", name: "Carol") }
        XCTAssertEqual(client(r.after)?["id"] as? String, "carol")
    }

    func testAnIDLessClientRenamedThenEditedIsStillPatched() throws {
        let r = try cell("N renamed", open: #"{"name":"Alice","zz":1}"#, now: #"{"name":"Alice","zz":1}"#) { g in
            g.editClient(Client(id: g.client!.id, name: "Alicia"))
        }
        XCTAssertEqual(client(r.after)?["name"] as? String, "Alicia")
        try sidecar(#"{"name":"Alicia","zz":1,"notes":"Theirs"}"#).write(to: r.g.sidecarURL)
        editEmail(r.g)
        r.g.save()
        let out = try XCTUnwrap(client(XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: r.g.sidecarURL)) as? [String: Any])))
        XCTAssertEqual(out["email"] as? String, "new@example.com")
        XCTAssertEqual(out["zz"] as? Int, 1, "the unknown key survives")
        XCTAssertEqual(out["notes"] as? String, "Theirs", "the other Mac's key survives")
        XCTAssertNil(out["id"], "no id is made up from the name")
    }

    // MARK: After a refusal

    func testAnAdoptedPlainNameClientCanBeEditedAfterwards() throws {
        let r = try cell("Adopted then edited", open: Self.anna, now: #""Bob Plain""#, act: editEmail)
        XCTAssertEqual(r.g.saveProblem, Gallery.otherClientProblem)
        XCTAssertEqual(r.g.client?.name, "Bob Plain")
        editEmail(r.g)
        r.g.save()
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: r.g.sidecarURL)) as? [String: Any])
        XCTAssertNil(r.g.saveProblem, "the adopted client is the one read now, so his edit of it is no conflict")
        XCTAssertEqual(client(out)?["name"] as? String, "Bob Plain")
        XCTAssertEqual(client(out)?["email"] as? String, "new@example.com")
    }

    func testAClientAdoptedInAFailedSaveIsNotWrittenOverTheirLaterEdit() throws {
        let folder = root.appending(path: "Failed adopt/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: folder.appending(path: "Shoot-01.jpg"))
        // Anna with an email, so a stale client pick would carry a difference into the email key.
        try sidecar(#"{"id":"anna","name":"Anna","email":"anna@old.example"}"#).write(to: folder.appending(path: Gallery.sidecarName))
        let g = Gallery(folder: folder)
        try sidecar(Self.bob).write(to: g.sidecarURL)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        editEmail(g)
        g.setRating(2, for: ["Shoot-01.jpg"])
        g.save()
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(g.client?.id, "bob", "adopted although the write failed")

        // Another Mac edits Bob's email; this Mac's next, unrelated save must not write its older Bob over it.
        try sidecar(#"{"id":"bob","name":"Bob","email":"bob@theirs.example"}"#).write(to: g.sidecarURL)
        g.coverKey = "Shoot-01.jpg"
        g.save()
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: g.sidecarURL)) as? [String: Any])
        XCTAssertEqual(client(out)?["email"] as? String, "bob@theirs.example", "their edit of Bob stands")
        XCTAssertEqual(out["cover"] as? String, "Shoot-01.jpg")
    }
}
