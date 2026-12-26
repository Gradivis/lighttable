//
//  ProfileClusterTests.swift
//  LightTableTests
//
//  S-C: a preset is previewed and applied over the picked profile (never an invented one), and the Profile menu's
//  Favourites and Recent lists. Fake engines and test-local preferences.json files; nothing is deleted.
//

import LightTableKit
import XCTest

final class ProfileClusterTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableProfileCluster/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func catalogue() throws -> ControlCatalogue {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        return try ControlCatalogue.decode(Data(contentsOf: url))
    }

    /// SET1: a preferences.json of the test's own, in its temporary folder.
    private func defaults() -> PreferencesStore {
        PreferencesStore(folder: folder.appending(path: "prefs-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String?] = []
        func add(_ profile: String?) { lock.withLock { all.append(profile) } }
        var profiles: [String?] { lock.withLock { all } }
    }

    private let choices = [ProfileChoice(id: "lc.color", name: "Color", group: "Basic"),
                           ProfileChoice(id: "lc.mono", name: "Monochrome", group: "Basic"),
                           ProfileChoice(id: "lc.vivid", name: "Vivid", group: "Basic")]

    /// A session over a fake raw, whose preset call records the profile it is given. `base` nil: the read fails (unknown).
    @MainActor
    private func session(base: String?, seen: Seen) async throws -> EditSession {
        let raw = folder.appending(path: "IMG-\(UUID().uuidString).CR2")
        try Data("fake raw".utf8).write(to: raw)
        let choices = choices
        let environment = EditSession.Environment(settings: { _, _ in "{}" }, base: { _ in [:] },
                                                  preset: { _, edits, _, _, _ in seen.add(edits.profile); return ["light.contrast": 12] },
                                                  idle: .seconds(600),
                                                  baseProfile: { _ in
                                                      guard let base else { throw RenderEngineError.other("unreadable") }
                                                      return base
                                                  },
                                                  profiles: { choices })
        let opened = try await EditSession.open(raw, catalogue: try catalogue(), environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func preset() -> EditPreset { EditPreset(id: "r", name: "R", group: "G", file: folder.appending(path: "r.json")) }

    // MARK: Presets over a picked profile

    @MainActor
    func testAPresetPreviewAndItsApplyTakeThePickedProfile() async throws {
        let seen = Seen()
        let session = try await session(base: "lc.vivid", seen: seen)
        XCTAssertTrue(session.pickProfile("lc.mono"))
        let arguments = try await session.presetPreviewArguments(preset(), amount: 50)
        XCTAssertEqual(seen.profiles, ["lc.mono"], "the engine is asked over the picked profile")
        XCTAssertEqual(arguments, ["--profile", "lc.mono", "--set", "light.contrast=12"])
        let changed = try await session.applyPreset(preset(), amount: 50)
        XCTAssertTrue(changed)
        XCTAssertEqual(seen.profiles, ["lc.mono", "lc.mono"], "the click's result is over it too")
        XCTAssertEqual(session.edits.profile, "lc.mono", "and the pick stays")
    }

    @MainActor
    func testNoProfileIsSentWhenNoneIsPicked() async throws {
        let seen = Seen()
        let session = try await session(base: "lc.vivid", seen: seen)
        _ = try await session.presetPreviewArguments(preset(), amount: 50)
        XCTAssertEqual(seen.profiles.count, 1)
        XCTAssertNil(seen.profiles[0], "the photo's own profile is left to the engine")
    }

    @MainActor
    func testAnUnknownBaseNeverInventsAProfile() async throws {
        let seen = Seen()
        let session = try await session(base: nil, seen: seen)
        XCTAssertFalse(session.edits.baseProfileKnown)
        XCTAssertFalse(session.pickProfile("lc.mono"), "the picker refuses over an unknown base")
        _ = try await session.presetPreviewArguments(preset(), amount: 50)
        _ = try await session.applyPreset(preset(), amount: 50)
        XCTAssertEqual(seen.profiles.count, 2)
        XCTAssertTrue(seen.profiles.allSatisfy { $0 == nil }, "no profile argument, never lc.color")
    }

    @MainActor
    func testThePreviewCacheKeyIncludesTheProfileAndAPreviewWritesNothing() async throws {
        let seen = Seen()
        let session = try await session(base: "lc.vivid", seen: seen)
        XCTAssertNil(session.previewProfile)
        let before = session.revision
        _ = try await session.presetPreviewArguments(preset(), amount: 50)
        XCTAssertEqual(session.revision, before, "a preview changes nothing")
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(fm.fileExists(atPath: session.original.deletingPathExtension().appendingPathExtension("xmp").path), "and saves nothing")

        let own = EditPresetPreviewCache.Key(original: "a", preset: "r", amount: 100, revision: 3, profile: nil)
        let mono = EditPresetPreviewCache.Key(original: "a", preset: "r", amount: 100, revision: 3, profile: "lc.mono")
        XCTAssertNotEqual(own, mono)
        var cache = EditPresetPreviewCache()
        cache.store(RenderedImage(width: 1, height: 1, stride: 4, rgba: Data([0, 0, 0, 255]), requestID: 0), for: own)
        XCTAssertNil(cache.lookup(mono), "a picture over one profile is never answered for another")
        XCTAssertNotNil(cache.lookup(own))

        XCTAssertTrue(session.pickProfile("lc.mono"))
        XCTAssertEqual(session.previewProfile, "lc.mono")
    }

    // MARK: Favourites

    @MainActor
    func testFavouritesToggleInOrderAndKeepUnknownIds() throws {
        let store = defaults()
        let lists = ProfileShortlists(store: store)
        lists.toggleFavourite("lc.mono")
        lists.toggleFavourite("gone.profile")
        lists.toggleFavourite("lc.color")
        XCTAssertEqual(store.strings(ProfileShortlists.favouritesKey), ["lc.mono", "gone.profile", "lc.color"])
        XCTAssertEqual(lists.favouriteChoices(in: choices).map(\.id), ["lc.mono", "lc.color"], "an id the engine no longer lists is skipped")
        lists.toggleFavourite("lc.mono")
        XCTAssertEqual(store.strings(ProfileShortlists.favouritesKey), ["gone.profile", "lc.color"], "the unknown id is kept on write")
        XCTAssertFalse(lists.isFavourite("lc.mono"))
        XCTAssertEqual(ProfileShortlists(store: store).favourites, ["gone.profile", "lc.color"], "read back")
    }

    @MainActor
    func testAnUnreadableFavouritesValueIsCopiedOnceBeforeItIsOverwritten() throws {
        let store = defaults()
        store.set("not a list", forKey: ProfileShortlists.favouritesKey)
        let lists = ProfileShortlists(store: store)
        XCTAssertEqual(lists.favourites, [])
        lists.toggleFavourite("lc.mono")
        let file = try XCTUnwrap(store.url)
        XCTAssertEqual(JSONFile.read(file)?[ProfileShortlists.favouritesKey + ProfileShortlists.backupSuffix] as? String, "not a list")
        lists.toggleFavourite("lc.color")
        XCTAssertEqual(JSONFile.read(file)?[ProfileShortlists.favouritesKey + ProfileShortlists.backupSuffix] as? String, "not a list",
                       "kept, not copied over again")
        XCTAssertEqual(store.strings(ProfileShortlists.favouritesKey), ["lc.mono", "lc.color"])
    }

    // MARK: Recent

    @MainActor
    func testRecentIsNewestFirstDeDuplicatedAndCappedAtFive() throws {
        let store = defaults()
        let lists = ProfileShortlists(store: store)
        for id in ["a", "b", "c", "d", "e", "f"] { lists.noteApplied(id) }
        XCTAssertEqual(lists.recent, ["f", "e", "d", "c", "b"])
        lists.noteApplied("c")
        XCTAssertEqual(lists.recent, ["c", "f", "e", "d", "b"])
        XCTAssertEqual(store.strings(ProfileShortlists.recentKey), ["c", "f", "e", "d", "b"])
        XCTAssertEqual(lists.recentChoices(in: choices).map(\.id), [], "none of these is listed")
    }

    @MainActor
    func testRecentChangesOnlyWhenAPickIsApplied() async throws {
        let store = defaults()
        let lists = ProfileShortlists(store: store)
        let session = try await session(base: "lc.vivid", seen: Seen())
        XCTAssertTrue(lists.pick("lc.mono", in: session))
        XCTAssertFalse(lists.pick("lc.mono", in: session), "already picked: nothing applied")
        XCTAssertFalse(lists.pick("", in: session), "refused")
        XCTAssertEqual(lists.recent, ["lc.mono"])
        let unknown = try await self.session(base: nil, seen: Seen())
        XCTAssertFalse(lists.pick("lc.color", in: unknown), "refused over an unknown base")
        XCTAssertEqual(lists.recent, ["lc.mono"])
        XCTAssertNil(store.object(forKey: ProfileShortlists.favouritesKey), "recent never touches the favourites key")
    }

    @MainActor
    func testBothSectionsAreEmptyUntilSomethingIsStored() throws {
        let lists = ProfileShortlists(store: defaults())
        XCTAssertTrue(lists.favouriteChoices(in: choices).isEmpty)
        XCTAssertTrue(lists.recentChoices(in: choices).isEmpty)
        lists.noteApplied("lc.mono")
        XCTAssertEqual(lists.recentChoices(in: choices).map(\.id), ["lc.mono"])
        XCTAssertTrue(lists.favouriteChoices(in: choices).isEmpty)
    }
}
