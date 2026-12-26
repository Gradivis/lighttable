//
//  VersionExportTests.swift
//  LightTableTests
//
//  VC1b, from the caller: a version's preview key (version 1's exactly as before), its final
//  (`<stem>-<name>.jpg`, made with its own crop, recorded in finals.json with its id and never judged or remade from
//  the sidecar), its delivery record, and, with the real engine on a copy of the Fuji RAF in this run's own folder, a
//  whole version session and export that leave the sidecar byte for byte as it was. The sample is only read.
//  ALT-FINALS-UPDATE: a version's final is judged by that version's own settings and Update finals remakes it from it.
//

import ImageIO
import LightTableKit
import XCTest

@MainActor
final class VersionExportTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableVC1bExport/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func version(_ document: String, id: String = "8f2c0000-0000-0000-0000-000000000000", name: String = "Agencia") -> PhotoVersion {
        PhotoVersion(id: id, name: name, created: "2026-12-04T10:00:00Z", basedOn: VersionFile.mainID, basedOnName: "Main",
                     edit: VersionEdit(document: document))
    }

    // MARK: Preview key

    func testVersionOnesPreviewKeyIsExactlyTodaysAndAVersionsFollowsItsOwnDocument() throws {
        let raw = root.appending(path: "IMG.CR2")
        let sidecar = root.appending(path: "IMG.xmp")
        try Data("raw".utf8).write(to: raw)
        try Data("<x/>".utf8).write(to: sidecar)
        let today = try XCTUnwrap(PreviewKey.digest(original: raw, sidecar: sidecar))
        XCTAssertEqual(PreviewKey.digest(original: raw, sidecar: sidecar, version: nil), today)
        XCTAssertEqual(PreviewKey.digest(original: raw, sidecar: sidecar, version: version("{}", id: VersionFile.mainID)), today)
        let a = try XCTUnwrap(PreviewKey.digest(original: raw, sidecar: sidecar, version: version(#"{"a":1}"#)))
        let b = try XCTUnwrap(PreviewKey.digest(original: raw, sidecar: sidecar, version: version(#"{"a":2}"#)))
        XCTAssertNotEqual(a, today)
        XCTAssertNotEqual(a, b, "an edit to a version makes a new preview")
        try Data("<x a='1'/>".utf8).write(to: sidecar)
        XCTAssertEqual(PreviewKey.digest(original: raw, sidecar: sidecar, version: version(#"{"a":1}"#)), a, "and an edit to version 1 does not")
        let url = try XCTUnwrap(DevelopedPreviews.url(of: raw, version: version(#"{"a":1}"#), key: "IMG.CR2", in: root))
        XCTAssertEqual(url.lastPathComponent, "IMG.CR2~8f2c0000-0000-0000-0000-000000000000-\(a)-embedded-vivid.jpg")
    }

    // MARK: finals.json and deliveries

    func testAVersionsFinalRecordsItsIDAndIsNeverJudgedOrRemadeFromTheSidecar() throws {
        let work = root.appending(path: "work", directoryHint: .isDirectory)
        let finals = root.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        let raw = work.appending(path: "5DM03933.CR2")
        try Data("raw".utf8).write(to: raw)
        let final = finals.appending(path: "5DM03933-agencia.jpg")
        try Data("jpeg".utf8).write(to: final)
        var record = FinalsRecord.entry(for: raw, workingCopy: work, source: .lightTable)
        (record.finalStamp, record.settingsHash, record.engineVersion, record.version) = (try XCTUnwrap(FileStamp.of(final)), "v:abc", PreviewKey.engineVersion, "8f2c")
        try FinalsRecord.write([final.lastPathComponent: record], in: root, photoshoot: "shoot-1")
        let read = try XCTUnwrap(FinalsRecord.read(in: root).records[final.lastPathComponent])
        XCTAssertEqual(read.version, "8f2c")
        var main = record
        main.version = nil
        XCTAssertNil(main.json["version"], "a version 1 row is written as before")

        // Version 1's sidecar changes after the version's final was made: still not stale, never remade from version 1.
        try Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>".utf8).write(to: work.appending(path: "5DM03933.xmp"))
        let statuses = FinalsSync.statuses(finals: [final], originals: [raw], workingCopy: work, records: FinalsRecord.read(in: root).records)
        XCTAssertEqual(statuses[final.lastPathComponent], FinalStatus(original: raw, state: .unknown, madeByLightTable: true, version: "8f2c"))
        XCTAssertEqual(FinalsSync.plan(statuses, only: nil), FinalsSync.Plan())
    }

    // MARK: ALT-FINALS-UPDATE

    /// A photoshoot (records beside it, no record store), its RAW Workbench and Finals, one raw, and a version 2+ named
    /// "BW" that is not the current one.
    private func versionShoot() throws -> (shoot: URL, work: URL, finals: URL, raw: URL, store: VersionStore, photo: LicencePhoto, made: PhotoVersion) {
        let shoot = root.appending(path: "shoot", directoryHint: .isDirectory)
        let work = shoot.appending(path: "originals", directoryHint: .isDirectory)
        let finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data(#"{"version":1,"id":"shoot-1","name":"Shoot"}"#.utf8).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        let raw = work.appending(path: "5DM03933.CR2")
        try Data("raw".utf8).write(to: raw)
        let store = try VersionStore.forPhotoshoot(shoot)
        let photo = LicencePhoto.identify(raw, original: raw, workingCopy: work, shootFolder: shoot)
        let made = try store.newFromOriginal(photo, document: #"{"a":1}"#, name: "BW")
        try store.setCurrent(photo, VersionFile.mainID)
        return (shoot, work, finals, raw, store, photo, made)
    }

    func testUpdateFinalsJudgesAVersionsFinalByItsOwnSettingsAndRemakesItFromThatVersionUnderItsOwnName() throws {
        let saved = RecordStore.current
        RecordStore.current = nil
        defer { RecordStore.current = saved }
        let s = try versionShoot()
        let final = s.finals.appending(path: "Shoot 5DM03933-bw.jpg")
        try Data("jpeg".utf8).write(to: final)
        var record = FinalsRecord.entry(for: s.raw, workingCopy: s.work, source: .lightTable)
        (record.finalStamp, record.settingsHash, record.engineVersion, record.version) = (try XCTUnwrap(FileStamp.of(final)), s.made.edit.settingsHash,
                                                                                         PreviewKey.engineVersion, s.made.id)
        try FinalsRecord.write([final.lastPathComponent: record], in: s.shoot, finals: s.finals, photoshoot: "shoot-1")
        let place = FinalsExport.Place(shootFolder: s.shoot, workingCopy: s.work, photoshoot: "shoot-1", shootName: "Shoot")
        func status() -> FinalStatus? {
            FinalsWatch.read(finalsFolder: s.finals, workingCopy: s.work, shootFolder: s.shoot, photoshoot: "shoot-1", record: false)
                .statuses[final.lastPathComponent]
        }

        XCTAssertEqual(status()?.state, .current, "as made from its version")
        // Version 1's sidecar changes: a version's final is still never judged by it.
        try Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>".utf8).write(to: s.work.appending(path: "5DM03933.xmp"))
        XCTAssertEqual(status()?.state, .current)
        XCTAssertEqual(FinalsExport.planUpdate(finals: s.finals, place: place, only: nil).summary, "Every final is up to date.")

        // The version is edited again (while not the current one): its final is out of date and counted.
        try s.store.save(s.photo, s.made.id, document: #"{"a":2}"#, expected: s.made.revision)
        let stale = try XCTUnwrap(status())
        XCTAssertEqual(stale.state, .stale)
        XCTAssertEqual(stale.version, s.made.id)
        XCTAssertEqual(stale.madeFrom?.edit.document, #"{"a":2}"#)
        XCTAssertEqual(FinalsSync.staleCount([final.lastPathComponent: stale], only: nil), 1)

        // Update finals remakes it from that version, under its own name; nothing is left for Lightroom or noted.
        let plan = FinalsExport.planUpdate(finals: s.finals, place: place, only: nil)
        XCTAssertNil(plan.summary)
        XCTAssertEqual(plan.export, [s.raw])
        XCTAssertEqual(plan.names, [final.lastPathComponent])
        XCTAssertEqual(plan.versions[final.lastPathComponent]?.id, s.made.id)
        XCTAssertEqual(plan.versions[final.lastPathComponent]?.edit.document, #"{"a":2}"#)
        XCTAssertEqual(plan.notes, [])

        // A deleted version's final is left alone (unknown), never remade from version 1.
        try s.store.delete(s.photo, s.made.id)
        XCTAssertEqual(status()?.state, .unknown)
        XCTAssertNil(status()?.madeFrom)
        XCTAssertEqual(FinalsExport.planUpdate(finals: s.finals, place: place, only: nil).summary, "Every final is up to date.")
    }

    func testAVersionsFinalWithNoRecordedHashOrAnotherEngineIsJudgedLikeVersionOnes() throws {
        let saved = RecordStore.current
        RecordStore.current = nil
        defer { RecordStore.current = saved }
        let s = try versionShoot()
        let final = s.finals.appending(path: "5DM03933-bw.jpg")
        try Data("jpeg".utf8).write(to: final)
        var record = FinalsRecord.entry(for: s.raw, workingCopy: s.work, source: .lightTable)
        (record.finalStamp, record.version) = (try XCTUnwrap(FileStamp.of(final)), s.made.id)
        let finder = FinalsSync.versionFinder(shootFolder: s.shoot, workingCopy: s.work)
        func state(_ r: FinalRecord) -> FinalState? {
            FinalsSync.statuses(finals: [final], originals: [s.raw], workingCopy: s.work, records: [final.lastPathComponent: r], versions: finder)[final.lastPathComponent]?.state
        }
        XCTAssertEqual(state(record), .unknown, "no hash recorded: nothing to judge by, left alone")
        (record.settingsHash, record.engineVersion) = (s.made.edit.settingsHash, "older-engine")
        XCTAssertEqual(state(record), .stale, "another engine made it")
        record.engineVersion = PreviewKey.engineVersion
        XCTAssertEqual(state(record), .current)
        try Data("raw, replaced".utf8).write(to: s.raw)
        XCTAssertEqual(state(record), .stale, "its original changed")
        XCTAssertEqual(FinalsSync.statuses(finals: [final], originals: [s.raw], workingCopy: s.work, records: [final.lastPathComponent: record])[final.lastPathComponent]?.state,
                       .unknown, "no versions to read: as before")
    }

    // MARK: MCP-SWAP-FINALS

    /// Main's edit as LightTable writes it: the document in `lc:settings`.
    private func writeMain(_ document: String, beside raw: URL) throws {
        let packet = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/">
        <lc:settings>\(document)</lc:settings>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(packet.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
    }

    private func saveVersion(_ s: (shoot: URL, work: URL, finals: URL, raw: URL, store: VersionStore, photo: LicencePhoto, made: PhotoVersion),
                             _ id: String, _ document: String) throws {
        try s.store.save(s.photo, id, document: document, expected: try s.store.version(s.photo, id).revision)
    }

    /// A make main swap as `artemisMakeMain` leaves it: main's document and the version's, each in the other's place.
    private func swap(_ s: (shoot: URL, work: URL, finals: URL, raw: URL, store: VersionStore, photo: LicencePhoto, made: PhotoVersion),
                      main: String, with id: String) throws {
        let theirs = try s.store.version(s.photo, id).edit.document
        try saveVersion(s, id, main)
        try writeMain(theirs, beside: s.raw)
    }

    /// One final per (name, version id or nil for main), each recorded as made from that version's edit as it is now.
    private func finalsMade(_ s: (shoot: URL, work: URL, finals: URL, raw: URL, store: VersionStore, photo: LicencePhoto, made: PhotoVersion),
                            _ made: [(String, String?)]) throws -> [String: FinalRecord] {
        var rows: [String: FinalRecord] = [:]
        for (name, version) in made {
            let final = s.finals.appending(path: name)
            try Data("jpeg \(name)".utf8).write(to: final)
            var row = FinalsRecord.entry(for: s.raw, workingCopy: s.work, source: .lightTable)
            (row.finalStamp, row.engineVersion, row.version) = (try XCTUnwrap(FileStamp.of(final)), PreviewKey.engineVersion, version)
            row.settingsHash = try version.map { try s.store.version(s.photo, $0).edit.settingsHash }
                ?? FinalsRecord.settingsHash(sidecar: LightCraft.sidecar(of: s.raw))
            rows[name] = row
        }
        return rows
    }

    private func statuses(_ s: (shoot: URL, work: URL, finals: URL, raw: URL, store: VersionStore, photo: LicencePhoto, made: PhotoVersion),
                          _ rows: [String: FinalRecord]) -> [String: FinalStatus] {
        FinalsSync.statuses(finals: rows.keys.sorted().map { s.finals.appending(path: $0) }, originals: [s.raw], workingCopy: s.work, records: rows,
                            versions: FinalsSync.versionFinder(shootFolder: s.shoot, workingCopy: s.work))
    }

    func testMainsAndAVersionsHashesShareOneLookAndARelabelPutsItInTheOthersForm() throws {
        let s = try versionShoot()
        try writeMain(#"{"a":1}"#, beside: s.raw)
        let main = try XCTUnwrap(FinalsRecord.settingsHash(sidecar: LightCraft.sidecar(of: s.raw)))
        XCTAssertEqual(FinalsSync.look(main), FinalsSync.look(s.made.edit.settingsHash), "the same document text is the same look")
        XCTAssertNotEqual(main, s.made.edit.settingsHash)
        XCTAssertNil(FinalsSync.look("crs:0123"))
        XCTAssertNil(FinalsSync.look("none"))
        var row = FinalsRecord.entry(for: s.raw, workingCopy: s.work, source: .lightTable)
        row.settingsHash = "lc:abc grain:def"
        let moved = FinalsSync.relabelled(row, to: s.made.id)
        XCTAssertEqual(moved.version, s.made.id)
        XCTAssertEqual(moved.settingsHash, "v:abc grain:def", "Film Grain goes with the look")
        let back = FinalsSync.relabelled(moved, to: VersionFile.mainID)
        XCTAssertNil(back.version)
        XCTAssertEqual(back.settingsHash, "lc:abc grain:def")
    }

    func testAThreeWaySwapRelabelsOnlyThePairAndATrueEditIsStillRemade() throws {
        let s = try versionShoot()
        try writeMain(#"{"a":0}"#, beside: s.raw)
        let colour = try s.store.newFromOriginal(s.photo, document: #"{"a":3}"#, name: "Colour")
        let rows = try finalsMade(s, [("m.jpg", nil), ("bw.jpg", s.made.id), ("c.jpg", colour.id)])
        XCTAssertTrue(statuses(s, rows).values.allSatisfy { $0.state == .current })

        // Colour made main: main's and Colour's finals each show the other; BW's is untouched.
        try swap(s, main: #"{"a":0}"#, with: colour.id)
        var seen = statuses(s, rows)
        XCTAssertEqual(seen["m.jpg"]?.state, .current)
        XCTAssertEqual(seen["m.jpg"]?.swappedTo, colour.id)
        XCTAssertEqual(seen["m.jpg"]?.version, colour.id)
        XCTAssertEqual(seen["c.jpg"]?.state, .current)
        XCTAssertEqual(seen["c.jpg"]?.swappedTo, VersionFile.mainID)
        XCTAssertNil(seen["c.jpg"]?.version)
        XCTAssertEqual(seen["bw.jpg"], FinalStatus(original: s.raw, state: .current, madeByLightTable: true, version: s.made.id, madeFrom: try s.store.version(s.photo, s.made.id)))
        var plan = FinalsSync.plan(seen, only: ["bw.jpg"])
        XCTAssertEqual(plan.relabel, ["m.jpg": colour.id, "c.jpg": VersionFile.mainID], "the whole pair, whatever was named")
        XCTAssertEqual(plan.export, [])

        // BW edited at the same time: it is still remade from BW; the pair still only relabelled.
        try saveVersion(s, s.made.id, #"{"a":9}"#)
        seen = statuses(s, rows)
        plan = FinalsSync.plan(seen, only: nil)
        XCTAssertEqual(plan.names, ["bw.jpg"])
        XCTAssertEqual(plan.versions["bw.jpg"]?.edit.document, #"{"a":9}"#)
        XCTAssertEqual(plan.relabel.count, 2)

        // Colour (main's old look now) edited again: no longer a swap, so both are remade as before.
        try saveVersion(s, colour.id, #"{"a":5}"#)
        plan = FinalsSync.plan(statuses(s, rows), only: nil)
        XCTAssertEqual(plan.relabel, [:])
        XCTAssertEqual(plan.names, ["bw.jpg", "c.jpg", "m.jpg"])
    }

    func testASwapWithOneFinalMissingIsRemadeAsBeforeAndASwapDoneTwiceIsCurrent() throws {
        let s = try versionShoot()
        try writeMain(#"{"a":0}"#, beside: s.raw)
        let rows = try finalsMade(s, [("m.jpg", nil), ("bw.jpg", s.made.id)])
        let mainOnly = rows.filter { $0.key == "m.jpg" }

        try swap(s, main: #"{"a":0}"#, with: s.made.id)
        // Only main's final: its look moved to BW with nothing coming back, so main's final is remade, never moved away.
        let alone = statuses(s, mainOnly)
        XCTAssertEqual(alone["m.jpg"]?.state, .stale)
        XCTAssertNil(alone["m.jpg"]?.swappedTo)
        XCTAssertEqual(FinalsSync.plan(alone, only: nil).names, ["m.jpg"])

        // Another engine made the pair: judged as before, remade.
        var older = rows
        for name in older.keys { older[name]?.engineVersion = "older-engine" }
        XCTAssertEqual(FinalsSync.plan(statuses(s, older), only: nil).relabel, [:])

        // Swapped back before Update finals: each is its own again, nothing to do.
        try swap(s, main: #"{"a":1}"#, with: s.made.id)
        let twice = statuses(s, rows)
        XCTAssertTrue(twice.values.allSatisfy { $0.state == .current && $0.swappedTo == nil })
        XCTAssertEqual(FinalsSync.plan(twice, only: nil), FinalsSync.Plan())
    }

    func testADeliveryOfAVersionNamesItAndVersionOnesIsWrittenAsBefore() throws {
        let photo = LicencePhoto(hash: "0123abcd", path: "/s/5DM03933.CR2")
        var photos: [String: Any] = ["0123abcd": ["paths": ["/s/5DM03933.CR2"], "licences": [["id": "l1"]]]]
        _ = try LicenceFile.deliver([.init(photo: photo, channel: "Export", destination: "/out/5DM03933-agencia.jpg", version: "8f2c"),
                                     .init(photo: photo, channel: "Export", destination: "/out/5DM03933.jpg", version: VersionFile.mainID)],
                                    into: &photos, day: "2026-12-04")
        let places = (((photos["0123abcd"] as? [String: Any])?["licences"] as? [[String: Any]])?.first?["publishedWhere"] as? [[String: Any]]) ?? []
        XCTAssertEqual(places.count, 1, "one entry per record per run, as before")
        XCTAssertEqual(places.first?["version"] as? String, "8f2c")
        var once: [String: Any] = ["0123abcd": ["paths": [], "licences": [["id": "l1"]]]]
        _ = try LicenceFile.deliver([.init(photo: photo, channel: "Export", destination: "/out/5DM03933.jpg")], into: &once, day: "2026-12-04")
        let first = (((once["0123abcd"] as? [String: Any])?["licences"] as? [[String: Any]])?.first?["publishedWhere"] as? [[String: Any]])?.first
        XCTAssertNil(first?["version"])
    }

    // MARK: The real engine

    private static func raf() throws -> URL {
        let path = ProcessInfo.processInfo.environment["LT_RAF_SAMPLE"] ?? TestSamples.folder + "/lt-raf-sample/DSCF6996.RAF"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no sample at \(path): set LT_RAF_SAMPLE")
        return URL(fileURLWithPath: path)
    }

    /// A Lightroom sidecar with `crs:` only: what the version must never change.
    private static let sidecarText = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        crs:Exposure2012="+0.85" crs:HasCrop="True" crs:CropTop="0.1"/>
     </rdf:RDF>
    </x:xmpmeta>
    """

    /// `document` with the crop set to the middle half of the frame each way.
    private static func cropped(_ document: String) throws -> String {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(document.utf8), options: .mutableContainers) as? NSMutableDictionary)
        object.setValue(["rect": ["x0": 0.25, "y0": 0.25, "x1": 0.75, "y1": 0.75], "angle": 0], forKeyPath: "crop.geometry")
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    func testARealVersionSessionAndItsFinalUseItsOwnCropAndLeaveTheSidecarAsItWas() async throws {
        let sample = try Self.raf()
        let shoot = root.appending(path: "shoot", directoryHint: .isDirectory)
        let work = shoot.appending(path: "originals", directoryHint: .isDirectory)
        let finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        let raw = work.appending(path: "DSCF6996.RAF")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        let sidecar = work.appending(path: "DSCF6996.xmp")
        try Data(Self.sidecarText.utf8).write(to: sidecar)
        let sidecarBefore = try Data(contentsOf: sidecar)
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let exposure = try XCTUnwrap(catalogue["light.exposure"])

        let photo = LicencePhoto(hash: "feedface", path: raw.path)
        let store = VersionStore(url: shoot.appending(path: VersionFile.fileName))
        let made = try store.newFromOriginal(photo, document: try Self.cropped(try await engine.untouchedSettings(of: raw)), name: "Agencia")

        // The session, on the linked-in engine's own answers.
        let target = VersionTarget(store: store, photo: photo, id: made.id)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: .embedded(engine, catalogue: catalogue, idle: .seconds(600)),
                                                version: target) { XCTFail("not asked"); return false }
        let session = try XCTUnwrap(opened)
        XCTAssertEqual(EditGeometry(settings: try XCTUnwrap(session.document), source: CGSize(width: 1, height: 1))?.crop.width ?? 0, 0.5, accuracy: 1e-9,
                       "opened with its own crop")
        session.edit { $0.set(exposure, to: 0.6) }
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let closed = await session.close()
        XCTAssertTrue(closed)
        let saved = try store.version(photo, made.id)
        XCTAssertEqual(saved.revision, 1)
        let savedDocument = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(saved.edit.document.utf8)) as? NSDictionary)
        XCTAssertEqual(savedDocument.value(forKeyPath: "crop.geometry.rect.x0") as? Double ?? 0, 0.25, accuracy: 1e-9, "its crop kept")
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore)

        // Its grid preview.
        let preview = try XCTUnwrap(DevelopedPreviews.url(of: raw, version: saved, key: "DSCF6996.RAF", in: root))
        try await engine.develop(raw, document: saved.edit.document, to: preview, maxPixelSize: 256)
        let previewSize = try XCTUnwrap(Self.size(preview))
        XCTAssertEqual(Double(previewSize.width) / Double(previewSize.height), 4000.0 / 6000.0, accuracy: 0.02, "the cropped frame keeps its shape")

        // Its final.
        let place = FinalsExport.Place(shootFolder: shoot, workingCopy: work, photoshoot: "shoot-1")
        let exporter = EmbeddedFinalExporter.forFinals(engine: engine, protectedFolders: [])
        let (outcome, written) = await FinalsExport.exportVersion(raw, version: saved, finals: finals, place: place, exporter: exporter)
        if case let .failed(reason) = outcome { XCTFail(reason) }
        XCTAssertEqual(written?.lastPathComponent, "DSCF6996-agencia.jpg")
        let size = try XCTUnwrap(Self.size(try XCTUnwrap(written)))
        let longSide = try XCTUnwrap(VersionSizeRule.longSide(document: saved.edit.document, source: CGSize(width: 6000, height: 4000)))
        XCTAssertEqual(max(size.width, size.height), longSide, accuracy: 2, "the version's own crop: about 3000 px of 6000")
        let row = try XCTUnwrap(FinalsRecord.read(in: shoot).records["DSCF6996-agencia.jpg"])
        XCTAssertEqual(row.version, made.id)
        XCTAssertEqual(row.settingsHash, "v:" + saved.edit.documentDigest)
        XCTAssertEqual(row.engine, EmbeddedFinalExporter.finalsEngine)

        // A second export never replaces the first.
        let (_, again) = await FinalsExport.exportVersion(raw, version: saved, finals: finals, place: place, exporter: exporter)
        XCTAssertNil(again, "numbered, so not recorded under the name")
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "DSCF6996-agencia-2.jpg").path))

        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore, "the sidecar's bytes after the session, the preview and two exports")
        XCTAssertFalse(fm.fileExists(atPath: NeuralPatchStore.folder(for: sidecar).path))
    }

    func testARealUpdateFinalsRemakesAnAlternatesFinalFromItsOwnEditInPlace() async throws {
        let sample = try Self.raf()
        let saved = RecordStore.current
        RecordStore.current = nil
        defer { RecordStore.current = saved }
        let shoot = root.appending(path: "shoot", directoryHint: .isDirectory)
        let work = shoot.appending(path: "originals", directoryHint: .isDirectory)
        let finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data(#"{"version":1,"id":"shoot-1","name":"Shoot"}"#.utf8).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        let raw = work.appending(path: "DSCF6996.RAF")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        let sidecar = work.appending(path: "DSCF6996.xmp")
        try Data(Self.sidecarText.utf8).write(to: sidecar)
        let sidecarBefore = try Data(contentsOf: sidecar)
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let store = try VersionStore.forPhotoshoot(shoot)
        let photo = LicencePhoto.identify(raw, original: raw, workingCopy: work, shootFolder: shoot)
        let made = try store.newFromOriginal(photo, document: try await engine.untouchedSettings(of: raw), name: "BW")
        try store.setCurrent(photo, VersionFile.mainID)

        let place = FinalsExport.Place(shootFolder: shoot, workingCopy: work, photoshoot: "shoot-1")
        let exporter = EmbeddedFinalExporter.forFinals(engine: engine, protectedFolders: [])
        let (_, written) = await FinalsExport.exportVersion(raw, version: made, finals: finals, place: place, exporter: exporter)
        let final = try XCTUnwrap(written)
        XCTAssertEqual(final.lastPathComponent, "DSCF6996-bw.jpg")
        let before = try Data(contentsOf: final)

        // Retouch the alternate (cropped to half), then Update finals.
        let edited = try Self.cropped(made.edit.document)
        try store.save(photo, made.id, document: edited, expected: made.revision)
        let update = FinalsExport()
        await update.update(finals: finals, place: place, only: nil, settings: LightCraftSettings(), runner: LightCraft.runner,
                            exists: { _ in true }, maker: .engine(exporter))
        XCTAssertEqual(update.failures, [])
        XCTAssertTrue(update.summary.hasPrefix("Exported 1"), update.summary)
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "DSCF6996-bw-2.jpg").path), "replaced in place, never numbered")
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "DSCF6996.jpg").path), "never remade from version 1")
        XCTAssertNotEqual(try Data(contentsOf: final), before)
        XCTAssertNotNil(try Self.times(final).profile, "ALT-EXPORT-TIME: the remade alternate's final keeps its ICC profile")
        XCTAssertTrue(try Self.hasXMP(final), "and its XMP")
        let size = try XCTUnwrap(Self.size(final))
        let longSide = try XCTUnwrap(VersionSizeRule.longSide(document: edited, source: CGSize(width: 6000, height: 4000)))
        XCTAssertEqual(max(size.width, size.height), longSide, accuracy: 2, "made with the alternate's own new crop")
        let row = try XCTUnwrap(FinalsRecord.read(in: shoot, finals: finals).records["DSCF6996-bw.jpg"])
        XCTAssertEqual(row.version, made.id)
        XCTAssertEqual(row.settingsHash, VersionEdit(document: edited).settingsHash)
        let statuses = FinalsSync.statuses(finalsFolder: finals, workingCopy: work, records: FinalsRecord.read(in: shoot, finals: finals).records,
                                           versions: FinalsSync.versionFinder(shootFolder: shoot, workingCopy: work))
        XCTAssertEqual(statuses["DSCF6996-bw.jpg"]?.state, .current)
        XCTAssertEqual(store.image(photo).currentID, VersionFile.mainID, "the current version is left as it was")
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore)
    }

    /// ALT-EXPORT-TIME: (DateTimeOriginal, SubSecTimeOriginal, DateTimeDigitized, SubSecTimeDigitized, ModifyDate,
    /// SubSecTime) as the file carries them, and its ICC profile's name.
    private static func times(_ url: URL) throws -> (original: String?, subSec: String?, digitized: String?, digitizedSubSec: String?,
                                                     modify: String?, modifySubSec: String?, profile: String?) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        return (exif[kCGImagePropertyExifDateTimeOriginal] as? String, exif[kCGImagePropertyExifSubsecTimeOriginal] as? String,
                exif[kCGImagePropertyExifDateTimeDigitized] as? String, exif[kCGImagePropertyExifSubsecTimeDigitized] as? String,
                tiff[kCGImagePropertyTIFFDateTime] as? String, exif[kCGImagePropertyExifSubsecTime] as? String,
                properties[kCGImagePropertyProfileName] as? String)
    }

    private static func hasXMP(_ url: URL) throws -> Bool {
        try Data(contentsOf: url).range(of: Data("http://ns.adobe.com/xap/1.0/".utf8)) != nil
    }

    func testARealAlternatesExportCarriesALaterCaptureTimeThanMainsAndMainKeepsTheOriginalsOwn() async throws {
        let sample = try Self.raf()
        let work = root.appending(path: "originals", directoryHint: .isDirectory)
        let out = root.appending(path: "Exports", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let raw = work.appending(path: "DSCF6996.RAF")
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        let rawBefore = try Data(contentsOf: raw)
        let engine = try EmbeddedRenderEngine(configFolder: root.appending(path: "config", directoryHint: .isDirectory))
        let bw = version(try await engine.untouchedSettings(of: raw), name: "BW")
        let exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(format: .jpeg), protectedFolders: [])

        func made(_ exporter: EmbeddedFinalExporter, _ name: String) async throws -> URL {
            let (outcome, written) = await exporter.exportWritten(raw, to: out.appending(path: name), expecting: nil, metadata: .none)
            if case let .failed(reason) = outcome { XCTFail(reason) }
            return try XCTUnwrap(written)
        }
        let mainFile = try await made(exporter, "main.jpg")
        let firstFile = try await made(exporter.forVersion(bw, alternate: 1), "bw.jpg")
        let main = try Self.times(mainFile)
        let first = try Self.times(firstFile)
        let second = try Self.times(try await made(exporter.forVersion(bw, alternate: 2), "bw-second.jpg"))
        XCTAssertNotNil(main.profile, "the engine's JPEG carries an ICC profile")
        XCTAssertEqual(first.profile, main.profile, "the times are moved without losing the profile")
        XCTAssertEqual(try Self.hasXMP(firstFile), try Self.hasXMP(mainFile), "nor the XMP")

        let rawTimes = try Self.times(raw)
        let taken = try XCTUnwrap(main.original, "the engine writes DateTimeOriginal")
        XCTAssertEqual(taken, rawTimes.original, "Main carries the original's own capture time, unmoved")
        for (alternate, ms) in [(first, 100), (second, 110)] {
            let want = try XCTUnwrap(CaptureTimeOffset.shifted(dateTimeOriginal: taken, subSec: main.subSec, byMilliseconds: ms))
            XCTAssertEqual(alternate.original, want.dateTime, "+\(ms) ms")
            XCTAssertEqual(alternate.subSec, want.subSec, "+\(ms) ms")
            if let digitized = main.digitized {
                let wantDigitized = try XCTUnwrap(CaptureTimeOffset.shifted(dateTimeOriginal: digitized, subSec: main.digitizedSubSec, byMilliseconds: ms))
                XCTAssertEqual(alternate.digitized, wantDigitized.dateTime, "DateTimeDigitized +\(ms) ms")
                XCTAssertEqual(alternate.digitizedSubSec, wantDigitized.subSec, "SubSecTimeDigitized +\(ms) ms")
            }
            if let modify = main.modify {
                let wantModify = try XCTUnwrap(CaptureTimeOffset.shifted(dateTimeOriginal: modify, subSec: main.modifySubSec, byMilliseconds: ms))
                XCTAssertEqual(alternate.modify, wantModify.dateTime, "ModifyDate +\(ms) ms")
                XCTAssertEqual(alternate.modifySubSec, wantModify.subSec, "SubSecTime +\(ms) ms")
            }
        }
        XCTAssertEqual(try Data(contentsOf: raw), rawBefore, "the original is only read")
    }

    private static func size(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }
}
