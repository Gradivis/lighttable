//
//  AlphaSixtySixTests.swift
//  LightTableTests
//
//  Alpha 66: the Vault button's words, the LightCraft guard for Lightroom's sidecars, the
//  busy marker a finished backup left set, and New Photoshoot with a name already taken. Every drive is a fake one
//  under a unique temporary folder; lightcraft-cli is a recorder that runs nothing. Nothing is deleted here.
//

import XCTest

private final class CommandRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    var commands: [[String]] { lock.withLock { recorded } }

    var runner: LightCraft.Runner {
        { [self] executable, arguments in
            lock.withLock { recorded.append([executable] + arguments) }
            return ConnectionTest.Output(status: 0)
        }
    }
}

/// Holds the first write of a backup until opened, off the main thread.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var held = false

    func holdOnce() {
        let first = lock.withLock { () -> Bool in defer { held = true }; return !held }
        if first { _ = semaphore.wait(timeout: .now() + 20) }
    }

    func open() { semaphore.signal() }
}

@MainActor
final class AlphaSixtySixTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha66/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here.
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        return library
    }

    private var backupSeams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private var vaultSeams: VaultCopySeams {
        var s = VaultCopySeams()
        s.lightroomRunning = { false }
        s.copy.discard = backupSeams.copy.discard
        return s
    }

    private func write(_ text: String, _ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func registration(of shoot: Photoshoot) -> Registration {
        Registration(kind: .photoshoot, path: Library.pathKey(shoot.folder), state: .listed)
    }

    private func plan(_ library: Library, name: String = "Rooftops") throws -> PhotoshootPlan {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        return PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places)
    }

    /// A photoshoot on the fake Vault, two originals ingested and backed up, with a final.
    private func backedUpShoot(_ library: Library) async throws -> Photoshoot {
        let shoot = try ingestedShoot(library)
        XCTAssertNil(library.startBackup(shoot, seams: backupSeams))
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
        try write("final one", URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0001.jpg"))
        return try XCTUnwrap(library.photoshoot(shoot.id))
    }

    /// A photoshoot with two originals ingested, nothing backed up; the fake Vault plugged in and set up once.
    private func ingestedShoot(_ library: Library, name: String = "Rooftops") throws -> Photoshoot {
        if library.places.photographyVault == nil {
            try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
            mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
            library.volumeProbe = probe
            XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        }
        let (record, _) = try library.createPhotoshootWithGallery(try plan(library, name: name))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card-\(name)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(100_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        XCTAssertEqual(Ingest.run(files, from: card, into: shoot).copied.count, 2)
        return try XCTUnwrap(library.photoshoot(shoot.id))
    }

    // MARK: 1. The Vault button's words

    func testTheVaultButtonSaysWhatItSendsAndTheStateNamesStay() {
        XCTAssertEqual(VaultCopyWords.markComplete, "Send Finals to Photography Vault\u{2026}")
        XCTAssertEqual(VaultCopyWords.markCompleteShort, "Send Finals to Vault\u{2026}")
        XCTAssertEqual(VaultCopyWords.sheetTitle, "Send Finals to Photography Vault?")
        XCTAssertTrue(VaultCopyWords.notMarked.contains(VaultCopyWords.markComplete), "the retry names the button as it is now")
        for words in [VaultCopyWords.help, VaultCopyWords.sheetBody] {
            for thing in ["finals", "XMPs", "Lightroom catalog", "read back"] { XCTAssertTrue(words.contains(thing), "\(thing) in: \(words)") }
        }
        XCTAssertTrue(VaultCopyWords.sheetTitle.contains("Photography Vault"), VaultCopyWords.sheetTitle)
        XCTAssertTrue(VaultCopyWords.confirm.contains("Complete"), VaultCopyWords.confirm)
        XCTAssertEqual(VaultCopyWords.update, "Update Vault Copy")
        XCTAssertEqual(VaultCopyWords.markNotComplete, "Mark Not Complete")
        XCTAssertEqual(VaultCopyWords.complete, "Complete")
        let ui = [VaultCopyWords.markComplete, VaultCopyWords.help, VaultCopyWords.sheetTitle, VaultCopyWords.sheetBody, VaultCopyWords.confirm, VaultCopyWords.notMarked]
        for line in ui {
            for word in ["project", "shoot ", "session", "import", "catalogue", "\u{2014}"] {
                XCTAssertFalse(line.lowercased().replacingOccurrences(of: "photoshoot", with: "").contains(word), "\(word) in: \(line)")
            }
        }
    }

    // MARK: 2. Add Selection to LightCraft, never over Lightroom's sidecars

    private let lightroomXMP = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        crs:Version="15.0" crs:ProcessVersion="11.0" crs:Exposure2012="+0.50" crs:Contrast2012="+12"/>
     </rdf:RDF>
    </x:xmpmeta>
    """

    private func lightCraftFolder() throws -> (dump: URL, library: URL, a: URL, b: URL) {
        let dump = root.appending(path: "Bench/Rooftops", directoryHint: .isDirectory)
        try fm.createDirectory(at: dump, withIntermediateDirectories: true)
        let a = dump.appending(path: "IMG_0001.CR2"), b = dump.appending(path: "IMG_0002.CR2")
        try write("raw a", a)
        try write("raw b", b)
        return (dump, LightCraft.library(in: root.appending(path: "Photography/Fixture Studio/Rooftops", directoryHint: .isDirectory)), a, b)
    }

    func testLightroomsSidecarBesideACheckedOriginalStopsItAndNothingIsRun() async throws {
        let (dump, library, a, b) = try lightCraftFolder()
        try write(lightroomXMP, dump.appending(path: "IMG_0002.xmp"))
        let before = try Data(contentsOf: dump.appending(path: "IMG_0002.xmp"))
        for running in [false, true] {
            let recorder = CommandRecorder()
            let problem = await LightCraft.edit([a, b], workingCopy: dump, library: library, settings: LightCraftSettings(), running: running,
                                                runner: recorder.runner, exists: { _ in true })
            XCTAssertEqual(problem, "Lightroom has already edited some of these (IMG_0002.xmp). Adding them to LightCraft could overwrite those edits, so nothing was added.")
            XCTAssertEqual(recorder.commands, [], "lightcraft-cli and open never called")
        }
        XCTAssertEqual(try Data(contentsOf: dump.appending(path: "IMG_0002.xmp")), before)
        XCTAssertFalse(fm.fileExists(atPath: library.path), "no library made")
    }

    func testAnyXMPNotWrittenByLightCraftStopsIt() async throws {
        let (dump, library, a, _) = try lightCraftFolder()
        try write("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>", dump.appending(path: "IMG_0001.CR2.xmp"))
        let recorder = CommandRecorder()
        let problem = await LightCraft.edit([a], workingCopy: dump, library: library, settings: LightCraftSettings(), running: false,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertEqual(problem, "Lightroom has already edited some of these (IMG_0001.CR2.xmp). Adding them to LightCraft could overwrite those edits, so nothing was added.")
        XCTAssertEqual(recorder.commands, [])
    }

    private func edit(_ checked: [URL], in dump: URL, library: URL) async -> (String?, [[String]]) {
        let recorder = CommandRecorder()
        let problem = await LightCraft.edit(checked, workingCopy: dump, library: library, settings: LightCraftSettings(), running: false,
                                            runner: recorder.runner, exists: { _ in true })
        return (problem, recorder.commands)
    }

    func testLightroomsSidecarBesideAnUncheckedOriginalAnywhereInThePhotoshootStopsIt() async throws {
        let (dump, library, a, _) = try lightCraftFolder()
        try write("raw c", dump.appending(path: "2026-11-15/IMG_0003.CR2"))
        try write(lightroomXMP, dump.appending(path: "2026-11-15/IMG_0003.xmp"))
        try write(lightroomXMP, dump.appending(path: "IMG_0002.xmp"))
        let (problem, commands) = await edit([a], in: dump, library: library)
        XCTAssertEqual(problem, "Lightroom has already edited some of these (IMG_0003.xmp and 1 more). Adding them to LightCraft could overwrite those edits, so nothing was added.")
        XCTAssertEqual(commands, [])
    }

    func testLightCraftSettingsWithLightroomsCrsSettingsBesideThemCountAsLightroom() async throws {
        let (dump, library, a, _) = try lightCraftFolder()
        let both = LightCraftSidecarFixture.edited.replacingOccurrences(of: "<lc:flag>none</lc:flag>",
            with: "<lc:flag>none</lc:flag><crs:Exposure2012 xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\">+0.50</crs:Exposure2012>")
        XCTAssertNotEqual(both, LightCraftSidecarFixture.edited)
        try write(both, dump.appending(path: "IMG_0001.xmp"))
        let (problem, commands) = await edit([a], in: dump, library: library)
        XCTAssertEqual(problem, "Lightroom has already edited some of these (IMG_0001.xmp). Adding them to LightCraft could overwrite those edits, so nothing was added.")
        XCTAssertEqual(commands, [])
    }

    func testAFolderThatCantBeListedStopsIt() async throws {
        let (dump, library, a, _) = try lightCraftFolder()
        let locked = dump.appending(path: "2026-11-16", directoryHint: .isDirectory)
        try write("raw d", locked.appending(path: "IMG_0004.CR2"))
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let (problem, commands) = await edit([a], in: dump, library: library)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        XCTAssertEqual(problem, "2026-11-16 in the RAW Workbench can't be read to look for Lightroom's edits, so nothing was added.")
        XCTAssertEqual(commands, [])
    }

    func testAClearPhotoshootAndLightCraftsOwnSidecarAreAddedAsBefore() async throws {
        let (dump, library, a, b) = try lightCraftFolder()
        try write(LightCraftSidecarFixture.edited, dump.appending(path: "IMG_0001.xmp"))
        let recorder = CommandRecorder()
        let problem = await LightCraft.edit([a, b], workingCopy: dump, library: library, settings: LightCraftSettings(), running: false,
                                            runner: recorder.runner, exists: { _ in true })
        XCTAssertNil(problem)
        XCTAssertEqual(recorder.commands.map { $0.prefix(2) }, [["/opt/homebrew/bin/lightcraft-cli", "run"], ["/usr/bin/open", "-a"]])
        XCTAssertEqual(recorder.commands.first?.contains(library.path), true, "LightCraft's own library, where it was")
    }

    // MARK: 3. The busy marker

    func testAFinishedBackupLeavesNoBusyMarkerAfterASecondRunOrAVaultUpdate() async throws {
        let library = library()
        let shoot = try await backedUpShoot(library)
        XCTAssertFalse(library.photoshootBusy(shoot.folder), "the first backup has ended")

        // The second run on an unchanged photoshoot.
        XCTAssertNil(library.startBackup(shoot, seams: backupSeams))
        await library.backupJob(for: shoot)?.finished()
        await library.endedRefresh?.value
        XCTAssertFalse(library.photoshootBusy(shoot.folder), "the second backup has ended")

        let sent = await library.completePhotoshoot(try XCTUnwrap(library.photoshoot(shoot.id)), seams: vaultSeams)
        XCTAssertNil(sent.refused, sent.line)
        let again = await library.updateVaultCopy(try XCTUnwrap(library.photoshoot(shoot.id)), seams: vaultSeams)
        XCTAssertNil(again.refused, again.line)
        XCTAssertNil(library.vaultProgress[shoot.id])
        XCTAssertFalse(library.photoshootBusy(shoot.folder))
        XCTAssertNil(library.forget(registration(of: shoot)), "Remove This Photoshoot is not refused while idle")
    }

    func testARefusedOrNothingToDoVaultRunLeavesNoBusyMarker() async throws {
        let library = library()
        let shoot = try await backedUpShoot(library)
        let refused = await library.updateVaultCopy(shoot, seams: vaultSeams)
        XCTAssertEqual(refused.refused, VaultCopyWords.notComplete)
        _ = await library.completePhotoshoot(shoot, seams: vaultSeams)
        let unchanged = await library.updateVaultCopy(try XCTUnwrap(library.photoshoot(shoot.id)), seams: vaultSeams)
        XCTAssertEqual(unchanged.copied + unchanged.replaced, [], unchanged.line)
        XCTAssertNil(library.vaultProgress[shoot.id])
        XCTAssertNil(library.forget(registration(of: shoot)))
    }

    func testARunningBackupAQueuedBackupAndAVaultCopyEachReadAsBusyAndAFinishedBackupDoesNot() async throws {
        let library = library()
        let held = try ingestedShoot(library), waiting = try ingestedShoot(library, name: "Harbour")
        let gate = Gate()
        var seams = backupSeams
        seams.copy.beforeWrite = { _ in gate.holdOnce() }
        XCTAssertNil(library.startBackup(held, seams: seams))
        XCTAssertEqual(library.backupJob(for: held)?.running, true)
        XCTAssertTrue(library.photoshootBusy(held.folder), "a running backup")
        XCTAssertNotNil(library.startBackup(waiting, seams: backupSeams), "it waits its turn on the Vault")
        XCTAssertNil(library.backupJob(for: waiting), "not started")
        XCTAssertTrue(library.photoshootBusy(waiting.folder), "a queued backup")
        XCTAssertEqual(library.forget(registration(of: waiting)), RegistrationWords.busy(waiting.folder.lastPathComponent))
        gate.open()
        await library.backupJob(for: held)?.finished()
        await library.endedRefresh?.value
        await library.backupJob(for: waiting)?.finished()
        await library.endedRefresh?.value
        XCTAssertFalse(library.photoshootBusy(held.folder), "a finished backup")
        XCTAssertFalse(library.photoshootBusy(waiting.folder), "a finished backup")

        library.vaultProgress[held.id] = "Copying 1 of 3: Finals/IMG_0001.jpg"
        XCTAssertTrue(library.photoshootBusy(held.folder), "a Vault copy in progress")
        XCTAssertEqual(library.forget(registration(of: held)), RegistrationWords.busy(held.folder.lastPathComponent))
        library.vaultProgress[held.id] = nil
        XCTAssertNil(library.forget(registration(of: held)))
    }

    // MARK: 4. New Photoshoot with a name already taken

    private func snapshot(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! where !url.hasDirectoryPath {
            out[url.path] = try Data(contentsOf: url)
        }
        return out
    }

    func testANewPhotoshootNamedLikeAnExistingPhotoshootFolderIsRefusedAndNothingIsTouched() throws {
        let library = library()
        let folder = root.appending(path: "Photography/Fixture Studio/Rooftops", directoryHint: .isDirectory)
        try write(#"{"id":"existing","name":"Rooftops"}"#, folder.appending(path: PhotoshootRecord.fileName))
        try write("final", folder.appending(path: "Finals/IMG_0001.jpg"))
        let before = try snapshot(folder)
        let plan = try plan(library)
        XCTAssertEqual(plan.problem, "\"Rooftops\" is already there (\(PhotoshootPlan.shown(folder))). Choose another name; LightTable never reuses a folder.")
        XCTAssertThrowsError(try library.createPhotoshootWithGallery(plan)) { XCTAssertEqual($0.localizedDescription, plan.problem) }
        XCTAssertEqual(try snapshot(folder), before)
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Bench/Rooftops").path), "no RAW Workbench folder made")
        XCTAssertEqual(library.photoshoots.count, 0)
    }

    func testANewPhotoshootNamedLikeAWorkbenchFolderWithOriginalsButNoRecordIsRefusedAndNothingIsTouched() throws {
        let library = library()
        let bench = root.appending(path: "Bench/Rooftops", directoryHint: .isDirectory)
        try write("raw", bench.appending(path: "IMG_0001.CR2"))
        let raw = try Data(contentsOf: try RealSample.cr2())
        try raw.write(to: bench.appending(path: "5DM39758.CR2"))
        let before = try snapshot(bench)
        let plan = try plan(library)
        XCTAssertEqual(plan.problem, "\"Rooftops\" is already there (\(PhotoshootPlan.shown(bench))). Choose another name; LightTable never reuses a folder.")
        XCTAssertThrowsError(try library.createPhotoshootWithGallery(plan)) { XCTAssertEqual($0.localizedDescription, plan.problem) }
        XCTAssertEqual(try snapshot(bench), before)
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Photography/Fixture Studio/Rooftops").path), "no photoshoot folder made")
        XCTAssertEqual(library.photoshoots.count, 0)
    }
}
