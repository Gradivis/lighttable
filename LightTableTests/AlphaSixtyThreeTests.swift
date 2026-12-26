//
//  AlphaSixtyThreeTests.swift
//  LightTableTests
//
//  Alpha 63: the RAW Workbench on its own drive. Every drive here is a fake one: a folder
//  under a unique temporary "Volumes" folder, described by a fake VolumeProbe. No real drive is ever looked at.
//  Nothing is deleted here; the temporary folders go to the Trash at the end of the job.
//

import XCTest

@MainActor
final class AlphaSixtyThreeTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var drive: URL!
    private let fm = FileManager.default
    /// Path of a drive's root to what the fake probe says about it; anything else is not there.
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha63/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        drive = volumes.appending(path: "RAW Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: volumes, withIntermediateDirectories: true)
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private var guarding: VolumeGuard { VolumeGuard(name: RawWorkbench.name, probe: probe) }

    /// The drive plugged in: a real mount point with its own UUID.
    private func plugIn(uuid: String = "NVME-1") throws {
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        mounted[drive.path] = VolumeFacts(mountPoint: drive.path, uuid: uuid, isLocal: true)
    }

    /// The same folder, whichever way /private was written.
    private func real(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }

    private func listing(_ folder: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out[String(url.path.dropFirst(folder.path.count))] = try? Data(contentsOf: url)
            }
        }
        return out
    }

    // MARK: The guard's states

    func testTheGuardTellsConnectedAbsentStandInWrongDriveAndNotRecordedApart() throws {
        let inside = drive.appending(path: "Studio/Rooftops").path
        XCTAssertEqual(guarding.state(of: inside, recorded: "NVME-1"), .notConnected, "absent")
        XCTAssertNotNil(guarding.refusal(inside, recorded: "NVME-1"))

        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        mounted[drive.path] = VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)
        XCTAssertEqual(guarding.state(of: inside, recorded: nil), .wrongVolume, "a plain folder on the startup disk")
        mounted[drive.path] = VolumeFacts(mountPoint: drive.path, uuid: "BOOT", isLocal: true)
        XCTAssertEqual(guarding.state(of: inside, recorded: nil), .wrongVolume, "the startup disk's own UUID")
        mounted[drive.path] = VolumeFacts(mountPoint: drive.path, uuid: "NAS", isLocal: false)
        XCTAssertEqual(guarding.state(of: inside, recorded: nil), .wrongVolume, "a network drive")

        try plugIn(uuid: "OTHER")
        XCTAssertEqual(guarding.state(of: inside, recorded: "NVME-1"), .wrongVolume, "another drive by that name")
        XCTAssertEqual(guarding.line(.wrongVolume), "This is not the RAW Workbench volume")
        try plugIn()
        XCTAssertEqual(guarding.state(of: inside, recorded: "NVME-1"), .connected)
        XCTAssertEqual(guarding.state(of: inside, recorded: nil), .notRecorded)
        XCTAssertTrue(VolumeState.notRecorded.allowsWriting)
        XCTAssertNil(guarding.refusal(inside, recorded: "NVME-1"))
        XCTAssertEqual(guarding.state(of: root.appending(path: "Pictures/RAW Workbench").path, recorded: nil), .onThisMac)
        XCTAssertEqual([guarding.line(.connected), guarding.line(.notConnected)], ["RAW Workbench connected", "RAW Workbench not connected"])
    }

    // MARK: The drive's UUID, recorded beside the location

    func testTheUUIDIsRecordedAdditivelyWhenTheLocationIsSetOnAMountedDrive() throws {
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat/alpha52/places.json")
        try fm.copyItem(at: fixture, to: settings.appending(path: "places.json"))
        try plugIn()
        let places = StoragePlaces(folder: settings)
        XCTAssertNil(places.rawWorkbenchVolumeUUID, "an alpha 52 file has none")
        XCTAssertNil(places.setRawWorkbench(drive, probe: probe))
        let json = try XCTUnwrap(JSONFile.read(settings.appending(path: "places.json")))
        XCTAssertEqual(json["rawWorkbenchVolumeUUID"] as? String, "NVME-1")
        XCTAssertEqual((json["rawWorkbenchLocation"] as? [String: Any])?["path"] as? String, drive.path, "the location keeps its key")
        XCTAssertEqual(json["version"] as? Int, 1, "version unchanged")
        XCTAssertEqual((json["backups"] as? [[String: Any]])?.first?["name"] as? String, "Backup Drive", "everything else kept")
        XCTAssertEqual(StoragePlaces(folder: settings).rawWorkbenchVolumeUUID, "NVME-1", "read back")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: settings.path), ["places.json"], "same version: no .bak")

        // A stand-in folder is never taken as the location.
        mounted[drive.path] = VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)
        XCTAssertNotNil(places.setRawWorkbench(drive.appending(path: "Studio"), probe: probe))
        XCTAssertEqual(places.rawWorkbench?.path, drive.path)
    }

    // MARK: Refusals while the drive is not connected

    private func library(personaBench: URL) throws -> Library {
        let settings = root.appending(path: "Settings-\(UUID().uuidString)")
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography"))
        p.photoDumpFolder = FolderRef(personaBench)
        registry.update(p)
        try fm.createDirectory(at: root.appending(path: "Photography"), withIntermediateDirectories: true)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: settings))
        library.volumeProbe = probe
        return library
    }

    private func shoot(bench: URL) throws -> Photoshoot {
        let folder = root.appending(path: "Photography/Rooftops-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder.appending(path: "Finals"), withIntermediateDirectories: true)
        let record = PhotoshootRecord(id: UUID().uuidString, name: "Rooftops", kind: .portfolio, persona: "fx-studio", client: nil, created: .now,
                                      finalsPath: folder.appending(path: "Finals").path, photoDumpPath: bench.path, backups: [], galleries: [])
        try record.write(in: folder)
        return Photoshoot(folder: folder, record: record)
    }

    func testCreateRefusesAStandInFolderAndMakesNothing() throws {
        try fm.createDirectory(at: drive.appending(path: "Studio"), withIntermediateDirectories: true)
        mounted[drive.path] = VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)
        let library = try library(personaBench: drive.appending(path: "Studio"))
        let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        let plan = PhotoshootPlan.make(name: "Skyline", kind: .portfolio, persona: persona, client: nil, places: library.places)
        XCTAssertNil(plan.problem, "the plan alone can't tell a stand-in folder")
        XCTAssertThrowsError(try library.createPhotoshootWithGallery(plan)) { error in
            XCTAssertTrue(error.localizedDescription.contains("is not the RAW Workbench volume"), error.localizedDescription)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appending(path: "Photography").path), [], "no Finals made")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: drive.appending(path: "Studio").path), [], "nothing made on the stand-in")
    }

    func testIngestBackupAndCleanUpAreRefusedAndNoFolderIsMadeUnderAMissingDrive() async throws {
        let bench = drive.appending(path: "Studio/Rooftops", directoryHint: .isDirectory)
        let library = try library(personaBench: drive.appending(path: "Studio"))
        let shoot = try shoot(bench: bench)
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        try fm.createDirectory(at: card, withIntermediateDirectories: true)
        let photo = card.appending(path: "IMG_0001.CR2")
        try Data("raw".utf8).write(to: photo)

        XCTAssertNil(library.startIngest([photo], from: card, into: shoot))
        XCTAssertTrue(library.ingestRefusal?.contains("is not connected") == true, library.ingestRefusal ?? "no refusal")
        if case let .refused(why) = await library.resumeIngest(shoot) { XCTAssertTrue(why.contains("is not connected"), why) } else { XCTFail("resume not refused") }
        XCTAssertTrue(library.startBackup(shoot)?.contains("is not connected") == true)
        let cleanup = await library.startCleanup(shoot)
        XCTAssertTrue(cleanup?.contains("is not connected") == true, cleanup ?? "no refusal")
        XCTAssertFalse(fm.fileExists(atPath: drive.path), "no folder made under /Volumes")
    }

    // MARK: Move RAW Workbench to…

    private func original(_ name: String, size: Int, in shoot: Photoshoot) throws {
        let entry = OriginalEntry(path: "2026-11-14/\(name)", size: Int64(size), modified: .now, captured: nil, bodySerial: nil, imageUniqueID: nil,
                                  fileNumber: 1, shutterCount: nil, sha256: "d", ingested: .now, source: "card")
        try OriginalsIndex.add([entry], in: shoot.folder, photoshoot: shoot.record.id)
    }

    private func put(_ url: URL, size: Int) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: size).write(to: url)
    }

    func testMoveRAWWorkbenchShowsADryRunThenRepointsOnlyWhatPassesAndMovesNothing() async throws {
        let old = root.appending(path: "Pictures/RAW Workbench", directoryHint: .isDirectory)
        try plugIn()
        let library = try library(personaBench: old.appending(path: "Studio"))
        XCTAssertNil(library.places.setRawWorkbench(old, probe: probe))
        XCTAssertNil(library.places.setPhotoDumpClientsFolder(old.appending(path: "Clients")))
        // Rooftops: moved by him, found at the new place. Harbour: its originals are not there yet.
        try fm.createDirectory(at: old.appending(path: "Studio"), withIntermediateDirectories: true)
        let persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        var made: [Photoshoot] = []
        for name in ["Rooftops", "Harbour"] {
            let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: persona, client: nil, places: library.places))
            made.append(try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id }))
        }
        let (rooftops, harbour) = (made[0], made[1])
        try original("IMG_0001.CR2", size: 10, in: rooftops)
        try original("IMG_0002.CR2", size: 10, in: harbour)
        for bench in ["Studio/Rooftops", "Studio/Harbour"] { try put(old.appending(path: "\(bench)/2026-11-14/x.CR2"), size: 3) }
        try put(drive.appending(path: "Studio/Rooftops/2026-11-14/IMG_0001.CR2"), size: 10)
        try fm.createDirectory(at: drive.appending(path: "Studio/Harbour"), withIntermediateDirectories: true)
        let before = listing(root.appending(path: "Pictures")).merging(listing(volumes)) { a, _ in a }
        let harbourRecord = try Data(contentsOf: harbour.folder.appending(path: PhotoshootRecord.fileName))

        let plan = await library.workbenchMovePlan(to: drive)
        XCTAssertNil(plan.refusal)
        XCTAssertEqual(plan.passing.map { real($0.newPath) }, [real(drive.appending(path: "Studio/Rooftops").path)])
        XCTAssertEqual(plan.skipped.map(\.shoot.folder), [harbour.folder])
        XCTAssertEqual(Set(plan.folders.map { real($0.new.path) }), [real(drive.appending(path: "Studio").path), real(drive.appending(path: "Clients").path)])
        XCTAssertEqual(plan.lines.count, 4)
        XCTAssertEqual(library.places.rawWorkbench?.path, old.path, "the dry run writes nothing")
        XCTAssertEqual(try PhotoshootRecord.read(rooftops.folder.appending(path: PhotoshootRecord.fileName))?.photoDumpPath, old.appending(path: "Studio/Rooftops").path)

        let problems = library.applyWorkbenchMove(plan)
        XCTAssertEqual(problems.count, 1, "Harbour skipped and listed")
        XCTAssertEqual(real(PhotoshootRecord.read(rooftops.folder.appending(path: PhotoshootRecord.fileName))?.photoDumpPath), real(drive.appending(path: "Studio/Rooftops").path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: rooftops.folder.path).contains { $0.hasPrefix("photoshoot.json.before-relocate") }, "a copy kept first")
        XCTAssertEqual(try Data(contentsOf: harbour.folder.appending(path: PhotoshootRecord.fileName)), harbourRecord, "the skipped record untouched")
        XCTAssertEqual(real(library.personas.persona("fx-studio")?.photoDumpFolder?.path), real(drive.appending(path: "Studio").path))
        XCTAssertEqual(real(library.places.photoDumpClientsFolder?.path), real(drive.appending(path: "Clients").path))
        XCTAssertEqual(real(library.places.rawWorkbench?.path), real(drive.path))
        XCTAssertEqual(library.places.rawWorkbenchVolumeUUID, "NVME-1")
        XCTAssertEqual(listing(root.appending(path: "Pictures")).merging(listing(volumes)) { a, _ in a }, before, "no file moved, copied, changed or deleted")
    }

    func testMoveIsRefusedWhileTheNewPlaceIsNotConnected() async throws {
        let old = root.appending(path: "Pictures/RAW Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        let library = try library(personaBench: old.appending(path: "Studio"))
        XCTAssertNil(library.places.setRawWorkbench(old, probe: probe))
        let plan = await library.workbenchMovePlan(to: drive)
        XCTAssertNotNil(plan.refusal)
        XCTAssertEqual(library.applyWorkbenchMove(plan).count, 1)
        XCTAssertEqual(library.places.rawWorkbench?.path, old.path)
        XCTAssertFalse(fm.fileExists(atPath: drive.path))
    }
}
