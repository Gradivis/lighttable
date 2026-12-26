import XCTest

/// JOBS1: every background job is read into one shape for the one progress style; each keeps its own Stop.
@MainActor
final class BackgroundJobsTests: XCTestCase {
    func testNothingRunningMeansNoJobs() {
        let library = Library(persist: false, showDemo: false)
        XCTAssertTrue(library.backgroundJobs(screen: ScreenJobs()).isEmpty)
    }

    func testAnIdlePreviewJobIsNotShown() {
        let library = Library(persist: false, showDemo: false)
        let screen = ScreenJobs()
        screen.show(PreviewJob())
        XCTAssertTrue(library.backgroundJobs(screen: screen).isEmpty)
    }

    func testOnlyTheScreensOwnPreviewJobIsTakenAway() {
        let screen = ScreenJobs(), mine = PreviewJob(), other = PreviewJob()
        screen.show(mine)
        screen.hide(other)
        XCTAssertTrue(screen.previews === mine, "a screen leaving never hides the next screen's job")
        screen.hide(mine)
        XCTAssertNil(screen.previews)
    }

    func testASendToTheVaultShowsItsStepAndHasNoStop() throws {
        let library = Library(persist: false, showDemo: false)
        let id = URL(fileURLWithPath: "/tmp/jobs-shoot")
        library.vaultProgress[id] = "Copying 3 of 40: A.jpg"
        let job = try XCTUnwrap(library.backgroundJobs(screen: ScreenJobs()).first)
        XCTAssertEqual(job.name, "Sending photoshoot to the Vault")
        XCTAssertEqual(job.step, "Copying 3 of 40: A.jpg")
        XCTAssertNil(job.fraction)
        XCTAssertNil(job.stop, "the Vault send has no Stop, as before")
    }

    func testTheBlockingSheetsReadIntoTheSharedShapeWithTheirStopLeftInTheirButtons() {
        var paste = BatchPaste.Run(kind: .match, total: 8)
        paste.done = 2
        let pasted = BackgroundJob.batchPaste(paste)
        XCTAssertEqual(pasted.name, "Matching to the frame")
        XCTAssertEqual(pasted.step, "2 of 8")
        XCTAssertEqual(pasted.fraction, 0.25)
        XCTAssertNil(pasted.stop)

        var stack = StackRun.State(mode: StackMode.allCases[0], total: 4)
        stack.done = 4
        XCTAssertEqual(BackgroundJob.stack(stack).fraction, 1)
        XCTAssertNil(BackgroundJob.stack(stack).stop)

        let trail = BackgroundJob.trail(TrailRun.State(total: 0))
        XCTAssertEqual(trail.fraction, 0, "no frames yet is an empty line, not an unknown one")
        XCTAssertEqual(trail.step, "0 of 0")

        XCTAssertEqual(BackgroundJob.reel(ReelRun.State()).step, ReelWords.preparing)
        XCTAssertEqual(BackgroundJob.reel(ReelRun.State(total: 90, done: 45)).fraction, 0.5)

        XCTAssertNil(BackgroundJob.findingRejected.fraction, "the plan has no count, so the line is the quiet full one")
        XCTAssertNil(BackgroundJob.findingRejected.stop)
    }

    func testAnIngestInItsSheetKeepsStopInTheFooterButInThePillHasIt() {
        let shoot = Photoshoot(folder: URL(fileURLWithPath: "/tmp/jobs-shoot"), record: PhotoshootRecord(json: ["id": "shoot-jobs", "name": "ISLANDER"]))
        let job = IngestJob(shoot: shoot)
        XCTAssertNil(BackgroundJob.ingest(job, stop: false).stop)
        XCTAssertNotNil(BackgroundJob.ingest(job).stop)
        XCTAssertEqual(BackgroundJob.ingest(job).name, "Importing ISLANDER")
    }

    func testFractionsStayBetweenNoneAndAll() {
        XCTAssertNil(JobWords.fraction(Int64(5), of: 0))
        XCTAssertEqual(JobWords.fraction(Int64(1), of: 4), 0.25)
        XCTAssertEqual(JobWords.fraction(9, of: 4), 1)
        XCTAssertEqual(JobWords.fraction(-1, of: 4), 0)
    }

    func testTheWordsAvoidShootImportAndWorkingCopyAndEmDashes() {
        let words = [JobWords.ingesting("ISLANDER"), JobWords.previews, JobWords.backingUp("ISLANDER", to: "Photography Vault"),
                     JobWords.cleaningUp("ISLANDER", clearing: false), JobWords.cleaningUp("ISLANDER", clearing: true),
                     JobWords.renaming("ISLANDER"), JobWords.sendingToVault("ISLANDER"), JobWords.exporting, JobWords.exportStep(3, of: 12),
                     JobWords.moreHelp, JobWords.ingestStopHelp, JobWords.previewsStopHelp, JobWords.backupStopHelp, JobWords.cleanupStopHelp,
                     JobWords.backingUpElsewhere("ISLANDER"), JobWords.alternateBackupStopHelp, JobWords.batchPaste(.paste),
                     JobWords.batchPaste(.match), JobWords.batchPaste(.undo), JobWords.stacking, JobWords.trail, JobWords.reel, JobWords.publishing,
                     JobWords.publishUnchanged(3), JobWords.findingRejected]
        for word in words {
            let lower = word.lowercased()
            XCTAssertFalse(lower.replacingOccurrences(of: "photoshoot", with: "").contains("shoot"), word)
            XCTAssertNil(lower.range(of: #"\bimport\b"#, options: .regularExpression), word)
            XCTAssertFalse(lower.contains("working copy"), word)
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
    }
}
