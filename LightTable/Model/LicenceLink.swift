//
//  LicenceLink.swift
//  LightTable
//
//  LNK1: the files of one photo, linked. An original, its camera JPEG and every final
//  made from it (in Finals, V1 Finals, V2 Finals and the photoshoot's own subfolders such as Stock, crops too) are one
//  group, and the group's licences are those of its ANCHOR: the original's sha256 in originals.json, the RAW's for a
//  RAW+JPEG pair. Nothing is stored about the group: it is worked out when read. The keys older records may sit under
//  (the camera JPEG's own hash, each member's provisional `path:` key) are the anchor's `alsoKeys`, read with it.
//  A final matching no original, or more than one, is unlinked: it can still be licensed, keyed by the final itself.
//  One resolver for the photo panels, Artemis and the delivery log, so they can't disagree. Nothing is hashed here.
//

import CryptoKit
import Foundation

enum LicenceLink {
    enum State: String, Equatable, Sendable {
        case linked
        /// A final that matches no original.
        case unlinked
        /// A final that matches more than one original, so none was chosen.
        case ambiguous
    }

    /// A photoshoot as its links are found: its folder, its RAW Workbench and its Finals folders (current first).
    struct Shoot: Sendable {
        var folder: URL
        var workingCopy: URL?
        var finalsFolders: [URL]
    }

    struct Group: Equatable, Sendable {
        /// The anchor's key (with `alsoKeys`) for licences.json; the file asked for as its path.
        var photo: LicencePhoto
        var state: State
        /// The anchor original (the RAW of a RAW+JPEG pair) and its originals.json key; nil when unlinked.
        var original: URL?
        var originalKey: String?
        /// Every file of the group: originals first, then finals, each sorted by path.
        var members: [URL]
        /// Why unlinked or ambiguous, in one sentence; nil when linked.
        var reason: String?
        /// How many of `members` are originals (they come first).
        var originalCount = 0

        var isLinked: Bool { state == .linked }
    }

    /// One photoshoot's originals, finals and records, read once off the main thread, then asked per file.
    struct Resolver {
        let shoot: Shoot
        let workingCopy: URL?
        let index: [String: OriginalEntry]
        /// Each original's originals.json key, by its path key.
        private let keyOf: [String: String]
        let originals: [URL]
        private let match: (String) -> URL?
        let finals: [URL]
        private let records: [String: [String: FinalRecord]]
        private let finalsFolders: [String]
        /// Originals by folder and stem, in any case: a RAW and its camera JPEG are one photo.
        private let pairs: [String: [URL]]

        /// Off the main thread. `index` when the caller has originals.json already; else it is read.
        init(_ shoot: Shoot, index known: [String: OriginalEntry]? = nil) {
            self.shoot = shoot
            workingCopy = shoot.workingCopy
            let index = known.flatMap { $0.isEmpty ? nil : $0 } ?? OriginalsIndex.read(in: shoot.folder)
            self.index = index
            guard let workingCopy = shoot.workingCopy else {
                (keyOf, originals, match, finals, records, finalsFolders, pairs) = ([:], [], { _ in nil }, [], [:], [], [:])
                return
            }
            // Keyed by originals.json's own paths, so an original that is not on disk now (an offline drive) keeps its folder.
            var byKey: [String: URL] = [:]
            for entry in index.values { byKey[entry.path] = workingCopy.appending(path: entry.path) }
            for file in Originals.list(workingCopy.path).files where byKey[Originals.key(file, in: workingCopy)] == nil {
                byKey[Originals.key(file, in: workingCopy)] = file
            }
            keyOf = Dictionary(byKey.map { (Library.pathKey($0.value), $0.key) }, uniquingKeysWith: { a, _ in a })
            originals = Array(byKey.values)
            pairs = Dictionary(grouping: originals, by: Self.pairKey).mapValues { $0.sorted { Library.pathKey($0) < Library.pathKey($1) } }
            match = FinalsSync.matcher(originals: originals, workingCopy: workingCopy)
            finalsFolders = shoot.finalsFolders.map { Library.pathKey($0) }
            records = Dictionary(shoot.finalsFolders.map { (Library.pathKey($0), FinalsRecord.read(in: shoot.folder, finals: $0).records) },
                                 uniquingKeysWith: { a, _ in a })
            finals = FinalOriginal.listedFinals(folder: shoot.folder, finalsFolders: shoot.finalsFolders, workingCopy: workingCopy)
        }

        func isOriginal(_ file: URL) -> Bool {
            guard let workingCopy else { return false }
            return Library.pathKey(file).hasPrefix(Library.pathKey(workingCopy) + "/")
        }

        private static func pairKey(_ url: URL) -> String {
            Library.pathKey(url.deletingLastPathComponent()) + "/" + url.deletingPathExtension().lastPathComponent.lowercased()
        }

        /// The original a final was made from: finals.json's record in its Finals folder, else by name (never guessed).
        /// `captureTime`: Alpha 61's tie-break by capture time, which reads the files; left out when listing members.
        func original(ofFinal final: URL, captureTime: Bool = true) -> URL? {
            guard let workingCopy else { return nil }
            let parent = Library.pathKey(final.deletingLastPathComponent())
            if finalsFolders.contains(parent), let record = records[parent]?[final.lastPathComponent] {
                return workingCopy.appending(path: record.original)
            }
            if let found = match(final.lastPathComponent) { return found }
            guard captureTime else { return nil }
            // Alpha 61: a capture time to the second may settle two same-named originals in two day folders.
            return FinalsSync.matcher(originals: originals, workingCopy: workingCopy, finalsFolder: final.deletingLastPathComponent())(final.lastPathComponent)
        }

        /// The anchor of an original: the RAW of its pair (a RAW and a non-RAW of one stem in one folder), else itself.
        func anchor(of original: URL) -> URL {
            pair(of: original).first { LightCraft.isRaw($0) } ?? original
        }

        /// The original and the others of its stem in its folder (a RAW and its camera JPEG).
        func pair(of original: URL) -> [URL] {
            let same = pairs[Self.pairKey(original)] ?? []
            let out = same.contains { Library.pathKey($0) == Library.pathKey(original) } ? same : [original] + same
            return out.sorted { Library.pathKey($0) < Library.pathKey($1) }
        }

        func key(of original: URL) -> String {
            keyOf[Library.pathKey(original)] ?? workingCopy.map { Originals.key(original, in: $0) } ?? original.lastPathComponent
        }

        func hash(of original: URL) -> String? {
            guard let hash = index[key(of: original)]?.sha256, !hash.isEmpty else { return nil }
            return hash
        }

        /// The group `file` (an original in the RAW Workbench, or a final) belongs to.
        func group(_ file: URL) -> Group {
            let path = Library.pathKey(file)
            let original = isOriginal(file) ? file : original(ofFinal: file)
            guard let original else {
                let (state, reason) = unmatched(file)
                return Group(photo: LicencePhoto(path: path), state: state, members: [file], reason: reason)
            }
            let anchor = anchor(of: original)
            let anchorPath = Library.pathKey(anchor)
            let twins = pair(of: anchor)
            let made = finals.filter { final in self.original(ofFinal: final, captureTime: Library.pathKey(final) == path).map { Library.pathKey(self.anchor(of: $0)) == anchorPath } ?? false }
            let members = twins + made.sorted { Library.pathKey($0) < Library.pathKey($1) }
            let anchorHash = hash(of: anchor)
            var also: [String] = twins.filter { Library.pathKey($0) != anchorPath }.compactMap { hash(of: $0) }
            also += members.map { LicencePhoto.provisionalPrefix + Library.pathKey($0) }
            let photo = LicencePhoto(hash: anchorHash, path: path)
            also = also.filter { $0 != photo.key && $0 != photo.provisionalKey }
            var unique: [String] = []
            for key in also where !unique.contains(key) { unique.append(key) }
            return Group(photo: LicencePhoto(hash: anchorHash, path: path, alsoKeys: unique), state: .linked, original: anchor, originalKey: key(of: anchor),
                         members: members, originalCount: twins.count)
        }

        /// Why the matcher found nothing: no original's name is in the final's (unlinked), or more than one is (ambiguous).
        func unmatched(_ final: URL) -> (State, String) {
            let stem = final.deletingPathExtension().lastPathComponent.lowercased()
            let hits = originals.filter { original in
                let name = original.deletingPathExtension().lastPathComponent.lowercased()
                return name == stem || FinalsSync.tokenStem(in: stem, longestFirst: [name]) != nil
            }
            guard !hits.isEmpty else { return (.unlinked, LicenceLinkWords.noOriginal) }
            let names = hits.prefix(5).map { key(of: $0) }.sorted().joined(separator: ", ")
            return (.ambiguous, LicenceLinkWords.moreThanOne(names))
        }
    }

    /// LNK5: the group's files as Artemis names them: a final by its path in the photoshoot's folder (absolute outside
    /// it), an original by its originals.json key.
    static func names(_ group: Group, in resolver: Resolver) -> [String] {
        let top = Library.pathKey(resolver.shoot.folder) + "/"
        return group.members.map { member in
            if resolver.isOriginal(member) { return resolver.key(of: member) }
            let path = Library.pathKey(member)
            return path.hasPrefix(top) ? String(path.dropFirst(top.count)) : path
        }
    }

    /// LNK2: the files of the photo's group, from its path and its members' `path:` keys (no folder is read).
    static func members(of photo: LicencePhoto) -> [String] {
        [photo.path] + photo.alsoKeys.filter { $0.hasPrefix(LicencePhoto.provisionalPrefix) }.map { String($0.dropFirst(LicencePhoto.provisionalPrefix.count)) }
    }

    /// LNK2, EX1: the channel records of every final of the photo's group in the current Finals folder (picks.json keeps
    /// them per final, keyed by its path in that folder).
    static func channels(of photo: LicencePhoto, records: [String: [ChannelRecord]], finalsFolder: URL?) -> [ChannelRecord] {
        guard let finalsFolder else { return [] }
        let top = Library.pathKey(finalsFolder) + "/"
        return members(of: photo).filter { $0.hasPrefix(top) }.flatMap { records[String($0.dropFirst(top.count))] ?? [] }
    }

    /// Off the main thread: the group of one file of the photoshoot.
    static func group(_ file: URL, in shoot: Shoot, index: [String: OriginalEntry]? = nil) -> Group {
        Resolver(shoot, index: index).group(file)
    }
}

/// LNK4: what the photoshoot's panels need to show a photo's links: the photoshoot, as LicenceLink reads it.
struct LicenceLinks: Sendable {
    var shoot: LicenceLink.Shoot
    /// The photoshoot's id, recorded in `grantedOn`.
    var photoshoot: String
    /// originals.json when the screen has it already; else it is read.
    var index: [String: OriginalEntry] = [:]

    /// Off the main thread.
    func group(_ file: URL) -> LicenceLink.Group { LicenceLink.group(file, in: shoot, index: index) }

    /// Off the main thread: the file a new licence is granted on, a final hashed.
    func grantedOn(_ file: URL) -> GrantedOn? { GrantedOn.of(file, photoshoot: photoshoot, in: shoot, hash: true) }

    /// Off the main thread: whether each licence's file is still as it was granted on, by its size (never hashed).
    func now(_ licences: [Licence]) -> [String: GrantedOn.Now] {
        licences.reduce(into: [:]) { out, licence in
            if let now = licence.grantedOn?.now(photoshoot: photoshoot, in: shoot) { out[licence.id] = now }
        }
    }
}

extension GrantedOn {
    /// LNK4: the file granted on, as it is now.
    enum Now: Equatable, Sendable {
        case same
        /// There, but not the size it was: exported again since.
        case reexported
        /// Not at that path any more.
        case renamed
    }

    /// Nil for a licence granted in another photoshoot (its file is not looked for).
    func now(photoshoot id: String, in shoot: LicenceLink.Shoot) -> Now? {
        guard photoshoot == id else { return nil }
        let file: URL
        if side == Self.original {
            guard let bench = shoot.workingCopy else { return nil }
            file = bench.appending(path: path)
        } else {
            file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : shoot.folder.appending(path: path)
        }
        guard let found = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber else { return .renamed }
        if let size, size != found.int64Value { return .reexported }
        return .same
    }
}

/// LNK1, LNK4: the words for linked files.
enum LicenceLinkWords {
    static let noOriginal = "No original in the photoshoot matches its name."
    static func moreThanOne(_ names: String) -> String { "More than one original matches its name (\(names)), so none was chosen." }

    static let unlinked = "Unlinked final"
    static let unlinkedHelp = "No original was found for this final, so its licences are its own and cover only this file. Link it to its original to share the original's licences."
    static let linkToOriginal = "Link to Original\u{2026}"
    static let linkToOriginalHelp = "Choose the original this final was made from, so its licences cover the original and every file made from it"
    static let linkPanelMessage = "Choose the original this final was made from. Its licences then cover the original, its camera JPEG and every final made from it."
    static let notAnOriginal = "That file is not in this photoshoot's RAW Workbench, so nothing was linked."
    static let noHash = "That original has no content hash yet (not in originals.json), so nothing was linked."
    static let linkedByHand = "Linked to its original by hand"
    static let linkedByHandHelp = "This final matches no original by name; it was linked to one with Link to Original, so it shares that original's licences."
    static let reexported = "(re-exported since)"
    static let renamed = "(renamed)"

    /// "Covers DSCF0001.RAF, DSCF0001.JPG and 4 finals"; nil for a group of one file.
    static func covers(_ group: LicenceLink.Group) -> String? {
        guard group.members.count > 1 else { return nil }
        let names = group.members.prefix(group.originalCount).map(\.lastPathComponent)
        let finals = group.members.count - min(group.originalCount, group.members.count)
        let tail = finals == 0 ? [] : [finals == 1 ? "1 final" : "\(finals) finals"]
        let parts = names + tail
        return "Covers " + (parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1])
    }

    /// Every file of the group, one a line, for the Covers line's tooltip.
    static func coversHelp(_ group: LicenceLink.Group, shoot: LicenceLink.Shoot) -> String {
        let top = Library.pathKey(shoot.folder) + "/"
        return group.members.map { member in
            let path = Library.pathKey(member)
            return path.hasPrefix(top) ? String(path.dropFirst(top.count)) : member.lastPathComponent
        }.joined(separator: "\n")
    }

    /// "on Stock/x.png (re-exported since)".
    static func grantedOn(_ granted: GrantedOn, now: GrantedOn.Now?) -> String {
        let note: String? = switch now {
        case .reexported: reexported
        case .renamed: renamed
        case .same, nil: nil
        }
        return (["on \(granted.path)"] + [note].compactMap { $0 }).joined(separator: " ")
    }
}

/// LNK3: the file a licence was granted on, recorded once with it (`grantedOn` in licences.json, additive). A final is
/// hashed once, at the grant, off the main thread, never on view; an original's hash is originals.json's.
struct GrantedOn: Equatable, Sendable {
    static let final = "final"
    static let original = "original"
    static let key = "grantedOn"

    /// The photoshoot's id.
    var photoshoot: String
    /// `final` or `original`; another value is kept as read.
    var side: String
    /// A final's path relative to the photoshoot's folder (`V1 Finals/x.jpg`, `Stock/x.png`), absolute when outside
    /// it; an original's key in originals.json.
    var path: String
    /// `V1` or `V2` for a final in V1 Finals or V2 Finals; nil otherwise.
    var round: String?
    var size: Int64?
    /// A final's sha256 at the grant; nil for an original, and until the final is hashed.
    var sha256: String?

    var isFinal: Bool { side == Self.final }

    /// The record for `file` in the photoshoot, hashed or not (`hash`); nil for a final that can't be read (an original
    /// that is offline is recorded without its size: originals.json has its hash).
    static func of(_ file: URL, photoshoot: String, in shoot: LicenceLink.Shoot, hash: Bool) -> GrantedOn? {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber
        let path = Library.pathKey(file)
        if let bench = shoot.workingCopy, path.hasPrefix(Library.pathKey(bench) + "/") {
            return GrantedOn(photoshoot: photoshoot, side: original, path: Originals.key(file, in: bench), size: size?.int64Value)
        }
        guard let size else { return nil }
        let top = Library.pathKey(shoot.folder) + "/"
        let parent = file.deletingLastPathComponent().lastPathComponent
        let round: String? = parent.caseInsensitiveCompare(FinalsVersions.v1) == .orderedSame ? "V1"
            : parent.caseInsensitiveCompare(FinalsVersions.v2) == .orderedSame ? "V2" : nil
        var out = GrantedOn(photoshoot: photoshoot, side: final, path: path.hasPrefix(top) ? String(path.dropFirst(top.count)) : path,
                            round: round, size: size.int64Value)
        if hash { out.sha256 = sha256(of: file) }
        return out
    }

    /// Off the main thread: the file's sha256, read in pieces; nil when it can't be read.
    static func sha256(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let piece: Data?
            do { piece = try autoreleasepool { try handle.read(upToCount: 4 << 20) } } catch { return nil }
            guard let piece, !piece.isEmpty else { break }
            hasher.update(data: piece)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    init(photoshoot: String, side: String, path: String, round: String? = nil, size: Int64? = nil, sha256: String? = nil) {
        (self.photoshoot, self.side, self.path, self.round, self.size, self.sha256) = (photoshoot, side, path, round, size, sha256)
    }

    init?(json: Any?) {
        guard let o = json as? [String: Any], let photoshoot = o["photoshoot"] as? String, let path = o["path"] as? String else { return nil }
        self.init(photoshoot: photoshoot, side: o["side"] as? String ?? "", path: path, round: o["round"] as? String,
                  size: (o["size"] as? NSNumber)?.int64Value, sha256: o["sha256"] as? String)
    }

    var json: [String: Any] {
        var out: [String: Any] = ["photoshoot": photoshoot, "side": side, "path": path]
        out["round"] = round
        out["size"] = size.map { NSNumber(value: $0) }
        out["sha256"] = sha256
        return out
    }
}
