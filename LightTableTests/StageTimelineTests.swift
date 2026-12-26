import AppKit
import XCTest

/// STAGE1: the photoshoot's stage timeline is data; done comes from facts the app already has, and stages never lock.
@MainActor
final class StageTimelineTests: XCTestCase {
    private func stage(_ id: String) throws -> StageDefinition { try XCTUnwrap(PhotoshootStages.stage(id)) }

    func testTheStagesAreAnOrderedListOfDefinitions() {
        XCTAssertEqual(PhotoshootStages.all.map(\.id), ["ingest", "cull", "edit", "finals", "vault"])
        XCTAssertEqual(PhotoshootStages.all.map(\.label), ["Import", "Culling", "Editor", "Finals", "Vault"])
        XCTAssertEqual(Set(PhotoshootStages.all.map(\.id)).count, PhotoshootStages.all.count)
    }

    func testANewPhotoshootHasNothingDone() {
        let none = PhotoshootFacts()
        XCTAssertEqual(PhotoshootStages.all.filter { $0.done(none) }.map(\.id), [])
    }

    func testIngestIsDoneOnceOriginalsAreVerifiedAndNoIngestRuns() throws {
        let ingest = try stage("ingest")
        XCTAssertTrue(ingest.done(PhotoshootFacts(verified: 746)))
        XCTAssertFalse(ingest.done(PhotoshootFacts(verified: 746, ingesting: true)))
        XCTAssertEqual(ingest.count(PhotoshootFacts(verified: 746)), "746 Originals Imported")
        XCTAssertEqual(ingest.count(PhotoshootFacts(verified: 12, ingesting: true)), "Importing")
    }

    func testCullIsDoneWhenEveryOriginalIsDecided() throws {
        let cull = try stage("cull")
        XCTAssertFalse(cull.done(PhotoshootFacts(originals: 746, undecided: 154)))
        XCTAssertEqual(cull.count(PhotoshootFacts(originals: 746, undecided: 154, culled: 60)), "154 Left to Review\n60 Photos Picked")
        XCTAssertTrue(cull.done(PhotoshootFacts(originals: 746, undecided: 0)))
        XCTAssertEqual(cull.count(PhotoshootFacts(originals: 746, undecided: 0, culled: 9)), "0 Left to Review\n9 Photos Picked")
        XCTAssertFalse(cull.done(PhotoshootFacts()), "no originals is not decided")
    }

    func testUndecidedMeansNoStarsAndNotRejected() {
        let keys = ["a", "b", "c", "d"]
        XCTAssertEqual(PhotoshootStages.undecided(keys, ratings: ["a": 3, "b": 0], rejected: ["c"]), 2)
        XCTAssertEqual(PhotoshootStages.undecided(keys, ratings: ["a": 1, "b": 5, "d": 2], rejected: ["c"]), 0)
        XCTAssertEqual(PhotoshootStages.undecided(keys, ratings: ["a": 3], rejected: ["c"], picked: ["b", "c"]), 1, "CULL1: a pick is decided")
    }

    func testCulledCountsPicksAndThreeStarsButNeverRejected() {
        let keys = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(PhotoshootStages.culled(keys, ratings: ["a": 3, "b": 2, "c": 5, "d": 1], rejected: ["c", "e"], picked: ["b", "e"]), 2)
    }

    func testEditIsDoneOnceAnythingIsExportedAndNeverSpeaksOfFinalSelection() throws {
        let edit = try stage("edit")
        XCTAssertFalse(edit.done(PhotoshootFacts(culled: 40, picked: 25, uneditedPicks: 9)), "FIN2: picks no longer decide it")
        XCTAssertTrue(edit.done(PhotoshootFacts(culled: 40, finals: 3)), "FIN2: finals are exports")
        XCTAssertFalse(edit.done(PhotoshootFacts()))
        XCTAssertEqual(edit.count(PhotoshootFacts(culled: 40, picked: 25, uneditedPicks: 9)), "0 of 40 Photos Edited")
        XCTAssertFalse(edit.help.contains("Final Selection"))
    }

    func testEditCountReadsEditedOfCulled() throws {
        let edit = try stage("edit")
        XCTAssertEqual(edit.count(PhotoshootFacts(culled: 40, editedCulled: 12)), "12 of 40 Photos Edited")
        XCTAssertEqual(edit.count(PhotoshootFacts(culled: 3, editedCulled: 3)), "3 of 3 Photos Edited")
        XCTAssertEqual(edit.count(PhotoshootFacts()), "0 of 0 Photos Edited")
        XCTAssertFalse(edit.done(PhotoshootFacts(culled: 3, editedCulled: 3)), "the done test is unchanged: finals only")
    }

    // MARK: EDL1: the Edit stage's landing photo

    func testLandingIsTheFirstCulledPhotoWithNoEdit() {
        XCTAssertEqual(EditLanding.target(culled: ["a", "b", "c"], edited: ["a"]), "b")
        XCTAssertEqual(EditLanding.target(culled: ["a", "b", "c"], edited: []), "a")
    }

    func testLandingIsTheFirstCulledPhotoWhenEveryOneIsEdited() {
        XCTAssertEqual(EditLanding.target(culled: ["a", "b"], edited: ["a", "b", "z"]), "a")
    }

    func testLandingIsNothingWhenNothingIsCulled() {
        XCTAssertNil(EditLanding.target(culled: [], edited: ["a"]))
        XCTAssertNil(EditLanding.target(culled: PhotoshootStages.culledKeys(["a", "b"], ratings: ["a": 2], rejected: ["b"], picked: []), edited: []))
    }

    func testLandingCountsAOneStarPickAndSkipsRejected() {
        let culled = PhotoshootStages.culledKeys(["r", "p", "s"], ratings: ["r": 5, "p": 1, "s": 3], rejected: ["r"], picked: ["p", "r"])
        XCTAssertEqual(culled, ["p", "s"], "a 1 star pick is culled; a rejected one never is")
        XCTAssertEqual(EditLanding.target(culled: culled, edited: []), "p")
    }

    func testLandingFollowsTheGridOrder() {
        let ratings = ["a": 3, "b": 4, "c": 5]
        let sorted = PhotoshootStages.culledKeys(["c", "b", "a"], ratings: ratings, rejected: [], picked: [])
        XCTAssertEqual(sorted, ["c", "b", "a"])
        XCTAssertEqual(EditLanding.target(culled: sorted, edited: ["c"]), "b")
        XCTAssertEqual(EditLanding.target(culled: PhotoshootStages.culledKeys(["a", "b", "c"], ratings: ratings, rejected: [], picked: []), edited: ["c"]), "a")
    }

    func testTheLandingNoteIsPlain() {
        for note in [EditLanding.note(culledTotal: 0), EditLanding.note(culledTotal: 4)] {
            XCTAssertFalse(note.lowercased().replacingOccurrences(of: "photoshoot", with: "").contains("shoot"), note)
            XCTAssertFalse(note.contains("\u{2014}"), note)
        }
        XCTAssertTrue(EditLanding.note(culledTotal: 0).contains("No photo is culled"))
    }

    func testNoStageIsAFinalSelectionStage() {
        XCTAssertFalse(PhotoshootStages.all.contains { $0.label.localizedCaseInsensitiveContains("selection") || $0.id.contains("selection") })
    }

    func testFinalSelectionControlsAreHidden() {
        XCTAssertFalse(FinalSelectionExport.offered, "FIN2: Export Final Selection is hidden")
        XCTAssertFalse(UneditedPicks.offered, "FIN2: the Unedited Picks filter is hidden")
    }

    func testFinalsAreDoneWhenExportedAndNoneOutOfDate() throws {
        let finals = try stage("finals")
        XCTAssertTrue(finals.done(PhotoshootFacts(finals: 40)))
        XCTAssertEqual(finals.count(PhotoshootFacts(finals: 40)), "40 Finals Exported")
        XCTAssertFalse(finals.done(PhotoshootFacts(finals: 40, outOfDate: 2)))
        XCTAssertEqual(finals.count(PhotoshootFacts(finals: 40, outOfDate: 2)), "40 Finals Exported")
    }

    func testVaultIsDoneOnceSentAndComplete() throws {
        let vault = try stage("vault")
        XCTAssertFalse(vault.done(PhotoshootFacts()))
        XCTAssertEqual(vault.count(PhotoshootFacts()), "Not Backed Up")
        XCTAssertEqual(vault.count(PhotoshootFacts(sendingToVault: true)), "Sending")
        XCTAssertTrue(vault.done(PhotoshootFacts(complete: true)))
        XCTAssertEqual(vault.count(PhotoshootFacts(complete: true, vault: .needsSyncing)), "Backed Up (Needs Syncing)")
        XCTAssertEqual(vault.count(PhotoshootFacts(complete: true, vault: .inSync)), "Backed Up & In Sync")
    }

    func testTheVaultLineFollowsTheVaultPagesVerdict() {
        func line(_ report: VaultReport) -> VaultTimeline { report.timeline }
        XCTAssertEqual(line(VaultReport()), .notBackedUp, "nothing yet")
        var report = VaultReport()
        report.originals = 10
        report.copies = [.init(name: "Vault", path: "", verified: 4, total: 10, failed: 0, last: nil, isVault: true, isAlternate: false)]
        XCTAssertEqual(line(report), .notBackedUp, "partly backed up is not backed up")
        report.copies[0].verified = 10
        report.finals = 2
        XCTAssertEqual(line(report), .needsSyncing, "finals not sent")
        report.sentAt = Date()
        report.sync = .compared(sidecars: [], finals: [], catalog: [])
        XCTAssertEqual(line(report), .inSync)
        report.sync = .compared(sidecars: [], finals: ["a.jpg"], catalog: [])
        XCTAssertEqual(line(report), .needsSyncing, "a changed final on the Vault")
        report.sync = .offline
        XCTAssertEqual(line(report), .needsSyncing, "offline: not compared, so not claimed in sync")
    }

    func testEachStageShowsTheClosestExistingView() throws {
        XCTAssertEqual(try stage("ingest").view, StageView(side: .originals, filter: .all))
        XCTAssertEqual(try stage("cull").view, StageView(side: .originals, filter: .all))
        XCTAssertEqual(try stage("edit").view, StageView(side: .originals, filter: .keepers))
        XCTAssertEqual(try stage("finals").view, StageView(side: .finals, filter: .all))
        for stage in PhotoshootStages.all {
            XCTAssertTrue(OriginalsFilter.tabs(stage.view.side).contains(stage.view.filter), "\(stage.id) shows a tab its side offers")
        }
    }

    func testTheWordsAvoidShootAndWorkingCopyAndEmDashes() {
        // 207-B: Import is now the word, so only "shoot", "working copy" and em dashes are checked.
        var words = PhotoshootStages.all.flatMap { [$0.label, $0.help] }
        let samples = [PhotoshootFacts(), PhotoshootFacts(verified: 3, ingesting: true, originals: 3, undecided: 1, culled: 2, editedCulled: 1, picked: 2, uneditedPicks: 1,
                                                          finals: 2, outOfDate: 1, sendingToVault: true)]
        words += PhotoshootStages.all.flatMap { stage in samples.map(stage.count) }
        for word in words {
            let lower = word.lowercased()
            XCTAssertFalse(lower.replacingOccurrences(of: "photoshoot", with: "").contains("shoot"), word)
            XCTAssertFalse(lower.contains("working copy"), word)
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
    }

    func testTheSidebarIsIconsOnlyOnAPhotoshootAndFullElsewhere() {
        let shoot = URL(fileURLWithPath: "/tmp/stage-shoot")
        XCTAssertTrue(SidebarRecents.compact(on: .photoshoot(shoot), loupeOpen: false))
        XCTAssertFalse(SidebarRecents.compact(on: .home, loupeOpen: false))
        XCTAssertFalse(SidebarRecents.compact(on: .clients, loupeOpen: false))
        XCTAssertTrue(SidebarRecents.compact(on: .home, loupeOpen: true), "a photo open still gives the editor the width")
    }

    // MARK: BATCH2: Ingest, Cull and Finals headers

    func testIngestIsTheOriginalsOnlyWithTheIngestButton() {
        let header = StageHeader(stage: "ingest", side: .originals)
        XCTAssertEqual(header, .ingest)
        XCTAssertFalse(header.showsFilterTabs, "no Show tabs on Ingest")
        XCTAssertTrue(header.showsFolderIcons)
        XCTAssertEqual(header.primary, .ingestAnotherCard)
    }

    func testCullHasTheTabsAndLaunchDecisionModeWithoutTheFolderIcons() {
        let header = StageHeader(stage: "cull", side: .originals)
        XCTAssertEqual(header, .cull)
        XCTAssertTrue(header.showsFilterTabs)
        XCTAssertFalse(header.showsFolderIcons, "no catalog, Clean Up RAW Workbench or Show in Finder")
        XCTAssertEqual(header.primary, .launchDecisionMode)
        XCTAssertEqual(DecisionMode.launchButton, "Launch Decision Mode")
    }

    func testTheFinalsSideSendsFinalsAndNeverIngests() {
        for stage in [nil, "ingest", "cull", "edit", "finals"] {
            let header = StageHeader(stage: stage, side: .finals)
            XCTAssertEqual(header, .finals, "\(stage ?? "none")")
            XCTAssertEqual(header.primary, .sendFinals)
            XCTAssertTrue(header.showsFilterTabs)
        }
        XCTAssertFalse(CheckedAction.offeredInBar(on: .finals), "Select as Final, Deselect as Final, Reject and Un-reject hidden there")
        XCTAssertTrue(CheckedAction.offeredInBar(on: .originals))
    }

    // MARK: 208-D4: the view's title

    func testEachViewNamesItselfInCapitalsAndEditHasNoPageTitle() {
        XCTAssertEqual(StageHeader(stage: "ingest", side: .originals).viewTitle, "IMPORT")
        XCTAssertEqual(StageHeader(stage: "cull", side: .originals).viewTitle, "CULLING")
        XCTAssertEqual(StageHeader(stage: "finals", side: .finals).viewTitle, "FINALS")
        XCTAssertEqual(StageHeader(stage: "vault", side: .finals).viewTitle, "VAULT")
        XCTAssertNil(StageHeader(stage: "edit", side: .originals).viewTitle)
        XCTAssertNil(StageHeader(stage: nil, side: .originals).viewTitle)
    }

    func testTheEditorBarTitlesDecisionModeAndTheRawEditor() {
        XCTAssertEqual(LoupeViewTitle.title(deciding: true, editorOpen: false), "DECISION MODE")
        XCTAssertEqual(LoupeViewTitle.title(deciding: true, editorOpen: true), "DECISION MODE")
        XCTAssertEqual(LoupeViewTitle.title(deciding: false, editorOpen: true), "RAW EDITOR")
        XCTAssertNil(LoupeViewTitle.title(deciding: false, editorOpen: false))
    }

    // MARK: 208-F: Import without stars, content or Apple score

    func testImportOffersNoMarksFiltersAndTheOtherViewsKeepThem() {
        XCTAssertFalse(StageHeader(stage: "ingest", side: .originals).showsMarksFilters)
        for header in [StageHeader(stage: "cull", side: .originals), StageHeader(stage: "finals", side: .finals),
                       StageHeader(stage: "vault", side: .finals), StageHeader(stage: nil, side: .originals)] {
            XCTAssertTrue(header.showsMarksFilters)
        }
    }

    // MARK: 208-D5: the storage block

    func testTheStorageBlockSaysWhetherTheVaultIsConnected() {
        XCTAssertEqual(PhotoshootStorageWords.vault(setUp: false, state: nil), .init(text: "Photography Vault not set up", connected: false))
        XCTAssertEqual(PhotoshootStorageWords.vault(setUp: true, state: .connected), .init(text: "Photography Vault connected", connected: true))
        XCTAssertEqual(PhotoshootStorageWords.vault(setUp: true, state: .onThisMac).connected, true)
        for state in [VolumeState.notConnected, .wrongVolume, nil] {
            XCTAssertEqual(PhotoshootStorageWords.vault(setUp: true, state: state), .init(text: "Photography Vault not connected", connected: false))
        }
    }

    func testTheStorageBlockBackupLineIsTheVaultPagesVerdict() {
        XCTAssertEqual(PhotoshootStorageWords.backup(.notBackedUp), "Backup: Not Backed Up")
        XCTAssertEqual(PhotoshootStorageWords.backup(.needsSyncing), "Backup: Backed Up (Needs Syncing)")
        XCTAssertEqual(PhotoshootStorageWords.backup(.inSync), "Backup: Backed Up & In Sync")
    }

    // MARK: 207-B: Finals and Vault headers

    func testFinalsKeepsOnlyOpenFinalsInFinderOfTheIcons() {
        let header = StageHeader(stage: "finals", side: .finals)
        XCTAssertTrue(header.showsFinder)
        XCTAssertFalse(header.showsCatalogue)
        XCTAssertFalse(header.showsCleanUp)
        XCTAssertFalse(header.showsBackUp, "Backup is gone from the Finals header")
        XCTAssertEqual(header.primary, .sendFinals, "Send finals to gallery and to Vault stay")
        for other in [StageHeader(stage: "ingest", side: .originals), StageHeader(stage: nil, side: .originals)] {
            XCTAssertTrue(other.showsCatalogue && other.showsFinder && other.showsCleanUp && other.showsBackUp)
        }
    }

    func testTheVaultPageHasTwoButtonsAndNoIcons() {
        let header = StageHeader(stage: "vault", side: .finals)
        XCTAssertEqual(header, .vault)
        XCTAssertTrue(header.showsVaultButtons)
        XCTAssertFalse(header.showsCatalogue || header.showsFinder || header.showsCleanUp || header.showsBackUp)
        XCTAssertEqual(header.primary, .none)
        XCTAssertFalse(StageHeader(stage: "vault", side: .originals).showsVaultButtons, "the page is on the Finals side only")
    }

    func testTheVaultButtonsAndTheirTooltipsKeepTheirWords() {
        XCTAssertEqual(VaultPageButtons.backup, "Backup to Vault")
        XCTAssertEqual(VaultPageButtons.backupHelp, "This will send all the originals, sidecar XMPs and finals from this photoshoot to your Photography Vault.")
        XCTAssertEqual(VaultPageButtons.delete, "Delete from RAW Workbench")
        XCTAssertEqual(VaultPageButtons.deleteHelp, "Once confirmed that the originals and all working files have been saved in your Photography Vault, this action will delete the files from your RAW Workbench to free up space.")
    }

    func testThePhotosTabIsTheStackIconAndSettingsKeepsItsOwn() {
        XCTAssertEqual(PhotoshootTab.photos.symbol, "server.rack")
        XCTAssertEqual(PhotoshootTab.settings.symbol, GalleryTab.settings.symbol)
        XCTAssertNotNil(NSImage(systemSymbolName: PhotoshootTab.photos.symbol, accessibilityDescription: nil))
    }

    func testTheFinalsSwitchReadsFinalsHistoricalEditsCollagesVideosWithCounts() {
        XCTAssertEqual(FinalsSection.allCases.map(\.title), ["Finals", "Historical Edits", "Collages", "Videos"])
        XCTAssertEqual(FinalsSection.videos.label(count: 3), "Videos (3)")
        XCTAssertEqual(FinalsSection.finals.label(count: 1_200), "Finals (\(1_200.formatted()))")
        for section in FinalsSection.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil), section.symbol)
        }
    }

    /// 210-A: what finals-meta.json holds is what was last sent; writing it again is the new record. Temporary folder only.
    func testWhatWasSentIsReadBackFromFinalsMetaAndASendUpdatesIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sent-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(FinalMeta.sent(in: folder).isEmpty, "never sent")
        let finals = ["a.jpg", "b.jpg"].map { FinalMetaFinal(name: $0, url: folder.appending(path: $0), folder: folder, original: nil, version: nil) }
        func send(_ stars: [String: Int], _ content: [String: Set<String>]) throws {
            try FinalMeta.write(FinalMeta.document(photoshoot: "Rooftops", finals: finals, words: [:], raws: [:], stars: stars, content: content,
                                                   generated: .now), to: folder.appending(path: FinalMeta.fileName))
        }
        try send(["a.jpg": 3], ["b.jpg": ["nudity"]])
        XCTAssertEqual(FinalMeta.sent(in: folder), ["a.jpg": .init(stars: 3, content: []), "b.jpg": .init(stars: 0, content: ["nudity"])])
        try send(["a.jpg": 4], ["b.jpg": ["nudity"]])
        XCTAssertEqual(FinalMeta.sent(in: folder)["a.jpg"], .init(stars: 4, content: []), "sending again is the new record")
    }

    func testAHistoricalTileReadsAPreviewAndNothingIsWritten() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hist-tile-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = folder.appending(path: "old.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: png)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let image = await HistoricalPreview.thumbnail(png)
        XCTAssertEqual(image.map { Int($0.size.width) }, 40, "a preview, not a name")
        let none = await HistoricalPreview.thumbnail(folder.appending(path: "missing.png"))
        XCTAssertNil(none)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), before)
    }

    func testTheNewWordsAvoidShootAndEmDashes() {
        let words = FinalsSection.allCases.flatMap { [$0.title, $0.help] } + [VaultPageButtons.backupHelp, VaultPageButtons.deleteHelp] + VaultTimeline.allWords
        for word in words {
            XCTAssertFalse(word.lowercased().replacingOccurrences(of: "photoshoot", with: "").contains("shoot"), word)
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
    }

    // MARK: BATCH4: Finals follow-up

    func testFinalsOffersNoSelectRejectActionsByKeyOrMenu() {
        XCTAssertFalse(CheckedAction.offered(on: .finals), "P, U, X and the right-click menu offer none of the four there")
        XCTAssertTrue(CheckedAction.offered(on: .originals))
        XCTAssertEqual(CheckedAction.offeredInBar(on: .finals), CheckedAction.offered(on: .finals))
    }

    func testARememberedFinalSelectionFallsBackToAllOnFinals() {
        XCTAssertFalse(OriginalsFilter.tabs(.finals).contains(.picked))
        XCTAssertEqual(OriginalsFilter.onSwitch(.picked, to: .finals), .all)
        XCTAssertEqual(OriginalsFilter.onSwitch(.all, to: .finals), .all)
        XCTAssertEqual(OriginalsFilter.onSwitch(.keepers, to: .originals), .keepers, "other views keep their tabs")
        XCTAssertEqual(OriginalsFilter.picked.label(flagged: 0, stage: .finals), "Final Selection", "the code stays")
    }

    func testNoStageAndEditKeepTheHeaderAsItWas() {
        for stage in [nil, "edit"] {
            let header = StageHeader(stage: stage, side: .originals)
            XCTAssertEqual(header.primary, .ingestAnotherCard)
            XCTAssertTrue(header.showsFilterTabs)
            XCTAssertTrue(header.showsFolderIcons)
        }
    }

    func testTheFinalsCountIsOfTheFilesExported() {
        let files = ["A.jpg", "B.jpg", "C.jpg"].map { URL(fileURLWithPath: "/tmp/finals/\($0)") }
        XCTAssertEqual(OriginalsFilter.exportedCount(files), "3 exported as finals")
        XCTAssertEqual(OriginalsFilter.exportedCount([]), "0 exported as finals")
        for word in [OriginalsFilter.exportedCount(files), DecisionMode.launchButton] {
            XCTAssertNil(word.lowercased().range(of: #"\bimport\b|shoot|working copy"#, options: .regularExpression), word)
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
    }

    // MARK: 211-D: the timeline drawer

    private func freshDefaults() throws -> UserDefaults {
        let name = "lt-211d-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testTheDrawerIsClosedByDefaultSoItCollapsesOnEnteringEditorOrDecision() throws {
        let drawer = TimelineDrawer(defaults: try freshDefaults())
        XCTAssertFalse(drawer.openInModes)
        XCTAssertFalse(drawer.showsFullPanel(inEditorOrDecision: true))
        XCTAssertEqual(drawer.width(inEditorOrDecision: true), TimelineDrawer.stripWidth)
    }

    func testOtherViewsAlwaysKeepTheFullPanel() throws {
        var drawer = TimelineDrawer(defaults: try freshDefaults())
        XCTAssertTrue(drawer.showsFullPanel(inEditorOrDecision: false))
        XCTAssertEqual(drawer.width(inEditorOrDecision: false), PhotoshootStages.width)
        drawer.toggle(defaults: try freshDefaults())
        drawer.toggle(defaults: try freshDefaults())
        XCTAssertEqual(drawer.width(inEditorOrDecision: false), PhotoshootStages.width, "closed or open, outside the modes")
    }

    func testTheToggleOpensItAndTheOpenStateWinsInBothModes() throws {
        let defaults = try freshDefaults()
        var drawer = TimelineDrawer(defaults: defaults)
        drawer.toggle(defaults: defaults)
        XCTAssertTrue(drawer.showsFullPanel(inEditorOrDecision: true))
        XCTAssertEqual(drawer.width(inEditorOrDecision: true), PhotoshootStages.width)
        drawer.toggle(defaults: defaults)
        XCTAssertFalse(drawer.showsFullPanel(inEditorOrDecision: true))
    }

    func testTheLastSettingIsRemembered() throws {
        let defaults = try freshDefaults()
        var drawer = TimelineDrawer(defaults: defaults)
        drawer.toggle(defaults: defaults)
        XCTAssertTrue(TimelineDrawer(defaults: defaults).openInModes)
        drawer.toggle(defaults: defaults)
        XCTAssertFalse(TimelineDrawer(defaults: defaults).openInModes)
    }

    func testTheChevronFacesRightWhenClosedAndLeftWhenOpen() throws {
        let defaults = try freshDefaults()
        var drawer = TimelineDrawer(defaults: defaults)
        XCTAssertEqual(drawer.chevron, "chevron.right")
        drawer.toggle(defaults: defaults)
        XCTAssertEqual(drawer.chevron, "chevron.left")
        for word in [drawer.help, TimelineDrawer(defaults: try freshDefaults()).help] {
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
    }
}
