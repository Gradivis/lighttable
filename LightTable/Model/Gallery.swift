//
//  Gallery.swift
//  LightTable
//
//  One gallery: a Finals folder and its gallery sidecar (`gallery.json`, docs/CONTRACT.md section 4). The folder is
//  the source of truth (ADR 0001): photos are listed in place and never copied, moved or renamed, and the sidecar is
//  the only file LightTable writes there. Unknown sidecar fields are kept as they were, so the pipeline's bookkeeping
//  survives a save. PINs and link tokens never go in the sidecar (contract section 1); see CredentialStore.
//

import AppKit
import Foundation
import Observation

enum PublishState: String, CaseIterable {
    case draft, dev, live

    var label: String {
        switch self {
        case .draft: "Local"
        case .dev: "Live on dev"
        case .live: "Live"
        }
    }

    /// The stored `draft` only means not published, a normal state (Organising first): it gets no chip anywhere.
    var showsChip: Bool { self != .draft }
}

enum GalleryType: String, CaseIterable, Identifiable {
    case client, portfolio, press
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// What a visitor may download. Maps to the contract's `{web, full}` pair. `full` keeps its stored name but now means
/// web size plus the gallery's originals link (Proton Drive): no full-size file goes to the server any more.
enum DownloadLevel: String, CaseIterable, Identifiable {
    case off, web, full
    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .web: "Web size"
        case .full: "Show originals link"
        }
    }

    init(web: Bool, full: Bool) { self = full ? .full : (web ? .web : .off) }
    var web: Bool { self != .off }
    var full: Bool { self == .full }
}

struct Profile: Identifiable, Hashable {
    var id: String
    var name: String
    var email = ""
    var pin = ""
    var linkToken = ""
    /// Replaces the gallery's download setting for this profile when set.
    var downloads: DownloadLevel?
}

struct MasterAccess: Hashable {
    var enabled = true
    /// Anyone with the link may browse, no PIN (the contract's `master.open`, today's `passwordless`).
    var open = false
    var pin = ""
}

/// A person or organisation a gallery is for. A gallery's sidecar keeps a copy of the id, name, email and notes
/// (contract section 4.2); a client with a folder also has a `client.json` in its persona's Clients folder (ClientStore),
/// which holds the rest. Galleries and folders are matched by `id`.
struct Client: Identifiable, Hashable {
    var id: String
    var name: String
    var email = ""
    var notes = ""
    /// Kept only in client.json; a client named only in galleries has none of these.
    var phone = ""
    /// A slug from the user's own CRM, as a reference only: nothing is read from or written to the CRM.
    var crmSlug = ""
    /// CU1: kept only in client.json; Client unless said.
    var category = CustomerCategory.client
    /// EX1: an agency that takes photos exclusively; a licence to it holds the photo.
    var exclusiveAgency: Bool {
        get { category == .exclusiveAgency }
        set { category = newValue ? .exclusiveAgency : (category == .exclusiveAgency ? .client : category) }
    }
    /// CU2: kept only in client.json; the licences.json buyer this client's folder was made
    /// from, so licences naming that buyer stay this customer's without being rewritten.
    var fromBuyer: String?
    /// AG1: kept only in client.json; as on a buyer.
    var rfExcludesFreeSites = false
    /// EXP1: kept only in client.json; this customer's export requirements, its export preset.
    var exportTarget: ExportTarget?
    var persona: String?
    var created: Date?
    /// The client's own folder inside a Clients folder, or nil for a client only named in galleries.
    var folder: URL?

    init(id: String = "", name: String, email: String = "", notes: String = "") {
        self.id = id.isEmpty ? Gallery.slugify(name) : id
        self.name = name
        self.email = email
        self.notes = notes
    }
}

enum Flag: String, CaseIterable {
    case pick, reject
}

/// The photographer's own cull of one photo: a star rating, a pick or reject flag, and its content flags (by name,
/// in the order stored, including names this version does not know: gallery.json's `photos.<key>.flags`).
struct PhotoMark: Hashable {
    var rating = 0
    var flag: Flag?
    var contentFlags: [String] = []
    var isEmpty: Bool { rating == 0 && flag == nil && contentFlags.isEmpty }
}

@Observable
final class Gallery: Identifiable, Hashable {
    let folder: URL
    let isDemo: Bool
    var id: URL { folder }

    var name: String { didSet { changed() } }
    var type: GalleryType = .client { didSet { changed() } }
    var site: String = "" { didSet { changed() } }
    var slug: String = "" { didSet { changed() } }
    var proofCode: String = ""
    var state: PublishState = .draft { didSet { changed() } }
    /// The highest master `credential_rev` any publish may have put on a server (`publish.master_rev`, recorded just
    /// before each upload), or nil if never published since alpha 13. A new master entry starts above it.
    var publishedMasterRev: Int? { didSet { changed() } }
    /// When a publish last completed (`publish.published_at`); kept on unpublish, nil for older galleries.
    var publishedAt: Date? { didSet { changed() } }
    /// Set when the sidecar's `publish.master_rev` is there but not a revision (1 to 2147483647); publishing is refused.
    private(set) var masterRevProblem: String?
    /// The gallery path the last LIVE publish read from the engine's install.php (`publish.url_path`), or nil. A DEV
    /// publish never sets it (alpha 26): it is the path of this gallery's live links.
    var publishedPath: String? { didSet { changed() } }
    /// The URL path in front of the slug in this gallery's links.
    var urlPath: String { publishedPath ?? GalleryPath.fallback }
    var downloads: DownloadLevel = .web { didSet { changed() } }
    var masterDownloads: DownloadLevel = .off { didSet { changed() } }
    /// Where the full-size originals are shared on Proton Drive (`originals_url`), or "". Visitors whose downloads are
    /// `full` are shown a link to it; the files themselves are never uploaded. OriginalsLink says what is accepted.
    var originalsURL = "" { didSet { changed() } }
    var releaseRequired = false { didSet { if releaseRequired, !loading { require(Requirements.release) }; changed() } }
    var consent = false { didSet { if consent, !loading { require(Requirements.consent) }; changed() } }
    /// The documents this gallery needs from its client (`requires`, contract section 4.4): built-in types and the
    /// user's own names. Nil until edited, and then derived from the release and consent switches.
    var requires: [String]? { didSet { changed() } }
    /// App-only for now: the display engine does not enforce expiry yet (contract section 4.1).
    var expires: Date? { didSet { changed() } }
    var profiles: [Profile] = [] { didSet { changed() } }
    var client: Client? {
        didSet {
            if !loading {
                clientChanged = true
                if !editingClient { clientPicked = true }
            }
            changed()
        }
    }
    /// The persona's id (contract section 4.3), or nil. An id the registry doesn't know is kept as it is.
    var persona: String? { didSet { changed() } }
    /// Kinds of shoot, as the user typed them; compared without regard to case (Tags.swift).
    var tags: [String] = [] { didSet { changed() } }
    /// The key of the photo chosen as the cover, or nil for the first photo. Kept even while that photo is missing.
    var coverKey: String? { didSet { changed() } }
    var master = MasterAccess() { didSet { changed() } }
    /// No automatic writes: a scan reorders this without saving; only `move` (the user's reorder) saves the order.
    var photos: [Photo] = []
    /// Ratings and flags by photo id; photos with neither have no entry.
    var marks: [Photo.ID: PhotoMark] = [:] { didSet { changed() } }
    private(set) var sets: [PhotoSet] = [.all]
    /// Photos Artemis asked to select (select_photos), for the grid on screen to take up and clear. Never saved.
    var selectionRequest: Set<Photo.ID>?
    /// The grid's selection as it is on screen, for send_to_photobomb when no photos are named. Never saved.
    @ObservationIgnored var shownSelection: Set<Photo.ID> = []
    /// A DEV publish Artemis started (publish_dev), shown by the window as the Publish sheet shows its own. Never saved.
    var artemisPublish: PublishJob?
    /// Photos Artemis asked to send to PhotoBomb, waiting for the user to confirm or dismiss in the window. Never saved.
    var photoBombRequest: PhotoBombRequest?
    /// PhotoBomb's status of photos sent to it, as last read while this gallery was on screen. Never saved.
    var photoBombStatus: [Photo.ID: PhotoBombStatus.Item] = [:]
    /// False until the folder has been read once, so the home screen can tell "empty" from "not looked yet".
    private(set) var scanned = false

    /// The sidecar as last read or written, so fields LightTable doesn't own are written back untouched.
    @ObservationIgnored private var raw: [String: Any] = [:]
    @ObservationIgnored private var loading = true
    /// Alpha 47: why the last save left gallery.json as it was (unreadable, or from a newer contract version), or nil.
    @ObservationIgnored private(set) var saveProblem: String?
    /// Alpha 54 review B: gallery.json was there but couldn't be read when the gallery was loaded (not JSON, evicted
    /// by iCloud), so what is in memory is not what the file holds. No save is made until a later read succeeds.
    private(set) var sidecarUnreadable = false
    /// Alpha 56: the gallery's stable id (gallery.json `id`), or nil until gallery.json has one (written at its next
    /// save, and by Library at launch and on adding). Its PINs and links are kept under it (CredentialStore).
    private(set) var galleryID: String?
    /// No automatic writes: edits a save left out rather than lay them over what another Mac changed since.
    @ObservationIgnored private var refusedEdits: [String] = []
    /// The client as last read or written here, in whatever shape the file had it (a name, an object with or without an
    /// id, or none): what "the client this gallery had" means when the user's edit, pick or removal is saved.
    @ObservationIgnored private var clientAsRead: Any?
    /// What a save is writing as the client, which becomes `clientAsRead` once the write succeeds.
    @ObservationIgnored private var clientWritten: Any??
    static let otherClientProblem = "Another Mac changed this gallery's client since it was opened here, so the edit to the earlier client was not saved; the gallery now shows the client its gallery.json names."
    static let removedClientProblem = "Another Mac removed this gallery's client since it was opened here, so the edit to that client was not saved."
    static let removedProfileProblem = "Another Mac removed a profile since this gallery was opened here (a PIN and link it may have revoked), so the edit to that profile was not saved and it is no longer listed."
    static let unreadSaveProblem = "gallery.json couldn't be read when this gallery was opened (it may still be downloading from iCloud), so this change was not saved. LightTable reads it again when it comes to the front."
    /// Alpha 55: such a gallery is never published either: its profiles, release setting and marks are defaults, not
    /// what gallery.json holds, so the upload and the stored PINs and links would be made from nothing.
    static let unreadPublishProblem = "gallery.json is still being downloaded from iCloud or couldn't be read, so nothing was published and its PINs and links were left as they are. LightTable reads it again as soon as it can."
    /// Alpha 55: unreadable when opened, or evicted by iCloud since (one lstat, no download).
    var sidecarNotReady: Bool {
        guard !sidecarUnreadable else { return true }
        // Asks iCloud for it (and a background read waits for it); `refresh` reads it again once it is down.
        guard JSONFile.stillDownloading(sidecarURL) else { return false }
        awaitingSidecar = true
        return true
    }
    /// Alpha 55 review: gallery.json was found evicted after the gallery was opened; the next refresh after it is down
    /// reads it again (a change refused meanwhile was never saved, so the file wins).
    @ObservationIgnored private var awaitingSidecar = false
    /// Review fix 4: a refresh left gallery.json unread because a change was waiting to be saved; it runs again after.
    @ObservationIgnored private var skippedRead = false
    /// How many refreshes have read gallery.json again, for the tests.
    @ObservationIgnored private(set) var sidecarRereads = 0
    /// A sidecar from an older tool may hold `client` as a plain name; that is only rewritten once the client changes.
    @ObservationIgnored private var clientChanged = false
    /// He chose a client (or none) since the last save, rather than only editing the one shown (`editClient`): what makes
    /// a save write the client whole. Never told from ids, which an id-less client's name only stands in for.
    @ObservationIgnored private var clientPicked = false
    @ObservationIgnored private var editingClient = false
    /// No automatic writes: the user reordered photos since the last save, so `order` is written with it.
    @ObservationIgnored private var orderEdited = false
    /// This gallery wrote its gallery.json into an empty or missing file, so it has no earlier copy worth keeping.
    @ObservationIgnored private var createdHere = false
    /// No automatic writes: what LightTable's fields came to at the last read or write (`merged(into: raw)`), so a save
    /// writes only the keys changed since.
    @ObservationIgnored private var lastSaved: [String: Any] = [:]
    /// The PINs and link tokens at the last read or write (they live in the Keychain, not in gallery.json).
    @ObservationIgnored private var lastSecrets: [String] = []
    private var secrets: [String] { [master.pin] + profiles.flatMap { [$0.id, $0.pin, $0.linkToken] } }

    private func rememberSaved() {
        lastSaved = merged(into: raw)
        lastSecrets = secrets
    }
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    static let sidecarName = "gallery.json"
    var sidecarURL: URL { folder.appending(path: Self.sidecarName) }

    /// `scan: false` leaves reading the folder to `refresh()`, so a long list of galleries opens at once.
    /// Alpha 53: `sidecar`, when given, is gallery.json as `readSidecar` read it off the main thread (nil inside for none).
    init(folder: URL, isDemo: Bool = false, scan: Bool = true, sidecar: [String: Any]?? = nil, unreadable: Bool = false) {
        self.folder = folder
        self.isDemo = isDemo
        name = folder.lastPathComponent
        let read = sidecar.map { (sidecar: $0, unreadable: unreadable) } ?? Self.readSidecarChecked(folder)
        sidecarUnreadable = read.unreadable
        load(read.sidecar)
        rememberSaved()
        if scan { apply(FolderScan.photos(in: folder)) }
        loading = false
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.flush()
        }
    }

    deinit {
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    }

    static func == (a: Gallery, b: Gallery) -> Bool { a.folder == b.folder }
    func hash(into hasher: inout Hasher) { hasher.combine(folder) }

    var requiredDocuments: [String] { requires ?? Requirements.derived(release: releaseRequired, consent: consent) }

    /// Turning on the release or consent switch adds that document to an edited list, so the two never disagree.
    private func require(_ requirement: String) {
        guard var list = requires, !list.contains(requirement) else { return }
        list.append(requirement)
        requires = list
    }

    /// A sidecar field LightTable keeps but doesn't edit (`email`, `download_link`), as last read or written.
    func sidecarValue(_ key: String) -> Any? { raw[key] }

    /// Who would be shown the originals link: each profile whose own or inherited downloads are `full`, by name, then
    /// "the Master PIN" when it is on and its downloads are.
    var originalsLinkViewers: [String] {
        profiles.filter { ($0.downloads ?? downloads).full }.map(\.name) + (master.enabled && masterDownloads.full ? ["the Master PIN"] : [])
    }

    var cover: Photo? { coverKey.flatMap { key in photos.first { $0.id == key } } ?? photos.first }

    /// The web address a profile's link would open; the site is a placeholder until the gallery has one.
    func link(for profile: Profile) -> String {
        let host = site.isEmpty ? "gallery.example.com" : site
        return "https://\(host)\(urlPath)\(slug)/?k=\(profile.linkToken)"
    }

    func mark(_ id: Photo.ID) -> PhotoMark { marks[id] ?? PhotoMark() }

    func setRating(_ rating: Int, for ids: some Collection<Photo.ID>) {
        update(ids) { $0.rating = max(0, min(5, rating)) }
    }

    /// Sets the flag on all of them, or clears it when every one already has it (P twice unpicks).
    func toggleFlag(_ flag: Flag, for ids: some Collection<Photo.ID>) {
        let clear = !ids.isEmpty && ids.allSatisfy { mark($0).flag == flag }
        update(ids) { $0.flag = clear ? nil : flag }
    }

    func clearFlag(for ids: some Collection<Photo.ID>) { setFlag(nil, for: ids) }

    /// Sets the flag (or none) on all of them, whatever they had: Artemis's set_flag, where pressing twice must not undo.
    func setFlag(_ flag: Flag?, for ids: some Collection<Photo.ID>) { update(ids) { $0.flag = flag } }

    /// Sets or clears one content flag on all of them; their other flags, known or not, stay as they are.
    func setContentFlag(_ flag: ContentFlag, _ on: Bool, for ids: some Collection<Photo.ID>) {
        update(ids) { mark in
            if !on {
                mark.contentFlags.removeAll { $0 == flag.rawValue }
            } else if !mark.contentFlags.contains(flag.rawValue) {
                mark.contentFlags.append(flag.rawValue)
            }
        }
    }

    /// Moves these photos, in their current order, to just before `target`, or to the end when it is nil. Dragging in
    /// the grid and Artemis's reorder both come here.
    func move(_ ids: Set<Photo.ID>, before target: Photo.ID?) {
        if let target, ids.contains(target) { return }
        var list = photos
        let moved = list.filter { ids.contains($0.id) }
        list.removeAll { ids.contains($0.id) }
        list.insert(contentsOf: moved, at: target.flatMap { t in list.firstIndex { $0.id == t } } ?? list.count)
        guard list.map(\.id) != photos.map(\.id) else { return }
        photos = list
        orderEdited = true
        changed()
    }

    private func update(_ ids: some Collection<Photo.ID>, _ change: (inout PhotoMark) -> Void) {
        var all = marks
        for id in ids {
            var mark = all[id] ?? PhotoMark()
            change(&mark)
            all[id] = mark.isEmpty ? nil : mark
        }
        marks = all
    }

    /// No automatic writes: shows a client's current id, name, email and notes (from client.json, or an edit) without
    /// writing them into gallery.json; the copy there changes only when the user picks a client here.
    func showClient(_ record: Client) {
        guard var shown = client, shown.id == record.id,
              (shown.name, shown.email, shown.notes) != (record.name, record.email, record.notes) else { return }
        (shown.name, shown.email, shown.notes) = (record.name, record.email, record.notes)
        let wasLoading = loading
        loading = true
        client = shown
        loading = wasLoading
    }

    /// The user edited this gallery's client, which has no client.json: a user change, saved into gallery.json.
    func editClient(_ edited: Client) {
        guard var shown = client, shown.id == edited.id,
              (shown.name, shown.email, shown.notes) != (edited.name, edited.email, edited.notes) else { return }
        (shown.name, shown.email, shown.notes) = (edited.name, edited.email, edited.notes)
        editingClient = true
        client = shown
        editingClient = false
    }

    // MARK: Reading

    /// gallery.json by coordinated read, from any thread; nil when there is none or it can't be read.
    static func readSidecar(_ folder: URL) -> [String: Any]? { readSidecarChecked(folder).sidecar }

    /// Alpha 54 review B: also whether a gallery.json that is there (or evicted by iCloud) couldn't be read.
    static func readSidecarChecked(_ folder: URL) -> (sidecar: [String: Any]?, unreadable: Bool) {
        let url = folder.appending(path: sidecarName)
        var raw: [String: Any]?
        var error: NSError?
        var unreadable = false
        FileReads.note(url)
        if JSONFile.stillDownloading(url) { return (nil, true) }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            raw = read(url)
            if raw == nil { unreadable = !JSONFile.isBlank(url) }
        }
        if raw == nil, error != nil, FileManager.default.fileExists(atPath: url.path) { unreadable = true }
        return (raw, unreadable)
    }

    private func load(_ sidecar: [String: Any]?) {
        raw = sidecar ?? [:]
        galleryID = Self.id(in: raw)
        name = raw["name"] as? String ?? folder.lastPathComponent
        type = (raw["type"] as? String).flatMap(GalleryType.init) ?? .client
        site = raw["site"] as? String ?? ""
        slug = raw["slug"] as? String ?? Self.uniqueSlug(for: name, taken: PublishPlan.reservedSlugs, fallback: "gallery")
        proofCode = raw["proof_code"] as? String ?? Self.code(from: name)
        state = ((raw["publish"] as? [String: Any])?["state"] as? String).flatMap(PublishState.init) ?? .draft
        (publishedMasterRev, masterRevProblem) = Self.masterRev(in: raw)
        publishedAt = ((raw["publish"] as? [String: Any])?["published_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        publishedPath = ((raw["publish"] as? [String: Any])?["url_path"] as? String).flatMap(GalleryPath.normalised)
        if let d = raw["downloads"] as? [String: Any] {
            downloads = DownloadLevel(web: d["web"] as? Bool ?? false, full: d["full"] as? Bool ?? false)
            masterDownloads = (d["master"] as? String).flatMap { $0 == "none" ? .off : DownloadLevel(rawValue: $0) } ?? .off
        }
        originalsURL = raw["originals_url"] as? String ?? ""
        releaseRequired = (raw["release"] as? [String: Any])?["required"] as? Bool ?? false
        consent = raw["consent"] as? Bool ?? false
        expires = (raw["expires"] as? String).flatMap { Self.day.date(from: $0) }

        let secrets = CredentialStore.shared.secrets(forKey: CredentialStore.shared.key(for: self))
        if let m = raw["master"] as? [String: Any] {
            master = MasterAccess(enabled: m["enabled"] as? Bool ?? true, open: m["open"] as? Bool ?? false, pin: secrets.master?.pin ?? "")
        } else {
            master.pin = secrets.master?.pin ?? ""
        }
        profiles = (raw["profiles"] as? [[String: Any]] ?? []).compactMap { p in
            guard let id = p["id"] as? String else { return nil }
            // Its own download setting only when it has one: an object left holding only keys this version doesn't
            // know (kept on purpose) reads as unset, the gallery's default.
            let d = (p["downloads"] as? [String: Any]).flatMap { $0["web"] != nil || $0["full"] != nil ? $0 : nil }
            let s = secrets.profiles[id]
            return Profile(id: id, name: p["name"] as? String ?? id, email: p["email"] as? String ?? "",
                           pin: s?.pin ?? "", linkToken: s?.link ?? "",
                           downloads: d.map { DownloadLevel(web: $0["web"] as? Bool ?? false, full: $0["full"] as? Bool ?? false) })
        }
        marks = Self.marks(from: raw["photos"] as? [String: Any] ?? [:])
        client = Self.client(from: raw["client"])
        clientAsRead = raw["client"]
        persona = (raw["persona"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        tags = Tags.cleaned(raw["tags"] as? [String] ?? [])
        coverKey = (raw["cover"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        requires = raw["requires"] as? [String]
    }

    static func client(from value: Any?) -> Client? {
        if let name = value as? String, !name.isEmpty { return Client(name: name) }
        guard let c = value as? [String: Any], let name = c["name"] as? String, !name.isEmpty else { return nil }
        return Client(id: c["id"] as? String ?? "", name: name, email: c["email"] as? String ?? "", notes: c["notes"] as? String ?? "")
    }

    private static func read(_ url: URL) -> [String: Any]? {
        FileReads.note(url)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// `publish.master_rev` from a sidecar: a revision (1 to 2147483647, the engine's and PublishPlan's range), none,
    /// or a problem when something else is there.
    static func masterRev(in sidecar: [String: Any]) -> (rev: Int?, problem: String?) {
        guard let value = (sidecar["publish"] as? [String: Any])?["master_rev"] else { return (nil, nil) }
        guard let rev = PublishPlan.revision(value) else {
            return (nil, "gallery.json's publish.master_rev is not a whole number from 1 to \(PublishPlan.maxRevision), so the last published Master PIN revision is unknown. Correct or remove it by hand, then publish again.")
        }
        return (rev, nil)
    }

    /// Reads `publish.master_rev` from the sidecar on disk again (another Mac may have published since), keeping the
    /// higher of that and the one in memory.
    func reloadPublishRecord() {
        var onDisk: [String: Any]?
        var error: NSError?
        FileReads.note(sidecarURL)
        if JSONFile.stillDownloading(sidecarURL) { return }
        NSFileCoordinator().coordinate(readingItemAt: sidecarURL, options: [], error: &error) { onDisk = Self.read($0) }
        let (rev, problem) = Self.masterRev(in: onDisk ?? [:])
        masterRevProblem = problem
        if let rev, rev > publishedMasterRev ?? 0 { publishedMasterRev = rev }
    }

    static func marks(from photos: [String: Any]) -> [Photo.ID: PhotoMark] {
        var marks: [Photo.ID: PhotoMark] = [:]
        for (id, value) in photos {
            guard let entry = value as? [String: Any] else { continue }
            let mark = PhotoMark(rating: max(0, min(5, entry["rating"] as? Int ?? 0)), flag: (entry["flag"] as? String).flatMap(Flag.init),
                                 contentFlags: contentFlagNames(entry["flags"]))
            if !mark.isEmpty { marks[id] = mark }
        }
        return marks
    }

    /// The flag names in a `photos.<key>.flags` value: a list's strings, in order and once each, or a single string as
    /// one flag. Values of another kind are not flags (and are kept in the file).
    static func contentFlagNames(_ value: Any?) -> [String] {
        let names = (value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []
        return names.enumerated().filter { names.firstIndex(of: $0.element) == $0.offset }.map(\.element)
    }

    /// `names` written over the `flags` value on disk: its non-string values and the names still set stay where they
    /// were, new names follow. Nil when nothing is left.
    static func contentFlagList(_ names: [String], over old: Any?) -> [Any]? {
        let kept = (old as? [Any] ?? []).filter { item in (item as? String).map(names.contains) ?? true }
        let list = kept + names.filter { name in !kept.contains { $0 as? String == name } }
        return list.isEmpty ? nil : list
    }

    /// The sidecar's order first, then any photos it doesn't mention yet, as the folder lists them. Names no longer
    /// in the folder drop out.
    static func ordered(_ photos: [Photo], by order: [String]) -> [Photo] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return photos.enumerated().sorted { a, b in
            (rank[a.element.id] ?? Int.max, a.offset) < (rank[b.element.id] ?? Int.max, b.offset)
        }.map(\.element)
    }

    /// Reads the folder again off the main thread, picking up photos added or removed in Finder and keeping the
    /// current order.
    @MainActor
    func refresh() async {
        let folder = folder
        // Alpha 54 review B: a gallery.json that couldn't be read is read again; once it can be, it is what the gallery
        // shows and saves start from.
        if sidecarUnreadable || awaitingSidecar || JSONFile.isEvicted(sidecarURL) {
            if JSONFile.isEvicted(sidecarURL) { awaitingSidecar = true }
            let read = await Task.detached(priority: .userInitiated) { Self.readSidecarChecked(folder) }.value
            // Review fix 3: never over a change still waiting on the save delay; the next refresh reads it if needed.
            if awaitingSidecar, pendingSave != nil { skippedRead = true }
            if !read.unreadable, !(awaitingSidecar && pendingSave != nil), sidecarUnreadable || awaitingSidecar {
                awaitingSidecar = false
                sidecarRereads += 1
                let wasLoading = loading
                loading = true
                load(read.sidecar)
                // What the file holds is what is shown now: a reorder or client pick refused meanwhile is not pending.
                orderEdited = false
                clientChanged = false
                clientPicked = false
                photos = Self.ordered(photos, by: raw["order"] as? [String] ?? [])
                sets = FolderScan.sets(of: photos)
                // After the order is the file's, so the baseline is what the file holds, not the refused reorder.
                rememberSaved()
                loading = wasLoading
                sidecarUnreadable = false
                saveProblem = nil
            }
        }
        let found = await Task.detached(priority: .userInitiated) { FolderScan.photos(in: folder) }.value
        apply(found)
    }

    /// The first reading never writes the sidecar: opening a folder is not a change.
    private func apply(_ found: [Photo]) {
        let first = !scanned
        let wasLoading = loading
        if first { loading = true }
        photos = Self.ordered(found, by: first ? raw["order"] as? [String] ?? [] : photos.map(\.id))
        sets = FolderScan.sets(of: photos)
        scanned = true
        loading = wasLoading
    }

    // MARK: Writing

    private func changed() {
        guard !loading else { return }
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Writes a change still waiting on the save delay, so quitting or leaving the gallery never loses a rating.
    func flush() {
        guard pendingSave != nil else { return }
        save()
    }

    func save(credentials: CredentialStore = .shared) {
        pendingSave?.cancel()
        pendingSave = nil
        refusedEdits = []
        clientWritten = nil
        if sidecarUnreadable {
            saveProblem = Self.unreadSaveProblem
            SaveNotice.shared.refused("gallery.json (\(folder.lastPathComponent))")
            return
        }
        // Coordinated replace (write-then-rename), never delete-then-create: Finals folders often live in iCloud Drive.
        // The file is read again inside the same coordination, so fields another tool wrote since we last read survive.
        // Alpha 47: through JSONFile.write, so a gallery.json that can't be read, or from a newer or unknown contract
        // version, is left as it is (saveProblem says so) rather than rewritten from what is in memory.
        var out: [String: Any]?
        var wroteNewFile = false
        do {
            do {
                // A gallery.json this gallery made itself, this session, needs no untouched copy of LightTable's own.
                try JSONFile.write(sidecarURL, versionKey: "contract_version", version: Self.contractVersion,
                                   firstEditBackup: createdHere ? nil : folder.appending(path: Self.firstEditBackupName)) { old in
                    wroteNewFile = old.isEmpty
                    out = try edits(into: old)
                    return out ?? old
                }
            } catch is JSONFile.Unchanged {
                out = nil
            }
            if let out {
                raw = out
                galleryID = Self.id(in: out)
                if let clientWritten { clientAsRead = clientWritten } else if wroteNewFile { clientAsRead = out["client"] }
            }
            // Only once the write has succeeded: a failed first write leaves the first-edit copy to be made later.
            if wroteNewFile { createdHere = true }
            rememberSaved()
            orderEdited = false
            clientChanged = false
            clientPicked = false
            // Alpha 55 review: only with gallery.json written, so the Keychain and the file never get out of step. Alpha 56
            // review: refused, and said, while it can't be told whether this folder owns its id's PINs and links.
            saveProblem = credentials.store(self)
            if !refusedEdits.isEmpty {
                saveProblem = ([saveProblem].compactMap { $0 } + refusedEdits).joined(separator: " ")
                SaveNotice.shared.refused("gallery.json (\(folder.lastPathComponent))")
            }
            if skippedRead {
                // The read a refresh skipped for this change runs now, with the change in the file.
                skippedRead = false
                Task { @MainActor [weak self] in await self?.refresh() }
            } else {
                awaitingSidecar = false
            }
        } catch {
            if error is JSONFile.StillDownloading { awaitingSidecar = true }
            // The write failed after edits were left out (and the gallery already shows what the file names): both said.
            saveProblem = ([error.localizedDescription] + refusedEdits).joined(separator: " ")
            SaveNotice.shared.refused("gallery.json (\(folder.lastPathComponent))")
        }
    }

    /// The gallery.json contract version this LightTable writes (`contract_version`).
    static let contractVersion = 1

    // MARK: Alpha 56: a stable id

    static func id(in sidecar: [String: Any]) -> String? { (sidecar["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    static func newID() -> String { UUID().uuidString.lowercased() }

    /// `readSidecarChecked`, and when gallery.json is readable, has a `contract_version` and has no `id` key at all, an
    /// id written into it first (the usual coordinated replace: every other key kept, a newer or unreadable or
    /// downloading one never written). Alpha 56 review: one without `contract_version` is left byte for byte as it is
    /// (writing would add a `.bak` and reformat it); its id waits for the gallery's first save. An `id` key of any
    /// other kind (another tool's) is never replaced. Off the main thread, at launch.
    static func readSidecarEnsuringID(_ folder: URL) -> (sidecar: [String: Any]?, unreadable: Bool) {
        let read = readSidecarChecked(folder)
        guard let sidecar = read.sidecar, !read.unreadable, sidecar["id"] == nil, sidecar["contract_version"] != nil else { return read }
        do {
            try JSONFile.write(folder.appending(path: sidecarName), versionKey: "contract_version", version: contractVersion) { old in
                var out = old
                if old["id"] == nil { out["id"] = newID() }
                return out
            }
        } catch {
            return read
        }
        return readSidecarChecked(folder)
    }


    /// The untouched copy of a gallery.json kept before LightTable's first write into it: made once, never replaced.
    static let firstEditBackupName = "gallery.json.lighttable.bak"
    /// Kept by every write that changes anything; never what tells a user edit apart.
    private static let stamps: Set<String> = ["contract_version", "id", "created", "updated"]

    /// No automatic writes: gallery.json as on disk (`old`) with only the keys changed here since the last read or write,
    /// each as `merged` writes it, plus the id, `created` once and `updated`. A new file gets everything. Throws
    /// `JSONFile.Unchanged` when nothing is to be written.
    func edits(into old: [String: Any]) throws -> [String: Any] {
        if old.isEmpty { return merged(into: raw) }
        // An id another Mac wrote since: the PINs are kept under it even when nothing here is written.
        if let id = Self.id(in: old), id != galleryID { galleryID = id }
        let full = merged(into: old)
        let mine = merged(into: raw)
        var out = old
        var wrote = false
        var adopted: Any??
        var dropped: [String] = []
        defer {
            // Applied as a read is, so neither is itself a change to save, and the adopted client is no pick of his: it
            // is the client as read from now on, whichever way this save ends.
            let wasLoading = loading
            loading = true
            if let adopted {
                client = Self.client(from: adopted)
                clientChanged = false
                clientPicked = false
                clientAsRead = adopted
                raw["client"] = adopted
            }
            if !dropped.isEmpty {
                refusedEdits.append(Self.removedProfileProblem)
                profiles.removeAll { dropped.contains($0.id) }
            }
            loading = wasLoading
        }
        for key in Set(mine.keys).union(lastSaved.keys).subtracting(Self.stamps) where !Self.sameJSON(mine[key], lastSaved[key]) {
            if key == "order", !orderEdited { continue }
            if key == "client", !clientChanged { continue }
            var value: Any?
            if key == "client" {
                // One rule (the matrix in ClientKeyMatrixTests): the client as read here against the client on disk now.
                let now = old[key]
                guard Self.clientKey(now) == Self.clientKey(clientAsRead) else {
                    // The file names another client, or none: his edit, pick or removal is never laid over that or puts
                    // one back. Said, and the gallery shows the client the file names (nothing to say when both removed it).
                    if mine[key] == nil, now == nil {
                        // Both removed it: nothing to write or say, and none is the client as read from now on.
                        adopted = .some(nil)
                        continue
                    }
                    refusedEdits.append(now == nil ? Self.removedClientProblem : Self.otherClientProblem)
                    adopted = .some(now)
                    continue
                }
                // The same client: one he picked here (or his removal) is written whole; an edit of it is patched over the
                // object on disk, key by key, or written whole over a plain name.
                value = clientPicked || !(now is [String: Any]) ? full[key] : Self.patch(now, full: full[key], mine: mine[key], base: lastSaved[key])
                clientWritten = .some(value)
            } else {
                value = key == "profiles" ? Self.patchProfiles(old[key], full: full[key], mine: mine[key], base: lastSaved[key], dropped: &dropped)
                    : Self.patch(old[key], full: full[key], mine: mine[key], base: lastSaved[key])
            }
            if mine[key] == nil, (value as? [String: Any])?.isEmpty == true { value = nil }
            guard !Self.sameJSON(value, old[key]) else { continue }
            out[key] = value
            wrote = true
        }
        if !wrote {
            // A PIN or link changed with no id yet, in a file of this contract: the id alone is written, so the PINs are
            // kept under it (and follow a Re-point) rather than under the folder's path.
            guard secrets != lastSecrets, old["contract_version"] != nil, old["id"] == nil else { throw JSONFile.Unchanged() }
            out["id"] = full["id"]
            return out
        }
        if old["id"] == nil { out["id"] = full["id"] }
        if old["created"] == nil { out["created"] = full["created"] }
        out["updated"] = full["updated"]
        return out
    }

    /// Only what changed here since the last read or write (`mine` against `base`), at every level of an object, as
    /// `full` (merged into the file now) has it, written over what is on disk: another Mac's change to a sibling key
    /// (another photo's rating, another download switch) survives. Where the disk has an object, a level missing here
    /// (no `photos` yet, an entry first rated or cleared) counts as an empty one, so only the keys changed here are
    /// touched; a key is removed only where this Mac removed it. Anything else (a value, or not an object on disk or
    /// here) is replaced by `full`.
    static func patch(_ disk: Any?, full: Any?, mine: Any?, base: Any?) -> Any? {
        // A level gone from disk (another Mac removed it) is an empty one too, never rebuilt whole from this Mac's memory.
        guard disk == nil || disk is [String: Any], mine == nil || mine is [String: Any], base == nil || base is [String: Any],
              mine != nil || base != nil else { return full }
        var out = disk as? [String: Any] ?? [:]
        let mine = mine as? [String: Any] ?? [:], base = base as? [String: Any] ?? [:], full = full as? [String: Any] ?? [:]
        for key in Set(mine.keys).union(base.keys) where !sameJSON(mine[key], base[key]) {
            let value = patch(out[key], full: full[key], mine: mine[key], base: base[key])
            // An entry left empty by this Mac's removal goes, as `merged` drops empty ones.
            out[key] = mine[key] == nil && (value as? [String: Any])?.isEmpty == true ? nil : value
        }
        return out
    }

    /// `profiles` matched by `id`: each profile changed here is patched in place (added at the end when new), one removed
    /// here is removed, and the others on disk (another Mac's) are left as they are.
    /// A profile is an access grant (a PIN and a link): one another Mac removed since is never added back by an edit
    /// here; its id goes in `dropped` and the edit is not written.
    static func patchProfiles(_ disk: Any?, full: Any?, mine: Any?, base: Any?, dropped: inout [String]) -> Any? {
        func entries(_ list: Any?) -> [[String: Any]] { (list as? [Any] ?? []).compactMap { $0 as? [String: Any] } }
        func byID(_ list: Any?) -> [String: [String: Any]] {
            Dictionary(entries(list).compactMap { e in (e["id"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        }
        // A list gone from disk is an empty one, never rebuilt whole from this Mac's memory.
        guard disk == nil || disk is [Any] else { return full }
        var out = disk as? [Any] ?? []
        let (mineByID, baseByID, fullByID) = (byID(mine), byID(base), byID(full))
        var ids: [String] = []
        for id in entries(mine).compactMap({ $0["id"] as? String }) + entries(base).compactMap({ $0["id"] as? String }) where !ids.contains(id) {
            ids.append(id)
        }
        for id in ids where !sameJSON(mineByID[id], baseByID[id]) {
            let at = out.firstIndex { ($0 as? [String: Any])?["id"] as? String == id }
            guard mineByID[id] != nil else {
                if let at { out.remove(at: at) }
                continue
            }
            var entry = patch(at.map { out[$0] }, full: fullByID[id], mine: mineByID[id], base: baseByID[id]) as? [String: Any] ?? [:]
            if let at {
                out[at] = entry
            } else if baseByID[id] != nil {
                dropped.append(id)
            } else {
                // New here.
                entry["id"] = id
                if entry["name"] == nil { entry["name"] = fullByID[id]?["name"] }
                out.append(entry)
            }
        }
        return out
    }

    /// Which client a gallery.json's `client` names, across its shapes: an object with an id by its id, one without by its
    /// name, a plain name by that name; nil for none.
    static func clientKey(_ value: Any?) -> String? {
        if let name = value as? String { return name.isEmpty ? nil : "name:" + name }
        guard let object = value as? [String: Any] else { return nil }
        if let id = id(in: object) { return "id:" + id }
        return (object["name"] as? String).flatMap { $0.isEmpty ? nil : "name:" + $0 }
    }

    static func sameJSON(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b as AnyObject)
        default: false
        }
    }

    /// The fields LightTable owns, written over `base`; everything else in `base` is left as it is.
    func merged(into base: [String: Any]) -> [String: Any] {
        var out = base
        let now = ISO8601DateFormatter().string(from: .now)
        out["contract_version"] = 1
        // Alpha 56: an id once, kept as it is after that.
        if base["id"] == nil { out["id"] = galleryID ?? Self.newID() }
        out["name"] = name
        out["type"] = type.rawValue
        out["slug"] = slug
        out["proof_code"] = proofCode
        out["site"] = site.isEmpty ? nil : site
        // Alpha 47: merged into what is there, so keys this version does not know inside them are kept.
        func inside(_ key: String, _ known: [String: Any]) -> [String: Any] { (base[key] as? [String: Any] ?? [:]).merging(known) { $1 } }
        out["downloads"] = inside("downloads", ["web": downloads.web, "full": downloads.full, "master": masterDownloads == .off ? "none" : masterDownloads.rawValue])
        out["release"] = inside("release", ["required": releaseRequired])
        out["consent"] = consent
        out["master"] = inside("master", ["enabled": master.enabled, "open": master.open])
        // Alpha 47: each profile keeps the keys this version does not know from the old entry with its id.
        let oldProfiles = (base["profiles"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        out["profiles"] = profiles.map { p -> [String: Any] in
            var entry = (oldProfiles.first { $0["id"] as? String == p.id } ?? [:]).filter { !["email", "downloads"].contains($0.key) }
            entry["id"] = p.id
            entry["name"] = p.name
            if !p.email.isEmpty { entry["email"] = p.email }
            let old = (oldProfiles.first { $0["id"] as? String == p.id }?["downloads"] as? [String: Any]) ?? [:]
            if let d = p.downloads {
                entry["downloads"] = old.merging(["web": d.web, "full": d.full]) { $1 }
            } else if case let unknown = old.filter({ !["web", "full"].contains($0.key) }), !unknown.isEmpty {
                // None of its own: keys this version doesn't know are kept, and it still reads as unset.
                entry["downloads"] = unknown
            }
            return entry
        }
        if clientChanged || base["client"] is [String: Any] {
            if let client {
                let old = out["client"] as? [String: Any]
                var entry = old?["id"] as? String == client.id ? old ?? [:] : [:]
                entry["id"] = client.id
                entry["name"] = client.name
                entry["email"] = client.email.isEmpty ? nil : client.email
                entry["notes"] = client.notes.isEmpty ? nil : client.notes
                out["client"] = entry
            } else {
                out["client"] = nil
            }
        }
        if scanned { out["order"] = photos.map(\.id) }
        // Written only when changed here since the last read, so a value another tool (the gallery pipeline sets
        // `persona`) wrote meanwhile, or in a shape LightTable doesn't use, stays as it is.
        func text(_ key: String) -> String? { (raw[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        if persona != text("persona") { out["persona"] = persona }
        if tags != Tags.cleaned(raw["tags"] as? [String] ?? []) { out["tags"] = tags.isEmpty ? nil : tags }
        if coverKey != text("cover") { out["cover"] = coverKey }
        if requires != raw["requires"] as? [String] { out["requires"] = requires }
        if originalsURL != text("originals_url") ?? "" { out["originals_url"] = originalsURL.isEmpty ? nil : originalsURL }
        out["expires"] = expires.map { Self.day.string(from: $0) }
        var publish = out["publish"] as? [String: Any] ?? [:]
        publish["state"] = state.rawValue
        // An invalid value on disk is left exactly as it is (publishing stays refused until it is fixed by hand).
        let onDisk = Self.masterRev(in: out)
        if let publishedMasterRev, onDisk.problem == nil { publish["master_rev"] = max(publishedMasterRev, onDisk.rev ?? 0) }
        if let publishedPath { publish["url_path"] = publishedPath }
        if let publishedAt { publish["published_at"] = ISO8601DateFormatter().string(from: publishedAt) }
        out["publish"] = publish

        var entries = out["photos"] as? [String: Any] ?? [:]
        for id in Set(entries.keys).union(marks.keys) {
            var entry = entries[id] as? [String: Any] ?? [:]
            let mark = mark(id)
            entry["rating"] = mark.rating > 0 ? mark.rating : nil
            entry["flag"] = mark.flag?.rawValue
            // Only when the flags changed here: a `content` set by hand with no flags, or a `flags` of another kind,
            // stays byte for byte. `content` is then the highest known level, derived from the flags.
            if mark.contentFlags != Self.contentFlagNames(entry["flags"]) {
                entry["flags"] = Self.contentFlagList(mark.contentFlags, over: entry["flags"])
                entry["content"] = ContentFlag.highest(mark.contentFlags)?.rawValue
            }
            entries[id] = entry.isEmpty ? nil : entry
        }
        out["photos"] = entries.isEmpty ? nil : entries

        if out["created"] == nil { out["created"] = now }
        out["updated"] = now
        return out
    }

    // MARK: Helpers

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Lowercase ASCII letters and digits joined by single hyphens, the contract's `^[a-z0-9]+(-[a-z0-9]+)*$`, or ""
    /// when nothing is left. Other scripts are transliterated first (Łódź is lodz, 日本 is ri-ben, ß is ss); anything
    /// that still isn't a-z or 0-9 separates words.
    static func slugify(_ text: String) -> String {
        let latin = text.applyingTransform(StringTransform("Any-Latin; Latin-ASCII; Lower"), reverse: false) ?? text.lowercased()
        let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        return latin.components(separatedBy: ascii.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }

    /// The contract's pattern for manifest names, set keys and gallery slugs.
    static func isSlug(_ text: String) -> Bool { text.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil }

    /// The slug of `name` (or `fallback` when it has none), with -2, -3 and so on added until nothing in `taken` has it.
    static func uniqueSlug(for name: String, taken: Set<String>, fallback: String) -> String {
        let stem = slugify(name).isEmpty ? fallback : slugify(name)
        var candidate = stem
        var n = 2
        while taken.contains(candidate) {
            candidate = "\(stem)-\(n)"
            n += 1
        }
        return candidate
    }

    static func code(from text: String) -> String {
        String(text.folding(options: .diacriticInsensitive, locale: nil).uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(10))
    }

    /// A PIN no other visitor of this gallery has (the engine finds a visitor by PIN alone).
    func freshPIN() -> String {
        let taken = Set(profiles.map(\.pin) + [master.pin])
        while true {
            let pin = String(format: "%06d", Int.random(in: 0..<1_000_000))
            if !taken.contains(pin) { return pin }
        }
    }

    static func freshToken() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

/// The originals link (contract section 7): an https address on Proton Drive. The engine only ever shows it as a link,
/// so nothing else is accepted, and only the normalised form is ever published.
enum OriginalsLink {
    static let maxBytes = 2048

    /// Why `text` can't be the originals link, or nil when it can. "" (no link) is fine.
    static func problem(_ text: String) -> String? {
        if text.isEmpty { return nil }
        return check(text).problem
    }

    static func isValid(_ text: String) -> Bool { normalised(text) != nil }

    /// The link as published: scheme and host in lower case, rebuilt from its parts after every check. Nil when
    /// `text` is empty or not acceptable.
    static func normalised(_ text: String) -> String? {
        text.isEmpty ? nil : check(text).link
    }

    private static func check(_ text: String) -> (link: String?, problem: String?) {
        func no(_ message: String) -> (String?, String?) { (nil, message) }
        if text.utf8.count > maxBytes { return no("The link is longer than \(maxBytes) bytes.") }
        if text.unicodeScalars.contains(where: { !$0.isASCII }) { return no("The link can only use plain ASCII characters.") }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        if text.unicodeScalars.contains(where: forbidden.contains) { return no("The link can't contain spaces, line breaks or control characters.") }
        // A browser reads \ as /, so `https://evil.com\@drive.proton.me` goes to evil.com while URLComponents sees
        // proton.me; the rest could break out of an HTML attribute.
        if text.contains(where: { "\\\"'<>`".contains($0) }) { return no("The link can't contain \\ \" ' < > or `.") }
        guard var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https" else {
            return no("The link must be a full address starting with https://.")
        }
        if parts.user != nil || parts.password != nil { return no("The link can't contain a user name or password (an @ before the address).") }
        if parts.port != nil { return no("The link can't name a port.") }
        guard let encodedHost = parts.percentEncodedHost, !encodedHost.isEmpty,
              encodedHost.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else {
            return no("The link's address can only be letters, digits, dots and hyphens.")
        }
        let host = encodedHost.lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.contains(where: { $0.isEmpty || $0.hasPrefix("xn--") }) {
            return no("The link's address can't end in a dot, have an empty part, or be an international (xn--) name.")
        }
        guard host == "proton.me" || host.hasSuffix(".proton.me") else { return no("The link must be on proton.me (Proton Drive).") }
        parts.scheme = "https"
        parts.percentEncodedHost = host
        guard let link = parts.string, link.utf8.count <= maxBytes else { return no("The link could not be read as an address.") }
        return (link, nil)
    }
}
