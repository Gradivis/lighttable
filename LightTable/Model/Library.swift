//
//  Library.swift
//  LightTable
//
//  The list of galleries: the Finals folders the user has added (remembered as bookmarks, so a renamed or moved
//  folder is still found) plus the demo galleries, and the personas they belong to. Removing a gallery only forgets
//  it; the folder and its sidecar stay as they are.
//

import AppKit
import LightTableKit
import Observation

@Observable
@MainActor
final class Library {
    private(set) var galleries: [Gallery] = []
    private(set) var demos: [Gallery] = []
    let personas: PersonaRegistry
    /// The app-wide places New Photoshoot uses (alpha 32), in places.json in Application Support (alpha 59: always on
    /// this Mac, even when the personas are in iCloud Drive).
    let places: StoragePlaces
    /// Alpha 59: where the personas are read from and copied to; nil in snapshots and checks that keep no settings.
    @ObservationIgnored let settingsLocation: SettingsLocation?
    /// Alpha 63: how drives are looked at; tests put fake drives here.
    @ObservationIgnored var volumeProbe = VolumeProbe.live
    /// The Photos sync's lock a rename looks at before it is offered; tests put a stand-in here, never the real one.
    @ObservationIgnored var photosLock = PhotosSyncLock.shared
    /// New Photoshoot asked for from the File menu, for the window to show.
    var newPhotoshootAsked = false
    /// The Batch delete sheet asked for from File › Batch Delete… (alpha 37; from Home's button until alpha 48).
    var batchDeleteAsked = false
    /// E2: the Export sheet asked for, by any of its entry points (ExportJob.swift); the sheet shows while it is set.
    var exportRequest: ExportAsk?
    /// E2: the photos selected on the screen now, for File › Export Photo… (nil: nothing selected, the item is off).
    var exportCandidate: ExportAsk?
    var showDemo: Bool {
        didSet {
            preferences?.set(showDemo, forKey: Self.showDemoKey)
            Task { await loadDemos() }
        }
    }

    /// False for snapshots, which must not read or change the user's list.
    private let persist: Bool
    /// Combined pass A: where the registrations and app-wide switches are kept (preferences.json); nil when not persisting.
    @ObservationIgnored let preferences: PreferencesStore?
    /// Slice 2a: kept beside preferences.json (in memory when that is).
    @ObservationIgnored var temporaryWorkingFolders = TemporaryWorkingFolders(folder: nil)
    private static let bookmarksKey = "galleryBookmarks"
    private static let showDemoKey = "showDemo"

    var all: [Gallery] { galleries + (showDemo ? demos : []) }
    /// Clients with a folder, read from every persona's Clients folder (ClientStore), and their documents by folder.
    private(set) var records: [Client] = []
    private(set) var documents: [URL: [ClientDocument]] = [:]
    /// A gallery opened from the menu, for the window to show.
    var opened: Gallery.ID?
    /// A photoshoot New Photoshoot just made with Create and Add, whose screen opens Add from a Card or Folder (alpha 36).
    var addOriginalsTo: Photoshoot.ID?
    /// FU1: the photo the next photoshoot screen opens at (a licensed photo or a search hit), until that screen takes it.
    var reveal: PhotoReveal?
    /// TOOLS2: where Artemis's open_view asked a photoshoot's screen to go, until that screen has gone there.
    var viewAsk: ShootViewAsk?
    /// Alpha 50: one ingest per photoshoot, held here so it outlives its sheet and the photoshoot's screen.
    private(set) var ingestJobs: [Photoshoot.ID: IngestJob] = [:]

    func ingestJob(for shoot: Photoshoot) -> IngestJob? { ingestJobs[shoot.id] }
    /// LT-PHOTOSHOOT-RENAME (ShootRenameJob.swift): one rename per photoshoot, by its record id (its folder changes as it
    /// runs), held here so leaving the screen never stops it.
    var renameJobs: [String: ShootRenameJob] = [:]
    /// V3: the culling hints' run, which each finished ingest queues its photoshoot on; the window sets it (never a test).
    @ObservationIgnored var cullHints: CullingHintsRun?

    // MARK: Alpha 51: backup, relink, the Lightroom catalogue folder

    /// One BackupJob per destination (by its id); a photoshoot asking while its destination is busy waits its turn, and
    /// one asking while its own backup runs gets a follow-up run (review fix 4).
    private(set) var backupJobs: [String: BackupJob] = [:]
    @ObservationIgnored private var backupQueue: [String: [(Photoshoot.ID, BackupSeams)]] = [:]
    /// Slice backup-all: photoshoots whose next Photography Vault run is Back Up Now (the whole photoshoot), queued or not.
    @ObservationIgnored private var wholeVaultRequests: Set<Photoshoot.ID> = []
    /// Review fix 5: what the last backup request or run had to say, per photoshoot, until dismissed or the next run.
    private(set) var backupNotices: [Photoshoot.ID: String] = [:]
    /// Slice 3: a backup of one photoshoot to a folder he chose while the Vault could not be used (AlternateBackup.swift).
    var alternateBackupJobs: [Photoshoot.ID: BackupJob] = [:]
    /// Photoshoots whose chosen folder is being checked and recorded off the main thread, before their job starts.
    var alternateBackupStarting: Set<Photoshoot.ID> = []
    var alternateBackupNotices: [Photoshoot.ID: String] = [:]
    @ObservationIgnored private var relinkOfferDismissed: Set<Photoshoot.ID> = []
    /// The photoshoot whose Settings panel should open Relink Originals… (Link in the question after Update finals).
    var relinkRequested: Photoshoot.ID?
    @ObservationIgnored private var catalogueOfferDismissed: Set<String> = []

    func backupJob(for shoot: Photoshoot) -> BackupJob? {
        let mine = backupJobs.values.filter { $0.shoot.id == shoot.id }
        return mine.first { $0.running } ?? mine.first
    }

    func backupNotice(for shoot: Photoshoot) -> String? {
        guard let notice = backupNotices[shoot.id] else { return nil }
        // Review fix F2 (alpha 52): a "waiting" notice goes once no switched-on destination has this photoshoot queued.
        let waiting = places.backups.contains { notice == BackupWords.waiting($0.name) || notice == BackupWords.again($0.name) }
        if waiting, !places.backups.contains(where: { d in d.enabled && (backupQueue[d.id] ?? []).contains { $0.0 == shoot.id } }) { return nil }
        return notice
    }
    func dismissBackupNotice(_ shoot: Photoshoot) { backupNotices[shoot.id] = nil }

    /// MCP-BACKUP: whether a backup of the photoshoot waits in `d`'s queue (behind another photoshoot's, or a follow-up).
    func backupQueued(_ shoot: Photoshoot, on d: BackupDestination) -> Bool { (backupQueue[d.id] ?? []).contains { $0.0 == shoot.id } }
    /// MCP-BACKUP: the last Send Finals to Vault Artemis started, per photoshoot, until LightTable quits; and its run.
    @ObservationIgnored var artemisVaultCopyResults: [Photoshoot.ID: VaultCopy.Outcome] = [:]
    @ObservationIgnored var artemisVaultCopy: Task<Void, Never>?
    @ObservationIgnored var artemisVaultCopySeams = VaultCopySeams()
    /// MULTI-a: the last batch of backups Artemis started (back_up_now with items), one after another; in memory only.
    @ObservationIgnored var artemisBackupSequence: BackupSequence?
    /// MULTI-a: whether any backup waits in the destination's queue.
    func backupQueued(on id: String) -> Bool { !(backupQueue[id] ?? []).isEmpty }

    /// Starts backing the photoshoot up to every switched-on destination. Nil when started, else one sentence (switched
    /// off, nothing set up, a relinked photoshoot, an unknown client, or waiting), which is also kept as its notice.
    /// Combined pass G: `only`, one destination's id (Back up now: the Photography Vault), else every switched-on one.
    @discardableResult
    func startBackup(_ shoot: Photoshoot, only: String? = nil, seams: BackupSeams = BackupSeams()) -> String? {
        let sentence = cleanupActive(for: shoot) ? CleanupWords.inProgress : requestBackup(photoshoot(shoot.id) ?? shoot, only: only, seams: seams)
        if let sentence { backupNotices[shoot.id] = sentence }
        return sentence
    }

    private func requestBackup(_ shoot: Photoshoot, only: String?, seams: BackupSeams) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        if shoot.record.originalsRelinked { return BackupWords.relinked }
        if isCheckedOut(shoot) { return LocalWorkbenchWords.checkedOut(shoot.record.name) }
        if let refusal = workbenchRefusal(shoot.record.photoDumpPath) { return refusal }
        let listed = places.backups.filter { only == nil || $0.id == only }
        guard let first = listed.first else { return only == PhotographyVault.destinationID ? VaultBackupWords.noVault : BackupWords.noDestination }
        let enabled = listed.filter(\.enabled)
        guard !enabled.isEmpty else { return BackupWords.switchedOff(first.name) }
        // Review fix 10: a client photoshoot whose client can't be found is never backed up without its client folder.
        if shoot.record.client != nil, knownClient(of: shoot) == nil { return BackupWords.clientUnknown }
        if only != PhotographyVault.destinationID, Backup.noOriginals(shoot) { return BackupWords.noOriginalsHere }
        if only == PhotographyVault.destinationID { wholeVaultRequests.insert(shoot.id) }
        var notice: String?
        var refused: [String] = [], started: [String] = []
        for d in enabled {
            // Slice H: the Vault is never written to while it is not connected or not the recorded drive.
            if let refusal = destinationRefusal(d) { refused.append(refusal); continue }
            if let job = backupJobs[d.id], job.running {
                if !(backupQueue[d.id] ?? []).contains(where: { $0.0 == shoot.id }) { backupQueue[d.id, default: []].append((shoot.id, seams)) }
                notice = job.shoot.id == shoot.id ? BackupWords.again(d.name) : BackupWords.waiting(d.name)
                continue
            }
            launchBackup(shoot, to: d, seams: seams)
            started.append(d.name)
        }
        // Review fix: a skipped Vault beside a backup that did start or queue is said as both, never as nothing done.
        guard !refused.isEmpty else { return notice }
        if started.isEmpty, notice == nil { return refused.joined(separator: " ") }
        let skipped = vaultState == .notConnected ? "The \(PhotographyVault.name) is not connected, so it was skipped."
            : "The drive at the \(PhotographyVault.name)'s place is not the \(PhotographyVault.name), so it was skipped."
        let names = started.joined(separator: " and ")
        let going: String? = started.isEmpty ? nil : "Backing up to " + names + "."
        return [notice, going, skipped].compactMap { $0 }.joined(separator: " ")
    }

    /// The client record itself (a client folder, or one named in a gallery), never a stand-in made from the id.
    func knownClient(of shoot: Photoshoot) -> Client? {
        guard let id = shoot.record.client else { return nil }
        return allClients.first { $0.id == id } ?? galleries(of: shoot).lazy.compactMap(\.client).first { $0.id == id }
    }

    private func launchBackup(_ shoot: Photoshoot, to d: BackupDestination, seams: BackupSeams, keepNotice: Bool = false) {
        let persona = personas.persona(shoot.record.persona).map(PhotoshootPlan.personaFolderName) ?? shoot.record.persona
        let clientFolder = knownClient(of: shoot).map(PhotoshootPlan.clientFolderName)
        let job = BackupJob(shoot: shoot, destination: d)
        job.seams = seams
        if d.id == PhotographyVault.destinationID { job.whole = wholeVaultRequests.remove(shoot.id) != nil }
        job.onEnd = { [weak self] job in self?.backupEnded(job) }
        backupJobs[d.id] = job
        if !keepNotice { backupNotices[shoot.id] = nil }
        job.start(personaFolder: persona, clientFolder: clientFolder)
    }

    private func backupEnded(_ job: BackupJob) {
        // Review fix F2 (alpha 52): a run with nothing to say leaves the last notice (a follow-up keeps the first's).
        if let notice = job.result.flatMap(Self.notice) { backupNotices[job.shoot.id] = notice }
        // Alpha 54: the records are read again off the main thread; the next queued backup starts with them.
        let id = job.destination.id
        refreshAfterRun { [weak self] in
            self?.drainBackupQueue(id)
            self?.artemisBackupBatchEnded(job)
        }
    }

    /// Alpha 54: the records read again after a backup or a clean-up ended, in the order they ended, then `then` (the
    /// tests wait on it).
    @ObservationIgnored private(set) var endedRefresh: Task<Void, Never>?

    private func refreshAfterRun(then: @escaping () -> Void) {
        let previous = endedRefresh
        endedRefresh = Task {
            await previous?.value
            await refreshPhotoshoots()
            then()
        }
    }

    /// MCP slice 2: a stop from Artemis takes this photoshoot's queued follow-ups with it, so none starts when the run ends.
    func dropQueuedBackups(of id: Photoshoot.ID) {
        defer { artemisBackupSequence?.advance() }
        for key in backupQueue.keys { backupQueue[key]?.removeAll { $0.0 == id } }
        if let notice = backupNotices[id], places.backups.contains(where: { notice == BackupWords.again($0.name) || notice == BackupWords.waiting($0.name) }) {
            backupNotices[id] = nil
        }
    }

    /// Starts the first queued backup for the destination that can start now. Review fix 2a (alpha 52): one whose
    /// photoshoot has a clean-up under way stays queued, in its place, until the clean-up ends.
    private func drainBackupQueue(_ id: String) {
        // MULTI-a review: a queued run dropped here frees the destination with no run ending, so Artemis's batch, if it
        // waits on it, is tried again (declared first, so it runs after the held runs are put back).
        defer { artemisBackupSequence?.advance() }
        guard backupJobs[id]?.running != true else { return }
        let finished = backupJobs[id]?.shoot.id
        var held: [(Photoshoot.ID, BackupSeams)] = []
        defer { if !held.isEmpty { backupQueue[id] = held + (backupQueue[id] ?? []) } }
        while var queue = backupQueue[id], !queue.isEmpty {
            let (next, seams) = queue.removeFirst()
            backupQueue[id] = queue
            guard let shoot = photoshoot(next), let d = places.backups.first(where: { $0.id == id && $0.enabled }) else {
                if let stale = backupNotices[next], places.backups.contains(where: { stale == BackupWords.waiting($0.name) }) { backupNotices[next] = nil }
                continue
            }
            if cleanupActive(for: shoot) {
                held.append((next, seams))
                continue
            }
            // Review fix F1 (alpha 52): the client is checked again when a queued backup starts.
            if shoot.record.client != nil, knownClient(of: shoot) == nil {
                backupNotices[next] = BackupWords.clientUnknown
                continue
            }
            if let refusal = destinationRefusal(d) {
                backupNotices[next] = refusal
                continue
            }
            launchBackup(shoot, to: d, seams: seams, keepNotice: next == finished)
            return
        }
    }

    /// Backups held back by a clean-up, started once it has ended.
    private func resumeQueuedBackups() {
        for id in backupQueue.keys { drainBackupQueue(id) }
    }

    /// The one line a finished run leaves on the photoshoot's screen, or nil when there is nothing to say.
    nonisolated static func notice(_ r: BackupResult) -> String? {
        if let problem = r.problem { return problem }
        if r.offline { return BackupWords.offline(r.destination) }
        if let noSpace = r.noSpace { return noSpace }
        // Review fix F2 (alpha 52): the made-folder sentence never hides a failure; both are said.
        let trouble = r.lines.first { $0.hasPrefix("Not backed up:") || $0.hasPrefix("Left as they are") }
        let said = [trouble, r.madeFolder].compactMap { $0 } + (r.folder?.notes ?? [])
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// Review fix 6: after an ingest that ran cleanly to its end (not stopped, nothing failed, no full disk, no card
    /// removed, the index written): a backup, only to switched-on destinations.
    private func ingestEnded(_ job: IngestJob) {
        // Slice 2a: a temporary copy is neither catalogued nor backed up until it is moved across to the Workbench.
        if isTemporaryCopy(job.shoot) { return }
        // V3: culling hints for the originals the run verified, read while the Mac is idle (nothing with the switch off).
        if let cullHints, let cull = CullShoot(photoshoot(job.shoot.id) ?? job.shoot) { cullHints.enqueue(cull) }
        // Alpha 52: the Lightroom catalog's folder, in the RAW Workbench, once the first ingest has run.
        if let shoot = photoshoot(job.shoot.id) ?? Optional(job.shoot), let lightroom = LightroomCatalogue.folder(for: shoot) {
            Task.detached(priority: .utility) { if !PhotoshootPlan.isFolder(lightroom) { _ = LightroomCatalogue.make(for: shoot) } }
        }
        // Slice S6: no date of shoot typed in New Photoshoot, so take the commonest capture day of the originals.
        if let shoot = photoshoot(job.shoot.id), !shoot.isDemo, shoot.record.shootDay == nil, !shoot.record.photoDumpPath.isEmpty {
            let (folder, dump) = (shoot.folder, URL(fileURLWithPath: shoot.record.photoDumpPath))
            Task { [weak self] in
                let day = await Task.detached(priority: .utility) { ShootDay.captured(in: dump) }.value
                guard let day, PhotoshootRecord.setShootDay(day, in: folder) == nil else { return }
                self?.reloadPhotoshoots()
            }
        }
        guard let r = job.result, !r.stopped, r.failed.isEmpty, r.noSpace == nil, !r.cardRemoved, r.indexProblem == nil,
              places.backups.contains(where: \.enabled) else { return }
        startBackup(photoshoot(job.shoot.id) ?? job.shoot)
    }

    /// Combined pass G: why Back up now (this photoshoot to the Photography Vault, now) can't start, or nil. Read
    /// without touching a disk beyond the Vault's volume check (and, for a photoshoot with no RAW Workbench folder, one
    /// read of its originals.json, MULTI-a2), so the button can be dimmed with its reason. `left`:
    /// how many originals are not yet verified on the Vault, and `total` how many the index holds; nil while not known.
    func vaultBackupRefusal(_ shoot: Photoshoot, left: Int?, total: Int? = nil) -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        guard let d = places.backups.first(where: { $0.id == PhotographyVault.destinationID }) else { return VaultBackupWords.noVault }
        if let state = vaultState, !state.allowsWriting { return PhotographyVault.guarding(volumeProbe).line(state) }
        if !d.enabled { return BackupWords.switchedOff(d.name) }
        if shoot.record.originalsRelinked { return BackupWords.relinked }
        if ingestJobs[shoot.id]?.running == true { return VaultBackupWords.ingesting }
        if cleanupActive(for: shoot) { return CleanupWords.inProgress }
        if backupJobs.values.contains(where: { $0.running && ($0.shoot.id == shoot.id || $0.destination.id == d.id) })
            || alternateBackupRunning(for: shoot.id) { return VaultBackupWords.running }
        // Review fix: an empty index is nothing to back up yet, not everything backed up.
        // MULTI-a2: with no RAW Workbench folder only a finals-only photoshoot (no originals) is backed up: its folder.
        // (Not relinked here, so this is Backup.noOriginals, with originals.json read once.)
        if shoot.record.photoDumpPath.isEmpty {
            guard let index = OriginalsIndex.readChecked(in: shoot.folder) else { return OriginalsIndex.notReady("nothing can be backed up yet") }
            return index.isEmpty ? nil : BackupWords.workingCopyGone
        }
        if total == 0 { return VaultBackupWords.nothingYet }
        return nil
    }

    /// Delete and Batch delete on a relinked location: refused, in one sentence.
    func deleteRefusal(of shoot: Photoshoot) -> String? { shoot.record.originalsRelinked ? RelinkWords.readOnly : nil }

    /// Whether to ask, after the finals are brought up to date, to relink to the backup: once backed up, not yet
    /// relinked, and not turned down this session.
    func offersRelink(_ shoot: Photoshoot) -> Bool {
        let shoot = photoshoot(shoot.id) ?? shoot
        return !shoot.isDemo && !shoot.record.originalsRelinked && !shoot.record.photoDumpPath.isEmpty && Relink.suggestion(for: shoot) != nil && !relinkOfferDismissed.contains(shoot.id)
    }

    func dismissRelinkOffer(_ shoot: Photoshoot) { relinkOfferDismissed.insert(shoot.id) }

    /// Relinks after a check where everything matched, then reads the records again. Nil when done, else one sentence.
    func relink(_ shoot: Photoshoot, with report: RelinkReport) -> String? {
        if cleanupActive(for: shoot) { return CleanupWords.inProgress }
        if migrating.contains(shoot.id) || isCheckedOut(shoot) || ingestJobs[shoot.id]?.running == true || backupJob(for: shoot)?.running == true
            || alternateBackupRunning(for: shoot.id) { return RelinkWords.busy }
        let problem = Relink.apply(report, to: photoshoot(shoot.id) ?? shoot)
        reloadPhotoshoots()
        return problem
    }

    func undoRelink(_ shoot: Photoshoot) -> String? {
        let problem = Relink.undo(photoshoot(shoot.id) ?? shoot)
        reloadPhotoshoots()
        return problem
    }

    /// A Lightroom catalog in the photoshoot's Catalogue/Lightroom folder to offer for linking: only while none is
    /// linked, and not one turned down this session.
    func catalogueOffer(for shoot: Photoshoot) -> URL? {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo, shoot.record.lightroomCatalog == nil else { return nil }
        return LightroomCatalogue.found(for: shoot).first { !catalogueOfferDismissed.contains($0.path) }
    }

    /// The same, from a listing already made off the main thread.
    func catalogueOffer(for shoot: Photoshoot, found: [URL]) -> URL? {
        let shoot = photoshoot(shoot.id) ?? shoot
        guard !shoot.isDemo, shoot.record.lightroomCatalog == nil else { return nil }
        return found.first { !catalogueOfferDismissed.contains($0.path) }
    }

    func dismissCatalogueOffer(_ catalog: URL) { catalogueOfferDismissed.insert(catalog.path) }

    // MARK: Alpha 52: Clean Up RAW Workbench

    private(set) var cleanupJobs: [Photoshoot.ID: CleanupJob] = [:]
    private(set) var cleanupNotices: [Photoshoot.ID: String] = [:]
    @ObservationIgnored private var cleanupOfferDismissed: Set<Photoshoot.ID> = []
    /// The photoshoot whose screen should open Clean Up RAW Workbench… (File menu, the prompt).
    var cleanupRequested: Photoshoot.ID?
    /// The photoshoot whose screen is showing, for the File menu's item.
    var photoshootOnScreen: Photoshoot.ID?
    /// Alpha 64: the progress line of each photoshoot whose Vault copy is being made (VaultCopy.swift).
    var vaultProgress: [Photoshoot.ID: String] = [:]

    func cleanupJob(for shoot: Photoshoot) -> CleanupJob? { cleanupJobs[shoot.id] }
    func cleanupNotice(for shoot: Photoshoot) -> String? { cleanupNotices[shoot.id] }
    func dismissCleanupNotice(_ shoot: Photoshoot) { cleanupNotices[shoot.id] = nil }

    /// Starts checking the photoshoot's RAW Workbench copy against Backup Drive (Clean Up's first part; nothing moves until
    /// its confirmation). Nil when started or already running, else one sentence. The checks that read a disk (the
    /// destination online, Lightroom, the paths) are made again by the job itself, off the main thread.
    @discardableResult
    func startCleanup(_ shoot: Photoshoot, seams: CleanupSeams = CleanupSeams()) async -> String? {
        var shoot = photoshoot(shoot.id) ?? shoot
        if let job = cleanupJobs[shoot.id], job.active { return nil }
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        if migrating.contains(shoot.id) || isCheckedOut(shoot) { return CleanupWords.busy }
        if shoot.record.originalsRelinked { return CleanupWords.relinked }
        if let refusal = workbenchRefusal(shoot.record.photoDumpPath) { return refusal }
        // Alpha 55 review: a photoshoot still downloading is not known yet, so it can't be checked for sharing this
        // RAW Workbench folder; Clean Up waits for it (any one, which over-refuses for a moment, never under-refuses).
        if !downloadingPhotoshoots.isEmpty { return Self.cleanupWaitsForDownloads(downloadingPhotoshoots) }
        guard !cleanupStarting.contains(shoot.id) else { return nil }
        cleanupStarting.insert(shoot.id)
        defer { cleanupStarting.remove(shoot.id) }
        // Review fix 2c5 (alpha 52): every link and case lookup is made off the main thread; the rest is read after.
        var paths: CleanupPaths
        repeat {
            let path = shoot.record.photoDumpPath
            let others = (photoshoots + cleanupJobs.values.map(\.shoot) + ingestJobs.values.map(\.shoot)).map(\.record.photoDumpPath).filter { !$0.isEmpty }
            var roots = ([places.rawWorkbench, places.photoDumpClientsFolder] + personas.personas.map(\.photoDumpFolder)).compactMap { $0?.path }
            // Review fix 2c4: and each persona's default folder in the location.
            if let location = places.rawWorkbench?.url { roots += personas.personas.map { RawWorkbench.personaFolder($0, in: location).path } }
            let destinations = places.backups.compactMap(\.root?.url.path)
            let resolving = seams.resolving
            paths = await Task.detached(priority: .userInitiated) {
                CleanupPaths.work(path, others: others, roots: roots, destinations: destinations, resolving: resolving)
            }.value
            if let job = cleanupJobs[shoot.id], job.active { return nil }
            shoot = photoshoot(shoot.id) ?? shoot
        } while shoot.record.photoDumpPath != paths.path
        let key = paths.key, keyOf = paths.keyOf
        // Review fix 6: one photoshoot per RAW Workbench folder, a folder of its own, and nothing else running on it.
        if photoshoots.contains(where: { $0.id != shoot.id && !$0.record.photoDumpPath.isEmpty && keyOf($0.record.photoDumpPath) == key }) {
            return CleanupWords.sharedWorkbench
        }
        if cleanupActive(shoot.id, path: shoot.record.photoDumpPath, key: keyOf) { return CleanupWords.inProgress }
        if vaultProgress[shoot.id] != nil { return VaultCopyWords.cleanupBusy }
        if ingestJobs[shoot.id]?.running == true || backupJob(for: shoot)?.running == true || workingCopyBusy(key: key, keyOf: keyOf) { return CleanupWords.busy }
        // Review fixes 2a and 2c1: never while this photoshoot waits for a backup, or while Batch Delete moves files.
        if places.backups.contains(where: { d in (backupQueue[d.id] ?? []).contains { $0.0 == shoot.id } }) { return CleanupWords.backupQueued }
        if batchDeleteRunning { return CleanupWords.batchDeleteRunning }
        if paths.isRoot { return CleanupWords.workbenchIsRoot }
        if paths.onDestination { return CleanupWords.workbenchOnDestination }
        guard !places.backups.isEmpty else { return CleanupWords.noDestination }
        guard let d = cleanupDestination(seams: seams) else { return CleanupWords.switchedOff(places.backups[0].name) }
        // Review fix: the drive Clean Up verifies against is checked like a backup's (a stand-in or another drive refuses).
        if let refusal = cleanupDestinationRefusal(d) { return refusal }
        let job = CleanupJob(shoot: shoot, destination: d)
        var seams = seams
        // Review fix 1: before each move, whether the destination is still switched on, read from Settings as they are then.
        let given = seams.destinationEnabled, places = places
        seams.destinationEnabled = { [weak self] id in
            let on: Bool = Thread.isMainThread ? MainActor.assumeIsolated { places.backups.first { $0.id == id }?.enabled ?? false }
                : DispatchQueue.main.sync { MainActor.assumeIsolated { places.backups.first { $0.id == id }?.enabled ?? false } }
            let drive: Bool = Thread.isMainThread ? MainActor.assumeIsolated { self?.cleanupDriveOK(id) ?? false }
                : DispatchQueue.main.sync { MainActor.assumeIsolated { self?.cleanupDriveOK(id) ?? false } }
            return on && drive && given(id)
        }
        job.seams = seams
        job.onEnd = { [weak self] job in self?.cleanupEnded(job) }
        job.onExpire = { [weak self] _ in self?.resumeQueuedBackups() }
        cleanupJobs[shoot.id] = job
        cleanupNotices[shoot.id] = nil
        job.start()
        return nil
    }

    @ObservationIgnored private var cleanupStarting: Set<Photoshoot.ID> = []
    /// Review fix 2c1 (alpha 52): the Batch Delete sheet's run, from its start until it ends.
    private(set) var batchDeleteRunning = false

    private func cleanupEnded(_ job: CleanupJob) {
        cleanupNotices[job.shoot.id] = job.result.flatMap(\.summary) ?? job.plan.flatMap(\.summary)
        // Alpha 54: off the main thread; held backups start once the records are read (refreshPhotoshoots does).
        refreshAfterRun {}
    }

    /// Asked once Export to Finals or Update finals is done: Finals has files, the photoshoot still has its RAW
    /// Workbench copy, and the question was not turned down this session. Never automatic, never asked twice.
    /// Review fix 1: a reload, a destination change or LightTable coming back to the front ends every waiting check.
    func expireCleanupPlans() {
        expireWaitingChecks()
        resumeQueuedBackups()
    }

    /// Alpha 54: ends every waiting check without starting what it held back, for a reload, which starts it once the
    /// records are read again.
    private func expireWaitingChecks() {
        for job in cleanupJobs.values { job.expire(notify: false) }
    }

    /// Review fix 6: a clean-up from its check until it ends (its confirmation included), for this photoshoot or any
    /// photoshoot using the same RAW Workbench folder.
    func cleanupActive(for shoot: Photoshoot) -> Bool {
        cleanupActive(shoot.id, path: (photoshoot(shoot.id) ?? shoot).record.photoDumpPath, key: Self.workingCopyKey)
    }

    private func cleanupActive(_ id: Photoshoot.ID, path: String, key: (String) -> String) -> Bool {
        let mine = path.isEmpty ? nil : key(path)
        return cleanupJobs.values.contains { job in
            job.active && (job.shoot.id == id || (mine != nil && key(job.shoot.record.photoDumpPath) == mine))
        }
    }

    /// The Batch Delete sheet's run: the moves off the main thread, then each photoshoot's picks read again.
    func startBatchDelete(_ groups: [BatchDelete.Group], excluding: Set<String>, trash: @escaping (URL) throws -> Void = BatchDelete.trash) async -> BatchDelete.Outcome {
        let (kept, refused) = withoutCleanup(groups)
        let protected = BatchDelete.protectedRoots(kept.map(\.shoot), places: places)
        batchDeleteOriginals = kept.flatMap(\.items).filter { $0.refusal == nil && !excluding.contains($0.id) }.count
        batchDeleteRunning = true
        defer { batchDeleteRunning = false }
        var outcome = await Task.detached(priority: .userInitiated) { BatchDelete.run(kept, excluding: excluding, protected: protected, trash: trash) }.value
        outcome.failures += refused
        for group in kept { await reloadPicks(of: group.shoot) }
        return outcome
    }

    /// Batch delete's groups less those whose photoshoot has a clean-up under way, each listed as not moved.
    func withoutCleanup(_ groups: [BatchDelete.Group]) -> (kept: [BatchDelete.Group], refused: [BatchDelete.Failure]) {
        var kept: [BatchDelete.Group] = [], refused: [BatchDelete.Failure] = []
        // Alpha 55: without places.json the backup folders Batch Delete must never touch are not known.
        if places.notReady { return ([], groups.flatMap { $0.items.map { .init(path: $0.key, reason: SettingsWords.notReadyReason) } }) }
        for group in groups {
            // Alpha 55 review: a photoshoot whose originals.json is downloading is left out (one lstat each; the run
            // itself reads it again before moving anything).
            if !group.shoot.isDemo, JSONFile.stillDownloading(RecordStore.url(OriginalsIndex.fileName, in: group.shoot.folder)) {
                refused += group.items.map { .init(path: $0.key, reason: OriginalsIndex.notReadyReason) }
                continue
            }
            if migrating.contains(group.shoot.id) || isCheckedOut(group.shoot) {
                refused += group.items.map { .init(path: $0.key, reason: RegistrationWords.busy(group.shoot.record.name)) }
            } else if cleanupActive(for: group.shoot) { refused += group.items.map { .init(path: $0.key, reason: CleanupWords.inProgress) } } else { kept.append(group) }
        }
        return (kept, refused)
    }

    func offersCleanup(_ shoot: Photoshoot, finals: Int, cleaned: Bool = false) -> Bool {
        let shoot = photoshoot(shoot.id) ?? shoot
        return finals > 0 && !cleaned && !shoot.isDemo && !shoot.record.originalsRelinked && !shoot.record.photoDumpPath.isEmpty
            && !cleanupOfferDismissed.contains(shoot.id) && cleanupJobs[shoot.id]?.result == nil
    }

    func dismissCleanupOffer(_ shoot: Photoshoot) { cleanupOfferDismissed.insert(shoot.id) }
    /// Why the last start was refused.
    private(set) var ingestRefusal: String?
    /// MCP slice 1: the stand-ins an ingest Artemis starts uses, at once or on Do It (the tests' temporary disk and
    /// stand-in Trash); the app keeps the defaults.
    @ObservationIgnored var artemisIngestSeams = IngestSeams()
    /// MCP slice 2: the same for a backup Artemis starts (start_backup, at once or on Do It).
    @ObservationIgnored var artemisBackupSeams = BackupSeams()
    /// MCP slice 2: the verify_photoshoot run in flight per photoshoot; a new call cancels the one before it.
    @ObservationIgnored var artemisVerifyRuns: [Photoshoot.ID: IngestCancel] = [:]
    /// Whether a folder is on a card or other removable disk (Library.removableVolume; a test's stand-in).
    @ObservationIgnored var artemisIsRemovable: (URL) -> Bool = Library.removableVolume
    /// Why the folder an Artemis originals_folder goes in can't hold a RAW Workbench folder (RawWorkbench.refusal; a
    /// test's stand-in), asked when Artemis asks and again on Do It.
    @ObservationIgnored var artemisWorkbenchPlace: (URL) -> String? = { RawWorkbench.refusal($0) }
    /// MIGRATE-WB: photoshoots whose originals are being copied onto the RAW Workbench now.
    var migrating: Set<Photoshoot.ID> = []
    /// LOCAL-WB: each photoshoot's checkout.json as last read (LocalWorkbench.swift).
    var checkouts: [Photoshoot.ID: ShootCheckout] = [:]
    /// LOCAL-WB: the card's root, whether a master folder is plugged in, the card's size and the Trash (test stand-ins).
    @ObservationIgnored var localWorkbenchRoot = LocalWorkbench.root
    @ObservationIgnored var masterPresent: (URL) -> Bool = { PhotoshootPlan.isFolder($0) }
    @ObservationIgnored var localWorkbenchCapacity: (URL) -> Int64? = LocalWorkbench.capacity
    @ObservationIgnored var localWorkbenchTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// LOCAL-WB: the folders refreshCheckouts holds frozen now.
    @ObservationIgnored var checkoutFrozen: Set<String> = []
    /// IMPORT-WB: what kind of place an Originals folder is on (OriginalsSource.Probe; a test's stand-in).
    @ObservationIgnored var originalsProbe = OriginalsSource.Probe.live
    /// The most entries an Artemis ingest's source may hold (Library.maxSourceEntries; a test's smaller one).
    @ObservationIgnored var artemisSourceLimit = Library.maxSourceEntries

    /// Starts copying into the photoshoot, unless its ingest is already running (then that job is returned as it is).
    @discardableResult
    func startIngest(_ files: [URL], from source: URL, into shoot: Photoshoot, seams: IngestSeams = IngestSeams()) -> IngestJob? {
        var shoot = shoot
        if let job = ingestJobs[shoot.id], job.running { return job }
        if migrating.contains(shoot.id) {
            ingestRefusal = RegistrationWords.busy(shoot.record.name)
            return nil
        }
        if isCheckedOut(shoot) {
            ingestRefusal = LocalWorkbenchWords.checkedOut(shoot.record.name)
            return nil
        }
        if cleanupActive(for: shoot) {
            ingestRefusal = CleanupWords.inProgress
            return nil
        }
        if vaultBackupRunning(shoot) {
            ingestRefusal = PhotoshootIngestWords.vaultBackupRunning
            return nil
        }
        // Alpha 51: a relinked location is read in place and never written to.
        if (photoshoot(shoot.id) ?? shoot).record.originalsRelinked {
            ingestRefusal = RelinkWords.ingestRefused
            return nil
        }
        // AUTO-RAWWB: a photoshoot with no RAW Workbench folder gets one, made and recorded with no question.
        if (photoshoot(shoot.id) ?? shoot).record.photoDumpPath.isEmpty {
            do { shoot = try makeWorkbench(for: shoot) } catch {
                ingestRefusal = (error as? ToolError)?.message ?? error.localizedDescription
                return nil
            }
        }
        // Review fix: one ingest per working copy, so two photoshoots naming the same folder can't race in it.
        if workingCopyBusy(shoot) {
            ingestRefusal = PhotoshootIngestWords.busyWorkingCopy
            return nil
        }
        // Slice 2a: into the temporary copy while the Workbench is away and one is chosen; else refused as before.
        let working = workingShoot(for: photoshoot(shoot.id) ?? shoot)
        if let refusal = workbenchRefusal(working.record.photoDumpPath) ?? prepareTemporaryCopy(working, of: shoot) {
            ingestRefusal = refusal
            return nil
        }
        ingestRefusal = nil
        let job = IngestJob(shoot: working)
        job.seams = seams
        job.onEnd = { [weak self] job in self?.ingestEnded(job) }
        ingestJobs[shoot.id] = job
        job.start(files, from: source)
        return job
    }

    /// Resumes the run the photoshoot's ingest-run.json left (after Stop, a full disk, a removed card or a relaunch).
    /// Nil when there is none to resume or the card is not back at its place.
    /// Working copies with a Resume under way (re-review A), by `workingCopyKey`, and the photoshoots asking.
    private(set) var resuming: Set<String> = []
    private var resumingShoots: Set<Photoshoot.ID> = []

    func isResuming(_ shoot: Photoshoot) -> Bool { resumingShoots.contains(shoot.id) }

    /// One spelling per folder: links resolved, and lowercased on a volume that ignores case (re-review D). Alpha 54: a
    /// folder that doesn't exist right now is spelt from the nearest folder above it that does (its links resolved,
    /// its case rule), the rest added as written; lowercased when nothing answers, so a refusal never misses on
    /// spelling alone.
    nonisolated static func workingCopyKey(_ path: String) -> String {
        var existing = URL(fileURLWithPath: path).standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var url = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in tail { url.append(path: component) }
        let caseSensitive = try? existing.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        return caseSensitive == true ? url.path : url.path.lowercased()
    }

    /// MCP slice 1 review: the reverse of vaultBackupRefusal's ingest check, so the two never run on one photoshoot at once.
    private func vaultBackupRunning(_ shoot: Photoshoot) -> Bool {
        backupJobs.values.contains { $0.running && $0.shoot.id == shoot.id && $0.destination.id == PhotographyVault.destinationID }
    }

    func workingCopyBusy(_ shoot: Photoshoot) -> Bool {
        workingCopyBusy(key: Self.workingCopyKey(shoot.record.photoDumpPath), keyOf: Self.workingCopyKey)
    }

    private func workingCopyBusy(key: String, keyOf: (String) -> String) -> Bool {
        resuming.contains(key) || ingestJobs.values.contains { $0.running && keyOf($0.shoot.record.photoDumpPath) == key }
    }

    enum Resumed {
        case started(IngestJob)
        case refused(String)
    }

    func resumeIngest(_ shoot: Photoshoot, seams: IngestSeams = IngestSeams()) async -> Resumed {
        if let job = ingestJobs[shoot.id], job.running { return .started(job) }
        if cleanupActive(for: shoot) { return .refused(CleanupWords.inProgress) }
        if vaultBackupRunning(shoot) { return .refused(PhotoshootIngestWords.vaultBackupRunning) }
        if (photoshoot(shoot.id) ?? shoot).record.originalsRelinked { return .refused(RelinkWords.ingestRefused) }
        if workingCopyBusy(shoot) { return .refused(PhotoshootIngestWords.busyWorkingCopy) }
        if isCheckedOut(shoot) { return .refused(LocalWorkbenchWords.checkedOut(shoot.record.name)) }
        let working = workingShoot(for: photoshoot(shoot.id) ?? shoot)
        if let refusal = workbenchRefusal(working.record.photoDumpPath) ?? prepareTemporaryCopy(working, of: shoot) { return .refused(refusal) }
        // Held from before the journal is read until the job runs or the resume is refused, so a second Resume (here,
        // or from another photoshoot with the same working copy) is refused meanwhile.
        let key = Self.workingCopyKey(working.record.photoDumpPath)
        resuming.insert(key)
        resumingShoots.insert(shoot.id)
        defer {
            resuming.remove(key)
            resumingShoots.remove(shoot.id)
        }
        let job = IngestJob(shoot: working)
        job.seams = seams
        job.onEnd = { [weak self] job in self?.ingestEnded(job) }
        let plan = await job.planResume()
        if let problem = plan.problem { return .refused(problem) }
        if let other = ingestJobs[shoot.id], other.running { return .started(other) }
        if ingestJobs.values.contains(where: { $0.running && Self.workingCopyKey($0.shoot.record.photoDumpPath) == key }) {
            return .refused(PhotoshootIngestWords.busyWorkingCopy)
        }
        ingestJobs[shoot.id] = job
        job.start(plan.files, from: plan.source)
        return .started(job)
    }

    /// MCP slice 1 review: each photoshoot's last finished run's result once Done has put its job away, for get_job,
    /// for this session only. IngestResult is the only place its conflicts and failure reasons are kept.
    @ObservationIgnored private(set) var finishedIngests: [Photoshoot.ID: IngestResult] = [:]

    /// Done in the sheet: a finished job's summary is put away.
    func forgetIngest(_ shoot: Photoshoot) {
        guard let job = ingestJobs[shoot.id], !job.running else { return }
        if let result = job.result { finishedIngests[shoot.id] = result }
        ingestJobs[shoot.id] = nil
    }

    /// Alpha 59: Settings › Photoshoots › Copy to iCloud Drive…: copies the personas and their images to `destination`
    /// (copy-only) and, once they are there, reads and saves them there from now on.
    func copySettingsToICloud(_ destination: URL) -> SettingsLocation.CopyOutcome {
        guard let location = settingsLocation else { return .refused("These settings are not kept anywhere, so nothing was copied.") }
        if personas.paused { return .refused(SettingsLocation.paused) }
        if personas.isInICloud { return .refused("Your settings are already in iCloud Drive, so nothing was copied.") }
        let outcome = location.copy(to: destination)
        if outcome == .copied || outcome == .alreadyThere, let relative = location.pointer.get() {
            personas.use(location.folder(for: relative), iCloudRoot: location.iCloudRoot, save: outcome == .copied)
        }
        return outcome
    }

    /// Combined pass A: LightTable's own stores that can't be saved now (unreadable, or from a newer LightTable), and
    /// every store refused a save this run, so the window can say so for as long as it lasts (ReadOnlyBanner) and
    /// Artemis can see it (get_settings_summary). Empty while everything saves.
    var readOnlyStores: [String] {
        var files: [String] = []
        if !personas.writable { files.append("personas.json") }
        if !places.writable { files.append("places.json") }
        if let preferences, !preferences.writable { files.append(PreferencesStore.fileName) }
        for file in SaveNotice.shared.refusedFiles where !files.contains(file) { files.append(file) }
        return files
    }

    /// Alpha 59: where the personas are, for Settings: "On this Mac", or the folder in iCloud Drive.
    var settingsShown: String {
        if personas.paused { return "iCloud Drive, not available now (changes paused)" }
        guard personas.isInICloud, let root = personas.iCloudRoot,
              let inside = SettingsLocation.relativePath(of: personas.folder, under: root) else { return "On this Mac" }
        return inside.isEmpty ? "iCloud Drive" : "iCloud Drive/" + inside
    }

    /// Without `personas`, a library that doesn't persist gets a registry of its own in a temporary folder, with keys
    /// in memory, so snapshots never read or change the user's personas or Keychain.
    init(persist: Bool = true, showDemo: Bool? = nil, personas: PersonaRegistry? = nil, places: StoragePlaces? = nil,
         settings: SettingsLocation? = nil, preferences: PreferencesStore? = nil) {
        self.persist = persist
        tasteLog = persist && personas == nil && NSClassFromString("XCTestCase") == nil ? AppSettings.defaultFolder : nil
        let preferences = preferences ?? (persist ? PreferencesStore.shared : nil)
        self.preferences = preferences
        temporaryWorkingFolders = TemporaryWorkingFolders(folder: preferences?.url?.deletingLastPathComponent())
        let location = settings ?? (persist && personas == nil ? SettingsLocation(local: AppSettings.defaultFolder, pointer: preferences.map(SettingsPointer.store) ?? .standard) : nil)
        settingsLocation = location
        // ST1d: before the settings location and the mirror are read, as RecordStore.activate: the app's own library only.
        var retired: SettingsRetirement.Outcome?
        if persist, personas == nil, settings == nil, let preferences, NSClassFromString("XCTestCase") == nil {
            let outcome = SettingsRetirement.run(preferences: preferences, home: AppSettings.defaultFolder, iCloudRoot: SettingsLocation.standardICloudRoot)
            if !outcome.log.isEmpty {
                let stamp = RecordStore.timeStamp.string(from: .now)
                RecordMigration.append(outcome.log.map { "\(stamp) ST1d \($0)" },
                                       to: AppSettings.defaultFolder.appending(path: "Records/\(RecordMigration.logName)"))
            }
            retired = outcome
        }
        let start = personas == nil ? location?.start() : nil
        let registry = personas ?? (persist ? PersonaRegistry(folder: start?.folder ?? AppSettings.defaultFolder,
                                                              iCloudRoot: start?.iCloud == true ? location?.iCloudRoot : nil,
                                                              waitingFor: start?.pending.flatMap { p in location.map { (p, $0.iCloudRoot) } })
            : PersonaRegistry(folder: FileManager.default.runTemporaryDirectory.appending(path: "LightTablePersonas-\(UUID().uuidString)"),
                              keys: KeyStore.memory().store))
        self.personas = registry
        self.places = places ?? StoragePlaces(folder: location?.local ?? registry.folder)
        if let notice = start?.notice { SaveNotice.shared.say(notice, title: SettingsLocation.noticeTitle) }
        self.showDemo = showDemo ?? (preferences?.bool(Self.showDemoKey) ?? true)
        downloadObserver = NotificationCenter.default.addObserver(forName: JSONFile.downloaded, object: nil, queue: .main) { [weak self] note in
            let url = note.object as? URL
            MainActor.assumeIsolated { self?.fileDownloaded(url) }
        }
        if persist {
            // ST1: the records' own store on this Mac and its copy to iCloud Drive: only for the app's own library, which
            // owns its settings location (never a test's library given its own personas, never a harness run).
            if let location, personas == nil { RecordStore.activate(home: location.local,
                                 presetsFolderPath: preferences.flatMap(PresetsFolderSetting.iCloudRecipesPath),
                                 presetSeeds: retired?.presetSeeds ?? []) }
            let saved = Self.resolveAll(preferences?.bookmarks(Self.bookmarksKey) ?? [])
            unresolvedGalleries = saved.unresolved
            savedBookmarkData.merge(saved.data) { $1 }
            let shoots = Self.resolveAll(preferences?.bookmarks(Self.photoshootBookmarksKey) ?? [])
            unresolvedPhotoshoots = shoots.unresolved
            savedBookmarkData.merge(shoots.data) { $1 }
            photoshootFolders = shoots.folders
            forgottenPhotoshoots = Set(preferences?.strings(Self.forgottenKey) ?? [])
            knownIDs = preferences?.dictionary(Self.knownIDsKey) ?? [:]
            // Alpha 53: every gallery.json, photoshoot.json and client.json is read off the main thread, once.
            launchingGalleries = saved.folders
            launching = true
            Task { await launch(galleries: saved.folders, photoshoots: []) }
            // MOBILE-SHOOTS: the photoshoots' previews for LightTable on iPhone, for the app's own library only.
            if location != nil, personas == nil { MobileMirrorJob.shared.start(library: self) }
        }
    }

    // MARK: Alpha 53: refreshing off the main thread

    enum RefreshReason { case launch, activation, explicit }
    /// Coming to the front refreshes at most this often; launch and an explicit refresh always do.
    static let activationInterval: TimeInterval = 10
    /// How many refreshes have run, for the tests.
    @ObservationIgnored private(set) var refreshCount = 0
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    /// From launch until the remembered galleries and photoshoots have been read, so Home says so rather than "none yet".
    private(set) var launching = false
    /// Galleries remembered at launch whose gallery.json is still being read, kept in the saved bookmarks meanwhile.
    @ObservationIgnored private var launchingGalleries: [URL] = []

    /// Reads the remembered galleries' gallery.json off the main thread, lists them, then refreshes everything once.
    func launch(galleries folders: [URL], photoshoots: [URL], now: Date = .now) async {
        launching = true
        // Review fix 2: launch is the refresh from its first moment, so an activation arriving while gallery.json is
        // read is throttled or waits for it, and never runs a refresh of its own with the galleries not yet listed.
        if let refreshing { await refreshing.value }
        lastRefresh = now
        refreshCount += 1
        let task = Task {
            // No automatic writes: launch only reads; a gallery.json with no id gets one at its first user save.
            let sidecars = await Task.detached(priority: .userInitiated) { folders.map { Gallery.readSidecarChecked($0) } }.value
            let loaded = zip(folders, sidecars).map { Gallery(folder: $0, scan: false, sidecar: .some($1.sidecar), unreadable: $1.unreadable) }
            galleries = loaded + galleries.filter { !loaded.contains($0) }
            galleriesListed()
            launchingGalleries = []
            photoshootFolders += photoshoots.filter { folder in !photoshootFolders.contains { Self.same($0, folder) } }
            await refreshEverything()
        }
        refreshing = task
        await task.value
        if refreshing == task { refreshing = nil }
        launching = false
    }

    /// Reads every gallery's folder, record and client again, off the main thread: at launch, and when the app comes
    /// back to the front after work in Finder (at most every `activationInterval`). A refresh already running covers a
    /// launch or activation that arrives meanwhile; an explicit one runs again after it.
    func refreshAll(_ reason: RefreshReason = .explicit, now: Date = .now) async {
        if reason == .activation, let lastRefresh, now.timeIntervalSince(lastRefresh) < Self.activationInterval { return }
        if let refreshing {
            await refreshing.value
            guard reason == .explicit else { return }
        }
        lastRefresh = now
        refreshCount += 1
        let task = Task { await refreshEverything() }
        refreshing = task
        await task.value
        if refreshing == task { refreshing = nil }
    }

    @ObservationIgnored private var downloadObserver: NSObjectProtocol?

    deinit { OriginalsIndex.setListing(nil, owner: ObjectIdentifier(self)) }
    /// The refresh a download started, while it runs (the tests wait on it).
    @ObservationIgnored private(set) var downloadRefresh: Task<Void, Never>?
    /// How many refreshes a file coming down from iCloud has started, for the tests.
    @ObservationIgnored private(set) var downloadRefreshes = 0

    nonisolated static func cleanupWaitsForDownloads(_ folders: [URL]) -> String {
        let names = folders.map { "\u{201C}\($0.lastPathComponent)\u{201D}" }.joined(separator: ", ")
        return "The photoshoot.json of \(names) is still being downloaded from iCloud, so LightTable can't yet tell whether it shares this RAW Workbench folder. Nothing was moved. Try again once it is down; if it never comes down, choose Remove This Photoshoot on it in Home."
    }

    /// Review fix 3: a photoshoot whose photoshoot.json never comes down is forgotten (nothing on disk is touched). Nil
    /// when done, else why not. Review fix 4: only one still downloading and not listed, and nothing running on it; it
    /// can be added again with Add an Existing Photoshoot (`isForgotten`), which then writes nothing.
    @discardableResult
    func forgetDownloading(_ folder: URL) -> String? {
        let key = folder.standardizedFileURL
        let name = "\u{201C}\(folder.lastPathComponent)\u{201D}"
        guard downloadingPhotoshoots.contains(where: { $0.standardizedFileURL == key }), photoshoot(key) == nil else {
            return "\(name) is not waiting for iCloud, so it was not forgotten."
        }
        let busy = ingestJobs[key]?.running == true || cleanupJobs[key]?.active == true
            || backupJobs.values.contains { $0.shoot.id == key && $0.running } || alternateBackupRunning(for: key)
        if busy { return "LightTable is working on \(name) now, so it was not forgotten." }
        photoshootFolders.removeAll { $0.standardizedFileURL == key }
        downloadingPhotoshoots.removeAll { $0.standardizedFileURL == key }
        forgottenPhotoshoots.insert(Self.pathKey(key))
        savePhotoshootBookmarks()
        return nil
    }

    static func forgetQuestion(_ folder: URL) -> String {
        "Remove \u{201C}\(folder.lastPathComponent)\u{201D}? Nothing on disk is touched. You can add it again with Add an Existing Photoshoot once its folder has downloaded."
    }

    /// Folders forgotten here, so a photoshoot beside a listed gallery is not listed again by itself. Alpha 56: kept
    /// across launches (preferences, `forgottenPhotoshoots`); Add an Existing Photoshoot takes a folder out again.
    @ObservationIgnored private(set) var forgottenPhotoshoots: Set<String> = [] {
        didSet { if persist { preferences?.set(forgottenPhotoshoots.sorted(), forKey: Self.forgottenKey) } }
    }
    private static let forgottenKey = "forgottenPhotoshoots"
    func isForgotten(_ folder: URL) -> Bool { forgottenPhotoshoots.contains(Self.pathKey(folder)) }

    /// Review fix: a file that came down while a refresh was already under way: that refresh may have read it before
    /// it was down, so one more runs when it ends.
    @ObservationIgnored private var downloadedMeanwhile = false
    /// Downloads announced that no refresh of this library reads, for the tests.
    @ObservationIgnored private(set) var downloadsIgnored = 0

    /// Alpha 55: a record file a background read was waiting for has come down from iCloud: everything is read again,
    /// once for several files arriving together, so what was shown as downloading appears without a relaunch. Review fix:
    /// only for a file a refresh of this library reads (not originals.json, backups.json and the like, and not another
    /// library's), and never dropped while a refresh runs.
    private func fileDownloaded(_ url: URL?) {
        guard let url, refreshReads(url) else { return downloadsIgnored += 1 }
        guard downloadRefresh == nil else { return downloadedMeanwhile = true }
        downloadRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            repeat {
                self?.downloadedMeanwhile = false
                await self?.refreshAll(.explicit)
                self?.downloadRefreshes += 1
            } while self?.downloadedMeanwhile == true
            self?.downloadRefresh = nil
        }
    }

    /// The records `refreshEverything` reads, by name.
    nonisolated static let refreshedRecords: Set<String> = [PhotoshootRecord.fileName, PhotoshootPicks.fileName, Gallery.sidecarName,
                                                             ClientStore.fileName, DocumentStore.registryName, "personas.json", "places.json",
                                                             LicenceFile.fileName]

    /// Whether a refresh of this library reads `url`: a record of one of its photoshoots, galleries, clients or settings.
    private func refreshReads(_ url: URL) -> Bool {
        guard Self.refreshedRecords.contains(url.lastPathComponent) else { return false }
        let parent = url.deletingLastPathComponent().standardizedFileURL
        // ST1: a moved-in folder's records are read from the store on this Mac; its iCloud copy coming down changes nothing.
        if RecordStore.isMigrated(parent) { return false }
        let own = photoshootFolders + galleries.map(\.folder) + [personas.folder, places.folder]
        if own.contains(where: { $0.standardizedFileURL == parent }) { return true }
        let clients = parent.deletingLastPathComponent()
        return clientFolders().contains { $0.folder.standardizedFileURL == clients }
    }

    private func refreshEverything() async {
        // Alpha 55: settings still downloading from iCloud are read once they are down, first, as the rest needs them.
        await personas.readAgainIfNotReady()
        await places.readAgainIfNotReady()
        await reloadArchive()
        await reloadLicences()
        await reloadEditions()
        await migrateRecords()
        await refreshClients()
        await refreshPhotoshoots()
        startLensMigration()
        for gallery in all { await gallery.refresh() }
        // Review fix 3.3: an unreadable picks.json is tried again too, so its notice clears once it can be read.
        for id in picksLoaded.union(picksUnreadable) { if let shoot = photoshoot(id) { await reloadPicks(of: shoot) } }
        // PUBLIC-BLUR: finals added or matched anew meanwhile; nothing while Public mode is off.
        await readFinalsForPublicMode()
    }

    /// ST1b: moves the records of every registered folder not yet in the store into it (RecordMigration), off the main
    /// thread; then, the first time, starts the iCloud copy. A folder left where it is is tried again next refresh.
    private func migrateRecords() async {
        guard persist, let store = RecordStore.current else { return }
        let sources = RecordMigration.sources(photoshoots: photoshootFolders, galleries: galleries.map(\.folder),
                                              clientsFolders: clientFolders().map(\.folder))
        let outcome = await Task.detached(priority: .userInitiated) {
            RecordMigration.run(sources, store: store, mirror: RecordMirror.current)
        }.value
        MirrorStatus.shared.notMoved = outcome.skipped.count + outcome.waiting.count
        if !mirrorStarted {
            mirrorStarted = true
            RecordMirror.current?.start()
        }
    }

    @ObservationIgnored private var mirrorStarted = false
    @ObservationIgnored private var lensMigrationStarted = false

    /// LENS1b: once per launch until it has finished for good, in the background after the
    /// library is open: saved photos with the lens profile off are switched on where the engine knows the lens. The app's
    /// own library on the linked-in engine only; never a test's or a harness run's.
    private func startLensMigration() {
        guard persist, !lensMigrationStarted, settingsLocation != nil, NSClassFromString("XCTestCase") == nil else { return }
        lensMigrationStarted = true
        let folder = LensProfileMigration.Folder.app
        guard !folder.isDone, EngineChoice.embedded, let engine = EmbeddedRenderEngine.shared else { return }
        let shoots = photoshoots.filter { !$0.isDemo }.map { (folder: $0.folder, record: $0.record, required: !isArchived($0)) }
        Task { @MainActor in
            // The first screens' pictures come first.
            try? await Task.sleep(for: .seconds(20))
            let (photos, complete) = await Task.detached(priority: .utility) { LensProfileMigration.photos(in: shoots) }.value
            guard let catalogue = try? await EditSessions.shared.catalogue(cli: engine.key, load: { try await engine.catalogue() }) else { return }
            guard let outcome = await LensProfileMigration.run(photos, complete: complete, folder: folder, catalogue: catalogue,
                                                                sessions: .shared, environment: { photo in
                                                                    var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
                                                                    environment.history = photo.history
                                                                    return environment
                                                                }, pause: .milliseconds(100)) else { return }
            let stamp = RecordStore.timeStamp.string(from: .now)
            RecordMigration.append(["\(stamp) \(outcome.summary)"], to: AppSettings.defaultFolder.appending(path: "Records/\(RecordMigration.logName)"))
        }
    }

    /// ST1 Q5: a forgotten photoshoot listed again: its records are copied back to its folder.
    private func takeBackRecords(_ folder: URL) {
        guard persist, (try? RecordStore.current?.setForgotten(folder, on: nil)) != nil else { return }
        RecordMirror.current?.forgotten()
    }

    /// Every client named by a listed gallery, once each, by name. Where galleries disagree (one was edited by hand),
    /// the first gallery's copy wins and gaps are filled from the others.
    var clients: [Client] {
        var byID: [String: Client] = [:]
        for gallery in all {
            guard let c = gallery.client else { continue }
            if var known = byID[c.id] {
                if known.email.isEmpty { known.email = c.email }
                if known.notes.isEmpty { known.notes = c.notes }
                byID[c.id] = known
            } else {
                byID[c.id] = c
            }
        }
        return byID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func galleries(of client: Client) -> [Gallery] { all.filter { $0.client?.id == client.id } }

    /// The gallery before or after this one among its persona's, in the order its Home shows them.
    func neighbour(of id: Gallery.ID, by step: Int) -> Gallery? {
        guard let gallery = all.first(where: { $0.id == id }) else { return nil }
        let list = galleries(in: scope(of: gallery))
        guard let at = list.firstIndex(where: { $0.id == id }), list.indices.contains(at + step) else { return nil }
        return list[at + step]
    }

    // MARK: Personas

    /// W1: after Setup the example personas leave the lists; their example photoshoots stay under All personas.
    var visiblePersonas: [Persona] { personas.visible(showExamples: showDemo && !SetupRecord.examplePersonasHidden(in: preferences)) }

    /// The scope a gallery shows under. A persona hidden with the examples still counts as its scope. An old key is
    /// followed in memory (PersonaRegistry.aliases), never rewritten in gallery.json.
    func scope(of gallery: Gallery) -> PersonaScope { personas.scope(of: shownPersona(of: gallery)) }

    /// The persona key a gallery is shown under: its own, resolved, else the one it was opened or dropped with from a
    /// persona's Home (kept app-side in places.json, since its gallery.json is never written for that).
    func shownPersona(of gallery: Gallery) -> String? {
        if let own = gallery.persona { return personas.persona(own)?.id ?? own }
        guard !places.galleryPersona.isEmpty else { return nil }
        return places.galleryPersona[Self.pathKey(gallery.folder)].map { personas.persona($0)?.id ?? $0 }
    }

    /// The user picked a persona for the gallery (Settings): written into its gallery.json, the app-side one dropped.
    func setPersona(_ id: String?, of gallery: Gallery) {
        let key = Self.pathKey(gallery.folder)
        if places.galleryPersona[key] != nil { places.galleryPersona[key] = nil }
        gallery.persona = id
    }

    /// The galleries a Home screen for `scope` lists, the user's own first, then the examples.
    func galleries(in scope: PersonaScope) -> [Gallery] { all.filter { self.scope(of: $0) == scope } }

    /// The picker shows its Unassigned card only while some listed gallery has no persona (or one no persona has).
    nonisolated static func showsUnassigned(_ scopes: [PersonaScope]) -> Bool { scopes.contains(.unassigned) }
    var showsUnassigned: Bool { Self.showsUnassigned(all.map(scope(of:))) }

    /// Every tag in use across every listed gallery, for the tag field's suggestions.
    var tagCounts: [(tag: String, count: Int)] { Tags.counts(all.map(\.tags)) }

    /// A gallery still naming a persona's old key (PersonaRegistry.aliases) is given the new one in its sidecar.
    func followAlias(_ gallery: Gallery) {
        guard let old = gallery.persona else { return }
        let new = personas.resolve(old)
        // Only ever to a key a persona has now; anything else stays as it is.
        guard new != old, personas.persona(new)?.id == new else { return }
        gallery.persona = new
    }

    /// Rewrites the galleries that named the old id, after the persona's id changed.
    func personaIDChanged(from old: String, to new: String) {
        for gallery in all where gallery.persona == old { gallery.persona = new }
    }

    /// Writes an edited client into its client.json, when it has a folder; the galleries naming it show the edit
    /// (`Gallery.showClient`) and their gallery.json copies are left as they are. A client with no client.json lives
    /// only in its galleries, so the edit is the user's change to each of them in `scope` (the persona it was edited
    /// under: client ids are name slugs, so another persona's "Anna" is another client) and is saved there.
    func update(_ client: Client, in scope: PersonaScope) {
        guard client.folder != nil else {
            for gallery in all where gallery.client?.id == client.id && self.scope(of: gallery) == scope { gallery.editClient(client) }
            return
        }
        try? ClientStore.write(client)
        reloadClients()
        // Only the galleries of the client's own persona: another persona's "anna" is another client.
        let own = client.persona.map { personas.scope(of: $0) } ?? scope
        for gallery in all where self.scope(of: gallery) == own { gallery.showClient(client) }
    }

    // MARK: Client folders and documents

    /// The persona's Clients folder, when one is chosen.
    func clientsFolder(for scope: PersonaScope) -> URL? {
        guard case let .persona(id) = scope else { return nil }
        return personas.persona(id)?.clientsFolder?.url
    }

    func templatesFolder(for scope: PersonaScope) -> URL? {
        guard case let .persona(id) = scope else { return nil }
        return personas.persona(id)?.templatesFolder?.url
    }

    /// 209-P: the move that gives a client with its own folder to another persona, or why it can't be made.
    func clientMove(_ client: Client, to persona: String) -> (move: ClientMove?, refusal: String?) {
        guard let folder = client.folder else { return (nil, "This client has no folder of its own to move.") }
        return ClientMove.plan(folder: folder, into: personas.persona(persona)?.clientsFolder?.url)
    }

    /// Moves the folder, then keeps a buyer's `persona` key (when it has one) in step and reads the folders again.
    func moveClient(_ client: Client, _ move: ClientMove, to persona: String) async -> String? {
        if let problem = move.perform() { return problem }
        var problem: String?
        if let id = client.fromBuyer, var buyer = licences.buyer(id), buyer.persona != nil, buyer.persona != persona {
            buyer.persona = persona
            problem = await changeLicences(.saveBuyer(buyer))
        }
        await refreshClients()
        return problem.map { "The folder was moved, but the customer's persona in licences.json was not updated: \($0)" }
    }

    /// Reads every persona's Clients folder again: at launch, on coming back to the front, after a change here.
    func reloadClients() {
        clientReads += 1
        let (found, docs, unread, downloading) = Self.readClients(clientFolders())
        setClients(found, docs, unread, downloading)
    }

    /// Alpha 53: the same reading, off the main thread; dropped if a reading here after a change overtook it.
    func refreshClients() async {
        let (folders, started) = (clientFolders(), clientReads)
        let (found, docs, unread, downloading) = await Task.detached(priority: .userInitiated) { Self.readClients(folders) }.value
        guard clientReads == started else { return }
        setClients(found, docs, unread, downloading)
    }

    @ObservationIgnored private var clientReads = 0

    /// Alpha 54: a Clients folder was chosen (Settings, the Clients page): its clients are read off the main thread.
    func clientsFolderChanged() async { await refreshClients() }

    /// Each persona's Clients folder, once each.
    private func clientFolders() -> [(persona: String, folder: URL)] {
        var seen = Set<URL>()
        return personas.personas.compactMap { persona in
            guard let folder = persona.clientsFolder?.url, seen.insert(folder.standardizedFileURL).inserted else { return nil }
            return (persona.id, folder)
        }
    }

    nonisolated private static func readClients(_ folders: [(persona: String, folder: URL)]) -> ([Client], [URL: [ClientDocument]], Set<URL>, [URL]) {
        var found: [Client] = []
        var docs: [URL: [ClientDocument]] = [:]
        var unread: Set<URL> = []
        var downloading: [URL] = []
        for (persona, folder) in folders {
            downloading += ClientStore.downloading(in: folder)
            for var client in ClientStore.load(from: folder) {
                // A record's persona is the folder it sits in; the copy in client.json is for reading without the app.
                client.persona = persona
                found.append(client)
                if let dir = client.folder {
                    if let list = DocumentStore.readChecked(dir) { docs[dir] = list } else { docs[dir] = []; unread.insert(dir) }
                }
            }
        }
        return (found, docs, unread, downloading)
    }

    /// One assignment each, and only when what was read differs, so an unchanged refresh redraws nothing.
    private func setClients(_ found: [Client], _ docs: [URL: [ClientDocument]], _ unread: Set<URL>, _ downloading: [URL]) {
        // Alpha 55: a client whose client.json is still downloading stays listed as last read (never dropped, so its
        // galleries never offer a second folder for it), its documents unchanged and refusing changes until it is down.
        let waiting = Set(downloading.map(\.standardizedFileURL))
        let kept = records.filter { r in r.folder.map { waiting.contains($0.standardizedFileURL) } ?? false }
        var found = found, docs = docs, unread = unread
        for client in kept where !found.contains(where: { $0.folder?.standardizedFileURL == client.folder?.standardizedFileURL }) {
            found.append(client)
            if let dir = client.folder {
                docs[dir] = documents[dir] ?? []
                unread.insert(dir)
            }
        }
        found.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if found != records { records = found }
        if docs != documents { documents = docs }
        if unread != unreadDocuments { unreadDocuments = unread }
        if downloading != downloadingClients { downloadingClients = downloading }
        showClientRecords(on: all)
    }

    /// No automatic writes: a gallery whose client has a client.json shows that client's current details.
    private func showClientRecords(on list: [Gallery]) {
        for gallery in list {
            guard let id = gallery.client?.id, let record = client(id, in: scope(of: gallery)), record.folder != nil else { continue }
            gallery.showClient(record)
        }
    }

    /// The persona's clients: those with a folder in its Clients folder, then those only named by its galleries.
    func clients(in scope: PersonaScope) -> [Client] {
        let own: [Client] = if case let .persona(id) = scope { records.filter { $0.persona == id } } else { [] }
        let ids = Set(own.map(\.id))
        let named = Set(galleries(in: scope).compactMap { $0.client?.id })
        let onlyNamed = clients.filter { named.contains($0.id) && !ids.contains($0.id) }
        return (own + onlyNamed).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// CU1: the Customers page's one list: the persona's clients and every buyer in licences.json (buyers have no
    /// persona), by name.
    /// CU2: a buyer given a folder in any persona is that persona's client now, and listed only there.
    func customers(in scope: PersonaScope) -> [CustomerEntry] {
        CustomerEntry.all(clients: clients(in: scope), buyers: licences.buyers, adopted: Set(allClients.compactMap(\.fromBuyer)))
    }

    /// FBB1: every customer of every listed persona (and unassigned galleries), once each, with the persona that owns it
    /// and the others it touches.
    func customerListings() -> [CustomerListing] {
        let scopes = visiblePersonas.map { PersonaScope.persona($0.id) } + [.unassigned]
        return CustomerListing.merge(scopes.map { ($0, customers(in: $0)) }) { customer in
            if customer.kind != LicenceCustomer.client {
                return licences.buyer(customer.id)?.persona.flatMap { personas.persona($0) }.map { .persona($0.id) }
            }
            return records.first { $0.id == customer.id }.flatMap(\.persona).map { personas.scope(of: $0) }
        }
    }

    /// CU2: the client a buyer was given a folder as, in any persona.
    func client(fromBuyer id: String) -> Client? { allClients.first { $0.fromBuyer == id } }

    /// The client with this id as the persona sees it: its record when it has a folder, else as galleries name it.
    func client(_ id: String, in scope: PersonaScope) -> Client? { clients(in: scope).first { $0.id == id } }

    func documents(for client: Client?) -> [ClientDocument] { client?.folder.flatMap { documents[$0] } ?? [] }

    /// The blank release form of the gallery's persona, which the Publish sheet and publish_dev both hand to the publish.
    func releaseForm(for gallery: Gallery) -> URL? {
        personas.persona(shownPersona(of: gallery)).flatMap(personas.releaseFormURL)
    }

    /// The one way the Publish sheet and publish_dev make a publish, so both carry the persona's release form. A gallery's
    /// publish carries no documents (alpha 29): they go only on the client page (`clientPageNeeds`).
    func publishJob(_ environment: PublishEnvironment, for gallery: Gallery) -> PublishJob {
        // LIC5: publishing a gallery (LIVE or DEV) never touches licences.json.
        PublishJob(environment: environment, releaseForm: releaseForm(for: gallery))
    }

    // MARK: Contracts from templates and the client page (alpha 28)

    /// A new contract for the client, from a template: its boilerplate is copied into the client's documents/ as a new
    /// Markdown file (never over one already there), and an entry is listed as needed, for one gallery or all of theirs.
    @discardableResult
    func newContract(from template: ContractTemplate, for client: Client, galleryCode: String? = nil,
                     trash: (URL) throws -> URL? = Library.moveToTrash) throws -> ClientDocument {
        guard let folder = client.folder else { throw PublishPlan.Problem(message: "Create \(client.name)'s client folder first.") }
        try documentsRefusal(for: client)
        let text = try Data(contentsOf: template.url)
        let files = DocumentStore.filesFolder(folder)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let name = DocumentStore.freeName(template.contractTitle + "." + ContractTemplates.fileExtension, in: files)
        var error: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: files.appending(path: name), options: [], error: &error) { url in
            do { try text.write(to: url, options: .withoutOverwriting) } catch { failure = error }
        }
        if let failure = error ?? failure { throw failure }
        let document = ClientDocument(type: .contract, title: template.contractTitle, status: .needed, gallery: galleryCode, file: name)
        do {
            try addDocument(document, for: client)
        } catch {
            throw Self.undone(error, leaving: [files.appending(path: name)], trash: trash)
        }
        return document
    }

    /// The client's galleries in this persona that have been published (DEV or LIVE), by code, for the client page.
    func publishedGalleries(of client: Client, in scope: PersonaScope) -> [String] {
        publishedGalleryList(of: client, in: scope).map(\.proofCode)
    }

    private func publishedGalleryList(of client: Client, in scope: PersonaScope) -> [Gallery] {
        galleries(in: scope).filter { $0.client?.id == client.id && $0.state != .draft }
    }

    /// What each of those galleries requires and how far each has got, so the client page lists every document the
    /// galleries used to show (alpha 29: documents appear only on the client page).
    func clientPageNeeds(of client: Client, in scope: PersonaScope, today: Date = .now) -> [ClientHub.GalleryNeeds] {
        publishedGalleryList(of: client, in: scope).map { ClientHub.GalleryNeeds(code: $0.proofCode, checklist: requirements(for: $0, today: today)) }
    }

    /// Every gallery code LightTable knows, which a client page's code must not be.
    var galleryCodes: [String] { all.map(\.proofCode) }

    /// Every other client folder in every persona, with its client page code, which `client`'s code must not share.
    func otherClientCodes(than client: Client) -> [ClientHub.Known] {
        let own = client.folder?.standardizedFileURL
        return records.filter { $0.folder != nil && $0.folder?.standardizedFileURL != own }.map { other in
            let persona = personas.persona(other.persona)?.name ?? ""
            let folder = "\"\(other.folder!.lastPathComponent)\"" + (persona.isEmpty ? "" : " (\(persona))")
            return ClientHub.Known(code: ClientHub.code(for: other), folder: folder)
        }
    }

    /// The gallery's required documents (or `requires` in their place) and how far each has got, from its client's folder.
    func requirements(for gallery: Gallery, requires: [String]? = nil, today: Date = .now) -> [RequirementItem] {
        let client = gallery.client.flatMap { self.client($0.id, in: self.scope(of: gallery)) }
        return Requirements.checklist(requires: requires ?? gallery.requiredDocuments, documents: documents(for: client),
                                      galleryCode: gallery.proofCode, today: today)
    }

    /// A new client with a folder in `clientsFolder`; its galleries pick it up by id.
    func createClient(_ client: Client, persona: String, in clientsFolder: URL) throws -> Client {
        var record = client
        record.persona = persona
        let made = try ClientStore.create(record, in: clientsFolder)
        reloadClients()
        return made
    }

    /// CU2: Make Folder for a buyer kept in licences.json: a client folder and client.json with its name, email,
    /// category and notes, naming the buyer (`fromBuyer`) so its licences stay its own. licences.json is not written.
    func makeFolder(for buyer: LicenceFile.Buyer, persona: String, in clientsFolder: URL) throws -> Client {
        var record = Client(id: newClientID(for: buyer.name), name: buyer.name, email: buyer.email, notes: buyer.notes)
        record.category = buyer.category
        record.rfExcludesFreeSites = buyer.rfExcludesFreeSites
        record.fromBuyer = buyer.id
        record.exportTarget = buyer.exportTarget
        return try createClient(record, persona: persona, in: clientsFolder)
    }

    /// Gives a client only named in galleries a folder, keeping its id. No sidecar is changed.
    func createFolder(for client: Client, persona: String, in clientsFolder: URL) throws -> Client {
        let made = try ClientStore.adopt(client, persona: persona, in: clientsFolder)
        reloadClients()
        return made
    }

    func setDocuments(_ list: [ClientDocument], for client: Client) throws {
        guard let folder = client.folder else { return }
        if unreadDocuments.contains(folder) { throw DocumentsUnread() }
        try DocumentStore.write(list, in: folder)
        documents[folder] = DocumentStore.read(folder)
    }

    /// Alpha 54 review B: every change to a client's documents is made to documents.json as it is on disk, and none
    /// while the last read could not read it (it would replace what it holds).
    private func updateDocuments(for client: Client, _ change: @escaping ([ClientDocument]) throws -> [ClientDocument]) throws {
        guard let folder = client.folder else { return }
        if unreadDocuments.contains(folder) { throw DocumentsUnread() }
        try DocumentStore.update(in: folder, change)
        documents[folder] = DocumentStore.read(folder)
    }

    /// Alpha 55: why a change to the client's documents would be refused, checked before any PDF is copied in or moved
    /// to the Trash: read as nothing at the last reading, still downloading, unreadable, or from a newer LightTable.
    private func documentsRefusal(for client: Client) throws {
        guard let folder = client.folder else { return }
        if unreadDocuments.contains(folder) { throw DocumentsUnread() }
        let url = DocumentStore.registryURL(folder)
        if JSONFile.stillDownloading(url) { throw JSONFile.StillDownloading(name: DocumentStore.registryName) }
        if let refusal = JSONFile.refusal(try JSONFile.readForMerge(url), name: DocumentStore.registryName, current: DocumentStore.version) { throw refusal }
    }

    /// Alpha 55: the entry is no longer in documents.json (removed on another Mac, say), so a change to it is not saved.
    struct DocumentGone: LocalizedError {
        var errorDescription: String? { "This document is no longer listed in the client's documents.json (it may have been removed on another Mac), so the change was not saved." }
    }

    /// Client folders whose documents.json could not be read at the last reading of the clients.
    private var unreadDocuments: Set<URL> = []
    /// Alpha 55: client folders whose client.json is still downloading from iCloud, for the Clients page's line.
    private(set) var downloadingClients: [URL] = []

    /// Alpha 55: why the client's page can't be published to DEV now, or nil: its documents.json couldn't be read, so
    /// the page would go up with no documents.
    func clientPageRefusal(for client: Client) -> String? {
        guard let folder = client.folder else { return nil }
        if unreadDocuments.contains(folder) || JSONFile.isEvicted(DocumentStore.registryURL(folder)) { return Self.clientPageUnread }
        return nil
    }
    static let clientPageUnread = "This client's documents.json couldn't be read (it may still be downloading from iCloud), so the client page was not published. LightTable reads it again when it comes to the front."

    struct DocumentsUnread: LocalizedError {
        var errorDescription: String? { "This client's documents.json couldn't be read (it may still be downloading from iCloud), so nothing was changed. LightTable reads it again when it comes to the front." }
    }
    func addDocument(_ document: ClientDocument, for client: Client) throws {
        try updateDocuments(for: client) { $0 + [document] }
    }

    /// Alpha 55: only the fields changed here (against the entry as last read) are written, onto the entry as it is on
    /// disk, so a field another Mac changed meanwhile is kept. An entry gone from documents.json is said, never re-made.
    func changeDocument(_ document: ClientDocument, for client: Client) throws {
        let before = documents(for: client).first { $0.id == document.id }
        try updateDocuments(for: client) { list in
            guard let at = list.firstIndex(where: { $0.id == document.id }) else { throw DocumentGone() }
            var out = list
            out[at] = before.map { ClientDocument.merging(from: $0, to: document, onto: list[at]) } ?? document
            return out
        }
    }

    /// Copies each PDF into the client's documents/ and lists it, with its type guessed from the name.
    func addDocuments(from files: [URL], for client: Client, status: DocumentStatus = .needed, galleryCode: String? = nil) throws {
        guard let folder = client.folder else { return }
        try documentsRefusal(for: client)
        var list: [ClientDocument] = []
        var copied: [URL] = []
        do {
            for file in files where file.pathExtension.lowercased() == "pdf" {
                let name = try DocumentStore.copyIn(file, to: folder)
                copied.append(DocumentStore.filesFolder(folder).appending(path: name))
                var document = ClientDocument(type: DocumentStore.guessType(name), title: DocumentStore.title(for: file.lastPathComponent),
                                              gallery: galleryCode, file: name, titleFromFile: true)
                document.set(status)
                list.append(document)
            }
            try updateDocuments(for: client) { $0 + list }
        } catch {
            // Alpha 55: no PDF is left in documents/ without an entry: the copies made here go to the Trash.
            throw Self.undone(error, leaving: copied, trash: Library.moveToTrash)
        }
    }

    /// Alpha 55: a PDF copied in as the file of an entry that has none, the same way: checked first, the copy put in the
    /// Trash if the entry can't then be changed.
    func attachFile(_ source: URL, to document: ClientDocument, for client: Client) throws {
        guard let folder = client.folder else { return }
        try documentsRefusal(for: client)
        let name = try DocumentStore.copyIn(source, to: folder)
        var changed = document
        changed.file = name
        do {
            try changeDocument(changed, for: client)
        } catch {
            throw Self.undone(error, leaving: [DocumentStore.filesFolder(folder).appending(path: name)], trash: Library.moveToTrash)
        }
    }

    /// Takes the entry off the list. Its PDF, if any, stays in documents/.
    func removeEntry(_ document: ClientDocument, for client: Client) throws {
        try updateDocuments(for: client) { $0.filter { $0.id != document.id } }
    }

    /// Moves the entry's PDF to the Trash, keeping the entry (now with no file). Only ever on an explicit request.
    /// `trash` moves a file to the Trash and says where it went (the tests pass a stand-in folder).
    func trashFile(of document: ClientDocument, for client: Client, trash: (URL) throws -> URL? = Library.moveToTrash) throws {
        guard let folder = client.folder, let url = DocumentStore.fileURL(document, in: folder) else { return }
        // Alpha 55: refused before the PDF is moved, so the entry never points at a file in the Trash.
        try documentsRefusal(for: client)
        guard documents(for: client).contains(where: { $0.id == document.id }) else { throw DocumentGone() }
        let trashed = try trash(url)
        var changed = document
        changed.file = nil
        do {
            try changeDocument(changed, for: client)
        } catch {
            // Put back where it was, unless something has taken its place meanwhile.
            if let trashed, !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.moveItem(at: trashed, to: url) }
            throw error
        }
    }

    /// Review fix 3: a change refused after a file was made for it: the file goes to the Trash, and if it can't, the
    /// error says the file is still there.
    struct LeftInDocuments: LocalizedError {
        let cause: Error
        let names: [String]
        var errorDescription: String? {
            "\(cause.localizedDescription). \(names.joined(separator: ", ")) couldn't be moved to the Trash, so \(names.count == 1 ? "it is" : "they are") still in the client's documents folder"
        }
    }

    nonisolated static func undone(_ error: Error, leaving files: [URL], trash: (URL) throws -> URL?) -> Error {
        let left = files.filter { url in
            do { _ = try trash(url); return false } catch { return true }
        }
        return left.isEmpty ? error : LeftInDocuments(cause: error, names: left.map(\.lastPathComponent))
    }

    nonisolated static func moveToTrash(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// An id for a new client that no listed client has yet.
    func newClientID(for name: String) -> String {
        Gallery.uniqueSlug(for: name, taken: Set(clients.map(\.id) + records.map(\.id)), fallback: "client")
    }

    func add(_ urls: [URL], persona: String? = nil) -> Gallery? {
        urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map { add($0, persona: persona, keepingExistingSidecar: true) }.last
    }

    func loadDemos() async {
        guard showDemo, demos.isEmpty else { return }
        let folders = await Demo.prepare()
        demos = folders.map { url in
            let gallery = Gallery(folder: url, isDemo: true)
            Demo.configureIfNew(gallery)
            Demo.fillPersonaAndTags(gallery, personas: personas)
            return gallery
        }
        Demo.prepareClients(personas: personas, galleries: demos)
        demoPhotoshoots = Demo.photoshoots(personas: personas, galleries: demos)
        reloadClients()
    }

    /// Asks for a Finals folder and adds it. Returns the new (or already listed) gallery.
    func pickAndAdd(persona: String? = nil) -> Gallery? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a Finals folder. Its subfolders become the gallery's sets. LightTable reads the photos where they are and never copies or moves them."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return add(url, persona: persona, keepingExistingSidecar: true)
    }

    /// Adds the folder. Opened from a persona's Home, a gallery with no persona yet is given that one, which is
    /// written to its sidecar; one that already names a persona keeps it.
    /// No-overwrite B: with `keepingExistingSidecar` (Add an Existing Photoshoot, and since no automatic writes Open and
    /// drop), a gallery.json already there is listed as it is and never rewritten: a persona it lacks is kept app-side
    /// (`places.galleryPersona`) and an old key is followed in memory.
    func add(_ url: URL, persona: String? = nil, keepingExistingSidecar: Bool = false) -> Gallery {
        if let existing = galleries.first(where: { $0.folder.standardizedFileURL == url.standardizedFileURL }) { return existing }
        // Alpha 56: a gallery.json already there is kept as it is on adding (alpha 40); it gets its id at its first
        // save or at the next launch, and its PINs stay on its path until then.
        let gallery = Gallery(folder: url)
        let sidecarThere = FileManager.default.fileExists(atPath: gallery.sidecarURL.path)
        if !(keepingExistingSidecar && sidecarThere) {
            if let persona, gallery.persona == nil { gallery.persona = persona }
        } else if let persona, gallery.persona == nil {
            places.galleryPersona[Self.pathKey(url)] = persona
        }
        if !sidecarThere {
            gallery.master.pin = gallery.freshPIN()
            gallery.save()
        }
        galleries.append(gallery)
        showClientRecords(on: [gallery])
        galleriesListed()
        saveBookmarks()
        reloadPhotoshoots()
        return gallery
    }

    /// Every client New Photoshoot offers, whatever their persona: those with a folder, then those only named by galleries.
    var allClients: [Client] {
        let ids = Set(records.map(\.id))
        return (records + clients.filter { !ids.contains($0.id) }).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Makes the planned photoshoot's folders and photoshoot.json. FIN3 ("Whole folder, stop
    /// auto"): no gallery is made or linked; Send finals to gallery (`sendFinalsToGallery`) does that later.
    func createPhotoshoot(_ plan: PhotoshootPlan, shootDay: String? = nil) throws -> PhotoshootRecord {
        if let refusal = personas.refusal(for: plan.persona.id) { throw refusal }
        if let dump = plan.photoDump.folder, let refusal = workbenchRefusal(dump.path) { throw PhotoshootMaker.Failure(message: refusal) }
        var record = try PhotoshootMaker.create(plan)
        if let shootDay, let folder = plan.finals.folder, PhotoshootRecord.setShootDay(shootDay, in: folder) == nil { record.shootDay = shootDay }
        if let folder = plan.finals.folder, !photoshootFolders.contains(where: { Self.same($0, folder) }) {
            photoshootFolders.append(folder)
            savePhotoshootBookmarks()
        }
        if let client = plan.client { places.lastPersona[client.id] = plan.persona.id }
        reloadPhotoshoots()
        return record
    }

    /// Adds `folder` as a gallery the usual way (so gallery.json is written exactly as for any gallery) with the
    /// photoshoot's name, kind and client; a gallery.json kept as it was (`keepingExistingSidecar`) is not renamed.
    private func makeGallery(_ folder: URL, name: String, kind: GalleryType, persona: String, client: Client?,
                             keepingExistingSidecar: Bool) -> Gallery {
        let kept = keepingExistingSidecar && FileManager.default.fileExists(atPath: folder.appending(path: Gallery.sidecarName).path)
        let gallery = add(folder, persona: persona, keepingExistingSidecar: keepingExistingSidecar)
        if !kept {
            gallery.name = name
            gallery.type = kind
            gallery.client = client
            gallery.save()
        }
        return gallery
    }

    /// FIN3: what Send finals to gallery would do for `shoot`, whose Finals view counts `finals`.
    func finalsGalleryPlan(_ shoot: Photoshoot, finals: Int) -> FinalsGalleryPlan {
        FinalsGalleryPlan(photoshoot: shoot.record.name, finals: finals, linked: galleries(of: shoot).first?.name)
    }

    /// FIN3: Send finals to gallery. A gallery is always the photoshoot's whole Finals folder (gallery.json has no
    /// include list, and ADR 0008 forbids copying files): the linked gallery when one is listed, nothing written;
    /// otherwise the Finals folder is linked in photoshoot.json and added as a gallery (`makeGallery`; a gallery.json
    /// already there is kept as it is). Nothing in Finals is copied, moved or changed. `given` names the client when
    /// the photoshoot's client is not one the Library lists.
    func sendFinalsToGallery(_ shoot: Photoshoot, client given: Client? = nil) throws -> Gallery {
        if let linked = galleries(of: shoot).first { return linked }
        guard !shoot.isDemo else { throw PhotoshootMaker.Failure(message: FinalsGalleryPlan.demo) }
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        guard PhotoshootPlan.isFolder(finals) else { throw PhotoshootMaker.Failure(message: FinalsGalleryPlan.noFolder) }
        guard let relative = PhotoshootRecord.GalleryLink.relative(finals, in: shoot.folder) else {
            throw PhotoshootMaker.Failure(message: FinalsGalleryPlan.outside)
        }
        if let problem = PhotoshootRecord.linkGallery(.of(relative), in: shoot.folder) { throw PhotoshootMaker.Failure(message: problem) }
        let gallery = makeGallery(finals, name: shoot.record.name, kind: shoot.record.kind, persona: shoot.record.persona,
                                  client: given ?? client(of: shoot), keepingExistingSidecar: true)
        reloadPhotoshoots()
        return gallery
    }

    /// Alpha 40: Add an existing photoshoot. Writes photoshoot.json in the chosen folder and remembers the folder as Create
    /// does; with Add Finals as a gallery, adds the Finals folder the usual way (a gallery.json already there is kept as it is).
    func addExistingPhotoshoot(_ plan: ExistingPhotoshootPlan) throws -> (PhotoshootRecord, Gallery?) {
        if plan.relists {
            // Review fix 4: a forgotten photoshoot listed again as it is: nothing is written.
            let url = RecordStore.url(PhotoshootRecord.fileName, in: plan.folder)
            if JSONFile.stillDownloading(url) { throw JSONFile.StillDownloading(name: PhotoshootRecord.fileName) }
            guard let record = PhotoshootRecord.read(url) else {
                throw PhotoshootMaker.Failure(message: "Its photoshoot.json can't be read, so it was not added.")
            }
            if !photoshootFolders.contains(where: { Self.same($0, plan.folder) }) {
                photoshootFolders.append(plan.folder)
                savePhotoshootBookmarks()
            }
            forgottenPhotoshoots.remove(Self.pathKey(plan.folder))
            takeBackRecords(plan.folder)
            reloadPhotoshoots()
            return (record, nil)
        }
        if let refusal = personas.refusal(for: plan.persona.id) { throw refusal }
        let record = try plan.write()
        if !photoshootFolders.contains(where: { Self.same($0, plan.folder) }) {
            photoshootFolders.append(plan.folder)
            savePhotoshootBookmarks()
        }
        var gallery: Gallery?
        if plan.addGallery, let finals = plan.finals {
            gallery = makeGallery(finals, name: plan.name, kind: plan.kind, persona: plan.persona.id, client: plan.client,
                                  keepingExistingSidecar: true)
        }
        if let client = plan.client { places.lastPersona[client.id] = plan.persona.id }
        reloadPhotoshoots()
        return (record, gallery)
    }

    // MARK: Photoshoots (alpha 34)

    /// Every photoshoot.json Create made here (remembered by folder), plus one beside a listed gallery that names that
    /// gallery. Nothing else: no folder is ever listed to look for one (Organising first: no scanning before the
    /// harmonising pass). Newest first.
    private(set) var photoshoots: [Photoshoot] = []
    /// Made-up photoshoots for the examples, in memory only.
    private(set) var demoPhotoshoots: [Photoshoot] = []
    /// Kept after its last gallery is forgotten: a photoshoot with no gallery is a normal state.
    private var photoshootFolders: [URL] = []
    private static let photoshootBookmarksKey = "photoshootBookmarks"
    /// Each photoshoot's picks as last read or written (alpha 35); an example's live only here. Alpha 53: the only copy
    /// the screen reads, loaded and refreshed off the main thread, so drawing a tile never waits on picks.json.
    private var picksByShoot: [Photoshoot.ID: PhotoshootPicks] = [:]
    /// PUBLIC-BLUR: each photoshoot's content flags and read state as Public mode reads them, kept beside the picks by
    /// `publicModeChanged`, and its folder lookups (PublicMode.swift).
    let publicIndex = PublicModeIndex()
    /// Photoshoots whose picks.json has been read (or written and read back) at least once.
    private var picksLoaded: Set<Photoshoot.ID> = []
    /// Alpha 53: writes made here and not yet finished, and a count of every change, so a read begun before a change
    /// never lands over it; and each photoshoot's last write, so writes reach the file in the order they were made.
    @ObservationIgnored private var picksWritesPending: [Photoshoot.ID: Int] = [:]
    @ObservationIgnored private var picksChanges: [Photoshoot.ID: Int] = [:]
    @ObservationIgnored private var picksWriteTail: [Photoshoot.ID: Task<Void, Never>] = [:]
    /// Review fix 5: each photoshoot's picks.json reads, numbered as they start; only the newest may land.
    @ObservationIgnored private var picksReads: [Photoshoot.ID: Int] = [:]
    /// Review fix 4: the last failed save on each photoshoot's screen, kept until dismissed (a later success does not
    /// clear it).
    private var picksProblems: [Photoshoot.ID: String] = [:]

    func photoshoot(_ id: Photoshoot.ID) -> Photoshoot? { allPhotoshoots.first { $0.id == id } }

    /// The one folder whose files are a photoshoot's originals on its screen: the working copy New Photoshoot made and
    /// recorded (`photoDumpPath`). Nil when the record names none.
    func originalsFolder(of shoot: Photoshoot) -> URL? {
        shoot.record.photoDumpPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
    }

    /// Whether the photoshoot's picks and flags have been read, so its tiles can show them; until then they show none.
    func picksReady(_ shoot: Photoshoot) -> Bool { shoot.isDemo || picksLoaded.contains(shoot.id) }

    /// From memory only (alpha 53): empty until `reloadPicks` has read picks.json.
    func picks(_ stage: PickStage, of shoot: Photoshoot) -> Set<String> { picksByShoot[shoot.id]?.names(stage) ?? [] }

    /// Alpha 37: the originals flagged for deletion, by their key in the working copy. From memory only (alpha 53).
    func flags(of shoot: Photoshoot) -> Set<String> { Set(picksByShoot[shoot.id]?.flagged.keys ?? [:].keys) }

    /// Reads a photoshoot's picks.json again off the main thread, for when its screen opens or the app comes to the
    /// front (another Mac or a hand edit may have changed it). What it read is dropped if a change was made here since
    /// it began or a write is still on its way: that write's own reading back lands instead.
    func reloadPicks(of shoot: Photoshoot) async {
        guard !shoot.isDemo else { return }
        let (id, folder, started) = (shoot.id, shoot.folder, picksChanges[shoot.id, default: 0])
        picksReads[id, default: 0] += 1
        let number = picksReads[id, default: 0]
        let (read, evicted) = await Task.detached(priority: .userInitiated) {
            (PhotoshootPicks.readChecked(in: folder), JSONFile.isEvicted(RecordStore.url(PhotoshootPicks.fileName, in: folder)))
        }.value
        guard picksReads[id] == number, picksWritesPending[id, default: 0] == 0, picksChanges[id, default: 0] == started else { return }
        if let read { land(read, for: id) } else { unreadable(id, downloading: evicted) }
    }

    /// Alpha 53: for Artemis's tools, which answer at once: memory once loaded, else picks.json read now (counted as
    /// the newest read, review fix 2.6). Nil when picks.json is there but can't be read.
    func currentPicks(of shoot: Photoshoot) -> PhotoshootPicks? {
        if picksReady(shoot) { return picksByShoot[shoot.id] ?? PhotoshootPicks() }
        picksReads[shoot.id, default: 0] += 1
        let read = PhotoshootPicks.readChecked(in: shoot.folder)
        if picksWritesPending[shoot.id, default: 0] == 0 { if let read { land(read, for: shoot.id) } else { unreadable(shoot.id) } }
        return read
    }

    private func land(_ picks: PhotoshootPicks, for id: Photoshoot.ID) {
        if picksByShoot[id] != picks { picksByShoot[id] = picks }
        if !picksLoaded.contains(id) { picksLoaded.insert(id) }
        if picksUnreadable.contains(id) { picksUnreadable.remove(id) }
        if picksDownloading.contains(id) { picksDownloading.remove(id) }
        publicModeChanged(id)
    }

    /// PUBLIC-BLUR: after every change to a photoshoot's picks or read state; only a change of its content flags or read
    /// state reaches the screen.
    private func publicModeChanged(_ id: Photoshoot.ID) {
        publicIndex.update(id, content: picksByShoot[id]?.content ?? [:], loaded: picksLoaded.contains(id))
    }

    /// PUBLIC-BLUR: several photoshoots' picks.json read off the main thread together and landed in one pass (each under
    /// `reloadPicks`' own rules), so the screen redraws once rather than once per photoshoot.
    func reloadPicks(of shoots: [Photoshoot]) async {
        let wanted = shoots.filter { !$0.isDemo }
        guard !wanted.isEmpty else { return }
        let starts = wanted.map { shoot -> (id: Photoshoot.ID, number: Int, started: Int) in
            picksReads[shoot.id, default: 0] += 1
            return (shoot.id, picksReads[shoot.id, default: 0], picksChanges[shoot.id, default: 0])
        }
        let folders = wanted.map(\.folder)
        let reads = await Task.detached(priority: .utility) {
            folders.map { (PhotoshootPicks.readChecked(in: $0), JSONFile.isEvicted(RecordStore.url(PhotoshootPicks.fileName, in: $0))) }
        }.value
        for (start, (read, evicted)) in zip(starts, reads) {
            let id = start.id
            guard picksReads[id] == start.number, picksWritesPending[id, default: 0] == 0, picksChanges[id, default: 0] == start.started else { continue }
            if let read { land(read, for: id) } else { unreadable(id, downloading: evicted) }
        }
    }

    /// Review fix 2.3: picks.json is there but can't be read. Not ready, no marks shown (never "no picks"), and Delete
    /// and Batch Delete leave the photoshoot out until a later read succeeds.
    private func unreadable(_ id: Photoshoot.ID, downloading: Bool = false) {
        if downloading != picksDownloading.contains(id) { if downloading { picksDownloading.insert(id) } else { picksDownloading.remove(id) } }
        if picksByShoot[id] != nil { picksByShoot[id] = nil }
        if picksLoaded.contains(id) { picksLoaded.remove(id) }
        if !picksUnreadable.contains(id) { picksUnreadable.insert(id) }
        publicModeChanged(id)
    }

    /// Photoshoots whose picks.json could not be read at the last try.
    private var picksUnreadable: Set<Photoshoot.ID> = []

    static let unreadablePicksNotice = "Couldn't read this photoshoot's picks (picks.json), so its marks are not shown and none of its originals can be deleted until it can be read. LightTable tries again when it comes to the front."

    func picksReadProblem(of shoot: Photoshoot) -> String? {
        guard picksUnreadable.contains(shoot.id) else { return nil }
        return picksDownloading.contains(shoot.id) ? Self.downloadingPicksNotice : Self.unreadablePicksNotice
    }

    /// Alpha 55: of those, the ones whose picks.json is still downloading from iCloud (said so, not "can't be read").
    private var picksDownloading: Set<Photoshoot.ID> = []
    func picksDownloading(_ shoot: Photoshoot) -> Bool { picksDownloading.contains(shoot.id) }
    static let downloadingPicksNotice = "This photoshoot's picks (picks.json) are still being downloaded from iCloud, so its marks are not shown yet and none of its originals can be deleted until they are. They appear as soon as it is down."

    /// Review fix 3.1: a failed or refused save, kept until dismissed (for `apply`, in Picks.swift).
    func noteUnsaved(_ notice: String, for shoot: Photoshoot) { picksProblems[shoot.id] = notice }

    /// Review fix 3.4: the photoshoots the last Batch Delete plan left out, each "Name (why)".
    private(set) var batchDeleteLeftOut: [String] = []

    /// Review fix 3.6: the quit notice when the wait ran out during a Batch Delete run.
    static func stoppedBatchDeleteNotice(originals: Int) -> String {
        "LightTable quit while Batch Delete was moving \(originals) \(originals == 1 ? "original" : "originals") to the Trash, so the run stopped partway: some of them may still be in the RAW Workbench and still flagged, and Batch Delete lists those next time."
    }
    /// Alpha 54 (review 2b): the wait ran out with both a Batch Delete run and picks writes on their way.
    static func stoppedBatchDeleteAndPicksNotice(originals: Int) -> String {
        "LightTable quit while Batch Delete was moving \(originals) \(originals == 1 ? "original" : "originals") to the Trash and some picks or flags were still being saved to picks.json, so the run stopped partway and the last picks or flags may not have been kept: some originals may still be in the RAW Workbench and still flagged, and Batch Delete lists those next time."
    }
    @ObservationIgnored private var batchDeleteOriginals = 0

    /// V5: the folder whose TasteLog gets a line each time a star or pick changes on a photo Apple has scored (AppleScore.swift);
    /// nil logs nothing (a test's or a harness's library).
    @ObservationIgnored var tasteLog: URL?

    func photoshootsWithUnreadablePicks() -> [Photoshoot] { photoshoots.filter { picksUnreadable.contains($0.id) } }

    /// Picks or unpicks originals by file name, in picks.json beside photoshoot.json. No file is copied, moved or renamed.
    /// Alpha 53: memory changes at once and the file after, off the main thread; the task ends with the write.
    @discardableResult
    func queuePicked(_ names: Set<String>, _ picked: Bool, stage: PickStage, in shoot: Photoshoot, now: Date = .now,
                     notice: ((Error, Bool) -> String)? = nil, taste: Bool = true, following lead: LeadWrite? = nil) -> Task<Void, Error> {
        let (folder, id, originals) = (shoot.folder, shoot.record.id, stage.folder(of: shoot.record))
        let write = queue(names, in: shoot, notice: notice, following: lead) { picks in
            var files = picks.stages[stage] ?? [:]
            for name in names { files[name] = picked ? files[name] ?? now : nil }
            picks.stages[stage] = files
        } write: {
            try PhotoshootPicks.set(names, picked: picked, stage: stage, in: folder, photoshoot: id, originals: originals, now: now)
        }
        return taste ? loggingTaste(names, side: stage == .editing ? .originals : .finals, in: shoot, after: write) : write
    }

    /// V5: once the write is saved, a TasteLog line for each of `names` Apple has scored, with his marks as they now are.
    /// Reads analysis.json only; never writes picks, stars or flags.
    private func loggingTaste(_ names: Set<String>, side: PhotoshootSide, in shoot: Photoshoot, after write: Task<Void, Error>) -> Task<Void, Error> {
        guard let tasteLog, !shoot.isDemo, !names.isEmpty else { return write }
        let picks = picksByShoot[shoot.id] ?? PhotoshootPicks()
        let picked = picks.names(side.stage)
        let marks = names.sorted().map { TasteLog.Marks(key: $0, stars: picks.rating($0, side: side), picked: picked.contains($0)) }
        let folder = shoot.folder
        let url = TasteLog.url(shootID: shoot.record.id.isEmpty ? folder.lastPathComponent : shoot.record.id, in: tasteLog)
        return Task {
            try await write.value
            await Task.detached(priority: .utility) {
                let scores = TasteLog.scores(marks.map(\.key), side: side, shootFolder: folder)
                try? TasteLog.append(TasteLog.lines(marks, side: side, scores: scores, date: .now), to: url)
            }.value
        }
    }

    /// Flags or unflags originals for deletion, in picks.json beside photoshoot.json. Nothing is moved or removed: only
    /// the Batch delete run, started and confirmed by the person, moves anything (to the Trash).
    @discardableResult
    /// Decision mode: flagging takes the Quality stars off those originals (DecisionMarks: one rule everywhere), as its own
    /// write after the flag's; `exclusive: false` leaves the stars (an undo putting back what was there).
    func queueFlagged(_ names: Set<String>, _ flagged: Bool, in shoot: Photoshoot, now: Date = .now,
                      notice: ((Error, Bool) -> String)? = nil, exclusive: Bool = true, following lead: LeadWrite? = nil) -> Task<Void, Error> {
        let (folder, id, originals) = (shoot.folder, shoot.record.id, shoot.record.photoDumpPath)
        let rated: Set<String> = flagged && exclusive ? names.filter { (ratings(.originals, of: shoot)[$0] ?? 0) > 0 } : []
        let flag = queue(names, in: shoot, notice: notice, following: lead) { picks in
            for name in names { picks.flagged[name] = flagged ? picks.flagged[name] ?? now : nil }
        } write: {
            try PhotoshootPicks.flag(names, flagged: flagged, in: folder, photoshoot: id, originals: originals, now: now)
        }
        guard !rated.isEmpty else { return flag }
        return mark(rated, .rating(0), side: .originals, in: shoot, selectRated: false, exclusive: false,
                    following: LeadWrite(task: flag, notice: notice))
    }

    /// Decision mode: where it was left in the Originals (picks.json `decisionMode`), from memory.
    func decisionPosition(of shoot: Photoshoot) -> String? { picksByShoot[shoot.id]?.decisionLast }

    /// Decision mode's resume point and any other picks.json change of its own, by the same queue as the marks.
    func queuePicksChange(_ names: Set<String>, in shoot: Photoshoot, change: (inout PhotoshootPicks) -> Void,
                          write: @escaping @Sendable () throws -> PhotoshootPicks?) -> Task<Void, Error> {
        queue(names, in: shoot, notice: nil, change: change, write: write)
    }

    /// Alpha 57: star ratings and content flags on one side, by key. From memory only, as picks are.
    func ratings(_ side: PhotoshootSide, of shoot: Photoshoot) -> [String: Int] { picksByShoot[shoot.id]?.ratings[side] ?? [:] }
    func content(_ side: PhotoshootSide, of shoot: Photoshoot) -> [String: Set<String>] { picksByShoot[shoot.id]?.content[side] ?? [:] }
    func presets(_ side: PhotoshootSide, of shoot: Photoshoot) -> [String: LastPreset] { picksByShoot[shoot.id]?.presets[side] ?? [:] }
    func prints(_ side: PhotoshootSide, of shoot: Photoshoot) -> [String: PrintLayer] { picksByShoot[shoot.id]?.prints[side] ?? [:] }

    /// Alpha 57: a star rating or a content flag on `names`, in picks.json beside photoshoot.json, by the same queue as
    /// picks (memory at once, the file after). Refused, with nothing written, while picks.json can't be read.
    @discardableResult
    func mark(_ names: Set<String>, _ change: PhotoChange, side: PhotoshootSide, in shoot: Photoshoot,
              selectRated: Bool = UISettings.shared.isOn(.selectRatedForEditing), exclusive: Bool = true,
              following lead: LeadWrite? = nil) -> Task<Void, Error> {
        if let refused = refusedPicksWrite(change.label, in: shoot) { return refused }
        // Decision mode: stars take the flag for deletion off those originals (one rule everywhere), as its own write.
        var unflagging: Set<String> = []
        if exclusive, side == .originals, case let .rating(stars) = change, stars > 0 { unflagging = names.intersection(flags(of: shoot)) }
        let (folder, id) = (shoot.folder, shoot.record.id)
        let notice = { (error: Error, pending: Bool) in
            "Couldn't save \(change.label): \(error.localizedDescription)."
                + (pending ? " Other changes may still be waiting to be saved." : " The marks shown are what picks.json holds.")
        }
        let selecting = RatedForEditing.newlySelected(names, change: change, side: side, picks: picks(.editing, of: shoot), on: selectRated)
        var write = queue(names, in: shoot, notice: notice, following: lead) { picks in
            for name in names { picks.change(name, side: side, change) }
        } write: {
            try PhotoshootPicks.mark(names, change, side: side, in: folder, photoshoot: id)
        }
        // SCAN1: the selection goes in after the rating, its own write, then the flag comes off. Both follow the rating (not
        // written when it failed, the notice left about it), and the task ends when every write has.
        let rated = LeadWrite(task: write, notice: notice)
        var companions: [Task<Void, Error>] = []
        if !selecting.isEmpty { companions.append(queuePicked(selecting, true, stage: .editing, in: shoot, taste: false, following: rated)) }
        if !unflagging.isEmpty { companions.append(queueFlagged(unflagging, false, in: shoot, exclusive: false, following: rated)) }
        if !companions.isEmpty {
            write = Task {
                var results: [Result<Void, Error>] = []
                for task in companions { results.append(await task.result) }
                for result in results { try result.get() }
            }
        }
        guard case .rating = change else { return write }
        return loggingTaste(names, side: side, in: shoot, after: write)
    }

    // MARK: SCAN1: the first-open sweep

    /// Photoshoots' sweep notices: the originals the sweep selected, shown until dismissed or undone.
    private(set) var sweepNotices: [Photoshoot.ID: Set<String>] = [:]
    func sweepNotice(for shoot: Photoshoot) -> Set<String>? { sweepNotices[shoot.id] }
    func dismissSweepNotice(_ shoot: Photoshoot) { sweepNotices[shoot.id] = nil }

    /// Once per photoshoot, the first time it is open with its picks read and its originals listed: every listed original
    /// rated 4 or 5 and not selected yet is selected for editing, and the photoshoot is recorded as swept (`sweeps` in its
    /// picks.json), so it never repeats and never selects again what is unselected later. Zero to select still records
    /// it, with no notice. Switch off: nothing happens and nothing is recorded, so turning it on sweeps once. Returns the
    /// photos selected (their notice stays until dismissed), nil when nothing ran.
    @discardableResult
    func sweepRatedForEditing(keys: [String], in shoot: Photoshoot, enabled: Bool = UISettings.shared.isOn(.selectRatedForEditing)) async -> Set<String>? {
        guard enabled, !shoot.isDemo, picksReady(shoot), !keys.isEmpty, refusedPicksWrite("the selection", in: shoot) == nil,
              picksByShoot[shoot.id]?.sweeps.contains(PhotoshootPicks.ratedSweep) != true else { return nil }
        let picks = picksByShoot[shoot.id] ?? PhotoshootPicks()
        let found = RatedForEditing.candidates(keys: keys, ratings: picks.ratings[.originals] ?? [:], picks: picks.names(.editing))
        let (folder, id, originals, now) = (shoot.folder, shoot.record.id, PickStage.editing.folder(of: shoot.record), Date.now)
        // One picks.json write for the whole set and its record, and in memory first, so a second look finds it swept.
        let write = queue(found.isEmpty ? [PhotoshootPicks.ratedSweep] : found, in: shoot, notice: nil) { picks in
            var files = picks.stages[.editing] ?? [:]
            for name in found { files[name] = files[name] ?? now }
            if !found.isEmpty { picks.stages[.editing] = files }
            picks.sweeps.insert(PhotoshootPicks.ratedSweep)
        } write: {
            found.isEmpty ? try PhotoshootPicks.markSwept(PhotoshootPicks.ratedSweep, in: folder, photoshoot: id, now: now)
                : try PhotoshootPicks.set(found, picked: true, stage: .editing, in: folder, photoshoot: id, originals: originals, now: now,
                                          sweep: PhotoshootPicks.ratedSweep)
        }
        _ = try? await write.value
        if !found.isEmpty { sweepNotices[shoot.id] = found }
        return found
    }

    /// The undo of a rating that also selected photos, as one step: the old ratings back, those photos off again.
    @discardableResult
    func undoRating(_ names: Set<String>, before: [String: Int], selected: Set<String>, side: PhotoshootSide, in shoot: Photoshoot) -> [Task<Void, Error>] {
        var tasks = Dictionary(grouping: names, by: { before[$0] ?? 0 }).map { stars, group in
            mark(Set(group), .rating(stars), side: side, in: shoot, selectRated: false)
        }
        tasks.append(queuePicked(selected, false, stage: .editing, in: shoot, taste: false))
        return tasks
    }

    /// The sweep's undo: exactly the photos it selected come off again; the swept record stays (it never runs twice).
    func undoSweep(_ selected: Set<String>? = nil, in shoot: Photoshoot) {
        guard let names = selected ?? sweepNotices[shoot.id], !names.isEmpty else { return }
        sweepNotices[shoot.id] = nil
        queuePicked(names, false, stage: .editing, in: shoot, taste: false)
    }

    /// Slice C1a: the Finals side's webshop blocks and channel lists, by each final's path in the Finals folder. From
    /// memory only, as ratings are.
    func webshop(of shoot: Photoshoot) -> [String: Webshop] { picksByShoot[shoot.id]?.webshop ?? [:] }
    func channels(of shoot: Photoshoot) -> [String: [ChannelRecord]] { picksByShoot[shoot.id]?.channels ?? [:] }

    /// Slice C1a: a webshop change on the final at `key`, by the same queue as `mark`. The rules (WebshopRules) are
    /// checked against memory first and against the file again in the write; a refused change writes nothing, leaves
    /// memory as it was and is kept as the photoshoot's notice.
    @discardableResult
    func setWebshop(_ change: WebshopChange, for key: String, in shoot: Photoshoot, list: [SalesChannel] = SalesChannel.list()) -> WebshopOutcome {
        let picks = picksByShoot[shoot.id]
        let verdict = WebshopRules.check(change, webshop: picks?.webshop[key], channels: picks?.channels[key] ?? [], list: list)
        return queueFinal(key, change.label, verdict: verdict, in: shoot) { $0.change(key, change) } write: { folder, id in
            try PhotoshootPicks.setWebshop(change, for: key, in: folder, photoshoot: id, list: list)
        }
    }

    /// Slice C1a: a channel change on the final at `key`, as `setWebshop`. EX1: `licensed` is the final's licences, which
    /// an added record is checked against for exclusivity beside its other records.
    @discardableResult
    func setChannels(_ change: ChannelChange, for key: String, in shoot: Photoshoot, list: [SalesChannel] = SalesChannel.list(),
                     licensed: Exclusivity.Licensed = .init(), edition: ChannelEdition? = nil, now: Date = .now) -> WebshopOutcome {
        let picks = picksByShoot[shoot.id]
        let verdict = WebshopRules.check(change, webshop: picks?.webshop[key], channels: picks?.channels[key] ?? [], list: list,
                                         licensed: licensed, edition: edition, now: now)
        return queueFinal(key, change.label, verdict: verdict, in: shoot) { $0.change(key, change) } write: { folder, id in
            try PhotoshootPicks.setChannels(change, for: key, in: folder, photoshoot: id, list: list, licensed: licensed,
                                            edition: edition, now: now)
        }
    }

    private func queueFinal(_ key: String, _ label: String, verdict: WebshopVerdict, in shoot: Photoshoot,
                            change: (inout PhotoshootPicks) -> Void,
                            write: @escaping @Sendable (URL, String) throws -> PhotoshootPicks?) -> WebshopOutcome {
        if let refused = refusedPicksWrite(label, in: shoot) { return WebshopOutcome(task: refused, note: nil) }
        if let reason = verdict.reason {
            noteUnsaved("Couldn't save \(label): \(reason)", for: shoot)
            return WebshopOutcome(task: Task { throw WebshopRefused(reason: reason) }, note: nil)
        }
        let note = verdict.note
        let (folder, id) = (shoot.folder, shoot.record.id)
        let notice = { (error: Error, pending: Bool) -> String in
            let words = error.localizedDescription
            return "Couldn't save \(label): \(words.hasSuffix(".") ? words : words + ".")"
                + (pending ? " Other changes may still be waiting to be saved." : " The webshop details shown are what picks.json holds.")
        }
        return WebshopOutcome(task: queue([key], in: shoot, notice: notice, change: change) { try write(folder, id) }, note: note)
    }

    /// Alpha 57: the content flags of a gallery's photos, from the photoshoot whose Finals the gallery is (its Finals
    /// side, by each photo's path in the Finals folder), by photo id. Data for PhotoBomb only; empty for any other gallery.
    /// FV2: the photoshoot's Finals folder a gallery of it is (or is in): V1 Finals for a gallery made before V2, else
    /// the current one.
    func finalsFolder(of shoot: Photoshoot, holding gallery: Gallery) -> URL {
        let folders = FinalsVersions.folders(of: shoot.record)
        let inside = Self.pathKey(gallery.folder)
        return folders.first { inside == Self.pathKey($0) || inside.hasPrefix(Self.pathKey($0) + "/") } ?? folders.first ?? gallery.folder
    }

    /// 207-A: the Finals side's content flags, a final with none of its own showing its original's (FinalMarks).
    func finalsContent(_ picks: PhotoshootPicks, of shoot: Photoshoot) -> [String: Set<String>] {
        let own = picks.content[.finals] ?? [:]
        let originals = picks.content[.originals] ?? [:]
        guard !originals.isEmpty else { return own }
        return FinalMarks.content(own, originals: originals, originalOf: FinalMeta.originals(of: shoot.record, shoot: shoot.folder))
    }

    func contentFlags(of gallery: Gallery) -> [Photo.ID: Set<String>] {
        guard let shoot = photoshoot(of: gallery), !shoot.record.finalsPath.isEmpty,
              let picks = currentPicks(of: shoot) else { return [:] }
        let flags = finalsContent(picks, of: shoot)
        guard !flags.isEmpty else { return [:] }
        let finals = finalsFolder(of: shoot, holding: gallery)
        return gallery.photos.reduce(into: [:]) { out, photo in
            if let set = flags[Originals.key(photo.url, in: finals)] { out[photo.id] = set }
        }
    }

    func setPicked(_ names: Set<String>, _ picked: Bool, stage: PickStage, in shoot: Photoshoot, now: Date = .now) async throws {
        try await queuePicked(names, picked, stage: stage, in: shoot, now: now).value
    }

    func setFlagged(_ names: Set<String>, _ flagged: Bool, in shoot: Photoshoot, now: Date = .now) async throws {
        try await queueFlagged(names, flagged, in: shoot, now: now).value
    }

    /// The write a companion write belongs to (a pick's or a rejection's, whose stars follow it).
    struct LeadWrite {
        var task: Task<Void, Error>
        var notice: ((Error, Bool) -> String)?
    }

    /// The change in memory now; the write after the photoshoot's previous one, off the main thread. A write `following` a
    /// failed one is never made (no stars raised for a pick that was not saved): it fails with that one's error and words,
    /// so its task's end is the end of both. When the last write
    /// waiting ends, what it read back lands; a write that failed or was refused is thrown to the caller (who shows
    /// the same notice as before) and, once nothing else is waiting, picks.json is read again so the marks match it.
    private func queue(_ names: Set<String>, in shoot: Photoshoot, notice: ((Error, Bool) -> String)?, following lead: LeadWrite? = nil,
                       change: (inout PhotoshootPicks) -> Void,
                       write: @escaping @Sendable () throws -> PhotoshootPicks?) -> Task<Void, Error> {
        guard !names.isEmpty else { return Task {} }
        let id = shoot.id
        var picks = picksByShoot[id] ?? PhotoshootPicks()
        change(&picks)
        picksByShoot[id] = picks
        publicModeChanged(id)
        guard !shoot.isDemo else { return Task {} }
        picksChanges[id, default: 0] += 1
        picksWritesPending[id, default: 0] += 1
        let previous = picksWriteTail[id]
        let task = Task {
            await previous?.value
            let result: Result<PhotoshootPicks?, Error>, words: ((Error, Bool) -> String)?
            if let lead, case let .failure(error) = await lead.task.result {
                (result, words) = (.failure(error), lead.notice)
            } else {
                (result, words) = (await Task.detached(priority: .userInitiated) { Result { try write() } }.value, notice)
            }
            self.picksWritesPending[id, default: 1] -= 1
            let last = self.picksWritesPending[id] == 0
            switch result {
            case let .success(read):
                // Review fix 3.2: saved, but read back as unreadable: never landed as "no picks".
                if last { if let read { self.land(read, for: id) } else { self.unreadable(id) } }
            case let .failure(error):
                // Shown until dismissed, and said plainly: the mark was taken off again, never quietly.
                // Alpha 54 (review 2c): with other writes still waiting, the words never claim the marks match the file.
                if let words { self.picksProblems[id] = words(error, !last) }
                if last { await self.reloadPicks(of: shoot) }
                throw error
            }
        }
        picksWriteTail[id] = Task { _ = try? await task.value }
        return task
    }

    /// What the next Batch delete run would move, across every photoshoot here (never an example). Alpha 53: picks not
    /// read yet are read first, off the main thread.
    func batchDeletePlan() async -> [BatchDelete.Group] {
        // Alpha 56 (review finding iv): nothing, not even clearing stale marks, while a run moves files.
        guard !batchDeleteRunning else { return [] }
        for shoot in photoshoots where !picksReady(shoot) { await reloadPicks(of: shoot) }
        guard !batchDeleteRunning else { return [] }
        // Review fix 4: marks left by a run that ended between marking and moving are taken off first.
        let shoots = photoshoots.filter { !$0.isDemo && !$0.record.originalsRelinked }
        await Task.detached(priority: .userInitiated) {
            for shoot in shoots { try? OriginalsIndex.clearStaleMarks(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) }
        }.value
        // Review fix 2.3: a photoshoot whose picks.json can't be read is left out; its flags can't be trusted. Review fix
        // 3.4: every one left out is named, with why.
        batchDeleteLeftOut = photoshoots.filter { !picksReady($0) }.map { left in
            let why = picksUnreadable.contains(left.id) ? "its picks can't be read"
                : picksWritesPending[left.id, default: 0] > 0 ? "its picks are still being saved" : "its picks are not read yet"
            return summary(of: left).name + " (" + why + ")"
        }
        return BatchDelete.plan(photoshoots.filter(picksReady), flags: { self.flags(of: $0) }, picks: { self.picks(.editing, of: $0) })
    }

    /// Runs the confirmed list, then reads each photoshoot's picks.json again so the screens show the cleared flags.
    func runBatchDelete(_ groups: [BatchDelete.Group], excluding: Set<String>, trash: @escaping (URL) throws -> Void = BatchDelete.trash) async -> BatchDelete.Outcome {
        await startBatchDelete(groups, excluding: excluding, trash: trash)
    }

    /// The persona a gallery is under, by name, as a card shows it under All personas.
    func personaName(of gallery: Gallery) -> String {
        guard case let .persona(id) = scope(of: gallery), let persona = personas.persona(id) else { return "Unassigned" }
        return persona.name.isEmpty ? "Untitled" : persona.name
    }

    var allPhotoshoots: [Photoshoot] { photoshoots + (showDemo ? demoPhotoshoots : []) }

    nonisolated static func same(_ a: URL, _ b: URL) -> Bool { pathKey(a) == pathKey(b) }

    /// Alpha 56: one spelling of a folder's path whether or not it is there now: `standardizedFileURL` spells /var as
    /// /private/var once a folder is gone, so a registration made while it was there would never match it again.
    nonisolated static func pathKey(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        for prefix in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(prefix) { return String(path.dropFirst("/private".count)) }
        return path
    }

    /// Reads every known photoshoot.json again, and takes in one beside a listed gallery that names it.
    func reloadPhotoshoots() {
        photoshootReads += 1
        let (known, beside) = photoshootSources()
        let read = Self.readPhotoshoots(known: known, galleries: beside, forgotten: forgottenPhotoshoots)
        setPhotoshoots(read)
        // Alpha 54: backups a clean-up held back start with the records as just read.
        resumeQueuedBackups()
    }

    /// Alpha 53: the same reading, off the main thread (at launch and on coming to the front); dropped if a reading
    /// here after a change overtook it, or the remembered folders changed meanwhile.
    func refreshPhotoshoots() async {
        let started = photoshootReads
        let (known, beside) = photoshootSources()
        let forgotten = forgottenPhotoshoots
        let read = await Task.detached(priority: .userInitiated) { Self.readPhotoshoots(known: known, galleries: beside, forgotten: forgotten) }.value
        defer { resumeQueuedBackups() }
        guard photoshootReads == started, photoshootFolders == known else { return }
        setPhotoshoots(read)
    }

    @ObservationIgnored private var photoshootReads = 0
    /// Alpha 55: remembered photoshoot folders whose photoshoot.json is still downloading from iCloud. Not photoshoots
    /// yet (nothing of them is known), so Delete, Clean Up and the rest can't reach them; Home lists them by folder.
    private(set) var downloadingPhotoshoots: [URL] = []

    /// MOBILE-SHOOTS: the ids of remembered photoshoots whose photoshoot.json can't be read now (downloading, moved, its
    /// drive away), which the mobile mirror keeps as they are; and whether any remembered folder can't be found at all
    /// (its id unknown), in which case the mirror removes no photoshoot.
    var unreadablePhotoshoots: (ids: Set<String>, unresolved: Bool) {
        let read = Set(photoshoots.map { Self.pathKey($0.folder) })
        let missing = (photoshootFolders + downloadingPhotoshoots).map { Self.pathKey($0) }.filter { !read.contains($0) }
        return (Set(missing.compactMap { knownIDs[$0] }), !unresolvedPhotoshoots.isEmpty)
    }

    /// The remembered photoshoot folders (with any whose drive has come back) and the listed galleries' folders.
    private func photoshootSources() -> (known: [URL], galleries: [URL]) {
        expireWaitingChecks()
        // Review fix: a photoshoot folder that could not be found at launch comes back as soon as its drive does.
        if !unresolvedPhotoshoots.isEmpty {
            let back = Self.resolveAll(unresolvedPhotoshoots)
            unresolvedPhotoshoots = back.unresolved
            savedBookmarkData.merge(back.data) { $1 }
            photoshootFolders += back.folders.filter { folder in !photoshootFolders.contains { Self.same($0, folder) } }
        }
        return (photoshootFolders, galleries.map(\.folder))
    }

    struct PhotoshootsRead: Sendable {
        var folders: [URL]
        var found: [Photoshoot]
        var downloading: [URL]
        /// Alpha 56: each working copy's key and the photoshoot folders recording it (OriginalsIndex.setListing).
        var workingCopies: [String: Set<String>]
    }

    nonisolated private static func readPhotoshoots(known: [URL], galleries: [URL], forgotten: Set<String>) -> PhotoshootsRead {
        var folders = known
        for gallery in galleries {
            let parent = gallery.deletingLastPathComponent()
            // Alpha 56: a photoshoot forgotten by hand is not listed again because its gallery still is.
            guard !forgotten.contains(pathKey(parent)), !folders.contains(where: { same($0, parent) }),
                  FileManager.default.fileExists(atPath: RecordStore.url(PhotoshootRecord.fileName, in: parent).path),
                  let record = PhotoshootRecord.read(RecordStore.url(PhotoshootRecord.fileName, in: parent)),
                  record.galleries.contains(where: { same(parent.appending(path: $0.folder), gallery) }) else { continue }
            folders.append(parent)
        }
        // A record that cannot be read now (moved, or not yet downloaded) is left out until it can, but not forgotten.
        let found = folders.compactMap { folder in
            PhotoshootRecord.read(RecordStore.url(PhotoshootRecord.fileName, in: folder)).map {
                Photoshoot(folder: folder, record: $0.resolvingFinals(in: folder))
            }
        }.sorted { $0.record.created > $1.record.created }
        // Alpha 55: a remembered photoshoot whose photoshoot.json is still downloading is shown as such, never as gone.
        let downloading = folders.filter { folder in
            !found.contains { same($0.folder, folder) } && JSONFile.isEvicted(RecordStore.url(PhotoshootRecord.fileName, in: folder))
        }
        var copies: [String: Set<String>] = [:]
        for shoot in found where !shoot.record.photoDumpPath.isEmpty {
            copies[workingCopyKey(shoot.record.photoDumpPath), default: []].insert(shoot.folder.standardizedFileURL.path)
        }
        return PhotoshootsRead(folders: folders, found: found, downloading: downloading, workingCopies: copies)
    }

    /// One assignment each, and only when what was read differs.
    private func setPhotoshoots(_ read: PhotoshootsRead) {
        let (folders, found, downloading) = (read.folders, read.found, read.downloading)
        OriginalsIndex.setListing(read.workingCopies, owner: ObjectIdentifier(self))
        rememberIDs(found.map { (Self.pathKey($0.folder), $0.record.id) })
        if downloading != downloadingPhotoshoots { downloadingPhotoshoots = downloading }
        if folders != photoshootFolders {
            photoshootFolders = folders
            savePhotoshootBookmarks()
        }
        if found != photoshoots {
            photoshoots = found
            MobileMirrorJob.shared.changed()
        }
        refreshCheckouts()
    }

    /// Alpha 45: links (with nil, unlinks) the photoshoot's Lightroom catalog in its photoshoot.json, then reads the
    /// records again. Nil when done, else one sentence.
    func linkLightroomCatalog(_ path: String?, of shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        let problem = PhotoshootRecord.linkLightroomCatalog(path, in: shoot.folder)
        reloadPhotoshoots()
        return problem
    }

    /// Alpha 58: sets (with nil, clears) the photoshoot's category and sub-group, then reads the records again.
    func setCategory(_ category: PhotoshootRecord.Category?, of shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        let problem = PhotoshootRecord.setCategory(category, in: shoot.folder)
        reloadPhotoshoots()
        return problem
    }

    /// Slice S8: sets (with nil, clears) the photoshoot's date, then reads the records again so the pages re-sort.
    func setShootDay(_ day: String?, of shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        let problem = PhotoshootRecord.setShootDay(day, in: shoot.folder)
        reloadPhotoshoots()
        return problem
    }

    /// Two photoshoot names are the same when they match ignoring case, after NFC normalisation and trimming.
    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Renames the photoshoot's record (never its folder), then reads the records again. Nil when done, else one sentence.
    /// LT-RENAME-UI: private, so no window or tool renames a record without its folders, finals and Photos record:
    /// every rename goes through `startRename` (the job writes the name itself, PhotoshootRecord.setName at S3).
    private func setName(_ name: String, of shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        guard !isArchived(shoot) else { return "An archived photoshoot can't be renamed. Unarchive it first." }
        if Self.nameKey(name) != Self.nameKey(shoot.record.name), nameTaken(name, except: shoot) {
            return "Another photoshoot is already called that, so the name was not changed."
        }
        let problem = PhotoshootRecord.setName(name, in: shoot.folder)
        reloadPhotoshoots()
        return problem
    }

    /// LT-PHOTOSHOOT-RENAME: another photoshoot has that name, or had it (one of its aliases).
    func nameTaken(_ name: String, except shoot: Photoshoot) -> Bool {
        let key = Self.nameKey(name)
        return allPhotoshoots.contains { $0.id != shoot.id && $0.record.names.contains { Self.nameKey($0) == key } }
    }

    /// Alpha 58: the categories a photoshoot can be given: its persona's list, then its own if that is not on it.
    func categories(for shoot: Photoshoot) -> [PersonaCategory] {
        var list = personas.persona(shoot.record.persona)?.categoryList ?? []
        if let own = shoot.record.category, !list.contains(where: { Tags.key($0.name) == Tags.key(own.name) }) { list.append(PersonaCategory(own.name)) }
        return list
    }

    /// Alpha 58: Home's Category menu: the lists of the personas whose photoshoots `filter` lets in (the one on screen
    /// first), then any category those photoshoots name that no list has, each name once.
    func homeCategories(_ filter: HomeFilter, onScreen: PersonaScope) -> [PersonaCategory] {
        let shoots = home(HomeFilter(persona: filter.persona), onScreen: onScreen).photoshoots
        var ids: [String] = []
        if case let .persona(id) = onScreen { ids.append(id) }
        ids += shoots.compactMap { personas.persona($0.record.persona)?.id }
        var seen = Set<String>()
        var list: [PersonaCategory] = []
        for category in ids.compactMap(personas.persona).flatMap(\.categoryList) + shoots.compactMap({ $0.record.category.map { PersonaCategory($0.name) } })
        where seen.insert(Tags.key(category.name)).inserted {
            list.append(category)
        }
        return list
    }

    /// Alpha 48: sets (with nil, resets to the default) the photoshoot's featured image, then reads the records again.
    func setFeatured(_ choice: FeaturedImage.Choice?, of shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        let problem = FeaturedImage.set(choice, in: shoot.folder)
        reloadPhotoshoots()
        return problem
    }

    /// Alpha 48: what Delete in a photoshoot's action bar would move: the checked originals, under Batch delete's rules.
    /// Review fix 3: the photoshoot's picks are read first when they have not been, so the question can warn of them.
    /// Review fixes 2.2 and 2.3: a write on its way lands first; if the picks are still not ready, they are read here
    /// and the plan is made from what was read; nil (Delete refused, `picksReadProblem` says why) when they can't be.
    /// Alpha 54 (review 2a): nil also when Delete's own read was overtaken (a newer read or a change in flight) and
    /// nothing marked the picks unreadable; `deleteProblem` then says Delete is waiting. Never planned from empty picks.
    func deletePlan(_ keys: Set<String>, of shoot: Photoshoot) async -> BatchDelete.Group? {
        var editing = picks(.editing, of: shoot)
        deleteProblems[shoot.id] = nil
        if places.notReady, !shoot.isDemo {
            deleteProblems[shoot.id] = SettingsWords.deleteRefused
            return nil
        }
        if !shoot.isDemo {
            let (folder, name) = (shoot.folder, shoot.record.name)
            let refused = await Task.detached(priority: .userInitiated) { OriginalsIndex.deleteRefusal(name: name, in: folder) }.value
            if let refused {
                deleteProblems[shoot.id] = refused.notice
                return nil
            }
        }
        if !shoot.isDemo {
            await picksWriteTail[shoot.id]?.value
            if !picksReady(shoot) { await reloadPicks(of: shoot) }
            if picksReady(shoot) {
                editing = picks(.editing, of: shoot)
            } else {
                // Review fix 3.5: guarded as any read, so it never lands over a newer one or a change in flight.
                let (id, folder, started) = (shoot.id, shoot.folder, picksChanges[shoot.id, default: 0])
                picksReads[id, default: 0] += 1
                let number = picksReads[id, default: 0]
                let read = await Task.detached(priority: .userInitiated, operation: { PhotoshootPicks.readChecked(in: folder) }).value
                if picksReads[id] == number, picksWritesPending[id, default: 0] == 0, picksChanges[id, default: 0] == started {
                    if let read { land(read, for: id) } else { unreadable(id) }
                }
                if picksReady(shoot) {
                    editing = picks(.editing, of: shoot)
                } else if let read {
                    editing = read.names(.editing)
                } else {
                    deleteProblems[shoot.id] = picksReadProblem(of: shoot) ?? Self.deleteWaitingNotice
                    return nil
                }
            }
        }
        return CheckedDelete.plan(keys, in: shoot, picks: editing, protected: BatchDelete.protectedRoots([shoot], places: places))
    }

    static let deleteWaitingNotice = "Delete is waiting for this photoshoot's picks to be read. Try again in a moment."
    /// Why the last `deletePlan` for the photoshoot offered nothing, for Delete's notice.
    func deleteProblem(of shoot: Photoshoot) -> String? { deleteProblems[shoot.id] }
    @ObservationIgnored private var deleteProblems: [Photoshoot.ID: String] = [:]

    /// Review fix 4: the last failed save of a pick or flag on this photoshoot, until dismissed.
    func picksProblem(of shoot: Photoshoot) -> String? { picksProblems[shoot.id] }
    func dismissPicksProblem(_ shoot: Photoshoot) { picksProblems[shoot.id] = nil }


    // MARK: Review fix 1: quitting waits for picks.json

    static let unsavedPicksNotice = "Some picks or flags were still being saved to picks.json when LightTable quit, so the last of them may not have been kept."

    /// A picks.json write on its way, or (review fix 2.4) a Batch Delete run moving files and clearing flags.
    var hasPendingPicksWrites: Bool { batchDeleteRunning || picksWritesPending.values.contains { $0 > 0 } }

    /// Waits until every photoshoot's writes, including any queued meanwhile, and any Batch Delete run have ended.
    func finishPicksWrites() async {
        while hasPendingPicksWrites {
            if let tail = picksWriteTail.first(where: { picksWritesPending[$0.key, default: 0] > 0 })?.value {
                await tail.value
            } else {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// For `applicationShouldTerminate` (quitting, and closing the last window): at once when nothing is being written,
    /// else later, once every write has ended or after `timeout` with a notice. `reply` then says to quit.
    func terminationReply(timeout: Duration = .seconds(30), reply: @escaping (_ quit: Bool, _ notice: String?) -> Void) -> NSApplication.TerminateReply {
        guard hasPendingPicksWrites else { return .terminateNow }
        var answered = false
        let answer = { (notice: String?) in
            guard !answered else { return }
            answered = true
            reply(true, notice)
        }
        Task { await self.finishPicksWrites(); answer(nil) }
        Task {
            try? await Task.sleep(for: timeout)
            // Review 2b (alpha 54): a run and picks writes both still on their way are said together.
            let picksPending = self.picksWritesPending.values.contains { $0 > 0 }
            answer(!self.batchDeleteRunning ? Self.unsavedPicksNotice
                   : picksPending ? Self.stoppedBatchDeleteAndPicksNotice(originals: self.batchDeleteOriginals)
                   : Self.stoppedBatchDeleteNotice(originals: self.batchDeleteOriginals))
        }
        return .terminateLater
    }

    /// Moves the confirmed checked originals to the Trash (`BatchDelete.run`), then reads the photoshoot's picks again.
    func runDelete(_ group: BatchDelete.Group, trash: @escaping (URL) throws -> Void = BatchDelete.trash) async -> BatchDelete.Outcome {
        await runBatchDelete([group], excluding: [], trash: trash)
    }

    /// The listed galleries a photoshoot's record names, in its order.
    func galleries(of shoot: Photoshoot) -> [Gallery] {
        shoot.record.galleries.compactMap { link in all.first { Self.same($0.folder, shoot.folder.appending(path: link.folder)) } }
    }

    func photoshoot(of gallery: Gallery) -> Photoshoot? {
        allPhotoshoots.first { shoot in shoot.record.galleries.contains { Self.same(shoot.folder.appending(path: $0.folder), gallery.folder) } }
    }

    func scope(of shoot: Photoshoot) -> PersonaScope { personas.scope(of: shoot.record.persona) }

    /// Whether any backup destination is set up: until one is, no backup fact is shown or offered as a filter.
    var offersBackupFilter: Bool { !places.backups.isEmpty }

    private func client(of shoot: Photoshoot) -> Client? {
        guard let id = shoot.record.client else { return nil }
        return allClients.first { $0.id == id } ?? galleries(of: shoot).lazy.compactMap(\.client).first { $0.id == id }
            ?? Client(id: id, name: id)
    }

    func summary(of shoot: Photoshoot) -> PhotoshootSummary {
        let persona = personas.persona(shoot.record.persona)
        return PhotoshootSummary(
            name: shoot.record.name.isEmpty ? shoot.folder.lastPathComponent : shoot.record.name,
            persona: persona.map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "Unassigned",
            kind: shoot.record.typeLabel,
            client: client(of: shoot)?.name,
            galleries: galleries(of: shoot).map { .init(id: $0.id, name: $0.name) },
            backup: shoot.record.backupFact(destinationsConfigured: offersBackupFilter))
    }

    func facts(of gallery: Gallery) -> GalleryFacts {
        var facts = gallery.facts
        facts.scope = scope(of: gallery)
        facts.backedUp = offersBackupFilter ? photoshoot(of: gallery)?.record.isBackedUp : nil
        return facts
    }

    /// A photoshoot passes the client, tag and search filters through its own name and client and its galleries' tags.
    func facts(of shoot: Photoshoot) -> GalleryFacts {
        let galleries = galleries(of: shoot)
        return GalleryFacts(name: summary(of: shoot).name, client: client(of: shoot), tags: Tags.cleaned(galleries.flatMap(\.tags)),
                            scope: scope(of: shoot), backedUp: offersBackupFilter ? shoot.record.isBackedUp : nil,
                            galleries: galleries.count, category: shoot.record.category?.name, subgroup: shoot.record.category?.subgroup,
                            aliases: shoot.record.aliases)
    }

    struct HomeItems {
        var photoshoots: [Photoshoot] = []
        var galleries: [Gallery] = []
        var isEmpty: Bool { photoshoots.isEmpty && galleries.isEmpty }
        var count: Int { photoshoots.count + galleries.count }
    }

    /// What Home shows for the filter, from the whole library: the persona filter decides whether it crosses personas.
    /// Alpha 60: an archived photoshoot, and every gallery of one, is left out.
    func home(_ filter: HomeFilter, onScreen: PersonaScope) -> HomeItems {
        HomeItems(photoshoots: allPhotoshoots.filter { !isArchived($0) && filter.passes(facts(of: $0), onScreen: onScreen) },
                  galleries: all.filter { gallery in
                      !(archived.isEmpty ? false : photoshoot(of: gallery).map(isArchived) ?? false) && filter.passes(facts(of: gallery), onScreen: onScreen)
                  })
    }

    /// Every fact Home's chips and menus count from, for the persona filter (and nothing else) of `filter`.
    func homeFacts(_ filter: HomeFilter, onScreen: PersonaScope) -> [GalleryFacts] {
        let pool = home(HomeFilter(persona: filter.persona), onScreen: onScreen)
        return pool.photoshoots.map(facts(of:)) + pool.galleries.map(facts(of:))
    }

    private func savePhotoshootBookmarks() {
        guard persist else { return }
        preferences?.set(Self.bookmarks(photoshootFolders, keeping: unresolvedPhotoshoots, previous: &savedBookmarkData), forKey: Self.photoshootBookmarksKey)
    }

    func remove(_ gallery: Gallery) {
        if gallery.isDemo { showDemo = false; return }
        galleries.removeAll { $0 == gallery }
        saveBookmarks()
    }

    private func saveBookmarks() {
        guard persist else { return }
        let listed = galleries.map(\.folder)
        let data = Self.bookmarks(listed + launchingGalleries.filter { !listed.contains($0) }, keeping: unresolvedGalleries,
                                  previous: &savedBookmarkData)
        preferences?.set(data, forKey: Self.bookmarksKey)
    }

    /// Alpha 47: a remembered folder that can't be found now (its drive unplugged, its volume offline) is kept as it
    /// was saved, never dropped, so it comes back when the folder does. Only forgetting it by hand removes it.
    @ObservationIgnored private var unresolvedGalleries: [Data] = []
    @ObservationIgnored private var unresolvedPhotoshoots: [Data] = []

    /// The bookmark each folder was read from, by path: used again when a new one can't be made (the folder went
    /// offline since it was read).
    @ObservationIgnored private var savedBookmarkData: [String: Data] = [:]

    /// A folder's key for its saved bookmark: its path as given, without `standardizedFileURL`, which rewrites
    /// /private/var as /var only while the folder exists, so an ejected folder would no longer find its key.
    static func bookmarkKey(_ url: URL) -> String { url.absoluteURL.path }

    static func resolveAll(_ saved: [Data]) -> (folders: [URL], unresolved: [Data], data: [String: Data]) {
        var folders: [URL] = [], unresolved: [Data] = [], known: [String: Data] = [:]
        for data in saved {
            if let url = resolve(data) {
                folders.append(url)
                known[bookmarkKey(url)] = data
            } else {
                unresolved.append(data)
            }
        }
        return (folders, unresolved, known)
    }

    /// What is saved: a bookmark for each folder known now (the one it was read from when no new one can be made),
    /// then every one that could not be found, as it was.
    /// Review fix: every bookmark made is kept in `previous`, so a folder added this session and ejected before the
    /// next save is saved with that bookmark, never dropped. A bookmark that could not be found and whose folder is
    /// listed again is saved once, as the folder's.
    static func bookmarks(_ folders: [URL], keeping unresolved: [Data], previous: inout [String: Data]) -> [Data] {
        var out: [Data] = []
        for folder in folders {
            let path = bookmarkKey(folder)
            if let made = try? folder.bookmarkData() { previous[path] = made }
            if let data = previous[path] { out.append(data) }
        }
        let listed = Set(folders.map(bookmarkKey))
        return out + unresolved.filter { recordedPath($0).map { !listed.contains($0) } ?? true }
    }

    /// The path a bookmark was made for, read from the bookmark itself (no folder needs to be there).
    static func recordedPath(_ data: Data) -> String? {
        URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path.map { bookmarkKey(URL(fileURLWithPath: $0)) }
    }

    /// Whether `url` is a folder remembered from an earlier launch that could not be found then.
    static func registeredOffline(_ url: URL, among unresolved: [Data]) -> Bool {
        let path = bookmarkKey(url)
        return unresolved.contains { recordedPath($0) == path }
    }

    func isRegisteredOffline(_ url: URL) -> Bool { Self.registeredOffline(url, among: unresolvedPhotoshoots + unresolvedGalleries) }

    // MARK: Alpha 56: registrations (forget, re-point, relocate originals)

    /// Every photoshoot and gallery LightTable lists, with where each is and whether it can be found now: listed,
    /// downloading from iCloud, offline (its drive isn't connected) or dead (can't be found).
    var registrations: [Registration] {
        var out: [Registration] = []
        let found = Set(photoshoots.map { Self.pathKey($0.folder) })
        let downloading = Set(downloadingPhotoshoots.map { Self.pathKey($0) })
        for folder in photoshootFolders {
            let path = Self.pathKey(folder)
            let state: Registration.State = found.contains(path) ? .listed : downloading.contains(path) ? .downloading : Registration.missingState(path)
            out.append(Registration(kind: .photoshoot, path: path, state: state))
        }
        out += unresolvedPhotoshoots.compactMap(Self.recordedPath).map { Self.pathKey(URL(fileURLWithPath: $0)) }.map { Registration(kind: .photoshoot, path: $0, state: Registration.missingState($0)) }
        for gallery in galleries {
            let path = Self.pathKey(gallery.folder)
            let state: Registration.State = JSONFile.isEvicted(gallery.sidecarURL) ? .downloading
                : PhotoshootPlan.isFolder(gallery.folder) ? .listed : Registration.missingState(path)
            out.append(Registration(kind: .gallery, path: path, state: state))
        }
        out += unresolvedGalleries.compactMap(Self.recordedPath).map { Self.pathKey(URL(fileURLWithPath: $0)) }.map { Registration(kind: .gallery, path: $0, state: Registration.missingState($0)) }
        return out
    }

    /// Registrations Home has no card or line for: photoshoots that can't be found now, and galleries whose bookmark
    /// could not be resolved at launch.
    var missingRegistrations: [Registration] {
        registrations.filter { r in
            (r.state == .offline || r.state == .dead) && !(r.kind == .gallery && galleries.contains { Self.same($0.folder, r.folder) })
        }
    }

    func registration(of shoot: Photoshoot) -> Registration? {
        registrations.first { $0.kind == .photoshoot && Self.same($0.folder, shoot.folder) }
    }

    func registration(of gallery: Gallery) -> Registration? {
        registrations.first { $0.kind == .gallery && Self.same($0.folder, gallery.folder) }
    }

    /// Whether this folder is a photoshoot listed now (in any state), for Add an Existing Photoshoot.
    func isListedPhotoshoot(_ folder: URL) -> Bool {
        registrations.contains { $0.kind == .photoshoot && Self.same($0.folder, folder) }
    }

    /// The registration asked about from a menu, for the window's sheet.
    enum RegistrationAction: Identifiable, Equatable {
        case forget(Registration)
        case repoint(Registration)
        case relocate(Photoshoot.ID)
        /// Alpha 60.
        case archive(Photoshoot.ID)

        var id: String {
            switch self {
            case let .forget(r): "forget:" + r.id
            case let .repoint(r): "repoint:" + r.id
            case let .relocate(id): "relocate:" + id.path
            case let .archive(id): "archive:" + id.path
            }
        }
    }

    var registrationAction: RegistrationAction?
    /// Combined pass D2: a change Artemis asked for, waiting for the user's answer in the window (ArtemisRequest.swift).
    var artemisRequest: ArtemisRequest?
    /// ASK-UX-b: the requests waiting behind it, first asked first (ArtemisRequest.swift).
    var artemisQueue: [ArtemisRequest] = []
    /// MULTI-b: Later closed the approvals list with requests still waiting; the top bar's Artemis (n) opens it again.
    var artemisLater = false
    /// MULTI-b: the approvals list's ticks, kept here so closing and reopening the list keeps the user's choices.
    var artemisApprovals = ArtemisApprovals()
    /// MULTI-b: a Do It (n) batch is running; Don't and a second batch wait for it (MULTI-c: Later does not).
    var artemisBatchRunning = false
    /// MULTI-c: the last Do It (n)'s rows and how each stands; the approvals list shows them while they run.
    var artemisRunner: ArtemisRunner?
    /// MULTI-c: a test's stand-in for running one row (refresh, Do It, wait for its work to end).
    @ObservationIgnored var artemisRunSeam: ((ArtemisRequest) async -> ArtemisRunner.End)?
    /// MULTI-c third review: the photoshoots whose originals copy a create or add Do It started, by request, so its row
    /// waits for those copies only.
    @ObservationIgnored var artemisCopiesStarted: [String: [Photoshoot.ID]] = [:]
    /// MULTI-b: the last batch's problems, one per ticked row not done; shown by whichever approvals list is up.
    var artemisBatchProblems: [String] = []
    /// The background refresh of the shown request, so a test can wait for it.
    @ObservationIgnored var artemisRefresh: Task<Void, Never>?
    /// Counts background refreshes, so an older one never writes over a newer plan.
    @ObservationIgnored var artemisRefreshGeneration = 0
    /// ASK-UX-d: how each request ended, by id, for get_request; in memory only, the newest `ArtemisRequest.outcomesKept`.
    @ObservationIgnored var artemisOutcomes: [String: ArtemisOutcome] = [:]
    @ObservationIgnored var artemisOutcomeOrder: [String] = []
    /// MCP-EDIT: each export_photos run under way, by its request id: how far it has got, for get_request.
    @ObservationIgnored var artemisExportProgress: [String: String] = [:]
    /// MCP-EDIT: a test's stand-in for the Export sheet's model (its runners) and for the Trash.
    @ObservationIgnored var artemisExportModelSeam: ((ExportAsk, PreferencesStore, @escaping ExportSheetModel.Delivered) -> ExportSheetModel)?
    /// MCP-EDIT: a finished export's summary, by request id, until its outcome is recorded.
    @ObservationIgnored var artemisExportNotes: [String: String] = [:]
    @ObservationIgnored var artemisTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// MCP-EDIT: a test's stand-in for the editor context the edits open photos with (the linked-in engine's in the app).
    @ObservationIgnored var artemisEditorContextSeam: ((Photoshoot) -> LoupeEditor.Context?)?
    /// MCP-DUP: the develop presets set_edit_settings may apply (the Presets panel's folder in the app).
    @ObservationIgnored var artemisEditPresets: () -> [EditPreset] = { EditPresetFolder.list().presets }
    /// FINAL-META: the captions set_final_metadata saves through (the app's own, whose search cache the window reads);
    /// a test gives its own, and may count the analysis.json writes.
    @ObservationIgnored var artemisCaptions: @MainActor () -> FinalsCaptions = { FinalsCaptions.shared }
    @ObservationIgnored var artemisAnalysisUpdate: (URL, (inout ShootAnalysis) -> Void) throws -> ShootAnalysis = { try ShootAnalysis.update($0, change: $1) }
    /// TOOLS2: what Do It on "Turn Public Mode off?" does; a test gives its own, so no setting of this Mac's changes.
    @ObservationIgnored var artemisPublicModeOff: @MainActor () -> Void = { UISettings.shared.publicMode = false }
    /// MCP-LRPRESET: a test's stand-in for the engine and the Presets folder the Lightroom import uses.
    @ObservationIgnored var artemisPresetSeam: (() -> (bridge: EditCLIBridge, folder: URL))?
    func artemisPresetPlace() -> (bridge: EditCLIBridge, folder: URL) {
        artemisPresetSeam?() ?? (EditCLIBridge(cli: places.lightCraft.cli, runner: LightCraft.runner), EditPresetFolder.app.folder)
    }
    /// When the user last said Don't to one, so Artemis waits a minute before asking again (as for Send to PhotoBomb).
    @ObservationIgnored var artemisDeclinedAt: Date?
    /// The gallery edit grants the user has given Artemis, each gallery's until when on the monotonic clock (which keeps
    /// counting while the Mac sleeps); in memory only, so lost at quit.
    @ObservationIgnored var artemisGalleryEdits: [Gallery.ID: ContinuousClock.Instant] = [:]

    /// An ingest, a backup (running or waiting its turn), a Resume, a Clean Up or a Copy Originals to RAW Workbench on
    /// this photoshoot, or a checkout to the Local RAW Workbench (LOCAL-WB).
    func photoshootBusy(_ folder: URL) -> Bool {
        migrating.contains(folder.standardizedFileURL) || checkouts[folder.standardizedFileURL]?.state == .out || photoshootJobsRunning(folder)
            || renaming(folder)
    }

    /// photoshootBusy less Copy Originals to RAW Workbench, for the migration's own check once it has claimed the photoshoot.
    func photoshootJobsRunning(_ folder: URL) -> Bool {
        let key = folder.standardizedFileURL
        // Alpha 66: a finished BackupJob stays in backupJobs (for its last result), so only a running one is busy.
        return ingestJobs[key]?.running == true || cleanupJobs[key]?.active == true || resumingShoots.contains(key) || vaultProgress[key] != nil
            || backupJobs.values.contains { $0.shoot.id == key && $0.running } || alternateBackupRunning(for: key)
            || backupQueue.values.contains { $0.contains { $0.0 == key } }
    }

    /// Forgets the listing only (folder registration and bookmark). Nil when done, else why not.
    @discardableResult
    func forget(_ r: Registration) -> String? {
        guard registrations.contains(where: { $0.kind == r.kind && $0.path == r.path }) else { return RegistrationWords.notListed }
        switch r.kind {
        case .photoshoot:
            if photoshootBusy(r.folder) { return RegistrationWords.busy(r.name) }
            photoshootFolders.removeAll { Self.same($0, r.folder) }
            unresolvedPhotoshoots.removeAll { Self.recordedPath($0).map { Self.pathKey(URL(fileURLWithPath: $0)) } == r.path }
            downloadingPhotoshoots.removeAll { Self.same($0, r.folder) }
            photoshoots.removeAll { Self.same($0.folder, r.folder) }
            forgottenPhotoshoots.insert(Self.pathKey(r.folder))
            savePhotoshootBookmarks()
            // ST1 Q5: its records stay in the store; their copies in its iCloud folder are taken away.
            if persist, (try? RecordStore.current?.setForgotten(r.folder, on: RecordStore.dayStamp.string(from: .now))) != nil {
                RecordMirror.current?.forgotten()
            }
        case .gallery:
            // Review: never while it is being published; a change waiting on the save delay is saved first.
            if PublishJob.publishing.contains(where: { $0.galleryFolder.map { Self.same($0, r.folder) } ?? false }) {
                return "\(RegistrationWords.quoted(r.name)) is being published now, so it was not forgotten. Try again once that is done."
            }
            galleries.first { Self.same($0.folder, r.folder) }?.flush()
            galleries.removeAll { Self.same($0.folder, r.folder) }
            unresolvedGalleries.removeAll { Self.recordedPath($0).map { Self.pathKey(URL(fileURLWithPath: $0)) } == r.path }
            galleriesListed()
            saveBookmarks()
        }
        return nil
    }

    /// The id the record at a registration had when last read here, or nil when it was never read since alpha 56.
    func expectedID(of r: Registration) -> String? {
        switch r.kind {
        case .photoshoot:
            if let shoot = photoshoots.first(where: { Self.same($0.folder, r.folder) }) { return shoot.record.id }
        case .gallery:
            if let id = galleries.first(where: { Self.same($0.folder, r.folder) })?.galleryID { return id }
        }
        return knownIDs[r.path]
    }

    /// Re-point's check, off the main thread; nothing is changed.
    func repointCheck(_ r: Registration, to folder: URL) async -> RepointCheck {
        let expected = expectedID(of: r)
        let listed = Set(registrations.filter { !($0.kind == r.kind && $0.path == r.path) }.map { Self.pathKey($0.folder) })
        let ids: Set<String> = switch r.kind {
        case .photoshoot: Set(photoshoots.filter { !Self.same($0.folder, r.folder) }.map(\.record.id))
        case .gallery: Set(galleries.filter { !Self.same($0.folder, r.folder) }.compactMap(\.galleryID))
        }
        return await Task.detached(priority: .userInitiated) { Repoint.check(r, expectedID: expected, newFolder: folder, listed: listed, listedIDs: ids) }.value
    }

    /// Points the registration at the checked folder: only the listing and its bookmark change. Nil when done, else
    /// one sentence.
    /// `forRename`: the rename's own re-point (F5), which runs while its job makes the photoshoot busy.
    @discardableResult
    func repoint(_ check: RepointCheck, forRename: Bool = false) -> String? {
        let r = check.registration
        guard check.canApply else { return check.problem ?? RegistrationWords.notListed }
        guard registrations.contains(where: { $0.kind == r.kind && $0.path == r.path }) else { return RegistrationWords.notListed }
        let new = check.newFolder
        // Review: the record is read again (on the main thread; one small file) so a folder changed since the check is
        // never listed.
        let now: String? = switch r.kind {
        case .photoshoot: PhotoshootRecord.read(new.appending(path: PhotoshootRecord.fileName))?.id
        case .gallery: Gallery.readSidecarChecked(new).sidecar.flatMap(Gallery.id(in:))
        }
        guard now != nil, now == check.foundID else { return RepointCheck.changedSinceCheck }
        switch r.kind {
        case .photoshoot:
            if !forRename, photoshootBusy(r.folder) { return RegistrationWords.busy(r.name) }
            let at = photoshootFolders.firstIndex { Self.same($0, r.folder) }
            photoshootFolders.removeAll { Self.same($0, r.folder) }
            unresolvedPhotoshoots.removeAll { Self.recordedPath($0).map { Self.pathKey(URL(fileURLWithPath: $0)) } == r.path }
            downloadingPhotoshoots.removeAll { Self.same($0, r.folder) }
            if !photoshootFolders.contains(where: { Self.same($0, new) }) { photoshootFolders.insert(new, at: min(at ?? photoshootFolders.count, photoshootFolders.count)) }
            forgottenPhotoshoots.remove(Self.pathKey(new))
            // ST1: the store follows the photoshoot to its new folder.
            if persist, let store = RecordStore.current, let entry = store.entry(forFolder: r.folder) { try? store.addPath(new, to: entry) }
            takeBackRecords(new)
            savePhotoshootBookmarks()
            reloadPhotoshoots()
        case .gallery:
            relistGallery(from: r.folder, path: r.path, to: new, id: check.foundID)
            reloadPhotoshoots()
        }
        return nil
    }

    /// Points a gallery's listing (its bookmark, persona and Keychain owner) at the folder it is in now.
    private func relistGallery(from old: URL, path: String, to new: URL, id: String?) {
        let at = galleries.firstIndex { Self.same($0.folder, old) }
        galleries.removeAll { Self.same($0.folder, old) }
        unresolvedGalleries.removeAll { Self.recordedPath($0).map { Self.pathKey(URL(fileURLWithPath: $0)) } == path }
        if let id { CredentialStore.shared.transferOwner(id: id, from: old, to: new) }
        let read = Gallery.readSidecarChecked(new)
        let gallery = Gallery(folder: new, sidecar: .some(read.sidecar), unreadable: read.unreadable)
        if let assigned = places.galleryPersona[path] {
            places.galleryPersona[path] = nil
            places.galleryPersona[Self.pathKey(new)] = assigned
        }
        galleries.insert(gallery, at: min(at ?? galleries.count, galleries.count))
        galleriesListed()
        saveBookmarks()
    }

    /// FV2: Start V2 (FinalsVersions.swift), after its one confirmation. The galleries that were the Finals folder follow
    /// it to V1 Finals. Always one sentence: what was done, or why nothing was.
    func startFinalsV2(_ shoot: Photoshoot, probe: VolumeProbe = .live) -> String {
        let shoot = photoshoot(shoot.id) ?? shoot
        if photoshootBusy(shoot.folder) || cleanupActive(for: shoot) || exportRequest != nil || batchDeleteRunning { return FinalsVersionWords.busy }
        let plan: StartV2.Plan
        switch StartV2.check(shoot, probe: probe) {
        case let .failure(refusal): return refusal.words
        case let .success(checked): plan = checked
        }
        let moving = galleries.filter { gallery in
            let at = Self.pathKey(gallery.folder), finals = Self.pathKey(plan.finals)
            return at == finals || at.hasPrefix(finals + "/")
        }
        if let problem = StartV2.apply(plan) {
            reloadPhotoshoots()
            return problem
        }
        for gallery in moving {
            let inside = String(Self.pathKey(gallery.folder).dropFirst(Self.pathKey(plan.finals).count))
            relistGallery(from: gallery.folder, path: Self.pathKey(gallery.folder), to: URL(fileURLWithPath: plan.v1.path + inside, isDirectory: true),
                          id: gallery.galleryID)
        }
        reloadPhotoshoots()
        return FinalsVersionWords.done
    }

    /// Relocate Originals' check, off the main thread; nothing is changed.
    func relocateCheck(_ shoot: Photoshoot, to folder: URL) async -> RelocateCheck {
        let shoot = photoshoot(shoot.id) ?? shoot
        let (roots, probe) = (originalsWorkbenchRoots, originalsProbe)
        return await Task.detached(priority: .userInitiated) {
            RelocateOriginals.check(shoot, newFolder: folder) { OriginalsSource.kind($0, workbenchRoots: roots, probe: probe) }
        }.value
    }

    /// Changes the photoshoot's originals location to the checked folder (photoshoot.json only). Nil when done.
    @discardableResult
    func relocateOriginals(_ check: RelocateCheck, of shoot: Photoshoot) -> String? {
        let shoot = photoshoot(shoot.id) ?? shoot
        if let refusal = RelocateOriginals.refusal(shoot) { return refusal }
        if photoshootBusy(shoot.folder) || cleanupActive(for: shoot) || workingCopyBusy(shoot) || batchDeleteRunning {
            return RegistrationWords.busy(summary(of: shoot).name)
        }
        let problem = RelocateOriginals.apply(check, to: shoot)
        reloadPhotoshoots()
        return problem
    }

    /// Ids last read at each registered folder, by path (preferences, `registrationIDs`), so a folder that can't be
    /// found later can still be checked by Re-point.
    @ObservationIgnored private var knownIDs: [String: String] = [:]
    private static let knownIDsKey = "registrationIDs"

    private func rememberIDs(_ pairs: [(path: String, id: String)]) {
        var ids = knownIDs
        for (path, id) in pairs where !id.isEmpty { ids[path] = id }
        guard ids != knownIDs else { return }
        knownIDs = ids
        if persist { preferences?.set(ids, forKey: Self.knownIDsKey) }
    }

    /// After the galleries listed change: every id is remembered. Review: which of two folders with the same id owns its
    /// PINs and links is the Keychain entry's own record (`CredentialStore.resolve`), never the listing order.
    private func galleriesListed() {
        rememberIDs(galleries.compactMap { g in g.galleryID.map { (Self.pathKey(g.folder), $0) } })
    }

    private static func resolve(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
    }

    // MARK: Alpha 60: Archive

    /// What archive.json beside personas.json hides, as last read; kept as it was while the file can't be read.
    private(set) var archived: [ArchivedPhotoshoot] = []
    private(set) var archiveProblem: String?

    private func land(_ read: PhotoshootArchive.Read) {
        if read.problem == nil || !read.entries.isEmpty, read.entries != archived { archived = read.entries }
        if read.problem != archiveProblem { archiveProblem = read.problem }
    }

    /// Off the main thread, with every refresh (after personas.json, whose folder it shares).
    func reloadArchive() async {
        let folder = personas.folder
        land(await Task.detached(priority: .userInitiated) { PhotoshootArchive.read(in: folder) }.value)
    }

    // MARK: LIC1a: licences.json beside personas.json

    /// licences.json as last read; what could be read is kept while the file can't be.
    private(set) var licences = LicenceFile.Contents()

    func reloadLicences() async {
        let folder = personas.folder
        var read = await Task.detached(priority: .userInitiated) { LicenceFile.read(in: folder) }.value
        if read.problem != nil, read.photos.isEmpty, read.buyers.isEmpty {
            (read.photos, read.buyers) = (licences.photos, licences.buyers)
        }
        if read != licences { licences = read }
    }

    /// One change to licences.json, off the main thread. Nil when done (or nothing to change), else one sentence.
    /// EX1: with `exclusivity` (the photo's channel records, the channel list and customer names), a saved licence is
    /// checked against the photo's other records and licences, from memory first and from the file inside the write.
    func changeLicences(_ change: LicenceFile.Change, exclusivity: Exclusivity.Photo? = nil, now: Date = .now) async -> String? {
        if personas.paused { return SettingsLocation.paused }
        var refuse: (@Sendable ([Licence]) -> String?)?
        if case let .save(licence, photo) = change, let exclusivity {
            let check = { @Sendable (held: [Licence]) -> String? in
                var context = exclusivity
                context.licensed.licences = held
                return Exclusivity.blocker(for: .licence(licence), in: context, now: now)
            }
            if let reason = check(licences.licences(for: photo)) { return reason }
            refuse = check
        }
        // LNK6: linking checks each licence the final brings against the original's group, in memory and in the write.
        if case let .link(from, to) = change, let exclusivity {
            let moving = licences.licences(for: from)
            let check = { @Sendable (held: [Licence]) -> String? in
                var context = exclusivity
                context.licensed.licences = held
                for licence in moving {
                    if let reason = Exclusivity.blocker(for: .licence(licence), in: context, now: now) { return reason }
                    context.licensed.licences.append(licence)
                }
                return nil
            }
            if let reason = check(licences.licences(for: to)) { return reason }
            refuse = check
        }
        let settings = personas.folder
        let problem = await Task.detached(priority: .userInitiated) { () -> String? in
            do { try LicenceFile.apply(change, in: settings, refuse: refuse) } catch let refused as WebshopRefused {
                return refused.reason
            } catch { return LicenceWords.couldNot(error) }
            return nil
        }.value
        await reloadLicences()
        return problem
    }

    // MARK: EDN1b: editions.json beside licences.json

    /// editions.json as last read; what could be read is kept while the file can't be.
    private(set) var editions = EditionFile.Contents()

    func reloadEditions() async {
        let folder = personas.folder
        var read = await Task.detached(priority: .userInitiated) { EditionFile.read(in: folder) }.value
        if read.problem != nil, read.editions.isEmpty { read.editions = editions.editions }
        if read != editions { editions = read }
    }

    /// One change to editions.json, off the main thread. Nil when done (or nothing to change), else one sentence.
    func changeEditions(_ change: EditionFile.Change, now: Date = .now) async -> String? {
        if personas.paused { return SettingsLocation.paused }
        let settings = personas.folder
        let problem = await Task.detached(priority: .userInitiated) { () -> String? in
            do { try EditionFile.apply(change, in: settings, now: now) } catch let refused as WebshopRefused {
                return refused.reason
            } catch { return EditionWords.couldNot(error) }
            return nil
        }.value
        await reloadEditions()
        return problem
    }

    /// EDN1c: the one-time import of picks.json `sold` counts, one change per final's image (`photos`: each final's
    /// image by its key; a final not known yet is left for later). picks.json is only read. One sentence back.
    func importLegacySold(_ items: [EditionImport.Item], photos: [String: LicencePhoto], now: Date = .now) async -> String {
        let before = editions
        var problems: [String] = []
        for item in items {
            guard let photo = photos[item.key] else { continue }
            if let problem = await changeEditions(.importSold(item.counts, photo: photo, date: LicenceFile.day(now)), now: now) {
                problems.append(problem)
            }
        }
        let added = editions.editions.values.reduce(0) { $0 + $1.prints.count } - before.editions.values.reduce(0) { $0 + $1.prints.count }
        return problems.first ?? EditionWords.imported(max(0, added))
    }

    func isArchived(_ shoot: Photoshoot) -> Bool {
        !archived.isEmpty && archived.contains { $0.folder == Self.pathKey(shoot.folder) }
    }

    /// Home's list of archived photoshoots, under the persona filter: the photoshoot's own persona when it is read,
    /// else the one its archive record names.
    func archivedShown(_ filter: HomeFilter, onScreen: PersonaScope) -> [ArchivedPhotoshoot] {
        archived.filter { entry in
            let shoot = photoshoots.first { Self.pathKey($0.folder) == entry.folder }
            let scope = shoot.map(scope(of:)) ?? personas.scope(of: entry.persona)
            return filter.passesPersona(GalleryFacts(name: entry.name, client: nil, tags: [], scope: scope), onScreen: onScreen)
        }
    }

    /// Hides the photoshoot: one entry added to archive.json (with a copy of its photoshoot.json and its client's
    /// details); nothing else anywhere is written. Nil when done, else one sentence.
    func archive(_ shoot: Photoshoot, now: Date = .now) async -> String? {
        if shoot.isDemo { return "Not for the example photoshoot." }
        if isArchived(shoot) { return ArchiveWords.already }
        let name = summary(of: shoot).name
        if photoshootBusy(shoot.folder) { return RegistrationWords.busy(name) }
        if personas.paused { return SettingsLocation.paused }
        var entry: [String: Any] = ["folder": Self.pathKey(shoot.folder), "id": shoot.record.id, "name": name, "persona": shoot.record.persona,
                                    "archived": PhotoshootArchive.dates.string(from: now), "online": ["archived": true]]
        let known = client(of: shoot)
        let named: [String: String]? = known.map { ["id": $0.id, "name": $0.name, "email": $0.email, "notes": $0.notes].filter { !$0.value.isEmpty } }
        let (folder, clientFolder, settings, fallback) = (shoot.folder, known?.folder, personas.folder, shoot.record.json)
        let problem = await Task.detached(priority: .userInitiated) { () -> String? in
            var entry = entry
            entry["record"] = JSONFile.read(RecordStore.url(PhotoshootRecord.fileName, in: folder)) ?? fallback
            if let named { entry["client"] = clientFolder.flatMap { JSONFile.read(ClientStore.recordURL(in: $0)) } ?? named }
            do { try PhotoshootArchive.add(entry, in: settings) } catch { return ArchiveWords.couldNot("archived", error) }
            return nil
        }.value
        await reloadArchive()
        return problem
    }

    /// Shows the photoshoot again: its entry is taken off archive.json. Nil when done, else one sentence.
    func unarchive(path: String) async -> String? {
        guard archived.contains(where: { $0.folder == path }) else { return ArchiveWords.notArchived }
        if personas.paused { return SettingsLocation.paused }
        let settings = personas.folder
        let problem = await Task.detached(priority: .userInitiated) { () -> String? in
            do { try PhotoshootArchive.remove(folder: path, in: settings) } catch { return ArchiveWords.couldNot("unarchived", error) }
            return nil
        }.value
        await reloadArchive()
        return problem
    }

    /// Alpha 60 (alpha 57's known item): the gallery's photos whose content flags can't be known, so never to be taken
    /// as safe for work: every photo when the gallery is not a photoshoot's Finals or its picks.json can't be read;
    /// else those outside the Finals folder and, once a flagged name is no longer in the gallery (renamed or moved
    /// since it was flagged), every photo with no flags.
    func unknownContent(of gallery: Gallery) -> Set<Photo.ID> {
        let every = Set(gallery.photos.map(\.id))
        guard let shoot = photoshoot(of: gallery), !shoot.record.finalsPath.isEmpty, let picks = currentPicks(of: shoot) else { return every }
        let finals = finalsFolder(of: shoot, holding: gallery)
        let inside = Self.pathKey(finals) + "/"
        let own = picks.content[.finals] ?? [:]
        let flags = finalsContent(picks, of: shoot)
        let keys = gallery.photos.map { ($0.id, Originals.key($0.url, in: finals), Self.pathKey($0.url).hasPrefix(inside)) }
        let stale = !Set(own.keys).isSubset(of: Set(keys.map(\.1)))
        return Set(keys.filter { !$0.2 || (stale && flags[$0.1] == nil) }.map(\.0))
    }
}
