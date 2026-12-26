//
//  ClientStore.swift
//  LightTable
//
//  A client's record on disk: `<Clients folder>/<client-slug>/client.json` (contract section 4.5), one Finder folder
//  per client inside the Clients folder its persona names. Written by coordinated replace, re-read inside the same
//  write so keys another tool added survive. LightTable creates client folders and writes client.json and
//  documents.json in them; it never moves, renames or deletes a client folder.
//

import Foundation

enum ClientStore {
    static let fileName = "client.json"
    static let version = 1

    static func recordURL(in folder: URL) -> URL { RecordStore.url(fileName, in: folder) }

    /// Every client folder directly inside `clientsFolder` that holds a readable client.json, by name.
    static func load(from clientsFolder: URL) -> [Client] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: clientsFolder, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles])) ?? []
        return entries
            .filter { (try? $0.resourceValues(forKeys: Set(keys)))?.isDirectory == true }
            .compactMap(read)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Alpha 55: the client folders directly inside `clientsFolder` whose client.json is still downloading from iCloud.
    static func downloading(in clientsFolder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: clientsFolder, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles])) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: Set(keys)))?.isDirectory == true && JSONFile.stillDownloading(recordURL(in: $0)) }
    }

    struct ClientDownloading: LocalizedError {
        var errorDescription: String? { "A client's client.json in this Clients folder is still being downloaded from iCloud, so no new client folder was made (it may be this client's). Try again in a moment." }
    }

    static func read(folder: URL) -> Client? {
        var error: NSError?
        var object: [String: Any]?
        FileReads.note(recordURL(in: folder))
        if JSONFile.stillDownloading(recordURL(in: folder)) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: recordURL(in: folder), options: [], error: &error) { url in
            object = JSONFile.read(url)
        }
        guard let object, let name = object["name"] as? String, !name.isEmpty else { return nil }
        var client = Client(id: object["id"] as? String ?? folder.lastPathComponent, name: name,
                            email: object["email"] as? String ?? "", notes: object["notes"] as? String ?? "")
        client.phone = object["phone"] as? String ?? ""
        client.crmSlug = object["crmSlug"] as? String ?? ""
        client.category = CustomerCategory.read(object, default: .client)
        client.fromBuyer = (object["fromBuyer"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        client.rfExcludesFreeSites = CustomerCategory.rfExcludesFreeSites(object)
        client.exportTarget = ExportTarget(json: object[ExportTarget.key])
        client.persona = (object["persona"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        client.created = (object["created"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        client.folder = folder
        return client
    }

    /// The fields LightTable owns, written over `base`; keys it doesn't know are left as they are.
    static func merged(_ client: Client, into base: [String: Any]) -> [String: Any] {
        var out = base
        out["version"] = out["version"] ?? 1
        out["id"] = client.id
        out["name"] = client.name
        for (key, value) in [("email", client.email), ("phone", client.phone), ("notes", client.notes), ("crmSlug", client.crmSlug)] {
            out[key] = value.isEmpty ? nil : value
        }
        out["persona"] = client.persona
        // CU2: written once, when a buyer is given a folder; never taken off.
        if let buyer = client.fromBuyer { out["fromBuyer"] = buyer }
        // CU1: a client.json that never had a category (or the EX1 flag) and still reads as its own is left without one.
        CustomerCategory.write(client.category, into: &out, default: .client)
        CustomerCategory.write(rfExcludesFreeSites: client.rfExcludesFreeSites, into: &out)
        ExportTarget.write(client.exportTarget, into: &out)
        out["created"] = client.created.map { ISO8601DateFormatter().string(from: $0) } ?? out["created"] ?? ISO8601DateFormatter().string(from: .now)
        return out
    }

    /// Writes the client's client.json in its folder, which must exist.
    static func write(_ client: Client) throws {
        guard let folder = client.folder else { throw CocoaError(.fileNoSuchFile) }
        try JSONFile.write(recordURL(in: folder), version: version) { merged(client, into: $0) }
    }

    /// Makes a new folder for the client in `clientsFolder`, named by its slug (-2 and so on when that is taken), and
    /// writes its client.json. Nothing already in the Clients folder is touched. Returns the client with its folder.
    static func create(_ client: Client, in clientsFolder: URL) throws -> Client {
        // Alpha 55: a client whose client.json is still downloading is not listed yet, so a folder made now could be a
        // second one for the same client (`<slug>-2`).
        if !downloading(in: clientsFolder).isEmpty { throw ClientDownloading() }
        try FileManager.default.createDirectory(at: clientsFolder, withIntermediateDirectories: true)
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: clientsFolder.path)) ?? []).map { $0.lowercased() })
        let name = Gallery.uniqueSlug(for: client.id.isEmpty ? client.name : client.id, taken: taken, fallback: "client")
        let folder = clientsFolder.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var made = client
        made.folder = folder
        if made.created == nil { made.created = .now }
        try write(made)
        return made
    }

    /// A client named only in a gallery's sidecar, given a folder of its own: name, email and notes are copied and its
    /// id kept, so the galleries that name it match without any sidecar being rewritten.
    static func adopt(_ client: Client, persona: String?, in clientsFolder: URL) throws -> Client {
        var record = Client(id: client.id, name: client.name, email: client.email, notes: client.notes)
        record.persona = persona
        return try create(record, in: clientsFolder)
    }
}

/// Reading and writing the app's small JSON files in user folders (client.json, documents.json): human-readable,
/// written by coordinated replace (write then rename, never delete then create, as the folders may be in iCloud Drive),
/// and re-read inside the write so keys another tool added since are kept.
///
/// Alpha 47 (docs/DATA-COMPATIBILITY.md): every record has a version. A file without one reads as version 1. A file
/// from a newer LightTable, or with a version this one can't read as a number, is never rewritten; one from an older
/// version is first copied, once, to `<name>.v<old>.bak` beside it, and only then rewritten.
enum JSONFile {
    static func read(_ url: URL) -> [String: Any]? {
        FileReads.note(url)
        // Alpha 54 review A: an evicted file is never read (that would wait for a download), only asked for.
        if stillDownloading(url) { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Alpha 46: a file that is there but can't be read is never rewritten from nothing, which would drop what it holds.
    struct Unreadable: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) can't be read, so it was left as it is" }
    }

    /// Alpha 54: iCloud has evicted the file to a placeholder (`.<name>.icloud`, Optimise Storage), so what it holds is
    /// not on this Mac right now. Never written over: that would replace everything in it with only this change.
    struct StillDownloading: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) is still being downloaded from iCloud, so nothing was changed. Try again in a moment" }
    }

    /// Alpha 47: written by a newer LightTable, so this one may not know what its fields mean.
    struct Newer: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) was written by a newer LightTable, so it was left as it is" }
    }

    /// Alpha 47: its version is not a whole number (a string, say), so nothing says which LightTable it is for.
    struct UnknownVersion: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) has a version this LightTable doesn't know, so it was left as it is" }
    }

    enum Version: Equatable {
        /// No version key: read as version 1, the version every record had before it was written down.
        case missing
        case number(Int)
        case unknown
    }

    static func version(of object: [String: Any], key: String = "version") -> Version {
        guard let value = object[key] else { return .missing }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let int = Int(exactly: number.doubleValue) else { return .unknown }
        return .number(int)
    }

    /// Why a record with these contents must not be rewritten by a LightTable that writes `current`, or nil when it may.
    static func refusal(_ object: [String: Any], name: String, key: String = "version", current: Int) -> Error? {
        switch version(of: object, key: key) {
        case .missing: nil
        case let .number(v): v > current ? Newer(name: name) : nil
        case .unknown: UnknownVersion(name: name)
        }
    }

    /// Missing, empty or only whitespace: nothing would be lost by writing it. Alpha 54: a file iCloud has evicted (its
    /// `.<name>.icloud` placeholder beside it) is not missing.
    static func isBlank(_ url: URL) -> Bool {
        FileReads.note(url)
        if isEvicted(url) { return false }
        guard let data = try? Data(contentsOf: url) else { return !FileManager.default.fileExists(atPath: url.path) }
        return data.allSatisfy { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
    }

    /// The placeholder iCloud leaves in a file's place when Optimise Storage evicts it.
    static func placeholder(of url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
    }

    /// Alpha 54: iCloud has evicted the file, so what it holds is not on this Mac. Review A: since macOS 14 iCloud Drive
    /// is a File Provider volume and an evicted file stays at its own path, dataless (`SF_DATALESS`); the older layout,
    /// the file gone and `.<name>.icloud` beside it, is still recognised. Alpha 55: only when that placeholder is a
    /// regular file, so a stray folder or link of that name never makes a missing file count as evicted for ever.
    static func isEvicted(_ url: URL) -> Bool {
        if datalessProbe.isDataless(url) { return true }
        var info = stat()
        guard lstat(url.path, &info) != 0 else { return false }
        return lstat(placeholder(of: url).path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// The "is this file dataless" question, asked with lstat, which never starts a download. Alpha 55: the tests' stand-in
    /// is scoped to the files a test names, so tests running side by side never see each other's.
    static let datalessProbe = DatalessProbe()

    static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        // SF_DATALESS (sys/stat.h): the file's contents are not on this Mac.
        return lstat(url.path, &info) == 0 && info.st_flags & 0x4000_0000 != 0
    }

    /// Evicted: asks iCloud again to bring it back (every time it is found evicted, cheap and never waiting), makes sure
    /// a background read is waiting for it (`DatalessProbe.wait`), and says so. Readers then show the file as not there
    /// yet (never as empty) and read it once it has come down. Once it is local the path is forgotten, so a second
    /// eviction is handled as the first.
    static func stillDownloading(_ url: URL) -> Bool {
        guard isEvicted(url) else {
            datalessProbe.forget(url)
            return false
        }
        datalessProbe.ask(url)
        return true
    }

    /// Sent on the main queue when a file a background read was waiting for has come down from iCloud.
    static let downloaded = Notification.Name("LightTable.JSONFile.downloaded")

    /// The file's contents for a read-merge-write: empty when it is missing, empty or only whitespace, else it must read
    /// as a JSON object. Alpha 54: evicted by iCloud is refused (and its download asked for), never merged into empty.
    static func readForMerge(_ url: URL) throws -> [String: Any] {
        if let object = read(url) { return object }
        if stillDownloading(url) { throw StillDownloading(name: url.lastPathComponent) }
        guard isBlank(url) else { throw Unreadable(name: url.lastPathComponent) }
        return [:]
    }

    /// The copy kept before a record of an older version is rewritten: `<name>.v<old>.bak` beside it.
    static func backupURL(_ url: URL, version: Int) -> URL {
        url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).v\(version).bak")
    }

    /// Read-merge-write by coordinated, atomic replace. `change` gets what is on disk and returns the whole record;
    /// `versionKey` is then set to `version`. Refuses (throws, writes nothing) a file that can't be read, is from a newer
    /// LightTable or has a version it doesn't know; keeps a copy of one from an older version first.
    /// Thrown by a `change` that has nothing to write: the file is left byte for byte as it is, with no backup made.
    struct Unchanged: Error {}

    /// `firstEditBackup`: where an untouched copy of the file goes before its first write here, once, never replaced.
    static func write(_ url: URL, versionKey: String = "version", version current: Int, firstEditBackup: URL? = nil,
                      change: ([String: Any]) throws -> [String: Any]) throws {
        // Alpha 55: refused before the coordinated write is asked for, since whether a `.forReplacing` write of a
        // dataless file waits for its download is not known.
        if stillDownloading(url) { throw StillDownloading(name: url.lastPathComponent) }
        var error: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
            do {
                let old = try readForMerge(url)
                if let refusal = refusal(old, name: url.lastPathComponent, key: versionKey, current: current) { throw refusal }
                // Review fix: a file with no version is version 1, and is kept as such before its first versioned write.
                let found: Int? = switch version(of: old, key: versionKey) {
                case .missing: 1
                case let .number(v): v
                case .unknown: nil
                }
                // Before any backup, so a change with nothing to write (`Unchanged`) leaves no file behind either.
                var out = try change(old)
                var versionBackup = false
                if !old.isEmpty, let v = found, v < current || version(of: old, key: versionKey) == .missing {
                    let backup = backupURL(url, version: v)
                    if !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.copyItem(at: url, to: backup) }
                    versionBackup = true
                }
                // One untouched copy only: a version backup already is one, whenever it was made (another session's too).
                let anyVersionBackup = (1...max(1, current)).contains { FileManager.default.fileExists(atPath: backupURL(url, version: $0).path) }
                if !old.isEmpty, !versionBackup, !anyVersionBackup, let firstEditBackup, !FileManager.default.fileExists(atPath: firstEditBackup.path) {
                    try FileManager.default.copyItem(at: url, to: firstEditBackup)
                }
                out[versionKey] = current
                let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                try (data + Data("\n".utf8)).write(to: url, options: .atomic)
            } catch {
                failure = error
            }
        }
        if let failure = error ?? failure { throw failure }
        // ST1c: a record in LightTable's store (or a central one) is copied to iCloud Drive shortly after.
        RecordMirror.enqueue(url)
    }

    /// Alpha 47: the app's own Codable stores (personas.json, places.json). Writes `value` through `write`, keeping
    /// what this version doesn't know: whatever in the file a read and re-write through `T` would drop, at every
    /// level, matched in lists by `id` (else by position). A file `T` can't read is never rewritten.
    static func write<T: Codable>(_ value: T, to url: URL, version current: Int) throws {
        try write(url, version: current) { old in
            let new = try object(JSONEncoder().encode(value))
            guard !old.isEmpty else { return new }
            let oldData = try JSONSerialization.data(withJSONObject: old)
            guard let decoded = try? JSONDecoder().decode(T.self, from: oldData) else { throw Unreadable(name: url.lastPathComponent) }
            return keepingUnknown(new, old: old, known: try object(JSONEncoder().encode(decoded))) as? [String: Any] ?? new
        }
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.coderInvalidValue) }
        return object
    }

    /// `new`, with whatever of `old` that `known` (old read and written again by this version) lacks put back in place.
    static func keepingUnknown(_ new: Any, old: Any?, known: Any?) -> Any {
        if var out = new as? [String: Any], let old = old as? [String: Any] {
            let known = known as? [String: Any] ?? [:]
            for (key, value) in old {
                if let knownValue = known[key] {
                    if let current = out[key] { out[key] = keepingUnknown(current, old: value, known: knownValue) }
                } else if out[key] == nil {
                    out[key] = value
                }
            }
            return out
        }
        if let new = new as? [Any], let old = old as? [Any] {
            let known = known as? [Any] ?? []
            func id(_ value: Any) -> String? { (value as? [String: Any])?["id"] as? String }
            return new.enumerated().map { at, element -> Any in
                let match = id(element).flatMap { key in old.firstIndex { id($0) == key } }
                    ?? (id(element) == nil && at < old.count && id(old[at]) == nil ? at : nil)
                guard let match else { return element }
                return keepingUnknown(element, old: old[match], known: match < known.count ? known[match] : nil)
            }
        }
        return new
    }

    /// Alpha 47: a list of entries rewritten over the old one, each keeping the keys this version doesn't know from the
    /// old entry with the same `key` value (photoshoot.json's backups by destination, galleries by folder).
    static func mergeEntries(_ new: [[String: Any]], over old: Any?, by key: String) -> [[String: Any]] {
        let old = (old as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        return new.map { entry in
            guard let value = entry[key] as? String, let match = old.first(where: { $0[key] as? String == value }) else { return entry }
            return match.merging(entry) { $1 }
        }
    }

    /// Alpha 47: whether a Codable store may be written over: missing or blank, or a JSON object of a version this
    /// LightTable knows. A store that may not is loaded as well as it can be and never saved.
    static func storeWritable(_ url: URL, current: Int) -> Bool {
        if isBlank(url) { return true }
        guard let object = read(url) else { return false }
        return refusal(object, name: url.lastPathComponent, current: current) == nil
    }
}

/// 209-P: a client that has its own folder changes persona by moving that folder into the other persona's Clients
/// folder (its persona is the one of the Clients folder it sits in). Nothing inside the folder is read or changed,
/// and a name already taken at the destination is refused, never replaced.
struct ClientMove: Equatable, Sendable {
    let from: URL
    let to: URL

    /// The sheet's words: the exact move, and that it happens on disk.
    var question: String {
        "From: \(from.path)\nTo: \(to.path)\n\nThe folder moves on disk, with everything in it. Nothing inside it is changed."
    }

    /// The move of `folder` into `clientsFolder`, or why it can't be made.
    static func plan(folder: URL, into clientsFolder: URL?, fm: FileManager = .default) -> (move: ClientMove?, refusal: String?) {
        guard let clientsFolder else { return (nil, "That persona has no Clients folder yet. Choose one in Settings first.") }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return (nil, "This client's folder can't be found, so nothing was moved.") }
        guard fm.fileExists(atPath: clientsFolder.path, isDirectory: &isDir), isDir.boolValue else { return (nil, "That persona's Clients folder can't be found.") }
        let target = clientsFolder.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
        if target.standardizedFileURL == folder.standardizedFileURL { return (nil, "This client's folder is in that Clients folder already.") }
        if (try? fm.attributesOfItem(atPath: target.path)) != nil {
            return (nil, "That Clients folder already has a folder called \"\(folder.lastPathComponent)\". Nothing was moved.")
        }
        return (ClientMove(from: folder, to: target), nil)
    }

    /// A coordinated move; a name taken meanwhile fails and nothing is replaced. Returns a problem, or nil.
    func perform(fm: FileManager = .default) -> String? {
        var coordinationError: NSError?
        var problem: String?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forMoving, error: &coordinationError) { source, target in
            do { try fm.moveItem(at: source, to: target) } catch { problem = error.localizedDescription }
        }
        return coordinationError?.localizedDescription ?? problem
    }
}
