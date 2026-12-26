//
//  ArtemisCheckToolsTests.swift
//  LightTableTests
//
//  TOOLS2 group 3: check_licence and get_culling_hints through the registry, on a fake photoshoot in this run's own
//  temporary folder, its culling facts written by hand (no Vision). Both are checked to write nothing. Nothing is deleted.
//

import PhotoSense
import XCTest

@MainActor
final class ArtemisCheckToolsTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        // The tools read the channel list from the shared store (in memory under the tests), empty until the user adds one.
        SalesChannel.save(SalesChannel.examples)
        addTeardownBlock { PreferencesStore.shared.set(nil, forKey: SalesChannel.preferencesKey) }
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCheckTools/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/Fixture Studio", "Bench"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        return Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/Places")))
    }

    /// Originals DSC1 to DSC4 with originals.json rows; finals of DSC1 (two), DSC2 and one with no original.
    private func shoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let record = try library.createPhotoshoot(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let originals = ["DSC0001.RAF", "DSC0002.RAF", "DSC0003.RAF", "DSC0004.RAF"]
        for (folder, names) in [(shoot.record.photoDumpPath, originals), (shoot.record.finalsPath, ["Rooftops-DSC0001.jpg", "Rooftops-DSC0001-bw.jpg", "Rooftops-DSC0002.jpg", "Composite.jpg"])] {
            try fm.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
            for name in names { try Data([1]).write(to: URL(fileURLWithPath: folder).appending(path: name)) }
        }
        try OriginalsIndex.add(originals.map { OriginalEntry(path: $0, size: 1, modified: .now, sha256: "hash-" + $0, ingested: .now, source: "card") }, in: shoot.folder, photoshoot: record.id)
        return shoot
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values()))
        tools.cullCache = root.appending(path: "Support")
        return try tools.makeRegistry()
    }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> JSON {
        guard case let .ok(out) = try await XCTUnwrap(registry.tools[name]).run(a) else { XCTFail("\(name) asked"); return .null }
        return out
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools[name]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func check(_ registry: ToolRegistry, _ finals: [String], _ a: [String: JSON]) async throws -> [JSON] {
        let out = try await ok(registry, "check_licence", ["photoshoot": "Rooftops", "finals": .array(finals.map(JSON.string))].merging(a) { $1 })
        return out["finals"]?.arrayValue ?? []
    }

    /// Every file under the test's folder, with its bytes.
    private func contents() throws -> [String: Data] {
        try fm.subpathsOfDirectory(atPath: root.path).reduce(into: [:]) { out, name in out[name] = fm.contents(atPath: root.path + "/" + name) }
    }

    func testBothAreReadsThatNeverAsk() throws {
        let tools = try registry(library()).tools
        for name in ArtemisTools.checkToolNames { XCTAssertEqual(tools[name]?.mayNeedConfirmation, false, name) }
    }

    // MARK: check_licence

    func testAnExclusiveHolderBlocksEveryFinalOfThatPhotoAndNoOther() async throws {
        let library = library()
        _ = try shoot(library)
        let agency = LicenceFile.Buyer(name: "Agency X", category: .exclusiveAgency), site = LicenceFile.Buyer(name: "Pexels", category: .freeSite)
        for buyer in [agency, site] { try LicenceFile.apply(.saveBuyer(buyer), in: library.personas.folder) }
        await library.reloadLicences()
        let registry = try registry(library)
        guard case .needsConfirmation = try await registry.tools["grant_licence"]!.run(["photoshoot": "Rooftops", "items": ["Rooftops-DSC0001"], "buyer": "Agency X", "kind": "Rights-managed"])
        else { return XCTFail("granted without asking") }
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let before = try contents()

        let free = try await check(registry, ["Rooftops-DSC0001", "Rooftops-DSC0001-bw", "Rooftops-DSC0002", "Composite", "Nope"], ["buyer": "pexels", "kind": "free/cc license"])
        XCTAssertEqual(free.map { $0["allowed"] ?? .null }, [false, false, true, .null, .null])
        XCTAssertTrue(free[1]["reason"]?.stringValue?.contains("held exclusively by Agency X") == true, "\(free[1])")
        XCTAssertEqual(free[0]["held_by"], "Agency X")
        XCTAssertEqual(free[2]["reason"], .null)
        for row in free[3...] { XCTAssertNotNil(row["reason"]?.stringValue, "why it couldn't be checked: \(row)") }

        let same = try await check(registry, ["Rooftops-DSC0001-bw"], ["buyer": "Agency X", "kind": "Rights-managed"])
        XCTAssertEqual([same[0]["allowed"], same[0]["already_recorded"]], [true, true])

        let channel = try await check(registry, ["Rooftops-DSC0001", "Rooftops-DSC0002"], ["channel": "marketplace"])
        XCTAssertEqual(channel.map { $0["allowed"] ?? .null }, [false, true])
        XCTAssertTrue(channel[0]["reason"]?.stringValue?.contains("can't also go on Marketplace") == true, "\(channel[0])")

        let new = try await check(registry, ["Rooftops-DSC0002"], ["buyer": "Somebody New", "kind": "Editorial", "buyer_category": "buyer"])
        XCTAssertEqual(new[0]["allowed"], true)
        XCTAssertEqual(try contents(), before, "a check writes nothing")
        XCTAssertNil(library.artemisRequest)
    }

    func testAChannelRecordBlocksAnExclusiveLicenceOnly() async throws {
        let library = library(), shoot = try shoot(library)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(name: "Studio B", category: .buyer)), in: library.personas.folder)
        await library.reloadPicks(of: shoot)
        try await library.setChannels(.add(channel: "marketplace"), for: "Rooftops-DSC0002.jpg", in: shoot).value
        let registry = try registry(library)
        let plain = try await check(registry, ["Rooftops-DSC0002"], ["buyer": "Studio B", "kind": "Print"])
        XCTAssertEqual(plain[0]["allowed"], true)
        for a: [String: JSON] in [["buyer": "Studio B", "kind": "Print", "exclusive": true], ["buyer": "Studio B", "kind": "exclusive buyout"]] {
            let exclusive = try await check(registry, ["Rooftops-DSC0002"], a)
            XCTAssertEqual(exclusive[0]["allowed"], false)
            XCTAssertTrue(exclusive[0]["reason"]?.stringValue?.contains("already has a Marketplace record") == true, "\(exclusive[0])")
        }
        let again = try await check(registry, ["Rooftops-DSC0002"], ["channel": "Marketplace"])
        XCTAssertEqual([again[0]["allowed"], again[0]["already_recorded"]], [false, true])
    }

    /// The records are on disk only, as before the photoshoot's screen was ever opened: a second library over the same files.
    func testChannelRecordsNotReadYetAreReadBeforeAnExclusiveLicence() async throws {
        let first = library(), made = try shoot(first)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(name: "Agency X", category: .exclusiveAgency)), in: first.personas.folder)
        await first.reloadPicks(of: made)
        try await first.setChannels(.add(channel: "marketplace"), for: "Rooftops-DSC0002.jpg", in: made).value
        for tool in ["check_licence", "grant_licence"] {
            let library = library()
            _ = try library.addExistingPhotoshoot(try XCTUnwrap(library.registrationPlan(made.folder)))
            let shoot = try XCTUnwrap(library.photoshoots.first)
            XCTAssertFalse(library.picksReady(shoot), "not read yet")
            let registry = try registry(library)
            let item: JSON
            if tool == "check_licence" {
                item = try await check(registry, ["Rooftops-DSC0002"], ["buyer": "Agency X", "kind": "Rights-managed"])[0]
                XCTAssertEqual(item["allowed"], false)
            } else {
                let out = try await ok(registry, tool, ["photoshoot": "Rooftops", "items": ["Rooftops-DSC0002"], "buyer": "Agency X", "kind": "Rights-managed"])
                item = try XCTUnwrap(out["items"]?.arrayValue?.first?["refused"].map { ["reason": $0] })
            }
            XCTAssertTrue(item["reason"]?.stringValue?.contains("already has a Marketplace record") == true, "\(tool): \(item)")
        }
    }

    func testPicksThatCannotBeReadRefuseBoth() async throws {
        let first = library(), made = try shoot(first)
        try LicenceFile.apply(.saveBuyer(LicenceFile.Buyer(name: "Agency X", category: .exclusiveAgency)), in: first.personas.folder)
        try Data("not json".utf8).write(to: RecordStore.url(PhotoshootPicks.fileName, in: made.folder))
        let library = library()
        _ = try library.addExistingPhotoshoot(try XCTUnwrap(library.registrationPlan(made.folder)))
        let registry = try registry(library)
        for (tool, list) in [("check_licence", "finals"), ("grant_licence", "items")] {
            let why = await refused(registry, tool, ["photoshoot": "Rooftops", list: ["Rooftops-DSC0002"], "buyer": "Agency X", "kind": "Rights-managed"])
            XCTAssertTrue(why?.contains("picks.json") == true, "\(tool): \(why ?? "allowed")")
        }
        XCTAssertNil(library.artemisRequest)
    }

    func testABuyersEndedExclusiveLicenceDoesNotHideWhoHoldsThePhotoNow() async throws {
        let library = library()
        _ = try shoot(library)
        let old = LicenceFile.Buyer(name: "Agency Old", category: .exclusiveAgency), new = LicenceFile.Buyer(name: "Agency New", category: .exclusiveAgency)
        for buyer in [old, new] { try LicenceFile.apply(.saveBuyer(buyer), in: library.personas.folder) }
        let photo = LicencePhoto(hash: "hash-DSC0001.RAF", path: "/x/Rooftops-DSC0001.jpg")
        var ended = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: old.id), type: "Rights-managed", startDate: "2020-01-01")
        ended.endDate = "2021-01-01"
        let live = Licence(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: new.id), type: "Rights-managed", startDate: "2022-01-01")
        for licence in [ended, live] { try LicenceFile.apply(.save(licence, photo: photo), in: library.personas.folder) }
        let registry = try registry(library)
        for a: [String: JSON] in [[:], ["exclusive": true]] {
            let row = try await check(registry, ["Rooftops-DSC0001"], ["buyer": "Agency Old", "kind": "Rights-managed"].merging(a) { $1 })[0]
            XCTAssertEqual([row["allowed"], row["already_recorded"], row["held_by"]], [false, false, "Agency New"])
            XCTAssertTrue(row["reason"]?.stringValue?.contains("held exclusively by Agency New") == true, "\(row)")
        }
    }

    func testAskedWronglyIsRefused() async throws {
        let library = library(), registry = try registry(library)
        _ = try shoot(library)
        let bad: [[String: JSON]] = [[:], ["buyer": "x", "channel": "marketplace"], ["buyer": "Nobody", "kind": "Print"], ["buyer": "x"], ["channel": "nowhere"], ["channel": "marketplace", "kind": "Print"]]
        for a in bad {
            let why = await refused(registry, "check_licence", ["photoshoot": "Rooftops", "finals": ["Rooftops-DSC0001"]].merging(a) { $1 })
            XCTAssertNotNil(why, "\(a)")
        }
    }

    // MARK: get_culling_hints

    func testHintsAreAdvisoryAndSayWhatWasNotAnalysed() async throws {
        let library = library(), shoot = try shoot(library)
        let closed = VisionRecord.Face(box: VisionRecord.Box(x: 0.4, y: 0.4, width: 0.2, height: 0.2), eyes: 0.05)
        _ = try ShootAnalysis.update(try XCTUnwrap(CullShoot(shoot)).analysisFile) { analysis in
            analysis.setOriginal(VisionRecord(faces: [], sharpness: 0.0001), raw: RawIdentity(name: "DSC0001.RAF", captured: nil))
            analysis.setOriginal(VisionRecord(faces: [closed], sharpness: 0.004), raw: RawIdentity(name: "DSC0002.RAF", captured: nil))
            analysis.setOriginal(VisionRecord(faces: [], sharpness: 0.0001), raw: RawIdentity(name: "DSC0003.RAF", captured: nil))
        }
        try await library.mark(["DSC0002.RAF"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        try await library.setFlagged(["DSC0003.RAF"], true, in: shoot)
        let registry = try registry(library), before = try contents()
        let out = try await ok(registry, "get_culling_hints", ["photoshoot": "Rooftops"])
        XCTAssertEqual(out["advisory"], true)
        XCTAssertEqual([out["originals"], out["analysed"], out["left_to_review"], out["culled"], out["rejected"]], [4, 3, 2, 1, 1])
        XCTAssertEqual(out["soft"], ["DSC0001.RAF"], "a Rejected one is left out")
        XCTAssertEqual(out["eyes_maybe_closed"], ["DSC0002.RAF"])
        XCTAssertEqual(out["similar_groups"], [])
        XCTAssertEqual(try contents(), before)
    }
}
