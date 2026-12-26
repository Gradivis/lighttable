//
//  Persona.swift
//  LightTable
//
//  A persona is one of the user's business identities, each with its own branding and its own web server. The
//  registry (personas.json in Application Support, non-secret only) lists them; each persona's logo and cover are
//  copies kept beside it in Personas/<id>/, and its optional API key is in the Keychain under its own account. A
//  gallery names its persona by id in its sidecar (`persona`, contract section 4.3); a gallery naming no persona, or
//  one not in the registry, is unassigned. Deleting a persona never writes to any Finals folder.
//
//  The first launch after alpha 2 moves the old app-wide settings (settings.json) into a first persona, copying the
//  logo and the Keychain key and leaving the originals where they were. Its key is the business name's first word
//  (`dinidh` for "Dinidh O'Brien Photography"), the short kind the gallery pipeline writes. Until alpha 7 it was the
//  whole name; a registry with that long key gets the short one once, keeping its images and API key, and remembers
//  the long one as an alias, so galleries still naming it stay with the persona and are rewritten when next opened.
//

import Foundation
import Observation

struct Persona: Codable, Identifiable, Hashable {
    /// Lowercase letters, digits and hyphens: the value galleries carry in `persona`.
    var id: String
    var name: String
    var businessName = ""
    var tagline = ""
    /// `#RRGGBB`, for the web side's skin and the persona's card.
    var accentHex = "#2F8F86"
    /// File names inside the persona's own folder in Application Support, empty for none.
    var logoFile = ""
    var coverFile = ""
    /// The blank release form, a PDF inside the persona's folder (ReleaseForm), empty for none.
    var releaseFormFile = ""
    var server = WebServer()
    /// Where this persona's client folders live, and the PDFs offered by "New Document from Template". Nil until
    /// chosen; LightTable never moves or deletes anything in either without the user asking.
    var clientsFolder: FolderRef?
    var templatesFolder: FolderRef?
    /// Where this persona's new photoshoots with no client go (alpha 32): each gets its own folder in the Finals folder,
    /// with Finals/ inside, and one of the same name in the Photo Dump folder for the working copy. Nil until chosen;
    /// LightTable only ever makes a new photoshoot's own folder in either.
    var finalsFolder: FolderRef?
    var photoDumpFolder: FolderRef?
    /// One of the made-up personas the example galleries belong to; hidden with them.
    var isExample = false
    /// Alpha 58: the persona's photoshoot categories, nil until the list is first changed (it is then the seed,
    /// `PhotoshootCategories.seed`).
    var categories: [PersonaCategory]?
    /// Alpha 58: `categories` is in personas.json but can't be read (another tool's shape). It is then kept as it is
    /// (the writer puts back what it can't read) and adding to it is refused.
    var categoriesUnreadable = false

    private enum CodingKeys: String, CodingKey {
        case id, name, businessName, tagline, accentHex, logoFile, coverFile, releaseFormFile, server, clientsFolder,
             templatesFolder, finalsFolder, photoDumpFolder, isExample, categories
    }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Missing keys fall back to the defaults, so a registry from an older version still opens.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        businessName = try c.decodeIfPresent(String.self, forKey: .businessName) ?? ""
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline) ?? ""
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? "#2F8F86"
        logoFile = try c.decodeIfPresent(String.self, forKey: .logoFile) ?? ""
        coverFile = try c.decodeIfPresent(String.self, forKey: .coverFile) ?? ""
        releaseFormFile = try c.decodeIfPresent(String.self, forKey: .releaseFormFile) ?? ""
        server = try c.decodeIfPresent(WebServer.self, forKey: .server) ?? WebServer()
        clientsFolder = try c.decodeIfPresent(FolderRef.self, forKey: .clientsFolder)
        templatesFolder = try c.decodeIfPresent(FolderRef.self, forKey: .templatesFolder)
        finalsFolder = try c.decodeIfPresent(FolderRef.self, forKey: .finalsFolder)
        photoDumpFolder = try c.decodeIfPresent(FolderRef.self, forKey: .photoDumpFolder)
        isExample = try c.decodeIfPresent(Bool.self, forKey: .isExample) ?? false
        if c.contains(.categories), (try? c.decodeNil(forKey: .categories)) != true {
            categories = try? c.decode([PersonaCategory].self, forKey: .categories)
            categoriesUnreadable = categories == nil
        }
    }

    /// Alpha 59: as written into settings kept in iCloud Drive.
    func namingICloudFolders(under root: URL) -> Persona {
        var p = self
        p.clientsFolder = clientsFolder?.namingICloudFolder(under: root)
        p.templatesFolder = templatesFolder?.namingICloudFolder(under: root)
        p.finalsFolder = finalsFolder?.namingICloudFolder(under: root)
        p.photoDumpFolder = photoDumpFolder?.namingICloudFolder(under: root)
        return p
    }
}

/// PERF-B: what a FolderRef resolved to, so a settings row or a persona lookup does not resolve its bookmark again on
/// every access. Keyed by all that the answer depends on (a changed bookmark, path or iCloud root is another key), holds
/// only a folder that is there (one that was moved or removed is resolved again), and never holds an answer the
/// bookmark reported stale (that one is resolved on each access, as before).
final class FolderURLCache: @unchecked Sendable {
    static let shared = FolderURLCache()

    struct Key: Hashable {
        var bookmark: Data?
        var path: String
        var iCloudPath: String?
        var iCloudRoot: String
    }

    private static let limit = 256
    private let lock = NSLock()
    private var entries: [Key: URL] = [:]

    func url(for key: Key, resolve: () -> (url: URL, stale: Bool)) -> URL {
        lock.lock()
        let kept = entries[key]
        lock.unlock()
        if let kept, FileManager.default.fileExists(atPath: kept.path) { return kept }
        let fresh = resolve()
        lock.lock()
        defer { lock.unlock() }
        if !fresh.stale, FileManager.default.fileExists(atPath: fresh.url.path) {
            if entries.count >= Self.limit { entries.removeAll() }
            entries[key] = fresh.url
        } else {
            entries[key] = nil
        }
        return fresh.url
    }
}

/// A folder the user chose, kept as its path and a bookmark, so it is still found after being moved or renamed.
struct FolderRef: Codable, Hashable {
    var path: String
    var bookmark: Data?
    /// Alpha 59: the same folder relative to iCloud Drive's root, written only into settings kept in iCloud Drive
    /// (SettingsLocation), so the folder is found again under a different home folder. Absent everywhere else.
    var iCloudPath: String?

    init(_ url: URL) {
        path = url.path
        bookmark = try? url.bookmarkData()
    }

    var url: URL { url(iCloudRoot: SettingsLocation.standardICloudRoot) }

    /// The bookmark's folder; else the path; else, when the path is gone and the folder is named relative to iCloud
    /// Drive, that folder under this Mac's iCloud Drive.
    func url(iCloudRoot: URL) -> URL {
        let key = FolderURLCache.Key(bookmark: bookmark, path: path, iCloudPath: iCloudPath, iCloudRoot: iCloudRoot.path)
        return FolderURLCache.shared.url(for: key) { resolveFresh(iCloudRoot: iCloudRoot) }
    }

    private func resolveFresh(iCloudRoot: URL) -> (url: URL, stale: Bool) {
        var stale = false
        if let bookmark, let found = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) { return (found, stale) }
        if let iCloudPath, !FileManager.default.fileExists(atPath: path) {
            let moved = URL(fileURLWithPath: iCloudRoot.appending(path: iCloudPath).path)
            if FileManager.default.fileExists(atPath: moved.path) { return (moved, false) }
        }
        return (URL(fileURLWithPath: path), false)
    }

    /// Alpha 59: with `iCloudPath` set when the folder is inside `root`; kept as it was when the path is not (a path
    /// from another home folder never loses its relative name).
    func namingICloudFolder(under root: URL) -> FolderRef {
        var ref = self
        if let inside = SettingsLocation.relativePath(of: URL(fileURLWithPath: path), under: root) { ref.iCloudPath = inside }
        return ref
    }

    var exists: Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
}

/// Alpha 55: what the screens say while personas.json or places.json is still downloading from iCloud.
enum SettingsWords {
    static let reading = "Reading your settings\u{2026}"
    static let notReadyReason = "LightTable is still reading your settings (places.json may still be downloading from iCloud), so the backup folders it must never delete from are not known yet"
    static let deleteRefused = "LightTable is still reading your settings (places.json may still be downloading from iCloud), so nothing was deleted. Try again in a moment."
}

/// Which galleries a Home screen shows: one persona's, or those with none.
enum PersonaScope: Hashable {
    case persona(String)
    case unassigned
}

enum PersonaImage {
    case logo, cover
}

@Observable
final class PersonaRegistry {
    private(set) var personas: [Persona] = [] { didSet { if personas != oldValue, !applying { save() } } }
    /// Set when this registry was made from alpha 2's settings.json, which is left in place.
    private(set) var migratedFromSettings = false
    /// Old keys that now mean another persona's key.
    private(set) var aliases: [String: String] = [:] { didSet { if aliases != oldValue, !applying { save() } } }
    /// The first persona's long key and its new short one, when that change was made while opening the registry.
    private(set) var renamedOnLoad: (old: String, new: String)?
    private var shortKeyChecked = false
    /// Alpha 59: where personas.json and the images are: Application Support, or (after Copy to iCloud Drive) a folder
    /// in iCloud Drive.
    private(set) var folder: URL
    /// Alpha 59: iCloud Drive's root while `folder` is in it; saves then name each folder relative to it as well.
    private(set) var iCloudRoot: URL?
    var isInICloud: Bool { iCloudRoot != nil }
    @ObservationIgnored private let keys: KeyStore
    /// Alpha 47: false when personas.json may not be written over (unreadable, or from a newer LightTable).
    @ObservationIgnored private(set) var writable = true
    /// Alpha 55: personas.json is still downloading from iCloud, so nothing from it is shown (never the examples, never
    /// a migration) and nothing is written; `readAgainIfNotReady` reads it once it is down.
    private(set) var notReady = false
    @ObservationIgnored private var applying = false
    static let version = 1

    var url: URL { folder.appending(path: "personas.json") }

    static let exampleStudio = "studio"
    static let examplePortfolio = "portfolio"

    private struct File: Codable {
        var version = 1
        var migratedFromSettings = false
        var personas: [Persona] = []
        var aliases: [String: String] = [:]
        var shortKeyChecked = false

        init(migratedFromSettings: Bool, personas: [Persona], aliases: [String: String], shortKeyChecked: Bool) {
            self.migratedFromSettings = migratedFromSettings
            self.personas = personas
            self.aliases = aliases
            self.shortKeyChecked = shortKeyChecked
        }

        /// Keys added since alpha 3 may be missing from an older file.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            migratedFromSettings = try c.decodeIfPresent(Bool.self, forKey: .migratedFromSettings) ?? false
            personas = try c.decodeIfPresent([Persona].self, forKey: .personas) ?? []
            aliases = try c.decodeIfPresent([String: String].self, forKey: .aliases) ?? [:]
            shortKeyChecked = try c.decodeIfPresent(Bool.self, forKey: .shortKeyChecked) ?? false
        }
    }

    /// `waitingFor`: review fix, the chosen iCloud folder whose personas.json can't be found now (`pause`).
    init(folder: URL = AppSettings.defaultFolder, keys: KeyStore = .keychain, iCloudRoot: URL? = nil,
         waitingFor: (folder: URL, root: URL)? = nil) {
        self.folder = folder
        self.keys = keys
        self.iCloudRoot = iCloudRoot
        if let waitingFor { pause(waitingFor: waitingFor.folder, iCloudRoot: waitingFor.root) }
        // Alpha 47: a personas.json that is there but can't be read, or is from a newer LightTable, is never written over
        // (and never replaced by a migration): it is read as well as it can be and changes stay in memory.
        notReady = JSONFile.stillDownloading(url)
        // Review fix 3: property observers run for assignments in a method init calls, so without this every launch
        // wrote personas.json back (and one from a newer LightTable gave a notice). A migration or the short key saves
        // by itself.
        applying = true
        load(notReady ? nil : try? Data(contentsOf: url))
        applying = false
    }

    /// Opening the registry, at launch or (alpha 55) once personas.json has come down: the same rules either way.
    private func load(_ data: Data?) {
        writable = JSONFile.storeWritable(url, current: Self.version)
        if !notReady, let data, let file = try? JSONDecoder().decode(File.self, from: data) {
            migratedFromSettings = file.migratedFromSettings
            personas = file.personas
            aliases = file.aliases
            shortKeyChecked = file.shortKeyChecked
            savedIDs = Set(file.personas.map(\.id))
            shortenFirstKey()
        } else {
            // Review fix: one that is there but doesn't decode (a field of the wrong type) is as refused as an
            // unreadable one, so no example personas are shown over it while its saves would fail.
            if !JSONFile.isBlank(url) { writable = false }
            // Review fix: never while paused, as nothing may be written.
            if writable, !paused { migrate() }
        }
    }

    /// The personas personas.json held when it was read; while it can't be saved, only these are on disk.
    @ObservationIgnored private var savedIDs: Set<String> = []

    /// Review fix: why a persona can't be written into a photoshoot's record (it exists only in memory because
    /// personas.json can't be saved), or nil.
    func refusal(for id: String) -> Error? {
        guard !writable, !savedIDs.contains(id) else { return nil }
        return SaveNotice.Refused(file: "personas.json")
    }

    /// The key a first persona made from settings.json gets: the first word of the name.
    static func shortKey(for name: String) -> String {
        Gallery.slugify(name).split(separator: "-").first.map(String.init) ?? ""
    }

    private var settingsName: String? {
        guard let data = try? Data(contentsOf: folder.appending(path: "settings.json")),
              let settings = try? JSONDecoder().decode(AppSettingsData.self, from: data), settings != AppSettingsData() else { return nil }
        return settings.businessName.isEmpty ? "My Studio" : settings.businessName
    }

    /// Once per registry: gives the persona made from settings.json the short key, if it still has the long one
    /// alpha 2 to 6 gave it and nothing else has the short one.
    private func shortenFirstKey() {
        guard migratedFromSettings, !shortKeyChecked else { return }
        shortKeyChecked = true
        defer { save() }
        guard let name = settingsName else { return }
        let old = Gallery.slugify(name), new = Self.shortKey(for: name)
        guard !new.isEmpty, old != new, persona(old) != nil, persona(new) == nil, changeID(old, to: new) == new else { return }
        renamedOnLoad = (old, new)
    }

    /// The first persona from alpha 2's app-wide settings, when there are any, then the two example personas.
    private func migrate() {
        var made: [Persona] = []
        let old = folder.appending(path: "settings.json")
        if let data = try? Data(contentsOf: old), let settings = try? JSONDecoder().decode(AppSettingsData.self, from: data),
           settings != AppSettingsData() {
            let name = settings.businessName.isEmpty ? "My Studio" : settings.businessName
            var persona = Persona(id: Self.uniqueID(for: Self.shortKey(for: name), taken: []), name: name)
            persona.businessName = settings.businessName
            persona.tagline = settings.tagline
            persona.accentHex = settings.accentHex
            persona.server = settings.server
            if !settings.logoFile.isEmpty {
                let source = folder.appending(path: settings.logoFile)
                if let copied = try? copyImage(from: source, as: .logo, into: persona.id) { persona.logoFile = copied }
            }
            if case let .success(key?) = keys.read(APIKeyStore.legacyAccount) {
                _ = keys.save(APIKeyStore.account(for: persona.id), key)
            }
            made.append(persona)
            migratedFromSettings = true
        }
        made += Self.examples(avoiding: Set(made.map(\.id)))
        shortKeyChecked = true
        personas = made
        save()
    }

    static func examples(avoiding taken: Set<String>) -> [Persona] {
        var studio = Persona(id: uniqueID(for: exampleStudio, taken: taken), name: "Studio")
        studio.businessName = "Example Studio"
        studio.tagline = "Weddings and press, made up for trying things"
        studio.accentHex = "#2F8F86"
        studio.server = WebServer(host: "", user: "", port: 22, keyPath: "", siteAddress: "gallery.example.com")
        studio.isExample = true
        var portfolio = Persona(id: uniqueID(for: examplePortfolio, taken: taken.union([studio.id])), name: "Portfolio")
        portfolio.businessName = "Example Portfolio"
        portfolio.tagline = "Personal work"
        portfolio.accentHex = "#8A6FB0"
        portfolio.server = WebServer(host: "", user: "", port: 22, keyPath: "", siteAddress: "portfolio.example.org")
        portfolio.isExample = true
        return [studio, portfolio]
    }

    /// Alpha 55: once personas.json has come down from iCloud, it is read off the main thread and shown as it is; a
    /// change made meanwhile was never saved, so the file wins. Called on every refresh (launch, coming to the front, a
    /// download finishing).
    @MainActor
    func readAgainIfNotReady() async {
        await resumeIfICloudIsBack()
        guard notReady else { return }
        let url = url
        let read = await Task.detached(priority: .userInitiated) { () -> (still: Bool, data: Data?) in
            JSONFile.stillDownloading(url) ? (true, nil) : (false, try? Data(contentsOf: url))
        }.value
        guard notReady, !read.still else { return }
        // Down at last (or gone, or not readable): opened as at launch. What was typed meanwhile was never saved.
        notReady = false
        // Assigning reads back what is on disk, so no save follows; a migration or the short key saves by itself.
        applying = true
        defer { applying = false }
        personas = []
        aliases = [:]
        load(read.data)
    }

    /// Alpha 59: after the settings were copied to `newFolder` in iCloud Drive, they are read and saved there; the
    /// copy on this Mac is never written again. `save` writes each folder's iCloud-relative path at once into a file
    /// LightTable has just made; a folder that already held the same settings is used as it is, unwritten.
    /// Review fix: the iCloud folder chosen on this Mac, while its personas.json can't be found. This Mac's copy is
    /// then shown but only read: every change and every file change is refused in one sentence, so nothing is saved
    /// here to be hidden by the iCloud copy later. `readAgainIfNotReady` switches over once it appears.
    @ObservationIgnored private var pending: (folder: URL, root: URL)?
    private(set) var paused = false

    func pause(waitingFor folder: URL, iCloudRoot root: URL) {
        pending = (folder, root)
        paused = true
    }

    /// True (and the one sentence said) while paused.
    private func refusedWhilePaused() -> Bool {
        if paused { SaveNotice.shared.say(SettingsLocation.paused, title: SettingsLocation.noticeTitle) }
        return paused
    }

    private struct Paused: LocalizedError {
        var errorDescription: String? { SettingsLocation.paused }
    }

    /// The chosen iCloud folder has its personas.json now (or it is evicted, and so waited for): read from there.
    @MainActor
    private func resumeIfICloudIsBack() async {
        guard let pending else { return }
        let file = pending.folder.appending(path: SettingsLocation.fileName)
        let back = await Task.detached(priority: .userInitiated) {
            JSONFile.isEvicted(file) || FileManager.default.fileExists(atPath: file.path)
        }.value
        guard back, paused else { return }
        self.pending = nil
        paused = false
        folder = pending.folder
        iCloudRoot = pending.root
        notReady = true
    }

    func use(_ newFolder: URL, iCloudRoot root: URL, save saving: Bool) {
        folder = newFolder
        iCloudRoot = root
        notReady = JSONFile.stillDownloading(url)
        writable = JSONFile.storeWritable(url, current: Self.version)
        if saving { save() }
    }

    func save() {
        if refusedWhilePaused() { return }
        guard writable, !notReady else { return SaveNotice.shared.refused("personas.json") }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Alpha 59: in iCloud Drive each folder is also named relative to its root; on this Mac, written as before.
        let written = iCloudRoot.map { root in personas.map { $0.namingICloudFolders(under: root) } } ?? personas
        let file = File(migratedFromSettings: migratedFromSettings, personas: written, aliases: aliases, shortKeyChecked: shortKeyChecked)
        // Alpha 47: through JSONFile, so keys a newer LightTable added (at any level) are kept.
        do {
            try JSONFile.write(file, to: url, version: Self.version)
            savedIDs = Set(personas.map(\.id))
        } catch {
            SaveNotice.shared.refused("personas.json")
        }
    }

    // MARK: Looking up

    func persona(_ id: String?) -> Persona? { id.map(resolve).flatMap { id in personas.first { $0.id == id } } }

    /// The key an old key now stands for, or the key itself. A persona that has the key outright wins over an alias.
    func resolve(_ id: String) -> String {
        if personas.contains(where: { $0.id == id }) { return id }
        return aliases[id] ?? id
    }

    /// Keys a new persona may not take: every persona's, and every alias, which galleries may still carry.
    private var takenKeys: Set<String> { Set(personas.map(\.id)).union(aliases.keys) }

    func visible(showExamples: Bool) -> [Persona] { personas.filter { showExamples || !$0.isExample } }

    /// The scope a gallery belongs to: its persona when the registry knows it, otherwise unassigned.
    func scope(of personaID: String?) -> PersonaScope {
        persona(personaID).map { .persona($0.id) } ?? .unassigned
    }

    // MARK: Changing

    static func uniqueID(for name: String, taken: Set<String>) -> String {
        Gallery.uniqueSlug(for: name, taken: taken, fallback: "persona")
    }

    @discardableResult
    func add(name: String, id: String? = nil) -> Persona {
        let taken = takenKeys
        let wanted = id.map(Gallery.slugify).flatMap { $0.isEmpty ? nil : $0 } ?? name
        var persona = Persona(id: Self.uniqueID(for: wanted, taken: taken), name: name)
        persona.businessName = name
        // Review fix: while paused it is not added (returned only, never listed or saved).
        if refusedWhilePaused() { return persona }
        personas.append(persona)
        return persona
    }

    func update(_ persona: Persona) {
        if refusedWhilePaused() { return }
        guard let at = personas.firstIndex(where: { $0.id == persona.id }) else { return }
        personas[at] = persona
    }

    /// Forgets the persona, its copied images and its API key. Galleries that named it keep the id in their sidecars
    /// untouched and show as unassigned.
    func delete(_ id: String) {
        if refusedWhilePaused() { return }
        guard personas.contains(where: { $0.id == id }) else { return }
        let assets = assetFolder(id)
        if FileManager.default.fileExists(atPath: assets.path) { try? FileManager.default.trashItem(at: assets, resultingItemURL: nil) }
        _ = keys.save(APIKeyStore.account(for: id), "")
        // Its aliases go with it: a gallery naming one shows as unassigned and keeps the key it has.
        aliases = aliases.filter { $0.value != id }
        personas.removeAll { $0.id == id }
    }

    /// Gives a persona a new id, moving its images and API key with it. Returns the id it ended up with (made unique),
    /// so the caller can rewrite the galleries that used the old one.
    ///
    /// The old key becomes an alias of the new one, and aliases that pointed at the old key point at the new one, so
    /// a gallery naming any earlier key still finds the persona. The persona may take back one of its own aliases
    /// (which drops it), never another persona's key or alias. If its images can't be moved, nothing changes.
    func changeID(_ old: String, to wanted: String) -> String? {
        if refusedWhilePaused() { return nil }
        guard let at = personas.firstIndex(where: { $0.id == old }) else { return nil }
        let slug = Gallery.slugify(wanted)
        guard !slug.isEmpty, slug != old else { return nil }
        let own = Set(aliases.filter { $0.value == old }.keys)
        let new = Self.uniqueID(for: slug, taken: takenKeys.subtracting(own).subtracting([old]))
        let from = assetFolder(old), to = assetFolder(new)
        if FileManager.default.fileExists(atPath: from.path) {
            do {
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: from, to: to)
            } catch {
                return nil
            }
        }
        if case let .success(key?) = keys.read(APIKeyStore.account(for: old)) {
            if case .success = keys.save(APIKeyStore.account(for: new), key) { _ = keys.save(APIKeyStore.account(for: old), "") }
        }
        for (alias, target) in aliases where target == old { aliases[alias] = new }
        aliases[old] = new
        aliases[new] = nil
        personas[at].id = new
        return new
    }

    // MARK: Images

    func assetFolder(_ id: String) -> URL { folder.appending(path: "Personas").appending(path: id) }

    func imageURL(_ kind: PersonaImage, for persona: Persona) -> URL? {
        let file = kind == .logo ? persona.logoFile : persona.coverFile
        return file.isEmpty ? nil : assetFolder(persona.id).appending(path: file)
    }

    /// Keeps a copy of the chosen image, so moving or deleting the original doesn't break the persona.
    func setImage(_ kind: PersonaImage, from source: URL, for id: String) throws {
        if refusedWhilePaused() { throw Paused() }
        guard let at = personas.firstIndex(where: { $0.id == id }) else { return }
        if let old = imageURL(kind, for: personas[at]) { try? FileManager.default.removeItem(at: old) }
        let file = try copyImage(from: source, as: kind, into: id)
        if kind == .logo { personas[at].logoFile = file } else { personas[at].coverFile = file }
    }

    func clearImage(_ kind: PersonaImage, for id: String) {
        if refusedWhilePaused() { return }
        guard let at = personas.firstIndex(where: { $0.id == id }) else { return }
        if let old = imageURL(kind, for: personas[at]) { try? FileManager.default.removeItem(at: old) }
        if kind == .logo { personas[at].logoFile = "" } else { personas[at].coverFile = "" }
    }

    /// A fresh name each time, so an image cached under the old name is never shown for the new one.
    private func copyImage(from source: URL, as kind: PersonaImage, into id: String) throws -> String {
        let dir = assetFolder(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased()
        let name = "\(kind == .logo ? "logo" : "cover")-\(UUID().uuidString.prefix(8).lowercased()).\(ext)"
        try FileManager.default.copyItem(at: source, to: dir.appending(path: name))
        return name
    }

    // MARK: Blank release form

    /// Nil unless the name in personas.json is a bare file name, so a hand-edited one never reaches outside the
    /// persona's folder (clearing the form removes what this points at).
    func releaseFormURL(for persona: Persona) -> URL? {
        let name = persona.releaseFormFile
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        return assetFolder(persona.id).appending(path: name)
    }

    /// Keeps a copy of the chosen PDF, as for the logo; refuses anything ReleaseForm won't publish.
    func setReleaseForm(from source: URL, for id: String) throws {
        if refusedWhilePaused() { throw Paused() }
        guard let at = personas.firstIndex(where: { $0.id == id }) else { return }
        if let problem = ReleaseForm.problem(with: source) { throw PublishFailure(message: problem) }
        let dir = assetFolder(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "release-form-\(UUID().uuidString.prefix(8).lowercased()).pdf"
        try FileManager.default.copyItem(at: source, to: dir.appending(path: name))
        if let old = releaseFormURL(for: personas[at]) { try? FileManager.default.removeItem(at: old) }
        personas[at].releaseFormFile = name
    }

    func clearReleaseForm(for id: String) {
        if refusedWhilePaused() { return }
        guard let at = personas.firstIndex(where: { $0.id == id }) else { return }
        if let old = releaseFormURL(for: personas[at]) { try? FileManager.default.removeItem(at: old) }
        personas[at].releaseFormFile = ""
    }

    // MARK: API key

    func apiKey(for id: String) -> Result<String?, APIKeyStore.Failure> { keys.read(APIKeyStore.account(for: id)) }
    func setAPIKey(_ key: String, for id: String) -> Result<Void, APIKeyStore.Failure> { keys.save(APIKeyStore.account(for: id), key) }
}

/// Where API keys are kept: the login Keychain in the app, a dictionary in tests.
struct KeyStore {
    var read: (_ account: String) -> Result<String?, APIKeyStore.Failure>
    var save: (_ account: String, _ value: String) -> Result<Void, APIKeyStore.Failure>

    static let keychain = keychain(service: APIKeyStore.service)

    static func keychain(service: String, label: String = "LightTable web server API key") -> KeyStore {
        if IsolatedRun.isActive { return memory().store }
        return KeyStore(read: { APIKeyStore.read(account: $0, service: service) },
                 save: { APIKeyStore.save($1, account: $0, service: service, label: label) })
    }

    /// Keys held in memory only, for snapshots and tests, which must never touch the Keychain.
    static func memory(_ initial: [String: String] = [:]) -> (store: KeyStore, contents: () -> [String: String]) {
        final class Box { var values: [String: String] = [:] }
        let box = Box()
        box.values = initial
        let store = KeyStore(read: { .success(box.values[$0]) },
                             save: { account, value in box.values[account] = value.isEmpty ? nil : value; return .success(()) })
        return (store, { box.values })
    }
}
