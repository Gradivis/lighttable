//
//  CustomerLicences.swift
//  LightTable
//
//  CU2: a customer's page lists every photo licensed to it, read from licences.json (nothing is
//  written). A customer is a client or a buyer; a client made from a buyer (`fromBuyer`) is one customer with it.
//

import Foundation
import LightTableKit

/// One photo licensed to a customer, with that customer's licences of it, oldest first.
struct CustomerPhoto: Identifiable, Equatable, Sendable {
    /// Its key in licences.json's `photos`.
    var key: String
    /// Its recent paths, newest first; a provisional record with none has its key's path.
    var paths: [String]
    var licences: [Licence]

    var id: String { key }

    var name: String { (paths.first.map { URL(fileURLWithPath: $0).lastPathComponent }) ?? key }

    /// The newest of its paths found on disk, or nil (then it shows as a placeholder with its name).
    func file(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        paths.first(where: exists).map { URL(fileURLWithPath: $0) }
    }
}

extension LicenceFile.Contents {
    /// Every photo with a licence naming one of `customers`, newest licence first. A provisional record for a path a
    /// hashed record also has is the same photo, as `licences(for:)` reads it.
    func photos(licensedTo customers: Set<LicenceCustomer>) -> [CustomerPhoto] {
        var found: [String: CustomerPhoto] = [:]
        for (key, record) in photos {
            let mine = record.licences.filter { customers.contains($0.customer) }
            guard !mine.isEmpty else { continue }
            var paths = record.paths
            var into = key
            if key.hasPrefix(LicencePhoto.provisionalPrefix) {
                let path = String(key.dropFirst(LicencePhoto.provisionalPrefix.count))
                if paths.isEmpty { paths = [path] }
                if let owner = photos.first(where: { !$0.key.hasPrefix(LicencePhoto.provisionalPrefix) && $0.value.paths.contains(path) })?.key {
                    into = owner
                    paths = photos[owner]?.paths ?? paths
                }
            }
            var photo = found[into] ?? CustomerPhoto(key: into, paths: paths, licences: [])
            photo.licences += mine.filter { licence in !photo.licences.contains { $0.id == licence.id } }
            photo.licences.sort { $0.created < $1.created }
            found[into] = photo
        }
        return found.values.sorted { a, b in
            let (x, y) = (a.licences.last?.created ?? .distantPast, b.licences.last?.created ?? .distantPast)
            return x != y ? x > y : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

/// CU2: the sections of a customer's page under its header, in order.
enum CustomerPageSection: Hashable, Sendable {
    /// A client only named in galleries: the offer of a folder.
    case noFolder
    /// A buyer with no folder: the Make Folder button.
    case makeFolder
    /// The client page block (code, address, PIN), for a client with a folder.
    case clientPage
    case licences
    case documents
    case galleries

    /// Licences only when there are some; Documents only with a folder; Galleries for every client, as before.
    static func order(isClient: Bool, hasFolder: Bool, hasLicences: Bool) -> [CustomerPageSection] {
        var out: [CustomerPageSection] = isClient ? [hasFolder ? .clientPage : .noFolder] : [.makeFolder]
        if hasLicences { out.append(.licences) }
        if isClient {
            if hasFolder { out.append(.documents) }
            out.append(.galleries)
        }
        return out
    }
}

/// CU2: how a customer's Licences section shows its photos (preferences.json `ui.customerLicencesView`). The Presets
/// box's modes, read here as Thumbnails (`visual`) and List (`list`).
typealias CustomerLicencesViewMode = PresetsViewMode

// MARK: LIC3: offline thumbnails, click-through, removing a customer

extension CustomerPhoto {
    /// Where its file is now: at one of its paths, on a drive that is not connected, or nowhere LightTable can tell.
    enum Whereabouts: Equatable {
        case file(URL)
        case offline(volume: String)
        case missing
    }

    func whereabouts(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Whereabouts {
        if let file = file(exists: exists) { return .file(file) }
        for path in paths {
            let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
            if parts.count > 2, parts[1] == "Volumes", !exists("/Volumes/\(parts[2])") { return .offline(volume: parts[2]) }
        }
        return .missing
    }

    /// The preview LightTable made of it, as its photoshoot's manifest last listed it, so it shows while the drive is
    /// away. The cache is keyed by a photoshoot and the file's path in its Originals or Finals folder (not by the
    /// original's hash), so it is found by its recorded paths; a relinked photoshoot's earlier Originals count too.
    func cachedPreview(in shoots: [Photoshoot]) -> URL? {
        for path in paths {
            let file = URL(fileURLWithPath: path)
            for shoot in shoots {
                for side in PhotoshootSide.allCases {
                    var folders = [side.stage.folder(of: shoot.record)]
                    if side == .originals { folders += shoot.record.previousOriginals.map(\.path) }
                    for folder in folders where !folder.isEmpty {
                        let base = URL(fileURLWithPath: folder, isDirectory: true)
                        guard Library.pathKey(file).hasPrefix(Library.pathKey(base) + "/") else { continue }
                        if let preview = PreviewCache.offline(side, shoot: shoot).previews[Originals.key(file, in: base)] { return preview }
                    }
                }
            }
        }
        return nil
    }
}

/// FU1: a photo a photoshoot's screen opens at: the side it is on and its key in that side's folder.
struct PhotoReveal: Equatable {
    let shoot: Photoshoot.ID
    let side: PhotoshootSide
    let key: String
}

/// Where a found or licensed photo opens, and (in a photoshoot) the photo to open at.
typealias PhotoPlace = (screen: Screen, scope: PersonaScope, reveal: PhotoReveal?)

enum CustomerPhotoWords {
    static func notConnected(_ volume: String) -> String { "On \(volume), not connected" }
    static let missing = "Not found where it was last seen"
}

extension Library {
    /// Where a licensed photo opens: the photoshoot whose Originals folder holds it, else as a found final does (its
    /// photoshoot, else its gallery).
    func opening(photo url: URL) -> PhotoPlace? {
        for shoot in photoshoots {
            guard let key = Self.key(url, in: shoot.record.photoDumpPath) else { continue }
            return (.photoshoot(shoot.id), scope(of: shoot), PhotoReveal(shoot: shoot.id, side: .originals, key: key))
        }
        return opening(final: url)
    }

    /// FU1: the file's key in a side's folder, as `Originals.key` gives it, or nil when the folder (or none) doesn't
    /// hold it; /private/var and /var are one folder here, as everywhere paths are compared (`pathKey`).
    static func key(_ url: URL, in folder: String) -> String? {
        guard !folder.isEmpty else { return nil }
        let base = pathKey(URL(fileURLWithPath: folder)) + "/", path = pathKey(url)
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    /// FU1: goes where a found or licensed photo opens, and, in a photoshoot, has its screen open at that photo.
    func go(to place: PhotoPlace, with navigator: Navigator) {
        reveal = place.reveal
        navigator.go(place.screen, scope: place.scope)
    }

    /// FU1: the photo this photoshoot's screen should open at, taken once (nil when it is meant for another one).
    func takeReveal(for shoot: Photoshoot.ID) -> PhotoReveal? {
        guard let reveal, reveal.shoot == shoot else { return nil }
        self.reveal = nil
        return reveal
    }

    /// Why a customer kept only in licences.json can't be removed now, or nil.
    func removalRefusal(buyer id: String) -> String? {
        let name = licences.buyer(id)?.name ?? "This customer"
        if personas.paused { return SettingsLocation.paused }
        if licences.problem != nil || !licences.writable { return "licences.json can't be changed just now, so \(name) was kept." }
        let count = licences.uses(ofBuyer: id)
        return count == 0 ? nil : "\(name) is named by \(Self.count(count, "licence")). A customer is removed only once nothing names them."
    }

    /// Why a client's folder can't go to the Trash now, or nil: while a licence (to it, or to the buyer it was made
    /// from) or a gallery of its persona names it.
    func removalRefusal(client: Client) -> String? {
        if personas.paused { return SettingsLocation.paused }
        guard client.folder != nil else { return "\(client.name) has no folder to remove." }
        if licences.problem != nil { return "licences.json can't be read just now, so \(client.name) was kept." }
        let customers = client.licenceCustomers
        let licenced = licences.photos.values.reduce(0) { $0 + $1.licences.filter { customers.contains($0.customer) }.count }
        let own = client.persona.map { personas.scope(of: $0) }
        let named = all.filter { $0.client?.id == client.id && (own == nil || scope(of: $0) == own) }.count
        let by = [licenced > 0 ? Self.count(licenced, "licence") : nil, named > 0 ? Self.count(named, "gallery", "galleries") : nil].compactMap { $0 }
        return by.isEmpty ? nil : "\(client.name) is named by \(by.joined(separator: " and ")). A customer is removed only once nothing names them."
    }

    /// What removing the customer does, for the confirmation.
    func removalConsequence(client: Client) -> String {
        let folder = client.folder?.lastPathComponent ?? ""
        let buyer = client.fromBuyer.flatMap(licences.buyer).map { " \($0.name) stays with the licences, with no folder." } ?? ""
        return "Their folder “\(folder)”, with its client.json and documents, goes to the Trash, where you can put it back.\(buyer)"
    }

    static let buyerRemovalConsequence = "They are taken out of the customers kept with the licences (licences.json). No file is touched."

    /// Moves a client's folder to the Trash (never deleted), unless something names it. Nil when done, else one sentence.
    func remove(client: Client, trash: (URL) throws -> URL? = Library.moveToTrash) -> String? {
        if let refusal = removalRefusal(client: client) { return refusal }
        guard let folder = client.folder else { return nil }
        do { _ = try trash(folder) } catch {
            return "\(client.name)'s folder couldn't be moved to the Trash: \(error.localizedDescription). Nothing was changed."
        }
        // ST1: its records stay on this Mac; the copy no longer has a folder to go to.
        _ = try? RecordStore.current?.setForgotten(folder, on: RecordStore.dayStamp.string(from: .now))
        RecordMirror.current?.forgotten()
        reloadClients()
        return nil
    }

    /// Takes a buyer out of licences.json, unless a licence names it (the store refuses that too). Nil when done.
    func remove(buyer id: String) async -> String? {
        if let refusal = removalRefusal(buyer: id) { return refusal }
        return await changeLicences(.removeBuyer(id: id))
    }

    private static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String { n == 1 ? "a \(one)" : "\(n) \(many ?? one + "s")" }
}
