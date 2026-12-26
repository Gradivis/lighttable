//
//  ArtemisRequest.swift
//  LightTable
//
//  Combined pass, phase D2: a change Artemis asked for to where things are kept or
//  what is registered. It waits in the window (one at a time) and nothing happens until the user confirms it there; then
//  the window's own code runs it, with every check the window makes, so the bridge can do nothing the window could not.
//  None renames a file. Most change settings and listings only; the MCP ones that copy (create a photoshoot, ingest,
//  backups, named copy, add existing, migrate) make folders and copy. Ingest and named copy never replace, move or
//  delete a file. Back Up Now is the one that moves: a newer file replaces the Vault's copy and the replaced copy is
//  moved to Previous Edits, where only the newest earlier edit per file is kept, so an older one there is removed
//  (VaultMirror.swift). About and licence changes rewrite their record.
//  MULTI-b: each has a safety class for the approvals list (`ArtemisRequest.Safety`).
//

import Foundation
import Observation

struct ArtemisRequest: Identifiable, Equatable {
    enum Place: String, CaseIterable { case rawWorkbench = "raw_workbench", photographyVault = "photography_vault" }
    enum PersonaFolder: String, CaseIterable { case clients, templates, finals, rawWorkbench = "raw_workbench" }
    enum ClientsPlace: String, CaseIterable { case finals, rawWorkbench = "raw_workbench" }

    enum Action: Equatable {
        case storagePlace(Place, URL)
        case personaFolder(persona: String, PersonaFolder, URL)
        case clientsFolder(ClientsPlace, URL)
        case addBackupDestination(name: String, URL)
        case removeBackupDestination(id: String)
        case registerPhotoshoot(URL)
        case forget(Registration)
        case repoint(Registration, to: URL)
        /// MCP slice 1 (ArtemisIngestTools.swift): unlike the others these two write, through the window's own code:
        /// a new photoshoot's folders, and checked copies into a photoshoot that never replace a file there.
        case createPhotoshoot(NewPhotoshoot)
        case ingest(shoot: Photoshoot.ID, source: URL)
        /// MCP slice 2 (ArtemisBackupTools.swift): a checked backup of a photoshoot's originals to its enabled
        /// destinations (or the one named), and stopping one; neither replaces or deletes anything.
        /// `going`: the ids of the destinations the question named; `jobs`: the backups it asked to stop (Do It refuses on any change).
        case startBackup(shoot: Photoshoot.ID, destination: String?, going: [String])
        case stopBackup(shoot: Photoshoot.ID, jobs: [UUID])
        /// The gallery edit grant: Do It lets the gallery edit tools run on this one gallery for `lifetime`; nothing
        /// in it is changed by Do It itself.
        case allowGalleryEdits(Gallery.ID)
        /// MCP slice 3 (ArtemisAboutTool.swift): the About card's name, category and sub-group, record only.
        case setPhotoshootAbout(shoot: Photoshoot.ID, AboutChange)
        /// ASK-UX-e: several photoshoots' About cards, one question and one Do It.
        case setPhotoshootAbouts(AboutBatch)
        /// MCP-RAWWB (ArtemisIngestTools.swift): a RAW Workbench folder for a photoshoot that has none, record only.
        case setRawWorkbench(shoot: Photoshoot.ID, URL)
        /// MIGRATE-WB: migrate_originals with dry_run false; always asked. `destination`: the folder the question named.
        case migrateOriginals(shoot: Photoshoot.ID, destination: URL)
        /// MCP-BACKUP (ArtemisBackupTools.swift): Send Finals to Vault, which marks the photoshoot Complete.
        case completeToVault(shoot: Photoshoot.ID)
        /// LT-PHOTOSHOOT-RENAME (ArtemisRenameTool.swift): rename_photoshoot with dry_run false; always asked, orange.
        case renamePhotoshoot(shoot: Photoshoot.ID, newName: String, folderName: String)
        /// MCP-LICENCE (ArtemisLicenceTools.swift): a buyer added to licences.json, and a batch of licences recorded
        /// there; neither removes or deletes anything.
        case ensureBuyer(name: String, category: CustomerCategory)
        case grantLicences(LicenceBatch)
        /// MCP-ADD (ArtemisAddExistingTool.swift): a batch of folders added as photoshoots, their originals copied in.
        case addExistingPhotoshoots(AddExistingBatch)
        /// MCP-MOVE (ArtemisNamedCopyTool.swift): chosen originals copied in by name; the source only read.
        case copyOriginalsNamed(NamedCopy)
        /// MULTI-a (ArtemisBackupBatch.swift): back_up_now with items, the backups run one after another.
        case startBackups(BackupBatch)
        /// MCP-EDIT (ArtemisEditExportTools.swift): saved edits patched through the editor's own sessions, and an
        /// export through the Export sheet's own model (over finals only when `overwrite`, the old ones to the Trash).
        case setEditSettings(EditBatch)
        case exportPhotos(ExportOrder)
        /// LOCAL-WB (ArtemisLocalWorkbenchTools.swift): checkout_photoshoot and sync_back with dry_run false.
        /// `local`: the card folder the question named.
        case checkOut(shoot: Photoshoot.ID, local: URL)
        case syncBack(shoot: Photoshoot.ID)
        /// MCP-DUP: new versions of photos (duplicates), each named when asked; nothing is removed or changed.
        case duplicatePhotos(DuplicateBatch)
        /// MCP-VERSIONS-REARRANGE: Make main (two versions' edits swapped, both kept), renames and new orders of versions;
        /// nothing is removed.
        case arrangeVersions(ArrangeBatch)
        /// MATCH1: Match to This Frame, the frame's colour and tone onto other photos; always asked, orange.
        case matchToFrame(MatchOrder)
        /// MCP-LRPRESET (ArtemisPresetImportTools.swift): Lightroom presets written into the Presets folder; a changed
        /// one replaced only when `replace`.
        case importLightroomPresets(LightroomPresetOrder)
        /// FINAL-META (ArtemisFinalMetaTools.swift): finals' description, keywords and stars, saved as the user's own
        /// (analysis.json, picks.json); no photo file is touched.
        case setFinalMetadata(FinalMetaBatch)
        /// LT-EXPORT-ROWS (ArtemisFinalMetaTools.swift): finals.json rows for the photoshoot's unrecorded finals; no
        /// final is touched.
        case recordUnrecordedFinals(Photoshoot.ID)
        /// TOOLS2 (ArtemisViewTools.swift): Public Mode off, so flagged photos show clearly on this screen again.
        case turnOffPublicMode
        /// TOOLS2 (ArtemisMarksTools.swift): stars, picks, Rejected and content flags on originals (picks.json only).
        case setOriginalMarks(MarksBatch)
        /// TOOLS2: the Finals view's Send finals to gallery: a local gallery, never published. `client`: its id;
        /// `kept`: the Finals folder had a gallery.json when asked, so the question named its client instead.
        case sendFinalsToGallery(shoot: Photoshoot.ID, client: String?, kept: Bool)
        /// TOOLS2 (ArtemisCollageClientTools.swift): a new collage and its recipe in Collages folders, never over a file
        /// there; and a new client's folder and client.json.
        case makeCollage(CollageOrder)
        case createClient(NewClientOrder)
    }

    /// One About key as asked: what it was when Artemis asked, and what it becomes. Do It refuses when it is not
    /// what it was.
    struct AboutEdit: Equatable {
        let old: String?
        let new: String?
    }

    /// The keys set_photoshoot_about was given; a key left out is nil and is never touched.
    struct AboutChange: Equatable {
        var name: AboutEdit?
        var category: AboutEdit?
        var subGroup: AboutEdit?
        /// The category a sub-group asked for on its own was asked for in; Do It refuses when the photoshoot is in another.
        var categoryAtAsk: String?
        /// What the persona's list gains, worked out when asked: the question names it, and Do It refuses when it would
        /// now gain something else (an entry deleted from the list since, say).
        var addCategory: String?
        var addSubGroup: String?
        var isEmpty: Bool { name == nil && category == nil && subGroup == nil }
    }

    /// What create_photoshoot was asked for; the plan is worked out again when it is done.
    struct NewPhotoshoot: Equatable {
        let persona: String
        let name: String
        let kind: GalleryType
        let client: String?
        /// Its own RAW Workbench folder, or nil for the one New Photoshoot would choose.
        let workbench: URL?
        /// IMPORT-WB: a card or folder whose photos are copied in once it is made (create_photoshoot's source_path).
        var source: URL?
        /// Review fix (item 6a): the photoshoot's folder and RAW Workbench folder the question named; Do It refuses
        /// when the plan worked out again would make them anywhere else.
        var shownFolder: URL?
        var shownWorkbench: URL?
    }

    let id: String
    /// ASK-UX-a: the question as the sheet shows it; `summary` is its plain text, as Artemis is answered.
    var ask: ArtemisAsk
    let action: Action
    /// Review fix: when it was asked; one older than `lifetime` is never done (and a new request may take its place).
    var asked = Date()

    var summary: String { ask.plain }

    init(id: String, ask: ArtemisAsk, action: Action, asked: Date = Date()) {
        (self.id, self.ask, self.action, self.asked) = (id, ask.cleaned(), action, asked)
    }

    /// A question that is one sentence, with no facts.
    init(id: String, summary: String, action: Action, asked: Date = Date()) {
        self.init(id: id, ask: ArtemisAsk(title: summary), action: action, asked: asked)
    }

    /// ASK-UX: how long a request waits for the user, queued or shown, from when it was asked.
    /// MULTI-b: 6 hours (was 2), so a batch asked in the morning can wait for the approvals list.
    static let lifetime: TimeInterval = 6 * 60 * 60
    /// How long a gallery edit grant lasts after Do It.
    static let editGrant: TimeInterval = 600
    /// How long after Don't Artemis may not ask again.
    static let askAgainAfter: TimeInterval = 60

    func expired(at now: Date = .now) -> Bool { now.timeIntervalSince(asked) > Self.lifetime }

    static let title = "Assistant asks"
    static let confirm = "Do It"
    static let decline = "Don't"
    static let untouched = "Nothing on disk is moved, copied, renamed or deleted."
    /// ASK-UX-b: at most this many wait, shown and queued together. MULTI-b: 100 (was 50).
    static let maxWaiting = 100
    static let full = "\(maxWaiting) requests from the assistant are already waiting for the user in LightTable; ask again once some are answered."
    /// MULTI-b: a ticked row that was no longer waiting when its turn in Do It (n) came, with no recorded reason.
    static let noLongerWaiting = "That request was no longer waiting when Do It reached it, so nothing was done."
    static let alreadyWaiting = "The same request is already waiting for the user in LightTable."
    static let alreadyApproved = "The user has already approved the same request in LightTable; it starts in its turn (get_request follows it)."
    static func queued(_ ahead: Int) -> String {
        ahead == 0 ? "Queued in LightTable: it is shown once the sheet or alert open there closes."
                   : "Queued in LightTable: \(ahead) ahead of it. The user answers them from the approvals list, together or one by one."
    }
    /// ASK-UX-d: how many ended requests get_request remembers.
    static let outcomesKept = 200
    static let outcomeTitle = "Assistant's request"
    static let expiredNote = "That request from the assistant waited more than \(Int(lifetime / 3600)) hours, so nothing was done. Ask the assistant again if it is still wanted."
    /// The edit grant's question; the persona tells apart two galleries of one name.
    static func galleryEditsQuestion(_ name: String, persona: String?) -> ArtemisAsk {
        ArtemisAsk(title: "Let the assistant edit \u{201C}\(PhotoBomb.cutName(name))\u{201D} for 10 minutes?",
                   facts: [.init("Gallery", PhotoBomb.cutName(name)), .init("Persona", persona.map(PhotoBomb.cutName) ?? "no persona"),
                           .init("Edits", "ratings, flags, tags, cover and fields")],
                   footer: "Do It lets the assistant make these edits for 10 minutes. This answer changes nothing itself.")
    }
    /// Added to the question in Artemis's answer only, since Do It does not make the edit that asked.
    static let galleryEditsThen = "After the user's Do It, call this tool again to make the edit."
    static func coolingDown(_ seconds: Int) -> String {
        "The user said Don't a moment ago; nothing was asked. Ask again in \(seconds) s at the earliest, and only if the user wants it."
    }
}

/// MULTI-b (ASK-UX-h): what the approvals list shows of a request, and how safe it is to
/// approve among others.
extension ArtemisRequest {
    enum Safety: Equatable {
        /// Copies, adds or records, never removing anything: may be ticked when it arrives. Not all of it is free of
        /// replacing: Back Up Now replaces an older copy on the Vault (the replaced copy moved to Previous Edits, where
        /// only the newest earlier edit is kept), and
        /// About and licence changes overwrite the record's text (ASK-UX-h, for the user to confirm).
        case copyOnly
        /// Changes a listing or a setting (forgets, lists again, re-points, a storage place, the edit grant), or copies
        /// and also re-points or marks a photoshoot (migrate, Send Finals to Vault): never pre-ticked, orange.
        case listing
        /// Deletes, moves or overwrites: never pre-ticked, red. MCP-EDIT: export_photos over finals is the first.
        case destructive

        var preTicked: Bool { self == .copyOnly }
    }

    /// Exhaustive on purpose: a new action does not compile until it is given a class (a delete, move or overwrite is
    /// `.destructive`) and its one line.
    private var kind: (safety: Safety, writes: String) {
        switch action {
        case .storagePlace: (.listing, "Changes a storage place")
        case .personaFolder: (.listing, "Changes a persona's folder")
        case .clientsFolder: (.listing, "Changes the clients folder")
        case .addBackupDestination: (.listing, "Adds a backup destination")
        case .removeBackupDestination: (.listing, "Forgets a backup destination")
        case .registerPhotoshoot: (.listing, "Lists a photoshoot again")
        case .forget: (.listing, "Forgets a listing")
        case .repoint: (.listing, "Re-points a listing")
        case let .createPhotoshoot(new): (.copyOnly, new.source == nil ? "Makes a new photoshoot" : "Makes a new photoshoot, copies photos in")
        case .ingest: (.copyOnly, "Copies photos in")
        case .startBackup: (.copyOnly, "Backs up originals")
        case .stopBackup: (.listing, "Stops a backup")
        case .allowGalleryEdits: (.listing, "Lets the assistant edit the gallery for 10 minutes")
        case .setPhotoshootAbout: (.copyOnly, "Changes the About card")
        case let .setPhotoshootAbouts(batch): (.copyOnly, "Changes \(ArtemisAsk.count(batch.entries.filter(\.writes).count, "About card"))")
        case .setRawWorkbench: (.listing, "Sets the RAW Workbench folder")
        case .migrateOriginals: (.listing, "Copies originals to the RAW Workbench and reads them there")
        case .completeToVault: (.listing, "Sends finals to the Vault, marks it Complete")
        case .renamePhotoshoot: (.listing, "Renames a photoshoot, its finals and its folders (the old finals to the Trash once checked)")
        case .ensureBuyer: (.copyOnly, "Adds a buyer to licences.json")
        case .grantLicences: (.copyOnly, "Records licences")
        case let .addExistingPhotoshoots(batch): (.copyOnly, "Adds \(ArtemisAsk.count(batch.adds.count, "photoshoot")), copies originals in")
        case .copyOriginalsNamed: (.copyOnly, "Copies chosen originals in")
        case let .startBackups(batch): (.copyOnly, "Backs up \(ArtemisAsk.count(batch.runs.count, "photoshoot")) to the Vault")
        case let .setEditSettings(batch): (.listing, "Changes the saved edits of \(ArtemisAsk.count(batch.items.count, "photo version"))")
        case let .exportPhotos(order) where order.overwrite: (.destructive, "Exports photos over finals of the same name (the old ones to the Trash)")
        case .exportPhotos: (.copyOnly, "Exports photos")
        case .checkOut: (.copyOnly, "Copies a photoshoot to the Local RAW Workbench card and edits it there")
        case .syncBack: (.listing, "Copies newer edits into the RAW Workbench (replaced ones kept in Previous Edits), edits there again")
        case let .duplicatePhotos(batch): (.copyOnly, "Makes \(ArtemisAsk.count(batch.items.count, "new version")) of photos")
        case let .arrangeVersions(batch): (.listing, "Changes the versions of \(ArtemisAsk.count(Set(batch.items.map(\.file)).count, "photo")): main, names or order")
        case let .matchToFrame(order): (.listing, "Matches the colour and tone of \(ArtemisAsk.count(order.files.count, "photo")) to one frame")
        case let .importLightroomPresets(order) where order.replaces > 0:
            (.destructive, "Adds \(ArtemisAsk.count(order.files.count - order.replaces, "Lightroom preset")) to Presets, replaces \(order.replaces) changed")
        case let .importLightroomPresets(order): (.listing, "Adds \(ArtemisAsk.count(order.files.count, "Lightroom preset")) to Presets")
        case let .setFinalMetadata(batch): (.listing, "Sets the words or stars of \(ArtemisAsk.count(batch.finals.count, "final"))")
        case .recordUnrecordedFinals: (.listing, "Records finals in finals.json")
        case .turnOffPublicMode: (.listing, "Turns Public Mode off: flagged photos show clearly on this screen")
        case let .setOriginalMarks(batch): (.listing, "Changes the marks of \(ArtemisAsk.count(batch.changing.count, "original"))")
        case .sendFinalsToGallery: (.listing, "Makes a local gallery of the Finals folder")
        case let .makeCollage(order): (.listing, "Saves a new collage of \(ArtemisAsk.count(order.names.count, "final"))")
        case .createClient: (.listing, "Makes a client folder")
        }
    }

    var safety: Safety { kind.safety }
    /// What Do It writes, in one line.
    var writes: String { kind.writes }
    /// The photoshoot (or gallery) its question names, if it names one.
    var photoshootName: String? {
        (ask.facts.first { $0.label == "Photoshoot" } ?? ask.facts.first { $0.label == "Gallery" })?.value
    }

    func age(at now: Date = .now) -> String {
        now.timeIntervalSince(asked) < 60 ? "asked just now" : "asked \(Self.span(now.timeIntervalSince(asked))) ago"
    }

    func expiry(at now: Date = .now) -> String {
        let left = Self.lifetime - now.timeIntervalSince(asked)
        if left <= 0 { return "expired" }
        return left < 60 ? "expires in under a minute" : "expires in \(Self.span(left))"
    }

    /// "5 h 20 m", "12 m".
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) m" : "\(minutes) m"
    }
}

/// MULTI-b: which rows of the approvals list are ticked. A copy-only request is ticked when it first appears; any other
/// only by the user. Rows that leave the list leave the selection.
struct ArtemisApprovals: Equatable {
    private(set) var ticked: Set<String> = []
    private var seen: Set<String> = []

    mutating func sync(_ waiting: [ArtemisRequest]) {
        for request in waiting where !seen.contains(request.id) && request.safety.preTicked { ticked.insert(request.id) }
        seen = Set(waiting.map(\.id))
        ticked.formIntersection(seen)
    }

    mutating func toggle(_ id: String) {
        if ticked.contains(id) { ticked.remove(id) } else if seen.contains(id) { ticked.insert(id) }
    }

    mutating func selectAll() { ticked = seen }
    mutating func selectNone() { ticked = [] }

    /// The ticked requests, in list order.
    func chosen(_ waiting: [ArtemisRequest]) -> [ArtemisRequest] { waiting.filter { ticked.contains($0.id) } }

    /// "Do It (4)", or "Do It (4, 1 needs a closer look)" when any not pre-ticked kind is among them.
    func confirmLabel(_ waiting: [ArtemisRequest]) -> String {
        let chosen = chosen(waiting)
        let listing = chosen.filter { $0.safety == .listing }.count
        let destructive = chosen.filter { $0.safety == .destructive }.count
        var also: [String] = []
        if listing > 0 { also.append("\(listing) \(listing == 1 ? "needs" : "need") a closer look") }
        if destructive > 0 { also.append("\(destructive) \(destructive == 1 ? "deletes or moves" : "delete or move")") }
        return "\(ArtemisRequest.confirm) (\(([String(chosen.count)] + also).joined(separator: ", ")))"
    }

    func declineLabel(_ waiting: [ArtemisRequest]) -> String { "\(ArtemisRequest.decline) (\(chosen(waiting).count))" }

    /// What Return does in the approvals list.
    enum ReturnKey: Equatable { case doIt, later, none }

    /// ASK-UX-i: Return is Do It only when something is ticked and every ticked row is copy-only;
    /// otherwise Later, never Don't (Don't declines the whole ticked batch). Nothing while a batch runs.
    static func returnKey(_ ticked: [ArtemisRequest.Safety], running: Bool) -> ReturnKey {
        if running { return .none }
        return !ticked.isEmpty && ticked.allSatisfy { $0 == .copyOnly } ? .doIt : .later
    }

    func returnKey(_ waiting: [ArtemisRequest], running: Bool) -> ReturnKey {
        Self.returnKey(chosen(waiting).map(\.safety), running: running)
    }
}

/// ASK-UX-a: a request's question as the sheet shows it: a question for its title, one fact per
/// line, lists of photos or items (one per line), a small footer saying what changes and what does not, and file
/// internals (hashes, full paths and links) only under Details. `plain` is the same as text, for Artemis's answer.
struct ArtemisAsk: Equatable, Sendable {
    struct Fact: Equatable, Sendable {
        var label: String
        var value: String
        init(_ label: String, _ value: String) { (self.label, self.value) = (label, value) }
    }

    struct Section: Equatable, Sendable {
        var heading: String?
        var facts: [Fact] = []
        var lines: [String]
        init(_ heading: String?, facts: [Fact] = [], _ lines: [String]) { (self.heading, self.facts, self.lines) = (heading, facts, lines) }
    }

    var title: String
    var facts: [Fact] = []
    var sections: [Section] = []
    var footer = ""
    var details: [String] = []

    var plain: String {
        var out = [title] + facts.map { "\($0.label): \($0.value)" }
        for section in sections {
            if let heading = section.heading { out.append(heading + ":") }
            out += section.facts.map { "  \($0.label): \($0.value)" }
            out += section.lines.map { "- " + $0 }
        }
        if !footer.isEmpty { out.append(footer) }
        if !details.isEmpty { out.append("Details: " + details.joined(separator: "; ")) }
        return out.joined(separator: "\n")
    }

    /// Control and format characters (bidi overrides among them) taken out of every name and path, so it reads as what
    /// it does.
    func cleaned() -> ArtemisAsk {
        func fact(_ f: Fact) -> Fact { Fact(PhotoBomb.plain(f.label), PhotoBomb.plain(f.value)) }
        return ArtemisAsk(title: PhotoBomb.plain(title), facts: facts.map(fact),
                          sections: sections.map { Section($0.heading.map(PhotoBomb.plain), facts: $0.facts.map(fact), $0.lines.map(PhotoBomb.plain)) },
                          footer: PhotoBomb.plain(footer), details: details.map(PhotoBomb.plain))
    }

    /// yyyy-MM-dd as "25 Nov 2026"; anything else as it is.
    static func day(_ text: String) -> String {
        let parts = text.split(separator: "-")
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        guard parts.count == 3, let month = Int(parts[1]), (1...12).contains(month), let day = Int(parts[2]) else { return text }
        return "\(day) \(months[month - 1]) \(parts[0])"
    }

    /// A link without its scheme, "www." or a trailing slash: "pexels.com/photo/10000023". An ID is left as it is.
    static func link(_ text: String) -> String {
        var out = text
        for prefix in ["https://", "http://"] where out.lowercased().hasPrefix(prefix) { out = String(out.dropFirst(prefix.count)) }
        if out.lowercased().hasPrefix("www.") { out = String(out.dropFirst(4)) }
        if out.hasSuffix("/") { out.removeLast() }
        return out
    }

    /// A count with its noun: "1 photo", "3 photos".
    static func count(_ n: Int, _ noun: String, _ plural: String? = nil) -> String { "\(n) \(n == 1 ? noun : plural ?? noun + "s")" }
}

/// ASK-UX-d: how a request ended, for get_request.
struct ArtemisOutcome: Equatable, Sendable {
    enum State: String, Sendable { case done, failed, declined, expired, dropped }
    var state: State
    /// The problem, or why it was dropped; nil when done.
    var note: String?
    var at: Date
}

extension Library {
    /// ASK-UX-b: asks: shows the request at once when nothing is shown and `holdBack` is false (no sheet or alert is
    /// up), else queues it behind the others, first asked first. Nil when it waits, else why it can't: The user said
    /// Don't less than a minute ago, or `maxWaiting` already wait. Expired requests give way first.
    func ask(_ request: ArtemisRequest, now: Date = .now, holdBack: Bool = false) -> String? {
        if let declined = artemisDeclinedAt, now.timeIntervalSince(declined) < ArtemisRequest.askAgainAfter {
            return ArtemisRequest.coolingDown(Int((ArtemisRequest.askAgainAfter - now.timeIntervalSince(declined)).rounded(.up)))
        }
        dropExpiredArtemisRequests(now: now)
        guard artemisWaiting.count < ArtemisRequest.maxWaiting else { return ArtemisRequest.full }
        // MULTI-b: Later holds the list it was pressed on; the first request after the list emptied opens it again.
        // Review fix: yesterday's problems never show on a later list.
        if artemisWaiting.isEmpty {
            artemisLater = false
            artemisBatchProblems = []
            if !artemisBatchRunning { artemisRunner = nil }
        }
        artemisQueue.append(request)
        artemisApprovals.sync(artemisWaiting)
        if !holdBack { promoteArtemisRequest(now: now) }
        return nil
    }

    /// The shown request first, then the queue.
    var artemisWaiting: [ArtemisRequest] { (artemisRequest.map { [$0] } ?? []) + artemisQueue }

    /// One already waiting that asks for exactly this, so the same ask is not queued twice. MULTI-c review: also one a
    /// Do It (n) has approved and not yet started; not one running (a backup asked again backs up what was added since).
    func waitingArtemisRequest(for action: ArtemisRequest.Action) -> ArtemisRequest? {
        artemisWaiting.first { $0.action == action && !$0.expired() }
            ?? artemisRunner?.rows.first { $0.state == .waiting && $0.asked == action }?.request
    }

    /// How many wait ahead of it (0: it is shown), or nil when it is not waiting.
    func artemisPosition(_ id: String) -> Int? { artemisWaiting.firstIndex { $0.id == id } }

    /// Shows the next request when none is shown: the first asked that has not expired. The window calls it when a sheet
    /// or alert closes, since a request is held back while one is up.
    /// MULTI-c review: a Do It (n) takes its rows off the list at the click, so the next is refreshed as ever while it
    /// runs (the runner works each of its rows out again itself), and once more when it ends.
    func promoteArtemisRequest(now: Date = .now) {
        dropExpiredArtemisRequests(now: now)
        guard artemisRequest == nil, !artemisQueue.isEmpty else { return }
        artemisRequest = artemisQueue.removeFirst()
        startArtemisRefresh()
    }

    /// Works the shown request out again in the background; kept so a test can wait for it.
    /// Review fix: a newer refresh replaces the older, which then writes nothing.
    func startArtemisRefresh() {
        guard let shown = artemisRequest else { return }
        artemisRefresh?.cancel()
        artemisRefreshGeneration += 1
        let generation = artemisRefreshGeneration
        artemisRefresh = Task { await refreshArtemisRequest(shown.id, generation: generation) }
    }

    /// Requests that waited past `lifetime`, queued or shown, are dropped and never done. MULTI-c review: also while a
    /// Do It (n) runs, which can last hours: its rows left the list at the click, and their expiry was its own `now`.
    func dropExpiredArtemisRequests(now: Date = .now) {
        for request in artemisQueue where request.expired(at: now) { finishArtemisRequest(request.id, .expired, ArtemisRequest.expiredNote, now: now) }
        artemisQueue.removeAll { $0.expired(at: now) }
        if let shown = artemisRequest, shown.expired(at: now) {
            finishArtemisRequest(shown.id, .expired, ArtemisRequest.expiredNote, now: now)
            artemisRequest = nil
        }
    }

    /// Don't on the shown request: drops it only, and the next one is shown.
    func declineArtemisRequest(now: Date = .now) {
        guard let shown = artemisRequest else { return }
        artemisRequest = nil
        artemisDeclinedAt = now
        finishArtemisRequest(shown.id, .declined, nil, now: now)
        promoteArtemisRequest(now: now)
    }

    /// The X on a queued request: drops that one only, as Don't does.
    func declineQueuedArtemisRequest(id: String, now: Date = .now) {
        guard artemisQueue.contains(where: { $0.id == id }) else { return }
        artemisQueue.removeAll { $0.id == id }
        artemisDeclinedAt = now
        finishArtemisRequest(id, .declined, nil, now: now)
    }

    /// The check on a queued request: worked out again where it has a plan (so one queued behind another on the same
    /// photos is not refused as changed), then done. Nil when done, else one sentence.
    func approveQueuedArtemisRequest(id: String, now: Date = .now) async -> String? {
        guard let request = artemisQueue.first(where: { $0.id == id }) else { return nil }
        artemisQueue.removeAll { $0.id == id }
        guard let fresh = await refreshed(request) else { return artemisOutcomes[id]?.note }
        defer { artemisCopiesStarted[id] = nil }
        return await perform(fresh, now: now)
    }

    /// MULTI-b: Do It (n) on the approvals list. MULTI-c (ASK-UX-i): every ticked request is taken off the list at the
    /// click, in list order (shown or queued); one no longer waiting, or expired at the click, is reported at once. The
    /// rest go to an `ArtemisRunner`: backups and Send Finals to Vault one after another in one chain, ingest and named
    /// copy one after another per photoshoot, everything else at once; each row is worked out again just before it runs,
    /// so against what the rows before it did. One `now` for the whole batch: a row that lapses while it waits still
    /// runs; nothing is dropped for expiry while it runs. Returns when every row has ended; every ticked row that is not
    /// done gives one problem, in list order (`artemisBatchProblems`). A second batch while one runs does nothing.
    @discardableResult
    func approveArtemisRequests(_ ids: [String], now: Date = .now) async -> [String] {
        guard !artemisBatchRunning else { return [] }
        artemisBatchRunning = true
        artemisBatchProblems = []
        var early: [String: String] = [:]
        var taken: [ArtemisRequest] = []
        for id in ids {
            let request: ArtemisRequest?
            if artemisRequest?.id == id {
                // Taken without showing the next, so nothing is dropped for expiry by the clock until every row is taken.
                request = artemisRequest
                artemisRequest = nil
            } else if let index = artemisQueue.firstIndex(where: { $0.id == id }) {
                request = artemisQueue.remove(at: index)
            } else {
                request = nil
            }
            guard let request else {
                early[id] = artemisOutcomes[id]?.note ?? ArtemisRequest.noLongerWaiting
                continue
            }
            // Review fix: expired at the click is reported as expired, never worked out again and dropped.
            if request.expired(at: now) {
                finishArtemisRequest(id, .expired, ArtemisRequest.expiredNote, now: now)
                early[id] = ArtemisRequest.expiredNote
                continue
            }
            taken.append(request)
        }
        promoteArtemisRequest(now: now)
        let runner = ArtemisRunner(taken) { [unowned self] request in
            if let seam = self.artemisRunSeam { return await seam(request) }
            return await self.artemisRun(request, now: now)
        }
        runner.skipped = { [weak self] row in self?.finishArtemisRequest(row.id, .dropped, row.note) }
        runner.failed = { [unowned self] request in self.artemisFailureMarks(request) }
        artemisRunner = runner
        let quitting = NotificationCenter.default.addObserver(forName: Self.willTerminate, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { runner.quit() }
        }
        await runner.start()
        NotificationCenter.default.removeObserver(quitting)
        let problems = ids.compactMap { early[$0] ?? runner.problem($0) }
        artemisBatchRunning = false
        artemisBatchProblems = problems
        dropExpiredArtemisRequests()
        if artemisRequest == nil { promoteArtemisRequest() } else { startArtemisRefresh() }
        return problems
    }

    /// NSApplication.willTerminateNotification, named here so the model needs no AppKit.
    static let willTerminate = Notification.Name("NSApplicationWillTerminateNotification")
    /// What a failed row of Do It (n) marks. Third review: a batch of backups marks only the photoshoots it did not back
    /// up (and its chain): MULTI nits, those that failed and those never started after them; otherwise `failureKeys`.
    func artemisFailureMarks(_ request: ArtemisRequest) -> Set<String> {
        guard case .startBackups = request.action, let sequence = artemisBackupSequence, sequence.request == request.id,
              !(sequence.failed.isEmpty && sequence.notRun.isEmpty) else { return request.failureKeys }
        return Set(["chain:vault"] + (sequence.failed + sequence.notRun).map { ArtemisRequest.folderKey($0.shoot) })
    }

    /// The longest a stop row waits for the runs it stopped to end.
    static let stopSettleCap = Duration.seconds(120)

    /// MULTI-c: one row of a Do It (n): worked out again, done through the window's own code, then, for work that goes on
    /// after Do It (an ingest, a backup, Send Finals to Vault), waited on until it ends, so the next row of its chain
    /// starts after it. The outcome is recorded as it goes.
    func artemisRun(_ request: ArtemisRequest, now: Date) async -> ArtemisRunner.End {
        guard let fresh = await refreshed(request) else { return .dropped(artemisOutcomes[request.id]?.note ?? ArtemisRequest.noLongerWaiting) }
        artemisRunner?.replanned(fresh)
        let before = Set(backupJobs.values.map(\.id))
        let problem = await perform(fresh, now: now)
        // Third review: the copies of the photoshoots this Do It made or added, by id (never another row's); taken off
        // whether or not it was done.
        let copying = artemisCopiesStarted.removeValue(forKey: request.id) ?? []
        if let problem { return .failed(problem) }
        // MULTI-c review: the backups this Do It started (of its own photoshoot only), held now, so a later run on the
        // same destination can't hide them.
        let mine = fresh.touches
        let started = backupJobs.values.filter { !before.contains($0.id) && mine.contains(ArtemisRequest.folderKey($0.shoot.id)) }
        let copies = copying.compactMap { ingestJobs[$0] }
        guard let failure = await artemisSettled(fresh, backups: started, copies: copies) else { return .done }
        finishArtemisRequest(request.id, .failed, failure)
        return .failed(failure)
    }

    /// Waits for the work Do It started to end; why it did not end cleanly, or nil.
    func artemisSettled(_ request: ArtemisRequest, backups: [BackupJob], copies: [IngestJob] = []) async -> String? {
        func waitWhile(_ busy: () -> Bool) async {
            while busy() { try? await Task.sleep(for: .milliseconds(250)) }
        }
        switch request.action {
        case let .ingest(id, _):
            return await artemisIngestSettled(id)
        case let .copyOriginalsNamed(copy):
            return await artemisIngestSettled(copy.shoot)
        case .startBackup:
            await waitWhile { backups.contains(where: \.running) }
            await endedRefresh?.value
            return backups.compactMap { $0.result?.batchFailure ?? ($0.result == nil ? "It ended without a result." : nil) }.first
        // MULTI nits: a stop ends once the runs it stopped have ended (job.stop() does not wait), so a backup of the same
        // photoshoot after it is not refused as already running. Bounded: a run that never ends releases it at the cap.
        case let .stopBackup(id, _):
            let stopped = backupJobs.values.filter { $0.running && $0.shoot.id == id }
            guard !stopped.isEmpty else { return nil }
            let cap = ContinuousClock.now.advanced(by: Self.stopSettleCap)
            await waitWhile { stopped.contains(where: \.running) && ContinuousClock.now < cap }
            await endedRefresh?.value
            return nil
        case .startBackups:
            guard let sequence = artemisBackupSequence, sequence.request == request.id else { return nil }
            await waitWhile { !sequence.finished }
            return sequence.failed.isEmpty && sequence.notRun.isEmpty ? nil : artemisBackupBatchNote(sequence)
        // MULTI-c delta review: a new or added photoshoot's originals copy runs on after Do It; the row ends with it (the
        // jobs of the photoshoots it made, even one that was already running).
        case .createPhotoshoot, .addExistingPhotoshoots:
            for job in copies { await job.finished() }
            return copies.compactMap { $0.result?.batchFailure }.first
        case let .completeToVault(id):
            await artemisVaultCopy?.value
            guard let outcome = artemisVaultCopyResults[id] else { return "It ended without a result." }
            return outcome.batchFailure
        default:
            return nil
        }
    }

    private func artemisIngestSettled(_ id: Photoshoot.ID) async -> String? {
        guard let shoot = photoshoot(id), let job = ingestJob(for: shoot) else { return nil }
        await job.finished()
        return job.result?.batchFailure
    }

    /// MULTI-b: Don't (n): each ticked request dropped as its own Don't or X would.
    func declineArtemisRequests(_ ids: [String], now: Date = .now) {
        guard !artemisBatchRunning else { return }
        for id in ids {
            if artemisRequest?.id == id { declineArtemisRequest(now: now) } else { declineQueuedArtemisRequest(id: id, now: now) }
        }
    }

    /// MULTI-b: Later: the list closes with everything still waiting. MULTI-c (ASK-UX-i): also while a batch runs, which
    /// goes on behind it; Artemis (n) in the top bar says how many still run and opens the list again.
    func laterArtemisApprovals() {
        artemisLater = true
    }

    /// The top bar's button, or nil when nothing waits or runs.
    /// MULTI-c review: "Artemis (2 waiting, 1 running, 3 to start)": waiting for an answer in the list, running now, and
    /// approved but waiting for their turn; the parts that are none are left out.
    var artemisBadge: String? {
        let running = artemisBatchRunning ? artemisRunner?.runningCount ?? 0 : 0
        let toStart = artemisBatchRunning ? artemisRunner?.waitingCount ?? 0 : 0
        guard !artemisWaiting.isEmpty || running + toStart > 0 else { return nil }
        guard running + toStart > 0 else { return "Assistant (\(artemisWaiting.count))" }
        var parts = artemisWaiting.isEmpty ? [] : ["\(artemisWaiting.count) waiting"]
        if running > 0 { parts.append("\(running) running") }
        if toStart > 0 { parts.append("\(toStart) to start") }
        return "Assistant (\(parts.joined(separator: ", ")))"
    }

    /// MULTI-b: the top bar's Artemis (n): the approvals list again, after Later or while held back under a sheet.
    func showArtemisApprovals(now: Date = .now) {
        artemisLater = false
        promoteArtemisRequest(now: now)
    }

    /// Review fix: Do It takes the request at once, in the button's own action, so the question can't show it again
    /// or be answered twice; `perform` then runs it. The next one is shown.
    func takeArtemisRequest() -> ArtemisRequest? {
        defer {
            artemisRequest = nil
            promoteArtemisRequest()
        }
        return artemisRequest
    }

    /// ASK-UX-b: a request whose plan may have moved on while it was queued (licences, an About card) is worked out
    /// again when it is shown, and its question with it. One that would now change nothing is dropped. MULTI-b review:
    /// nothing is recorded when it was taken (a batch Do It) while it was being worked out.
    /// `generation`: the background refresh's; nothing is written when a newer one has started since.
    func refreshArtemisRequest(_ id: String, generation: Int? = nil) async {
        guard let shown = artemisRequest, shown.id == id else { return }
        let (fresh, dropped) = await replanned(shown)
        guard artemisRequest?.id == id, generation.map({ $0 == artemisRefreshGeneration }) ?? true else { return }
        if let fresh {
            artemisRequest = fresh
        } else {
            finishArtemisRequest(id, .dropped, dropped)
            artemisRequest = nil
            promoteArtemisRequest()
        }
    }

    /// The request worked out again now, or nil (its outcome recorded) when it would change nothing or can't be done.
    func refreshed(_ request: ArtemisRequest) async -> ArtemisRequest? {
        let (fresh, dropped) = await replanned(request)
        if fresh == nil { finishArtemisRequest(request.id, .dropped, dropped) }
        return fresh
    }

    /// The request worked out again, or nil and why it would now change nothing. Records nothing.
    private func replanned(_ request: ArtemisRequest) async -> (ArtemisRequest?, String?) {
        switch request.action {
        case let .grantLicences(batch):
            guard let fresh = try? await licenceBatchPlan(batch.groups.map(\.ask)) else { return (request, nil) }
            guard fresh.writes else { return (nil, "Nothing is left to record: every licence it asked for is recorded already.") }
            return (ArtemisRequest(id: request.id, ask: licenceGrantQuestion(fresh), action: .grantLicences(fresh), asked: request.asked), nil)
        case let .setPhotoshootAbout(id, change):
            guard let shoot = photoshoot(id), let fresh = try? artemisAboutChange(shoot, AboutAsk(change)) else { return (request, nil) }
            guard !fresh.isEmpty else { return (nil, "Nothing is left to change: the About card already reads as asked.") }
            return (ArtemisRequest(id: request.id, ask: artemisAboutQuestion(shoot, fresh), action: .setPhotoshootAbout(shoot: id, fresh), asked: request.asked), nil)
        case let .setPhotoshootAbouts(batch):
            let fresh = artemisAboutBatch(batch.asks)
            guard fresh.writes else { return (nil, "Nothing is left to change: every About card already reads as asked, or can't be changed now.") }
            return (ArtemisRequest(id: request.id, ask: artemisAboutBatchQuestion(fresh), action: .setPhotoshootAbouts(fresh), asked: request.asked), nil)
        // MULTI-c: the copies and backups are worked out again too, but only ever narrowed: what now differs in any
        // other way is left as asked, and Do It's own check then refuses it as changed. Ingest has no plan to work out
        // (Do It checks the photoshoot and card itself).
        case let .startBackup(id, destination, going):
            guard let shoot = photoshoot(id), let fresh = try? artemisBackupCheck(shoot, destination: destination).map(\.id),
                  !fresh.isEmpty, Set(fresh) != Set(going), Set(fresh).isSubset(of: going) else { return (request, nil) }
            return (ArtemisRequest(id: request.id, ask: request.ask, action: .startBackup(shoot: id, destination: destination, going: fresh), asked: request.asked), nil)
        case let .startBackups(batch):
            let fresh = artemisBackupBatch(batch.runs.map(\.asked))
            guard fresh.entries != batch.runs else { return (request, nil) }
            let going = Dictionary(batch.runs.compactMap { e in e.shoot.map { ($0, Set(e.going)) } }, uniquingKeysWith: { a, _ in a })
            let kept = fresh.runs.filter { e in e.shoot.flatMap { going[$0] }.map { Set(e.going).isSubset(of: $0) } ?? false }
            guard !kept.isEmpty else { return (nil, "Nothing is left to back up: none of its photoshoots can be backed up as asked now.") }
            let narrowed = artemisBackupBatch(kept.map(\.asked))
            return (ArtemisRequest(id: request.id, ask: artemisBackupBatchQuestion(narrowed), action: .startBackups(narrowed), asked: request.asked), nil)
        case let .copyOriginalsNamed(copy):
            guard let shoot = photoshoot(copy.shoot), let found = try? await artemisNamedCopy(shoot, from: copy.source, names: copy.names),
                  found.0 != copy, Set(found.0.files).isSubset(of: copy.files) else { return (request, nil) }
            let (fresh, matches) = found
            let missing = matches.filter(\.files.isEmpty).map(\.name)
            return (ArtemisRequest(id: request.id, ask: artemisNamedCopyQuestion(shoot, fresh, missing: missing), action: .copyOriginalsNamed(fresh), asked: request.asked), nil)
        case let .addExistingPhotoshoots(batch):
            let (fresh, _) = await artemisAddExistingPlan(batch.asks)
            guard fresh != batch, fresh.adds.isEmpty else { return (request, nil) }
            return (nil, "Nothing is left to add: every folder it asked for is listed already or can't be added now.")
        default:
            return (request, nil)
        }
    }

    func finishArtemisRequest(_ id: String, _ state: ArtemisOutcome.State, _ note: String?, now: Date = .now) {
        if artemisOutcomes[id] == nil { artemisOutcomeOrder.append(id) }
        artemisOutcomes[id] = ArtemisOutcome(state: state, note: note, at: now)
        while artemisOutcomeOrder.count > ArtemisRequest.outcomesKept { artemisOutcomes[artemisOutcomeOrder.removeFirst()] = nil }
    }

    /// The user confirmed: runs the request through the window's own code. Nil when done, else one sentence.
    /// `at` is the monotonic time an edit grant counts from, so setting the Mac's clock back cannot stretch one.
    func perform(_ request: ArtemisRequest, now: Date = .now, at instant: ContinuousClock.Instant = .now) async -> String? {
        if request.expired(at: now) {
            finishArtemisRequest(request.id, .expired, ArtemisRequest.expiredNote, now: now)
            return ArtemisRequest.expiredNote
        }
        let problem = await apply(request.action, request: request.id, at: instant)
        // MULTI-a: a batch of backups goes on after Do It; its note says how far it has got, and is kept current.
        let progress = artemisBackupSequence.flatMap { $0.request == request.id ? artemisBackupBatchNote($0) : nil }
        finishArtemisRequest(request.id, problem == nil ? .done : .failed, problem ?? progress ?? artemisExportNotes.removeValue(forKey: request.id), now: now)
        return problem
    }

    /// Whether the user's Do It on "Artemis asks to edit" for this gallery is less than `lifetime` old.
    func artemisMayEdit(_ gallery: Gallery.ID, at instant: ContinuousClock.Instant = .now) -> Bool {
        artemisGalleryEdits[gallery].map { instant < $0 } ?? false
    }

    /// Review fix (item 6b): takes the request only when it is the one whose question was shown, so a request that
    /// took an expired one's place while the alert stayed up is never done on the old text's Do It.
    func takeArtemisRequest(id: String) -> ArtemisRequest? {
        guard artemisRequest?.id == id else { return nil }
        return takeArtemisRequest()
    }

    /// Take and perform, as the Do It button does.
    @discardableResult
    func confirmArtemisRequest(now: Date = .now, at instant: ContinuousClock.Instant = .now) async -> String? {
        guard let request = takeArtemisRequest() else { return nil }
        // Only a row of Do It (n) waits on the copies it started; a single Do It does not keep them.
        defer { artemisCopiesStarted[request.id] = nil }
        return await perform(request, now: now, at: instant)
    }

    private func apply(_ action: ArtemisRequest.Action, request: String, at instant: ContinuousClock.Instant) async -> String? {
        switch action {
        case let .allowGalleryEdits(gallery):
            artemisGalleryEdits[gallery] = instant.advanced(by: .seconds(ArtemisRequest.editGrant))
            return nil
        case let .storagePlace(.rawWorkbench, folder):
            return places.setRawWorkbench(folder, probe: volumeProbe)
        case let .storagePlace(.photographyVault, folder):
            return places.setPhotographyVault(folder, probe: volumeProbe)
        case let .personaFolder(id, kind, folder):
            // As Settings › Personas: the RAW Workbench folder is refused in iCloud, a cloud folder or on a network drive.
            guard var persona = personas.persona(id) else { return "That persona is not there any more, so nothing was changed." }
            switch kind {
            case .clients: persona.clientsFolder = FolderRef(folder)
            case .templates: persona.templatesFolder = FolderRef(folder)
            case .finals: persona.finalsFolder = FolderRef(folder)
            case .rawWorkbench:
                if let refusal = RawWorkbench.refusal(folder) { return refusal }
                persona.photoDumpFolder = FolderRef(folder)
            }
            personas.update(persona)
            await clientsFolderChanged()
            return nil
        case let .clientsFolder(.finals, folder):
            places.finalsClientsFolder = FolderRef(folder)
            return nil
        case let .clientsFolder(.rawWorkbench, folder):
            return places.setPhotoDumpClientsFolder(folder)
        case let .addBackupDestination(name, folder):
            _ = places.addBackup(name: name, root: FolderRef(folder))
            return nil
        case let .removeBackupDestination(id):
            // Forgets the destination only, as Remove Destination does: nothing on it is touched.
            guard places.backups.contains(where: { $0.id == id }) else { return "That backup destination is not there any more, so nothing was changed." }
            places.removeBackup(id)
            return nil
        case let .registerPhotoshoot(folder):
            let plan = registrationPlan(folder)
            guard plan?.relists == true, let plan else { return plan?.problem ?? Self.notAPhotoshoot }
            do { _ = try addExistingPhotoshoot(plan) } catch { return error.localizedDescription }
            return nil
        case let .forget(r):
            return forget(r)
        case let .repoint(r, folder):
            return repoint(await repointCheck(r, to: folder))
        case let .createPhotoshoot(asked):
            do {
                let (shoot, copying) = try await artemisCreateCopying(asked)
                if copying != nil { artemisCopiesStarted[request] = [shoot.id] }
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .ingest(id, source):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was copied." }
            do { _ = try await artemisIngest(shoot, from: source) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .startBackup(id, destination, going):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was backed up." }
            do { _ = try artemisStartBackup(shoot, destination: destination, expecting: going) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .stopBackup(id, jobs):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was stopped." }
            do { _ = try artemisStopBackup(shoot, expecting: jobs) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .setPhotoshootAbout(id, change):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was changed." }
            do { _ = try artemisSetAbout(shoot, change) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .setPhotoshootAbouts(batch):
            return artemisSetAbouts(batch).problem
        case let .setRawWorkbench(id, folder):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was changed." }
            do { try artemisSetWorkbench(shoot, folder) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .migrateOriginals(id, destination):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was copied." }
            do { _ = try await migrateOriginalsToWorkbench(shoot, dryRun: false, expecting: destination) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .renamePhotoshoot(id, newName, folderName):
            return await artemisRename(id, newName: newName, folderName: folderName)
        case let .completeToVault(id):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was sent." }
            do { try artemisStartVaultCopy(shoot) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .ensureBuyer(name, category):
            return await artemisEnsureBuyer(name: name, category: category)
        case let .grantLicences(grant):
            return await artemisGrant(grant)
        case let .addExistingPhotoshoots(batch):
            let (result, problem) = await artemisAddExisting(batch.asks, expecting: batch)
            if problem == nil { artemisCopiesStarted[request] = result?.added.filter { $0.copying != nil }.map(\.shoot) ?? [] }
            return problem
        case let .copyOriginalsNamed(copy):
            do { _ = try await artemisCopyNamed(copy) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .startBackups(batch):
            return artemisStartBackupBatch(batch, request: request)
        case let .setEditSettings(batch):
            do {
                let problems = try await artemisApplyEdits(batch).compactMap { o in o.problem.map { "\(o.file.lastPathComponent) \(o.version): \($0)" } }
                return problems.isEmpty ? nil : problems.joined(separator: "; ")
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        case let .exportPhotos(order):
            return await artemisExport(order, request: request)
        case let .checkOut(id, local):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was copied." }
            do { _ = try await checkOutToLocal(shoot, dryRun: false, expecting: local) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
            return nil
        case let .syncBack(id):
            guard let shoot = photoshoot(id) else { return "That photoshoot is not listed any more, so nothing was copied." }
            do {
                let result = try await syncBack(shoot)
                return result.done ? nil : result.lines.joined(separator: " ")
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        case let .duplicatePhotos(batch):
            do {
                let made = try await artemisDuplicate(batch)
                let problems = made.compactMap { m in m.problem.map { "\(m.file.lastPathComponent) \(m.name): \($0)" } }
                if !problems.isEmpty { return problems.joined(separator: "; ") }
                artemisExportNotes[request] = made.map { "\($0.file.lastPathComponent) \($0.name) (id \($0.id ?? ""))" }.joined(separator: "; ")
                return nil
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        case let .arrangeVersions(batch):
            do {
                let done = try await artemisArrange(batch)
                let problems = done.compactMap { o in o.problem.map { "\(o.file.lastPathComponent) (\(o.step)): \($0)" } }
                return problems.isEmpty ? nil : problems.joined(separator: "; ")
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        case let .matchToFrame(order):
            return await artemisMatch(order)
        case let .importLightroomPresets(order):
            let (bridge, folder) = artemisPresetPlace()
            do {
                let plan = try await LightroomPresetImport.plan(order.paths, source: order.source, bridge: bridge, folder: folder)
                let outcome = LightroomPresetImport.run(plan, replace: order.replace, only: Set(order.files), folder: folder)
                NotificationCenter.default.post(name: PresetImport.didImport, object: nil)
                artemisExportNotes[request] = LightroomPresetOrder.note(outcome)
                return outcome.skipped.isEmpty ? nil : LightroomPresetOrder.note(outcome)
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        case let .setFinalMetadata(batch):
            do {
                let problems = try await artemisSetFinalMeta(batch).compactMap { o in o.problem.map { "\(o.name): \($0)" } }
                return problems.isEmpty ? nil : problems.joined(separator: "; ")
            } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
        case let .recordUnrecordedFinals(shoot):
            return artemisRecordUnrecordedFinals(shoot)
        case .turnOffPublicMode:
            artemisPublicModeOff()
            return nil
        case let .setOriginalMarks(batch):
            return await artemisSetMarks(batch)
        case let .sendFinalsToGallery(shoot, client, kept):
            return artemisSendFinalsToGallery(shoot, client: client, kept: kept, request: request)
        case let .makeCollage(order):
            return await artemisMakeCollage(order, request: request)
        case let .createClient(order):
            return artemisCreateClient(order, request: request)
        }
    }

    static let notAPhotoshoot = "That folder has no photoshoot.json, so it is not a photoshoot to list. A new photoshoot is made in LightTable (New Photoshoot or Add an Existing Photoshoot)."

    /// Add an Existing Photoshoot's own plan for a folder that is a photoshoot already: listed again as it is, nothing
    /// written. Nil without a persona to hand it (the record's own persona is used whatever it is).
    func registrationPlan(_ folder: URL) -> ExistingPhotoshootPlan? {
        guard let persona = personas.personas.first else { return nil }
        return .make(folder: folder, name: folder.lastPathComponent, kind: .portfolio, persona: persona, client: nil, originals: nil, finals: nil,
                     addGallery: false, registeredOffline: isRegisteredOffline(folder), listed: isListedPhotoshoot(folder))
    }
}

extension ArtemisRequest {
    /// MULTI-c: the chain a row of Do It (n) waits in, or nil. Backups and Send Finals to Vault share one (the Vault takes
    /// one photoshoot at a time); ingest and named copy one per photoshoot (an ingest into it refuses another). A failure
    /// stops the rest of its chain.
    var chain: String? {
        switch action {
        case .startBackup, .startBackups, .completeToVault: "vault"
        case let .ingest(shoot, _): "photoshoot:" + shoot.path
        case let .copyOriginalsNamed(copy): "photoshoot:" + copy.shoot.path
        default: nil
        }
    }

    /// MULTI-c review: the photoshoots it acts on, where the action names them; a row waits for every row before it that
    /// acts on any of the same.
    var touches: Set<String> {
        switch action {
        case let .ingest(shoot, _), let .startBackup(shoot, _, _), let .stopBackup(shoot, _), let .setPhotoshootAbout(shoot, _),
             let .setRawWorkbench(shoot, _), let .migrateOriginals(shoot, _), let .completeToVault(shoot), let .checkOut(shoot, _), let .syncBack(shoot),
             let .renamePhotoshoot(shoot, _, _):
            [Self.folderKey(shoot)]
        case let .copyOriginalsNamed(copy): [Self.folderKey(copy.shoot)]
        case let .setEditSettings(batch): [Self.folderKey(batch.shoot)]
        case let .exportPhotos(order): [Self.folderKey(order.shoot)]
        case let .duplicatePhotos(batch): [Self.folderKey(batch.shoot)]
        case let .arrangeVersions(batch): [Self.folderKey(batch.shoot)]
        case let .matchToFrame(order): [Self.folderKey(order.shoot)]
        case let .setFinalMetadata(batch): [Self.folderKey(batch.shoot)]
        case let .setOriginalMarks(batch): [Self.folderKey(batch.shoot)]
        case let .sendFinalsToGallery(shoot, _, _): [Self.folderKey(shoot)]
        case let .recordUnrecordedFinals(shoot): [Self.folderKey(shoot)]
        case let .startBackups(batch): Set(batch.runs.compactMap { $0.shoot.map(Self.folderKey) })
        case let .setPhotoshootAbouts(batch): Set(batch.entries.map { Self.folderKey($0.shoot) })
        case let .registerPhotoshoot(folder): [Self.folderKey(folder)]
        // MULTI-c delta review: rows that would race on one record share a key, so they run one after another: every
        // licence change (a buyer added twice under one name), a new photoshoot's name, an added folder.
        case .ensureBuyer, .grantLicences: ["licences"]
        case let .createPhotoshoot(new): Set([Self.nameKey(new.name)] + [new.shownFolder.map(Self.folderKey)].compactMap { $0 })
        case let .addExistingPhotoshoots(batch): Set(batch.asks.flatMap { [Self.nameKey($0.name), Self.folderKey($0.folder)] })
        default: []
        }
    }

    /// MULTI-c third review: what a failure of this row marks, and what an earlier failure stops it on: its chain; its
    /// photoshoot only for the rows that copy (ingest, named copy, backups, migrate, Send Finals to Vault); a buyer's
    /// name for licence rows; a name and folder for a new or added photoshoot. Narrower than `touches`, so a refused
    /// About change stops nothing and one refused grant stops only that buyer's rows.
    var failureKeys: Set<String> {
        var keys: Set<String> = chain.map { ["chain:" + $0] } ?? []
        switch action {
        case let .ingest(shoot, _), let .startBackup(shoot, _, _), let .migrateOriginals(shoot, _), let .completeToVault(shoot),
             let .checkOut(shoot, _), let .syncBack(shoot), let .renamePhotoshoot(shoot, _, _):
            keys.insert(Self.folderKey(shoot))
        case let .copyOriginalsNamed(copy): keys.insert(Self.folderKey(copy.shoot))
        case let .startBackups(batch): keys.formUnion(batch.runs.compactMap { $0.shoot.map(Self.folderKey) })
        case let .ensureBuyer(name, _): keys.insert("buyer:" + Self.normalised(name))
        case let .grantLicences(batch): keys.formUnion(batch.groups.map { "buyer:" + Self.normalised($0.ask.buyer) })
        case .createPhotoshoot, .addExistingPhotoshoots: keys.formUnion(touches)
        default: break
        }
        return keys
    }

    static func folderKey(_ folder: URL) -> String { Library.workingCopyKey(folder.path) }
    static func normalised(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
    }
    static func nameKey(_ name: String) -> String { "name:" + normalised(name) }

    /// MULTI-c review: anything but copy-only (a listing or setting change, or a delete, move or overwrite) is a barrier
    /// in Do It (n): it waits for every row listed before it to end, and every row after it waits for it. Not stop
    /// backup (it would wait for the very backups it is meant to stop) nor the 10-minute edit grant (it would lapse
    /// waiting): they keep their orange class in the list but wait for nothing (`waitsForNothing`).
    var isBarrier: Bool {
        switch action {
        case .stopBackup, .allowGalleryEdits: false
        default: safety != .copyOnly
        }
    }

    /// MULTI-c third review: stop backup and the edit grant run as soon as Do It is clicked, whatever is before them;
    /// neither is ever held back by an earlier failure. Later rows on the stop's photoshoot still wait for it, and the
    /// stop ends only once the runs it stopped have ended.
    var waitsForNothing: Bool {
        switch action {
        case .stopBackup, .allowGalleryEdits: true
        default: false
        }
    }
}

/// MULTI-c (ASK-UX-i): the rows of one Do It (n). Each row waits for: the row before it in
/// its chain (its work ended, not only its Do It), every row before it on the same photoshoot or record, and the last
/// barrier before it; a barrier waits for every row before it; stop backup and the edit grant wait for nothing. Rows
/// whose turn has come start in list order. A failed row marks its `failureKeys`; a later row with any of them is not
/// started (stop backup and the edit grant always run); a row not started marks nothing; the rest carry on. `run` is the seam (Library's own, or a test's fake).
@MainActor
@Observable
final class ArtemisRunner {
    enum State: String, Equatable, Sendable { case waiting, running, done, failed, notStarted = "not_started", dropped }
    enum End: Equatable, Sendable { case done, failed(String), dropped(String) }

    struct Row: Identifiable, Equatable {
        /// As asked, then as worked out again when it ran.
        var request: ArtemisRequest
        /// The action as asked, for the same ask again.
        let asked: ArtemisRequest.Action
        let chain: String?
        /// The request's `failureKeys` as asked, worked out once (a folder key reads the disk); what stops it.
        let failureKeys: Set<String>
        var state = State.waiting
        var note: String?
        var id: String { request.id }
        var ended: Bool { state != .waiting && state != .running }
    }

    static func notStarted(after title: String) -> String {
        "Not started: \u{201C}\(title)\u{201D}, before it in the same chain or on the same photoshoot, did not complete, so nothing was done."
    }
    static let quitNote = "LightTable quit before it started, so nothing was done."

    private(set) var rows: [Row]
    private let run: (ArtemisRequest) async -> End
    /// What each row waits for.
    @ObservationIgnored private let waitsFor: [Set<Int>]
    /// Each failure key a failed row marked, with that row: a later row with any of them among its own `failureKeys` is
    /// not started, barrier or not (stop backup and the edit grant never are).
    @ObservationIgnored private var failedOn: [String: Int] = [:]
    @ObservationIgnored private var allEnded: CheckedContinuation<Void, Never>?
    /// What a failed row marks: its `failureKeys`, or less (Library's: a batch of backups marks only the photoshoots that
    /// failed in it).
    @ObservationIgnored var failed: (ArtemisRequest) -> Set<String> = \.failureKeys
    /// A row the runner ends itself (not started, or dropped at quit), for its outcome.
    @ObservationIgnored var skipped: (Row) -> Void = { _ in }

    init(_ requests: [ArtemisRequest], run: @escaping (ArtemisRequest) async -> End) {
        // MULTI nits: each row's keys worked out once, not again for every row after it.
        let touches = requests.map(\.touches)
        var waits: [Set<Int>] = []
        for (i, request) in requests.enumerated() {
            let earlier = requests[..<i]
            var deps = Set<Int>()
            if request.waitsForNothing {
                deps = []
            } else if request.isBarrier {
                deps = Set(0..<i)
            } else {
                if let barrier = earlier.lastIndex(where: \.isBarrier) { deps.insert(barrier) }
                if let chain = request.chain, let previous = earlier.lastIndex(where: { $0.chain == chain }) { deps.insert(previous) }
                // Every earlier row on the same photoshoot or record, not only the last: a stop before it ends at once.
                deps.formUnion((0..<i).filter { !touches[$0].isDisjoint(with: touches[i]) })
            }
            waits.append(deps)
        }
        rows = requests.map { Row(request: $0, asked: $0.action, chain: $0.chain, failureKeys: $0.failureKeys) }
        (waitsFor, self.run) = (waits, run)
    }

    func row(_ id: String) -> Row? { rows.first { $0.id == id } }
    /// Rows not yet ended (waiting for their turn, or running).
    var left: Int { rows.filter { !$0.ended }.count }
    var runningCount: Int { rows.filter { $0.state == .running }.count }
    var waitingCount: Int { rows.filter { $0.state == .waiting }.count }

    /// Why the row was not done, or nil when it was (or is not in this run).
    func problem(_ id: String) -> String? {
        guard let row = row(id), row.state != .done else { return nil }
        return row.note ?? ArtemisRequest.noLongerWaiting
    }

    /// The row as worked out again just before it ran, so the list and get_request show what is being done.
    func replanned(_ request: ArtemisRequest) {
        guard let index = rows.firstIndex(where: { $0.id == request.id }) else { return }
        rows[index].request = request
    }

    /// Runs every row; returns once each has ended.
    func start() async {
        pump()
        guard left > 0 else { return }
        await withCheckedContinuation { allEnded = $0 }
    }

    /// LightTable is quitting: nothing more starts, and each row still waiting is dropped.
    func quit() {
        for index in rows.indices where rows[index].state == .waiting { skip(index, .dropped, Self.quitNote) }
        finishIfDone()
    }

    /// Starts, in list order, every waiting row whose turn has come. A row with a failure key an earlier failed row
    /// marked is not started (stop backup and the edit grant always run). Only a failed row marks: a row not started
    /// (or dropped) marks nothing, so [ingest A fails, back up A (not started), Send Finals B] still runs Send Finals B,
    /// although B is in the Vault chain after the backup.
    private func pump() {
        for index in rows.indices where rows[index].state == .waiting {
            guard waitsFor[index].allSatisfy({ rows[$0].ended }) else { continue }
            if !rows[index].request.waitsForNothing,
               let failed = rows[index].failureKeys.compactMap({ failedOn[$0] }).filter({ $0 < index }).min() {
                skip(index, .notStarted, Self.notStarted(after: rows[failed].request.photoshootName ?? rows[failed].request.ask.title))
                continue
            }
            rows[index].state = .running
            Task { await self.execute(index) }
        }
        finishIfDone()
    }

    private func execute(_ index: Int) async {
        switch await run(rows[index].request) {
        case .done: rows[index].state = .done
        case let .failed(note):
            (rows[index].state, rows[index].note) = (.failed, note)
            for key in failed(rows[index].request) where failedOn[key] == nil { failedOn[key] = index }
        case let .dropped(note): (rows[index].state, rows[index].note) = (.dropped, note)
        }
        pump()
    }


    private func finishIfDone() {
        guard left == 0, let allEnded else { return }
        self.allEnded = nil
        allEnded.resume()
    }

    private func skip(_ index: Int, _ state: State, _ note: String) {
        (rows[index].state, rows[index].note) = (state, note)
        skipped(rows[index])
    }
}

extension IngestResult {
    /// MULTI-c: why this copy stops the rest of its chain, or nil when it ended cleanly.
    var batchFailure: String? {
        if stopped { return "It was stopped before the end." }
        if cardRemoved { return "The card went away during the copy." }
        if let noSpace { return noSpace }
        if let indexProblem { return "originals.json couldn't be written (\(indexProblem))." }
        return failed.isEmpty ? nil : "\(failed.count) \(failed.count == 1 ? "file was" : "files were") not copied."
    }
}

extension VaultCopy.Outcome {
    /// MULTI-c: why this Send Finals to Vault stops the rest of the Vault chain, or nil when it ended cleanly.
    var batchFailure: String? {
        if let refused { return refused }
        if let stopped { return stopped }
        return failed.isEmpty ? nil : "\(failed.count) \(failed.count == 1 ? "file was" : "files were") not sent."
    }
}
