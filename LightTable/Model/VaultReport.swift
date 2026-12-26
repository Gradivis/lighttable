//
//  VaultReport.swift
//  LightTable
//
//  BATCH6: the Vault page, read only. For one photoshoot it answers four things from records
//  LightTable already keeps, and runs nothing: (1) whether its originals are backed up, how many full copies there are
//  and where (backups.json, per destination: Backup.counts); (2) whether its finals were sent to the Photography Vault
//  and when (photoshoot.json's completedAt, which Send Finals to Vault sets; Update Vault Copy keeps that date);
//  (3) whether the sidecars, finals and Lightroom catalog on the Vault match this Mac's (VaultCopy.changedLabels, by
//  size and time, only while the Vault is connected); (4) the out-of-date files from the existing checks: the finals
//  Update finals would make again (FinalsSync.staleKeys) and the files Update Vault Copy would copy (3). The Vault is
//  never mounted or written: offline, the page shows the last records with no comparison.
//

import Foundation

enum VaultPageWords {
    static let title = "Vault"
    static let overviewHelp = "Every photoshoot's backups, sends to the Photography Vault and out-of-date files, those needing attention first. Read only."
    static let stageHelp = "Whether the originals are backed up and where, whether the finals were sent to the Photography Vault, and what is out of date there. Read only"
    static let originalsHeading = "Originals backed up"
    static let finalsHeading = "Finals sent"
    static let syncHeading = "Sidecars and finals on the Vault"
    static let outOfDateHeading = "Out of date"
    static let readOnly = "This page only reports. Back Up Now and Send Finals to Vault are in the photoshoot's header."
    static let checking = "Checking…"
    static let vaultOffline = "Photography Vault offline: showing the last records. Nothing was compared."
    static let noVault = "No Photography Vault is set up (Settings › Photoshoots)."
    static let noPhotoshoots = "No photoshoots for this persona yet."
    static let notRecorded = "Not recorded"
    static let nothingOutOfDate = "Nothing out of date that LightTable can see."

    static func catalogUnit(files n: Int) -> String { "Lightroom catalog (\(files(n)) not on the Vault or changed since)" }
    static func files(_ n: Int) -> String { "\(n.formatted()) \(n == 1 ? "file" : "files")" }
    static func copies(_ n: Int) -> String { n == 1 ? "1 full copy" : "\(n.formatted()) full copies" }
    static func date(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }
}

/// 207-B: the Vault page's two header buttons, words as he gave them.
enum VaultPageButtons {
    static let backup = "Backup to Vault"
    static let backupHelp = "This will send all the originals, sidecar XMPs and finals from this photoshoot to your Photography Vault."
    static let delete = "Delete from RAW Workbench"
    static let update = "Update Vault Copy"
    static let updateHelp = "Copies the finals, XMPs and Lightroom catalog that changed since the last send to your Photography Vault, keeping the old copies as .bak."
    static let markNotComplete = "Mark Not Complete"
    static let markNotCompleteHelp = "Takes the Complete mark off this photoshoot so Send Finals to Vault can be used again. Nothing on the Vault is deleted."
    static let notCompleteYet = "This photoshoot isn't marked Complete yet, so there is no Vault copy to update."
    static let markNotCompleteTitle = "Mark this photoshoot Not Complete?"
    static let markNotCompleteBody = "Only the Complete mark is removed. Every copy already on the Photography Vault stays."
    static let deleteHelp = "Once confirmed that the originals and all working files have been saved in your Photography Vault, this action will delete the files from your RAW Workbench to free up space."
}

/// 207-B: the stage timeline's Vault line, the page's verdict in three states.
enum VaultTimeline: Equatable, Sendable {
    case notBackedUp, needsSyncing, inSync

    static var allWords: [String] { [notBackedUp, needsSyncing, inSync].map(\.words) }

    var words: String {
        switch self {
        case .notBackedUp: "Not Backed Up"
        case .needsSyncing: "Backed Up (Needs Syncing)"
        case .inSync: "Backed Up & In Sync"
        }
    }
}

/// 207-B: the cards at the top of the Vault overview: online or offline, total size, space left. Read
/// only: the Vault's own state (`Library.vaultState`) and its volume's capacity, never mounting or writing anything.
struct VaultCards: Equatable, Sendable {
    var setUp: Bool
    var online: Bool
    /// Nil while offline or when the volume doesn't say.
    var total: Int64?
    var free: Int64?

    struct Card: Equatable { let title: String; let value: String; let warn: Bool }

    var cards: [Card] {
        [Card(title: "Vault", value: !setUp ? "Not set up" : online ? "Online" : "Offline", warn: !setUp || !online),
         Card(title: "Total size", value: Self.size(total, setUp: setUp, online: online), warn: false),
         Card(title: "Space left", value: Self.size(free, setUp: setUp, online: online), warn: false)]
    }

    private static func size(_ n: Int64?, setUp: Bool, online: Bool) -> String {
        guard setUp, online else { return "Not known" }
        return n.map { IngestJob.bytes($0) } ?? "Not known"
    }

    /// Capacity of the volume holding `folder`; only asked of an online Vault.
    static func capacity(of folder: URL) -> (total: Int64?, free: Int64?) {
        let values = try? folder.resourceValues(forKeys: [.volumeTotalCapacityKey])
        return (values?.volumeTotalCapacity.map(Int64.init), Ingest.freeSpace(folder))
    }

    static func read(vault: URL?, online: Bool, capacity: (URL) -> (total: Int64?, free: Int64?) = VaultCards.capacity) -> VaultCards {
        guard let vault else { return VaultCards(setUp: false, online: false) }
        guard online else { return VaultCards(setUp: true, online: false) }
        let (total, free) = capacity(vault)
        return VaultCards(setUp: true, online: true, total: total, free: free)
    }
}

struct VaultReport: Equatable, Sendable {
    /// One place the originals are recorded in backups.json.
    struct Copy: Equatable, Sendable {
        var name: String
        /// Its Originals folder there, as recorded.
        var path: String
        var verified: Int
        var total: Int
        var failed: Int
        /// The newest verified stamp among its rows: when a file last reached it.
        var last: Date?
        var isVault: Bool
        var isAlternate: Bool
        var full: Bool { total > 0 && verified == total }
    }

    /// What the page knows about the Vault's own copy: compared now, or why not.
    enum Sync: Equatable, Sendable {
        case compared(sidecars: [String], finals: [String], catalog: [String])
        case offline
        case noVault
        /// The originals were never backed up to the Vault, so it has no folder for this photoshoot.
        case noFolder
    }

    /// The overall state, most needing attention first (the overview sorts by it).
    enum Overall: Int, Comparable, Sendable {
        case notBackedUp, partlyBackedUp, notKnown, outOfDate, finalsNotSent, unchecked, inSync, nothingYet

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    var originals = 0
    /// originals.json can't be read yet (downloading, unreadable, newer), so the counts are not known.
    var indexReadable = true
    var noOriginals = false
    var copies: [Copy] = []
    var finals = 0
    var sentAt: Date?
    var catalogPending = false
    var sync: Sync = .noVault
    /// Finals Update finals would make again (their edit changed since the export).
    var staleFinals: [String] = []

    var fullCopies: Int { copies.filter(\.full).count }
    var vaultCopy: Copy? { copies.first(where: \.isVault) }
    /// The Vault copy's out-of-date things, each counted once. The Lightroom catalog is one thing however many files it holds (its
    /// previews are thousands), and a final that is out of date twice (its edit changed and the Vault's copy differs) is
    /// listed once, as the stale final. Sidecars stay one per file.
    var vaultChanged: [String] {
        guard case let .compared(sidecars, finals, catalog) = sync else { return [] }
        let stale = Set(staleFinals)
        let newerFinals = finals.filter { !stale.contains(Self.finalsKey($0)) }
        return sidecars + newerFinals + (catalog.isEmpty ? [] : [VaultPageWords.catalogUnit(files: catalog.count)])
    }

    /// "Finals/a.jpg", "V1 Finals/a.jpg" and "V2 Finals/a.jpg" are the final "a.jpg".
    static func finalsKey(_ label: String) -> String {
        for folder in ["Finals/", "V1 Finals/", "V2 Finals/"] where label.hasPrefix(folder) { return String(label.dropFirst(folder.count)) }
        return label
    }

    var outOfDate: [String] { staleFinals + vaultChanged }

    var overall: Overall {
        if !indexReadable { return .notKnown }
        if !noOriginals, originals > 0 {
            if fullCopies == 0 { return copies.contains { $0.verified > 0 } ? .partlyBackedUp : .notBackedUp }
        }
        if !outOfDate.isEmpty { return .outOfDate }
        if finals > 0, sentAt == nil { return .finalsNotSent }
        if originals == 0, finals == 0, copies.isEmpty { return .nothingYet }
        if case .compared = sync { return .inSync }
        return .unchecked
    }

    /// Originals not fully backed up (or nothing yet) read Not Backed Up; backed up but with finals unsent, files out of
    /// date or the Vault not compared (offline) read Needs Syncing; only a compared, clean Vault reads In Sync.
    var timeline: VaultTimeline {
        switch overall {
        case .notBackedUp, .partlyBackedUp, .notKnown, .nothingYet: .notBackedUp
        case .outOfDate, .finalsNotSent, .unchecked: .needsSyncing
        case .inSync: .inSync
        }
    }

    // MARK: The lines the page shows

    var statusLine: String {
        switch overall {
        case .notBackedUp: "Originals not backed up"
        case .partlyBackedUp:
            "Originals partly backed up: " + (copies.max { $0.verified < $1.verified }.map { "\($0.verified.formatted()) of \($0.total.formatted())" } ?? "")
        case .notKnown: BackupWords.indexNotReady
        case .outOfDate: VaultPageWords.files(outOfDate.count) + " out of date"
        case .finalsNotSent: "Backed up; finals not sent to the Vault"
        case .unchecked:
            switch sync {
            case .offline: "Backed up; Vault offline, so the sync was not checked"
            case .noVault: "Backed up; no Photography Vault set up"
            case .noFolder, .compared: "Backed up; nothing on the Photography Vault yet"
            }
        case .inSync: "Backed up and in sync"
        case .nothingYet: "Nothing to back up yet"
        }
    }

    var originalsLines: [String] {
        if !indexReadable { return [BackupWords.indexNotReady] }
        if noOriginals {
            return [BackupWords.noOriginalsWhat] + copies.map { "\($0.name): its folder" + ($0.last.map { ", last " + VaultPageWords.date($0) } ?? "") }
        }
        if originals == 0 { return ["No originals yet"] }
        let full = fullCopies
        var out = [full == 0 ? "No: no full copy of the \(VaultPageWords.files(originals))" : "Yes: \(VaultPageWords.copies(full)) of the \(VaultPageWords.files(originals))"]
        if copies.isEmpty { out.append("Not backed up anywhere yet") }
        for c in copies {
            var line = "\(c.name): \(c.verified.formatted()) of \(c.total.formatted()) verified"
            if c.failed > 0 { line += ", \(c.failed.formatted()) failed" }
            if let last = c.last { line += ", last " + VaultPageWords.date(last) }
            out.append(line)
            if !c.path.isEmpty { out.append("  " + PhotoshootPlan.shown(URL(fileURLWithPath: c.path))) }
        }
        out.append("Other copies (made outside LightTable): \(VaultPageWords.notRecorded)")
        return out
    }

    var finalsLines: [String] {
        var out: [String] = []
        if let sentAt {
            out.append("Yes: first sent and marked Complete " + VaultPageWords.date(sentAt))
            out.append("Later updates (Update Vault Copy): date \(VaultPageWords.notRecorded.lowercased())")
            if catalogPending { out.append(VaultCopyWords.catalogPending) }
        } else {
            out.append(finals == 0 ? "No finals yet" : "No: \(VaultPageWords.files(finals)) in Finals not sent")
        }
        return out
    }

    var syncLines: [String] {
        switch sync {
        case .noVault: [VaultPageWords.noVault]
        case .noFolder: ["Not known: this photoshoot's originals are not on the Photography Vault yet (Back Up Now first)"]
        case .offline:
            ["Not checked: the Photography Vault is offline"]
                + [sentAt.map { "Last known: sent " + VaultPageWords.date($0) + (catalogPending ? ", Lightroom catalog not there yet" : "") } ?? "Last known: finals never sent"]
        case let .compared(sidecars, finals, catalog):
            [Self.part("Sidecars", sidecars), Self.part("Finals", finals), Self.part("Lightroom catalog", catalog)]
        }
    }

    private static func part(_ name: String, _ changed: [String]) -> String {
        changed.isEmpty ? "\(name): in sync" : "\(name): \(VaultPageWords.files(changed.count)) not on the Vault or changed since"
    }

    // MARK: Reading it

    /// Everything gathered on the main actor: the destinations set up and whether the Vault is connected now (its volume
    /// guard's state, which never mounts anything).
    struct Input: Sendable {
        var shoot: Photoshoot
        var destinations: [BackupDestination]
        var vaultSetUp: Bool
        var vaultOnline: Bool
    }

    /// Off the main thread. Reads photoshoot.json's record (in `shoot`), originals.json, videos.json, backups.json and
    /// finals.json, and lists the Finals and RAW Workbench folders; the Vault's folder only when `vaultOnline`. Writes
    /// nothing anywhere.
    static func read(_ input: Input) -> VaultReport {
        let shoot = input.shoot, record = shoot.record
        var report = VaultReport()
        guard !shoot.isDemo else { return report }
        report.noOriginals = Backup.noOriginals(shoot)
        let index = BackupIndex.read(in: shoot.folder)
        let vaultID = PhotographyVault.destinationID
        var ids = Set(index.destinations.keys)
        if input.vaultSetUp { ids.insert(vaultID) }
        if report.noOriginals {
            report.copies = record.backups.filter { record.counts($0) }.map {
                Copy(name: $0.name, path: "", verified: 0, total: 0, failed: 0, last: nil, isVault: $0.destination == vaultID, isAlternate: false)
            }
        } else if let total = Backup.counts(of: shoot, destination: BackupDestination(id: vaultID, name: "", root: nil))?.total {
            report.originals = total
            for id in ids {
                let recorded = index.destinations[id]
                let counts = Backup.counts(of: shoot, destination: BackupDestination(id: id, name: "", root: nil))
                guard recorded != nil, let counts else { continue }
                let rows = Array((recorded?.rows ?? [:]).values) + Array((recorded?.videos?.rows ?? [:]).values)
                report.copies.append(Copy(
                    name: name(of: id, in: input.destinations), path: recorded?.path ?? "", verified: counts.verified, total: counts.total,
                    failed: rows.filter { $0.state == .failed }.count, last: rows.compactMap(\.verified).max(),
                    isVault: id == vaultID, isAlternate: AlternateBackup.isAlternate(id)))
            }
            report.copies.sort { ($0.isVault ? 0 : 1, $0.name) < ($1.isVault ? 0 : 1, $1.name) }
        } else {
            report.indexReadable = false
        }
        report.finals = VaultCopy.finalsFiles(record).count
        report.sentAt = record.completedAt
        report.catalogPending = record.vaultCatalogPending
        let seen = FinalsWatch.read(finalsPath: record.finalsPath, photoDumpPath: record.photoDumpPath, shootFolder: shoot.folder,
                                    photoshoot: record.id, record: false)
        report.staleFinals = FinalsSync.staleKeys(seen.statuses, only: nil)
        report.sync = sync(input, index: index)
        return report
    }

    private static func sync(_ input: Input, index: BackupIndex.File) -> Sync {
        guard input.vaultSetUp else { return .noVault }
        guard input.vaultOnline else { return .offline }
        guard let path = index.destinations[PhotographyVault.destinationID]?.path, !path.isEmpty else { return .noFolder }
        let folder = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
        guard PhotoshootPlan.isFolder(folder) else { return .noFolder }
        return classified(VaultCopy.changedLabels(input.shoot.record, vaultShoot: folder))
    }

    /// The Vault copy's changed files by kind, from their path on the Vault.
    static func classified(_ labels: [String]) -> Sync {
        let catalog = labels.filter { $0.hasPrefix(LightroomCatalogue.folderName + "/") }
        let sidecars = labels.filter { $0.hasPrefix("Originals/") }
        let finals = labels.filter { !catalog.contains($0) && !sidecars.contains($0) }
        return .compared(sidecars: sidecars, finals: finals, catalog: catalog)
    }

    static func name(of id: String, in destinations: [BackupDestination]) -> String {
        if id == PhotographyVault.destinationID { return PhotographyVault.name }
        if let d = destinations.first(where: { $0.id == id }) { return d.name.isEmpty ? "A backup destination" : d.name }
        if AlternateBackup.isAlternate(id) { return AlternateBackupWords.name }
        return "A backup destination no longer in Settings"
    }

    /// The overview's order: most needing attention first, then by name.
    static func sorted<T>(_ rows: [(T, VaultReport?)], name: (T) -> String) -> [(T, VaultReport?)] {
        rows.sorted { a, b in
            let (ra, rb) = (a.1?.overall.rawValue ?? Int.max, b.1?.overall.rawValue ?? Int.max)
            return ra != rb ? ra < rb : name(a.0).localizedStandardCompare(name(b.0)) == .orderedAscending
        }
    }
}

extension Library {
    /// The page's input for one photoshoot, on the main actor; the reading itself is `VaultReport.read`, off it.
    func vaultReportInput(_ shoot: Photoshoot) -> VaultReport.Input {
        VaultReport.Input(shoot: photoshoot(shoot.id) ?? shoot, destinations: places.backups, vaultSetUp: places.photographyVault != nil,
                          vaultOnline: vaultState?.allowsWriting == true)
    }

    /// The photoshoots the sidebar's Vault page lists: the persona's own (the examples read as nothing to back up), not
    /// archived ones.
    func vaultPagePhotoshoots(scope: PersonaScope) -> [Photoshoot] {
        allPhotoshoots.filter { self.scope(of: $0) == scope && !isArchived($0) }
    }
}
