//
//  ProfilePickerTests.swift
//  LightTableTests
//
//  The Profile drop-down: the profile id is string state beside the numeric edits.
//  Fake CLI runners for the CLI path; the linked-in engine on a scratch copy of the approved CR2 for the embedded path
//  and the sidecar round trip (skipped where the sample is missing). Sidecars are the repo's real-format fixture,
//  written into a unique temporary folder. Nothing is deleted.
//

import LightTableKit
import XCTest

final class ProfilePickerTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableProfilePicker/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func catalogue() throws -> ControlCatalogue {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        return try ControlCatalogue.decode(Data(contentsOf: url))
    }

    /// The fixture sidecar as LightCraft writes it, with the photo's own profile changed.
    private func sidecarText(profile: String = "lc.film.warm-print", amount: String = "60.0") -> String {
        LightCraftSidecarFixture.edited.replacingOccurrences(of: #""profile":{"id":"lc.color","amount":100.0}"#,
                                                             with: #""profile":{"id":"\#(profile)","amount":\#(amount)}"#)
    }

    private func copySample(sidecar: String?) throws -> URL {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        let raw = folder.appending(path: "IMG.CR2")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        if let sidecar { try Data(sidecar.utf8).write(to: folder.appending(path: "IMG.xmp")) }
        return raw
    }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: folder.appending(path: "config-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    private func lcSettings(_ sidecar: URL) throws -> [String: Any] {
        let text = try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    // MARK: State, undo, keys (no engine)

    @MainActor
    func testAPickIsOneUndoStepAndTheRenderAndSaveKeysDifferByProfile() async throws {
        let catalogue = try catalogue()
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        let environment = EditSession.Environment(settings: { _, _ in "{}" }, base: { _ in [:] }, idle: .seconds(600),
                                                  baseProfile: { _ in "lc.film.warm-print" },
                                                  profiles: { [ProfileChoice(id: "lc.color", name: "Color", group: "Basic"),
                                                               ProfileChoice(id: "lc.mono", name: "Monochrome", group: "Basic")] })
        let sessionOpened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(sessionOpened)
        XCTAssertEqual(session.edits.profile, "lc.film.warm-print", "an existing profile shows as selected")
        XCTAssertEqual(session.profiles.count, 2)
        XCTAssertEqual(session.renderArguments, [], "nothing picked: the arguments are what they were")
        XCTAssertFalse(session.hasUnsavedEdits)

        let before = session.revision
        XCTAssertTrue(session.pickProfile("lc.mono"))
        XCTAssertGreaterThan(session.revision, before, "a pick bumps the revision, so the preset preview cache and the loupe's picture are redone")
        XCTAssertEqual(session.renderArguments, ["--profile", "lc.mono"])
        XCTAssertTrue(session.hasUnsavedEdits)
        let mono = EditRenderQueue.Job.of(session, drafts: false)
        XCTAssertTrue(session.pickProfile("lc.color"))
        XCTAssertNotEqual(EditRenderQueue.Job.of(session, drafts: false), mono, "the edit render queue's job differs by profile id")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.profile, "lc.mono")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.profile, "lc.film.warm-print")
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.edits.profile, "lc.mono")

        // Amount behaves as today: a gesture on it is one step of its own, over the pick.
        let amount = try XCTUnwrap(catalogue["profile.amount"])
        session.edit(gesture: amount.id) { $0.set(amount, to: 30) }
        session.edit(gesture: amount.id) { $0.set(amount, to: 40) }
        session.endGesture()
        XCTAssertEqual(session.renderArguments, ["--profile", "lc.mono", "--set", "profile.amount=40"])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.renderArguments, ["--profile", "lc.mono"], "one undo takes the whole Amount drag, not the pick")
    }

    // MARK: The CLI path

    func testTheCLIGetsTheProfileAsASettingsFileMergedBeforeTheSetValues() async throws {
        let raw = folder.appending(path: "IMG.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let engine = CLIRenderEngine(cli: "/fake/lightcraft-cli", runner: FakeCLI().runner, temporary: folder)
        let photo = try await engine.open(raw)
        try await engine.setEdits(["--profile", "lc.mono", "--set", "light.exposure=0.50"], of: photo)
        let file = folder.appending(path: "settings.json")
        let arguments = try await engine.extraArguments(for: photo, settingsFile: file)
        XCTAssertEqual(arguments, ["--set", "light.exposure=0.50", "--settings", file.path], "no --profile: render has no such option")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual((object["profile"] as? [String: Any])?["id"] as? String, "lc.mono")

        // Merged with partial settings already held for the photo.
        try await engine.setSettings(#"{"light":{"contrast":10},"profile":{"amount":50}}"#, of: photo)
        _ = try await engine.extraArguments(for: photo, settingsFile: file)
        let merged = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual((merged["profile"] as? [String: Any])?["id"] as? String, "lc.mono")
        XCTAssertEqual((merged["profile"] as? [String: Any])?["amount"] as? Int, 50)
        XCTAssertEqual((merged["light"] as? [String: Any])?["contrast"] as? Int, 10)

        // No pick, no settings: nothing extra.
        try await engine.setSettings("{}", of: photo)
        try await engine.setEdits(["--set", "light.exposure=0.50"], of: photo)
        let plain = try await engine.extraArguments(for: photo, settingsFile: file)
        XCTAssertEqual(plain, ["--set", "light.exposure=0.50"])
    }

    func testTheCLIBridgeSetsTheProfileBeforeTheNumericSetsAndReadsTheEnginesOwnLists() async throws {
        let catalogue = try catalogue()
        final class Calls: @unchecked Sendable {
            let lock = NSLock()
            var all: [[String]] = []
            func add(_ arguments: [String]) { lock.withLock { all.append(arguments) } }
        }
        let calls = Calls()
        let runner: LightCraft.Runner = { _, arguments in
            calls.add(arguments)
            if arguments.contains("profiles.list") {
                return .init(status: 0, stdout: #"{"command":"profiles.list","ok":true,"result":[{"id":"lc.color","name":"Color","group":"Basic"},{"id":"lc.mono","name":"Monochrome","group":"Basic"}]}"# + "\n")
            }
            return .init(status: 0, stdout: #"{"command":"develop.get","ok":true,"result":{"profile":{"id":"lc.film.warm-print","amount":60.0}}}"# + "\n")
        }
        let bridge = EditCLIBridge(cli: "/fake/lightcraft-cli", runner: runner)
        let raw = folder.appending(path: "IMG.CR3")

        _ = try await bridge.settings(of: raw, overrides: ["light.exposure": 0.5, "profile.amount": 40], profile: "lc.mono", catalogue: catalogue)
        let sent = try XCTUnwrap(calls.all.last)
        let profileAt = try XCTUnwrap(sent.firstIndex(of: "develop.profile"))
        XCTAssertEqual(sent[profileAt + 1], "id=lc.mono")
        XCTAssertLessThan(profileAt, try XCTUnwrap(sent.firstIndex(of: "develop.set")), "profile before the numeric sets")
        XCTAssertEqual(sent.last, "develop.get")

        _ = try await bridge.settings(of: raw, overrides: ["light.exposure": 0.5], catalogue: catalogue)
        XCTAssertFalse(try XCTUnwrap(calls.all.last).contains("develop.profile"), "no pick, the call it always was")

        let base = try await bridge.baseProfile(of: raw)
        XCTAssertEqual(base, "lc.film.warm-print")
        let list = try await bridge.profiles()
        XCTAssertEqual(list.map(\.id), ["lc.color", "lc.mono"])
    }

    /// A minimal DNG camera profile (`IIRC`, IFD 0: UniqueCameraModel, ColorMatrix1 identity, illuminant D65,
    /// ProfileName), built here so no profile file is committed or read from the Mac.
    private func dcp(name: String, camera: String = "LightTable Test Camera") -> Data {
        var out = Data()
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        let model = Array(camera.utf8) + [0], profile = Array(name.utf8) + [0]
        var matrix = Data()
        for i in 0..<9 {
            for v: Int32 in [i % 4 == 0 ? 1 : 0, 1] { withUnsafeBytes(of: v.littleEndian) { matrix.append(contentsOf: $0) } }
        }
        let data = 8 + 2 + 4 * 12 + 4
        out.append(contentsOf: Array("IIRC".utf8)); u32(8); u16(4)
        u16(50708); u16(2); u32(UInt32(model.count)); u32(UInt32(data))
        u16(50721); u16(10); u32(9); u32(UInt32(data + model.count))
        u16(50778); u16(3); u32(1); u16(21); u16(0)
        u16(50936); u16(2); u32(UInt32(profile.count)); u32(UInt32(data + model.count + matrix.count))
        u32(0)
        out.append(contentsOf: model); out.append(matrix); out.append(contentsOf: profile)
        return out
    }

    func testCameraProfilesInLightTablesOwnFolderAreListedInTheirOwnGroupByNameOnly() async throws {
        let config = folder.appending(path: "config-\(UUID().uuidString)", directoryHint: .isDirectory)
        let profiles = EmbeddedRenderEngine.cameraProfileFolder(in: config)
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        try dcp(name: "Studio Body").write(to: profiles.appending(path: "Body.dcp"))
        try Data("IIRC damaged".utf8).write(to: profiles.appending(path: "Broken.dcp"))
        let started = try EmbeddedRenderEngine(configFolder: config)
        await started.importCameraProfiles()
        let list = try await started.profiles()

        XCTAssertEqual(list.first?.id, "lc.color", "the engine's own profiles come first")
        let camera = try XCTUnwrap(ProfileChoice.grouped(list).first { $0.group == "Camera Profiles" }?.choices)
        XCTAssertEqual(camera.map(\.name), ["Studio Body (LightTable Test Camera)"], "the damaged file is not offered")
        XCTAssertTrue(camera.allSatisfy { $0.id.hasPrefix("dcp:") })
        XCTAssertFalse(list.contains { $0.id.contains(folder.path) || $0.name.contains(folder.path) }, "no paths")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: profiles.path).sorted(), ["Body.dcp", "Broken.dcp"], "nothing written")

        let none = try await engine().profiles()
        XCTAssertFalse(none.contains { $0.group == "Camera Profiles" }, "no folder: no camera profiles")
    }

    func testTheEngineStartsAndListsWithoutWaitingForASlowCameraProfileFolder() async throws {
        let config = folder.appending(path: "config-\(UUID().uuidString)", directoryHint: .isDirectory)
        // The engine's own folder (F1: the only one it reads), handed over late.
        let profiles = EmbeddedRenderEngine.cameraProfileFolder(in: config)
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        try dcp(name: "Slow Body").write(to: profiles.appending(path: "Slow.dcp"))
        let clock = ContinuousClock(), begun = clock.now
        let started = try EmbeddedRenderEngine(configFolder: config)
        let importing = Task {
            await started.importCameraProfiles(from: {
                try? await Task.sleep(for: .seconds(6))
                return [profiles]
            })
        }
        let early = try await started.profiles()
        XCTAssertLessThan(clock.now - begun, .seconds(4), "neither the start nor the menu waits for the folder")
        XCTAssertFalse(early.contains { $0.group == "Camera Profiles" }, "not arrived yet")
        await importing.value
        let late = try await started.profiles()
        XCTAssertEqual(late.filter { $0.group == "Camera Profiles" }.map(\.name), ["Slow Body (LightTable Test Camera)"], "listed once it arrives")
    }

    /// F1: the engine reads camera profiles only from its own folder; another absolute folder is refused, nothing read.
    func testACameraProfileFolderOtherThanTheEnginesOwnIsRefused() async throws {
        let other = folder.appending(path: "other-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try dcp(name: "Elsewhere").write(to: other.appending(path: "Elsewhere.dcp"))
        let started = try engine()
        await started.importCameraProfiles(from: { [other] })
        let list = try await started.profiles()
        XCTAssertFalse(list.contains { $0.group == "Camera Profiles" }, "nothing read from another folder")
    }

    /// F2: while the startup read of the camera profiles is held back, an export of a photo whose sidecar names a `dcp:`
    /// profile waits for it (never renders without it), and goes ahead once the profile has arrived.
    func testAnExportOfACameraProfilePhotoWaitsForTheStartupImport() async throws {
        // Two engines, each with the same file in its own folder (F1: the only one each reads), so the id is the same.
        let referenceConfig = folder.appending(path: "config-\(UUID().uuidString)", directoryHint: .isDirectory)
        let config = folder.appending(path: "config-\(UUID().uuidString)", directoryHint: .isDirectory)
        let profiles = EmbeddedRenderEngine.cameraProfileFolder(in: config)
        for own in [EmbeddedRenderEngine.cameraProfileFolder(in: referenceConfig), profiles] {
            try fm.createDirectory(at: own, withIntermediateDirectories: true)
            try dcp(name: "Held Body").write(to: own.appending(path: "Held.dcp"))
        }
        let reference = try EmbeddedRenderEngine(configFolder: referenceConfig)
        await reference.importCameraProfiles()
        let listed = try await reference.profiles()
        let id = try XCTUnwrap(listed.first { $0.group == "Camera Profiles" }?.id)
        XCTAssertTrue(id.hasPrefix("dcp:"))
        let raw = try copySample(sidecar: sidecarText(profile: id, amount: "100.0"))
        // Finals in a root of their own: the engine refuses to write into a folder tree that holds the originals.
        let finals = fm.testTemporaryDirectory.appending(path: "LightTableProfilePickerFinals/\(UUID().uuidString)/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)

        let (gate, opener) = AsyncStream<Void>.makeStream()
        let order = OrderLog()
        let started = try EmbeddedRenderEngine(configFolder: config)
        started.importCameraProfilesBeforeOpening(from: {
            for await _ in gate { break }
            await order.add("imported")
            return [profiles]
        })
        let export = Task {
            let reply = try await started.export(raw, to: finals.appending(path: "IMG.jpg"), settings: ExportSettings(), protect: [])
            await order.add("exported")
            return reply
        }
        try await Task.sleep(for: .seconds(2))
        let early = await order.entries
        XCTAssertEqual(early, [], "the export waits while the camera profiles are held back")
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "IMG.jpg").path), "nothing written without the profile")
        opener.yield()
        let reply = try await export.value
        XCTAssertNotNil(reply.written, "\(reply.kind ?? "") \(reply.error ?? "")")
        let entries = await order.entries
        XCTAssertEqual(entries, ["imported", "exported"], "the profile arrived first")
        let late = try await started.profiles()
        XCTAssertTrue(late.contains { $0.id == id }, "the same id, now listed")
    }

    func testTwoCameraProfilesOfOneNameShowTheirCameraModels() async throws {
        let config = folder.appending(path: "config-\(UUID().uuidString)", directoryHint: .isDirectory)
        let profiles = EmbeddedRenderEngine.cameraProfileFolder(in: config)
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        try dcp(name: "Adobe Standard", camera: "Body One").write(to: profiles.appending(path: "A.dcp"))
        try dcp(name: "Adobe Standard", camera: "Body Two").write(to: profiles.appending(path: "B.dcp"))
        let started = try EmbeddedRenderEngine(configFolder: config)
        await started.importCameraProfiles()
        let list = try await started.profiles()
        let camera = list.filter { $0.group == "Camera Profiles" }
        XCTAssertEqual(camera.map(\.name).sorted(), ["Adobe Standard (Body One)", "Adobe Standard (Body Two)"])
        XCTAssertEqual(Set(camera.map(\.id)).count, 2, "two ids, so Favourites and Recent keep them apart")
    }

    // MARK: The embedded path and the sidecar round trip

    func testTheEmbeddedEngineAppliesTheProfileBeforeTheNumericSetsAndRefusesAnUnknownOne() async throws {
        let raw = try copySample(sidecar: sidecarText(profile: "lc.color", amount: "100.0"))
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        XCTAssertEqual(EmbeddedRenderEngine.profile(["--profile", "lc.vivid", "--set", "profile.amount=50"]), "lc.vivid")
        XCTAssertNil(EmbeddedRenderEngine.profile(["--set", "profile.amount=50"]))
        XCTAssertEqual(EmbeddedRenderEngine.values(["--profile", "lc.vivid", "--set", "profile.amount=50"]), ["profile.amount": 50])

        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        let json = try await environment.settings(raw, .init(overrides: ["profile.amount": 50], profile: "lc.vivid"))
        let settings = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((settings["profile"] as? [String: Any])?["id"] as? String, "lc.vivid")
        XCTAssertEqual((settings["profile"] as? [String: Any])?["amount"] as? Double, 50, "the Amount edit lands on the picked profile")

        let photo = try await engine.open(raw)
        try await engine.setEdits(["--profile", "lc.mono"], of: photo)
        let mono = try await engine.render(RenderRequest(photo: photo, width: 256, height: 256, requestID: 1), priority: .editor)
        try await engine.setEdits([], of: photo)
        let color = try await engine.render(RenderRequest(photo: photo, width: 256, height: 256, requestID: 2), priority: .editor)
        XCTAssertNotEqual(mono.rgba, color.rgba, "another profile, another picture")
        try await engine.setEdits(["--profile", "lc.nonsense"], of: photo)
        do {
            _ = try await engine.render(RenderRequest(photo: photo, width: 256, height: 256, requestID: 3), priority: .editor)
            XCTFail("an unknown profile id is refused")
        } catch {}
    }

    @MainActor
    func testARealFormatSidecarLoadsUnchangedAPickSavesAndReloads() async throws {
        let raw = try copySample(sidecar: sidecarText())
        let sidecar = folder.appending(path: "IMG.xmp")
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let before = try lcSettings(sidecar)

        let firstOpened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let first = try XCTUnwrap(firstOpened)
        XCTAssertEqual(first.edits.profile, "lc.film.warm-print", "the photo's own profile is selected")
        XCTAssertEqual(first.edits.base["profile.amount"], 60)
        XCTAssertEqual(first.edits.base["light.exposure"], -0.3)
        XCTAssertEqual(first.edits.base["light.contrast"], 22)
        XCTAssertTrue(first.edits.isEmpty)
        XCTAssertTrue(first.profiles.contains { $0.id == "lc.mono" && $0.group == "Basic" }, "the engine's own list and groups")
        let baseBefore = first.edits.base
        await first.flush()
        XCTAssertEqual(try lcSettings(sidecar) as NSDictionary, before as NSDictionary, "an untouched photo is not rewritten")

        XCTAssertTrue(first.pickProfile("lc.mono"))
        await first.flush()
        XCTAssertEqual(first.saving, .saved)
        let after = try lcSettings(sidecar)
        XCTAssertEqual((after["profile"] as? [String: Any])?["id"] as? String, "lc.mono")
        XCTAssertEqual((after["profile"] as? [String: Any])?["amount"] as? Double, 60, "Amount stays as it was")
        // The save format is the engine's own, unchanged: every other key is what the sidecar held.
        var expected = before
        expected["profile"] = after["profile"]
        XCTAssertEqual(after as NSDictionary, expected as NSDictionary)

        let secondOpened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let second = try XCTUnwrap(secondOpened)
        XCTAssertEqual(second.edits.profile, "lc.mono", "reloaded")
        XCTAssertEqual(second.edits.base, baseBefore, "every other value loads unchanged")
        XCTAssertTrue(second.edits.isEmpty)
    }

    @MainActor
    /// S4: with no look of its own the photo starts from Color on the linked-in engine (PROF1,
    /// 2026-12-03; Neutral from 2026-12-02, Vivid before).
    func testAnUneditedPhotoStartsFromColorAndWritesNoSidecar() async throws {
        let raw = try copySample(sidecar: nil)
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let sessionOpened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(sessionOpened)
        XCTAssertEqual(session.edits.baseProfile, "lc.color")
        XCTAssertNil(session.edits.profileEdit, "the photo's own base, not a pick")
        XCTAssertTrue(EditPanel.profileAmountIsInert(profile: session.edits.profile), "Color is the identity profile")
        await session.flush()
        XCTAssertFalse(fm.fileExists(atPath: folder.appending(path: "IMG.xmp").path))
        XCTAssertTrue(session.pickProfile("lc.neutral"))
        XCTAssertFalse(EditPanel.profileAmountIsInert(profile: session.edits.profile))
        XCTAssertTrue(session.pickProfile("lc.color"), "back to the photo's own")
        XCTAssertNil(session.edits.profileEdit)
    }

    // MARK: A revert after a save (review 2026-11-21)

    /// Opens on a sidecar that holds `lc.film.warm-print` at 60, picks `lc.mono`, saves, then runs `revert` and saves again.
    @MainActor
    private func revertAfterSave(_ revert: (EditSession) -> Void) async throws -> (session: EditSession, sidecar: [String: Any]) {
        let raw = try copySample(sidecar: sidecarText())
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertTrue(session.pickProfile("lc.mono"))
        await session.flush()
        XCTAssertEqual((try lcSettings(folder.appending(path: "IMG.xmp"))["profile"] as? [String: Any])?["id"] as? String, "lc.mono")
        revert(session)
        XCTAssertTrue(session.hasUnsavedEdits, "the revert is unsaved")
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        return (session, try lcSettings(folder.appending(path: "IMG.xmp")))
    }

    @MainActor
    func testUndoingAPickAfterASaveWritesTheOriginalProfileBack() async throws {
        let (session, written) = try await revertAfterSave { XCTAssertTrue($0.undo()) }
        XCTAssertEqual(session.edits.profile, "lc.film.warm-print")
        XCTAssertEqual((written["profile"] as? [String: Any])?["id"] as? String, "lc.film.warm-print", "the sidecar follows the picker")
        XCTAssertEqual((written["profile"] as? [String: Any])?["amount"] as? Double, 60)
        XCTAssertFalse(session.hasUnsavedEdits)
    }

    @MainActor
    func testPickingTheOriginalProfileAgainAfterASaveWritesItBack() async throws {
        let (session, written) = try await revertAfterSave { XCTAssertTrue($0.pickProfile("lc.film.warm-print")) }
        XCTAssertEqual((written["profile"] as? [String: Any])?["id"] as? String, "lc.film.warm-print")
        XCTAssertEqual((written["profile"] as? [String: Any])?["amount"] as? Double, 60)
        XCTAssertNil(session.edits.profileEdit)
    }

    @MainActor
    func testTheRenderArgumentsKeepTheProfileAfterARevertSoNoEngineRereadsTheOldSave() async throws {
        // Between the revert and its save the disk still holds the old pick, so renders must name the profile.
        var renderArgs: [String] = []
        let (session, _) = try await revertAfterSave { XCTAssertTrue($0.undo()); renderArgs = $0.renderArguments }
        XCTAssertEqual(renderArgs, ["--profile", "lc.film.warm-print"], "CLI and embedded renders both get the profile")
        XCTAssertEqual(session.renderArguments, [], "once the revert is saved the disk agrees and nothing extra is sent")
        // The CLI route turns that into the settings file, as for any pick.
        let engine = CLIRenderEngine(cli: "/fake/lightcraft-cli", runner: FakeCLI().runner, temporary: folder)
        let photo = try await engine.open(folder.appending(path: "IMG.CR2"))
        try await engine.setEdits(renderArgs, of: photo)
        let file = folder.appending(path: "revert-settings.json")
        let arguments = try await engine.extraArguments(for: photo, settingsFile: file)
        XCTAssertEqual(arguments, ["--settings", file.path])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual((object["profile"] as? [String: Any])?["id"] as? String, "lc.film.warm-print")
        XCTAssertEqual(EmbeddedRenderEngine.profile(renderArgs), "lc.film.warm-print")
    }

    @MainActor
    func testTheSaveAsksForTheProfileOnARevertThroughTheCLIBridgeToo() async throws {
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var profiles: [String?] = []
        }
        let seen = Seen()
        let catalogue = try catalogue()
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        try Data(sidecarText().utf8).write(to: folder.appending(path: "IMG.xmp"))
        let environment = EditSession.Environment(settings: { _, edits in
            seen.lock.withLock { seen.profiles.append(edits.profile) }
            return LightCraftSidecarFixture.edited
        }, base: { _ in [:] }, idle: .seconds(600), baseProfile: { _ in "lc.film.warm-print" })
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        session.pickProfile("lc.mono")
        await session.flush()
        session.undo()
        await session.flush()
        XCTAssertEqual(seen.profiles, ["lc.mono", "lc.film.warm-print"], "the revert sends develop.profile, never nil")
        // And the bridge turns a profile into develop.profile before the sets (tested above).
    }

    // MARK: S-A: a profile read that fails is unknown, never `lc.color` (Known edges)

    final class FakeSidecarEngine: @unchecked Sendable {
        let lock = NSLock()
        var sentProfiles: [String?] = []
        let sidecar: URL
        init(sidecar: URL) { self.sidecar = sidecar }

        /// As the engine does: starts from the sidecar on disk, applies the profile only when one is named.
        func settings(_ edits: EditSession.EngineEdits) throws -> String {
            lock.withLock { sentProfiles.append(edits.profile) }
            let text = try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)
            var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            if let id = edits.profile {
                var profile = object["profile"] as? [String: Any] ?? [:]
                profile["id"] = id
                object["profile"] = profile
            }
            return try XCTUnwrap(EditState.canonical(object))
        }
    }

    @MainActor
    private func sessionWhoseProfileReadFails(sidecar text: String, document: String? = nil) async throws -> (EditSession, FakeSidecarEngine) {
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        let sidecar = folder.appending(path: "IMG.xmp")
        try Data(text.utf8).write(to: sidecar)
        let fake = FakeSidecarEngine(sidecar: sidecar)
        var environment = EditSession.Environment(settings: { _, edits in try fake.settings(edits) }, base: { _ in [:] }, idle: .seconds(600),
                                                  baseProfile: { _ in throw RenderEngineError.other("unreadable") },
                                                  profiles: { [ProfileChoice(id: "lc.color", name: "Color", group: "Basic"),
                                                               ProfileChoice(id: "lc.mono", name: "Monochrome", group: "Basic")] })
        if let document { environment.document = { _ in document } }
        let opened = try await EditSession.open(raw, catalogue: try catalogue(), environment: environment) { true }
        return (try XCTUnwrap(opened), fake)
    }

    private var savedProfile: [String: Any]? {
        get throws { try lcSettings(folder.appending(path: "IMG.xmp"))["profile"] as? [String: Any] }
    }

    @MainActor
    /// A review bug: pick, save, undo used to leave the pick on disk while the panel said saved. The photo's
    /// own profile now comes from its sidecar when the engine's read fails, so the undo writes it back.
    func testAFailedProfileReadFallsBackToTheSidecarAndUndoingASavedPickWritesTheOwnProfileBack() async throws {
        let (session, fake) = try await sessionWhoseProfileReadFails(sidecar: sidecarText())
        XCTAssertEqual(session.edits.baseProfile, "lc.film.warm-print", "the sidecar's own, not unknown and not lc.color")
        XCTAssertEqual(session.renderArguments, [])

        XCTAssertTrue(session.pickProfile("lc.mono"))
        await session.flush()
        XCTAssertEqual(try savedProfile?["id"] as? String, "lc.mono", "the user's own pick is written")

        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.hasUnsavedEdits)
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(fake.sentProfiles, ["lc.mono", "lc.film.warm-print"], "the undo names the photo's own profile")
        XCTAssertEqual(try savedProfile?["id"] as? String, "lc.film.warm-print", "the photo's own profile is back on disk")
        XCTAssertFalse(session.hasUnsavedEdits)
    }

    /// The embedded path: the opened document names the profile even when the read of it failed.
    @MainActor
    func testAFailedProfileReadFallsBackToTheOpenedDocument() async throws {
        let document = try XCTUnwrap(EditState.canonical(["version": 1, "profile": ["id": "lc.mono", "amount": 100.0]]))
        let (session, _) = try await sessionWhoseProfileReadFails(sidecar: sidecarText(), document: document)
        XCTAssertEqual(session.edits.baseProfile, "lc.mono", "the document wins over the sidecar")
    }

    private var noProfileSidecar: String {
        LightCraftSidecarFixture.edited.replacingOccurrences(of: #""profile":{"id":"lc.color","amount":100.0},"#, with: "")
    }

    /// Nothing names the profile: it stays unknown and nothing can be picked, so nothing is ever saved for it.
    @MainActor
    func testAProfileNothingNamesIsUnknownAndCannotBePickedOrSaved() async throws {
        XCTAssertNotEqual(noProfileSidecar, LightCraftSidecarFixture.edited)
        let exposure = try XCTUnwrap(try catalogue()["light.exposure"])
        let (session, fake) = try await sessionWhoseProfileReadFails(sidecar: noProfileSidecar)
        XCTAssertFalse(session.edits.baseProfileKnown, "unknown, not lc.color")
        XCTAssertFalse(session.pickProfile("lc.mono"), "the picker refuses")
        XCTAssertFalse(session.pickProfile(EditSettings.defaultProfile))
        XCTAssertTrue(EditPanel.profileAmountIsInert(profile: session.edits.profile), "and Amount is inert over it")
        session.edit { $0.set(exposure, to: 0.7) }
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(fake.sentProfiles, [nil])
        XCTAssertNil(try savedProfile, "no profile key the opened document did not have")
    }

    /// Edit, pick, undo the pick, save: the saved profile is the sidecar's own (no pick was ever saved here).
    @MainActor
    func testAFailedProfileReadWithAnEditAndAnUndonePickKeepsTheOpenedProfile() async throws {
        let exposure = try XCTUnwrap(try catalogue()["light.exposure"])
        let (session, fake) = try await sessionWhoseProfileReadFails(sidecar: sidecarText())
        session.edit { $0.set(exposure, to: 0.7) }
        XCTAssertTrue(session.pickProfile("lc.color"))
        XCTAssertTrue(session.undo())
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(fake.sentProfiles, [nil])
        XCTAssertEqual(try savedProfile?["id"] as? String, "lc.film.warm-print")
    }

    /// The saved-pick variant: edit and pick, save, undo the pick, save again: the sidecar's own profile is written back.
    @MainActor
    func testAFailedProfileReadWithASavedPickUndoneWritesTheOpenedProfileBack() async throws {
        let exposure = try XCTUnwrap(try catalogue()["light.exposure"])
        let (session, fake) = try await sessionWhoseProfileReadFails(sidecar: sidecarText())
        session.edit { $0.set(exposure, to: 0.7) }
        XCTAssertTrue(session.pickProfile("lc.color"))
        await session.flush()
        XCTAssertEqual(try savedProfile?["id"] as? String, "lc.color")
        XCTAssertTrue(session.undo())
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(fake.sentProfiles, ["lc.color", "lc.film.warm-print"])
        XCTAssertEqual(try savedProfile?["id"] as? String, "lc.film.warm-print")
    }

    @MainActor
    func testTheEnginesProfileReadsThrowRatherThanAssumeColor() async throws {
        let runner: LightCraft.Runner = { _, _ in .init(status: 0, stdout: #"{"command":"develop.get","ok":true,"result":{"light":{}}}"# + "\n") }
        do {
            _ = try await EditCLIBridge(cli: "/fake/lightcraft-cli", runner: runner).baseProfile(of: folder.appending(path: "IMG.CR3"))
            XCTFail("an answer with no profile.id is a failed read")
        } catch {
            XCTAssertEqual(error as? RenderEngineError, .other(EditWords.profileUnknown))
        }
        for answer in [#"{"light":{}}"#, #"{"profile":{"amount":60}}"#, #"{"profile":{"id":""}}"#] {
            XCTAssertThrowsError(try EmbeddedRenderEngine.ownProfile(inAnswer: answer), answer) {
                XCTAssertEqual($0 as? RenderEngineError, .other(EditWords.profileUnknown))
            }
        }
        XCTAssertEqual(try EmbeddedRenderEngine.ownProfile(inAnswer: #"{"profile":{"id":"lc.mono"}}"#), "lc.mono")
    }

    // MARK: Numeric overrides returned to their base after a save

    private let sidecarURL = { (folder: URL) in folder.appending(path: "IMG.xmp") }

    private func onDisk(_ id: String) throws -> Double? {
        let parts = id.split(separator: ".").map(String.init)
        return (try lcSettings(sidecarURL(folder))[parts[0]] as? [String: Any])?[parts[1]] as? Double
    }

    @MainActor
    private func embeddedSession(sidecar: String?) async throws -> (EditSession, ControlCatalogue) {
        let raw = try copySample(sidecar: sidecar)
        let engine = try engine()
        let catalogue = try await engine.catalogue()
        let environment = EditSession.Environment.embedded(engine, catalogue: catalogue, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        return (try XCTUnwrap(opened), catalogue)
    }

    @MainActor
    func testANumericOverrideReturnedToItsBaseAfterASaveIsWrittenBack() async throws {
        let (session, catalogue) = try await embeddedSession(sidecar: sidecarText())
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        XCTAssertEqual(session.edits.base["light.exposure"], -0.3)
        session.edit { $0.set(exposure, to: 0.5) }
        await session.flush()
        XCTAssertEqual(try onDisk("light.exposure"), 0.5)
        session.edit { $0.set(exposure, to: -0.3) }
        XCTAssertTrue(session.hasUnsavedEdits)
        await session.flush()
        XCTAssertEqual(try onDisk("light.exposure"), -0.3, "returned to the photo's own value: the sidecar follows the slider")
        XCTAssertFalse(session.hasUnsavedEdits)
    }

    @MainActor
    func testASecondControlAndTwoControlsRevertedTogetherAreWrittenBack() async throws {
        let (session, catalogue) = try await embeddedSession(sidecar: sidecarText())
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let contrast = try XCTUnwrap(catalogue["light.contrast"])
        let baseContrast = session.edits.value(contrast)
        session.edit { $0.set(contrast, to: baseContrast + 10) }
        await session.flush()
        XCTAssertEqual(try onDisk("light.contrast"), baseContrast + 10)
        session.edit { $0.set(contrast, to: baseContrast) }
        await session.flush()
        XCTAssertEqual(try onDisk("light.contrast"), baseContrast, "a second control")

        session.edit { $0.set(exposure, to: 0.5); $0.set(contrast, to: baseContrast + 20) }
        await session.flush()
        XCTAssertEqual(try onDisk("light.exposure"), 0.5)
        XCTAssertEqual(try onDisk("light.contrast"), baseContrast + 20)
        session.edit { $0.set(exposure, to: -0.3); $0.set(contrast, to: baseContrast) }
        await session.flush()
        XCTAssertEqual(try onDisk("light.exposure"), -0.3, "two reverted together")
        XCTAssertEqual(try onDisk("light.contrast"), baseContrast)
        XCTAssertEqual(session.renderArguments, [])
    }

    @MainActor
    func testAnUnsavedPhotoIsUntouchedByTheFix() async throws {
        let (session, catalogue) = try await embeddedSession(sidecar: nil)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 0.5) }
        XCTAssertEqual(session.renderArguments, ["--set", "light.exposure=0.50"])
        session.edit { $0.set(exposure, to: 0) }
        XCTAssertEqual(session.renderArguments, [], "nothing was saved: a revert sends nothing extra")
        await session.flush()
        XCTAssertFalse(fm.fileExists(atPath: sidecarURL(folder).path), "no edit to keep, no sidecar written")
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [[String]] = []
        func add(_ arguments: [String]) { lock.withLock { calls.append(arguments) } }
        var all: [[String]] { lock.withLock { calls } }
    }

    @MainActor
    func testTheCLISaveAndRenderPathsSendTheBaseValueUntilTheRevertIsSaved() async throws {
        let catalogue = try catalogue()
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        try Data(sidecarText().utf8).write(to: sidecarURL(folder))
        let recorder = Recorder()
        let runner: LightCraft.Runner = { _, arguments in
            recorder.add(arguments)
            return .init(status: 0, stdout: #"{"command":"develop.get","ok":true,"result":{"light":{"exposure":0.5}}}"# + "\n")
        }
        let bridge = EditCLIBridge(cli: "/fake/lightcraft-cli", runner: runner)
        let environment = EditSession.Environment(settings: { original, edits in
            try await bridge.settings(of: original, overrides: edits.overrides, profile: edits.profile, catalogue: catalogue)
        }, base: { _ in ["light.exposure": -0.3] }, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])

        session.edit { $0.set(exposure, to: 0.5) }
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        let firstSave = try XCTUnwrap(recorder.all.last)
        XCTAssertEqual(Array(firstSave.suffix(4)), ["develop.set", "control=light.exposure", "value=0.50", "develop.get"])

        session.edit { $0.set(exposure, to: -0.3) }
        XCTAssertEqual(session.renderArguments, ["--set", "light.exposure=-0.30"], "render between the revert and its save names the base")
        await session.flush()
        let revertSave = try XCTUnwrap(recorder.all.last)
        XCTAssertEqual(Array(revertSave.suffix(4)), ["develop.set", "control=light.exposure", "value=-0.30", "develop.get"],
                       "the CLI save re-sends the base value")
        XCTAssertEqual(session.renderArguments, [], "saved: back to no extra arguments")
        session.edit { $0.set(exposure, to: 0.2) }
        session.edit { $0.set(exposure, to: -0.3) }
        await session.flush()
        XCTAssertFalse(session.hasUnsavedEdits)
        let calls = recorder.all.count
        await session.flush()
        XCTAssertEqual(recorder.all.count, calls, "nothing unsaved, nothing sent")
    }

    @MainActor
    func testPresetPreviewArgumentsNameTheBaseBetweenARevertAndItsSave() async throws {
        let catalogue = try catalogue()
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        try Data(sidecarText().utf8).write(to: sidecarURL(folder))
        let environment = EditSession.Environment(settings: { _, _ in LightCraftSidecarFixture.edited },
                                                  base: { _ in ["light.exposure": -0.3] },
                                                  preset: { _, _, _, _, _ in ["light.contrast": 12] }, idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let preset = EditPreset(id: "r", name: "R", group: "G", file: folder.appending(path: "r.json"))

        let untouched = try await session.presetPreviewArguments(preset, amount: 50)
        XCTAssertEqual(untouched, ["--set", "light.contrast=12"], "nothing saved: as before")

        session.edit { $0.set(exposure, to: 0.5) }
        await session.flush()
        session.edit { $0.set(exposure, to: -0.3) }
        let between = try await session.presetPreviewArguments(preset, amount: 50)
        XCTAssertEqual(between, ["--set", "light.contrast=12", "--set", "light.exposure=-0.30"])
        await session.flush()
        let after = try await session.presetPreviewArguments(preset, amount: 50)
        XCTAssertEqual(after, ["--set", "light.contrast=12"], "saved: cleared")
    }

    /// A preset fake that, like the real call, returns EVERY control: one the overrides do not name comes back at what the
    /// sidecar on disk holds (here the saved 0.5), one they name comes back as given.
    @MainActor
    func testAPresetAppliedBetweenARevertAndItsSaveDoesNotBringTheSavedValueBack() async throws {
        let catalogue = try catalogue()
        let raw = folder.appending(path: "IMG.CR2")
        try Data("fake raw".utf8).write(to: raw)
        try Data(sidecarText().utf8).write(to: sidecarURL(folder))
        final class Sent: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [[String: Double]] = []
            func add(_ o: [String: Double]) { lock.withLock { all.append(o) } }
            var last: [String: Double]? { lock.withLock { all.last } }
        }
        let sent = Sent()
        let environment = EditSession.Environment(settings: { _, edits in sent.add(edits.overrides); return LightCraftSidecarFixture.edited },
                                                  base: { _ in ["light.exposure": -0.3] },
                                                  preset: { _, edits, _, _, _ in ["light.exposure": edits.overrides["light.exposure"] ?? 0.5, "light.contrast": 12] },
                                                  idle: .seconds(600))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        let preset = EditPreset(id: "r", name: "R", group: "G", file: folder.appending(path: "r.json"))

        session.edit { $0.set(exposure, to: 0.5) }
        await session.flush()
        session.edit { $0.set(exposure, to: -0.3) }

        let preview = try await session.presetPreviewArguments(preset, amount: 50)
        XCTAssertEqual(preview, ["--set", "light.contrast=12", "--set", "light.exposure=-0.30"], "the preview keeps the base, not the saved 0.5")
        let changed = try await session.applyPreset(preset, amount: 50)
        XCTAssertTrue(changed)
        XCTAssertEqual(session.edits.value(exposure), -0.3, "a preset that does not touch exposure leaves it at the base")
        await session.flush()
        XCTAssertEqual(sent.last?["light.exposure"], -0.3, "and the save sends the base, not the stale 0.5")
        XCTAssertEqual(sent.last?["light.contrast"], 12)
    }

    /// Checked on the embedded engine: an explicit set of a control to its own value does not change the sidecar's key layout.
    @MainActor
    func testAnExplicitBaseValueLeavesTheSidecarKeyLayoutAlone() async throws {
        let (session, catalogue) = try await embeddedSession(sidecar: sidecarText())
        let contrast = try XCTUnwrap(catalogue["light.contrast"])
        let before = try lcSettings(sidecarURL(folder))
        let baseContrast = session.edits.value(contrast)
        session.edit { $0.set(contrast, to: baseContrast + 10) }
        await session.flush()
        session.edit { $0.set(contrast, to: baseContrast) }
        await session.flush()
        let after = try lcSettings(sidecarURL(folder))
        func keys(_ o: [String: Any]) -> [String] {
            o.keys.sorted().flatMap { key in (o[key] as? [String: Any]).map { inner in inner.keys.sorted().map { "\(key).\($0)" } } ?? [key] }
        }
        XCTAssertEqual(keys(after), keys(before))
        XCTAssertEqual(try onDisk("light.contrast"), baseContrast)
    }
}

/// What happened, in order, across tasks.
private actor OrderLog {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}
