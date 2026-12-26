//
//  DevelopedOriginalsTests.swift
//  LightTableTests
//
//  S1: an original with edits is shown developed once its developed preview is ready, its own
//  preview standing in meanwhile and after any failure. A fake Runner only; fake files in unique temporary folders.
//

import LightTableKit
import XCTest

@MainActor
final class DevelopedOriginalsTests: XCTestCase {
    private var folder: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableDevelopedOriginalsTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        cache = folder.appending(path: "cache", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func packet(_ body: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
          xmlns:lc="http://ns.lightcraft.app/lc/1.0/">\(body)</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    private func original(_ name: String, sidecar body: String?) throws -> URL {
        let url = folder.appending(path: name)
        try Data("fake raw".utf8).write(to: url)
        if let body { try Data(packet(body).utf8).write(to: url.deletingPathExtension().appendingPathExtension("xmp")) }
        return url
    }

    private let lightCraft = #"<lc:settings>{"version":1,"process":8,"light":{"exposure":0.7}}</lc:settings>"#
    private let lightroom = "<crs:Exposure2012>+0.50</crs:Exposure2012>"

    private func model(_ cli: FakeCLI) -> DevelopedOriginals {
        DevelopedOriginals(engine: CLIRenderEngine(cli: "/fake/bin/lightcraft-cli", runner: cli.runner,
                                                   temporary: folder.appending(path: "tmp", directoryHint: .isDirectory)))
    }

    func testNoEditsCacheHitAndNeedsRender() throws {
        let plain = try original("IMG_0001.CR3", sidecar: nil)
        XCTAssertNil(DevelopedOriginals.entry(of: plain, key: "IMG_0001.CR3", in: cache), "no sidecar, no edits")
        let rated = try original("IMG_0002.CR3", sidecar: "<xmp:Rating>4</xmp:Rating>")
        XCTAssertNil(DevelopedOriginals.entry(of: rated, key: "IMG_0002.CR3", in: cache), "a rating is not an edit")

        let edited = try original("IMG_0003.CR3", sidecar: lightCraft)
        let entry = try XCTUnwrap(DevelopedOriginals.entry(of: edited, key: "IMG_0003.CR3", in: cache))
        XCTAssertEqual(entry.owner, .lightCraft)
        guard case let .needsRender(target)? = entry.state else { return XCTFail("nothing cached yet") }
        XCTAssertEqual(target, DevelopedPreviews.url(of: edited, sidecar: edited.deletingPathExtension().appendingPathExtension("xmp"),
                                                     key: "IMG_0003.CR3", in: cache))

        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        FakeCLI.jpeg(width: 10, height: 10, to: target)
        XCTAssertEqual(DevelopedOriginals.entry(of: edited, key: "IMG_0003.CR3", in: cache)?.state, .cached(target))

        let adobe = try original("IMG_0004.CR3", sidecar: lightroom)
        XCTAssertEqual(DevelopedOriginals.entry(of: adobe, key: "IMG_0004.CR3", in: cache)?.owner, .lightroom)
    }

    // MARK: EDITED1: the filmstrip's edited icon reads `edited`, rebuilt by each refresh

    func testEditedFollowsTheSidecarIncludingAResetThatLeavesTheOwnerMarker() async throws {
        let model = model(FakeCLI())
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        let rated = try original("IMG_0002.CR3", sidecar: #"<xmp:Rating>3</xmp:Rating>"#)
        let plain = try original("IMG_0003.CR3", sidecar: nil)
        let adobe = try original("IMG_0004.CR3", sidecar: lightroom)
        let files = [("IMG_0001.CR3", edited), ("IMG_0002.CR3", rated), ("IMG_0003.CR3", plain), ("IMG_0004.CR3", adobe)]
        await model.refresh(files, in: cache)
        XCTAssertEqual(model.edited, ["IMG_0001.CR3", "IMG_0004.CR3"], "default -> none; a rating is no edit; LightTable's and Lightroom's edits count")

        // Reset to Original: the settings come off, the marker stays (so `owners` still names LightCraft).
        let sidecar = edited.deletingPathExtension().appendingPathExtension("xmp")
        let digest = SidecarReader.read(sidecar)!.crsDigest
        let after = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:lt="http://ns.lighttable.app/lt/1.0/"><lt:editor>lightcraft</lt:editor><lt:crs>\(digest)</lt:crs></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        try Data(after.utf8).write(to: sidecar)
        await model.refresh(files, in: cache)
        XCTAssertEqual(model.owners["IMG_0001.CR3"], .lightCraft, "the marker outlives the reset")
        XCTAssertFalse(model.edited.contains("IMG_0001.CR3"), "the icon goes with the edits")
        XCTAssertNil(model.editMarker("IMG_0001.CR3"), "the overview grid's pencil clears after a reset, though `owners` still names LightCraft")
        XCTAssertEqual(model.editMarker("IMG_0004.CR3"), .lightroom)
        XCTAssertEqual(model.edited, ["IMG_0004.CR3"])

        // An edit again (undo of the reset, or a new edit) brings it back.
        try Data(packet(lightCraft).utf8).write(to: sidecar)
        await model.refresh(files, in: cache)
        XCTAssertTrue(model.edited.contains("IMG_0001.CR3"))
        XCTAssertEqual(model.editMarker("IMG_0001.CR3"), .lightCraft)
    }

    func testTheIconsAnswerNeedsNoFileAfterTheRefresh() async throws {
        let model = model(FakeCLI())
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        try fm.removeItem(at: edited.deletingPathExtension().appendingPathExtension("xmp"))
        try fm.removeItem(at: edited)
        XCTAssertTrue(model.edited.contains("IMG_0001.CR3"), "the draw reads the set only: the files are gone and it still answers")
    }

    func testPayloadsCountOnlyWhenTheyAreNotTheDefaults() {
        XCTAssertFalse(DevelopedOriginals.hasPayloads(neural: NeuralStrokesFile.encode([]), superDenoise: SuperDenoiseSettings().json, grain: nil))
        XCTAssertTrue(DevelopedOriginals.hasPayloads(neural: nil, superDenoise: SuperDenoiseSettings(on: true).json, grain: nil))
        XCTAssertTrue(DevelopedOriginals.hasPayloads(neural: nil, superDenoise: nil, grain: GrainSettings(amount: 30, seed: 1).json))
    }

    func testRefreshThenRenderShowsTheDevelopedImageOnceReady() async throws {
        let cli = FakeCLI()
        let model = model(cli)
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        let plain = try original("IMG_0002.CR3", sidecar: nil)
        await model.refresh([("IMG_0001.CR3", edited), ("IMG_0002.CR3", plain)], in: cache)

        XCTAssertEqual(model.owners, ["IMG_0001.CR3": .lightCraft])
        XCTAssertNil(model.images["IMG_0001.CR3"], "the preview stands in until the render lands")
        let target = try XCTUnwrap(model.wanted["IMG_0001.CR3"])
        XCTAssertNil(model.wanted["IMG_0002.CR3"])

        await model.render("IMG_0001.CR3", original: edited, to: target)
        XCTAssertEqual(model.images["IMG_0001.CR3"], target)
        XCTAssertNil(model.wanted["IMG_0001.CR3"])
        XCTAssertTrue(fm.fileExists(atPath: target.path))

        // Next time it is a cache hit: nothing runs.
        let again = self.model(cli)
        await again.refresh([("IMG_0001.CR3", edited)], in: cache)
        XCTAssertEqual(again.images["IMG_0001.CR3"], target)
        XCTAssertEqual(cli.calls.count, 1)
    }

    func testAFailureOrAnUnreachableOriginalLeavesThePreview() async throws {
        let cli = FakeCLI()
        cli.mode = .fail
        let model = model(cli)
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        let target = try XCTUnwrap(model.wanted["IMG_0001.CR3"])
        await model.render("IMG_0001.CR3", original: edited, to: target)
        XCTAssertNil(model.images["IMG_0001.CR3"], "the preview stays, never a blank")
        XCTAssertEqual(model.owners["IMG_0001.CR3"], .lightCraft, "the marker stays")

        cli.mode = .write(width: 60, height: 40)
        let gone = folder.appending(path: "RAW Workbench/IMG_0009.CR3")
        await model.render("IMG_0009.CR3", original: gone, to: cache.appending(path: "developed/IMG_0009.CR3-x.jpg"))
        XCTAssertNil(model.images["IMG_0009.CR3"])
        XCTAssertEqual(cli.calls.count, 1, "an unreachable original never reaches the CLI")
    }

    /// Review fixes: a zero-length or undecodable cached file is rendered again, not shown; a failed render is not tried
    /// again on every scroll-by; a refresh that read the disk before a render landed keeps what landed.
    func testAnEmptyOrCorruptCachedFileIsRenderedAgainNotShown() throws {
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        guard case let .needsRender(target)? = DevelopedOriginals.entry(of: edited, key: "IMG_0001.CR3", in: cache)?.state else { return XCTFail("nothing cached yet") }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: target)
        XCTAssertEqual(DevelopedOriginals.entry(of: edited, key: "IMG_0001.CR3", in: cache)?.state, .needsRender(target), "zero length")
        try Data("not a jpeg".utf8).write(to: target)
        XCTAssertEqual(DevelopedOriginals.entry(of: edited, key: "IMG_0001.CR3", in: cache)?.state, .needsRender(target), "undecodable")
    }

    func testAFailedRenderIsNotTriedAgainForTheSameEdit() async throws {
        let cli = FakeCLI()
        cli.mode = .fail
        let model = model(cli)
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        let target = try XCTUnwrap(model.wanted["IMG_0001.CR3"])
        await model.render("IMG_0001.CR3", original: edited, to: target)
        await model.render("IMG_0001.CR3", original: edited, to: target)
        XCTAssertEqual(cli.calls.count, 1)
    }

    func testARefreshKeepsADevelopedPreviewThatLandedBeforeItFinished() async throws {
        let cli = FakeCLI()
        let model = model(cli)
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        let target = try XCTUnwrap(model.wanted["IMG_0001.CR3"])
        await model.render("IMG_0001.CR3", original: edited, to: target)
        XCTAssertEqual(model.images["IMG_0001.CR3"], target)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        XCTAssertEqual(model.images["IMG_0001.CR3"], target)
        XCTAssertNil(model.wanted["IMG_0001.CR3"])
        await model.render("IMG_0001.CR3", original: edited, to: target)
        XCTAssertEqual(cli.calls.count, 1, "an already shown preview is never rendered again")
    }

    func testALateResultIsDroppedByRequestID() async throws {
        let cli = FakeCLI()
        cli.holdFirst = true
        let model = model(cli)
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        let first = try XCTUnwrap(model.wanted["IMG_0001.CR3"])

        let slow = Task { await model.render("IMG_0001.CR3", original: edited, to: first) }
        while cli.calls.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        // Edited again while the first render runs: a new sidecar, so a new preview name and a new request.
        try Data(packet(#"<lc:settings>{"version":1,"process":8,"light":{"exposure":-1.2}}</lc:settings>"#).utf8)
            .write(to: edited.deletingPathExtension().appendingPathExtension("xmp"))
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        let second = try XCTUnwrap(model.wanted["IMG_0001.CR3"])
        XCTAssertNotEqual(second, first)
        let fresh = Task { await model.render("IMG_0001.CR3", original: edited, to: second) }

        cli.release()
        await slow.value
        XCTAssertNil(model.images["IMG_0001.CR3"], "the first result came late and is dropped")
        await fresh.value
        XCTAssertEqual(model.images["IMG_0001.CR3"], second)
        XCTAssertEqual(cli.mostAtOnce, 1)
    }

    func testANewRefreshDropsAnOriginalWhoseEditsAreGone() async throws {
        let cli = FakeCLI()
        let model = model(cli)
        let edited = try original("IMG_0001.CR3", sidecar: lightCraft)
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        await model.render("IMG_0001.CR3", original: edited, to: try XCTUnwrap(model.wanted["IMG_0001.CR3"]))
        XCTAssertNotNil(model.images["IMG_0001.CR3"])

        try Data(packet("<xmp:Rating>2</xmp:Rating>").utf8).write(to: edited.deletingPathExtension().appendingPathExtension("xmp"))
        await model.refresh([("IMG_0001.CR3", edited)], in: cache)
        XCTAssertNil(model.images["IMG_0001.CR3"])
        XCTAssertNil(model.owners["IMG_0001.CR3"])
        XCTAssertNil(model.wanted["IMG_0001.CR3"])
    }

    func testTheMarkersHelp() {
        XCTAssertEqual(DevelopedOriginals.help(.lightCraft), "Edited")
        XCTAssertEqual(DevelopedOriginals.help(.lightroom), "Edited in Lightroom")
    }

    /// PV1: only a photo's stand-in giving way to its own render crossfades; Reduce Motion is a hard swap.
    func testTheLoupeFadesOnlyIntoTheRender() {
        XCTAssertTrue(RenderFade.loupe(toRender: true, reduceMotion: false))
        XCTAssertFalse(RenderFade.loupe(toRender: false, reduceMotion: false), "back to the stand-in, or another photo, is instant")
        XCTAssertFalse(RenderFade.loupe(toRender: true, reduceMotion: true))
        XCTAssertEqual(RenderFade.seconds, 0.4)
    }

    /// PV1: an edited tile's preview crossfades into its developed render; a first picture, the same url at another size,
    /// a tile without edits, and Reduce Motion are hard swaps.
    func testTheGridFadesOnlyAnEditedTilesPreviewIntoItsRender() {
        let preview = folder.appending(path: "cache/A.jpg"), developed = folder.appending(path: "cache/A-developed.jpg")
        XCTAssertTrue(RenderFade.grid(keepsShown: true, shown: preview, next: developed, reduceMotion: false))
        XCTAssertFalse(RenderFade.grid(keepsShown: true, shown: nil, next: developed, reduceMotion: false))
        XCTAssertFalse(RenderFade.grid(keepsShown: true, shown: developed, next: developed, reduceMotion: false))
        XCTAssertFalse(RenderFade.grid(keepsShown: false, shown: preview, next: developed, reduceMotion: false))
        XCTAssertFalse(RenderFade.grid(keepsShown: true, shown: preview, next: developed, reduceMotion: true))
    }
}
