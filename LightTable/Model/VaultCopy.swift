//
//  VaultCopy.swift
//  LightTable
//
//  Alpha 64, slice I: Mark Complete copies a photoshoot's finals, the XMPs beside its
//  originals and its Lightroom catalog into its folder on the Photography Vault, beside the originals backup:
//  `<Vault photoshoot>/Finals`, `Originals/<same folders>/<stem>.xmp`, `Catalogue/Lightroom`. Update Vault Copy does the
//  same again later. A file already there with the same size and time is left; a different one is first renamed to
//  `<name>.bak` (`.bak2`, ... never over one) in its own folder, then the new verified copy goes in. Nothing on this Mac
//  or the RAW Workbench is ever moved, changed or deleted. The catalog only while Lightroom Classic is closed.
//

import Foundation

struct VaultCopySeams: @unchecked Sendable {
    var copy = IngestSeams()
    var lightroomRunning: () -> Bool = Cleanup.lightroomRunning
}

enum VaultCopyWords {
    static let complete = "Complete"
    static let notCompleteStatus = "Not complete"
    static let catalogPending = "Complete; the Lightroom catalog is not on the Photography Vault yet"
    /// Alpha 66: the button says what it sends (it still marks the photoshoot Complete).
    static let markComplete = "Send Finals to Photography Vault…"
    /// What the button shows in the 190-point column; the full name is in its tooltip and the question's title.
    static let markCompleteShort = "Send Finals to Vault…"
    static let markNotComplete = "Mark Not Complete"
    static let update = "Update Vault Copy"
    static let closeLightroom = "Close Lightroom to copy the Lightroom catalog"
    static let noVault = "No Photography Vault is set up (Settings › Photoshoots), so nothing was done."
    static let notBackedUp = "This photoshoot's originals aren't on the Photography Vault yet, so nothing was done (Back Up Now first)."
    static let notComplete = "This photoshoot isn't marked Complete, so the Vault copy wasn't updated."
    static let busy = "The Vault copy of this photoshoot is already being made."
    static let migrating = "This photoshoot's originals are being copied to its RAW Workbench folder, so nothing was done; try again once that has finished."
    static let workbenchUnreachable = "This photoshoot's RAW Workbench folder can't be reached, so nothing was done."
    static let finalsUnreachable = "This photoshoot's Finals folder can't be reached, so nothing was done."
    static let nothingFound = "Nothing was found to copy although originals are recorded, so the photoshoot was not marked Complete."
    static let lightroomOpened = "Lightroom was opened during the copy; close it and use Update Vault Copy."
    static let cleanupBusy = "Wait until the Vault copy of this photoshoot is done, then clean up."
    static let replace = "Replace Photography Vault Drive…"
    static let replaceTitle = "Use this drive as the Photography Vault?"
    static let replaceBody = "This is a different drive from the one set up. Use it as the Photography Vault from now on? Copies already on the old drive are not moved. Photoshoots marked Complete stay Complete; Update Vault Copy copies what is missing to this drive when you ask."
    static let replaceConfirm = "Use This Drive"
    static let notMarked = "Not marked Complete, since something failed; \(markComplete) tries again."
    static let sheetTitle = "Send Finals to Photography Vault?"
    static let sheetBody = "Copies the finals, the XMPs and the Lightroom catalog to this photoshoot's folder on the Photography Vault, beside its originals; each copy is read back to check it. Then the photoshoot is marked Complete. A different copy already there is kept as .bak. Nothing here is moved or deleted."
    static let confirm = "Send and Mark Complete"
    static let help = "Send this photoshoot's finals, XMPs and Lightroom catalog to the Photography Vault, each copy read back to check it, and mark it Complete"
    static let updateHelp = "Copy what changed since (by size and time) to the Photography Vault, keeping the old copies as .bak"

    /// VAULT-COUNT: how many files go (`files`, nil while not known), then the matching's counts, and the unmatched
    /// finals only when there are any. A warning, never a refusal.
    static func confirmation(_ m: FinalsMatching?, files: Int?) -> [String] {
        (files.map { ["Finals to send: " + finalsCount($0, photos: m?.photosExported)] } ?? [])
            + Array(FinalsMatchWords.lines(m, fromRecord: false).prefix(2)).filter { !$0.isEmpty }
    }

    /// VAULT-COUNT: the copy is per file, so the count is of files, a final's alternates (its -bw copy) included; the
    /// photos they are of follow in brackets when that number differs ("126 files (63 photos)").
    static func finalsCount(_ files: Int, photos: Int?) -> String {
        count(files, "file") + (photos.map { $0 > 0 && $0 != files ? " (\(count($0, "photo")))" : "" } ?? "")
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")" }
}

enum VaultCopy {
    struct Outcome: Equatable {
        var refused: String?
        var copied: [String] = []
        /// Replaced, the old copy kept as .bak.
        var replaced: [String] = []
        var unchanged = 0
        var failed: [String] = []
        var catalogSkipped: String?
        var note: String?
        /// Why the run stopped before the end (no room on the Vault).
        var stopped: String?
        /// How many files there were to look at.
        var found = 0

        init(refused: String? = nil) { self.refused = refused }

        var catalogPending: Bool { catalogSkipped != nil || stopped != nil || failed.contains { $0.hasPrefix(LightroomCatalogue.folderName + "/") } }

        var line: String {
            if let refused { return refused }
            var parts = [copied.isEmpty && replaced.isEmpty ? "Nothing new to copy to the Photography Vault" : "Copied \(VaultCopyWords.count(copied.count + replaced.count, "file")) to the Photography Vault"]
            if !replaced.isEmpty { parts.append("\(replaced.count) replaced, the old copies kept as .bak") }
            if unchanged > 0 { parts.append("\(unchanged) unchanged") }
            if !failed.isEmpty { parts.append("\(failed.count) failed: " + failed.prefix(3).joined(separator: ", ") + (failed.count > 3 ? ", and more" : "")) }
            return ([parts.joined(separator: "; ") + "."] + [stopped, catalogSkipped, note].compactMap { $0 }).joined(separator: " ")
        }
    }

    struct Item {
        var source: URL
        var label: String
        var target: URL
        var preview: Bool
    }

    /// What goes where. The catalog only with `catalog`; `ignoringLocks` lists it even while Lightroom's lock files are
    /// there (only to look for changes).
    static func items(_ record: PhotoshootRecord, vaultShoot: URL, catalog: Bool, ignoringLocks: Bool = false) -> (items: [Item], catalogRefusal: String?) {
        var out = finalsFiles(record).map { Item(source: $0.source, label: $0.label, target: vaultShoot.appending(path: $0.label), preview: false) }
        guard !record.photoDumpPath.isEmpty else { return (out, nil) }
        let workbench = URL(fileURLWithPath: record.photoDumpPath, isDirectory: true)
        let originals = vaultShoot.appending(path: "Originals", directoryHint: .isDirectory)
        if let walk = FileManager.default.enumerator(at: workbench, includingPropertiesForKeys: nil) {
            for url in DotNamed.visible(walk) {
                let relative = Ingest.relative(url, in: workbench)
                if relative == LightroomCatalogue.folderName { walk.skipDescendants(); continue }
                guard url.pathExtension.lowercased() == "xmp" || LightCraft.isSuperDenoiseDerived(url), Cleanup.stamp(url)?.regular == true,
                      let target = OriginalPath.safe(relative, in: originals) else { continue }
                out.append(Item(source: url, label: "Originals/" + relative, target: target, preview: false))
            }
        }
        guard catalog else { return (out, nil) }
        let listed = Cleanup.catalogListing(workbench)
        if let refusal = listed.refusal, !ignoringLocks { return (out, refusal) }
        let vaultCatalog = LightroomCatalogue.folder(ofWorkbench: vaultShoot)
        for file in listed.files where !Cleanup.isTransient(file.url.lastPathComponent) {
            guard let target = OriginalPath.safe(file.relative, in: vaultCatalog) else { continue }
            out.append(Item(source: file.url, label: LightroomCatalogue.folderName + "/" + LightroomCatalogue.lightroomName + "/" + file.relative,
                            target: target, preview: Cleanup.isPreview(file.relative)))
        }
        return (out, nil)
    }

    /// The Vault folder a Finals folder's files go to: V2 Finals keeps its name, every other Finals folder (whatever it
    /// is called, the photoshoot's own folder included) goes to Finals.
    static func vaultFinalsName(_ finals: URL) -> String { finals.lastPathComponent == "V2 Finals" ? "V2 Finals" : "Finals" }

    /// VAULT-COUNT: every file the Vault copy takes from the Finals side, by its path there ("Finals/<name>"): each
    /// regular file, so a final's alternates (its -bw copy) each count. A V2 photoshoot sends both folders, each under
    /// its own name, so V2 never lands among V1's files.
    static func finalsFiles(_ record: PhotoshootRecord) -> [(source: URL, label: String)] {
        guard !record.finalsPath.isEmpty else { return [] }
        let finals = URL(fileURLWithPath: record.finalsPath, isDirectory: true)
        let folders = vaultFinalsName(finals) == "V2 Finals"
            ? [(finals, "V2 Finals"), (finals.deletingLastPathComponent().appending(path: "V1 Finals", directoryHint: .isDirectory), "V1 Finals")]
            : [(finals, "Finals")]
        var out: [(source: URL, label: String)] = []
        for (folder, vaultName) in folders {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where !name.hasPrefix(".") {
                let url = folder.appending(path: name)
                // The gallery's sidecar is LightTable's, not a final.
                guard Collages.isListed(url), !isAppFile(url), Cleanup.stamp(url)?.regular == true else { continue }
                out.append((url, vaultName + "/" + name))
            }
        }
        return out
    }

    /// 210-A: LightTable's own records (photoshoot.json, picks.json, finals.json, finals-meta.json, analysis.json and the
    /// rest are all JSON) are never finals. They sit among the finals when the recorded Finals folder is the photoshoot's
    /// own folder with no Finals subfolder (a portfolio photoshoot).
    static func isAppFile(_ url: URL) -> Bool { url.pathExtension.lowercased() == "json" }

    static func same(_ a: Cleanup.Stamp, _ b: Cleanup.Stamp) -> Bool { a.regular && b.regular && a.size == b.size && abs(a.mtime - b.mtime) < 1e-6 }

    /// How many files would be copied or replaced now, by size and time only (nothing hashed). Off the main thread.
    static func changes(_ record: PhotoshootRecord, vaultShoot: URL) -> Int {
        changedLabels(record, vaultShoot: vaultShoot).count
    }

    /// BATCH6: the same files by their path on the Vault ("Finals/<name>", "Originals/<path>.xmp", "Lightroom/..."), for
    /// the Vault page. Read only: stamps on both sides, nothing hashed.
    static func changedLabels(_ record: PhotoshootRecord, vaultShoot: URL) -> [String] {
        items(record, vaultShoot: vaultShoot, catalog: true, ignoringLocks: true).items.filter { item in
            guard let s = Cleanup.stamp(item.source) else { return false }
            return Cleanup.stamp(item.target).map { !same(s, $0) } ?? true
        }.map(\.label)
    }

    /// Renames the file at `target` to `<name>.bak`, or the first free `.bakN`; never over a file.
    static func keepOld(_ target: URL) throws {
        for n in 1...999 {
            let bak = target.deletingLastPathComponent().appending(path: target.lastPathComponent + (n == 1 ? ".bak" : ".bak\(n)"))
            if renamex_np(target.path, bak.path, UInt32(RENAME_EXCL)) == 0 { return }
            if errno != EEXIST { throw Ingest.Failure(message: "the old copy couldn't be kept as .bak (\(String(cString: strerror(errno))))") }
        }
        throw Ingest.Failure(message: "too many .bak copies already")
    }

    /// Off the main thread. The Vault's photoshoot folder must already be there (the originals backup made it).
    static func run(_ record: PhotoshootRecord, vaultShoot: URL, seams: VaultCopySeams, progress: (Int, Int, String) -> Void = { _, _, _ in }) -> Outcome {
        var out = Outcome()
        let lightroom = seams.lightroomRunning()
        let (list, refusal) = items(record, vaultShoot: vaultShoot, catalog: !lightroom)
        out.catalogSkipped = lightroom ? closeLightroomSentence : refusal
        let tag = seams.copy.partialTag ?? UUID().uuidString
        out.found = list.count
        var catalogCopied = false
        for (i, item) in list.enumerated() {
            progress(i, list.count, item.label)
            guard let s = Cleanup.stamp(item.source), s.regular else { out.failed.append("\(item.label) (it can't be read)"); continue }
            var replacing = false
            let there = Cleanup.stamp(item.target)
            if let there, same(s, there) { out.unchanged += 1; continue }
            // Room for the new copy first, so an old copy is never kept as .bak when the new one can't be placed.
            if let free = seams.copy.freeSpace(vaultShoot), s.size > free - Ingest.reserve {
                out.stopped = noRoom(s.size, free)
                break
            }
            if let there {
                guard there.regular else { out.failed.append("\(item.label) (something other than a file is there)"); continue }
                do { try keepOld(item.target) } catch { out.failed.append("\(item.label) (\(error.localizedDescription))"); continue }
                replacing = true
            }
            do {
                try makeFolders(above: item.target, under: vaultShoot)
                if item.preview {
                    try Cleanup.copyBySize(item.source, s, into: item.target, tag: tag, seams: seams.copy)
                } else {
                    _ = try Ingest.copy(item.source, into: item.target, expected: (s.size, s.mtime), tag: tag, source: item.source.deletingLastPathComponent(),
                                        cancel: IngestCancel(), seams: seams.copy, afterWrite: nil, chunkRead: {}, keepMode: true, wrote: { _ in })
                }
                if replacing { out.replaced.append(item.label) } else { out.copied.append(item.label) }
                if item.label.hasPrefix(LightroomCatalogue.folderName + "/") { catalogCopied = true }
            } catch Ingest.Halt.noSpace {
                out.stopped = noRoom(s.size, nil)
                break
            } catch {
                out.failed.append("\(item.label) (\(error.localizedDescription))")
            }
        }
        // A catalogue copied while Lightroom was opened may be torn; the previous copy is kept as .bak.
        if catalogCopied, seams.lightroomRunning() { out.catalogSkipped = VaultCopyWords.lightroomOpened }
        return out
    }

    static func noRoom(_ size: Int64, _ free: Int64?) -> String {
        "Not enough free space on the Photography Vault: the next file needs \(IngestJob.bytes(size)) plus 1 GB kept free" + (free.map { ", and \(IngestJob.bytes($0)) is free" } ?? "") + ". Stopped there; nothing was replaced."
    }

    static let closeLightroomSentence = VaultCopyWords.closeLightroom + "."

    /// Each missing folder between `base` (already there) and the target's own, one level at a time.
    private static func makeFolders(above target: URL, under base: URL) throws {
        // Lexical: standardizing drops /private only for paths that exist.
        let root = VolumeGuard.clean(base.path), parent = VolumeGuard.clean(target.deletingLastPathComponent().path)
        guard parent.hasPrefix(root + "/") else { return }
        var folder = base
        for part in parent.dropFirst(root.count + 1).split(separator: "/") {
            folder = folder.appending(path: String(part), directoryHint: .isDirectory)
            if !PhotoshootPlan.isFolder(folder) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        }
    }
}

extension Library {
    /// The photoshoot's folder on the Vault (beside its originals backup), or why nothing may be written there now.
    func vaultPlace(_ shoot: Photoshoot) -> (folder: URL?, refusal: String?) {
        guard !shoot.isDemo else { return (nil, "Not for the example photoshoot.") }
        guard places.photographyVault != nil, let d = places.backups.first(where: { $0.id == PhotographyVault.destinationID }) else { return (nil, VaultCopyWords.noVault) }
        if let refusal = destinationRefusal(d) { return (nil, refusal) }
        guard let path = BackupIndex.read(in: shoot.folder).destinations[d.id]?.path, !path.isEmpty else { return (nil, VaultCopyWords.notBackedUp) }
        let folder = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
        guard PhotoshootPlan.isFolder(folder) else { return (nil, VaultCopyWords.notBackedUp) }
        return (folder, nil)
    }

    func completePhotoshoot(_ shoot: Photoshoot, seams: VaultCopySeams = VaultCopySeams()) async -> VaultCopy.Outcome {
        await copyToVault(shoot, seams: seams, completing: true)
    }

    func updateVaultCopy(_ shoot: Photoshoot, seams: VaultCopySeams = VaultCopySeams()) async -> VaultCopy.Outcome {
        guard shoot.record.completedAt != nil else { return VaultCopy.Outcome(refused: VaultCopyWords.notComplete) }
        return await copyToVault(shoot, seams: seams, completing: false)
    }

    /// Why the Vault copy can't be made now, or nil; asked again when it runs. MCP-BACKUP asks it before Artemis asks.
    func vaultCopyRefusal(_ shoot: Photoshoot) -> String? {
        guard vaultProgress[shoot.id] == nil else { return VaultCopyWords.busy }
        // MULTI-c review: never while its originals are being migrated to the RAW Workbench.
        if migrating.contains(shoot.id) { return VaultCopyWords.migrating }
        if isCheckedOut(shoot) { return LocalWorkbenchWords.checkedOut(shoot.record.name) }
        if let refusal = vaultPlace(shoot).refusal { return refusal }
        let workbench = shoot.record.photoDumpPath
        if let refusal = workbenchRefusal(workbench) { return refusal }
        guard !workbench.isEmpty, PhotoshootPlan.isFolder(URL(fileURLWithPath: workbench, isDirectory: true)) else { return VaultCopyWords.workbenchUnreachable }
        guard !shoot.record.finalsPath.isEmpty, PhotoshootPlan.isFolder(URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)) else {
            return VaultCopyWords.finalsUnreachable
        }
        return nil
    }

    private func copyToVault(_ shoot: Photoshoot, seams: VaultCopySeams, completing: Bool) async -> VaultCopy.Outcome {
        if let refusal = vaultCopyRefusal(shoot) { return VaultCopy.Outcome(refused: refusal) }
        guard let folder = vaultPlace(shoot).folder else { return VaultCopy.Outcome(refused: VaultCopyWords.notBackedUp) }
        let id = shoot.id, record = shoot.record
        vaultProgress[id] = "Starting…"
        var out = await Task.detached(priority: .utility) {
            VaultCopy.run(record, vaultShoot: folder, seams: seams) { done, total, name in
                Task { @MainActor [weak self] in
                    if self?.vaultProgress[id] != nil { self?.vaultProgress[id] = "Copying \(done + 1) of \(total): \(name)" }
                }
            }
        }.value
        vaultProgress[id] = nil
        // Nothing found while originals are recorded is never "Complete".
        if out.found == 0, !OriginalsIndex.read(in: shoot.folder).isEmpty {
            out.note = VaultCopyWords.nothingFound
            if completing { reloadPhotoshoots(); return out }
        }
        if completing, !out.failed.isEmpty || out.stopped != nil {
            out.note = VaultCopyWords.notMarked
        } else if let problem = PhotoshootRecord.setComplete(completing ? .now : record.completedAt, catalogPending: out.catalogPending, in: shoot.folder) {
            out.note = problem
        }
        reloadPhotoshoots()
        return out
    }

    /// How many files changed since the Vault copy (by size and time), counting a pending catalog as one; 0 while
    /// not Complete or the Vault can't be written to.
    func vaultChanges(_ shoot: Photoshoot) async -> Int {
        guard shoot.record.completedAt != nil, vaultState?.allowsWriting == true, let folder = vaultPlace(shoot).folder else { return 0 }
        let record = shoot.record
        let changed = await Task.detached(priority: .utility) { VaultCopy.changes(record, vaultShoot: folder) }.value
        return changed + (record.vaultCatalogPending && changed == 0 ? 1 : 0)
    }

    /// 209-V: why Update Vault Copy is dimmed, or nil. The same checks the copy itself makes.
    func updateVaultCopyRefusal(_ shoot: Photoshoot) -> String? {
        if shoot.isDemo { return "Not for the example photoshoot." }
        guard shoot.record.completedAt != nil else { return VaultPageButtons.notCompleteYet }
        if let state = vaultState, !state.allowsWriting { return PhotographyVault.guarding(volumeProbe).line(state) }
        return vaultCopyRefusal(shoot)
    }

    /// 209-V: why Mark Not Complete is dimmed, or nil.
    func markNotCompleteRefusal(_ shoot: Photoshoot) -> String? {
        if shoot.isDemo { return "Not for the example photoshoot." }
        guard shoot.record.completedAt != nil else { return "This photoshoot isn't marked Complete, so there is nothing to undo." }
        return vaultProgress[shoot.id] == nil ? nil : VaultCopyWords.busy
    }

    /// Clears the flag only; every copy on the Vault stays.
    func markNotComplete(_ shoot: Photoshoot) -> String? {
        guard !shoot.isDemo else { return "Not for the example photoshoot." }
        let problem = PhotoshootRecord.setComplete(nil, catalogPending: false, in: shoot.folder)
        reloadPhotoshoots()
        return problem
    }
}
