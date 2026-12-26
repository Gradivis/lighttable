//
//  PhotoBombTests.swift
//  LightTableTests
//
//  Send to PhotoBomb, against throwaway Finals folders in the temporary directory and a stand-in opener, so the real
//  NSWorkspace is never asked and no app opens: the originals go in the gallery's order, rejected photos are left out
//  and counted, a client gallery with documents not signed asks first, the user's own galleries never ask, nothing is
//  sent while PhotoBomb is missing, and the Finals folder is left exactly as it was.
//

import XCTest

@MainActor
final class PhotoBombTests: XCTestCase {
    private var root: URL!

    private final class StubOpener: PhotoBombOpener {
        var app: URL? = URL(fileURLWithPath: "/Applications/PhotoBomb.app")
        var failure: Error?
        private(set) var opened: [[URL]] = []

        func appURL() -> URL? { app }

        func open(_ files: [URL], with app: URL) async throws {
            if let failure { throw failure }
            opened.append(files)
        }
    }

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A Finals folder with three photos (b.jpg rejected) and a sidecar putting c.jpg first.
    private func gallery(type: String, client: [String: Any]? = nil) throws -> Gallery {
        let folder = root.appending(path: "Finals")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data([0xFF, 0xD8, 0xFF]).write(to: folder.appending(path: name)) }
        var sidecar: [String: Any] = ["name": "Sintra", "type": type, "order": ["c.jpg", "a.jpg", "b.jpg"],
                                      "photos": ["b.jpg": ["flag": "reject"], "a.jpg": ["rating": 4]]]
        sidecar["client"] = client
        try JSONSerialization.data(withJSONObject: sidecar).write(to: folder.appending(path: Gallery.sidecarName))
        return Gallery(folder: folder)
    }

    private func listing(_ folder: URL) throws -> [String: Date] {
        let fm = FileManager.default
        return try Dictionary(uniqueKeysWithValues: fm.subpathsOfDirectory(atPath: folder.path).map { path in
            (path, try XCTUnwrap(fm.attributesOfItem(atPath: folder.appending(path: path).path)[.modificationDate] as? Date))
        })
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    func testPlanSendsOriginalsInGalleryOrderAndLeavesRejectedOut() throws {
        let gallery = try gallery(type: "portfolio")
        XCTAssertEqual(gallery.photos.map(\.id), ["c.jpg", "a.jpg", "b.jpg"])
        let plan = PhotoBomb.plan(["a.jpg", "b.jpg", "c.jpg"], photos: gallery.photos, marks: gallery.marks,
                                  clientGallery: false, requirements: [])
        XCTAssertEqual(plan.files.map { $0.resolvingSymlinksInPath() },
                       ["c.jpg", "a.jpg"].map { gallery.folder.appending(path: $0).resolvingSymlinksInPath() },
                       "the originals in the Finals folder, not copies or web variants")
        XCTAssertEqual(plan.rejected, 1)
        XCTAssertEqual(PhotoBomb.leftOut(plan.rejected), "1 rejected photo was left out.")
        XCTAssertEqual(PhotoBomb.leftOut(3), "3 rejected photos were left out.")
        XCTAssertNil(PhotoBomb.leftOut(0))
    }

    func testOwnGallerySendsWithoutAskingAndTouchesNothing() async throws {
        let gallery = try gallery(type: "portfolio")
        let before = try listing(gallery.folder)
        let opener = StubOpener()
        let sender = PhotoBombSender(opener: opener)
        let unsigned = Requirements.checklist(requires: ["release"], documents: [], galleryCode: gallery.proofCode)

        await sender.request(["a.jpg", "b.jpg"], in: gallery, requirements: unsigned)
        XCTAssertNil(sender.pending, "the user's own gallery never asks")
        XCTAssertEqual(opener.opened.map(names), [["a.jpg"]])
        XCTAssertEqual(sender.notice, "1 rejected photo was left out.")
        gallery.flush()
        XCTAssertEqual(try listing(gallery.folder), before, "nothing in the Finals folder is added, moved or changed")
    }

    func testClientGalleryWithUnsignedDocumentsAsksFirst() async throws {
        let gallery = try gallery(type: "client", client: ["id": "anna", "name": "Anna"])
        XCTAssertTrue(PhotoBomb.isClientGallery(gallery))
        let required = PhotoBomb.required(["contract"])
        XCTAssertEqual(required, ["release", "contract"], "the photo release is always checked")
        let items = Requirements.checklist(requires: required,
                                           documents: [ClientDocument(type: .contract, title: "Contract", status: .sent)],
                                           galleryCode: gallery.proofCode)
        let opener = StubOpener()
        let sender = PhotoBombSender(opener: opener)

        await sender.request(["a.jpg", "b.jpg"], in: gallery, requirements: items)
        XCTAssertTrue(opener.opened.isEmpty)
        XCTAssertEqual(sender.question, """
            This client gallery's documents are not all signed:
            Photo release is missing.
            Contract was sent but isn't signed yet.
            1 rejected photo was left out.
            """)
        sender.cancel()
        XCTAssertNil(sender.pending)
        XCTAssertTrue(opener.opened.isEmpty, "Cancel sends nothing")

        await sender.request(["a.jpg", "b.jpg"], in: gallery, requirements: items)
        await sender.sendAnyway()
        XCTAssertEqual(opener.opened.map(names), [["a.jpg"]])
        XCTAssertNil(sender.notice, "what was left out was already said in the question")
    }

    func testClientGalleryWithEverythingSignedSendsWithoutAsking() async throws {
        let gallery = try gallery(type: "client", client: ["id": "anna", "name": "Anna"])
        let items = Requirements.checklist(requires: PhotoBomb.required([]),
                                           documents: [ClientDocument(type: .release, title: "Release", status: .signed)],
                                           galleryCode: gallery.proofCode)
        let opener = StubOpener()
        let sender = PhotoBombSender(opener: opener)
        await sender.request(["c.jpg"], in: gallery, requirements: items)
        XCTAssertNil(sender.pending)
        XCTAssertEqual(opener.opened.map(names), [["c.jpg"]])
        XCTAssertNil(sender.notice)
    }

    func testNothingIsSentWithoutPhotoBombOrWithOnlyRejectedPhotos() async throws {
        let gallery = try gallery(type: "portfolio")
        let opener = StubOpener()
        opener.app = nil
        let sender = PhotoBombSender(opener: opener)
        XCTAssertEqual(sender.unavailable(["a.jpg"], in: gallery), "PhotoBomb is not installed")
        await sender.request(["a.jpg"], in: gallery, requirements: [])
        XCTAssertTrue(opener.opened.isEmpty)

        opener.app = URL(fileURLWithPath: "/Applications/PhotoBomb.app")
        sender.refresh()
        XCTAssertNil(sender.unavailable(["a.jpg"], in: gallery))
        XCTAssertEqual(sender.unavailable(["b.jpg"], in: gallery), "Rejected photos are not sent to PhotoBomb")
        XCTAssertEqual(sender.unavailable([String](), in: gallery), "Select photos to send to PhotoBomb")
        await sender.request(["b.jpg"], in: gallery, requirements: [])
        XCTAssertTrue(opener.opened.isEmpty)
    }

    func testAFailedOpenIsReported() async throws {
        let gallery = try gallery(type: "press")
        let opener = StubOpener()
        opener.failure = PublishFailure(message: "The app is damaged.")
        let sender = PhotoBombSender(opener: opener)
        await sender.request(["c.jpg"], in: gallery, requirements: [])
        XCTAssertEqual(sender.notice, "PhotoBomb could not open the photos: The app is damaged.")
    }
}
