//
//  LocalWorkbench.swift
//  LightTable
//
//  LOCAL-WB: one photoshoot at a time checked out from the master RAW
//  Workbench (the USB drive) to the Local RAW Workbench card, so it can be edited with the drive unplugged. Checkout
//  copies the photoshoot's RAW Workbench folder (originals, XMP and Super Denoise sidecars, everything in it) to the card,
//  each file checked by Ingest's copy, then points photoshoot.json at the card: the local copy is the working copy. While
//  the master is plugged in, a checked-out photoshoot is locked (no edits, ingest, export or moves) until Sync Back
//  brings the newer files over (VaultMirror's newest-wins, every replaced master file kept in Previous Edits/Sync <time>)
//  and points photoshoot.json back at the master. Nothing on the master is ever deleted; the card's copy is removed
//  only by Remove the Local Copy, after a sync back, to the Trash. checkout.json beside photoshoot.json is the record.
//

import Darwin
import Foundation
import LightTableKit

enum LocalWorkbench {
    static let name = "Local RAW Workbench"
    static let root = URL(fileURLWithPath: "/Volumes/\(name)", isDirectory: true)
    /// A checkout that would leave less than this share of the card free is warned about.
    static let nearlyFullShare = 0.1

    static func capacity(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity).map(Int64.init)
    }

    /// Where the master folder goes on the card: its path on its own drive (`/Volumes/<drive>/<rest>`), else its last two
    /// folders (persona and photoshoot), under the card's root.
    static func localFolder(for master: URL, under root: URL) -> URL {
        let parts = master.standardizedFileURL.pathComponents
        let rest = parts.count > 3 && parts[1] == "Volumes" ? Array(parts.dropFirst(3)) : Array(parts.suffix(2))
        return rest.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    /// Every file under `folder` by its path inside it, hidden files, lock files and Previous Edits left out.
    static func files(in folder: URL) -> (files: [String], failed: [String]) {
        var waiting: [String] = [], failed: [String] = [], out: [String] = []
        VaultMirror.walk(folder, prefix: "", skipping: [folder.appending(path: VaultMirror.previousFolderName)], waiting: &waiting, failed: &failed) { url, rel in
            if !Cleanup.isTransient(url.lastPathComponent) { out.append(rel) }
        }
        return (out, failed + waiting)
    }

    static func stampName(_ what: String, _ now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return "\(VaultMirror.previousFolderName)/\(what) \(f.string(from: now))"
    }

    /// Newest wins, from `source` into `target`, each replaced file kept under `previous` in `target`; nothing removed.
    static func mirror(_ files: [String], from source: URL, into target: URL, previous: String, seams: BackupSeams) -> MirrorOutcome {
        var out = MirrorOutcome()
        let tag = seams.copy.partialTag ?? UUID().uuidString, cancel = IngestCancel()
        for rel in files {
            guard seams.destinationPresent(target), seams.copy.sourcePresent(source) else { out.failed.append("\(rel) (a drive went away)"); break }
            do {
                switch try VaultMirror.place(.init(source: source.appending(path: rel), label: rel, root: source), vaultShoot: target, tag: tag,
                                             cancel: cancel, seams: seams, previous: previous, keepEvery: true) {
                case .copied: out.copied.append(rel)
                case .replaced: out.replaced.append(rel)
                case .unchanged: out.unchanged += 1
                case .vaultNewer: out.targetNewer.append(rel)
                case .held: out.held.append(rel)
                }
            } catch {
                out.failed.append("\(rel) (\((error as? Ingest.Failure)?.message ?? error.localizedDescription))")
            }
        }
        return out
    }

    struct MirrorOutcome: Equatable {
        var copied: [String] = []
        var replaced: [String] = []
        var unchanged = 0
        /// The copy already there is newer, so it was kept.
        var targetNewer: [String] = []
        /// Empty here while the copy there is not: kept.
        var held: [String] = []
        var failed: [String] = []
    }
}

enum LocalWorkbenchWords {
    static let checkOut = "Check Out to \(LocalWorkbench.name)…"
    static let syncBack = "Sync Back to \(RawWorkbench.name)…"
    static let removeLocal = "Remove the Local Copy…"
    static let checkOutHelp = "Copies this photoshoot's RAW Workbench folder to the \(LocalWorkbench.name) card, each file checked, and edits it there. The \(RawWorkbench.name) is never changed."
    static let syncBackHelp = "With both drives plugged in: copies the newer files from the card to the \(RawWorkbench.name), each replaced file kept in Previous Edits, then edits there again. Nothing is deleted."
    static let removeHelp = "After a sync back: moves the copy on the \(LocalWorkbench.name) to the Trash. Nothing on the \(RawWorkbench.name) is touched."
    static let notice = "The \(LocalWorkbench.name) card is inserted."
    static let usbHelp = "Checked out: its originals are on the \(LocalWorkbench.name) card"

    static func locked(_ name: String) -> String {
        "\u{201C}\(name)\u{201D} is checked out to the \(LocalWorkbench.name) and the \(RawWorkbench.name) is plugged in, so it is locked (no edits, import, export or moves) until Sync Back brings its newer edits to the \(RawWorkbench.name)."
    }
    static func checkedOut(_ name: String) -> String {
        "\u{201C}\(name)\u{201D} is checked out to the \(LocalWorkbench.name), so import, Relocate, Clean Up, backups and other changes to its originals wait until it is synced back."
    }
    static let cardAway = "It is checked out to the \(LocalWorkbench.name) card, which is not inserted."
    static let noWorkbench = "This photoshoot has no \(RawWorkbench.name) folder to check out. Add its originals to the \(RawWorkbench.name) first (Add an Existing Photoshoot or Copy Originals to \(RawWorkbench.name)), then check it out."
    static let notOnWorkbench = "Its originals are not on the \(RawWorkbench.name), so there is no master copy to check out. Copy them to the \(RawWorkbench.name) first, then check it out."
    static let masterAway = "The \(RawWorkbench.name) is not plugged in, so nothing was copied."
    static let noCard = "The \(LocalWorkbench.name) card is not inserted, so nothing was copied."
    static let editorOpen = "A photo of this photoshoot is open in the editor or has edits not saved yet. Close the editor first, so no edit is missed. Nothing was copied."
    static let already = "It is checked out already."
    static let notOut = "It is not checked out, so there is nothing to sync back."
    static let folderTaken = "A folder of that name is on the card already and is not this photoshoot's earlier checkout, so nothing was copied."

    // LOCAL-WB-UI: the way back, on the photoshoot's own screen and on Photoshoots.
    static let syncBackButton = "Sync Back…"
    static let lockedBadge = "Locked"
    static let checkedOutBadge = "Checked out"
    static let onCard = "Checked out: working on the \(LocalWorkbench.name) card. Plug in the \(RawWorkbench.name) to sync it back."
    static let needsMaster = "Plug in the \(RawWorkbench.name) to sync it back."
    static let needsCard = "Insert the \(LocalWorkbench.name) card too, to sync it back."
    static func syncBackWaiting(_ name: String) -> String {
        "Sync back \u{201C}\(name)\u{201D}: the \(RawWorkbench.name) is plugged in again, so it stays locked until its newer edits go back."
    }
    static func syncBackAsk(_ name: String) -> String { "\u{201C}\(name)\u{201D}: \(syncBackHelp)" }
}

/// LOCAL-WB-UI: what a checked-out photoshoot's screen shows, and whether its Sync Back can run now.
enum CheckoutShown: Equatable {
    /// The master is plugged in: locked until Sync Back.
    case locked
    /// The master is away: it is edited on the Local RAW Workbench.
    case onCard
    /// Neither the master nor the card can be worked from here.
    case cardAway

    var badge: String { self == .locked ? LocalWorkbenchWords.lockedBadge : LocalWorkbenchWords.checkedOutBadge }
}

/// checkout.json, beside photoshoot.json.
struct ShootCheckout: Equatable {
    enum State: String { case out, returned, removed }
    static let fileName = "checkout.json"
    static let version = 1

    var master: URL
    var local: URL
    var state: State
    var checkedOut: Date
    var syncedBack: Date?

    static func url(in folder: URL) -> URL { folder.appending(path: fileName) }

    static func read(in folder: URL) -> ShootCheckout? {
        let url = url(in: folder)
        guard FileManager.default.fileExists(atPath: url.path), let o = JSONFile.read(url),
              let master = o["master"] as? String, let local = o["local"] as? String,
              let state = (o["state"] as? String).flatMap(State.init), let out = (o["checkedOut"] as? String).flatMap(Self.date) else { return nil }
        return ShootCheckout(master: URL(fileURLWithPath: master, isDirectory: true), local: URL(fileURLWithPath: local, isDirectory: true),
                             state: state, checkedOut: out, syncedBack: (o["syncedBack"] as? String).flatMap(Self.date))
    }

    func write(in folder: URL) throws {
        try JSONFile.write(Self.url(in: folder), version: Self.version) { old in
            var o = old
            (o["master"], o["local"], o["state"], o["checkedOut"]) = (master.path, local.path, state.rawValue, Self.text(checkedOut))
            o["syncedBack"] = syncedBack.map(Self.text)
            return o
        }
    }

    private static func date(_ s: String) -> Date? { try? Date(s, strategy: .iso8601) }
    private static func text(_ d: Date) -> String { d.formatted(.iso8601) }
}

struct CheckoutPlan: Equatable {
    let master: URL
    let local: URL
    /// Paths inside the master folder to copy (new on the card, or different there).
    var files: [String] = []
    var total = 0
    var bytes: Int64 = 0
    var freeSpace: Int64?
    var capacity: Int64?
    /// The card holds this photoshoot's earlier checkout, brought up to date rather than copied whole.
    var refresh = false
    var done = false

    var warning: String? {
        guard let freeSpace else { return nil }
        let left = freeSpace - bytes
        guard let capacity, capacity > 0, Double(left) < Double(capacity) * LocalWorkbench.nearlyFullShare else { return nil }
        return "The card will be nearly full: \(ByteCountFormatter.string(fromByteCount: max(left, 0), countStyle: .file)) left after this."
    }

    var lines: [String] {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let free = freeSpace.map { ", \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) free on the card" } ?? ""
        var out = ["\(done ? "Copied" : "Copies") \(files.count) of \(total) files (\(size))\(free) from \(PhotoshootPlan.shown(master)) to \(PhotoshootPlan.shown(local)), each checked by its SHA-256.",
                   "Then it is edited on the \(LocalWorkbench.name). While the \(RawWorkbench.name) is plugged in, the photoshoot is locked until Sync Back; nothing on the \(RawWorkbench.name) is changed."]
        if let warning { out.append(warning) }
        return out
    }
}

struct SyncBackResult: Equatable {
    var outcome = LocalWorkbench.MirrorOutcome()
    var previous: String
    var done = false

    var lines: [String] {
        let o = outcome
        var out = ["\(done ? "Synced back" : "Not synced back"): \(o.copied.count) new and \(o.replaced.count) newer files copied to the \(RawWorkbench.name), \(o.unchanged) unchanged."]
        if !o.replaced.isEmpty { out.append("Each replaced file is kept in \(previous).") }
        if !o.targetNewer.isEmpty { out.append("Kept on the \(RawWorkbench.name) because its copy is newer: \(o.targetNewer.prefix(3).joined(separator: ", ")).") }
        if !o.held.isEmpty { out.append("Not replaced, since the card's file is empty: \(o.held.prefix(3).joined(separator: ", ")).") }
        if !o.failed.isEmpty { out.append("Not copied: \(o.failed.prefix(3).joined(separator: ", ")). It stays checked out and locked; try again.") }
        if done { out.append("It is edited on the \(RawWorkbench.name) again. The copy on the \(LocalWorkbench.name) stays until you remove it.") }
        return out
    }
}

extension Library {
    func isCheckedOut(_ shoot: Photoshoot) -> Bool { checkouts[shoot.id]?.state == .out }

    /// Whether the photoshoot's originals are on the card now (the photoshoot's tile shows a USB mark).
    func originalsOnCard(_ shoot: Photoshoot) -> Bool { isCheckedOut(shoot) }

    var localWorkbenchInserted: Bool { PhotoshootPlan.isFolder(localWorkbenchRoot) }

    /// Why the photoshoot is locked now, or nil: checked out while the master is plugged in.
    func checkoutLock(_ shoot: Photoshoot) -> String? {
        guard let c = checkouts[shoot.id], c.state == .out, masterPresent(c.master) else { return nil }
        return LocalWorkbenchWords.locked(shoot.record.name)
    }

    /// LOCAL-WB-UI: the state the photoshoot's screen shows, or nil when it is not checked out.
    func checkoutShown(_ shoot: Photoshoot) -> CheckoutShown? {
        guard isCheckedOut(shoot) else { return nil }
        if checkoutLock(shoot) != nil { return .locked }
        return localWorkbenchInserted ? .onCard : .cardAway
    }

    /// LOCAL-WB-UI: why Sync Back can't run now, or nil when both drives are in and nothing else is running on it.
    func syncBackBlocked(_ shoot: Photoshoot) -> String? {
        guard let shown = checkoutShown(shoot) else { return LocalWorkbenchWords.notOut }
        guard shown == .locked else { return LocalWorkbenchWords.needsMaster }
        guard localWorkbenchInserted else { return LocalWorkbenchWords.needsCard }
        return migrating.contains(shoot.id) ? RegistrationWords.busy(shoot.record.name) : nil
    }

    /// LOCAL-WB-UI: checked-out photoshoots whose master is plugged in again, so they are locked until Sync Back
    /// (Photoshoots shows a banner for each).
    var syncBackWaiting: [Photoshoot] {
        photoshoots.filter { !$0.isDemo && checkoutLock($0) != nil }
            .sorted { $0.record.name.localizedStandardCompare($1.record.name) == .orderedAscending }
    }

    /// Whether any of the files is in a checked-out photoshoot's card copy while that photoshoot is locked.
    func lockedByCheckout(_ files: [URL]) -> Bool {
        photoshoots.contains { shoot in
            guard checkoutLock(shoot) != nil, let local = checkouts[shoot.id]?.local.standardizedFileURL.path else { return false }
            return files.contains { Library.isInside($0.standardizedFileURL.path, local) }
        }
    }

    /// Reads every photoshoot's checkout.json, and freezes sidecar writes: always in a checked-out master folder, and
    /// in the card's copy while the master is plugged in.
    func refreshCheckouts() {
        var read: [Photoshoot.ID: ShootCheckout] = [:]
        for shoot in photoshoots where !shoot.isDemo {
            if let c = ShootCheckout.read(in: shoot.folder) { read[shoot.id] = c }
        }
        if read != checkouts { checkouts = read }
        var frozen = Set<String>()
        for c in read.values where c.state == .out {
            frozen.insert(c.master.standardizedFileURL.path)
            if masterPresent(c.master) { frozen.insert(c.local.standardizedFileURL.path) }
        }
        for path in frozen.subtracting(checkoutFrozen) { SidecarWriter.freeze(URL(fileURLWithPath: path)) }
        for path in checkoutFrozen.subtracting(frozen) { SidecarWriter.thaw(URL(fileURLWithPath: path)) }
        checkoutFrozen = frozen
    }

    /// The size report: what Check Out would copy, against the card's free space. Nothing is written.
    func checkoutPlan(_ shoot: Photoshoot, seams: IngestSeams = IngestSeams(), claimed: Bool = false) async throws -> CheckoutPlan {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more (examples can't be changed). Nothing was copied.") }
        if isCheckedOut(shoot) { throw ToolError(LocalWorkbenchWords.already) }
        if shoot.record.originalsRelinked { throw ToolError(RelocateOriginals.relinked) }
        guard !shoot.record.photoDumpPath.isEmpty else { throw ToolError(LocalWorkbenchWords.noWorkbench) }
        if (!claimed && migrating.contains(shoot.id)) || photoshootJobsRunning(shoot.folder) || cleanupActive(for: shoot) || workingCopyBusy(shoot)
            || batchDeleteRunning || ingestJob(for: shoot)?.running == true {
            throw ToolError(RegistrationWords.busy(summary(of: shoot).name))
        }
        let master = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true).standardizedFileURL
        guard masterPresent(master), PhotoshootPlan.isFolder(master) else { throw ToolError(LocalWorkbenchWords.masterAway) }
        guard await originalsKindOffMain(master) == .workbench else { throw ToolError(LocalWorkbenchWords.notOnWorkbench) }
        guard localWorkbenchInserted else { throw ToolError(LocalWorkbenchWords.noCard) }
        if EditSessions.shared.holds(inside: master) { throw ToolError(LocalWorkbenchWords.editorOpen) }
        let local = LocalWorkbench.localFolder(for: master, under: localWorkbenchRoot).standardizedFileURL
        let earlier = checkouts[shoot.id].map { $0.local.standardizedFileURL.path == local.path && $0.master.standardizedFileURL.path == master.path } ?? false
        if FileManager.default.fileExists(atPath: local.path), !earlier { throw ToolError(LocalWorkbenchWords.folderTaken) }
        var plan = CheckoutPlan(master: master, local: local)
        let listed = await Task.detached(priority: .userInitiated) { () -> (going: [String], bytes: Int64, total: Int, failed: [String]) in
            let (files, failed) = LocalWorkbench.files(in: master)
            var going: [String] = [], bytes: Int64 = 0
            for rel in files {
                guard let s = Cleanup.stamp(master.appending(path: rel)) else { continue }
                if let there = Cleanup.stamp(local.appending(path: rel)), VaultCopy.same(s, there) { continue }
                going.append(rel)
                bytes += s.size
            }
            return (going, bytes, files.count, failed)
        }.value
        if !listed.failed.isEmpty { throw ToolError("Some of its files can't be read (\(listed.failed.prefix(3).joined(separator: ", "))), so nothing was copied.") }
        (plan.files, plan.bytes, plan.total, plan.refresh) = (listed.going, listed.bytes, listed.total, earlier)
        guard plan.total > 0 else { throw ToolError("\(PhotoshootPlan.shown(master)) holds no files, so there is nothing to check out.") }
        let root = localWorkbenchRoot
        plan.freeSpace = await Task.detached(priority: .userInitiated) { seams.freeSpace(root) }.value
        plan.capacity = localWorkbenchCapacity(root)
        if let free = plan.freeSpace, plan.bytes > free - Ingest.reserve {
            throw ToolError("It will not fit: \(ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)) to copy and \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free on the \(LocalWorkbench.name) card (1 GB is kept free). Nothing was copied.")
        }
        return plan
    }

    /// The dry run, or the copy to the card, then checkout.json and photoshoot.json (its copy kept beside it first).
    /// `expecting`: the card folder the question showed.
    func checkOutToLocal(_ shoot: Photoshoot, dryRun: Bool, expecting: URL? = nil, seams: BackupSeams = BackupSeams(), now: Date = .now) async throws -> CheckoutPlan {
        if dryRun { return try await checkoutPlan(shoot, seams: seams.copy) }
        let id = shoot.id
        if migrating.contains(id) { throw ToolError(RegistrationWords.busy(summary(of: shoot).name)) }
        migrating.insert(id)
        defer { migrating.remove(id) }
        var plan = try await checkoutPlan(shoot, seams: seams.copy, claimed: true)
        if let expecting, expecting.standardizedFileURL.path != plan.local.path {
            throw ToolError("Where the copy would go on the card has changed since it was asked, so nothing was copied. Ask again.")
        }
        SidecarWriter.freeze(plan.master)
        defer { SidecarWriter.thaw(plan.master) }
        do { try FileManager.default.createDirectory(at: plan.local, withIntermediateDirectories: true) } catch {
            throw ToolError("\(PhotoshootPlan.shown(plan.local)) couldn't be made (\(error.localizedDescription)), so nothing was copied.")
        }
        let (master, local, files, previous) = (plan.master, plan.local, plan.files, LocalWorkbench.stampName("Checkout", now))
        let outcome = await Task.detached(priority: .userInitiated) {
            LocalWorkbench.mirror(files, from: master, into: local, previous: previous, seams: seams)
        }.value
        if !outcome.failed.isEmpty {
            throw ToolError("Not every file was copied (\(outcome.failed.prefix(3).joined(separator: ", "))), so it was not checked out; it is still edited on the \(RawWorkbench.name) and nothing was deleted. Try again.")
        }
        guard let current = photoshoot(id), current.record.photoDumpPath == master.path || URL(fileURLWithPath: current.record.photoDumpPath).standardizedFileURL.path == master.path else {
            throw ToolError("The photoshoot's originals folder changed while it was copying, so it was not checked out. Nothing was deleted.")
        }
        do {
            _ = try Relink.keepCopy(of: shoot.folder, before: "checkout", now: now)
            try ShootCheckout(master: master, local: local, state: .out, checkedOut: now).write(in: shoot.folder)
            try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = local.path
                return out
            }
        } catch {
            throw ToolError("Every file was copied to the card, but the photoshoot's records couldn't be changed: \(error.localizedDescription) It still works from the \(RawWorkbench.name).")
        }
        reloadPhotoshoots()
        plan.done = true
        return plan
    }

    /// What Sync Back would copy now, by modification time only (nothing is read or written): new files and newer ones.
    func syncBackPlan(_ shoot: Photoshoot) throws -> (new: [String], newer: [String], masterNewer: [String]) {
        let c = try syncBackCheck(shoot)
        var new: [String] = [], newer: [String] = [], masterNewer: [String] = []
        for rel in LocalWorkbench.files(in: c.local).files {
            guard let s = Cleanup.stamp(c.local.appending(path: rel)) else { continue }
            guard let m = Cleanup.stamp(c.master.appending(path: rel)) else { new.append(rel); continue }
            if VaultCopy.same(s, m) { continue }
            if s.mtime > m.mtime { newer.append(rel) } else { masterNewer.append(rel) }
        }
        return (new, newer, masterNewer)
    }

    private func syncBackCheck(_ shoot: Photoshoot) throws -> ShootCheckout {
        guard let shoot = photoshoot(shoot.id), !shoot.isDemo else { throw ToolError("That photoshoot is not listed any more, so nothing was copied.") }
        guard let c = checkouts[shoot.id], c.state == .out else { throw ToolError(LocalWorkbenchWords.notOut) }
        if photoshootJobsRunning(shoot.folder) || cleanupActive(for: shoot) || batchDeleteRunning || ingestJob(for: shoot)?.running == true {
            throw ToolError(RegistrationWords.busy(summary(of: shoot).name))
        }
        guard masterPresent(c.master), PhotoshootPlan.isFolder(c.master) else { throw ToolError(LocalWorkbenchWords.masterAway) }
        guard PhotoshootPlan.isFolder(c.local) else { throw ToolError(LocalWorkbenchWords.noCard) }
        if EditSessions.shared.holds(inside: c.local) { throw ToolError(LocalWorkbenchWords.editorOpen) }
        return c
    }

    /// Newest wins into the master, every replaced master file kept in Previous Edits/Sync <time>; only when every file
    /// is across is photoshoot.json pointed back at the master and checkout.json marked returned.
    func syncBack(_ shoot: Photoshoot, seams: BackupSeams = BackupSeams(), now: Date = .now) async throws -> SyncBackResult {
        let id = shoot.id
        if migrating.contains(id) { throw ToolError(RegistrationWords.busy(summary(of: shoot).name)) }
        var c = try syncBackCheck(shoot)
        migrating.insert(id)
        defer { migrating.remove(id) }
        let (master, local, previous) = (c.master, c.local, LocalWorkbench.stampName("Sync", now))
        let outcome = await Task.detached(priority: .userInitiated) { () -> LocalWorkbench.MirrorOutcome in
            let listed = LocalWorkbench.files(in: local)
            var out = LocalWorkbench.mirror(listed.files, from: local, into: master, previous: previous, seams: seams)
            out.failed += listed.failed
            return out
        }.value
        var result = SyncBackResult(outcome: outcome, previous: previous)
        guard outcome.failed.isEmpty else { return result }
        do {
            _ = try Relink.keepCopy(of: shoot.folder, before: "sync-back", now: now)
            try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
                var out = old
                out["photoDumpPath"] = master.path
                return out
            }
            (c.state, c.syncedBack) = (.returned, now)
            try c.write(in: shoot.folder)
        } catch {
            throw ToolError("Every newer file is on the \(RawWorkbench.name), but the photoshoot's records couldn't be changed: \(error.localizedDescription) It stays checked out; try again.")
        }
        reloadPhotoshoots()
        result.done = true
        return result
    }

    /// Remove the Local Copy: only after a sync back, only when nothing on the card is newer than the master, and only
    /// to the Trash. Nil when done, else one sentence.
    func removeLocalCopy(_ shoot: Photoshoot) -> String? {
        guard let c = checkouts[shoot.id], c.state == .returned else { return "Only a photoshoot synced back to the \(RawWorkbench.name) can have its local copy removed. Nothing was removed." }
        if migrating.contains(shoot.id) { return RegistrationWords.busy(shoot.record.name) }
        guard masterPresent(c.master), PhotoshootPlan.isFolder(c.master) else { return "Plug in the \(RawWorkbench.name) too, so the copy on the \(LocalWorkbench.name) can be checked against it first. Nothing was removed." }
        guard PhotoshootPlan.isFolder(c.local) else { return LocalWorkbenchWords.cardAway }
        let listed = LocalWorkbench.files(in: c.local)
        let notThere = listed.files.filter { rel in
            guard let s = Cleanup.stamp(c.local.appending(path: rel)) else { return false }
            guard let m = Cleanup.stamp(c.master.appending(path: rel)) else { return true }
            return !VaultCopy.same(s, m) && s.mtime > m.mtime
        }
        guard notThere.isEmpty, listed.failed.isEmpty else {
            return "The card has files that are not on the \(RawWorkbench.name) yet (\((notThere + listed.failed).prefix(3).joined(separator: ", "))), so nothing was removed."
        }
        do {
            try localWorkbenchTrash(c.local)
            var after = c
            after.state = .removed
            try after.write(in: shoot.folder)
        } catch {
            return "The copy on the \(LocalWorkbench.name) couldn't be moved to the Trash: \(error.localizedDescription)"
        }
        refreshCheckouts()
        return nil
    }
}
