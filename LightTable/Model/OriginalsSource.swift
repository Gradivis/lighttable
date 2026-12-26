//
//  OriginalsSource.swift
//  LightTable
//
//  IMPORT-WB: any Originals folder that is not on the RAW Workbench already is copied in (a local
//  disk included), through the same verified ingest as Add Originals; the folder it came from is only read, never
//  written, moved or deleted. Add an Existing Photoshoot read such a folder in place, with no copy, until now.
//

import Darwin
import Foundation

enum OriginalsSource {
    enum Kind: String, Equatable {
        case workbench, local, network, removable, cloud
    }

    /// What macOS says about a folder; tests use fake ones.
    struct Probe {
        var isCloud: (URL) -> Bool
        var isNetwork: (URL) -> Bool
        var isRemovable: (URL) -> Bool

        static let live = Probe(isCloud: { RawWorkbench.refusal($0, isNetwork: { _ in false }) != nil },
                                isNetwork: OriginalsSource.isNetwork, isRemovable: Library.removableVolume)
    }

    static let networkFileSystems: Set<String> = ["smbfs", "afpfs", "nfs", "webdav", "ftp"]

    /// A volume that says it is not local, or one mounted by a network file system (an SMB share can say it is local).
    static func isNetwork(_ url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false { return true }
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return false }
        let type = withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return networkFileSystems.contains(type)
    }

    /// Cloud and network first, so a share never counts as the Workbench; the Workbench before removable, so its own
    /// drive is never refused.
    static func kind(_ url: URL, workbenchRoots: [URL], probe: Probe = .live) -> Kind {
        if probe.isCloud(url) { return .cloud }
        if probe.isNetwork(url) { return .network }
        if workbenchRoots.contains(where: { Library.isInside(url.path, $0.path) }) { return .workbench }
        if probe.isRemovable(url) { return .removable }
        return .local
    }
}

enum OriginalsCopyWords {
    static func line(from source: URL, into folder: URL) -> String {
        "Copies the originals from \(PhotoshootPlan.shown(source)) into \(PhotoshootPlan.shown(folder)) and checks each copy; \(PhotoshootPlan.shown(source)) is not changed. Only the photos and clips are copied, into folders by capture date: edits and sidecars beside them are not brought across."
    }
    static let noneThere = "There are no photos or video clips in that folder. Nothing was copied."
    static func notCopied(_ why: String) -> String {
        "The photoshoot was added, but its originals were not copied: \(why) Add Originals in the photoshoot copies them."
    }
    static let relocateRefused = "That folder is on a network drive, a card or other removable disk, or in iCloud or a cloud folder, so the originals can't be read and edited there. Relink Originals points at a backup copy, read only; nothing was changed."
}

extension Library {
    /// The RAW Workbench location, the Clients folder, every persona's own folder and its default one in the location.
    var originalsWorkbenchRoots: [URL] {
        var roots = ([places.rawWorkbench, places.photoDumpClientsFolder] + personas.personas.map(\.photoDumpFolder)).compactMap { $0?.url }
        if let location = places.rawWorkbench?.url { roots += personas.personas.map { RawWorkbench.personaFolder($0, in: location) } }
        return roots
    }

    func originalsKind(_ folder: URL) -> OriginalsSource.Kind {
        OriginalsSource.kind(folder, workbenchRoots: originalsWorkbenchRoots, probe: originalsProbe)
    }

    /// Add an Existing Photoshoot's plan with its originals' copy worked out: an Originals folder off the Workbench is
    /// copied into the folder AUTO-RAWWB makes, or the plan is refused when that folder can't be made now.
    func withOriginalsCopy(_ plan: ExistingPhotoshootPlan, kind: OriginalsSource.Kind? = nil) -> ExistingPhotoshootPlan {
        var plan = plan
        plan.copiesOriginals = false
        plan.copyInto = nil
        guard plan.problem == nil, !plan.relists, let originals = plan.originals else { return plan }
        guard (kind ?? originalsKind(originals)) != .workbench else { return plan }
        plan.copiesOriginals = true
        let standIn = PhotoshootRecord(id: UUID().uuidString.lowercased(), name: plan.name, kind: plan.kind, persona: plan.persona.id,
                                       client: plan.client?.id, created: .now, finalsPath: "", photoDumpPath: "", backups: [], galleries: [])
        do {
            let into = try workbenchToMake(for: Photoshoot(folder: plan.folder, record: standIn)).folder
            plan.copyInto = into
            // Checked before anything is written, so a folder that can't be copied from never leaves a photoshoot behind.
            if let refusal = originalsSourceRefusal(originals, shootFolder: plan.folder, into: into, insideOwnFolderAllowed: true) {
                throw ToolError(refusal)
            }
        } catch {
            let why = (error as? ToolError)?.message ?? error.localizedDescription
            plan.problem = why.replacingOccurrences(of: "Nothing was copied.", with: "Nothing will be written.")
        }
        return plan
    }

    /// IMPORT-WB: Add an Existing Photoshoot, worked out again here, then, when its originals are off the Workbench,
    /// the copy of them into it. Returns how many files the copy plans (nil when the originals stay in place).
    func addExistingCopyingOriginals(_ plan: ExistingPhotoshootPlan) async throws -> (PhotoshootRecord, Int?) {
        var kind: OriginalsSource.Kind?
        if let originals = plan.originals { kind = await originalsKindOffMain(originals) }
        let plan = withOriginalsCopy(plan, kind: kind)
        if let problem = plan.problem { throw PhotoshootMaker.Failure(message: problem) }
        let (record, _) = try addExistingPhotoshoot(plan)
        guard plan.copiesOriginals, let originals = plan.originals else { return (record, nil) }
        guard let shoot = photoshoots.first(where: { $0.record.id == record.id }) else {
            throw PhotoshootMaker.Failure(message: OriginalsCopyWords.notCopied("it is not listed."))
        }
        do {
            return (record, try await copyIntoWorkbench(shoot, from: originals, ownFolderAllowed: true))
        } catch {
            throw PhotoshootMaker.Failure(message: OriginalsCopyWords.notCopied((error as? ToolError)?.message ?? error.localizedDescription))
        }
    }

    /// The one way originals come in from a folder that is not the Workbench: Ingest's verified copy (SHA-256 read
    /// back, journal, Stop and Resume) into the photoshoot's RAW Workbench folder, made first when it has none. All the
    /// photos and clips in `source`, or only `files` (one file or a set; each inside `source`). The source is only read.
    /// `ownFolderAllowed`: Add an Existing Photoshoot's Originals folder is often inside the photoshoot's own folder.
    /// `otherWorkbenchAllowed`: copy_originals_named only (MCP-MOVE), reading another photoshoot's working copy.
    @discardableResult
    func copyIntoWorkbench(_ shoot: Photoshoot, from source: URL, files chosen: [URL]? = nil, ownFolderAllowed: Bool = false,
                           otherWorkbenchAllowed: Bool = false) async throws -> Int {
        try artemisIngestCheck(shoot, from: source, ownFolderAllowed: ownFolderAllowed, otherWorkbenchAllowed: otherWorkbenchAllowed)
        let files: [URL]
        if let chosen { files = chosen.filter { Originals.isIngestible($0) && Self.isInside($0.path, source.path) } } else { files = try await originalsToCopy(in: source) }
        guard !files.isEmpty else { throw ToolError(OriginalsCopyWords.noneThere) }
        // Review fix (item 5): a run that stopped part way from another card keeps its Resume: Ingest.run would start a
        // new journal over it.
        let folder = shoot.folder
        let volume = artemisIngestSeams.volumeID(source)
        let held = await Task.detached(priority: .userInitiated) { () -> String? in
            guard let run = IngestJournal.read(in: folder) else { return nil }
            if run.newer { return PhotoshootIngestWords.newerJournal }
            guard run.status.resumable, run.verified < run.rows.count else { return nil }
            // The same card as Ingest.run takes it: label, path, and its volume's UUID when both runs know one.
            if run.card == Ingest.label(of: source), run.source == source.standardizedFileURL.path,
               run.volume == nil || volume == nil || run.volume == volume { return nil }
            return "An import from \(run.card) stopped with \(run.verified.formatted()) of \(run.rows.count.formatted()) files copied and checked, and can be resumed in LightTable. Resume it or end it there first; importing another card now would lose its Resume. Nothing was copied."
        }.value
        if let held { throw ToolError(held) }
        try artemisIngestCheck(shoot, from: source, ownFolderAllowed: ownFolderAllowed, otherWorkbenchAllowed: otherWorkbenchAllowed)
        guard startIngest(files, from: source, into: photoshoot(shoot.id) ?? shoot, seams: artemisIngestSeams) != nil else {
            throw ToolError((ingestRefusal ?? "The import could not start.") + " Nothing was copied.")
        }
        return files.count
    }

    /// The Originals folder's kind of place, read off the main thread (statfs and the volume's keys can wait on a share).
    func originalsKindOffMain(_ folder: URL) async -> OriginalsSource.Kind {
        let (roots, probe) = (originalsWorkbenchRoots, originalsProbe)
        return await Task.detached(priority: .userInitiated) { OriginalsSource.kind(folder, workbenchRoots: roots, probe: probe) }.value
    }
}
