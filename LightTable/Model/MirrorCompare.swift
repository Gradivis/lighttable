//
//  MirrorCompare.swift
//  LightTable
//
//  LOCAL-WB-MCP and the backup plan: read-only reports of what the two newest-wins copies
//  would do, before the user is asked to let them run. compare_workbench holds the Local RAW Workbench card's copy of a
//  checked-out photoshoot against the master (what sync_back would copy, replace or keep), and plan_backup holds the
//  photoshoot against its folder on the Photography Vault (what back_up_now would copy, replace or keep). Both judge a
//  file by size and modification time only, in VaultMirror.place's own terms; nothing is hashed, made, moved or written.
//

import Foundation
import LightTableKit

enum MirrorCompare {
    /// How a file here stands against its copy there.
    enum Status: String, CaseIterable, Sendable {
        /// Only here: copied across.
        case new
        /// Newer here by modification time: replaces the copy there, which is kept in Previous Edits.
        case newer
        /// The copy there is newer: kept.
        case newerThere
        /// Empty here while the copy there is not: kept.
        case emptyHere
        /// The same size and modification time: left alone.
        case same
        /// Only there: left alone (nothing is ever deleted).
        case onlyThere
    }

    struct Row: Sendable, Equatable {
        let path: String
        let status: Status
        let here: PathStamp?
        let there: PathStamp?

        /// Newer by time but the same size: the copy hashes both first and leaves them be when the bytes agree.
        var mayBeUnchanged: Bool { status == .newer && here?.size == there?.size }
    }

    /// As VaultMirror.place decides, from the two stamps alone (nothing is read).
    static func status(here: PathStamp?, there: PathStamp?) -> Status? {
        switch (here, there) {
        case (nil, nil): nil
        case (nil, _?): .onlyThere
        case (_?, nil): .new
        case let (h?, t?):
            if VaultCopy.same(h, t) { .same }
            else if h.size == 0, t.size > 0 { .emptyHere }
            else if h.mtime > t.mtime { .newer }
            else { .newerThere }
        }
    }

    /// Each path (inside both folders) with its status, in the order given; a path on neither side is left out.
    static func rows(_ paths: [String], here: URL, there: URL) -> [Row] {
        paths.compactMap { rel in
            let h = OriginalPath.safe(rel, in: here).flatMap(Cleanup.stamp), t = OriginalPath.safe(rel, in: there).flatMap(Cleanup.stamp)
            return status(here: h, there: t).map { Row(path: rel, status: $0, here: h, there: t) }
        }
    }
}

// MARK: The Local RAW Workbench against the master

struct WorkbenchComparison: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        /// In originals.json.
        case original
        /// XMP, ACR, a `.bak` of one, a Super Denoise file.
        case sidecar
        /// Anything else in the folder: exports, finals, a catalog.
        case other
    }

    struct Entry: Sendable, Equatable {
        let row: MirrorCompare.Row
        let kind: Kind
    }

    let state: ShootCheckout.State
    let master: URL
    let local: URL
    var entries: [Entry] = []
    var unreadable: [String] = []

    static func kind(_ rel: String, originals: Set<String>) -> Kind {
        if originals.contains(rel) { return .original }
        let lower = rel.lowercased()
        if ["xmp", "acr", "bak"].contains(URL(fileURLWithPath: lower).pathExtension) || lower.contains(".superdenoise.") { return .sidecar }
        return .other
    }
}

enum WorkbenchCompareWords {
    static let notCheckedOut = "It has not been checked out to the \(LocalWorkbench.name), or its local copy was removed, so there is nothing to compare."
    static let masterAway = "The \(RawWorkbench.name) is not plugged in, so the two copies can't be compared. Plug it in and ask again."
    static let noCard = "The \(LocalWorkbench.name) card is not inserted, so the two copies can't be compared. Insert it and ask again."
}

extension Library {
    /// LOCAL-WB-MCP: every file of a checked-out (or synced back, local copy not yet removed) photoshoot on the card
    /// against the master, by size and modification time. Read only; refused while either drive is away.
    func workbenchCompare(_ shoot: Photoshoot) async throws -> WorkbenchComparison {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more, so nothing was compared.") }
        guard let c = checkouts[shoot.id], c.state != .removed else { throw ToolError(WorkbenchCompareWords.notCheckedOut) }
        guard masterPresent(c.master), PhotoshootPlan.isFolder(c.master) else { throw ToolError(WorkbenchCompareWords.masterAway) }
        guard localWorkbenchInserted, PhotoshootPlan.isFolder(c.local) else { throw ToolError(WorkbenchCompareWords.noCard) }
        let originals = Set(OriginalsIndex.read(in: shoot.folder).values.filter { $0.removed == nil }.map(\.path))
        let (master, local) = (c.master, c.local)
        var out = WorkbenchComparison(state: c.state, master: master, local: local)
        let listed = await Task.detached(priority: .userInitiated) { () -> (rows: [MirrorCompare.Row], failed: [String]) in
            let card = LocalWorkbench.files(in: local), there = LocalWorkbench.files(in: master)
            let paths = Array(Set(card.files).union(there.files)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return (MirrorCompare.rows(paths, here: local, there: master), card.failed + there.failed)
        }.value
        out.entries = listed.rows.map { .init(row: $0, kind: WorkbenchComparison.kind($0.path, originals: originals)) }
        out.unreadable = listed.failed
        return out
    }
}

// MARK: A backup to the Photography Vault, before it runs

struct BackupPlan: Sendable {
    let vaultShoot: URL
    /// Originals (and recorded videos) not verified on the Vault yet: Backup.run copies and checks each.
    var originals: [OriginalEntry] = []
    var originalsVerified = 0
    var videos: [OriginalEntry] = []
    var videosVerified = 0
    /// The rest of the photoshoot, as VaultMirror lists it, against the Vault's copy.
    var folder: [MirrorCompare.Row] = []
    /// Newer files whose earlier copy already in Previous Edits would give way to the one replaced now (the decision:
    /// one earlier edit kept per file).
    var earlierEditsReplaced: [String] = []
    var waiting: [String] = []
    var failed: [String] = []
    var freeBytes: Int64?
    var noOriginals = false

    var originalsBytes: Int64 { (originals + videos).reduce(0) { $0 + $1.size } }
    var folderBytes: Int64 { folder.filter { $0.status == .new || $0.status == .newer }.reduce(0) { $0 + ($1.here?.size ?? 0) } }
    var bytes: Int64 { originalsBytes + folderBytes }
    var fits: Bool? { freeBytes.map { bytes <= $0 - Ingest.reserve } }
}

extension Library {
    /// What Back Up Now to the Photography Vault would copy now, refused exactly as back_up_now is (the Vault away, not
    /// the recorded drive, a backup or ingest running, checked out...). Read only: not even the Vault's drive is recorded.
    func backupPlan(_ shoot: Photoshoot) async throws -> BackupPlan {
        let shoot = photoshoot(shoot.id) ?? shoot
        _ = try artemisBackupCheck(shoot, destination: PhotographyVault.destinationID, recording: false)
        guard let vault = places.backups.first(where: { $0.id == PhotographyVault.destinationID }) else { throw ToolError(BackupWords.noDestination) }
        let noOriginals = Backup.noOriginals(shoot)
        let index: [String: OriginalEntry]
        if noOriginals { index = [:] } else {
            guard let read = OriginalsIndex.readChecked(in: shoot.folder) else { throw ToolError(OriginalsIndex.notReady("nothing was planned")) }
            index = read
        }
        // REEL-1: with the reels that have no row yet, which the backup gives one as it copies them.
        let videos = (VideosIndex.readChecked(in: shoot.folder) ?? [:]).merging(VideosIndex.unlistedReels(in: shoot.folder).map { ($0.path, $0) }) { row, _ in row }
        let recorded = BackupIndex.read(in: shoot.folder).destinations[vault.id]
        let persona = personas.persona(shoot.record.persona).map(PhotoshootPlan.personaFolderName) ?? shoot.record.persona
        let clientFolder = knownClient(of: shoot).map(PhotoshootPlan.clientFolderName)
        let seams = artemisBackupSeams
        let planned = await Task.detached(priority: .userInitiated) { () -> (plan: BackupPlan?, problem: String?) in
            let target = Backup.target(for: shoot, destination: vault, personaFolder: persona, clientFolder: clientFolder, seams: seams)
            if let problem = target.problem { return (nil, problem) }
            let vaultShoot = target.originals.deletingLastPathComponent()
            let samePlace = recorded.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path == target.originals.standardizedFileURL.path } ?? false
            func pending(_ entries: [String: OriginalEntry], _ rows: [String: BackupIndex.Row]?, under folder: URL) -> (going: [OriginalEntry], verified: Int) {
                let live = entries.values.filter { $0.removed == nil }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                let going = live.filter { e in
                    !(samePlace && rows?[e.path]?.state == .verified && rows?[e.path]?.sha256 == e.sha256 && PhotoshootVerify.isThere(e.path, size: e.size, under: folder))
                }
                return (going, live.count - going.count)
            }
            var out = BackupPlan(vaultShoot: vaultShoot, noOriginals: noOriginals)
            (out.originals, out.originalsVerified) = pending(index, recorded?.rows, under: target.originals)
            (out.videos, out.videosVerified) = pending(videos, recorded?.videos?.rows, under: vaultShoot.appending(path: VideosFolder.folderName, directoryHint: .isDirectory))
            let listed = VaultMirror.items(shoot.record, shootFolder: shoot.folder, vaultShoot: vaultShoot, lightroomRunning: seams.lightroomRunning())
            out.folder = listed.items.compactMap { item in
                let h = Cleanup.stamp(item.source), t = OriginalPath.safe(item.label, in: vaultShoot).flatMap(Cleanup.stamp)
                return MirrorCompare.status(here: h, there: t).map { MirrorCompare.Row(path: item.label, status: $0, here: h, there: t) }
            }
            out.earlierEditsReplaced = out.folder.filter { $0.status == .newer }.map(\.path).filter { rel in
                OriginalPath.safe(VaultMirror.previousFolderName + "/" + rel, in: vaultShoot).flatMap(Cleanup.stamp) != nil
            }
            (out.waiting, out.failed) = (listed.waiting, listed.failed)
            out.freeBytes = vault.root.flatMap { seams.copy.freeSpace($0.url) }
            return (out, nil)
        }.value
        guard let plan = planned.plan else { throw ToolError(planned.problem ?? "Where this photoshoot is kept on the \(PhotographyVault.name) could not be worked out.") }
        return plan
    }
}
