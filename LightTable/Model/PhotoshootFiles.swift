//
//  PhotoshootFiles.swift
//  LightTable
//
//  Alpha 67 (docs/adr/0012-optional-trash-of-imported-files.md): after Remove This
//  Photoshoot, the optional second step that moves some of its folders to the Trash, never removing anything. Nothing
//  is ticked to start with; each place is ticked on its own; the typed name is asked for every time. Nothing on a card
//  (a DCIM folder or a drive with one at its root) is ever offered or moved, and a folder holding anything LightTable
//  still uses (another photoshoot, a gallery, a place in Settings) is refused.
//

import Darwin
import Foundation

enum PhotoshootFiles {
    enum Place: String, CaseIterable, Identifiable {
        case workbench, vault, finals
        var id: String { rawValue }
    }

    struct Item: Equatable {
        let url: URL
        let files: Int
        let bytes: Int64
    }

    struct Option: Equatable {
        let place: Place
        var items: [Item] = []
        /// Why it can't be ticked, or nil.
        var refusal: String?
        var notes: [String] = []
    }

    struct Plan: Equatable {
        let shoot: Photoshoot
        var options: [Option] = Place.allCases.map { Option(place: $0) }
        /// The Photography Vault's backups.json has every original verified (same checksum).
        var vaultHoldsOriginals = false
        /// Why nothing at all can move, or nil.
        var refusal: String?

        var name: String { shoot.record.name }
        var complete: Bool { shoot.record.completedAt != nil }
        func option(_ place: Place) -> Option { options.first { $0.place == place } ?? Option(place: place, refusal: PhotoshootFilesWords.nothingThere) }
    }

    /// What the sheet holds; the card tick is never stored.
    struct Choice: Equatable {
        var ticked: Set<Place> = []
        var cardHasPhotos = false
        var typedName = ""
    }

    struct Failure: Equatable {
        let path: String
        let reason: String
    }

    struct Outcome: Equatable {
        var moved: [URL] = []
        var failures: [Failure] = []
        var refused: String?
    }

    /// Why Move to the Trash can't be pressed for this choice, or nil.
    static func confirmRefusal(_ plan: Plan, _ choice: Choice) -> String? {
        if let refusal = plan.refusal { return refusal }
        guard !choice.ticked.isEmpty else { return PhotoshootFilesWords.nothingTicked }
        for place in Place.allCases where choice.ticked.contains(place) {
            if let refusal = plan.option(place).refusal { return refusal }
        }
        if choice.ticked.contains(.workbench), !choice.cardHasPhotos {
            if !plan.vaultHoldsOriginals { return PhotoshootFilesWords.workbenchNeedsCopy }
            if choice.ticked.contains(.vault) { return PhotoshootFilesWords.workbenchAndVault }
        }
        guard !plan.name.isEmpty, choice.typedName == plan.name else { return PhotoshootFilesWords.typePrompt(plan.name) }
        return nil
    }

    // MARK: The plan

    static func plan(_ base: Plan, workbenchRefusal: String?, vaultFolder: URL?, vaultRefusal: String?, finalsRefusal: String? = nil,
                     previews: URL, protected: [URL], roots: [Place: [URL]], volumes: VolumeGuard) -> Plan {
        var plan = base
        let record = base.shoot.record
        // Fix round: backups.json vouches only while the Vault's folder for it is there on the right, connected drive.
        plan.vaultHoldsOriginals = vaultFolder != nil && vaultRefusal == nil && vaultHolds(base.shoot)
        func option(_ place: Place, _ paths: [String], refusal: String?) -> Option {
            if let refusal = plan.refusal ?? refusal { return Option(place: place, refusal: refusal) }
            var items: [Item] = []
            for path in paths where !path.isEmpty {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                let found = item(url, protected: protected, roots: roots[place] ?? [], volumes: volumes)
                if let why = found.refusal { return Option(place: place, refusal: "\(PhotoshootPlan.shown(url)): \(why)") }
                if let item = found.item { items.append(item) }
            }
            return Option(place: place, items: items, refusal: items.isEmpty ? PhotoshootFilesWords.nothingThere : nil)
        }
        var workbench = option(.workbench, [record.photoDumpPath], refusal: record.originalsRelinked ? PhotoshootFilesWords.relinked : workbenchRefusal)
        if let catalog = record.lightroomCatalog, workbench.refusal == nil {
            let inside = URL(fileURLWithPath: catalog).standardizedFileURL.path.hasPrefix(URL(fileURLWithPath: record.photoDumpPath).standardizedFileURL.path + "/")
            workbench.notes.append(inside ? PhotoshootFilesWords.catalogInside : PhotoshootFilesWords.catalogLeft(catalog))
        }
        plan.options = [
            workbench,
            option(.vault, [vaultFolder?.path ?? ""], refusal: vaultFolder == nil ? vaultRefusal ?? PhotoshootFilesWords.nothingThere : nil),
            option(.finals, [record.finalsPath, previews.path], refusal: finalsRefusal),
        ]
        return plan
    }

    /// Every original not marked removed has a verified row with the same checksum on the Photography Vault.
    static func vaultHolds(_ shoot: Photoshoot) -> Bool {
        guard let index = OriginalsIndex.readChecked(in: shoot.folder, workingCopy: OriginalsIndex.workingCopy(of: shoot)) else { return false }
        let originals = index.values.filter { $0.removed == nil }
        let rows = BackupIndex.read(in: shoot.folder).destinations[PhotographyVault.destinationID]?.rows ?? [:]
        return !originals.isEmpty && originals.allSatisfy { rows[$0.path]?.state == .verified && rows[$0.path]?.sha256 == $0.sha256 }
    }

    // MARK: The rules

    static let homeFolders = ["documents", "desktop", "downloads", "pictures", "movies", "music", "library"]

    /// Alpha 69: a place in Settings too broad to move anything from: /, /System, /Applications, /private, /Users, a
    /// home folder or one of its standard folders, /Volumes, or a whole drive. `wholeDriveAllowed` is for the RAW
    /// Workbench and Photography Vault places, which are whole drives by design (the drive itself is still never the item).
    static func broad(_ path: String, volumes: VolumeGuard, wholeDriveAllowed: Bool = false) -> Bool {
        let home = VolumeGuard.clean(NSHomeDirectory()).lowercased()
        let fixed = Set(["/", "/system", "/applications", "/private", "/users", "/volumes", home, VolumeGuard.clean(volumes.probe.volumesRoot.path).lowercased()]
            + homeFolders.map { home + "/" + $0 })
        return [VolumeGuard.clean(path), real(path)].compactMap { $0 }.contains { form in
            let p = form.lowercased()
            if fixed.contains(p) { return true }
            let parts = URL(fileURLWithPath: p).pathComponents
            if parts.count == 3, parts[1] == "users" { return true }
            if parts.count == 4, parts[1] == "users", homeFolders.contains(parts[3]) { return true }
            guard !wholeDriveAllowed else { return false }
            return (parts.count == 3 && parts[1] == "volumes") || volumes.volumeRoot(of: form).map { VolumeGuard.clean($0.path) } == form
        }
    }

    private static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func onCard(_ path: String, _ volumes: VolumeGuard) -> Bool {
        if URL(fileURLWithPath: path).pathComponents.contains(where: { $0.caseInsensitiveCompare("DCIM") == .orderedSame }) { return true }
        guard let drive = volumes.volumeRoot(of: path) else { return false }
        return PhotoshootPlan.isFolder(drive.appending(path: "DCIM")) || PhotoshootPlan.isFolder(drive.appending(path: "dcim"))
    }

    /// Why `url` may not be moved, or nil; "no longer there" when nothing is at it.
    static func refusal(_ url: URL, protected: [URL], roots: [URL], volumes: VolumeGuard) -> String? {
        let found = item(url, protected: protected, roots: roots, volumes: volumes)
        return found.refusal ?? (found.item == nil ? PhotoshootFilesWords.gone : nil)
    }

    /// The folder with its size, or why it is refused; neither when nothing is there. `walk` false skips the count
    /// (and the look for a DCIM folder inside), for the check made again just before the move.
    /// Strictly inside one of `roots`, both sides by their real paths (case-insensitively where the drive is); false
    /// when a real path can't be found.
    static func inside(_ realPath: String, _ roots: [URL]) -> Bool {
        roots.contains { root in
            guard let realRoot = real(root.path), realRoot != "/" else { return false }
            let caseless = (try? URL(fileURLWithPath: realRoot).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false
            let (p, r) = caseless ? (realPath.lowercased(), realRoot.lowercased()) : (realPath, realRoot)
            return p.hasPrefix(r + "/")
        }
    }

    static func item(_ url: URL, protected: [URL], roots: [URL], volumes: VolumeGuard, walk: Bool = true) -> (item: Item?, refusal: String?) {
        let path = url.standardizedFileURL.path
        if onCard(path, volumes) { return (nil, PhotoshootFilesWords.onCard) }
        var info = stat()
        guard lstat(path, &info) == 0 else { return (nil, nil) }
        if info.st_mode & S_IFMT == S_IFLNK { return (nil, PhotoshootFilesWords.link) }
        guard info.st_mode & S_IFMT == S_IFDIR else { return (nil, PhotoshootFilesWords.notFolder) }
        guard let realPath = real(path) else { return (nil, PhotoshootFilesWords.unreachable) }
        if onCard(realPath, volumes) { return (nil, PhotoshootFilesWords.onCard) }
        guard inside(realPath, roots) else { return (nil, PhotoshootFilesWords.outsidePlaces) }
        if volumes.volumeRoot(of: realPath).map({ VolumeGuard.clean($0.path) }) == realPath { return (nil, PhotoshootFilesWords.wholeDrive) }
        let values = try? URL(fileURLWithPath: realPath).resourceValues(forKeys: [.volumeURLKey, .volumeIsRemovableKey])
        if values?.volumeIsRemovable == true { return (nil, PhotoshootFilesWords.onCard) }
        if let volume = values?.volume, VolumeGuard.clean(volume.path) == realPath { return (nil, PhotoshootFilesWords.wholeDrive) }
        for other in protected {
            let p = real(other.path) ?? VolumeGuard.clean(other.path)
            if p == realPath || p.hasPrefix(realPath + "/") { return (nil, PhotoshootFilesWords.holdsOthers) }
        }
        guard walk else { return (Item(url: url.standardizedFileURL, files: 0, bytes: 0), nil) }
        var files = 0, bytes: Int64 = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        if let all = FileManager.default.enumerator(at: URL(fileURLWithPath: realPath, isDirectory: true), includingPropertiesForKeys: keys) {
            for case let inner as URL in all {
                if inner.lastPathComponent.caseInsensitiveCompare("DCIM") == .orderedSame { return (nil, PhotoshootFilesWords.onCard) }
                guard let v = try? inner.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                files += 1
                bytes += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
            }
        }
        return (Item(url: url.standardizedFileURL, files: files, bytes: bytes), nil)
    }

    // MARK: The run

    /// Moves each ticked place's folders to the Trash, each checked again first; a failure is listed and the rest go on.
    /// Nothing is retried.
    static func run(_ plan: Plan, _ choice: Choice, protected: [URL], roots: [Place: [URL]], volumes: VolumeGuard, trash: (URL) throws -> Void) -> Outcome {
        if let refusal = confirmRefusal(plan, choice) { return Outcome(refused: refusal) }
        var outcome = Outcome()
        for place in Place.allCases where choice.ticked.contains(place) {
            for entry in plan.option(place).items {
                let found = item(entry.url, protected: protected, roots: roots[place] ?? [], volumes: volumes, walk: false)
                if let why = found.refusal ?? (found.item == nil ? PhotoshootFilesWords.gone : nil) {
                    outcome.failures.append(Failure(path: entry.url.path, reason: why))
                    continue
                }
                do {
                    try trash(entry.url)
                    outcome.moved.append(entry.url)
                } catch {
                    outcome.failures.append(Failure(path: entry.url.path, reason: error.localizedDescription))
                }
            }
        }
        return outcome
    }
}

extension Library {
    /// Every folder LightTable still uses, which nothing moved may equal or hold.
    func filesProtected(_ shoot: Photoshoot) -> [URL] {
        var paths = [NSHomeDirectory(), PreviewCache.root.path, shoot.folder.path]
        paths += [places.rawWorkbench, places.photoDumpClientsFolder, places.finalsClientsFolder, places.photographyVault].compactMap { $0?.path }
        paths += places.backups.flatMap { [$0.root, $0.clientsFolder].compactMap { $0?.path } }
        paths += personas.personas.flatMap { [$0.finalsFolder, $0.photoDumpFolder, $0.clientsFolder, $0.templatesFolder].compactMap { $0?.path } }
        paths += photoshoots.flatMap { [$0.folder.path, $0.record.finalsPath, $0.record.photoDumpPath] + $0.record.backups.map(\.path) }
        paths += galleries.map(\.folder.path)
        return paths.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
    }

    /// Fix round: the only places anything may be moved from, per tick (an allowlist, in front of the protected list).
    /// Alpha 69: a place too broad (`PhotoshootFiles.broad`) is left out; only the RAW Workbench and Vault may be whole drives.
    var filesRoots: [PhotoshootFiles.Place: [URL]] {
        let refs = personas.personas
        let drives = [places.rawWorkbench, places.photographyVault].compactMap { $0?.path }
        let workbench = ([places.rawWorkbench, places.photoDumpClientsFolder] + refs.map(\.photoDumpFolder)).compactMap { $0?.path }
        let finals = ([places.finalsClientsFolder] + refs.map(\.finalsFolder)).compactMap { $0?.path } + [PreviewCache.root.path]
        let volumes = cardGuard
        let urls = { (paths: [String]) in
            paths.filter { !$0.isEmpty && !PhotoshootFiles.broad($0, volumes: volumes, wholeDriveAllowed: drives.contains($0)) }.map { URL(fileURLWithPath: $0) }
        }
        return [.workbench: urls(workbench), .vault: urls([places.photographyVault?.path ?? ""]), .finals: urls(finals)]
    }

    private var cardGuard: VolumeGuard { VolumeGuard(name: "card", probe: volumeProbe) }

    /// What could go, for a photoshoot just removed from the listing; the folders are counted off the main thread.
    func filesPlan(_ shoot: Photoshoot) async -> PhotoshootFiles.Plan {
        var base = PhotoshootFiles.Plan(shoot: shoot)
        if shoot.isDemo { base.refusal = PhotoshootFilesWords.demo }
        else if photoshoots.contains(where: { Self.pathKey($0.folder) == Self.pathKey(shoot.folder) }) { base.refusal = PhotoshootFilesWords.stillListed }
        else if photoshootBusy(shoot.folder) { base.refusal = RegistrationWords.busy(shoot.record.name) }
        let workbench = workbenchRefusal(shoot.record.photoDumpPath)
        let (vaultFolder, vaultRefusal) = shoot.isDemo ? (nil, nil) : vaultPlace(shoot)
        let (previews, protected, volumes) = (PreviewCache.folder(for: shoot), filesProtected(shoot), cardGuard)
        let finals = shoot.record.finalsPath.isEmpty ? "" : Self.pathKey(URL(fileURLWithPath: shoot.record.finalsPath))
        let galleryListed = !finals.isEmpty && galleries.contains { Self.pathKey($0.folder) == finals || Self.pathKey($0.folder).hasPrefix(finals + "/") }
        let finalsDrive = finals.isEmpty ? nil : VolumeGuard(name: "Finals", probe: volumeProbe).refusal(shoot.record.finalsPath, recorded: nil)
        let finalsRefusal = galleryListed ? PhotoshootFilesWords.galleryListed : finalsDrive
        let roots = filesRoots
        return await Task.detached(priority: .userInitiated) {
            PhotoshootFiles.plan(base, workbenchRefusal: workbench, vaultFolder: vaultFolder, vaultRefusal: vaultRefusal, finalsRefusal: finalsRefusal, previews: previews,
                                 protected: protected, roots: roots, volumes: volumes)
        }.value
    }

    /// Plans again, then moves what the choice ticks. The tests pass a stand-in for the Trash.
    func trashFiles(_ shoot: Photoshoot, _ choice: PhotoshootFiles.Choice, trash: (URL) throws -> Void = BatchDelete.trash) async -> PhotoshootFiles.Outcome {
        var plan = await filesPlan(shoot)
        // Checked again after the count, which ran off the main thread.
        if photoshootBusy(shoot.folder) { return PhotoshootFiles.Outcome(refused: RegistrationWords.busy(shoot.record.name)) }
        // Alpha 69: the Vault may have gone during the count; it vouches, and its copy can go, only if it is still there.
        let (vaultFolder, vaultRefusal) = vaultPlace(shoot)
        if vaultFolder == nil || vaultRefusal != nil {
            plan.vaultHoldsOriginals = false
            plan.options = plan.options.map { $0.place == .vault ? PhotoshootFiles.Option(place: .vault, refusal: vaultRefusal ?? PhotoshootFilesWords.nothingThere) : $0 }
        } else if plan.vaultHoldsOriginals {
            plan.vaultHoldsOriginals = PhotoshootFiles.vaultHolds(shoot)
        }
        return PhotoshootFiles.run(plan, choice, protected: filesProtected(shoot), roots: filesRoots, volumes: cardGuard, trash: trash)
    }
}

enum PhotoshootFilesWords {
    static let title = "Remove the Files Too?"
    static func intro(_ name: String) -> String {
        "\(RegistrationWords.quoted(name)) is no longer listed, and its files are still on disk. You can also move some of its folders to the Trash now. Nothing moves unless you tick it."
    }
    static func label(_ place: PhotoshootFiles.Place) -> String {
        switch place {
        case .workbench: "RAW Workbench: originals, XMPs and Lightroom catalog"
        case .vault: "Photography Vault copy"
        case .finals: "Finals and previews"
        }
    }
    static let card = "The card still has these photos"
    static let cardNeverTouched = "The SD card is never touched."
    static let onlyCopies = "If the card may be formatted, these may be the only copies."
    static let completeWarning = "This photoshoot is Complete: its Photography Vault copy may be the only long-term copy of its finals, XMPs and Lightroom catalog."
    static func warnings(_ plan: PhotoshootFiles.Plan) -> [String] { [cardNeverTouched, onlyCopies] + (plan.complete ? [completeWarning] : []) }
    static func typePrompt(_ name: String) -> String { "Type the photoshoot's name, \(RegistrationWords.quoted(name)), to move the ticked folders to the Trash." }
    static let button = "Move to the Trash"
    static let workbenchNeedsCopy = "The RAW Workbench originals can go only once the Photography Vault holds a verified copy of every one, or you tick that the card still has them."
    static let workbenchAndVault = "The Vault copy is ticked too, so it can't stand in for the originals: tick that the card still has them, or untick one."
    static let relinked = "These originals are a relinked folder, read in place, so LightTable never moves them."
    static let stillListed = "This photoshoot is still listed. Remove it first; only then can its files go."
    static let nothingTicked = "Nothing is ticked, so nothing moves."
    static let nothingThere = "Nothing there."
    static let galleryListed = "Its Finals gallery is still listed in LightTable. Remove that gallery first; only then can Finals go."
    static let demo = "Not for the example photoshoot."
    static let catalogInside = "Its Lightroom catalog is inside this folder and goes with it."
    static func catalogLeft(_ path: String) -> String { "Its Lightroom catalog (\(path)) is not in this folder and is left where it is." }
    static let onCard = "on a card (a DCIM folder or a card drive), which is never touched"
    static let link = "a symbolic link; links are never followed"
    static let notFolder = "not a folder"
    static let unreachable = "its folder can't be reached"
    static let wholeDrive = "a whole drive"
    static let holdsOthers = "it holds folders LightTable still uses (another photoshoot, a gallery or a place in Settings)"
    static let gone = "no longer there"
    static let outsidePlaces = "not inside a RAW Workbench, Finals or Photography Vault place set in Settings"

    static func line(_ item: PhotoshootFiles.Item) -> String {
        "\(PhotoshootPlan.shown(item.url)): \(item.files) \(item.files == 1 ? "file" : "files"), \(IngestJob.bytes(item.bytes))"
    }

    static func summary(_ outcome: PhotoshootFiles.Outcome) -> String {
        if let refused = outcome.refused { return refused }
        var text = "Moved \(outcome.moved.count) \(outcome.moved.count == 1 ? "folder" : "folders") to the Trash."
        if !outcome.failures.isEmpty {
            text += " \(outcome.failures.count) could not be moved: " + outcome.failures.map { "\($0.path) (\($0.reason))" }.joined(separator: "; ") + "."
        }
        return text
    }
}
