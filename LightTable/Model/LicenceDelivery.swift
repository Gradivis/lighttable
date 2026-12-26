//
//  LicenceDelivery.swift
//  LightTable
//
//  LIC4: where a licensed photo went, and the release or consent linked to a licence.
//  Exporting (plain or for print) notes one `publishedWhere` entry, marked `"kind": "delivery"`, on every licence of
//  each photo it made (LIC5: publishing a gallery notes nothing); a photo with no licence is left alone and nothing else
//  in licences.json is rewritten. A licence's release document is a reference (`release.file`), never a copy.
//

import Foundation

extension LicenceFile {
    /// The `kind` of a `publishedWhere` entry LightTable noted itself.
    static let deliveryKind = "delivery"

    /// One photo sent somewhere by an export, with its file.
    struct Delivery: Equatable, Sendable {
        var photo: LicencePhoto
        /// "Export" or "Export for Print" (entries a LIC4 LIVE publish wrote say "Gallery <name>").
        var channel: String
        /// The file made.
        var destination: String
        /// VC1b: the version 2+ exported (its id); nil for version 1, and then nothing is written for it.
        var version: String?
    }

    /// Appends the delivery to every licence of each photo's records: its hash's, its provisional one's and (with no
    /// hash known) any whose recent paths hold it. One entry per record per run. True when anything was added.
    static func deliver(_ deliveries: [Delivery], into photos: inout [String: Any], day: String) throws -> Bool {
        var done = Set<String>()
        var changed = false
        for delivery in deliveries {
            let photo = delivery.photo
            var keys = photo.keys
            if photo.hash == nil {
                keys += photos.compactMap { key, value in
                    ((value as? [String: Any])?["paths"] as? [Any])?.contains { $0 as? String == photo.path } == true ? key : nil
                }.sorted()
            }
            for key in keys where !done.contains(key) {
                guard var entry = photos[key] as? [String: Any], var list = entry["licences"] as? [Any] else { continue }
                done.insert(key)
                var touched = false
                for at in list.indices {
                    guard var licence = list[at] as? [String: Any],
                          licence["publishedWhere"] == nil || licence["publishedWhere"] is [Any] else { continue }
                    var places = licence["publishedWhere"] as? [Any] ?? []
                    var place: [String: Any] = ["id": UUID().uuidString.lowercased(), "kind": deliveryKind, "channel": delivery.channel, "date": day]
                    if !delivery.destination.isEmpty { place["url"] = delivery.destination }
                    if let version = delivery.version, version != VersionFile.mainID { place["version"] = version }
                    places.append(place)
                    licence["publishedWhere"] = places
                    list[at] = licence
                    touched = true
                }
                if touched {
                    entry["licences"] = list
                    photos[key] = entry
                    changed = true
                }
            }
        }
        return changed
    }
}

/// LIC4: the words for deliveries and releases.
enum DeliveryWords {
    static let export = "Export"
    static let exportForPrint = "Export for Print"

    static func line(_ place: Licence.Published) -> String {
        "Delivered: " + [place.channel, place.date].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The newest delivery of the licence, in words, or nil.
    static func newest(_ licence: Licence) -> String? {
        licence.published.last(where: \.delivered).map(line)
    }

    static func release(_ name: String) -> String { "Release: \(name)" }
    static let releaseMissing = "Release not found"
}

/// LIC4: a licence's linked release or consent document.
enum ReleaseLink {
    enum State: Equatable {
        case none
        case found(URL)
        /// Linked, but not where the reference says (the name it had).
        case missing(String)
    }

    /// The folder a reference is relative to: the customer's client folder (a buyer's once it became a client), or nil.
    static func folder(for customer: LicenceCustomer, clients: [Client]) -> URL? {
        let customer = CustomerEntry.aliases(clients: clients)[customer] ?? customer
        guard customer.kind == LicenceCustomer.client else { return nil }
        return clients.first { $0.id == customer.id }?.folder
    }

    /// Relative to `folder` when the file is inside it, so the link follows the folder when it moves; else absolute.
    static func reference(to file: URL, folder: URL?) -> String {
        let path = Library.pathKey(file)
        if let folder {
            let base = Library.pathKey(folder) + "/"
            if path.hasPrefix(base) { return String(path.dropFirst(base.count)) }
        }
        return path
    }

    static func url(_ reference: String, folder: URL?) -> URL? {
        guard !reference.isEmpty else { return nil }
        if reference.hasPrefix("/") { return URL(fileURLWithPath: reference) }
        return folder?.appending(path: reference)
    }

    static func state(of licence: Licence, folder: URL?, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> State {
        guard !licence.releaseFile.isEmpty else { return .none }
        if let url = url(licence.releaseFile, folder: folder), exists(url.path) { return .found(url) }
        return .missing((licence.releaseFile as NSString).lastPathComponent)
    }

    /// The customer's documents that have a file, as release choices.
    static func choices(_ documents: [ClientDocument], folder: URL?) -> [(title: String, url: URL)] {
        guard let folder else { return [] }
        return documents.compactMap { document in DocumentStore.fileURL(document, in: folder).map { (document.title, $0) } }
    }
}

extension Library {
    /// A photoshoot as a delivered file is matched to it.
    struct DeliveryShoot: Sendable {
        var folder: URL
        var originals: URL?
        var finals: URL?
        /// FV2: V1 Finals, for a photoshoot with V2 Finals.
        var v1Finals: URL? = nil
    }

    var deliveryShoots: [DeliveryShoot] {
        photoshoots.map { shoot in
            DeliveryShoot(folder: shoot.folder, originals: originalsFolder(of: shoot),
                          finals: shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true),
                          v1Finals: FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath))
        }
    }

    /// Off the main thread: the photo a delivered file is, as the photo panel knows it (LNK1: by the shared LicenceLink
    /// resolver). An original, a final in a Finals folder or the photoshoot's own subfolders (Stock), by its group's
    /// anchor hash; HE1 a final in Historical Edits by its recorded original's; else its path alone, which licences.json's
    /// recent paths may hold.
    nonisolated static func deliveredPhoto(_ file: URL, shoots: [DeliveryShoot]) -> LicencePhoto {
        deliveredPhotos([file], shoots: shoots)[0]
    }

    /// The same for many files, each photoshoot's resolver read once.
    nonisolated static func deliveredPhotos(_ files: [URL], shoots: [DeliveryShoot]) -> [LicencePhoto] {
        var resolvers: [String: LicenceLink.Resolver] = [:]
        return files.map { file in
            let path = pathKey(file)
            func holds(_ folder: URL?) -> Bool { folder.map { path.hasPrefix(pathKey($0) + "/") } ?? false }
            for shoot in shoots {
                guard let originals = shoot.originals else { continue }
                // HE1: a final moved to Historical Edits is still the same photo, by its original's hash.
                if holds(HistoricalEdits.folder(in: shoot.folder)) {
                    return HistoricalEdits.licencePhoto(file, shootFolder: shoot.folder, workingCopy: originals)
                }
                // FV2: V1 Finals keeps finals.json, V2 Finals its own; the resolver reads both.
                let finals = [shoot.finals, shoot.v1Finals].compactMap { $0 }
                guard holds(originals) || holds(shoot.folder) || finals.contains(where: holds) else { continue }
                let id = pathKey(shoot.folder)
                let resolver = resolvers[id] ?? LicenceLink.Resolver(LicenceLink.Shoot(folder: shoot.folder, workingCopy: originals, finalsFolders: finals))
                resolvers[id] = resolver
                return resolver.group(file).photo
            }
            return LicencePhoto(path: path)
        }
    }

    /// Notes where each file went on its photo's licences (one entry per photo per run). Nil when done or when nothing
    /// was licensed, else one sentence.
    func recordDeliveries(_ files: [(file: URL, destination: String, version: String?)], channel: String,
                          now: Date = .now) async -> String? {
        guard !files.isEmpty, !licences.photos.isEmpty else { return nil }
        let shoots = deliveryShoots
        let contents = licences
        let deliveries = await Task.detached(priority: .utility) {
            // LNK6: a final linked by hand is its original's photo.
            zip(files, Library.deliveredPhotos(files.map(\.file), shoots: shoots)).map { item, photo in
                LicenceFile.Delivery(photo: contents.linked(photo), channel: channel, destination: item.destination, version: item.version)
            }
        }.value
        return await changeLicences(.delivered(deliveries), now: now)
    }

    /// The Export sheet's run, noted as "Export" or "Export for Print".
    /// VC1c: each file's `version` names the version 2+ it was exported as (its id), nil for version 1.
    func recordExport(_ made: [(file: URL, destination: String, version: String?)], forPrint: Bool) async {
        _ = await recordDeliveries(made, channel: forPrint ? DeliveryWords.exportForPrint : DeliveryWords.export)
    }
}
