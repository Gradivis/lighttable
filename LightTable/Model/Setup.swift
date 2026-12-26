//
//  Setup.swift
//  LightTable
//
//  W1: Setup, the first-run sheet that asks a new user for a persona, a Finals folder, the
//  RAW Workbench location and an optional Clients folder. Everything here is pure or behind `SetupDisk`, so the tests run
//  on fake drives. Nothing is made or written until Finish (`SetupApply.apply`), and then only through the stores that
//  already exist: personas.json (`PersonaRegistry`), places.json (`StoragePlaces.setRawWorkbench`) and one new key in
//  preferences.json, `setup`. Setup never moves, renames or deletes anything.
//

import Foundation
import Observation
import UniformTypeIdentifiers

enum SetupStep: Int, CaseIterable, Identifiable {
    case welcome, you, finals, workbench, clients, done

    var id: Int { rawValue }
    var next: SetupStep? { SetupStep(rawValue: rawValue + 1) }
    var previous: SetupStep? { SetupStep(rawValue: rawValue - 1) }
    var number: String { "Step \(rawValue + 1) of \(Self.allCases.count)" }
    var skippable: Bool { self == .clients }
}

/// What has been chosen so far, in memory only. Nil folders mean the suggested ones.
struct SetupDraft: Equatable {
    var personaName = ""
    var accentHex = SetupWords.accents[0]
    var finals: URL?
    var workbench: URL?
    var clients: URL?
    var keepExamplePhotoshoots = true

    /// Starts from what is set now, so a second run forgets nothing (only the RAW Workbench is app-wide in W1).
    static func prefilled(places: StoragePlaces, showDemo: Bool) -> SetupDraft {
        var draft = SetupDraft()
        draft.workbench = places.rawWorkbench?.url
        draft.keepExamplePhotoshoots = showDemo
        return draft
    }

    var cleanName: String { PhotoshootName.clean(personaName) }
    var nameProblem: String? { cleanName.isEmpty ? SetupWords.nameNeeded : nil }

    /// `~/Pictures/LightTable/<persona>` unless another folder was chosen.
    func finalsFolder(home: URL) -> URL {
        finals ?? home.appending(path: "Pictures/LightTable", directoryHint: .isDirectory)
            .appending(path: cleanName.isEmpty ? "Finals" : cleanName, directoryHint: .isDirectory)
    }

    func workbenchFolder(home: URL) -> URL { workbench ?? RawWorkbench.defaultLocation(home: home) }
}

/// How Setup looks at folders and drives; the tests put fake ones here.
struct SetupDisk: @unchecked Sendable {
    var home: URL
    var exists: (URL) -> Bool
    var writable: (URL) -> Bool
    var freeBytes: (URL) -> Int64?
    /// How many folders directly inside hold photos (one level down, or two).
    var photoFolders: (URL) -> Int
    var isNetwork: (URL) -> Bool
    var isUbiquitous: (URL) -> Bool
    var volumes: VolumeProbe

    static let live = SetupDisk(
        home: RawWorkbench.home,
        exists: { FileManager.default.fileExists(atPath: $0.path) },
        writable: { url in
            let readOnly = (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
            return !readOnly && FileManager.default.isWritableFile(atPath: url.path)
        },
        freeBytes: { url in
            (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        },
        photoFolders: SetupChecks.photoFolders(in:),
        isNetwork: RawWorkbench.isNetwork,
        isUbiquitous: RawWorkbench.isUbiquitous,
        volumes: .live)
}

/// What Setup found about one folder. A problem stops Continue; notes never do.
struct SetupFolderCheck: Equatable, Sendable {
    enum Problem: Equatable, Sendable {
        /// RawWorkbench's own refusal, or VolumeGuard's for a stand-in folder or another drive.
        case refused(String)
        case notWritable
        /// The folder is on a drive under /Volumes that is not connected.
        case offline(String)
    }

    enum Note: Equatable, Sendable {
        /// Not there yet: made on Finish.
        case willBeMade
        case lowSpace(free: Int64)
        case sameDriveAsVault
        case hasPhotoFolders(Int)
        case inICloud
    }

    var problem: Problem?
    var notes: [Note] = []
    var free: Int64?

    var isFine: Bool { problem == nil }
}

enum SetupChecks {
    /// A typical photoshoot's originals (placeholder); fewer than two of them free is a note on the RAW Workbench step.
    static let typicalPhotoshoot: Int64 = 40_000_000_000
    static let lowSpace: Int64 = 2 * typicalPhotoshoot

    static func nearestExisting(_ url: URL, disk: SetupDisk) -> URL? {
        var step = url.standardizedFileURL
        while !disk.exists(step) {
            let up = step.deletingLastPathComponent()
            if up.path == step.path { return nil }
            step = up
        }
        return step
    }

    /// Offline, a stand-in folder or another drive, then not writable: the problems every folder step shares.
    private static func base(_ url: URL, name: String, requireLocal: Bool, disk: SetupDisk) -> SetupFolderCheck {
        let guarding = VolumeGuard(name: name, probe: disk.volumes, requireLocal: requireLocal)
        switch guarding.state(of: url.path, recorded: nil) {
        case .notConnected:
            return SetupFolderCheck(problem: .offline(guarding.volumeRoot(of: url.path)?.lastPathComponent ?? name))
        case .wrongVolume:
            return SetupFolderCheck(problem: .refused(guarding.refusal(url.path, recorded: nil) ?? SetupWords.notWritable))
        default: break
        }
        guard let ancestor = nearestExisting(url, disk: disk), disk.writable(ancestor) else { return SetupFolderCheck(problem: .notWritable) }
        var check = SetupFolderCheck(free: disk.freeBytes(ancestor))
        if !disk.exists(url) { check.notes.append(.willBeMade) }
        return check
    }

    static func finals(_ url: URL, disk: SetupDisk) -> SetupFolderCheck {
        var check = base(url, name: SetupWords.finalsName, requireLocal: false, disk: disk)
        guard check.isFine else { return check }
        if disk.isUbiquitous(url) || isInICloudDrive(url, home: disk.home) { check.notes.append(.inICloud) }
        if disk.exists(url) {
            let found = disk.photoFolders(url)
            if found > 0 { check.notes.append(.hasPhotoFolders(found)) }
        }
        return check
    }

    static func workbench(_ url: URL, vault: String?, disk: SetupDisk) -> SetupFolderCheck {
        if let refusal = RawWorkbench.refusal(url, home: disk.home, isNetwork: disk.isNetwork, isUbiquitous: disk.isUbiquitous) {
            return SetupFolderCheck(problem: .refused(refusal))
        }
        var check = base(url, name: RawWorkbench.name, requireLocal: true, disk: disk)
        guard check.isFine else { return check }
        if let free = check.free, free < lowSpace { check.notes.append(.lowSpace(free: free)) }
        if let vault, sameDrive(url.path, vault, disk: disk) { check.notes.append(.sameDriveAsVault) }
        return check
    }

    static func clients(_ url: URL, disk: SetupDisk) -> SetupFolderCheck {
        base(url, name: SetupWords.clientsName, requireLocal: false, disk: disk)
    }

    /// Both folders (or the nearest folders above them that exist) are on one drive, by its volume UUID.
    static func sameDrive(_ a: String, _ b: String, disk: SetupDisk) -> Bool {
        func uuid(_ path: String) -> String? {
            // A drive that is not connected is no drive at all, never the startup disk /Volumes is on.
            if let drive = VolumeGuard(name: "", probe: disk.volumes).volumeRoot(of: path), disk.volumes.facts(drive) == nil { return nil }
            return nearestExisting(URL(fileURLWithPath: path), disk: disk).flatMap { disk.volumes.facts($0)?.uuid }
        }
        guard let first = uuid(a), let second = uuid(b) else { return false }
        return first == second
    }

    static func isInICloudDrive(_ url: URL, home: URL) -> Bool {
        let cloud = home.appending(path: "Library/Mobile Documents").standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == cloud || path.hasPrefix(cloud + "/")
    }

    /// Read only: the visible folders directly in `folder` with a photo in them or in a folder inside them.
    static func photoFolders(in folder: URL) -> Int {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentTypeKey], options: [.skipsHiddenFiles])) ?? []
        }
        func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        func isPhoto(_ url: URL) -> Bool {
            guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else { return false }
            return FolderScan.types.contains { type.conforms(to: $0) }
        }
        return children(folder).filter(isFolder).filter { sub in
            let inside = children(sub)
            return inside.contains(where: isPhoto) || inside.filter(isFolder).contains { children($0).contains(where: isPhoto) }
        }.count
    }

    static func canContinue(_ step: SetupStep, draft: SetupDraft, check: SetupFolderCheck?) -> Bool {
        switch step {
        case .welcome, .done: true
        case .you: draft.nameProblem == nil
        case .finals, .workbench: check?.isFine == true
        case .clients: draft.clients == nil || check?.isFine == true
        }
    }
}

/// preferences.json `setup`: whether Setup was finished, put off, or its Home line hidden. Fields a newer LightTable
/// adds are kept on every write.
struct SetupRecord: Equatable {
    static let preferencesKey = "setup"
    static let version = 1

    var finishedAt: Date?
    var laterAt: Date?
    /// The Home line hidden by hand.
    var hidden = false
    /// Set by Finish: the example personas leave the persona lists; the example photoshoots stay while they are shown.
    var examplePersonasHidden = false

    init() {}

    init(raw: [String: Any]?) {
        let raw = raw ?? [:]
        finishedAt = (raw["finishedAt"] as? String).flatMap(Self.date)
        laterAt = (raw["laterAt"] as? String).flatMap(Self.date)
        hidden = raw["hidden"] as? Bool ?? false
        examplePersonasHidden = raw["examplePersonasHidden"] as? Bool ?? false
    }

    init(preferences: PreferencesStore?) { self.init(raw: preferences?.object(forKey: Self.preferencesKey) as? [String: Any]) }

    func raw(over old: [String: Any]?) -> [String: Any] {
        var out = old ?? [:]
        out["version"] = Self.version
        out["finishedAt"] = finishedAt.map(Self.text)
        out["laterAt"] = laterAt.map(Self.text)
        out["hidden"] = hidden
        out["examplePersonasHidden"] = examplePersonasHidden
        return out
    }

    func save(to preferences: PreferencesStore?) {
        guard let preferences else { return }
        preferences.set(raw(over: preferences.object(forKey: Self.preferencesKey) as? [String: Any]), forKey: Self.preferencesKey)
    }

    var showsHomeLine: Bool { finishedAt == nil && laterAt != nil && !hidden }

    /// The one field the persona lists read on every draw, without parsing the dates.
    static func examplePersonasHidden(in preferences: PreferencesStore?) -> Bool {
        (preferences?.object(forKey: preferencesKey) as? [String: Any])?["examplePersonasHidden"] as? Bool == true
    }

    private static func date(_ text: String) -> Date? { ISO8601DateFormatter().date(from: text) }
    private static func text(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

enum SetupLaunch: Equatable {
    /// The settings are still being read (downloading from iCloud, or paused): ask again later.
    case wait
    case nothing
    /// Someone who already uses LightTable: recorded as finished, never shown.
    case markFinished
    /// A new user: Setup opens.
    case offer
    /// Set Up Later was chosen: only the Home line.
    case homeLine
}

enum SetupRules {
    /// `placesInUse`: a RAW Workbench, Photography Vault or backup destination is already set in places.json.
    static func atLaunch(_ record: SetupRecord, settingsReady: Bool, personas: [Persona], registrations: Int,
                         placesInUse: Bool = false) -> SetupLaunch {
        guard settingsReady else { return .wait }
        if record.finishedAt != nil { return .nothing }
        if registrations > 0 || placesInUse || personas.contains(where: isInUse) { return .markFinished }
        if record.laterAt != nil { return record.hidden ? .nothing : .homeLine }
        return .offer
    }

    /// A persona of the user's own, or an example one they have given folders or a web server.
    static func isInUse(_ persona: Persona) -> Bool {
        !persona.isExample || persona.finalsFolder != nil || persona.photoDumpFolder != nil || persona.clientsFolder != nil
            || !persona.server.host.isEmpty
    }

    static func placesInUse(_ places: StoragePlaces) -> Bool {
        places.rawWorkbench != nil || places.photographyVault != nil || !places.backups.isEmpty
    }

    static let assistantKeys = [ArtemisSwitches.enabledKey, ArtemisSwitches.devPublishKey, ArtemisSwitches.ingestKey, ArtemisSwitches.editExportKey, ArtemisSwitches.localWorkbenchKey]

    /// the assistant (MCP) is off for a new user. Written explicitly, only where nothing is set, so
    /// the code's own defaults (and every existing user) are unchanged.
    static func assistantOffForNewUser(_ preferences: PreferencesStore?) {
        guard let preferences else { return }
        for key in assistantKeys where preferences.object(forKey: key) == nil { preferences.set(false, forKey: key) }
    }
}

struct SetupFailure: Error, Equatable {
    var message: String
}

enum SetupApply {
    /// Every folder checked again just before Finish writes anything (a drive may have gone meanwhile). Off the main
    /// thread: a network drive can be slow to answer.
    static func recheck(_ draft: SetupDraft, vault: String?, disk: SetupDisk) -> SetupFailure? {
        if let problem = draft.nameProblem { return SetupFailure(message: problem) }
        let checks = [(SetupWords.finalsName, finalsCheck(draft, disk: disk)),
                      (RawWorkbench.name, SetupChecks.workbench(draft.workbenchFolder(home: disk.home), vault: vault, disk: disk))]
            + (draft.clients.map { [(SetupWords.clientsName, SetupChecks.clients($0, disk: disk))] } ?? [])
        for (name, check) in checks {
            if let problem = check.problem { return SetupFailure(message: SetupWords.problem(problem, folder: name)) }
        }
        return nil
    }

    static func finalsCheck(_ draft: SetupDraft, disk: SetupDisk) -> SetupFolderCheck {
        SetupChecks.finals(draft.finalsFolder(home: disk.home), disk: disk)
    }

    /// Finish: makes the folders that are not there yet, records the RAW Workbench, adds the persona and marks Setup
    /// finished. Returns the new persona's id. Refuses before writing anything while a store can't be saved.
    @discardableResult
    static func apply(_ draft: SetupDraft, personas: PersonaRegistry, places: StoragePlaces, preferences: PreferencesStore?,
                      disk: SetupDisk, makeFolder: (URL) throws -> Void, now: Date = .now) -> Result<String, SetupFailure> {
        if let problem = draft.nameProblem { return .failure(SetupFailure(message: problem)) }
        guard personas.writable, !personas.notReady, !personas.paused, places.writable, !places.notReady else {
            return .failure(SetupFailure(message: SetupWords.settingsNotSaved))
        }
        // Every drive and refusal checked again here, so nothing is made for a drive that went or a refused location.
        if let failure = recheck(draft, vault: places.photographyVault?.path, disk: disk) { return .failure(failure) }
        let finals = draft.finalsFolder(home: disk.home)
        let workbench = draft.workbenchFolder(home: disk.home)
        for folder in [finals, workbench] + [draft.clients].compactMap({ $0 }) where !disk.exists(folder) {
            do { try makeFolder(folder) } catch { return .failure(SetupFailure(message: SetupWords.couldNotMake(folder.path))) }
        }
        if places.rawWorkbench?.url.standardizedFileURL.path != workbench.standardizedFileURL.path,
           let refusal = places.setRawWorkbench(workbench, isNetwork: disk.isNetwork, probe: disk.volumes) {
            return .failure(SetupFailure(message: refusal))
        }
        var persona = personas.add(name: draft.cleanName)
        persona.accentHex = draft.accentHex
        persona.finalsFolder = FolderRef(finals)
        persona.clientsFolder = draft.clients.map(FolderRef.init)
        personas.update(persona)
        var record = SetupRecord(preferences: preferences)
        record.finishedAt = now
        record.examplePersonasHidden = true
        record.save(to: preferences)
        return .success(persona.id)
    }
}

/// PLACEHOLDER wording until the user supplies it.
enum SetupWords {
    static let sheetTitle = "Set Up LightTable"
    static let menuItem = "Set Up LightTable\u{2026}"
    static let later = "Set Up Later"
    static let back = "Back"
    static let next = "Continue"
    static let skip = "Skip"
    static let finish = "Finish"
    static let choose = "Choose\u{2026}"
    static let useSuggested = "Use the Suggested Folder"
    static let finalsName = "Finals folder"
    static let optional = "optional"
    static let canBeUsed = "Can be used"
    static let noClients = "No Clients Folder"
    static let checkAgain = "Check Again"
    static let skipped = "Skipped"
    static let clientsName = "Clients folder"
    static let accents = ["#2F8F86", "#8A6FB0", "#C46A4A", "#4A7FC4", "#B8A040"]

    static func title(_ step: SetupStep) -> String {
        switch step {
        case .welcome: "Welcome to LightTable"
        case .you: "Who are you working as?"
        case .finals: "Where do your finished photos go?"
        case .workbench: "Where should originals be edited from?"
        case .clients: "Do you work for clients?"
        case .done: "You are ready"
        }
    }

    static func stepName(_ step: SetupStep) -> String {
        switch step {
        case .welcome: "Welcome"
        case .you: "You"
        case .finals: "Finished photos"
        case .workbench: "Originals"
        case .clients: "Clients"
        case .done: "Done"
        }
    }

    static func lead(_ step: SetupStep) -> String {
        switch step {
        case .welcome: "LightTable keeps your photoshoots in order, from the card to the finished gallery, using ordinary Finder folders you choose."
        case .you: "A persona is one of your business identities, such as your studio name. One is enough; you can add more later in Settings \u{203A} Personas."
        case .finals: "Each photoshoot gets a folder here with a Finals folder inside it for your exported photos. Galleries are made from these. Nothing is moved into a library."
        case .workbench: "The RAW Workbench is where your camera files are copied for fast editing. It is never a backup, and it must be on this Mac or a drive plugged into it (not iCloud, not a network drive)."
        case .clients: "If you do, choose a Clients folder: LightTable makes one folder per client inside it for their details and documents (contracts, releases). Skip this if you only work for yourself."
        case .done: "Here is what LightTable will use. Nothing has been made or changed yet: Finish makes the folders and saves these settings. Change any of it later in Settings."
        }
    }

    static let welcomeNote = "About three minutes. Every choice can be changed later in Settings, and nothing is made on disk until you press Finish."
    static let nameLabel = "Persona name"
    static let namePlaceholder = "Your studio or portfolio name"
    static let nameNeeded = "A name is needed to carry on. It can be changed later."
    static let accentLabel = "Accent colour (optional)"
    static let youNote = "Business name, logo and web server are for publishing galleries and are set later in Settings \u{203A} Personas. The two example personas (Studio, Portfolio) are hidden once yours exists."
    static let finalsNote = "Suggested: a folder in Pictures named after your persona. iCloud Drive and external drives are both fine here."
    static let clientsNone = "No Clients folder. Photoshoots can still name a client; you'll be asked for a folder the first time one needs it."
    static let clientsNote = "LightTable never moves, renames or deletes anything in it unless you ask."
    static let checking = "Checking\u{2026}"
    static let notWritable = "LightTable can't make folders here (it is read-only, or this Mac's user can't write to it). Choose another folder."
    static let willBeMade = "This folder is not there yet; it is made when you press Finish."
    static let inICloud = "This folder is in iCloud Drive: photos still downloading appear as they arrive."
    static let sameDriveAsVault = "This is the same drive as your Photography Vault, so if that drive fails both copies go. Choose another drive if you can."
    static let settingsNotSaved = "LightTable can't save its settings now (they may still be downloading from iCloud Drive, or be from a newer LightTable), so nothing was made or changed."
    static let finishTitle = "Setup was not finished"
    static let homeLine = "LightTable is not set up yet: it needs to know where your finished photos and originals go."
    static let continueSetup = "Continue Setup"
    static let hide = "Hide"
    static let keepExamples = "Keep the example photoshoots to try things on"
    static let keepExamplesNote = "Made-up photos; hide them any time with View \u{203A} Show Example Galleries."
    static let nextTitle = "Next"
    static let nextSteps = ["Insert a card and choose New Photoshoot (\u{2318}N)",
                            "Pick your keepers, edit, and export to Finals",
                            "Make a gallery from the finals (web server: Settings \u{203A} Personas)"]
    static let thisMac = "This Mac"
    static let externalDrive = "An external drive"
    static let thisMacNote = "Pictures/RAW Workbench. Simplest; uses internal space."
    static let externalNote = "A fast SSD you keep plugged in. LightTable recognises it by its drive id."

    static func offline(_ drive: String) -> String {
        "The drive \(drive) isn't connected, so LightTable can't check it or record which drive it is. Connect it and check again, or choose a folder on this Mac."
    }

    static func lowSpace(free: String, typical: String) -> String {
        "\(free) free, less than two typical photoshoots (about \(typical) each). You can carry on; LightTable checks again before each copy."
    }

    static func space(free: String) -> String { "\(free) free on this drive." }

    static func hasPhotos(_ count: Int) -> String {
        "This folder already holds \(count) \(count == 1 ? "folder" : "folders") with photos in \(count == 1 ? "it" : "them"). After setup, add each one with New Photoshoot \u{203A} Use an existing folder. Nothing in them is moved or renamed."
    }

    static func couldNotMake(_ path: String) -> String { "LightTable could not make the folder \(path), so setup stopped there. Choose another folder and try again." }

    static func problem(_ problem: SetupFolderCheck.Problem, folder: String) -> String {
        switch problem {
        case let .refused(text): text
        case .notWritable: "\(folder): \(notWritable)"
        case let .offline(drive): "\(folder): \(offline(drive))"
        }
    }

    static func summary(_ label: String, _ value: String) -> String { "\(label): \(value)" }

    /// Every fixed line above, for the vocabulary check.
    static var all: [String] {
        SetupStep.allCases.flatMap { [title($0), stepName($0), lead($0)] }
            + [sheetTitle, menuItem, later, back, next, skip, finish, choose, useSuggested, finalsName, clientsName, welcomeNote,
               optional, canBeUsed, noClients, checkAgain, skipped,
               nameLabel, namePlaceholder, nameNeeded, accentLabel, youNote, finalsNote, clientsNone, clientsNote, checking,
               notWritable, willBeMade, inICloud, sameDriveAsVault, settingsNotSaved, finishTitle, homeLine, continueSetup, hide,
               keepExamples, keepExamplesNote, nextTitle, thisMac, externalDrive, thisMacNote, externalNote,
               offline("Fast SSD"), lowSpace(free: "18 GB", typical: "40 GB"), space(free: "212 GB"), hasPhotos(1), hasPhotos(14),
               couldNotMake("/Volumes/Fast SSD/RAW Workbench")] + nextSteps
    }
}

/// The one Setup of the window: whether its sheet is up, and what was chosen so far this session (Set Up Later and
/// Continue Setup come back to the same step).
@Observable
@MainActor
final class SetupCentre {
    static let shared = SetupCentre(preferences: .shared)

    @ObservationIgnored let preferences: PreferencesStore?
    private(set) var record: SetupRecord
    var showing = false
    var step = SetupStep.welcome
    var draft = SetupDraft()
    @ObservationIgnored private var started = false

    init(preferences: PreferencesStore?) {
        self.preferences = preferences
        record = SetupRecord(preferences: preferences)
    }

    static func registrations(_ preferences: PreferencesStore?) -> Int {
        PreferencesStore.bookmarkKeys.reduce(0) { $0 + (preferences?.bookmarks($1)?.count ?? 0) }
    }

    func decision(library: Library) -> SetupLaunch {
        let ready = !library.personas.notReady && !library.personas.paused && !library.places.notReady
        return SetupRules.atLaunch(record, settingsReady: ready, personas: library.personas.personas,
                                   registrations: Self.registrations(preferences), placesInUse: SetupRules.placesInUse(library.places))
    }

    /// At launch: waits while the settings are read, then marks an existing user finished or opens Setup for a new one.
    func atLaunch(library: Library, now: @escaping () -> Date = Date.init, pause: Duration = .seconds(2)) async {
        var outcome = decision(library: library)
        while outcome == .wait, !Task.isCancelled {
            try? await Task.sleep(for: pause)
            outcome = decision(library: library)
        }
        switch outcome {
        case .markFinished:
            record.finishedAt = now()
            record.save(to: preferences)
        case .offer:
            SetupRules.assistantOffForNewUser(preferences)
            open(library: library)
        case .wait, .nothing, .homeLine: break
        }
    }

    func open(library: Library) {
        if !started {
            draft = .prefilled(places: library.places, showDemo: library.showDemo)
            step = .welcome
            started = true
        }
        showing = true
    }

    func later(now: Date = .now) {
        record.laterAt = now
        record.save(to: preferences)
        showing = false
    }

    func hideHomeLine() {
        record.hidden = true
        record.save(to: preferences)
    }

    func finished() {
        record = SetupRecord(preferences: preferences)
        showing = false
        started = false
    }
}
