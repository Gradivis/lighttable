//
//  ShootRenameJob.swift
//  LightTable
//
//  LT-PHOTOSHOOT-RENAME: the rename as an app-level job (IngestJob's shape). The Library holds one per photoshoot, by
//  its record id, so leaving the screen never stops it; its progress (files, bytes, ETA) shows in the photoshoot's slot
//  and in ShootRenameBanner. The work is ShootRenameRun, off the main actor; this job does the two steps that need the
//  Library: re-pointing the photoshoot's listings (F5, forward or back) and S7's look at what else runs. A journal
//  left unfinished (LightTable quit, crashed or slept) is found by the banner, which offers Resume or Roll Back:
//  nothing resumes by itself.
//

import Foundation
import Observation

@MainActor
@Observable
final class ShootRenameJob {
    let id: String
    let url: URL
    private(set) var journal: ShootRename.Journal
    private(set) var running = false
    private(set) var filesDone = 0
    private(set) var bytesDone: Int64 = 0
    private(set) var name = ""
    /// LT-RENAME-UI: the step now with its counts ("Copying finals 126 of 126"), for the banner.
    private(set) var status = ""
    private(set) var outcome: ShootRenameRun.Outcome?
    @ObservationIgnored var seams = ShootRenameSeams()
    @ObservationIgnored weak var library: Library?
    @ObservationIgnored private var started: Date?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(journal: ShootRename.Journal, url: URL, library: Library?) {
        self.id = journal.photoshoot
        self.url = url
        self.journal = journal
        self.library = library
        filesDone = journal.filesDone
    }

    var filesTotal: Int { journal.files.count }
    var bytesTotal: Int64 { journal.files.reduce(0) { $0 + $1.bytes } }

    /// The slot's text: the ETA once there is one, else the files.
    var slotText: String {
        guard running, let started, bytesTotal > bytesDone, bytesDone > 0 else { return IngestJob.slotFiles(done: filesDone, total: filesTotal) }
        let elapsed = Date().timeIntervalSince(started)
        guard elapsed >= 3 else { return IngestJob.slotFiles(done: filesDone, total: filesTotal) }
        return IngestJob.slotEta(remaining: bytesTotal - bytesDone, bytesPerSecond: Double(bytesDone) / elapsed)
    }

    var line: String { ShootRenameWords.line(journal, running: running, status: status) }

    /// Runs from where the journal is; `rollBack` turns it into a rollback first. While it runs, starting it does nothing.
    func start(rollBack: Bool = false) {
        guard !running else { return }
        if rollBack, journal.state != .rolledBack, journal.state != .done {
            journal.state = .rollingBack
            try? ShootRename.write(journal, to: url)
        }
        running = true
        outcome = nil
        status = ""
        started = .now
        ShootRename.setRenaming(keys, true)
        task = Task { [weak self] in await self?.drive() }
    }

    /// Awaitable, so tests need no waiting.
    func finished() async { await task?.value }

    private var keys: [String] {
        [journal.photoshoot] + ["F3"].compactMap { journal.folders[$0] }.flatMap { [Library.pathKey(URL(fileURLWithPath: $0.from)), Library.pathKey(URL(fileURLWithPath: $0.to))] }
    }

    private func drive() async {
        var run = ShootRenameRun(journal: journal, url: url, seams: seams)
        run.progress = { [weak self] files, bytes, name in
            Task { @MainActor in self?.progressed(files: files, bytes: bytes, name: name) }
        }
        run.status = { [weak self] text in
            Task { @MainActor in if self?.running == true { self?.status = text } }
        }
        var (current, result) = await Self.detached(run) { $0.run() }
        while case let .needsLibrary(step) = result {
            journal = current.journal
            var problem: String?
            switch step {
            case .f5:
                if let library { problem = library.renameRepoint(journal, back: journal.state == .rollingBack) } else { problem = ShootRenameWords.libraryGone }
            default:
                current.othersRunning = library?.renameOthersRunning(journal)
            }
            (current, result) = await Self.detached(current) { [problem] in $0.libraryDone(step, problem: problem) }
        }
        run = current
        journal = run.journal
        filesDone = journal.filesDone
        outcome = result
        running = false
        ShootRename.setRenaming(keys, false)
        library?.renameEnded(self)
    }

    private nonisolated static func detached(_ run: ShootRenameRun, _ work: @escaping @Sendable (inout ShootRenameRun) -> ShootRenameRun.Outcome) async -> (ShootRenameRun, ShootRenameRun.Outcome) {
        await Task.detached(priority: .userInitiated) {
            var copy = run
            let outcome = work(&copy)
            return (copy, outcome)
        }.value
    }

    private func progressed(files: Int, bytes: Int64, name: String) {
        guard running else { return }
        filesDone = files
        bytesDone = bytes
        self.name = name
    }
}

extension Library {
    func renameJob(for shoot: Photoshoot) -> ShootRenameJob? { renameJobs[shoot.record.id] }

    /// A rename runs on the photoshoot at this folder (the old one or the new).
    func renaming(_ folder: URL) -> Bool {
        renameJobs.values.contains { job in
            guard job.running else { return false }
            guard let move = job.journal.folders["F3"] else {
                // LT-RENAME-UI: a name-only rename moves no folder; its photoshoot is busy where it is.
                return allPhotoshoots.contains { $0.record.id == job.id && Self.same($0.folder, folder) }
            }
            return Self.same(URL(fileURLWithPath: move.from), folder) || Self.same(URL(fileURLWithPath: move.to), folder)
        }
    }

    /// `Records/Photoshoots/<id>/rename-job.json`: by id, so it never moves with a folder. Nil with no record store.
    static func renameJournalURL(id: String) -> URL? {
        RecordStore.current.map { ShootRename.journalURL(in: $0.directory(.photoshoot, id)) }
    }

    /// A rename of this photoshoot that was left unfinished (and isn't running now), for the banner.
    func unfinishedRename(for shoot: Photoshoot) -> ShootRename.Journal? {
        guard renameJobs[shoot.record.id]?.running != true, let url = Self.renameJournalURL(id: shoot.record.id),
              let journal = ShootRename.read(url), journal.unfinished else { return nil }
        return journal
    }

    /// S0: why a rename can't start now, in one sentence; nil when it can.
    func renameRefusal(_ shoot: Photoshoot, newName: String) -> String? {
        if shoot.isDemo { return "Not for the example photoshoot." }
        if isArchived(shoot) { return "An archived photoshoot can't be renamed. Unarchive it first." }
        if RecordStore.current == nil { return "LightTable's record store isn't on, so the rename has nowhere to keep its journal. Nothing was changed." }
        if renameJobs[shoot.record.id]?.running == true { return "This photoshoot is being renamed already." }
        if unfinishedRename(for: shoot) != nil { return "An earlier rename of this photoshoot isn't finished: Resume it or Roll It Back first." }
        if nameTaken(newName, except: shoot) { return "Another photoshoot is called that, or was, so nothing was renamed." }
        if isCheckedOut(shoot) { return LocalWorkbenchWords.checkedOut(shoot.record.name) }
        if photoshootBusy(shoot.folder) || cleanupActive(for: shoot) { return RegistrationWords.busy(shoot.record.name) }
        let top = Self.pathKey(shoot.folder)
        if PublishJob.publishing.contains(where: { $0.galleryFolder.map { Self.pathKey($0) == top || Self.pathKey($0).hasPrefix(top + "/") } ?? false }) {
            return "A gallery of this photoshoot is being published now, so nothing was renamed."
        }
        if MobileMirrorJob.shared.isBusy { return "Update Mobile Mirror is running now, so nothing was renamed. Try again once it is done." }
        if ExportSheetModel.running(shoot: shoot.record.name) { return "An export from this photoshoot is running now, so nothing was renamed." }
        if FinalsPhotosSyncNow.shared.running || photosLock.busy() { return ShootRenameWords.syncRunning }
        if workbenchAway(shoot) { return "The \(RawWorkbench.name) drive isn't connected, so nothing was renamed: its folder is renamed too." }
        if let refusal = workbenchRefusal(shoot.record.photoDumpPath) { return refusal }
        if let refusal = vaultPlace(shoot).refusal { return refusal + " The Vault's folder is renamed too." }
        return nil
    }

    enum SettingsRename: Equatable {
        case unchanged
        case refused(String)
        /// Ask first: the confirmation sheet plans and starts the job with this name.
        case confirm(String)
    }

    /// LT-RENAME-UI: what Return in Settings › About's name field does. Writes nothing.
    func settingsRename(_ shoot: Photoshoot, typed: String) -> SettingsRename {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.precomposedStringWithCanonicalMapping == shoot.record.name.precomposedStringWithCanonicalMapping { return .unchanged }
        if let problem = PhotoshootName.problem(name) { return .refused(problem) }
        if let refusal = renameRefusal(shoot, newName: name) { return .refused(refusal) }
        return .confirm(name)
    }

    func renameRequest(_ shoot: Photoshoot, newName: String, folderName: String?) -> ShootRename.Request {
        ShootRename.Request(photoshoot: shoot.record.id, oldName: shoot.record.name, newName: newName,
                            folderName: folderName ?? ShootRename.defaultFolderName(newName), aliases: shoot.record.aliases,
                            shootFolder: shoot.folder, finals: shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true),
                            workbench: shoot.record.photoDumpPath, vault: vaultPlace(shoot).folder?.path, settings: personas.folder)
    }

    /// S0 and S1 with no writes: the dry run (the same code the rename runs).
    func planRename(_ shoot: Photoshoot, newName: String, folderName: String?) async -> ShootRename.Plan {
        if let refusal = renameRefusal(shoot, newName: newName) { return ShootRename.Plan(refusal: refusal) }
        let request = renameRequest(shoot, newName: newName, folderName: folderName)
        return await Task.detached(priority: .userInitiated) { ShootRename.plan(request) }.value
    }

    /// Plans again, writes the journal, then starts the job. Nil when started, else one sentence and nothing changed.
    func startRename(_ shoot: Photoshoot, newName: String, folderName: String?, seams: ShootRenameSeams = ShootRenameSeams()) async -> String? {
        let plan = await planRename(shoot, newName: newName, folderName: folderName)
        if let refusal = plan.refusal { return refusal }
        guard let journal = plan.journal, let url = Self.renameJournalURL(id: shoot.record.id) else { return "Nothing was renamed." }
        // Checked again after the plan's hashing, which took a while.
        if let refusal = renameRefusal(shoot, newName: newName) { return refusal }
        do { try ShootRename.write(journal, to: url) } catch { return "The rename's journal couldn't be written (\(error.localizedDescription)), so nothing was renamed." }
        let job = ShootRenameJob(journal: journal, url: url, library: self)
        job.seams = seams
        renameJobs[shoot.record.id] = job
        job.start()
        return nil
    }

    /// The banner's Resume or Roll Back of an unfinished rename. Nil when started, else one sentence.
    @discardableResult
    func resumeRename(_ shoot: Photoshoot, rollBack: Bool, seams: ShootRenameSeams = ShootRenameSeams()) -> String? {
        if let job = renameJobs[shoot.record.id], job.running { return nil }
        guard let url = Self.renameJournalURL(id: shoot.record.id), let journal = ShootRename.read(url), journal.unfinished else {
            return "There is no unfinished rename of this photoshoot."
        }
        if !rollBack, FinalsPhotosSyncNow.shared.running { return ShootRenameWords.syncRunning }
        let job = ShootRenameJob(journal: journal, url: url, library: self)
        job.seams = seams
        renameJobs[shoot.record.id] = job
        job.start(rollBack: rollBack)
        return nil
    }

    /// F5, forward or back: the photoshoot's listing and every gallery inside its folder follow the folder (bookmark,
    /// record store path with the old one kept in its history, persona map, Keychain owner), through Re-point's own code.
    func renameRepoint(_ journal: ShootRename.Journal, back: Bool) -> String? {
        guard let move = journal.folders["F3"] else { return nil }
        let old = URL(fileURLWithPath: back ? move.to : move.from, isDirectory: true), new = URL(fileURLWithPath: back ? move.from : move.to, isDirectory: true)
        let oldKey = Self.pathKey(old)
        let inside = galleries.filter { Self.pathKey($0.folder) == oldKey || Self.pathKey($0.folder).hasPrefix(oldKey + "/") }
        if registrations.contains(where: { $0.kind == .photoshoot && $0.path == oldKey }) {
            let r = Registration(kind: .photoshoot, path: oldKey, state: .dead)
            let listed = Set(registrations.filter { !($0.kind == r.kind && $0.path == r.path) }.map { Self.pathKey($0.folder) })
            let ids = Set(photoshoots.filter { !Self.same($0.folder, old) }.map(\.record.id))
            let check = Repoint.check(r, expectedID: journal.photoshoot, newFolder: new, listed: listed, listedIDs: ids)
            if let problem = repoint(check, forRename: true) { return problem }
        }
        for gallery in inside {
            let path = Self.pathKey(gallery.folder)
            let moved = URL(fileURLWithPath: Self.pathKey(new) + path.dropFirst(oldKey.count), isDirectory: true)
            let r = Registration(kind: .gallery, path: path, state: .dead)
            let listed = Set(registrations.filter { !($0.kind == r.kind && $0.path == r.path) }.map { Self.pathKey($0.folder) })
            let ids = Set(galleries.filter { !Self.same($0.folder, gallery.folder) }.compactMap(\.galleryID))
            let check = Repoint.check(r, expectedID: gallery.galleryID, newFolder: moved, listed: listed, listedIDs: ids)
            if let problem = repoint(check, forRename: true) { return problem }
        }
        return nil
    }

    /// S7's look: a sync, backup, export or Photos run going on now, or nil.
    func renameOthersRunning(_ journal: ShootRename.Journal) -> String? {
        if FinalsPhotosSyncNow.shared.running { return "Sync Finals to Photos Now is running." }
        if ExportSheetModel.running(shoot: journal.to) || ExportSheetModel.running(shoot: journal.from) { return "An export from this photoshoot is running." }
        if let shoot = allPhotoshoots.first(where: { $0.record.id == journal.photoshoot }), photoshootJobsRunning(shoot.folder) || cleanupActive(for: shoot) {
            return "A backup, import or Clean Up of this photoshoot is running."
        }
        return nil
    }

    /// The job ended: the records are read again (the name and the folder have changed, or changed back).
    func renameEnded(_ job: ShootRenameJob) {
        reloadPhotoshoots()
    }
}

extension ShootRename {
    /// The folder name on disk a new name gives by default: brackets dropped, spaces kept ("Forest Cabin (Elba)" is
    /// "Forest Cabin Elba").
    static func defaultFolderName(_ name: String) -> String {
        name.filter { !"()[]/:".contains($0) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The report, for Artemis and the banner: counts, hashes, aliases, what was skipped and where each held original went.
    static func report(_ j: Journal) -> [String: Any] {
        let switched = j.files.filter { $0.state == .switched || $0.state == .vaultDone }
        return ["state": j.state.rawValue, "step": j.step.rawValue, "from": j.from, "to": j.to, "folder_name": j.folderName, "slug": j.slug,
                "renamed": switched.count, "planned": j.files.count,
                "hashes_ok": j.files.allSatisfy { $0.sha256After == nil || $0.sha256After == $0.sha256Before },
                "aliases_written": j.records[RecordKey.name.rawValue] == "done", "skipped": j.skipped,
                "trashed": j.files.compactMap(\.trashed).filter { !$0.isEmpty }, "map": j.map ?? NSNull(),
                "folders": j.folders.keys.sorted().compactMap { k in j.folders[k].map { ["step": k, "from": $0.from, "to": $0.to, "done": $0.done] as [String: Any] } },
                "notes": j.notes + (j.maybeDuplicatedInPhotos ? ["The rename was picked up again after LightTable stopped mid-way; until then the Photos sync may have imported some renamed finals a second time."] : []),
                "problem": j.problem ?? NSNull()]
    }
}

extension ShootRenameWords {
    static let libraryGone = "LightTable's library isn't there to follow the folder, so nothing more was done."

    /// The banner's headline.
    static func line(_ j: ShootRename.Journal, running: Bool, status: String = "") -> String {
        let names = "\u{201C}\(j.from)\u{201D} to \u{201C}\(j.to)\u{201D}"
        switch j.state {
        case .running where running: return "Renaming the photoshoot \(names): " + (status.isEmpty ? stepWords(j.step) : status)
        case .rollingBack where running: return "Putting the photoshoot back to \u{201C}\(j.from)\u{201D}\u{2026}"
        case .running, .stopped: return "Renaming the photoshoot \(names) stopped at \(stepWords(j.step))." + (j.problem.map { " " + $0 } ?? "")
        case .rollingBack: return "Putting the photoshoot back to \u{201C}\(j.from)\u{201D} stopped." + (j.problem.map { " " + $0 } ?? "")
        case .rolledBack: return "The photoshoot is back to \u{201C}\(j.from)\u{201D}." + (j.problem.map { " Why: " + $0 } ?? "")
        case .done: return "The photoshoot is renamed \(names)."
        }
    }

    static func stepWords(_ step: ShootRename.Step) -> String {
        switch step {
        case .copy: "copying and checking the finals"
        case .records: "updating its records"
        case .hold: "setting the old finals aside"
        case .f1: "renaming its RAW Workbench folder"
        case .f2: "pausing the Photos sync"
        case .f3: "renaming its iCloud folder"
        case .f4: "updating its records' folders"
        case .f5: "following the folder in LightTable"
        case .f6: "updating the Photos sync"
        case .f7: "renaming its Vault folder"
        case .vault: "renaming its finals on the Vault"
        case .settle: "waiting for iCloud to settle"
        case .map: "writing the rename map"
        case .trash: "moving the old finals to the Trash"
        case .finished: "done"
        }
    }

    static let resume = "Resume"
    static let rollBack = "Roll Back"
    static let carryOn = "Carry On Rolling Back"
}
