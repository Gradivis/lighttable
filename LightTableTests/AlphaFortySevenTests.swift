//
//  AlphaFortySevenTests.swift
//  LightTableTests
//
//  Alpha 47: the alpha 46 review's carry-over fixes (a final changed during Update finals, finals.json written in
//  batches off the main actor, sidecar names in any case, gallery.json's refusals, honest plugin notes, matching a
//  final to one original) and the data-protection rules (versions, refusals, a .bak before a migration, registered
//  paths kept while offline, adopting older finals). Commands go to a recording runner; every folder is a fake one in
//  a temporary folder. The stored-file compatibility suite is CompatibilityTests.swift.
//

import XCTest

private final class Renders: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    /// Runs inside the render, before it returns, with how many renders have started.
    var during: (@Sendable (Int) async -> Void)?

    var runner: LightCraft.Runner {
        { [self] _, arguments in
            let n = lock.withLock { count += 1; return count }
            if let at = arguments.firstIndex(of: "-o") { try? Data("new".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            await during?(n)
            return ConnectionTest.Output(status: 0)
        }
    }
}

@MainActor
final class AlphaFortySevenTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private var plugin: URL { repo.appending(path: "tools/lightroom/LightTable.lrdevplugin", directoryHint: .isDirectory) }
    private let settings = LightCraftSettings()

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha47-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        try? fm.removeItem(at: root)
    }

    private func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func file(_ url: URL, _ text: String = "x", modified: TimeInterval? = nil) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path) }
        return url
    }

    /// A photoshoot's folder, its working copy and its Finals folder.
    private func photoshoot() throws -> (shoot: URL, dump: URL, finals: URL, place: FinalsExport.Place) {
        let shoot = try folder("Finals/Night market"), dump = try folder("Photo Dump/Night market"), finals = try folder("Finals/Night market/Finals")
        return (shoot, dump, finals, FinalsExport.Place(shootFolder: shoot, workingCopy: dump, photoshoot: "ps-47"))
    }

    private let lcSidecar = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/" lc:settings="{&quot;light&quot;:{&quot;exposure&quot;:0.5}}"/>\
        </rdf:RDF></x:xmpmeta>
        """

    // MARK: Part 1, item 1: a final changed during Update finals

    func testAFinalChangedWhileUpdatingIsLeftAsItIs() async throws {
        let (_, dump, finals, place) = try photoshoot()
        let original = try file(dump.appending(path: "IMG_1.JPG"), "v1", modified: 1_000)
        let renders = Renders()
        let first = FinalsExport()
        await first.run([original], finals: finals, settings: settings, runner: renders.runner, exists: { _ in true }, record: place)
        XCTAssertEqual(first.summary, "Exported 1")
        try file(original, "v2 edited", modified: 2_000)
        let target = finals.appending(path: "IMG_1.jpg")
        renders.during = { _ in try? Data("changed by hand while the render ran".utf8).write(to: target) }

        let update = FinalsExport()
        await update.update(finals: finals, place: place, only: nil, settings: settings, runner: renders.runner, exists: { _ in true })
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "changed by hand while the render ran")
        XCTAssertEqual(update.notes, ["IMG_1.jpg changed while updating, left as it is"])
        XCTAssertEqual(update.summary, "Exported 0, 1 noted")
        XCTAssertTrue(update.failures.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_1.jpg"], "no hidden render is left behind")
    }

    func testAFinalStillAsRecordedIsReplacedByUpdateFinals() async throws {
        let (_, dump, finals, place) = try photoshoot()
        let original = try file(dump.appending(path: "IMG_1.JPG"), "v1", modified: 1_000)
        let renders = Renders()
        await FinalsExport().run([original], finals: finals, settings: settings, runner: renders.runner, exists: { _ in true }, record: place)
        try file(original, "v2 edited", modified: 2_000)
        let update = FinalsExport()
        await update.update(finals: finals, place: place, only: nil, settings: settings, runner: renders.runner, exists: { _ in true })
        XCTAssertEqual(update.summary, "Exported 1")
    }

    // MARK: Part 1, item 2: finals.json in batches, crash-safe

    func testAnExportRecordsFinalsInBatchesNotOncePerFinal() async throws {
        let (shoot, dump, finals, place) = try photoshoot()
        let originals = try (1...25).map { try file(dump.appending(path: String(format: "IMG_%02d.JPG", $0))) }
        let export = FinalsExport()
        await export.run(originals, finals: finals, settings: settings, runner: Renders().runner, exists: { _ in true }, record: place)
        XCTAssertEqual(export.summary, "Exported 25")
        XCTAssertEqual(export.recordWrites, 3, "every 10 finals and once at the end, not 25 times")
        XCTAssertEqual(FinalsRecord.read(in: shoot).records.count, 25)
    }

    func testFinalsJsonIsWholeMidRunAndAStopRecordsEveryFinalMade() async throws {
        let (shoot, dump, finals, place) = try photoshoot()
        let originals = try (1...25).map { try file(dump.appending(path: String(format: "IMG_%02d.JPG", $0))) }
        let renders = Renders()
        let export = FinalsExport()
        let seen = Seen()
        // What a crash during the 15th render would leave: the file as it is on disk at that moment.
        renders.during = { n in
            if n == 15 { seen.set(try? Data(contentsOf: shoot.appending(path: FinalsRecord.fileName))) }
            if n == 18 { await MainActor.run { export.stop() } }
        }
        await export.run(originals, finals: finals, settings: settings, runner: renders.runner, exists: { _ in true }, record: place)
        let midRun = try XCTUnwrap(seen.data, "finals.json was there mid-run")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: midRun) as? [String: Any], "a whole JSON object, never half a file")
        let recorded = Set((json["finals"] as? [String: Any] ?? [:]).keys)
        let doneBefore = Set((1...14).map { String(format: "IMG_%02d.jpg", $0) })
        XCTAssertTrue(recorded.isSubset(of: doneBefore), "only finals already made")
        XCTAssertGreaterThanOrEqual(recorded.count, 10, "at most the last few missing")
        XCTAssertEqual(export.summary, "Stopped. Exported 18, 7 not started")
        XCTAssertEqual(Set(FinalsRecord.read(in: shoot).records.keys), Set((1...18).map { String(format: "IMG_%02d.jpg", $0) }),
                       "a stop records every final made")
    }

    // MARK: Part 1, item 3: sidecar names in any case

    func testASidecarInUpperCaseIsNotNotedAsUnused() throws {
        let dump = try folder("Photo Dump/Case")
        let raw = try file(dump.appending(path: "IMG_1.CR2"))
        try file(dump.appending(path: "IMG_1.XMP"), lcSidecar)
        guard fm.fileExists(atPath: dump.appending(path: "IMG_1.xmp").path) else { throw XCTSkip("the temporary folder's disk tells case apart") }
        let used = try XCTUnwrap(LightCraft.sidecar(of: raw))
        XCTAssertEqual(LightCraft.unusedSidecars(of: raw, used: used), [])
        try file(dump.appending(path: "IMG_1.JPG.xmp"), lcSidecar)
        XCTAssertEqual(LightCraft.unusedSidecars(of: raw, used: used), ["IMG_1.JPG.xmp"], "a real second sidecar is still noted")
    }

    // MARK: Part 1, item 4: gallery.json's refusals

    func testAnUnreadableGalleryJsonIsNeverOverwritten() throws {
        let finals = try folder("Gallery/Unreadable")
        let sidecar = try file(finals.appending(path: Gallery.sidecarName), "{\"name\": \"Half writ")
        let before = try Data(contentsOf: sidecar)
        let gallery = Gallery(folder: finals, scan: false)
        gallery.name = "Renamed"
        gallery.save()
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
        // Alpha 54 review B: refused before the write is tried, as the gallery was loaded from a file it couldn't read.
        XCTAssertEqual(gallery.saveProblem, Gallery.unreadSaveProblem)
    }

    func testAWhitespaceOnlyGalleryJsonIsWrittenAsEmpty() throws {
        let finals = try folder("Gallery/Blank")
        let sidecar = try file(finals.appending(path: Gallery.sidecarName), "  \n\t\n")
        let gallery = Gallery(folder: finals, scan: false)
        gallery.name = "Blank no more"
        gallery.save()
        let json = try XCTUnwrap(JSONFile.read(sidecar))
        XCTAssertEqual(json["name"] as? String, "Blank no more")
        XCTAssertEqual(json["contract_version"] as? Int, 1)
        XCTAssertNil(gallery.saveProblem)
    }

    func testAGalleryJsonWithAStringOrNewerVersionIsNeverRewritten() throws {
        for (at, version) in [("\"1\"", "string"), ("2", "newer")].enumerated() {
            let finals = try folder("Gallery/Version-\(at)")
            let sidecar = try file(finals.appending(path: Gallery.sidecarName), "{\"contract_version\": \(version.0), \"name\": \"Kept\"}")
            let before = try Data(contentsOf: sidecar)
            let gallery = Gallery(folder: finals, scan: false)
            gallery.name = "Changed"
            gallery.save()
            XCTAssertEqual(try Data(contentsOf: sidecar), before, version.1)
            XCTAssertNotNil(gallery.saveProblem, version.1)
        }
    }

    // MARK: Part 1, items 5 and 6: the plugin's notes

    func testALoneJPEGLightroomRefusesForItsRawIsANotAddedWarning() throws {
        let out = try lua("""
            local Finals = require 'Finals'
            print(Finals.notAdded('IMG_1.JPG', 'IMG_1.CR2'))
            """)
        XCTAssertEqual(out, "IMG_1.JPG not added: Lightroom treats it as the companion of IMG_1.CR2 beside it. Send IMG_1.CR2 from LightTable to add the photo\n")
        let add = try String(contentsOf: plugin.appending(path: "AddSelection.lua"), encoding: .utf8)
        XCTAssertTrue(add.contains("notAdded[#notAdded + 1] = Finals.notAdded(LrPathUtils.leafName(path), sibling)"))
        XCTAssertFalse(add.contains("leftOut[#leftOut + 1] = Finals.leftOut(LrPathUtils.leafName(path), sibling)"),
                       "never \"which makes the final\" for a raw that was not sent")
        XCTAssertTrue(add.contains("(#notAdded > 0) and 'warning' or 'info'"), "nothing added for it is a warning")
        XCTAssertTrue(add.contains("(#failed > 0 or #notAdded > 0) and 'warning' or 'info'"))
    }

    func testTheOtherCopyOfASkippedJPEGSaysTheRawMakesTheFinal() throws {
        let out = try lua("""
            local Finals = require 'Finals'
            local plan = Finals.plan({ '/d/IMG_1.JPG', '/d/IMG_1.JPG', '/d/IMG_1.CR2' },
              { { virtual = false, name = '' }, { virtual = true, name = 'Copy 1' }, { virtual = false, name = '' } })
            for _, n in ipairs(plan.notes) do print('note', n) end
            for _, s in ipairs(plan.skipped) do print('skipped', Finals.skipNote(s.name, s.raw, true)) end
            print(#plan.export)
            """)
        XCTAssertEqual(out, """
            skipped\tIMG_1.JPG skipped: IMG_1.CR2 makes the final
            skipped\tIMG_1.JPG (master) skipped: IMG_1.CR2 makes the final
            1

            """)
    }

    func testAFinalLightTableDidNotMakeMatchesOneOriginalOrNone() throws {
        let (_, dump, finals, _) = try photoshoot()
        try file(dump.appending(path: "2026-06-25/IMG_0001.CR2"), modified: 3_000)
        try file(dump.appending(path: "2026-06-26/IMG_0001.CR2"), modified: 1_000)
        try file(dump.appending(path: "IMG_0002.CR2"), modified: 1_000)
        try file(dump.appending(path: "2026-06-25/IMG_0002.CR2"), modified: 1_000)
        try file(dump.appending(path: "2026-06-25/IMG_0003.JPG"), modified: 1_000)
        try file(dump.appending(path: "2026-06-25/IMG_0003.CR2"), modified: 1_000)
        for name in ["IMG_0001.jpg", "IMG_0002.jpg", "IMG_0003.jpg"] { try file(finals.appending(path: name), modified: 2_000) }
        let statuses = FinalsSync.statuses(finalsFolder: finals, workingCopy: dump, records: [:])
        XCTAssertNil(statuses["IMG_0001.jpg"]?.original, "two capture-date folders each with an IMG_0001: no guess")
        XCTAssertEqual(statuses["IMG_0001.jpg"]?.state, .unknown, "never stale from the wrong original")
        XCTAssertEqual(statuses["IMG_0002.jpg"]?.original?.lastPathComponent, "IMG_0002.CR2")
        XCTAssertEqual(statuses["IMG_0002.jpg"]?.original?.deletingLastPathComponent().lastPathComponent, "Night market", "the same path first")
        XCTAssertEqual(statuses["IMG_0003.jpg"]?.original?.lastPathComponent, "IMG_0003.CR2", "one folder: the raw of the pair")
    }

    // MARK: Part 2: versions, refusals, the .bak

    func testARecordWithoutAVersionReadsAsVersionOneAndGetsOne() throws {
        let url = try file(root.appending(path: "picks.json"), "{\"photoshoot\": \"p\"}")
        try JSONFile.write(url, version: 1) { $0 }
        XCTAssertEqual(JSONFile.read(url)?["version"] as? Int, 1)
        // Review fix 2: the first versioned rewrite of a versionless file keeps it as version 1's .bak, once.
        let backup = JSONFile.backupURL(url, version: 1)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"photoshoot\": \"p\"}")
        try JSONFile.write(url, version: 1) { var out = $0; out["photoshoot"] = "q"; return out }
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"photoshoot\": \"p\"}", "a versioned file makes no new .bak")
        try file(url, "{\"photoshoot\": \"another\"}")
        try JSONFile.write(url, version: 1) { $0 }
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"photoshoot\": \"p\"}", "never over an existing .bak")
    }

    func testANewerOrStringVersionIsNeverRewritten() throws {
        for (at, body) in ["{\"version\": 2, \"x\": 1}", "{\"version\": \"1\", \"x\": 1}", "{\"version\": true}", "{\"version\": 1.5}"].enumerated() {
            let url = try file(root.appending(path: "r\(at).json"), body)
            XCTAssertThrowsError(try JSONFile.write(url, version: 1) { _ in ["x": 2] }, body)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), body)
        }
    }

    func testAnOlderVersionIsCopiedToABakOnceBeforeItIsRewritten() throws {
        let url = try file(root.appending(path: "photoshoot.json"), "{\"version\": 1, \"name\": \"First\"}")
        try JSONFile.write(url, version: 2) { var out = $0; out["name"] = "Migrated"; return out }
        let backup = JSONFile.backupURL(url, version: 1)
        XCTAssertEqual(backup.lastPathComponent, "photoshoot.json.v1.bak")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"version\": 1, \"name\": \"First\"}")
        XCTAssertEqual(JSONFile.read(url)?["version"] as? Int, 2)
        XCTAssertEqual(JSONFile.read(url)?["name"] as? String, "Migrated")
        // A later migration from another version 1 file never overwrites the first copy.
        try file(url, "{\"version\": 1, \"name\": \"Second\"}")
        try JSONFile.write(url, version: 2) { $0 }
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"version\": 1, \"name\": \"First\"}")
    }

    func testAnUnreadableOrNewerPersonasJsonIsNeverReplaced() throws {
        for (at, body) in ["{\"personas\": [ {\"id\": \"half", "{\"version\": 9, \"personas\": [{\"id\": \"me\", \"name\": \"Me\"}]}"].enumerated() {
            let settings = try folder("Settings-\(at)")
            let url = try file(settings.appending(path: "personas.json"), body)
            let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
            XCTAssertFalse(registry.writable)
            registry.add(name: "Another")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), body, "never migrated over or saved")
        }
    }

    func testAnUnreadablePlacesJsonIsNeverOverwritten() throws {
        let settings = try folder("Settings-places")
        let url = try file(settings.appending(path: "places.json"), "{\"backups\": [")
        let places = StoragePlaces(folder: settings)
        places.lastPersona = ["c": "p"]
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{\"backups\": [")
    }

    // MARK: Part 2: registered paths are references, not claims

    func testAddingAnExistingPhotoshootWritesOnlyLightTablesOwnRecords() throws {
        let shoot = try folder("Photography/2025 Lisbon walk")
        let raws = try folder("Photography/2025 Lisbon walk/RAW")
        let exports = try folder("Photography/2025 Lisbon walk/Exports")
        try file(raws.appending(path: "IMG_0001.CR2"))
        try file(exports.appending(path: "IMG_0001.jpg"))
        let before = try tree(root.appending(path: "Photography"))
        let registry = PersonaRegistry(folder: try folder("Settings"), keys: KeyStore.memory().store)
        let persona = registry.add(name: "Fixture", id: "fixture")
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: try folder("Settings")))
        let plan = ExistingPhotoshootPlan.make(folder: shoot, name: "Lisbon walk", kind: .portfolio, persona: persona, client: nil,
                                               originals: raws, finals: exports, addGallery: true)
        _ = try library.addExistingPhotoshoot(plan)
        let after = try tree(root.appending(path: "Photography"))
        XCTAssertEqual(Set(after.keys).subtracting(before.keys), ["2025 Lisbon walk/photoshoot.json", "2025 Lisbon walk/Exports/gallery.json"])
        for (path, data) in before { XCTAssertEqual(after[path], data, "\(path) is as it was") }
    }

    func testARememberedFolderThatCantBeFoundNowIsKeptNotDropped() throws {
        let here = try folder("Kept/Here")
        let gone = try folder("Kept/Gone")
        let goneBookmark = try gone.bookmarkData()
        try fm.removeItem(at: gone)
        let garbage = Data("not a bookmark".utf8)
        let saved = [try here.bookmarkData(), goneBookmark, garbage]
        let resolved = Library.resolveAll(saved)
        XCTAssertEqual(resolved.folders.map(\.lastPathComponent), ["Here"])
        XCTAssertEqual(resolved.unresolved, [goneBookmark, garbage])
        var data = resolved.data
        let again = Library.bookmarks(resolved.folders, keeping: resolved.unresolved, previous: &data)
        XCTAssertEqual(again.count, 3, "the offline ones are saved back as they were")
        XCTAssertEqual(Array(again.suffix(2)), [goneBookmark, garbage])
    }

    func testAnOfflineWorkingCopySaysSoAndChangesNoRecord() throws {
        let path = "/Volumes/LightTable-Not-Mounted-\(UUID().uuidString)/Photo Dump/Night market"
        let listing = Originals.list(path)
        XCTAssertEqual(listing, .unreachable(URL(fileURLWithPath: path)))
        let message = try XCTUnwrap(listing.message(for: .originals))
        XCTAssertTrue(message.hasPrefix("The Originals folder can't be reached right now; its drive may be offline:"), message)
        XCTAssertTrue(message.hasSuffix("Nothing in this photoshoot's records has changed."), message)
    }

    // MARK: Part 2: adopting older finals

    func testAdoptingRecordsOnlyFinalsWithEditsOrNewerThanTheirOriginalAndChangesNoFinal() throws {
        let (shoot, dump, finals, place) = try photoshoot()
        try file(dump.appending(path: "IMG_1.CR2"), modified: 1_000)
        try file(dump.appending(path: "IMG_1.xmp"), lcSidecar, modified: 1_500)
        try file(dump.appending(path: "IMG_2.JPG"), modified: 1_000)
        try file(dump.appending(path: "IMG_3.JPG"), modified: 3_000)
        try file(dump.appending(path: "IMG_5.CR2"), modified: 1_000)
        try file(dump.appending(path: "IMG_5.xmp"), lcSidecar, modified: 4_000)
        for (name, time) in [("IMG_1.jpg", 2_000.0), ("IMG_2.jpg", 2_000), ("IMG_3.jpg", 2_000), ("IMG_4.jpg", 2_000), ("IMG_5.jpg", 2_000)] {
            try file(finals.appending(path: name), "final \(name)", modified: time)
        }
        let before = try tree(finals)
        let plan = FinalsAdoption.plan(finalsFolder: finals, workingCopy: dump, shootFolder: shoot)
        XCTAssertEqual(Set(plan.keys), ["IMG_1.jpg", "IMG_2.jpg", "IMG_5.jpg"],
                       "with edits (1, 5) or newer than the original (2); not older without edits (3), not without an original (4)")
        let question = FinalsAdoption.question(plan)
        XCTAssertTrue(question.hasPrefix("3 finals in the Finals folder were made before LightTable kept a record"), question)
        XCTAssertTrue(question.contains("1 of these is older than its original; it is recorded as up to date and will only be replaced after you change its original or edits, or run Export to Finals."), question)
        XCTAssertFalse(question.contains("may replace them when the original or its edits change"))
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: FinalsRecord.fileName).path), "counting writes nothing")

        try FinalsAdoption.adopt(plan, in: shoot, photoshoot: place.photoshoot)
        XCTAssertEqual(try tree(finals), before, "no final is changed")
        let statuses = FinalsSync.statuses(finalsFolder: finals, workingCopy: dump, records: FinalsRecord.read(in: shoot).records)
        XCTAssertEqual(statuses["IMG_1.jpg"], FinalStatus(original: dump.appending(path: "IMG_1.CR2"), state: .current, madeByLightTable: true))
        XCTAssertEqual(statuses["IMG_2.jpg"]?.state, .current)
        XCTAssertEqual(statuses["IMG_5.jpg"]?.state, .current, "review fix 3: adopting never makes a final stale, even one older than its edits")
        XCTAssertTrue(statuses["IMG_5.jpg"]?.madeByLightTable == true)
        XCTAssertEqual(statuses["IMG_3.jpg"]?.madeByLightTable, false)
        XCTAssertNotNil(FinalsRecord.read(in: shoot).records["IMG_1.jpg"]?.adopted)
        XCTAssertEqual(FinalsSync.plan(statuses, only: nil).export, [], "nothing for Update finals to replace")
        XCTAssertTrue(FinalsAdoption.plan(finalsFolder: finals, workingCopy: dump, shootFolder: shoot).isEmpty, "adopting twice adds nothing")
    }

    func testAFinalNoLongerMatchingItsLightTableRecordCanBeAdopted() async throws {
        let (shoot, dump, finals, place) = try photoshoot()
        let original = try file(dump.appending(path: "IMG_1.JPG"), "v1", modified: 1_000)
        await FinalsExport().run([original], finals: finals, settings: settings, runner: Renders().runner, exists: { _ in true }, record: place)
        // Replaced since (the plugin, or a crash before the record was written): no longer LightTable's as it is.
        try file(finals.appending(path: "IMG_1.jpg"), "made elsewhere, later", modified: Date.now.timeIntervalSince1970 + 60)
        let plan = FinalsAdoption.plan(finalsFolder: finals, workingCopy: dump, shootFolder: shoot)
        XCTAssertEqual(Array(plan.keys), ["IMG_1.jpg"])
        try FinalsAdoption.adopt(plan, in: shoot, photoshoot: place.photoshoot)
        let statuses = FinalsSync.statuses(finalsFolder: finals, workingCopy: dump, records: FinalsRecord.read(in: shoot).records)
        XCTAssertEqual(statuses["IMG_1.jpg"]?.madeByLightTable, true)
        XCTAssertEqual(statuses["IMG_1.jpg"]?.state, .current)
    }

    // MARK: Alpha 47 review fixes

    // Must-fix 1: a folder registered in this session and then ejected is never dropped from storage.
    func testAFolderAddedThisSessionAndThenEjectedStaysStored() throws {
        let a = try folder("Drives/SSD/Photoshoot A")
        var previous: [String: Data] = [:]
        let first = Library.bookmarks([a], keeping: [], previous: &previous)
        XCTAssertEqual(first.count, 1)
        try fm.moveItem(at: a, to: root.appending(path: "Drives/SSD/ejected"))
        let second = Library.bookmarks([a], keeping: [], previous: &previous)
        XCTAssertEqual(second, first, "the bookmark made when it was added is saved again")
        XCTAssertEqual(Library.recordedPath(try XCTUnwrap(second.first)), a.path)
    }

    // Should-fix 5: an offline bookmark and the same folder added again are stored once, and adding it again says so.
    func testAnOfflineFolderAddedAgainIsStoredOnceAndSaidAlreadyAdded() throws {
        let b = try folder("Drives/SSD/Photoshoot B")
        let old = try b.bookmarkData()
        var previous: [String: Data] = [:]
        XCTAssertEqual(Library.bookmarks([b], keeping: [old], previous: &previous).count, 1, "never twice")
        XCTAssertTrue(Library.registeredOffline(b, among: [old]))
        XCTAssertFalse(Library.registeredOffline(try folder("Drives/SSD/Other"), among: [old]))
        let registry = PersonaRegistry(folder: try folder("Settings-B"), keys: KeyStore.memory().store)
        let persona = registry.add(name: "Fixture", id: "fixture")
        let plan = ExistingPhotoshootPlan.make(folder: b, name: "B", kind: .portfolio, persona: persona, client: nil, originals: nil,
                                               finals: nil, addGallery: false, registeredOffline: true)
        XCTAssertEqual(plan.problem, "Already added (its drive may be offline). Nothing will be written.")
        XCTAssertThrowsError(try plan.write())
        XCTAssertFalse(fm.fileExists(atPath: b.appending(path: PhotoshootRecord.fileName).path))
    }

    // Must-fix 3: adopting, then Update finals, changes nothing.
    func testAdoptingThenUpdatingFinalsReplacesNothing() async throws {
        let (shoot, dump, finals, place) = try photoshoot()
        try file(dump.appending(path: "IMG_1.CR2"), modified: 1_000)
        try file(dump.appending(path: "IMG_1.xmp"), lcSidecar, modified: 4_000)
        try file(dump.appending(path: "IMG_2.JPG"), modified: 1_000)
        try file(finals.appending(path: "IMG_1.jpg"), "retouched in Photoshop", modified: 2_000)
        try file(finals.appending(path: "IMG_2.jpg"), "made by hand", modified: 3_000)
        let before = try tree(finals)
        let plan = FinalsAdoption.plan(finalsFolder: finals, workingCopy: dump, shootFolder: shoot)
        XCTAssertEqual(Set(plan.keys), ["IMG_1.jpg", "IMG_2.jpg"])
        try FinalsAdoption.adopt(plan, in: shoot, photoshoot: place.photoshoot)
        let renders = Renders()
        let update = FinalsExport()
        await update.update(finals: finals, place: place, only: nil, settings: settings, runner: renders.runner, exists: { _ in true })
        XCTAssertEqual(update.summary, "Every final is up to date.")
        XCTAssertEqual(renders.count, 0)
        XCTAssertEqual(try tree(finals), before)
    }

    func testAdoptingInAPhotoshootWithANewerFinalsJsonSaysSo() {
        XCTAssertEqual(FinalsAdoption.question([:], newer: true),
                       "finals.json was written by a newer LightTable, so nothing can be adopted here.")
    }

    // Should-fix 4: one visible notice on the first refused save.
    func testARefusedPersonasSaveGivesOneNotice() throws {
        SaveNotice.shared.reset()
        let settings = try folder("Settings-notice")
        try file(settings.appending(path: "personas.json"), "{\"version\": 9, \"personas\": []}")
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        XCTAssertNil(SaveNotice.shared.message, "nothing at launch")
        registry.add(name: "One")
        registry.add(name: "Two")
        XCTAssertEqual(SaveNotice.shared.message,
                       "personas.json can't be saved (it is unreadable or from a newer LightTable), so changes will be lost when you quit.")
        XCTAssertEqual(SaveNotice.shared.shown, 1, "once, not on every save")
        SaveNotice.shared.reset()
    }

    func testARefusedPlacesOrGallerySaveGivesANotice() throws {
        SaveNotice.shared.reset()
        let settings = try folder("Settings-places-notice")
        try file(settings.appending(path: "places.json"), "{\"backups\": [")
        StoragePlaces(folder: settings).lastPersona = ["c": "p"]
        XCTAssertEqual(SaveNotice.shared.message,
                       "places.json can't be saved (it is unreadable or from a newer LightTable), so changes will be lost when you quit.")
        SaveNotice.shared.reset()
        let finals = try folder("Gallery/Refused")
        try file(finals.appending(path: Gallery.sidecarName), "{\"contract_version\": 2}")
        let gallery = Gallery(folder: finals, scan: false)
        gallery.name = "Changed"
        gallery.save()
        XCTAssertEqual(SaveNotice.shared.message,
                       "gallery.json (Refused) can't be saved (it is unreadable or from a newer LightTable), so changes will be lost when you quit.")
        SaveNotice.shared.reset()
    }

    func testAPersonasJsonThatDecodesWrongIsNotWrittenOverOrShownAsExamples() throws {
        let settings = try folder("Settings-schema")
        let body = "{\"version\": 1, \"personas\": \"not a list\"}"
        let url = try file(settings.appending(path: "personas.json"), body)
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        XCTAssertFalse(registry.writable)
        XCTAssertTrue(registry.personas.isEmpty, "no example personas over it")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), body)
        SaveNotice.shared.reset()
    }

    func testAPersonaThatCantBeSavedIsNotWrittenIntoAPhotoshoot() throws {
        let settings = try folder("Settings-unsaved")
        try file(settings.appending(path: "personas.json"), "{\"version\": 9, \"personas\": []}")
        let registry = PersonaRegistry(folder: settings, keys: KeyStore.memory().store)
        let persona = registry.add(name: "Only in memory", id: "memory")
        let library = Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: try folder("Settings-unsaved-places")))
        let shoot = try folder("Photography/Unsaved persona")
        let plan = ExistingPhotoshootPlan.make(folder: shoot, name: "Unsaved", kind: .portfolio, persona: persona, client: nil,
                                               originals: nil, finals: nil, addGallery: false)
        XCTAssertThrowsError(try library.addExistingPhotoshoot(plan)) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("personas.json can't be saved"), error.localizedDescription)
        }
        XCTAssertFalse(fm.fileExists(atPath: shoot.appending(path: PhotoshootRecord.fileName).path))
        SaveNotice.shared.reset()
    }

    // MARK: Helpers

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var data: Data?
        func set(_ data: Data?) { lock.withLock { self.data = data } }
    }

    /// Every file under `folder`, by relative path, with its bytes.
    private func tree(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let base = folder.standardizedFileURL.path + "/"
        guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walk {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            out[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return out
    }

    private func lua(_ script: String, _ arguments: [String] = []) throws -> String {
        let path = "/opt/homebrew/bin/lua"
        guard fm.isExecutableFile(atPath: path) else { throw XCTSkip("lua is not installed") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-", plugin.path] + arguments
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        input.fileHandleForWriting.write(Data(("package.path = arg[1] .. '/?.lua;' .. package.path\n" + script).utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }
}
