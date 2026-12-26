//
//  Photoshoot.swift
//  LightTable
//
//  Alpha 32: New Photoshoot (docs/PHOTOSHOOT.md). A photoshoot lives in three kinds of
//  place: its Finals and photoshoot.json in the persona's Finals folder, its working copy in the Photo Dump folder, and
//  its Originals at each backup destination. Which folders follow from settings only (the persona's two folders, a
//  Clients folder per place, the list of destinations), never from a name in the code. Create makes only the
//  photoshoot's own folders (plus one client level inside a Clients folder) and never reuses one already there. No
//  card is read here; ingest, the watcher and matching come later.
//

import Foundation
import Observation

/// One place a photoshoot's originals are backed up to: a name, a root folder holding one folder per persona, and an
/// optional Clients folder for client photoshoots. Any number; the list is the app's, not a persona's.
struct BackupDestination: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var root: FolderRef?
    /// Read and kept for compatibility, unused since alpha 51's review (fix 10): client photoshoots are backed up to
    /// `<root>/<persona>/<client>/`.
    var clientsFolder: FolderRef?
    /// Alpha 51: whether the BackupJob may copy to this destination. Off until the user switches it on; a
    /// places.json from before alpha 51 reads as off.
    var enabled = false

    init(id: String = UUID().uuidString.lowercased(), name: String, root: FolderRef?, clientsFolder: FolderRef? = nil, enabled: Bool = false) {
        self.id = id
        self.name = name
        self.root = root
        self.clientsFolder = clientsFolder
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString.lowercased()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        root = try c.decodeIfPresent(FolderRef.self, forKey: .root)
        clientsFolder = try c.decodeIfPresent(FolderRef.self, forKey: .clientsFolder)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    }
}

/// The settings New Photoshoot reads that belong to no one persona, in places.json beside personas.json.
@Observable
final class StoragePlaces {
    var finalsClientsFolder: FolderRef? { didSet { save() } }
    var photoDumpClientsFolder: FolderRef? { didSet { save() } }
    private(set) var backups: [BackupDestination] = [] { didSet { save() } }
    /// The persona each client's last photoshoot was made under, by client id: only ever a suggestion.
    var lastPersona: [String: String] = [:] { didSet { save() } }
    /// No automatic writes: the persona a gallery was opened or dropped with from a persona's Home, by
    /// `Library.pathKey`, for a gallery.json that names none (and is never written for it).
    var galleryPersona: [String: String] = [:] { didSet { save() } }
    /// Alpha 42: where LightCraft and its CLI are, and the control port LightTable starts it with.
    var lightCraft = LightCraftSettings() { didSet { save() } }
    /// Alpha 52: where the RAW Workbench is (local only); set through `setRawWorkbench`.
    private(set) var rawWorkbench: FolderRef? { didSet { save() } }
    /// Alpha 63: the volume UUID of the drive the location is on, recorded when it is set while that drive is mounted.
    private(set) var rawWorkbenchVolumeUUID: String? { didSet { save() } }
    /// Alpha 63 (slice H): the Photography Vault, the long-term backup drive, and its volume UUID once seen connected.
    /// Set through `setPhotographyVault`, which keeps the matching backup destination (`PhotographyVault.destinationID`).
    private(set) var photographyVault: FolderRef? { didSet { save() } }
    private(set) var photographyVaultVolumeUUID: String? { didSet { save() } }
    @ObservationIgnored let folder: URL
    @ObservationIgnored private var loading = true
    /// Alpha 47: false when places.json may not be written over.
    @ObservationIgnored private(set) var writable = true
    /// Alpha 55: places.json is still downloading from iCloud: nothing from it is known yet (not even the backup folders
    /// Batch Delete must never touch), and nothing is written until `readAgainIfNotReady` has read it.
    private(set) var notReady = false

    var url: URL { folder.appending(path: "places.json") }

    private struct File: Codable {
        var version = 1
        var finalsClientsFolder: FolderRef?
        var photoDumpClientsFolder: FolderRef?
        var backups: [BackupDestination]?
        var lastPersona: [String: String]?
        var galleryPersona: [String: String]?
        var lightCraft: LightCraftSettings?
        var rawWorkbenchLocation: FolderRef?
        var rawWorkbenchVolumeUUID: String?
        var photographyVaultLocation: FolderRef?
        var photographyVaultVolumeUUID: String?
    }

    init(folder: URL = AppSettings.defaultFolder) {
        self.folder = folder
        // Alpha 47: a places.json that can't be read, or is from a newer LightTable, is read as well as it can be and
        // never written over.
        notReady = JSONFile.stillDownloading(url)
        load(notReady ? nil : try? Data(contentsOf: url))
        loading = false
    }

    /// Opening places.json, at launch or (alpha 55) once it has come down: the same rules either way.
    private func load(_ data: Data?) {
        writable = JSONFile.storeWritable(url, current: 1)
        if !notReady, let data, let file = try? JSONDecoder().decode(File.self, from: data) {
            apply(file)
        } else if !JSONFile.isBlank(url) {
            writable = false
        }
    }

    private func apply(_ file: File) {
        finalsClientsFolder = file.finalsClientsFolder
        photoDumpClientsFolder = file.photoDumpClientsFolder
        backups = file.backups ?? []
        lastPersona = file.lastPersona ?? [:]
        galleryPersona = file.galleryPersona ?? [:]
        lightCraft = file.lightCraft ?? LightCraftSettings()
        rawWorkbench = file.rawWorkbenchLocation
        rawWorkbenchVolumeUUID = file.rawWorkbenchVolumeUUID
        photographyVault = file.photographyVaultLocation
        photographyVaultVolumeUUID = file.photographyVaultVolumeUUID
    }

    /// Alpha 55: once places.json has come down from iCloud, it is read off the main thread and shown as it is.
    @MainActor
    func readAgainIfNotReady() async {
        guard notReady else { return }
        let url = url
        let read = await Task.detached(priority: .userInitiated) { () -> (still: Bool, data: Data?) in
            JSONFile.stillDownloading(url) ? (true, nil) : (false, try? Data(contentsOf: url))
        }.value
        guard notReady, !read.still else { return }
        notReady = false
        loading = true
        defer { loading = false }
        load(read.data)
    }

    func save() {
        guard !loading else { return }
        guard writable, !notReady else { return SaveNotice.shared.refused("places.json") }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = File(finalsClientsFolder: finalsClientsFolder, photoDumpClientsFolder: photoDumpClientsFolder,
                        backups: backups, lastPersona: lastPersona,
                        galleryPersona: galleryPersona.isEmpty ? nil : galleryPersona, lightCraft: lightCraft, rawWorkbenchLocation: rawWorkbench,
                        rawWorkbenchVolumeUUID: rawWorkbenchVolumeUUID, photographyVaultLocation: photographyVault,
                        photographyVaultVolumeUUID: photographyVaultVolumeUUID)
        // Alpha 47: through JSONFile, so keys a newer LightTable added (at any level) are kept.
        do { try JSONFile.write(file, to: url, version: 1) } catch { SaveNotice.shared.refused("places.json") }
    }

    /// Alpha 52: nil when set, else why the folder can't be the RAW Workbench (and the old setting stays).
    @discardableResult
    func setRawWorkbench(_ folder: URL?, isNetwork: (URL) -> Bool = RawWorkbench.isNetwork, probe: VolumeProbe = .live) -> String? {
        guard let folder else { rawWorkbench = nil; rawWorkbenchVolumeUUID = nil; return nil }
        if let refusal = RawWorkbench.refusal(folder, isNetwork: isNetwork) { return refusal }
        // Alpha 63: a folder under /Volumes is taken only on a real drive on this Mac, whose UUID is then recorded.
        let guarding = VolumeGuard(name: RawWorkbench.name, probe: probe)
        if let refusal = guarding.refusal(folder.path, recorded: nil) { return refusal }
        rawWorkbenchVolumeUUID = guarding.uuidToRecord(folder.path)
        rawWorkbench = FolderRef(folder)
        return nil
    }

    /// Slice H: sets (nil: forgets) the Photography Vault. Taken while its drive is not connected (path only, no UUID);
    /// refused when a plain folder or another drive stands at that path. Its backup destination follows it, switched on.
    @discardableResult
    func setPhotographyVault(_ folder: URL?, probe: VolumeProbe = .live) -> String? {
        let id = PhotographyVault.destinationID
        guard let folder else {
            photographyVault = nil
            photographyVaultVolumeUUID = nil
            backups.removeAll { $0.id == id }
            return nil
        }
        let guarding = PhotographyVault.guarding(probe)
        if guarding.state(of: folder.path, recorded: nil) == .wrongVolume { return guarding.refusal(folder.path, recorded: nil) }
        photographyVaultVolumeUUID = guarding.uuidToRecord(folder.path)
        photographyVault = FolderRef(folder)
        let destination = BackupDestination(id: id, name: PhotographyVault.name, root: FolderRef(folder), enabled: true)
        if let at = backups.firstIndex(where: { $0.id == id }) { backups[at] = destination } else { backups.append(destination) }
        return nil
    }

    /// Slice H: records the Vault's UUID the first time it is seen connected with none recorded. True when written.
    @discardableResult
    func confirmPhotographyVault(probe: VolumeProbe = .live) -> Bool {
        guard let path = photographyVault?.path, photographyVaultVolumeUUID == nil,
              let uuid = PhotographyVault.guarding(probe).uuidToRecord(path) else { return false }
        photographyVaultVolumeUUID = uuid
        return true
    }

    /// Alpha 64: a real local drive other than the recorded one is at the Vault's path (never a stand-in folder).
    func canReplacePhotographyVaultDrive(probe: VolumeProbe = .live) -> Bool {
        guard let path = photographyVault?.path, let recorded = photographyVaultVolumeUUID else { return false }
        let guarding = PhotographyVault.guarding(probe)
        return guarding.state(of: path, recorded: recorded) == .wrongVolume && guarding.uuidToRecord(path) != nil
    }

    /// Alpha 64: only on his confirm, records the drive now at the Vault's path as the Vault. Nil when done.
    func replacePhotographyVaultDrive(probe: VolumeProbe = .live) -> String? {
        guard canReplacePhotographyVaultDrive(probe: probe), let path = photographyVault?.path,
              let uuid = PhotographyVault.guarding(probe).uuidToRecord(path) else {
            return "The drive at the Photography Vault's place is not a different drive that can be used, so nothing was changed."
        }
        photographyVaultVolumeUUID = uuid
        return nil
    }

    /// Review fix 5: the Clients folder for the RAW Workbench, refused like the location.
    @discardableResult
    func setPhotoDumpClientsFolder(_ folder: URL?, isNetwork: (URL) -> Bool = RawWorkbench.isNetwork, isUbiquitous: (URL) -> Bool = RawWorkbench.isUbiquitous) -> String? {
        guard let folder else { photoDumpClientsFolder = nil; return nil }
        if let refusal = RawWorkbench.refusal(folder, isNetwork: isNetwork, isUbiquitous: isUbiquitous) { return refusal }
        photoDumpClientsFolder = FolderRef(folder)
        return nil
    }

    @discardableResult
    func addBackup(name: String, root: FolderRef, clientsFolder: FolderRef? = nil) -> BackupDestination {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = BackupDestination(name: trimmed.isEmpty ? root.url.lastPathComponent : trimmed, root: root,
                                            clientsFolder: clientsFolder)
        backups.append(destination)
        return destination
    }

    func updateBackup(_ destination: BackupDestination) {
        guard let at = backups.firstIndex(where: { $0.id == destination.id }) else { return }
        backups[at] = destination
    }

    /// Forgets the destination; nothing on it is touched.
    func removeBackup(_ id: String) { backups.removeAll { $0.id == id } }

    /// Mounted network volumes that no destination uses yet, offered as a one-click Add. Never added by itself.
    func suggestedVolumes(mounted: [URL] = StoragePlaces.mountedVolumes(), isNetwork: (URL) -> Bool = StoragePlaces.isNetwork) -> [URL] {
        let used = backups.compactMap { $0.root?.url.standardizedFileURL.path }
        return mounted.filter { volume in
            let path = volume.standardizedFileURL.path
            return isNetwork(volume) && !used.contains { $0 == path || $0.hasPrefix(path + "/") }
        }
    }

    static func mountedVolumes() -> [URL] {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []
    }

    static func isNetwork(_ volume: URL) -> Bool {
        (try? volume.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
    }
}

/// A photoshoot's folder name: what was typed, less only what a folder name cannot hold.
enum PhotoshootName {
    static func clean(_ typed: String) -> String {
        var name = typed.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: ":", with: "")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name
    }

    /// Alpha 39: why a photoshoot's name can't be its folder's name as typed, or nil when it can.
    static func problem(_ name: String) -> String? {
        if name.isEmpty { return "Type a name for the photoshoot." }
        if name.contains("/") || name.contains(":") { return "A folder name can't hold / or :. Type the name without them." }
        if name.hasPrefix(".") { return "A name starting with a dot would make a hidden folder. Type the name without it." }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "The name holds a character a folder name can't. Type it again."
        }
        return nil
    }
}

/// Where Create will make each of a photoshoot's folders, and whether it can. Worked out from the settings and what is
/// on disk now; nothing is written.
struct PhotoshootPlan {
    enum State: Equatable {
        case willCreate
        /// The photoshoot's folder is already there: refused, never reused.
        case exists
        /// The folder it goes in has not been chosen.
        case notSet
        /// The folder it goes in is chosen but cannot be reached now (an unmounted drive). Refused for Finals and the
        /// working copy; a backup destination is queued instead (`offline`).
        case unreachable
        case offline
        /// A folder above the photoshoot is missing and is not LightTable's to make (a persona's folder on a destination).
        case missingParent
    }

    enum Kind: Equatable {
        case finals, photoDump, backup(BackupDestination)
    }

    struct Place: Identifiable, Equatable {
        let kind: Kind
        let label: String
        /// The photoshoot's own folder, when its place is known.
        let folder: URL?
        /// The client's folder inside a Clients folder, when it is not there yet: the one level above the photoshoot
        /// Create may make.
        let clientFolderToMake: URL?
        let state: State
        /// The folder that is missing, for `missingParent`, or the root that is unset or unreachable.
        let blocker: URL?

        var id: String {
            switch kind {
            case .finals: "finals"
            case .photoDump: "photoDump"
            case let .backup(d): "backup." + d.id
            }
        }

        var originals: URL? { folder?.appending(path: "Originals", directoryHint: .isDirectory) }
        var refuses: Bool {
            if case .backup = kind { return state == .exists }
            return ![.willCreate, .offline].contains(state)
        }
    }

    let name: String
    let kind: GalleryType
    let persona: Persona
    let client: Client?
    let finals: Place
    let photoDump: Place
    let backups: [Place]
    /// Why Create is not possible, in a sentence, or nil when it is.
    let problem: String?

    /// Alpha 39: the folder the photoshoot's own folder goes in: the persona's Finals folder (or the client's folder in
    /// the Finals Clients folder), or another location chosen in the sheet.
    let location: URL?

    var finalsFolder: URL { (finals.folder ?? URL(fileURLWithPath: "/")).appending(path: "Finals", directoryHint: .isDirectory) }
    var places: [Place] { [finals, photoDump] + backups }

    /// Alpha 39: every folder and file Create will make, absolute, in the order it makes them. Empty while Create is refused.
    var creates: [URL] {
        guard problem == nil, let shoot = finals.folder, let dump = photoDump.folder else { return [] }
        // MCP slice 1 review: the RAW Workbench folder first and photoshoot.json last, as PhotoshootMaker.create makes them.
        // Alpha 52: no Catalogue here; it is made in the RAW Workbench after the first ingest.
        var out = [photoDump.clientFolderToMake].compactMap { $0 } + [dump]
        out += [finals.clientFolderToMake].compactMap { $0 } + [shoot, finalsFolder,
                                                                // Alpha 62: made empty beside Finals.
                                                                Collages.folder(in: shoot), VideosFolder.folder(in: shoot)]
        // Nothing on a backup destination: the BackupJob makes the photoshoot's own folder there when it first runs.
        out.append(shoot.appending(path: PhotoshootRecord.fileName))
        return out
    }

    /// The folder a client's photoshoots go in inside each Clients folder: their client folder's name, or their name.
    static func clientFolderName(_ client: Client) -> String {
        if let folder = client.folder { return folder.lastPathComponent }
        let name = PhotoshootName.clean(client.name)
        return name.isEmpty ? client.id : name
    }

    /// The persona's folder name on a backup destination: its Finals folder's, so the two places mirror each other.
    static func personaFolderName(_ persona: Persona) -> String {
        persona.finalsFolder?.url.lastPathComponent ?? PhotoshootName.clean(persona.name)
    }

    /// `location`, when given, is where the photoshoot's own folder goes instead of the persona's Finals folder (or the
    /// client's folder in the Finals Clients folder); the working copy and the backups are placed as always.
    static func make(name typed: String, kind: GalleryType, persona: Persona, client: Client?, places: StoragePlaces,
                     location: URL? = nil, destinations: [Place]? = nil, workbench: URL? = nil) -> PhotoshootPlan {
        // Alpha 39: kept as typed (outer spaces aside); a name a folder can't take is refused, never quietly changed.
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let nameProblem = PhotoshootName.problem(name)
        let usable = nameProblem == nil ? name : ""
        let clientName = client.map(clientFolderName)
        let personaName = persona.name.isEmpty ? "this persona" : persona.name

        func place(_ kind: Kind, _ label: String, root: FolderRef?, below: String? = nil, queue: Bool = false, clientLevel: Bool = true) -> Place {
            guard let root else { return Place(kind: kind, label: label, folder: nil, clientFolderToMake: nil, state: .notSet, blocker: nil) }
            var base = root.url
            var clientToMake: URL?
            if let clientName, clientLevel {
                // Alpha 51: on a destination a client's photoshoot goes <persona>/<client>/ (review fix 10: always).
                if let below { base = base.appending(path: below, directoryHint: .isDirectory) }
                base = base.appending(path: clientName, directoryHint: .isDirectory)
                if !Self.isFolder(base), !queue { clientToMake = base }
            } else if let below {
                base = base.appending(path: below, directoryHint: .isDirectory)
            }
            let folder = usable.isEmpty ? nil : base.appending(path: usable, directoryHint: .isDirectory)
            if !root.exists {
                return Place(kind: kind, label: label, folder: folder, clientFolderToMake: clientToMake,
                             state: queue ? .offline : .unreachable, blocker: root.url)
            }
            // Review fix 11: on a destination, a missing persona or client folder is said for client photoshoots too.
            if queue, let below, clientName != nil {
                let persona = root.url.appending(path: below, directoryHint: .isDirectory)
                if !Self.isFolder(persona) { return Place(kind: kind, label: label, folder: folder, clientFolderToMake: nil, state: .missingParent, blocker: persona) }
                if !Self.isFolder(base) { return Place(kind: kind, label: label, folder: folder, clientFolderToMake: nil, state: .missingParent, blocker: base) }
            }
            if clientName == nil, below != nil, !Self.isFolder(base) {
                return Place(kind: kind, label: label, folder: folder, clientFolderToMake: nil, state: .missingParent, blocker: base)
            }
            let taken = folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            return Place(kind: kind, label: label, folder: folder, clientFolderToMake: clientToMake,
                         state: taken ? .exists : .willCreate, blocker: nil)
        }

        let withClient = client != nil
        let finalsRoot = location.map(FolderRef.init) ?? (withClient ? places.finalsClientsFolder : persona.finalsFolder)
        let finals = place(.finals, "Finals", root: finalsRoot, clientLevel: location == nil)
        let shownLocation = location ?? finalsRoot.map { root in clientName.map { root.url.appending(path: $0, directoryHint: .isDirectory) } ?? root.url }
        var photoDump = place(.photoDump, RawWorkbench.name, root: withClient ? places.photoDumpClientsFolder : persona.photoDumpFolder)
        // Alpha 52: a persona with no RAW Workbench folder of its own uses <location>/<persona name>, made by Create
        // (that one level, inside a location that is there) when it is not there yet.
        if !withClient, persona.photoDumpFolder == nil, let location = places.rawWorkbench, location.exists {
            let personaFolder = RawWorkbench.personaFolder(persona, in: location.url)
            if Self.isFolder(personaFolder) {
                photoDump = place(.photoDump, RawWorkbench.name, root: FolderRef(personaFolder))
            } else {
                let folder = usable.isEmpty ? nil : personaFolder.appending(path: usable, directoryHint: .isDirectory)
                photoDump = Place(kind: .photoDump, label: RawWorkbench.name, folder: folder, clientFolderToMake: personaFolder, state: .willCreate, blocker: nil)
            }
        }
        // MCP slice 1: `workbench`, when given, is the photoshoot's own RAW Workbench folder (create_photoshoot's
        // originals_folder): made by Create inside a folder that is there, and refused when it is there already.
        if let workbench {
            let parent = workbench.deletingLastPathComponent()
            let state: State = FileManager.default.fileExists(atPath: workbench.path) ? .exists : Self.isFolder(parent) ? .willCreate : .missingParent
            photoDump = Place(kind: .photoDump, label: RawWorkbench.name, folder: workbench, clientFolderToMake: nil, state: state,
                              blocker: state == .missingParent ? parent : nil)
        }
        // Review fix F4 (alpha 52): New Photoshoot works the destinations out off the main thread and passes them in.
        let backups = destinations ?? destinationPlaces(name: typed, persona: persona, client: client, destinations: places.backups)

        func why(_ p: Place) -> String? {
            let clients = "the Clients folder for \(p.kind == .finals ? "Finals" : p.kind == .photoDump ? "the RAW Workbench" : p.label)"
            let shown = (p.folder ?? p.blocker).map(Self.shown) ?? ""
            // A destination that is not set up for this photoshoot, or offline, is a plain fact, never a reason to stop;
            // only a folder already there is (never reused).
            if case .backup = p.kind, p.state != .exists { return nil }
            switch p.state {
            case .willCreate, .offline: return nil
            case .notSet:
                switch p.kind {
                case .finals, .photoDump:
                    return withClient ? "Choose \(clients) first."
                        : p.kind == .finals ? "Choose \(personaName)'s Finals folder first."
                        : "Choose \(personaName)'s RAW Workbench folder, or set the RAW Workbench location, first."
                case .backup: return nil
                }
            case .unreachable: return "\(p.label == "Finals" ? "The Finals folder" : "The RAW Workbench folder") can't be reached right now: \(shown)."
            case .exists: return "\"\(name)\" is already there (\(shown)). Choose another name; LightTable never reuses a folder."
            case .missingParent:
                return "\(p.label) has no folder named \"\(p.blocker?.lastPathComponent ?? "")\". Make it in Finder first: LightTable only makes the photoshoot's own folders."
            }
        }

        var problem: String?
        if let nameProblem {
            problem = nameProblem
        } else {
            problem = ([finals, photoDump] + backups).lazy.compactMap(why).first
            let folders = ([finals, photoDump] + backups).compactMap { $0.folder?.standardizedFileURL.path }
            if problem == nil, Set(folders).count != folders.count {
                problem = "Two of the places below are the same folder. Give each its own in Settings."
            }
        }
        return PhotoshootPlan(name: name, kind: kind, persona: persona, client: client, finals: finals, photoDump: photoDump,
                              backups: backups, problem: problem, location: shownLocation)
    }

    /// Alpha 52 (review fix F4): the backup destinations' places alone, for New Photoshoot to work out off the main thread.
    nonisolated static func destinationPlaces(name typed: String, persona: Persona, client: Client?, destinations: [BackupDestination],
                                              isFolder: (URL) -> Bool = PhotoshootPlan.isFolder) -> [Place] {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let usable = PhotoshootName.problem(name) == nil ? name : ""
        let clientName = client.map(clientFolderName)
        let below = personaFolderName(persona)
        return destinations.map { d in
            // Review fix 10 (his layout): <root>/<persona>/<client>/; a destination's `clientsFolder` is no longer used.
            guard let root = d.root else { return Place(kind: .backup(d), label: d.name, folder: nil, clientFolderToMake: nil, state: .notSet, blocker: nil) }
            let persona = root.url.appending(path: below, directoryHint: .isDirectory)
            let base = clientName.map { persona.appending(path: $0, directoryHint: .isDirectory) } ?? persona
            let folder = usable.isEmpty ? nil : base.appending(path: usable, directoryHint: .isDirectory)
            func place(_ state: State, _ blocker: URL?) -> Place {
                Place(kind: .backup(d), label: d.name, folder: folder, clientFolderToMake: nil, state: state, blocker: blocker)
            }
            guard isFolder(root.url) else { return place(.offline, root.url) }
            // Review fix 11: a missing persona or client folder is said, for client photoshoots too.
            if !isFolder(persona) { return place(.missingParent, persona) }
            if !isFolder(base) { return place(.missingParent, base) }
            return place(folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false ? .exists : .willCreate, nil)
        }
    }

    nonisolated static func checkDestinations(name: String, persona: Persona, client: Client?, destinations: [BackupDestination],
                                              isFolder: @escaping @Sendable (URL) -> Bool = { PhotoshootPlan.isFolder($0) }) async -> [Place] {
        await Task.detached(priority: .userInitiated) {
            destinationPlaces(name: name, persona: persona, client: client, destinations: destinations, isFolder: isFolder)
        }.value
    }

    /// The persona New Photoshoot shows once a client is chosen: the one the person picked, else the client's
    /// last-used persona, else their folder's, else the one already shown.
    static func persona(for client: Client?, current: String?, picked: Bool, places: StoragePlaces) -> String? {
        guard !picked, let client else { return current }
        return places.lastPersona[client.id] ?? client.persona ?? current
    }

    static func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }

    /// A path as the sheet shows it, with the home folder as ~.
    static func shown(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

/// photoshoot.json, beside a photoshoot's Finals folder (docs/PHOTOSHOOT.md). Written key by key from an allow-list,
/// read tolerantly. It names no photo: only the photoshoot, its places and its galleries.
struct PhotoshootRecord: Equatable {
    static let fileName = "photoshoot.json"
    /// Alpha 47: the version this LightTable writes (docs/DATA-COMPATIBILITY.md).
    static let currentVersion = 1

    enum BackupState: String { case pending, copying, verified, failed }

    struct Backup: Equatable {
        var destination: String
        var name: String
        var path: String
        var state: BackupState
        var folderCreated: Bool
    }

    struct GalleryLink: Equatable {
        /// Relative to the photoshoot's folder.
        var folder: String
        var sidecar: String

        /// The link to a gallery of the folder at `relative` ("." for the photoshoot's own folder).
        static func of(_ relative: String) -> GalleryLink {
            GalleryLink(folder: relative, sidecar: relative == "." ? Gallery.sidecarName : relative + "/" + Gallery.sidecarName)
        }

        /// `folder` relative to the photoshoot's folder `shoot`, as `galleries` records it, or nil when it is not inside it.
        static func relative(_ folder: URL, in shoot: URL) -> String? {
            let base = shoot.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            let inner = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard inner.starts(with: base) else { return nil }
            let rest = inner.dropFirst(base.count)
            return rest.isEmpty ? "." : rest.joined(separator: "/")
        }
    }

    /// FIN3: adds `link` to photoshoot.json's galleries (Send finals to gallery), keeping every other key and every
    /// gallery entry already there. Nil when done, else one sentence and nothing written.
    static func linkGallery(_ link: GalleryLink, in folder: URL) -> String? {
        do {
            try JSONFile.write(RecordStore.url(fileName, in: folder), version: currentVersion) { old in
                var out = old
                var entries = (old["galleries"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
                if !entries.contains(where: { $0["folder"] as? String == link.folder }) {
                    entries.append(["folder": link.folder, "sidecar": link.sidecar])
                }
                out["galleries"] = entries
                return out
            }
            return nil
        } catch {
            return "The gallery couldn't be linked in \(fileName): \(error.localizedDescription)"
        }
    }

    var version = 1
    var id: String
    var name: String
    var kind: GalleryType
    var persona: String
    var client: String?
    var created: Date
    var finalsPath: String
    var photoDumpPath: String
    var backups: [Backup]
    var galleries: [GalleryLink]
    var notes = ""
    /// Reserved for content ratings (a later slice, set by hand only): none, nudity, sexual, explicit, or nil for not
    /// set. Written as null; nothing reads it yet.
    var content: String?
    static let contentLevels = ["none", "nudity", "sexual", "explicit"]
    /// Alpha 45: `lightroom.catalog`, the absolute path of the Lightroom catalog (`.lrcat`) this photoshoot belongs to,
    /// or nil. Only ever a path: LightTable never opens, reads or writes the catalog. Not in `json`, so a rewrite of
    /// the record keeps it; set only by `linkLightroomCatalog`.
    var lightroomCatalog: String?
    /// Alpha 48: `featured`, the image the user chose for the card (`FeaturedImage.stored`), or nil for the default. Like
    /// `lightroomCatalog`, not in `json`, so a rewrite of the record keeps it; set only by `FeaturedImage.set`.
    var featured: String?
    /// Alpha 51: `previousOriginals`, the originals locations this photoshoot was relinked away from, oldest first, each
    /// with the date it stopped being used. Not in `json`, so a rewrite keeps it; set only by `Relink`. Non-empty means
    /// `photoDumpPath` is a relinked folder read in place (read-only), not the working copy.
    var previousOriginals: [PreviousOriginals] = []
    var originalsRelinked: Bool { !previousOriginals.isEmpty }
    /// Alpha 58: `category`, `{"name", "subgroup"}`, the photoshoot's category within its Type (`kind`), from its
    /// persona's list. Like `lightroomCatalog`, not in `json`, so a rewrite keeps it; set only by `setCategory`.
    var category: Category?
    /// Alpha 58: `category` holds something of another shape (another tool's), so `setCategory` leaves it as it is.
    var categoryOtherShape = false
    /// Alpha 64: `completedAt`, when Mark Complete copied the photoshoot to the Photography Vault, and
    /// `vaultCatalogPending`, true while its Lightroom catalog is not there yet. Not in `json`; set only by `setComplete`.
    var completedAt: Date?
    var vaultCatalogPending = false
    /// Slice S6: `shootDay`, the date of the shoot as `yyyy-MM-dd` (typed in New Photoshoot, else the commonest capture day
    /// of its originals), or nil. Not in `json`; set only by `setShootDay`.
    var shootDay: String?
    /// LT-PHOTOSHOOT-RENAME: `aliases`, every name the photoshoot had before, oldest first, never the current one; and
    /// `slug`, the web name the rename gave it. Not in `json`, so a rewrite keeps them; `aliases` is set only by `setName`.
    var aliases: [String] = []
    var slug: String?

    /// Every name it answers to: its name, then its aliases.
    var names: [String] { [name] + aliases }

    /// Records (with nil, clears) the date of shoot, keeping every other key. Nil when done, else one sentence.
    static func setShootDay(_ day: String?, in folder: URL) -> String? {
        do {
            try JSONFile.write(RecordStore.url(fileName, in: folder), version: currentVersion) { old in
                var out = old
                out["shootDay"] = day
                return out
            }
            return nil
        } catch {
            return "The photoshoot date couldn't be recorded:\(error.localizedDescription)"
        }
    }

    /// Alpha 64: records (with nil, clears) Complete, keeping every other key. Nil when done, else one sentence.
    static func setComplete(_ date: Date?, catalogPending: Bool, in folder: URL) -> String? {
        do {
            try JSONFile.write(RecordStore.url(fileName, in: folder), version: currentVersion) { old in
                var out = old
                out["completedAt"] = date.map(stamp)
                out["vaultCatalogPending"] = date != nil && catalogPending ? true : nil
                return out
            }
            return nil
        } catch {
            return "Complete couldn't be recorded: \(error.localizedDescription)"
        }
    }

    struct Category: Equatable, Hashable {
        var name: String
        var subgroup: String?
    }

    /// The Type as shown: the kind, then the category and sub-group when there are any.
    var typeLabel: String { ([kind.label] + [category?.name, category?.subgroup].compactMap { $0 }).joined(separator: " · ") }

    struct PreviousOriginals: Equatable {
        var path: String
        var until: Date
    }

    /// Records (or, with nil, removes) the photoshoot's Lightroom catalog in its photoshoot.json, keeping every other
    /// key and anything else under `lightroom`. Nil when done, else one sentence and nothing written.
    static func linkLightroomCatalog(_ path: String?, in folder: URL) -> String? {
        if let path {
            let name = (path as NSString).lastPathComponent
            if path.contains("\n") || path.contains("\r") { return "\(name) has a line break in its name, so nothing was linked." }
            guard path.hasPrefix("/"), (path as NSString).pathExtension.lowercased() == "lrcat" else {
                return "\(name) isn't a Lightroom catalog (a file ending .lrcat), so nothing was linked."
            }
        }
        do {
            try JSONFile.write(RecordStore.url(fileName, in: folder), version: currentVersion) { old in
                var out = old
                var lightroom = old["lightroom"] as? [String: Any] ?? [:]
                lightroom["catalog"] = path
                out["lightroom"] = lightroom.isEmpty ? nil : lightroom
                return out
            }
            return nil
        } catch let error as JSONFile.Unreadable {
            return "The Lightroom catalog couldn't be recorded: \(error.localizedDescription)."
        } catch {
            return "The Lightroom catalog couldn't be recorded: \(error.localizedDescription)"
        }
    }

    /// Alpha 58: records (with nil, clears) the photoshoot's category and sub-group in its photoshoot.json, keeping every
    /// other key and anything else under `category`. Nil when done, else one sentence and nothing written.
    static func setCategory(_ category: Category?, in folder: URL) -> String? {
        do {
            try JSONFile.write(RecordStore.url(fileName, in: folder), version: currentVersion) { old in
                let found = old["category"]
                guard found == nil || found is NSNull || found is [String: Any] else { throw CategoryOtherShape() }
                var entry = found as? [String: Any] ?? [:]
                entry["name"] = category?.name
                entry["subgroup"] = category?.subgroup
                var out = old
                out["category"] = entry.isEmpty ? nil : entry
                return out
            }
            return nil
        } catch is CategoryOtherShape {
            return "photoshoot.json's category was written by another tool in another shape, so it was left as it is."
        } catch {
            return "The category couldn't be recorded: \(error.localizedDescription)"
        }
    }

    private struct CategoryOtherShape: Error {}

    static let sentToLightroomRefusal = "This photoshoot has been sent to Lightroom Classic, whose collection is named after it, so renaming it would leave that collection behind. The name was not changed."

    static func sentToLightroom(_ folder: URL) -> Bool {
        let handoff = folder.appending(path: Lightroom.fileName)
        return FileManager.default.fileExists(atPath: handoff.path) || JSONFile.isEvicted(handoff)
    }

    /// Renames the photoshoot's record: writes only `name` in its photoshoot.json (every other key kept), keeping a copy
    /// of the exact bytes it replaces beside it (made inside the coordinated write, and removed again if that write fails).
    /// Never renames or moves a folder or a file. The name is trimmed; the same name (after NFC) is a silent no-op.
    /// Refused once the photoshoot has been sent to Lightroom: its collection is named after the record. Nil when done or
    /// unchanged, else one sentence and nothing written. `afterCopy` is a test seam.
    static func setName(_ typed: String, in folder: URL, now: Date = .now, afterCopy: () throws -> Void = {}) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = PhotoshootName.problem(name) { return problem }
        let url = RecordStore.url(fileName, in: folder)
        guard let old = JSONFile.read(url) else { return "photoshoot.json can't be read now, so the name was not changed." }
        if let refusal = JSONFile.refusal(old, name: fileName, current: currentVersion) { return "\(refusal.localizedDescription)." }
        if (old["name"] as? String)?.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping { return nil }
        if sentToLightroom(folder) { return Self.sentToLightroomRefusal }
        var copy: URL?
        do {
            try JSONFile.write(url, version: currentVersion) { old in
                copy = try Relink.keepCopy(of: folder, before: "rename", now: now)
                try afterCopy()
                var out = old
                out["name"] = name
                out["aliases"] = Self.aliases(after: old, renamedTo: name)
                return out
            }
            return nil
        } catch {
            if let copy { try? FileManager.default.removeItem(at: copy) }
            return "The name couldn't be changed: \(error.localizedDescription)."
        }
    }

    /// LT-PHOTOSHOOT-RENAME (as PersonaRegistry.changeID keeps an old key): the old name joins the aliases, and the new
    /// name leaves them if it was one, so a photoshoot can take back an earlier name. Nil when none are left.
    static func aliases(after old: [String: Any], renamedTo name: String) -> [String]? {
        let key = { (s: String) in s.precomposedStringWithCanonicalMapping.lowercased() }
        var list = (old["aliases"] as? [Any] ?? []).compactMap { $0 as? String }
        if let previous = old["name"] as? String, !previous.isEmpty, !list.contains(where: { key($0) == key(previous) }) { list.append(previous) }
        list.removeAll { key($0) == key(name) }
        return list.isEmpty ? nil : list
    }

    /// `category` as read: an object's `name` (and `subgroup`), or a plain name another tool wrote, which is shown
    /// but never written over.
    private static func readCategory(_ value: Any?) -> (category: Category?, otherShape: Bool) {
        func text(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch value {
        case nil, is NSNull: return (nil, false)
        case let o as [String: Any]: return (text(o["name"]).map { Category(name: $0, subgroup: text(o["subgroup"])) }, false)
        case let s as String: return (text(s).map { Category(name: $0) }, true)
        default: return (nil, true)
        }
    }

    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// 207-A: `finalsPath` as photoshoot.json records it, when that is the photoshoot's own folder and its `Finals`
    /// subfolder is read as the Finals folder instead (`resolvingFinals`); nil otherwise. Only in memory.
    private(set) var recordedFinalsPath: String?
    private var resolvedFinalsPath: String?

    /// 207-A: a photoshoot whose recorded Finals folder is the photoshoot folder itself reads its `Finals` subfolder as
    /// the Finals folder, so the listing, counts, matching and finals-meta see only the finals. The recorded path is
    /// never migrated: `json` still gives it while `finalsPath` is unchanged.
    func resolvingFinals(in shootFolder: URL) -> PhotoshootRecord {
        guard !finalsPath.isEmpty,
              URL(fileURLWithPath: finalsPath, isDirectory: true).standardizedFileURL.path == shootFolder.standardizedFileURL.path else { return self }
        let inside = shootFolder.appending(path: FinalsVersions.finals, directoryHint: .isDirectory)
        guard PhotoshootPlan.isFolder(inside) else { return self }
        var out = self
        out.recordedFinalsPath = finalsPath
        out.resolvedFinalsPath = inside.path
        out.finalsPath = inside.path
        return out
    }

    var json: [String: Any] {
        let finalsPath = finalsPath == resolvedFinalsPath ? recordedFinalsPath ?? finalsPath : finalsPath
        return ["version": version, "id": id, "name": name, "kind": kind.rawValue, "persona": persona,
         "client": client ?? NSNull(), "created": Self.dates.string(from: created), "finalsPath": finalsPath,
         "photoDumpPath": photoDumpPath,
         "backups": backups.map { ["destination": $0.destination, "name": $0.name, "path": $0.path, "state": $0.state.rawValue,
                                   "folderCreated": $0.folderCreated] as [String: Any] },
         "galleries": galleries.map { ["folder": $0.folder, "sidecar": $0.sidecar] },
         "notes": notes,
         "content": content ?? NSNull()]
    }

    init(id: String, name: String, kind: GalleryType, persona: String, client: String?, created: Date, finalsPath: String,
         photoDumpPath: String, backups: [Backup], galleries: [GalleryLink]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.persona = persona
        self.client = client
        self.created = created
        self.finalsPath = finalsPath
        self.photoDumpPath = photoDumpPath
        self.backups = backups
        self.galleries = galleries
    }

    init(json j: [String: Any]) {
        version = j["version"] as? Int ?? 1
        id = j["id"] as? String ?? ""
        name = j["name"] as? String ?? ""
        kind = (j["kind"] as? String).flatMap(GalleryType.init) ?? .client
        persona = j["persona"] as? String ?? ""
        client = j["client"] as? String
        created = (j["created"] as? String).flatMap(Self.dates.date) ?? .distantPast
        finalsPath = j["finalsPath"] as? String ?? ""
        photoDumpPath = j["photoDumpPath"] as? String ?? ""
        backups = (j["backups"] as? [[String: Any]] ?? []).map {
            Backup(destination: $0["destination"] as? String ?? "", name: $0["name"] as? String ?? "", path: $0["path"] as? String ?? "",
                   state: ($0["state"] as? String).flatMap(BackupState.init) ?? .pending, folderCreated: $0["folderCreated"] as? Bool ?? false)
        }
        galleries = (j["galleries"] as? [[String: Any]] ?? []).map {
            GalleryLink(folder: $0["folder"] as? String ?? "", sidecar: $0["sidecar"] as? String ?? "")
        }
        notes = j["notes"] as? String ?? ""
        content = (j["content"] as? String).flatMap { Self.contentLevels.contains($0) ? $0 : nil }
        lightroomCatalog = ((j["lightroom"] as? [String: Any])?["catalog"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        featured = (j[FeaturedImage.key] as? String).flatMap { FeaturedImage.parse($0) == nil ? nil : $0 }
        previousOriginals = (j["previousOriginals"] as? [[String: Any]] ?? []).compactMap { o in
            guard let path = o["path"] as? String, !path.isEmpty else { return nil }
            return PreviousOriginals(path: path, until: (o["until"] as? String).flatMap(Self.dates.date) ?? .distantPast)
        }
        (category, categoryOtherShape) = Self.readCategory(j["category"])
        completedAt = (j["completedAt"] as? String).flatMap(Self.dates.date)
        vaultCatalogPending = completedAt != nil && j["vaultCatalogPending"] as? Bool == true
        shootDay = (j["shootDay"] as? String).flatMap { ShootDay.date($0) == nil ? nil : $0 }
        aliases = (j["aliases"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
        slug = (j["slug"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func stamp(_ date: Date) -> String { dates.string(from: date) }

    static func read(_ url: URL) -> PhotoshootRecord? {
        var record: PhotoshootRecord?
        var error: NSError?
        FileReads.note(url)
        if JSONFile.stillDownloading(url) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            record = JSONFile.read(url).map(PhotoshootRecord.init(json:))
        }
        return record
    }

    /// Alpha 51: one destination's entry in `backups` (matched by `destination`, added when missing), changing no other
    /// key, so a record read earlier can never put back an older `photoDumpPath`. `folderCreated` once true stays true.
    static func setBackup(_ entry: Backup, in folder: URL) throws {
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: currentVersion) { old in
            var out = old
            var list = old["backups"] as? [[String: Any]] ?? []
            let at = list.firstIndex { $0["destination"] as? String == entry.destination }
            var o = at.map { list[$0] } ?? [:]
            o["destination"] = entry.destination
            o["name"] = entry.name
            o["path"] = entry.path
            o["state"] = entry.state.rawValue
            o["folderCreated"] = entry.folderCreated || (o["folderCreated"] as? Bool ?? false)
            if let at { list[at] = o } else { list.append(o) }
            out["backups"] = list
            return out
        }
    }

    /// Coordinated replace; keys this version does not know are kept, and notes someone typed are never cleared.
    func write(in folder: URL) throws {
        try JSONFile.write(RecordStore.url(Self.fileName, in: folder), version: Self.currentVersion) { old in
            var out = old
            for (key, value) in json where !(key == "notes" && (old["notes"] as? String)?.isEmpty == false) { out[key] = value }
            // Alpha 47: each backup and gallery entry keeps the keys this version does not know.
            out["backups"] = JSONFile.mergeEntries(json["backups"] as? [[String: Any]] ?? [], over: old["backups"], by: "destination")
            out["galleries"] = JSONFile.mergeEntries(json["galleries"] as? [[String: Any]] ?? [], over: old["galleries"], by: "folder")
            return out
        }
    }
}

/// Makes a planned photoshoot's folders and its photoshoot.json, in order, stopping at the first failure and leaving
/// what it made. FIN3: no gallery is made or linked; the Finals view's Send finals to gallery does that
/// (`Library.sendFinalsToGallery`).
enum PhotoshootMaker {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func create(_ plan: PhotoshootPlan, id: String = UUID().uuidString.lowercased(), now: Date = .now) throws -> PhotoshootRecord {
        if let problem = plan.problem { throw Failure(message: problem) }
        guard let shoot = plan.finals.folder, let dump = plan.photoDump.folder else { throw Failure(message: "The places aren't known yet.") }
        var made: [URL] = []

        func mkdir(_ url: URL) throws {
            do {
                // Never with intermediates, so nothing above the folder is made, and never over a folder already there.
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                made.append(url)
            } catch {
                let kept = made.isEmpty ? "Nothing was made." : "Left behind, with no files in them: " + made.map(PhotoshootPlan.shown).joined(separator: ", ") + "."
                throw Failure(message: "Couldn't make \(PhotoshootPlan.shown(url)): \(error.localizedDescription) \(kept)")
            }
        }

        // MCP slice 1 review (item 7): nothing is made while anything, a dangling link included, is at a place Create
        // would make; and the RAW Workbench folder is made first, so photoshoot.json never names one that isn't there.
        let places = [plan.photoDump.clientFolderToMake, dump, plan.finals.clientFolderToMake, shoot, plan.finalsFolder,
                      Collages.folder(in: shoot), VideosFolder.folder(in: shoot)].compactMap { $0 }
        for url in places {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                throw Failure(message: "Something is already at \(PhotoshootPlan.shown(url)) (a file, a folder or a link). Nothing was made.")
            }
        }
        if let client = plan.photoDump.clientFolderToMake { try mkdir(client) }
        try mkdir(dump)
        if let client = plan.finals.clientFolderToMake { try mkdir(client) }
        try mkdir(shoot)
        try mkdir(plan.finalsFolder)
        // Alpha 62: an empty Collages folder beside Finals, for diptychs and composites; only ever for a new photoshoot.
        try mkdir(Collages.folder(in: shoot))
        try mkdir(VideosFolder.folder(in: shoot))

        let record = PhotoshootRecord(
            id: id, name: plan.name, kind: plan.kind, persona: plan.persona.id, client: plan.client?.id,
            created: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
            finalsPath: plan.finalsFolder.path, photoDumpPath: dump.path,
            backups: plan.backups.map { place in
                guard case let .backup(d) = place.kind else { preconditionFailure("only backups") }
                return .init(destination: d.id, name: d.name, path: place.originals?.path ?? "", state: .pending, folderCreated: false)
            },
            // FIN3: no gallery and no link at creation; Send finals to gallery makes and links one.
            galleries: [])
        do { try record.write(in: shoot) } catch {
            throw Failure(message: "Couldn't write \(PhotoshootRecord.fileName): \(error.localizedDescription) The \(RawWorkbench.name), Finals, Collages and Videos folders are made and left as they are.")
        }
        // Alpha 51: nothing is made on a backup destination here (the BackupJob makes the photoshoot's own folder, and
        // never the persona or client folder above it).
        return record
    }
}

/// Alpha 40: Add an existing photoshoot. A folder the person chose becomes a photoshoot as it is: photoshoot.json is
/// written in it, and gallery.json in its Finals folder only when that is added as a gallery. Nothing is moved, renamed
/// or copied and no folder is made; files already there (picks.json, originals.json, previews/) are read as they are.
/// IMPORT-WB: except an Originals folder off the RAW Workbench, which is copied onto it (`copiesOriginals`).
struct ExistingPhotoshootPlan {
    let folder: URL
    /// Review fix 4: a photoshoot forgotten here, listed again as it is; nothing is written. Alpha 56: any folder with a
    /// photoshoot.json that is not listed now.
    var relists = false
    static let relistsNote = "This folder is a photoshoot already: it is listed again as it is and nothing is written. Its name, type, persona and client are the ones its photoshoot.json holds; the fields above are not used."
    /// The record's name only: the folder keeps its own.
    let name: String
    let kind: GalleryType
    let persona: Persona
    let client: Client?
    /// IMPORT-WB: read in place and recorded as `photoDumpPath` only when it is on the RAW Workbench; otherwise copied
    /// into the Workbench folder `copyInto` by a verified ingest, and only read (Library.withOriginalsCopy).
    let originals: URL?
    /// The folder itself or a folder inside it, whatever its name.
    let finals: URL?
    let addGallery: Bool
    /// Why nothing can be written, in a sentence, or nil when it can.
    var problem: String?
    /// IMPORT-WB: the originals are copied onto the RAW Workbench, into `copyInto`, after photoshoot.json is written.
    var copiesOriginals = false
    var copyInto: URL?

    var copyLine: String? {
        guard copiesOriginals, let originals, let copyInto else { return nil }
        return OriginalsCopyWords.line(from: originals, into: copyInto)
    }

    var record: URL { RecordStore.url(PhotoshootRecord.fileName, in: folder) }
    var gallerySidecar: URL? { addGallery ? finals?.appending(path: Gallery.sidecarName) : nil }
    /// A gallery.json already in the Finals folder is kept as it is, never written by adding.
    var keepsGallerySidecar: Bool { gallerySidecar.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    /// The gallery.json is readable and names no persona, so its gallery lists under Unassigned. Reads the file: not for
    /// the render path.
    nonisolated static func namesNoPersona(_ sidecar: URL) -> Bool {
        guard let json = JSONFile.read(sidecar) else { return false }
        return (json["persona"] as? String).map(\.isEmpty) ?? true
    }

    /// Every file adding will write, absolute. Empty while it is refused.
    var writes: [URL] {
        guard problem == nil, !relists else { return [] }
        return [record] + (keepsGallerySidecar ? [] : [gallerySidecar].compactMap { $0 })
    }

    /// The Finals folder relative to the photoshoot's folder, as `galleries` records it ("." for the folder itself).
    var finalsRelative: String? {
        guard let finals else { return nil }
        let base = Self.real(folder).pathComponents, inner = Self.real(finals).pathComponents
        guard inner.starts(with: base) else { return nil }
        let rest = inner.dropFirst(base.count)
        return rest.isEmpty ? "." : rest.joined(separator: "/")
    }

    static func make(folder: URL, name typed: String, kind: GalleryType, persona: Persona, client: Client?, originals: URL?, finals: URL?,
                     addGallery: Bool, registeredOffline: Bool = false, listed: Bool = false) -> ExistingPhotoshootPlan {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        func inside(_ a: URL, _ b: URL) -> Bool { real(a).pathComponents.starts(with: real(b).pathComponents) }
        var problem: String? {
            // Review fix: a photoshoot remembered from an earlier launch whose drive was offline then is not added twice.
            if registeredOffline { return "Already added (its drive may be offline). Nothing will be written." }
            guard PhotoshootPlan.isFolder(folder) else { return "The folder isn't there: \(PhotoshootPlan.shown(folder))." }
            if FileManager.default.fileExists(atPath: RecordStore.url(PhotoshootRecord.fileName, in: folder).path) {
                // Alpha 56: a photoshoot not listed now (forgotten here, or never added on this Mac) is listed as it is.
                if listed { return "This photoshoot is listed in LightTable already. Nothing will be written." }
                if JSONFile.stillDownloading(RecordStore.url(PhotoshootRecord.fileName, in: folder)) {
                    return "Its photoshoot.json is still being downloaded from iCloud. Try again in a moment; nothing will be written."
                }
                if PhotoshootRecord.read(RecordStore.url(PhotoshootRecord.fileName, in: folder)) == nil {
                    return "Its photoshoot.json can't be read, so it can't be added. Nothing will be written."
                }
                return nil
            }
            if let problem = PhotoshootName.problem(name) { return problem }
            if let originals, !PhotoshootPlan.isFolder(originals) {
                return "The Originals folder isn't there: \(PhotoshootPlan.shown(originals))."
            }
            if let finals {
                if !PhotoshootPlan.isFolder(finals) { return "The Finals folder isn't there: \(PhotoshootPlan.shown(finals))." }
                if !inside(finals, folder) { return "The Finals folder must be this folder or a folder inside it." }
                // The originals' grid lists one level down, so either inside the other would show finals as originals.
                if let originals, inside(finals, originals) || inside(originals, finals) {
                    return "The Originals and Finals folders must be apart, neither inside the other."
                }
            }
            return nil
        }
        var plan = ExistingPhotoshootPlan(folder: folder, name: name, kind: kind, persona: persona, client: client, originals: originals,
                                          finals: finals, addGallery: addGallery && finals != nil, problem: problem)
        // Alpha 56: any folder with a readable photoshoot.json that is not listed now is listed again as it is (its name,
        // type, persona and client are the record's own; nothing is written), so a forget is always reversible.
        plan.relists = problem == nil && FileManager.default.fileExists(atPath: RecordStore.url(PhotoshootRecord.fileName, in: folder).path)
        return plan
    }

    private static func real(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    /// Writes photoshoot.json, after checking again that none is there. The gallery is added after, by the Library.
    func write(id: String = UUID().uuidString.lowercased(), now: Date = .now) throws -> PhotoshootRecord {
        if let problem { throw PhotoshootMaker.Failure(message: problem) }
        guard !FileManager.default.fileExists(atPath: record.path) else {
            throw PhotoshootMaker.Failure(message: "This folder already has a photoshoot.json, so it is a photoshoot already. Nothing was written.")
        }
        let link = addGallery ? finalsRelative.map(PhotoshootRecord.GalleryLink.of) : nil
        let record = PhotoshootRecord(id: id, name: name, kind: kind, persona: persona.id, client: client?.id,
                                      created: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                                      finalsPath: finals?.path ?? "", photoDumpPath: copiesOriginals ? "" : originals?.path ?? "", backups: [],
                                      galleries: [link].compactMap { $0 })
        do { try record.write(in: folder) } catch {
            throw PhotoshootMaker.Failure(message: "Couldn't write \(PhotoshootRecord.fileName): \(error.localizedDescription)")
        }
        return record
    }
}

/// A photoshoot LightTable knows: its folder (where photoshoot.json is) and the record read from it.
struct Photoshoot: Identifiable, Equatable {
    let folder: URL
    var record: PhotoshootRecord
    var isDemo = false
    var id: URL { folder.standardizedFileURL }
}

/// What a photoshoot's card on Home says. Only facts: a photoshoot with no gallery, never published or not yet backed up
/// is a normal state, so nothing here is a warning (Organising first).
struct PhotoshootSummary: Equatable {
    struct GalleryLine: Equatable {
        let id: URL
        let name: String
    }

    var name: String
    var persona: String
    var kind: String
    var client: String?
    var galleries: [GalleryLine]
    /// Nil until a backup destination is set up.
    var backup: String?

    /// The persona, kind and client, as the card's second line.
    var details: String { ([persona, kind] + [client].compactMap { $0 }).joined(separator: " · ") }
    var lines: [String] { [name, details] + galleries.map(\.name) + [backup].compactMap { $0 } }
}

extension PhotoshootRecord {
    var isBackedUp: Bool { backups.contains { counts($0) && !AlternateBackup.isAlternate($0.destination) } }

    /// A verified copy. MULTI-a2: a no-originals row (empty path: only the photoshoot's folder went) counts only while
    /// the photoshoot still has no RAW Workbench folder; once it has one, its originals have not been backed up there.
    func counts(_ b: Backup) -> Bool { b.state == .verified && (!b.path.isEmpty || photoDumpPath.isEmpty) }

    /// The plain number of verified backup copies and where they are (ingest order 4), or nil when no
    /// destination is set up. The working copy never counts.
    func backupFact(destinationsConfigured: Bool) -> String? {
        guard destinationsConfigured else { return nil }
        let names = backups.filter(counts).map(\.name)
        switch names.count {
        case 0: return "No backup copy yet"
        case 1: return "1 backup copy: \(names[0])"
        default: return "\(names.count) backup copies: \(names.formatted(.list(type: .and)))"
        }
    }
}
