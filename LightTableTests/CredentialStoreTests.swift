//
//  CredentialStoreTests.swift
//  LightTableTests
//
//  PINs and links in the Keychain: the move from credentials.json, on a throwaway Keychain service of the tests'
//  own (never LightTable's), and revisions and kept hashes, with keys in memory.
//

import XCTest

final class CredentialStoreTests: XCTestCase {
    private var root: URL!
    /// A Keychain service of the tests' own, never LightTable's, removed after each test.
    private var service: String!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableCredentialTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        service = "com.hyperhumans.lighttable.tests.\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        CredentialStore(keys: .keychain(service: service), legacyFile: nil).removeAll()
        _ = APIKeyStore.save("", account: "probe", service: service)
        XCTAssertEqual(APIKeyStore.read(account: CredentialStore.account, service: service), .success(nil), "the test's Keychain item is gone")
        try? FileManager.default.removeItem(at: root)
    }

    private var legacy: URL { root.appending(path: "credentials.json") }

    func testTheOldFileMovesIntoTheKeychainAndIsRemoved() throws {
        XCTAssertNotEqual(service, APIKeyStore.service)
        let folder = root.appending(path: "Finals")
        try Data(#"{"\#(folder.path)":{"master":"111111","profiles":{"anna":{"pin":"222222","link":"abc"}}}}"#.utf8).write(to: legacy)

        let store = CredentialStore(keys: .keychain(service: service), legacyFile: legacy)
        let secrets = store.secrets(for: folder)
        XCTAssertNil(store.failure, "the test Keychain service could not be used")
        XCTAssertEqual(secrets.master?.pin, "111111")
        XCTAssertEqual(secrets.profiles["anna"], CredentialStore.Entry(pin: "222222", link: "abc"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path), "removed once the Keychain holds it")

        let reopened = CredentialStore(keys: .keychain(service: service), legacyFile: legacy)
        XCTAssertEqual(reopened.secrets(for: folder), secrets, "read back from the Keychain alone")
    }

    func testARefusingKeychainKeepsTheFile() throws {
        try Data(#"{"/x":{"master":"111111","profiles":{}}}"#.utf8).write(to: legacy)
        let refusing = KeyStore(read: { _ in .failure(APIKeyStore.Failure(status: -25293)) }, save: { _, _ in .failure(APIKeyStore.Failure(status: -25293)) })
        let store = CredentialStore(keys: refusing, legacyFile: legacy)
        XCTAssertEqual(store.secrets(for: URL(fileURLWithPath: "/x")).master?.pin, "111111", "still read from the file")
        XCTAssertNotNil(store.failure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testRevisionsBumpOnlyOnChangeAndHashesAreKept() throws {
        let (keys, contents) = KeyStore.memory()
        let store = CredentialStore(keys: keys, legacyFile: nil)
        let folder = URL(fileURLWithPath: "/g")
        store.store(master: "1", profiles: [("anna", "2", "t")], for: folder)
        var hashed = 0
        let hasher: (String) throws -> String = { hashed += 1; return "hash-of-\($0)" }
        XCTAssertEqual(try store.pinHash(for: folder, profile: "anna", hasher: hasher), "hash-of-2")
        XCTAssertEqual(try store.pinHash(for: folder, profile: "anna", hasher: hasher), "hash-of-2")
        XCTAssertEqual(hashed, 1, "made once")
        let saved = contents()[CredentialStore.account]
        store.store(master: "1", profiles: [("anna", "2", "t")], for: folder)
        XCTAssertEqual(contents()[CredentialStore.account], saved, "an unchanged save writes nothing")
        store.store(master: "1", profiles: [("anna", "5", "t")], for: folder)
        XCTAssertEqual(store.secrets(for: folder).profiles["anna"]?.rev, 2)
        XCTAssertNil(store.secrets(for: folder).profiles["anna"]?.pinHash, "a new PIN needs a new hash")
        XCTAssertEqual(store.secrets(for: folder).master?.rev, 1)
    }

    // MARK: Alpha 8

    func testSavingReplacesInPlaceAndEmptyRemoves() {
        XCTAssertNoThrow(try APIKeyStore.save("first", account: "probe", service: service).get())
        XCTAssertNoThrow(try APIKeyStore.save("second", account: "probe", service: service).get(), "updated, not deleted and re-added")
        XCTAssertEqual(APIKeyStore.read(account: "probe", service: service), .success("second"))
        XCTAssertNoThrow(try APIKeyStore.save("", account: "probe", service: service).get())
        XCTAssertEqual(APIKeyStore.read(account: "probe", service: service), .success(nil))
    }

    func testAnUnreadableItemIsNeverOverwritten() {
        let (keys, contents) = KeyStore.memory([CredentialStore.account: "{not json"])
        let store = CredentialStore(keys: keys, legacyFile: nil)
        store.store(master: "1", profiles: [("anna", "2", "t")], for: URL(fileURLWithPath: "/g"))
        XCTAssertEqual(store.failure, .unreadable)
        XCTAssertEqual(contents()[CredentialStore.account], "{not json", "the raw item is kept exactly")
        XCTAssertEqual(store.secrets(for: URL(fileURLWithPath: "/g")).profiles["anna"]?.pin, "2", "the session still works in memory")
    }

    func testEntriesMissingFieldsStillRead() throws {
        let json = #"{"/g":{"profiles":{"anna":{"pin":"2"}},"master":{"pin":"1","rev":4,"future":true}}}"#
        let (keys, _) = KeyStore.memory([CredentialStore.account: json])
        let store = CredentialStore(keys: keys, legacyFile: nil)
        let secrets = store.secrets(for: URL(fileURLWithPath: "/g"))
        XCTAssertNil(store.failure)
        XCTAssertEqual(secrets.profiles["anna"], CredentialStore.Entry(pin: "2"))
        XCTAssertEqual(secrets.master?.rev, 4)
    }

    func testARemovedProfileNeverReusesARevision() {
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        let g = URL(fileURLWithPath: "/g")
        store.store(master: "1", profiles: [("anna", "2", "")], for: g)
        store.store(master: "1", profiles: [("anna", "3", "")], for: g)
        XCTAssertEqual(store.secrets(for: g).profiles["anna"]?.rev, 2)
        store.store(master: "1", profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).retired["anna"], 2)
        store.store(master: "1", profiles: [("anna", "2", "")], for: g)
        XCTAssertEqual(store.secrets(for: g).profiles["anna"]?.rev, 3, "an old session at revision 1 or 2 no longer matches")
        store.store(master: "1", profiles: [], for: g)
        store.store(master: "1", profiles: [("anna", "2", "")], for: g)
        XCTAssertEqual(store.secrets(for: g).profiles["anna"]?.rev, 4)
    }

    // MARK: Alpha 12

    func testClosingTheGalleryBumpsTheMasterRevisionAndNeverReusesOne() throws {
        let (keys, contents) = KeyStore.memory()
        let store = CredentialStore(keys: keys, legacyFile: nil)
        let g = URL(fileURLWithPath: "/g")
        store.store(master: "1", masterOpen: true, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 1)
        XCTAssertEqual(try store.pinHash(for: g, profile: nil) { "hash-of-\($0)" }, "hash-of-1")
        let saved = contents()[CredentialStore.account]
        store.store(master: "1", masterOpen: true, profiles: [], for: g)
        XCTAssertEqual(contents()[CredentialStore.account], saved, "still open: nothing written")

        store.store(master: "1", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 2, "closing ends every older master session")
        XCTAssertEqual(store.secrets(for: g).master?.pinHash, "hash-of-1", "the PIN is the same, so its hash is kept")
        store.store(master: "1", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 2, "staying closed bumps nothing")
        store.store(master: "1", masterOpen: true, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 2, "opening needs no bump")
        store.store(master: "9", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 3, "a new PIN while closing is one bump, never a reused number")
        store.store(master: "9", masterOpen: true, profiles: [], for: g)
        store.store(master: "9", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 4)
    }

    func testAnOpenGalleryWithNoMasterPINStillHasARevisionToBump() {
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        let g = URL(fileURLWithPath: "/g")
        store.store(master: "", profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 1, "since alpha 13 the master always has an entry")
        store.store(master: "", masterOpen: true, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 1)
        store.store(master: "", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 2)
    }

    func testAnEntryFromBeforeAlphaTwelveCountsAsPossiblyOpenWhenClosed() {
        let json = #"{"/g":{"master":{"pin":"1","rev":4}}}"#
        let store = CredentialStore(keys: KeyStore.memory([CredentialStore.account: json]).store, legacyFile: nil)
        let g = URL(fileURLWithPath: "/g")
        store.store(master: "1", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 5, "whether it was open is not known, so it is bumped: that only ends sessions")
        XCTAssertEqual(store.secrets(for: g).master?.open, false)
        store.store(master: "1", masterOpen: false, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 5, "once known to be closed, no more bumps")

        let open = CredentialStore(keys: KeyStore.memory([CredentialStore.account: json]).store, legacyFile: nil)
        open.store(master: "1", masterOpen: true, profiles: [], for: g)
        XCTAssertEqual(open.secrets(for: g).master?.rev, 4, "still open: nothing to end")
    }

    func testANewMasterEntryStartsAboveTheLastPublishedRevision() {
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        let g = URL(fileURLWithPath: "/g")
        store.store(master: "1", masterPublished: 6, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 7, "a Keychain item lost or another Mac: never back to an old number")
        store.store(master: "1", masterPublished: 9, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 10, "an entry behind what was published jumps past it")
        store.store(master: "1", masterPublished: 10, profiles: [], for: g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 10, "level with what was published: unchanged")
    }
}
