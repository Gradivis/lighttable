//
//  CredentialStore.swift
//  LightTable
//
//  Plaintext PINs and link tokens, kept out of the Finals folder (contract section 1: no secrets in the sidecar, the
//  manifest or the server; plaintext lives only in the Mac Keychain). Every gallery's are in one Keychain item, so an
//  ad-hoc signed build that is asked for Keychain access again after a rebuild asks once, not once per gallery. Since
//  the combined pass (phase B) the app is signed with one local certificate, so a rebuild no longer asks at all.
//
//  Beside each PIN and link it keeps the credential's revision (`credential_rev`, contract section 5.3), bumped
//  whenever the PIN or link changes, and the PIN's bcrypt hash once made, so republishing writes the same config.json.
//  The master's is also bumped when the gallery is closed (open browsing switched off, or the Master PIN turned off
//  while open), so every older master session ends; the master's entry records whether it was open to tell.
//
//  The item is never overwritten from a reading that went wrong: if it can't be read or decoded, the store keeps
//  what it has in memory for the session, never writes, and says so (`failure`, shown in the app and the Publish
//  sheet, which refuses to publish meanwhile). A removed profile's highest revision is kept (`retired`), so a profile
//  added again with the same id never reuses a revision an old session still carries.
//
//  Alpha 1 to 6 kept them in ~/Library/Application Support/LightTable/credentials.json. The first read copies that
//  file into the Keychain, reads it back, and only then removes the file; if the Keychain refuses, the file stays and
//  is still read, so nothing is lost.
//

import Foundation
import Observation

@Observable
final class CredentialStore {
    static let shared: CredentialStore = {
        // Unit tests, snapshots, the navigation check and the DEV publish test save galleries too; they must never touch the user's Keychain or
        // credentials file. Those exist only in Debug builds, so a Release build always uses the Keychain, whatever
        // arguments it is given.
        #if DEBUG
        let offline = NSClassFromString("XCTestCase") != nil
            || CommandLine.arguments.contains { ["--snapshot", "--check-top-bar", "--check-navigation", "--publish-dev-test"].contains($0) }
        if offline { return CredentialStore(keys: KeyStore.memory().store, legacyFile: nil) }
        #endif
        return CredentialStore(keys: .keychain(service: APIKeyStore.service, label: "LightTable gallery PINs and links"),
                               legacyFile: AppSettings.defaultFolder.appending(path: "credentials.json"))
    }()

    static let account = "gallery-credentials"

    struct Entry: Codable, Equatable {
        var pin = ""
        var link = ""
        /// Starts at 1; bumped whenever the PIN or link changes.
        var rev = 1
        /// The bcrypt hash of `pin`, once made; cleared when the PIN changes.
        var pinHash: String?
        /// The master's only: whether anyone could browse without a PIN when last stored. Nil when not yet known.
        var open: Bool?

        init(pin: String = "", link: String = "", rev: Int = 1, pinHash: String? = nil, open: Bool? = nil) {
            self.pin = pin
            self.link = link
            self.rev = rev
            self.pinHash = pinHash
            self.open = open
        }

        /// Every key optional, so a field added later never makes an older item unreadable.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pin = try c.decodeIfPresent(String.self, forKey: .pin) ?? ""
            link = try c.decodeIfPresent(String.self, forKey: .link) ?? ""
            rev = try c.decodeIfPresent(Int.self, forKey: .rev) ?? 1
            pinHash = try c.decodeIfPresent(String.self, forKey: .pinHash)
            open = try c.decodeIfPresent(Bool.self, forKey: .open)
        }
    }

    struct Secrets: Codable, Equatable {
        var master: Entry?
        var profiles: [String: Entry] = [:]
        /// The highest revision each removed profile id ever had in this gallery, never reused.
        var retired: [String: Int] = [:]
        /// Alpha 56 review: for an entry kept under a gallery id, the folder (`Library.pathKey`) that owns it. A copy of
        /// that folder carries the same id but never this entry.
        var owner: String?

        init(master: Entry? = nil, profiles: [String: Entry] = [:], retired: [String: Int] = [:], owner: String? = nil) {
            self.master = master
            self.profiles = profiles
            self.retired = retired
            self.owner = owner
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            master = try c.decodeIfPresent(Entry.self, forKey: .master)
            profiles = try c.decodeIfPresent([String: Entry].self, forKey: .profiles) ?? [:]
            retired = try c.decodeIfPresent([String: Int].self, forKey: .retired) ?? [:]
            owner = try c.decodeIfPresent(String.self, forKey: .owner)
        }
    }

    /// Why the store is not saving to the Keychain.
    enum Problem: Equatable {
        case refused(APIKeyStore.Failure)
        /// The item is there but could not be read as LightTable's; it is left exactly as it is.
        case unreadable

        var message: String {
            switch self {
            case let .refused(failure):
                let reason = failure.message.components(separatedBy: ". LightTable").first ?? failure.message
                return reason + ". PINs and links are not being saved, and publishing is off until LightTable can use the Keychain again."
            case .unreadable:
                return "The Keychain item holding gallery PINs and links (\(CredentialStore.account)) could not be read. LightTable has left it untouched and is not saving PINs or links, and publishing is off. Nothing has been lost from the item."
            }
        }
    }

    /// What credentials.json held: the master PIN, and a PIN and link per profile.
    private struct Legacy: Codable {
        struct Pair: Codable { var pin: String; var link: String }
        var master: String?
        var profiles: [String: Pair] = [:]

        var secrets: Secrets {
            Secrets(master: master.map { Entry(pin: $0) }, profiles: profiles.mapValues { Entry(pin: $0.pin, link: $0.link) })
        }
    }

    @ObservationIgnored private let keys: KeyStore
    @ObservationIgnored private let legacyFile: URL?
    @ObservationIgnored private var all: [String: Secrets] = [:]
    @ObservationIgnored private var loaded = false
    /// Set when the Keychain refused or its item could not be decoded; changes then stay in memory for this session,
    /// the item and the old file are left as they are, and publishing is refused.
    private(set) var failure: Problem?

    init(keys: KeyStore, legacyFile: URL?) {
        self.keys = keys
        self.legacyFile = legacyFile
    }

    private func key(_ folder: URL) -> String { folder.standardizedFileURL.path }

    /// Alpha 56: a gallery's secrets are kept under its stable id (gallery.json `id`), so a moved or re-pointed folder
    /// keeps its PINs and links. A gallery with no id yet, or sharing its id with another listed gallery (a copy of its
    /// folder), stays on its folder's path.
    static func idKey(_ id: String) -> String { "gallery-id:" + id }

    /// Alpha 56 review: what is at the folder that owns an id entry, asked when another folder has the same id.
    enum OwnerCheck { case alive, gone, ambiguous }

    /// The owner is alive when its folder is there with the same id (so the asking folder is a copy), gone when its
    /// drive is connected and the folder is not there or holds another id (so the gallery moved), and ambiguous when
    /// its drive is not connected or its gallery.json can't be read now.
    static func checkOwner(_ owner: String, id: String) -> OwnerCheck {
        guard Registration.volumeMounted(owner) else { return .ambiguous }
        guard FileManager.default.fileExists(atPath: owner) else { return .gone }
        let read = Gallery.readSidecarChecked(URL(fileURLWithPath: owner, isDirectory: true))
        if read.unreadable { return .ambiguous }
        return read.sidecar.flatMap(Gallery.id(in:)) == id ? .alive : .gone
    }

    @ObservationIgnored var ownerCheck: (String, String) -> OwnerCheck = CredentialStore.checkOwner

    static let ambiguousOwner = "This gallery has the same id as another gallery folder on a drive that isn't connected (or whose gallery.json can't be read now), so LightTable can't tell which of the two its PINs and links belong to. They were not saved and it can't be published until that drive is connected, or it is re-pointed."

    /// The key for this id and folder, and why its PINs and links must not be written now (nil when they may).
    /// - The id entry is owned by one folder (`Secrets.owner`), never by whichever is listed first: a folder with the
    ///   same id that is not the owner (a copy) keeps its own path-keyed entry. If the owner's folder is gone (the gallery
    ///   moved), the asking folder takes it over; if the owner can't be checked, the asking folder reads its own path
    ///   entry and nothing is written.
    /// - On first use of an id with no entry, the folder's entry under an earlier id (another Mac gave the gallery a new
    ///   one) is copied, else its path-keyed entry. Copy only: the old entries are never changed or removed.
    func resolve(id: String?, folder: URL) -> (key: String, problem: String?) {
        loadIfNeeded()
        let path = key(folder)
        guard let id, !id.isEmpty else { return (path, nil) }
        let idKey = Self.idKey(id), me = Library.pathKey(folder)
        if var entry = all[idKey] {
            guard let owner = entry.owner, owner != me else {
                if entry.owner == nil {
                    entry.owner = me
                    all[idKey] = entry
                    write()
                }
                return (idKey, nil)
            }
            switch ownerCheck(owner, id) {
            case .alive: return (path, nil)
            case .ambiguous: return (path, Self.ambiguousOwner)
            case .gone:
                entry.owner = me
                all[idKey] = entry
                write()
                return (idKey, nil)
            }
        }
        let earlier = all.filter { $0.key.hasPrefix("gallery-id:") && $0.value.owner == me }.sorted { $0.key < $1.key }.first?.value
        if var copy = earlier ?? all[path] {
            copy.owner = me
            all[idKey] = copy
            write()
        }
        return (idKey, nil)
    }

    func key(id: String?, folder: URL) -> String { resolve(id: id, folder: folder).key }

    func key(for gallery: Gallery) -> String { key(id: gallery.galleryID, folder: gallery.folder) }

    /// Re-point: the id entry moves to the new folder when the old one owned it.
    func transferOwner(id: String, from old: URL, to new: URL) {
        loadIfNeeded()
        let idKey = Self.idKey(id)
        guard var entry = all[idKey], entry.owner == nil || entry.owner == Library.pathKey(old) else { return }
        entry.owner = Library.pathKey(new)
        all[idKey] = entry
        write()
    }

    /// For the tests: what is held under a key, without any copying.
    func held(_ key: String) -> Secrets? {
        loadIfNeeded()
        return all[key]
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let legacy = legacyFile.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Legacy].self, from: $0) }?.mapValues(\.secrets) ?? [:]
        switch keys.read(Self.account) {
        case let .success(json):
            if let json {
                guard let decoded = try? JSONDecoder().decode([String: Secrets].self, from: Data(json.utf8)) else {
                    failure = .unreadable
                    all = legacy
                    return
                }
                all = decoded
            }
            guard !legacy.isEmpty else { return }
            // The Keychain wins for a gallery it already has; the file only fills in the rest.
            all.merge(legacy) { keychain, _ in keychain }
            if write(), case let .success(back?) = keys.read(Self.account),
               (try? JSONDecoder().decode([String: Secrets].self, from: Data(back.utf8))) == all, let legacyFile {
                try? FileManager.default.removeItem(at: legacyFile)
            }
        case let .failure(error):
            failure = .refused(error)
            all = legacy
        }
    }

    @discardableResult
    private func write() -> Bool {
        loadIfNeeded()
        guard failure == nil, let data = try? JSONEncoder().encode(all) else { return false }
        if case let .failure(error) = keys.save(Self.account, String(decoding: data, as: UTF8.self)) {
            failure = .refused(error)
            return false
        }
        return true
    }

    /// Reads the item now, so a problem shows at launch rather than at the first change.
    func check() { loadIfNeeded() }

    func secrets(for folder: URL) -> Secrets { secrets(forKey: key(folder)) }

    func secrets(for gallery: Gallery) -> Secrets { secrets(forKey: key(for: gallery)) }

    func secrets(forKey key: String) -> Secrets {
        loadIfNeeded()
        return all[key] ?? Secrets()
    }

    /// Keeps the gallery's PINs and links, bumping the revision of any that changed, and the master's when the gallery
    /// closes. Writes nothing when none did, since this runs on every sidecar save.
    @discardableResult
    func store(_ gallery: Gallery) -> String? {
        // Alpha 55: a gallery whose gallery.json couldn't be read holds no profiles of its own; storing it would retire
        // every client PIN and link token it really has.
        guard !gallery.sidecarUnreadable else { return nil }
        let resolved = resolve(id: gallery.galleryID, folder: gallery.folder)
        if let problem = resolved.problem { return problem }
        // A gallery published before alpha 13 has no record of its master revision; 1 here is only a first guess, as
        // every publish also raises revisions above those in the server's live config.json (PublishPlan.raise).
        store(master: gallery.master.pin, masterOpen: gallery.master.enabled && gallery.master.open,
              masterPublished: gallery.publishedMasterRev ?? (gallery.state == .draft ? nil : 1),
              profiles: gallery.profiles.map { ($0.id, $0.pin, $0.linkToken) }, forKey: resolved.key,
              owner: resolved.key.hasPrefix("gallery-id:") ? Library.pathKey(gallery.folder) : nil)
        return nil
    }

    /// `masterPublished` is the master revision the gallery was last published with (its sidecar remembers it): a
    /// master entry made new (on another Mac, or after the Keychain item was lost), or one behind it, goes above it, so
    /// it can never match a session from an earlier publish.
    func store(master: String, masterOpen: Bool = false, masterPublished: Int? = nil,
               profiles: [(id: String, pin: String, link: String)], for folder: URL) {
        store(master: master, masterOpen: masterOpen, masterPublished: masterPublished, profiles: profiles, forKey: key(folder))
    }

    func store(master: String, masterOpen: Bool = false, masterPublished: Int? = nil,
               profiles: [(id: String, pin: String, link: String)], forKey key: String, owner: String? = nil) {
        let old = secrets(forKey: key)
        func entry(_ previous: Entry?, retired: Int?, pin: String, link: String) -> Entry {
            guard let previous else { return Entry(pin: pin, link: link, rev: Self.after(retired ?? 0)) }
            if previous.pin == pin, previous.link == link { return previous }
            return Entry(pin: pin, link: link, rev: Self.after(previous.rev), pinHash: previous.pin == pin ? previous.pinHash : nil, open: previous.open)
        }
        // The master always has an entry, PIN or not, so closing the gallery always has a revision to bump. An entry
        // from before alpha 12 (`open` unknown) counts as possibly open: an extra bump only ends sessions.
        var masterEntry = entry(old.master, retired: masterPublished, pin: master, link: "")
        if let previous = old.master, previous.open != false, !masterOpen, masterEntry.rev == previous.rev { masterEntry.rev = Self.after(masterEntry.rev) }
        // Behind what was last published (an older Keychain item restored): an old session could match again.
        if let published = masterPublished, masterEntry.rev < published { masterEntry.rev = Self.after(published) }
        masterEntry.open = masterOpen
        var new = Secrets(master: masterEntry, retired: old.retired, owner: old.owner ?? owner)
        for p in profiles where new.profiles[p.id] == nil {
            new.profiles[p.id] = entry(old.profiles[p.id], retired: old.retired[p.id], pin: p.pin, link: p.link)
        }
        for (id, gone) in old.profiles where new.profiles[id] == nil {
            new.retired[id] = max(new.retired[id] ?? 0, gone.rev)
        }
        guard new != old else { return }
        all[key] = new
        write()
    }

    /// One more than `n`, never overflowing (a hand-edited Keychain item could hold anything).
    static func after(_ n: Int) -> Int { n < Int.max ? n + 1 : n }

    /// Lifts the master's and these profiles' revisions to at least the given ones (PublishPlan.raise, from the
    /// server's live config.json), leaving everything else as it is.
    func raise(master: Int?, profiles: [String: Int], for folder: URL) { raise(master: master, profiles: profiles, forKey: key(folder)) }

    func raise(master: Int?, profiles: [String: Int], forKey key: String) {
        let old = secrets(forKey: key)
        var new = old
        if let master, (new.master?.rev ?? master) < master { new.master?.rev = master }
        for (id, rev) in profiles where (new.profiles[id]?.rev ?? rev) < rev { new.profiles[id]?.rev = rev }
        guard new != old else { return }
        all[key] = new
        write()
    }

    /// The bcrypt hash of a PIN, made once and kept beside it. `profile` nil is the master.
    func pinHash(for folder: URL, profile: String?, hasher: (String) throws -> String) throws -> String? {
        try pinHash(forKey: key(folder), profile: profile, hasher: hasher)
    }

    func pinHash(forKey key: String, profile: String?, hasher: (String) throws -> String) throws -> String? {
        var secrets = secrets(forKey: key)
        guard var entry = profile.map({ secrets.profiles[$0] }) ?? secrets.master, !entry.pin.isEmpty else { return nil }
        if let hash = entry.pinHash { return hash }
        entry.pinHash = try hasher(entry.pin)
        if let profile { secrets.profiles[profile] = entry } else { secrets.master = entry }
        all[key] = secrets
        write()
        return entry.pinHash
    }

    /// Forgets everything this store holds in its Keychain item. Tests only, on their own throwaway service.
    func removeAll() {
        all = [:]
        _ = keys.save(Self.account, "")
    }
}
