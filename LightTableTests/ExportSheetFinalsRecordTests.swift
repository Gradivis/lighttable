//
//  ExportSheetFinalsRecordTests.swift
//  LightTableTests
//
//  LT-EXPORT-ROWS, from the caller: a photoshoot's export from the Export sheet into its own Finals folder gets a
//  finals.json row (source "export") with what made it, so FinalMeta and Update finals know its RAW and version without
//  guessing from the name. Update finals never remakes such a final (one note), Adopt leaves it alone, and the backfill
//  records finals the sheet made before this slice, writing only finals.json. A throwaway photoshoot "Juniper" whose
//  RAWs and finals are a few bytes (never photos), and a stand-in runner that writes the file the engine would. Every
//  file is under this run's own temporary folder. Nothing is deleted.
//

import LightTableKit
import XCTest

@MainActor
final class ExportSheetFinalsRecordTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var savedStore: RecordStore?

    override func setUpWithError() throws {
        savedStore = RecordStore.current
        RecordStore.current = nil
        // The real path, so listed files and recorded keys agree (/var is a link to /private/var).
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableExportRows/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        RecordStore.current = savedStore
    }

    // MARK: Set-up

    private struct Fixture {
        var shoot: URL
        var work: URL
        var finals: URL
        var record: PhotoshootRecord
        var raw: URL
        var other: URL
        var bw: PhotoVersion
        var place: FinalsPlace
    }

    /// A photoshoot "Juniper" with two RAWs in its RAW Workbench (no sidecars) and a version 2+ named "BW" of the first.
    private func juniper() throws -> Fixture {
        let shoot = root.appending(path: "Juniper", directoryHint: .isDirectory)
        let work = root.appending(path: "Bench/Juniper", directoryHint: .isDirectory)
        let finals = shoot.appending(path: "Finals", directoryHint: .isDirectory)
        for folder in [work, finals] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let json: [String: Any] = ["version": 1, "id": "photoshoot-juniper", "name": "Juniper", "finalsPath": finals.path, "photoDumpPath": work.path]
        try JSONSerialization.data(withJSONObject: json).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        let raw = work.appending(path: "DSC01234.ARW"), other = work.appending(path: "DSC05678.ARW")
        for file in [raw, other] {
            try Data("raw".utf8).write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: file.path)
        }
        let store = try VersionStore.forPhotoshoot(shoot)
        let bw = try store.newFromOriginal(LicencePhoto.identify(raw, original: raw, workingCopy: work, shootFolder: shoot), document: #"{"a":1}"#, name: "BW")
        let record = PhotoshootRecord(json: json)
        let place = FinalsPlace(shootFolder: shoot, workingCopy: work, photoshoot: "photoshoot-juniper", finals: FinalsVersions.folders(of: record))
        return Fixture(shoot: shoot, work: work, finals: finals, record: record, raw: raw, other: other, bw: bw, place: place)
    }

    private func ask(_ f: Fixture, files: [URL]? = nil, versions: [URL: PhotoVersion] = [:], place: Bool = true) -> ExportAsk {
        var ask = ExportAsk(files: files ?? [f.raw], persona: "dinidh", startFolder: f.finals, protectedFolders: [f.work], album: "Juniper",
                            versions: versions, shootName: "Juniper")
        ask.finalsPlace = place ? f.place : nil
        return ask
    }

    /// As the engine does: the file named as the sheet names it, a taken name getting the next free number.
    nonisolated private static func write(_ folder: URL, _ name: String) -> ExportResult {
        let target = ExportWriteGuard.freeTarget(for: folder.appending(path: name)) ?? folder.appending(path: name)
        return (try? Data("made \(name)".utf8).write(to: target)) == nil ? .failed("not written") : .done
    }

    private func model(_ ask: ExportAsk, before: @escaping @Sendable (URL) -> Void = { _ in }) -> ExportSheetModel {
        ExportSheetModel(request: ask, preferences: PreferencesStore(folder: nil), year: 2031, runner: { original, folder, settings, _, _ in
            let name = ExportFileName.name(of: original, versionName: nil, settings: settings)
            before(folder.appending(path: name))
            return Self.write(folder, name)
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none },
        printRunner: { original, folder, settings, _, _, _ in
            Self.write(folder, ExportFileName.name(of: original, versionName: nil, settings: settings))
        }, versionRunner: { original, version, folder, settings, _, _, _, _ in
            Self.write(folder, ExportFileName.name(of: original, versionName: version.name, settings: settings))
        }, versionCheck: { _, _ in .none })
    }

    private func run(_ m: ExportSheetModel, into folder: URL, format: ExportSettings.Format = .png) async throws -> ExportSummary {
        m.format = format
        m.chooseDestination(folder)
        await m.settled()
        await m.run()
        guard case let .finished(summary) = m.phase else { throw ToolError("not finished: \(m.phase)") }
        return summary
    }

    private func rows(_ f: Fixture, finals: URL? = nil) -> [String: FinalRecord] {
        FinalsRecord.read(in: f.shoot, finals: finals ?? f.finals).records
    }

    private func recordsFileExists(_ f: Fixture) -> Bool { fm.fileExists(atPath: FinalsRecord.url(in: f.shoot, finals: f.finals).path) }

    /// A few bytes at `name` in the Finals folder, written now.
    @discardableResult
    private func final(_ name: String, in f: Fixture) throws -> URL {
        let url = f.finals.appending(path: name)
        try Data("not a photo".utf8).write(to: url)
        return url
    }

    private func attributes(_ url: URL) throws -> (Data, Date?) {
        (try Data(contentsOf: url), try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    // MARK: The Export sheet's row

    func testAPNGExportedIntoFinalsGetsAnExportRowWithWhatMadeIt() async throws {
        let f = try juniper()
        let m = model(ask(f))
        let summary = try await run(m, into: f.finals)
        XCTAssertEqual(summary.exported, 1)
        XCTAssertEqual(summary.noted, [], "a row written says nothing")
        let target = try XCTUnwrap(m.plan.first?.target)
        XCTAssertEqual(target.lastPathComponent, "Juniper-DSC01234.png")
        XCTAssertEqual(Array(m.recordable.keys), [target])

        let row = try XCTUnwrap(rows(f)["Juniper-DSC01234.png"])
        XCTAssertEqual(row.source, .export)
        XCTAssertEqual(row.format, "png")
        XCTAssertEqual(row.bitDepth, 16, "the sheet's PNG")
        XCTAssertNil(row.longEdge, "full size")
        XCTAssertNil(row.quality, "a PNG has no quality")
        XCTAssertEqual(row.original, "DSC01234.ARW")
        XCTAssertNil(row.version)
        XCTAssertEqual(row.settingsHash, FinalsRecord.settingsHash(sidecar: nil))
        XCTAssertEqual(row.engineVersion, PreviewKey.engineVersion)
        XCTAssertTrue(row.finalStamp.same(FileStamp.of(target)), "the final as written")
        let json = try XCTUnwrap((JSONFile.read(FinalsRecord.url(in: f.shoot))?["finals"] as? [String: Any])?["Juniper-DSC01234.png"] as? [String: Any])
        XCTAssertEqual(json["source"] as? String, "export")
        XCTAssertNil(json["quality"], "written only when set")
    }

    func testAJPEGRowKeepsItsQualityAndLongEdge() async throws {
        let f = try juniper()
        let m = model(ask(f))
        m.fullSize = false
        m.longEdgeText = "2048"
        m.quality = 90
        _ = try await run(m, into: f.finals, format: .jpeg)
        let row = try XCTUnwrap(rows(f)["Juniper-DSC01234.jpg"])
        XCTAssertEqual(row.format, "jpeg")
        XCTAssertEqual(row.quality, 90)
        XCTAssertEqual(row.longEdge, 2048)
        XCTAssertEqual(row.bitDepth, 8)
    }

    func testAVersionTwoLineRecordsItsVersionAndItsOwnHash() async throws {
        let f = try juniper()
        _ = try await run(model(ask(f, versions: [f.raw: f.bw])), into: f.finals)
        let (name, row) = try XCTUnwrap(rows(f).first)
        XCTAssertTrue(name.hasPrefix("Juniper-DSC01234-"), name)
        XCTAssertEqual(row.version, f.bw.id)
        XCTAssertEqual(row.settingsHash, f.bw.edit.settingsHash)
        XCTAssertTrue(row.settingsHash?.hasPrefix("v:") ?? false)
        XCTAssertEqual(row.source, .export)
    }

    func testAFinalOneLevelDownIsKeyedAsTheFinalsFolderKeysIt() async throws {
        let f = try juniper()
        let m = model(ask(f))
        m.subfolder = "Web"
        _ = try await run(m, into: f.finals)
        XCTAssertEqual(Array(rows(f).keys), ["Web/Juniper-DSC01234.png"])
    }

    func testExportsOutsideFinalsTheLowResCopyPrintAndGalleryExportsWriteNoRows() async throws {
        let f = try juniper()
        let out = root.appending(path: "Out", directoryHint: .isDirectory)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        _ = try await run(model(ask(f)), into: out)
        XCTAssertFalse(recordsFileExists(f), "outside Finals")

        var print = ask(f)
        print.forPrint = true
        let printing = model(print)
        printing.chooseDestination(f.finals)
        await printing.settled()
        await printing.run()
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: f.finals.path).contains { $0.hasSuffix(".tif") }, "the print TIFF was made")
        XCTAssertFalse(recordsFileExists(f), "a print export into Finals")

        _ = try await run(model(ask(f, place: false)), into: f.finals)
        XCTAssertFalse(recordsFileExists(f), "a gallery's request has no photoshoot to record in")

        let low = model(ask(f, files: [f.other]))
        low.alsoLowRes = true
        _ = try await run(low, into: f.finals)
        XCTAssertTrue(fm.fileExists(atPath: f.finals.appending(path: "\(ExportSheetModel.lowResFolderName)/Juniper-DSC05678.png").path))
        XCTAssertEqual(Array(rows(f).keys), ["Juniper-DSC05678.png"], "the low-res copy has no row")
    }

    func testAFileThatTookTheNameDuringTheExportGoesToANoteNotARow() async throws {
        let f = try juniper()
        let m = model(ask(f)) { target in try? Data("dropped in".utf8).write(to: target) }
        let summary = try await run(m, into: f.finals)
        XCTAssertTrue(fm.fileExists(atPath: f.finals.appending(path: "Juniper-DSC01234-2.png").path), "the export went under the next name")
        XCTAssertEqual(rows(f), [:])
        XCTAssertEqual(summary.noted.count, 1, "\(summary.noted)")
    }

    func testThePhotoshootsOwnRequestCarriesItsFinalsPlace() throws {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        try fm.createDirectory(at: root.appending(path: "Photography/Fixture Studio"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "Bench"), withIntermediateDirectories: true)
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/Places")))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Gate Test", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let place = try XCTUnwrap(library.makeExportRequest(files: [], of: shoot).finalsPlace)
        XCTAssertEqual(place.shootFolder, shoot.folder)
        XCTAssertEqual(place.photoshoot, shoot.record.id)
        XCTAssertEqual(place.finals, FinalsVersions.folders(of: shoot.record))
        XCTAssertEqual(place.workingCopy, library.originalsFolder(of: shoot))
    }

    // MARK: Update finals and Adopt

    func testUpdateFinalsNeverRemakesAStaleExportRowAndLeavesTheSameStemJPEGsRowAlone() throws {
        let f = try juniper()
        let png = try final("DSC01234.png", in: f)
        let jpg = try final("DSC01234.jpg", in: f)
        var made = FinalsExportRecord.entry(original: f.raw, version: nil, workingCopy: f.work, settings: ExportSettings(format: .png))
        made.originalStamp = FileStamp(size: 1, modified: 1)
        made.finalStamp = try XCTUnwrap(FileStamp.of(png))
        var lightTable = FinalsRecord.entry(for: f.raw, workingCopy: f.work, source: .lightTable)
        lightTable.finalStamp = try XCTUnwrap(FileStamp.of(jpg))
        (lightTable.settingsHash, lightTable.engineVersion) = (FinalsRecord.settingsHash(sidecar: nil), PreviewKey.engineVersion)
        try FinalsRecord.write(["DSC01234.png": made, "DSC01234.jpg": lightTable], in: f.shoot, photoshoot: "photoshoot-juniper")
        let before = try [png, jpg, FinalsRecord.url(in: f.shoot)].map(attributes)

        let statuses = FinalsSync.statuses(finalsFolder: f.finals, workingCopy: f.work, records: rows(f))
        XCTAssertEqual(statuses["DSC01234.png"]?.state, .stale)
        XCTAssertEqual(statuses["DSC01234.png"]?.madeByExport, true)
        XCTAssertEqual(statuses["DSC01234.png"]?.original?.lastPathComponent, "DSC01234.ARW", "from its row")
        XCTAssertEqual(statuses["DSC01234.jpg"]?.state, .current)
        XCTAssertEqual(statuses["DSC01234.jpg"]?.madeByLightTable, true)
        XCTAssertEqual(FinalsSync.staleCount(statuses, only: nil), 0, "not something Update finals acts on")

        let plan = FinalsExport.planUpdate(finals: f.finals, place: FinalsExport.Place(shootFolder: f.shoot, workingCopy: f.work, photoshoot: "photoshoot-juniper"), only: nil)
        XCTAssertEqual(plan.export, [])
        XCTAssertEqual(plan.notes, [FinalsSync.exportSheetNote(1)])
        XCTAssertNil(plan.summary)
        XCTAssertFalse(plan.notes[0].contains("shoot ") || plan.notes[0].lowercased().contains("import"))
        for (url, was) in zip([png, jpg, FinalsRecord.url(in: f.shoot)], before) {
            let now = try attributes(url)
            XCTAssertEqual(now.0, was.0, url.lastPathComponent)
            XCTAssertEqual(now.1, was.1, url.lastPathComponent)
        }
    }

    func testAdoptLeavesExportRowsAndNonJPEGsAlone() throws {
        let f = try juniper()
        try final("DSC01234.png", in: f)
        let recorded = try final("DSC05678.jpg", in: f)
        var row = FinalsExportRecord.entry(original: f.other, version: nil, workingCopy: f.work, settings: ExportSettings())
        row.finalStamp = try XCTUnwrap(FileStamp.of(recorded))
        try FinalsRecord.write(["DSC05678.jpg": row], in: f.shoot, photoshoot: "photoshoot-juniper")
        try final("DSC01234.jpg", in: f)

        let adopted = FinalsAdoption.plan(finalsFolder: f.finals, workingCopy: f.work, shootFolder: f.shoot)
        XCTAssertEqual(Array(adopted.keys), ["DSC01234.jpg"], "the JPEG with no row only")
    }

    // MARK: The backfill

    func testTheBackfillDryRunWritesNothingAndApplyAddsRowsTouchingNoFinal() throws {
        let f = try juniper()
        let colour = try final("Juniper-DSC01234.png", in: f)
        let bw = try final("Juniper-DSC01234-bw.png", in: f)
        let kept = try final("Juniper-DSC05678.png", in: f)
        try final("Mystery.png", in: f)
        var existing = FinalsRecord.entry(for: f.other, workingCopy: f.work, source: .lightTable)
        existing.finalStamp = try XCTUnwrap(FileStamp.of(kept))
        try FinalsRecord.write(["Juniper-DSC05678.png": existing], in: f.shoot, photoshoot: "photoshoot-juniper")
        let keptRow = (JSONFile.read(FinalsRecord.url(in: f.shoot))?["finals"] as? [String: Any])?["Juniper-DSC05678.png"] as? NSDictionary
        let records = try attributes(FinalsRecord.url(in: f.shoot))
        let files = try [colour, bw, kept].map(attributes)

        let plan = FinalsExportRecord.backfillPlan(record: f.record, shoot: f.shoot)
        XCTAssertEqual(plan.items.map(\.name), ["Juniper-DSC01234-bw.png", "Juniper-DSC01234.png"])
        XCTAssertEqual(plan.items.map(\.original), ["DSC01234.ARW", "DSC01234.ARW"])
        XCTAssertEqual(plan.items.map(\.version), [f.bw.id, nil])
        XCTAssertEqual(plan.unresolved, ["Mystery.png"])
        XCTAssertEqual(try attributes(FinalsRecord.url(in: f.shoot)).0, records.0, "a plan writes nothing")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(FinalsExportRecord.backfill(plan, record: f.record, shoot: f.shoot, now: now), [])
        let after = rows(f)
        let row = try XCTUnwrap(after["Juniper-DSC01234-bw.png"])
        XCTAssertEqual(row.source, .export)
        XCTAssertEqual(row.version, f.bw.id)
        XCTAssertEqual(row.original, "DSC01234.ARW")
        XCTAssertEqual(row.adopted, now)
        XCTAssertNil(row.settingsHash, "judged by time, never remade")
        XCTAssertTrue(row.finalStamp.same(FileStamp.of(bw)))
        XCTAssertNotNil(after["Juniper-DSC01234.png"])
        XCTAssertNil(after["Mystery.png"])
        let keptAfter = (JSONFile.read(FinalsRecord.url(in: f.shoot))?["finals"] as? [String: Any])?["Juniper-DSC05678.png"] as? NSDictionary
        XCTAssertEqual(keptAfter, keptRow, "an existing row is untouched")
        for (url, was) in zip([colour, bw, kept], files) {
            let now = try attributes(url)
            XCTAssertEqual(now.0, was.0, url.lastPathComponent)
            XCTAssertEqual(now.1, was.1, url.lastPathComponent)
        }
        XCTAssertEqual(FinalsExportRecord.backfillPlan(record: f.record, shoot: f.shoot).items, [], "nothing left to record")

        let statuses = FinalsSync.statuses(finalsFolder: f.finals, workingCopy: f.work, records: after)
        XCTAssertEqual(statuses["Juniper-DSC01234.png"]?.madeByExport, true)
        XCTAssertNotEqual(statuses["Juniper-DSC01234.png"]?.state, .stale, "its RAW is older than it")
    }

    // MARK: FinalMeta

    func testAnExportRowBeatsTheNameMatch() throws {
        let f = try juniper()
        let url = try final("Juniper-DSC01234-bw.png", in: f)
        var row = FinalsExportRecord.entry(original: f.other, version: nil, workingCopy: f.work, settings: ExportSettings(format: .png))
        row.finalStamp = try XCTUnwrap(FileStamp.of(url))
        try FinalsRecord.write(["Juniper-DSC01234-bw.png": row], in: f.shoot, photoshoot: "photoshoot-juniper")
        let found = try XCTUnwrap(FinalMeta.finals(of: f.record, shoot: f.shoot).first)
        XCTAssertEqual(found.original, "DSC05678.ARW")
        XCTAssertNil(found.version)
    }

    func testAnOlderBuildReadsAnExportRowAsUnknown() {
        XCTAssertEqual(FinalRecord.Source(rawValue: "export"), .export)
        let json: [String: Any] = ["original": "a.ARW", "originalSize": 1, "originalModified": 1, "finalSize": 1, "finalModified": 1, "source": "later"]
        XCTAssertEqual(FinalRecord(json: json)?.source, .unknown)
    }
}
