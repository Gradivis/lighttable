//
//  Licences.swift
//  LightTable
//
//  LIC1a: one central licences.json beside personas.json (so it follows the settings to
//  iCloud Drive, like archive.json) records, per photo and per customer, which licences were granted, whether they were
//  paid and where the photo was published. A photo is known by its original's content hash (originals.json's sha256),
//  so renaming or moving it, or exporting its final again, keeps its licences; until that hash is known it has a
//  provisional record keyed by its path, moved under the hash once the hash is known. Customers are referenced, never
//  copied: a client by its client.json id, a shop or channel buyer by its id in `buyers`. Nothing here is written into
//  a photoshoot, a gallery.json or picks.json.
//

import Foundation

/// Who a licence is granted to: a client (client.json's id) or a buyer (an id in licences.json's `buyers`).
struct LicenceCustomer: Hashable, Sendable {
    static let client = "client"
    static let buyer = "buyer"

    /// `client` or `buyer`; another tool's kind is kept as it was read.
    var kind: String
    var id: String
}

/// CU1: what kind of customer a client or buyer is. Stored as `category` in client.json and on
/// licences.json's buyers; never inferred from a name.
enum CustomerCategory: String, CaseIterable, Identifiable, Sendable {
    case client
    case buyer
    case agency
    case exclusiveAgency = "exclusive-agency"
    case freeSite = "free-site"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .client: "Client"
        case .buyer: "Buyer"
        case .agency: "Agency"
        case .exclusiveAgency: "Exclusive agency"
        case .freeSite: "Free site"
        }
    }

    /// The categories a customer without a folder (a buyer in licences.json) is offered when it is made.
    static let withoutFolder: [CustomerCategory] = [.buyer, .agency, .exclusiveAgency, .freeSite]

    /// The EX1 `exclusiveAgency` flag decides exclusivity, so an older build that switched it off is believed: a stored
    /// `exclusive-agency` without the flag reads as Agency. With the flag, always Exclusive agency. Absent or unknown:
    /// the record's default.
    static func read(_ object: [String: Any]?, default fallback: CustomerCategory) -> CustomerCategory {
        if WebshopJSON.bool(object?["exclusiveAgency"]) == true { return .exclusiveAgency }
        let stored = (object?["category"] as? String).flatMap(CustomerCategory.init(rawValue:))
        if stored == .exclusiveAgency { return .agency }
        return stored ?? fallback
    }

    /// Writes `category` over `object`: left as it is (another build's unknown value too) when it already reads as this
    /// category; else written, or taken off for the default. The EX1 flag always follows, so older builds read
    /// exclusivity correctly.
    static func write(_ category: CustomerCategory, into object: inout [String: Any], default fallback: CustomerCategory) {
        if read(object, default: fallback) != category {
            object["category"] = category == fallback ? nil : category.rawValue
        }
        object["exclusiveAgency"] = category == .exclusiveAgency ? true : nil
    }

    /// AG1: the additive `rfExcludesFreeSites` key, on a licences.json buyer or a client.json; written only when on.
    static let rfExcludesFreeSitesKey = "rfExcludesFreeSites"

    static func rfExcludesFreeSites(_ object: [String: Any]?) -> Bool { WebshopJSON.bool(object?[rfExcludesFreeSitesKey]) == true }

    static func write(rfExcludesFreeSites on: Bool, into object: inout [String: Any]) {
        object[rfExcludesFreeSitesKey] = on ? true : nil
    }
}

/// CU1: one customer as the Customers page and the licence sheet list them: a client (with a folder, or only named in
/// galleries) or a buyer from licences.json, with its category.
struct CustomerEntry: Identifiable, Hashable, Sendable {
    var customer: LicenceCustomer
    var name: String
    var category: CustomerCategory
    /// AG1.
    var rfExcludesFreeSites = false

    var id: LicenceCustomer { customer }

    /// Clients and buyers in one list, by name. CU2: a buyer given a folder (`adopted`, by default those `clients` name in
    /// `fromBuyer`) is listed once, as its client.
    static func all(clients: [Client], buyers: [LicenceFile.Buyer], adopted: Set<String>? = nil) -> [CustomerEntry] {
        let adopted = adopted ?? Set(clients.compactMap(\.fromBuyer))
        return (clients.map { CustomerEntry(customer: LicenceCustomer(kind: LicenceCustomer.client, id: $0.id), name: $0.name, category: $0.category,
                                            rfExcludesFreeSites: $0.rfExcludesFreeSites) }
            + buyers.filter { !adopted.contains($0.id) }
                .map { CustomerEntry(customer: LicenceCustomer(kind: LicenceCustomer.buyer, id: $0.id), name: $0.name, category: $0.category,
                                     rfExcludesFreeSites: $0.rfExcludesFreeSites) })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// CU2: each adopted buyer as the client it became, so the two are one party (exclusivity, names).
    static func aliases(clients: [Client]) -> [LicenceCustomer: LicenceCustomer] {
        Dictionary(clients.compactMap { client in
            client.fromBuyer.map { (LicenceCustomer(kind: LicenceCustomer.buyer, id: $0), LicenceCustomer(kind: LicenceCustomer.client, id: client.id)) }
        }, uniquingKeysWith: { first, _ in first })
    }
}

/// FBB1: one customer on the Customers page, once, whichever personas it touches. Display only:
/// no record is merged, moved or rewritten.
struct CustomerListing: Identifiable, Hashable {
    var entry: CustomerEntry
    /// The persona that owns it: its client folder's persona, else the first persona whose galleries name it. Nil for a
    /// buyer, which licences.json keeps for no persona (so it is listed under every persona, as before).
    var primary: PersonaScope?
    /// The other personas whose galleries name it.
    var others: [PersonaScope] = []

    var id: LicenceCustomer { entry.id }
    var isBuyer: Bool { entry.customer.kind != LicenceCustomer.client }

    /// Each scope's customers, in the order given, folded into one listing per customer. `owner` names a client's folder
    /// persona when it has one; a buyer's is the persona it was reassigned to (207-C), else none.
    static func merge(_ perScope: [(scope: PersonaScope, entries: [CustomerEntry])],
                      owner: (LicenceCustomer) -> PersonaScope?) -> [CustomerListing] {
        var order: [LicenceCustomer] = []
        var entries: [LicenceCustomer: CustomerEntry] = [:]
        var touched: [LicenceCustomer: [PersonaScope]] = [:]
        for (scope, list) in perScope {
            for entry in list {
                if entries[entry.id] == nil { order.append(entry.id); entries[entry.id] = entry }
                if entry.customer.kind == LicenceCustomer.client, touched[entry.id, default: []].contains(scope) == false {
                    touched[entry.id, default: []].append(scope)
                }
            }
        }
        return order.compactMap { id in
            guard let entry = entries[id] else { return nil }
            guard id.kind == LicenceCustomer.client else { return CustomerListing(entry: entry, primary: owner(id)) }
            let scopes = touched[id] ?? []
            let primary = owner(id) ?? scopes.first
            return CustomerListing(entry: entry, primary: primary, others: scopes.filter { $0 != primary })
        }
        .sorted { $0.entry.name.localizedStandardCompare($1.entry.name) == .orderedAscending }
    }

    /// Kept under `persona` (nil: all personas) when it touches it; a buyer always is. Then by category and search.
    static func filter(_ list: [CustomerListing], persona: PersonaScope?, category: CustomerCategory?, search: String) -> [CustomerListing] {
        list.filter { item in
            if let persona, !(item.isBuyer && item.primary == nil), item.primary != persona, !item.others.contains(persona) { return false }
            if let category, item.entry.category != category { return false }
            return CustomerSearch.matches(item.entry.name, search)
        }
    }

    /// Records that look like the same party twice: the same name, folded, under different ids. Reported, never merged.
    static func sameNames(_ list: [CustomerListing]) -> [[CustomerListing]] {
        Dictionary(grouping: list) { CustomerSearch.fold($0.entry.name) }.values.filter { $0.count > 1 }
            .map { $0.sorted { $0.entry.customer.id < $1.entry.customer.id } }
    }
}

/// FBB1: finding a customer by name, forgiving case, accents and one slip in a word of four letters or more ("testi"
/// finds Testagency).
enum CustomerSearch {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matches(_ name: String, _ query: String) -> Bool {
        let name = fold(name)
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return fold(query).split(separator: " ").map(String.init).allSatisfy { token in
            name.contains(token) || (token.count >= 4 && words.contains { oneSlip(token, inStartOf: $0) })
        }
    }

    /// The word starts with `token`, give or take one changed, missing or extra letter.
    private static func oneSlip(_ token: String, inStartOf word: String) -> Bool {
        let t = Array(token), w = Array(word)
        for length in [t.count - 1, t.count, t.count + 1] where length > 0 && length <= w.count {
            if distance(t, Array(w[0..<length])) <= 1 { return true }
        }
        return false
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}

extension Client {
    /// CU2: every customer a licence to this client may name: the client, and the buyer it was made from.
    var licenceCustomers: Set<LicenceCustomer> {
        Set([LicenceCustomer(kind: LicenceCustomer.client, id: id)] + (fromBuyer.map { [LicenceCustomer(kind: LicenceCustomer.buyer, id: $0)] } ?? []))
    }
}

/// One licence of one photo to one customer.
struct Licence: Identifiable, Equatable, Sendable {
    struct Published: Identifiable, Equatable, Sendable {
        /// An entry read without an `id` has `index:<n>`, its place in the list, and is written back without one.
        var id = UUID().uuidString.lowercased()
        var channel = ""
        var url = ""
        /// yyyy-MM-dd, or empty.
        var date = ""
        /// LIC4: noted by LightTable when the photo was exported (`"kind": "delivery"`), not typed in; LIC4 also noted
        /// LIVE gallery publishes, which LIC5 stopped.
        var delivered = false
    }

    var id = UUID().uuidString.lowercased()
    var customer: LicenceCustomer
    var type = ""
    /// yyyy-MM-dd, or empty.
    var startDate = ""
    var endDate = ""
    var territory = ""
    /// `exclusive` or `non-exclusive`; another value is kept as it was read.
    var exclusivity = ""
    var fee = ""
    var invoice = ""
    /// `paid` or `unpaid` (empty: not said); another value is kept as it was read.
    var paidStatus = ""
    var paidDate = ""
    var published: [Published] = []
    /// A reference to the release or consent (a link, a document, a path); never a copy of it.
    var release = ""
    /// LIC4: a release or consent document linked to the licence: a path inside the customer's folder (relative,
    /// `documents/<file>`), else an absolute path. Kept apart from `release`, which stays free text.
    var releaseFile = ""
    var note = ""
    /// VC1d: the version the licence covers (its id in versions.json) and that version's name when it was recorded;
    /// empty for a licence that records none, which covers version 1.
    var versionID = ""
    var versionName = ""
    /// LNK3: the file the licence was granted on, recorded once (nil for a licence from before LNK3).
    var grantedOn: GrantedOn?
    var created = Date.now
    var updated: Date?

    /// VC1d: the id of the version covered (version 1's for a licence that records none).
    var coveredVersion: String { versionID.isEmpty ? VersionFile.mainID : versionID }

    var isPaid: Bool { paidStatus == "paid" }

    /// AG1: the type is free text, so "Royalty-free", "royalty free" and "RF" all count.
    var isRoyaltyFree: Bool { ["royaltyfree", "rf"].contains(type.lowercased().filter(\.isLetter)) }

    static let exclusive = "exclusive"
    static let nonExclusive = "non-exclusive"

    /// Its end date has passed (`today` is yyyy-MM-dd; it runs to the end of that day). No end date, or one that can't be
    /// read: it has not ended.
    func hasEnded(today: String) -> Bool { LicenceFile.day(endDate).map { LicenceFile.day($0) < today } ?? false }

    /// LIC-RENEW: a photo's licences of one kind to one customer.
    struct Standing {
        /// The first not ended: granting again updates it.
        var current: Licence?
        /// Those that have ended, the latest to end last: history.
        var ended: [Licence]

        /// The ended licence that a grant dated `date` belongs to: it was running then, or had not started, and no
        /// licence running now had started by then. Such a grant is an old one run again, never a renewal.
        func covering(_ date: String) -> Licence? {
            if let current, current.startDate.isEmpty || current.startDate <= date { return nil }
            return ended.first { !$0.hasEnded(today: date) }
        }
    }

    /// `aliases`: a buyer given a folder is the client it became (CustomerEntry.aliases), one party.
    static func standing(in held: [Licence], customer: LicenceCustomer, type: String, today: String,
                         aliases: [LicenceCustomer: LicenceCustomer] = [:]) -> Standing {
        func party(_ customer: LicenceCustomer) -> LicenceCustomer { aliases[customer] ?? customer }
        let mine = held.filter { party($0.customer) == party(customer) && $0.type.caseInsensitiveCompare(type) == .orderedSame }
        return Standing(current: mine.first { !$0.hasEnded(today: today) }, ended: mine.filter { $0.hasEnded(today: today) }.sorted { $0.endDate < $1.endDate })
    }

    /// LIC-RENEW: the ended licence this new one renews (none while one of its kind runs, or when it starts before that
    /// one ended).
    func renewed(in held: [Licence], today: String, aliases: [LicenceCustomer: LicenceCustomer]) -> Licence? {
        let standing = Self.standing(in: held, customer: customer, type: type, today: today, aliases: aliases)
        guard standing.current == nil, startDate.isEmpty || standing.covering(startDate) == nil else { return nil }
        return standing.ended.last
    }

    /// LIC-RENEW: a renewal carries over the ended licence's exclusivity and territory, never its fee
    /// or end date; what it says itself wins.
    func carrying(from ended: Licence?) -> Licence {
        guard let ended else { return self }
        var out = self
        if out.exclusivity.isEmpty { out.exclusivity = ended.exclusivity }
        if out.territory.isEmpty { out.territory = ended.territory }
        return out
    }
}

/// VC1d: an image's versions as the licence panel reads them, and the one the file on screen shows (an original: its
/// current version; a final: the one it was made from).
struct LicenceVersions: Equatable, Sendable {
    var image: ImageVersions
    var shown: String

    /// Version, and its name, a new licence records: none while the image has only version 1 (written as before VC1d).
    func stamp(_ licence: Licence) -> Licence {
        guard image.hasVersions || shown != VersionFile.mainID else { return licence }
        var out = licence
        out.versionID = shown
        out.versionName = image.name(of: shown) ?? ""
        return out
    }

    /// The covered version's name on the licence's line: its name now, else the one recorded; nil while the image has
    /// only version 1 and the licence names no other.
    func name(of licence: Licence) -> String? {
        guard image.hasVersions || licence.coveredVersion != VersionFile.mainID else { return nil }
        return image.name(of: licence.coveredVersion) ?? LicenceWords.versionName(of: licence)
    }
}

/// The photo a licence is for: its original's content hash when known, and the file's path (for display and recovery).
struct LicencePhoto: Equatable, Sendable {
    static let provisionalPrefix = "path:"

    var hash: String?
    var path: String
    /// LNK1: the other keys its linked files' records may sit under (a camera JPEG's own hash, each file's `path:` key),
    /// read with its own (LicenceLink).
    var alsoKeys: [String] = []

    /// Its key in licences.json's `photos`: the hash, else `path:<path>` (a provisional record).
    var key: String { hash ?? Self.provisionalPrefix + path }
    var provisionalKey: String { Self.provisionalPrefix + path }
    /// LNK2: every key its licences are read from: its own, its provisional one, then `alsoKeys`.
    var keys: [String] {
        var out = [key]
        for other in [provisionalKey] + alsoKeys where !out.contains(other) { out.append(other) }
        return out
    }

    /// Off the main thread: the photo `file` is known by `original` (itself on the originals side; the final's
    /// original, when found, on the finals side), whose sha256 is in originals.json in `shootFolder`, keyed by its path
    /// in `workingCopy`. Nothing is hashed: a file with no recorded hash is provisional.
    static func identify(_ file: URL, original: URL?, workingCopy: URL, shootFolder: URL,
                                     index: [String: OriginalEntry]? = nil) -> LicencePhoto {
        let path = Library.pathKey(file)
        guard let original else { return LicencePhoto(path: path) }
        let key = Originals.key(original, in: workingCopy)
        let hash = (index?[key] ?? OriginalsIndex.read(in: shootFolder)[key])?.sha256
        return LicencePhoto(hash: hash.flatMap { $0.isEmpty ? nil : $0 }, path: path)
    }
}

/// licences.json: `{"version": 1, "photos": {<hash or path:…>: {"paths": [...], "licences": [...]}}, "buyers": {<id>: {...}}}`.
enum LicenceFile {
    static let fileName = "licences.json"
    static let version = 1
    /// How many recent paths a photo keeps.
    static let pathsKept = 5

    struct Photo: Equatable, Sendable {
        var paths: [String] = []
        var licences: [Licence] = []
    }

    struct Buyer: Identifiable, Equatable, Sendable {
        var id = UUID().uuidString.lowercased()
        var name: String
        var email = ""
        /// The shop or channel they came from.
        var source = ""
        var notes = ""
        var created: Date?
        /// CU1: Buyer unless said.
        var category = CustomerCategory.buyer
        /// AG1: a royalty-free licence to this customer can't sit beside a free release.
        var rfExcludesFreeSites = false
        /// EXP1: this customer's export requirements, its export preset.
        var exportTarget: ExportTarget?
        /// 207-C: the persona this customer was reassigned to (`persona` on the buyer); nil keeps it under every persona.
        var persona: String?

        init(id: String = UUID().uuidString.lowercased(), name: String, email: String = "", source: String = "", notes: String = "",
             created: Date? = nil, category: CustomerCategory = .buyer, exclusiveAgency: Bool = false, rfExcludesFreeSites: Bool = false) {
            (self.id, self.name, self.email, self.source, self.notes, self.created) = (id, name, email, source, notes, created)
            self.category = exclusiveAgency ? .exclusiveAgency : category
            self.rfExcludesFreeSites = rfExcludesFreeSites
        }

        /// EX1: an agency that takes photos exclusively; a licence to it holds the photo.
        var exclusiveAgency: Bool { category == .exclusiveAgency }
    }

    struct Contents: Equatable, Sendable {
        var photos: [String: Photo] = [:]
        var buyers: [Buyer] = []
        /// EXP1: the customers whose export requirements were seeded once (`seedExportTarget`).
        var seededExportTargets: [String] = []
        /// Why licences.json can't be read or changed (whatever could be read is here), or nil.
        var problem: String?
        /// False for a newer, unknown-version, unreadable or still-downloading file: shown, never written.
        var writable = true
        /// LNK6: each final linked to an original by hand (its absolute path), and the original's key.
        var linkedKeys: [String: String] = [:]

        /// LNK6: a final with no original of its own, as the original it was linked to by hand (its own `path:` key
        /// still read with it); any other photo as it is.
        func linked(_ photo: LicencePhoto) -> LicencePhoto {
            guard photo.hash == nil, let key = linkedKeys[photo.path] else { return photo }
            return LicencePhoto(hash: key, path: photo.path, alsoKeys: [photo.provisionalKey] + photo.alsoKeys)
        }

        /// The photo's licences: its own record's, a provisional record's for its path not yet moved under the hash, and
        /// (LNK2) those of its linked files' older keys (`alsoKeys`), each licence once.
        func licences(for photo: LicencePhoto) -> [Licence] {
            var out: [Licence] = []
            for key in photo.keys {
                out += (photos[key]?.licences ?? []).filter { licence in !out.contains { $0.id == licence.id } }
            }
            return out
        }

        /// Whether seeing the photo has something to record: a provisional record to move under its hash, or a path
        /// its record does not have first.
        func seenChanges(_ photo: LicencePhoto) -> Bool {
            guard writable, photo.hash != nil else { return false }
            if photos[photo.provisionalKey] != nil { return true }
            guard let record = photos[photo.key] else { return false }
            return record.paths.first != photo.path
        }

        func buyer(_ id: String) -> Buyer? { buyers.first { $0.id == id } }

        /// How many licences name the buyer.
        func uses(ofBuyer id: String) -> Int {
            photos.values.reduce(0) { $0 + $1.licences.filter { $0.customer == LicenceCustomer(kind: LicenceCustomer.buyer, id: id) }.count }
        }
    }

    enum Change: Sendable {
        /// Adds the licence, or replaces the one with its id (keeping the fields this version doesn't know).
        case save(Licence, photo: LicencePhoto)
        case remove(licenceID: String, photo: LicencePhoto)
        /// The photo was shown: its provisional record moves under its hash, and its path is noted first.
        case seen(LicencePhoto)
        case saveBuyer(Buyer)
        /// EX1: adds the buyer (an exclusive agency) once, unless a buyer of that name is there; notes its name in
        /// `seededAgencies` either way, so it is never added again after being removed.
        case seedAgency(Buyer)
        /// EXP1: puts `target` on the buyer `buyerID` (when given and it has none) and notes `name` in
        /// `seededExportTargets`, once, so requirements removed by hand are never seeded again.
        case seedExportTarget(name: String, target: ExportTarget, buyerID: String?)
        /// Refused while a licence names the buyer.
        case removeBuyer(id: String)
        /// LIC4: where each photo went, noted on every licence it has; nothing for a photo with none.
        case delivered([Delivery])
        /// LNK6: an unlinked final linked by hand to an original (`to`, which has a hash): the final's record moves under
        /// the original's (licences merged by id), and the original's record names the final in `linked`.
        case link(LicencePhoto, to: LicencePhoto)
    }

    /// LNK6: the key on a photo record listing the finals linked to it by hand (absolute paths).
    static let linkedKey = "linked"

    /// Another tool's `photos`, `buyers`, a photo or its `licences` in another shape is never replaced.
    struct OtherShape: LocalizedError {
        var errorDescription: String? { "licences.json holds something written by another tool in another shape, so it was left as it is" }
    }

    struct BuyerInUse: LocalizedError {
        let count: Int
        var errorDescription: String? { "that buyer is named by \(count == 1 ? "a licence" : "\(count) licences"), so it was kept" }
    }

    static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// yyyy-MM-dd in the Mac's time zone, for licence terms and paid dates.
    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func day(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)
    }

    static func url(in settings: URL) -> URL { settings.appending(path: fileName) }

    // MARK: Reading

    /// Off the main thread. Missing reads as no licences; a newer one is read as well as this version can and never
    /// written.
    static func read(in settings: URL) -> Contents {
        let url = url(in: settings)
        guard let object = readCoordinated(url) else {
            if JSONFile.stillDownloading(url) { return Contents(problem: LicenceWords.downloading, writable: false) }
            return JSONFile.isBlank(url) ? Contents() : Contents(problem: LicenceWords.unreadable, writable: false)
        }
        var contents = Contents()
        if JSONFile.refusal(object, name: fileName, current: version) != nil {
            contents.writable = false
            contents.problem = LicenceWords.newer
        }
        if let photos = object["photos"] {
            if let photos = photos as? [String: Any] {
                contents.photos = photos.reduce(into: [:]) { out, item in
                    guard let entry = item.value as? [String: Any] else { return }
                    out[item.key] = Photo(paths: (entry["paths"] as? [Any])?.compactMap { $0 as? String } ?? [],
                                          licences: (entry["licences"] as? [Any])?.compactMap { ($0 as? [String: Any]).flatMap(licence) } ?? [])
                }
                for (key, value) in photos where !key.hasPrefix(LicencePhoto.provisionalPrefix) {
                    for case let path as String in (value as? [String: Any])?[linkedKey] as? [Any] ?? [] { contents.linkedKeys[path] = key }
                }
            } else {
                contents.writable = false
                contents.problem = contents.problem ?? LicenceWords.otherShape
            }
        }
        if let buyers = object["buyers"] {
            if let buyers = buyers as? [String: Any] {
                contents.buyers = buyers.compactMap { id, value in (value as? [String: Any]).flatMap { buyer(id: id, $0) } }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } else {
                contents.writable = false
                contents.problem = contents.problem ?? LicenceWords.otherShape
            }
        }
        contents.seededExportTargets = (object[seededExportTargetsKey] as? [Any])?.compactMap { $0 as? String } ?? []
        return contents
    }

    private static func readCoordinated(_ url: URL) -> [String: Any]? {
        var object: [String: Any]?
        var error: NSError?
        if JSONFile.stillDownloading(url) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { object = JSONFile.read($0) }
        return object
    }

    static func licence(_ o: [String: Any]) -> Licence? {
        guard let id = o["id"] as? String, !id.isEmpty, let c = o["customer"] as? [String: Any],
              let kind = c["kind"] as? String, let customerID = c["id"] as? String else { return nil }
        func text(_ key: String, in object: [String: Any]? = nil) -> String { (object ?? o)[key] as? String ?? "" }
        let paid = o["paid"] as? [String: Any]
        var licence = Licence(id: id, customer: LicenceCustomer(kind: kind, id: customerID))
        licence.type = text("type")
        licence.startDate = text("startDate")
        licence.endDate = text("endDate")
        licence.territory = text("territory")
        licence.exclusivity = text("exclusivity")
        licence.fee = text("fee")
        licence.invoice = text("invoice")
        licence.paidStatus = paid.map { text("status", in: $0) } ?? ""
        licence.paidDate = paid.map { text("date", in: $0) } ?? ""
        licence.published = ((o["publishedWhere"] as? [Any]) ?? []).enumerated().compactMap { at, value in
            guard let p = value as? [String: Any] else { return nil }
            return Licence.Published(id: (p["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "index:\(at)",
                                     channel: text("channel", in: p), url: text("url", in: p), date: text("date", in: p),
                                     delivered: p["kind"] as? String == deliveryKind)
        }
        licence.release = (o["release"] as? [String: Any]).map { text("link", in: $0) } ?? ""
        licence.releaseFile = (o["release"] as? [String: Any]).map { text("file", in: $0) } ?? ""
        licence.note = text("note")
        licence.versionID = (o["version"] as? [String: Any]).map { text("id", in: $0) } ?? ""
        licence.versionName = (o["version"] as? [String: Any]).map { text("name", in: $0) } ?? ""
        licence.grantedOn = GrantedOn(json: o[GrantedOn.key])
        licence.created = (o["created"] as? String).flatMap(dates.date) ?? .distantPast
        licence.updated = (o["updated"] as? String).flatMap(dates.date)
        return licence
    }

    static func buyer(id: String, _ o: [String: Any]) -> Buyer? {
        guard let name = o["name"] as? String, !name.isEmpty else { return nil }
        var buyer = Buyer(id: id, name: name, email: o["email"] as? String ?? "", source: o["source"] as? String ?? "",
                          notes: o["notes"] as? String ?? "", created: (o["created"] as? String).flatMap(dates.date),
                          category: CustomerCategory.read(o, default: .buyer), rfExcludesFreeSites: CustomerCategory.rfExcludesFreeSites(o))
        buyer.exportTarget = ExportTarget(json: o[ExportTarget.key])
        buyer.persona = (o["persona"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return buyer
    }

    // MARK: Writing

    /// Applies one change by coordinated, atomic replace; every other photo, licence, buyer and key is kept as it was.
    /// Returns false when there was nothing to write (the file is then left byte for byte).
    /// EX1: `refuse` is asked inside the write, with the photo's licences as the file holds them, before a save; a
    /// reason refuses the save (`WebshopRefused`) and nothing is written.
    @discardableResult
    static func apply(_ change: Change, in settings: URL, now: Date = .now, refuse: (([Licence]) -> String?)? = nil) throws -> Bool {
        switch change {
        case .save, .saveBuyer, .seedAgency, .seedExportTarget, .link: try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        case .remove, .seen, .removeBuyer, .delivered: if JSONFile.isBlank(url(in: settings)) { return false }
        }
        do {
            try JSONFile.write(url(in: settings), version: version) { old in try changed(old, by: change, now: now, refuse: refuse) }
            return true
        } catch is JSONFile.Unchanged {
            return false
        }
    }

    static func changed(_ old: [String: Any], by change: Change, now: Date, refuse: (([Licence]) -> String?)? = nil) throws -> [String: Any] {
        var out = old
        var photos = try map(old["photos"])
        var buyers = try map(old["buyers"])
        switch change {
        case let .save(licence, photo):
            if let refuse {
                let held = try photo.keys.reduce(into: [Licence]()) { out, key in
                    guard photos[key] != nil else { return }
                    for item in try licences(record(photos[key])) {
                        if let read = (item as? [String: Any]).flatMap(Self.licence), !out.contains(where: { $0.id == read.id }) { out.append(read) }
                    }
                }
                if let reason = refuse(held) { throw WebshopRefused(reason: reason) }
            }
            _ = try upgrade(&photos, photo)
            // LNK2: a licence already under one of the group's other keys is changed where it is, never copied.
            var target = photo.key
            for key in photo.keys where key != photo.key && photos[key] != nil {
                if try licences(record(photos[key])).contains(where: { ($0 as? [String: Any])?["id"] as? String == licence.id }) { target = key; break }
            }
            var entry = try record(photos[target])
            if target == photo.key { notePath(&entry, photo.path) }
            var list = try licences(entry)
            var stamped = licence
            if let at = list.firstIndex(where: { ($0 as? [String: Any])?["id"] as? String == licence.id }) {
                // Saved with nothing changed: written as it was, its `updated` too.
                if (list[at] as? [String: Any]).flatMap(Self.licence) != licence { stamped.updated = now }
                list[at] = json(stamped, over: list[at] as? [String: Any] ?? [:])
            } else {
                stamped.created = now
                stamped.updated = nil
                list.append(json(stamped, over: [:]))
            }
            entry["licences"] = list
            photos[target] = entry
        case let .remove(id, photo):
            var removed = false
            for key in photo.keys where !removed {
                guard photos[key] != nil else { continue }
                var entry = try record(photos[key])
                let list = try licences(entry)
                let kept = list.filter { ($0 as? [String: Any])?["id"] as? String != id }
                guard kept.count < list.count else { continue }
                removed = true
                entry["licences"] = kept
                // A record left with nothing but its paths goes; one with keys this version doesn't know stays.
                if kept.isEmpty, Set(entry.keys).isSubset(of: ["paths", "licences"]) { photos[key] = nil } else { photos[key] = entry }
            }
            guard removed else { throw JSONFile.Unchanged() }
        case let .seen(photo):
            guard photo.hash != nil else { throw JSONFile.Unchanged() }
            var changed = try upgrade(&photos, photo)
            if photos[photo.key] != nil {
                var entry = try record(photos[photo.key])
                if (entry["paths"] as? [Any])?.first as? String != photo.path {
                    notePath(&entry, photo.path)
                    photos[photo.key] = entry
                    changed = true
                }
            }
            guard changed else { throw JSONFile.Unchanged() }
        case let .saveBuyer(buyer):
            buyers[buyer.id] = try buyerJSON(buyer, over: buyers[buyer.id], now: now)
        case let .seedAgency(buyer):
            // Once per name: a customer of that name already there, or one removed since it was seeded, is left alone.
            var seeded = out[seededKey] as? [Any] ?? []
            guard out[seededKey] == nil || out[seededKey] is [Any], !seeded.contains(where: { $0 as? String == buyer.name }) else {
                throw JSONFile.Unchanged()
            }
            let taken = buyers.values.contains { (($0 as? [String: Any])?["name"] as? String)?.caseInsensitiveCompare(buyer.name) == .orderedSame }
            if !taken { buyers[buyer.id] = try buyerJSON(buyer, over: buyers[buyer.id], now: now) }
            seeded.append(buyer.name)
            out[seededKey] = seeded
        case let .seedExportTarget(name, target, buyerID):
            var seeded = out[seededExportTargetsKey] as? [Any] ?? []
            guard out[seededExportTargetsKey] == nil || out[seededExportTargetsKey] is [Any], !seeded.contains(where: { $0 as? String == name }) else {
                throw JSONFile.Unchanged()
            }
            if let buyerID, var entry = buyers[buyerID] as? [String: Any], entry[ExportTarget.key] == nil {
                ExportTarget.write(target, into: &entry)
                buyers[buyerID] = entry
            }
            seeded.append(name)
            out[seededExportTargetsKey] = seeded
        case let .removeBuyer(id):
            guard buyers[id] != nil else { throw JSONFile.Unchanged() }
            let named = photos.values.reduce(0) { count, value in
                count + ((value as? [String: Any])?["licences"] as? [Any] ?? []).filter {
                    let customer = ($0 as? [String: Any])?["customer"] as? [String: Any]
                    return customer?["kind"] as? String == LicenceCustomer.buyer && customer?["id"] as? String == id
                }.count
            }
            guard named == 0 else { throw BuyerInUse(count: named) }
            buyers[id] = nil
        case let .delivered(deliveries):
            guard try deliver(deliveries, into: &photos, day: day(now)) else { throw JSONFile.Unchanged() }
        case let .link(from, to):
            guard let target = to.hash, from.hash == nil else { throw JSONFile.Unchanged() }
            if let refuse {
                var held: [Licence] = []
                for key in to.keys where photos[key] != nil {
                    held += try licences(record(photos[key])).compactMap { ($0 as? [String: Any]).flatMap(Self.licence) }.filter { l in !held.contains { $0.id == l.id } }
                }
                if let reason = refuse(held) { throw WebshopRefused(reason: reason) }
            }
            var changed = try merge(&photos, from: from.key, into: target)
            var entry = try record(photos[target])
            var linked = entry[linkedKey] as? [Any] ?? []
            if entry[linkedKey] == nil || entry[linkedKey] is [Any], !linked.contains(where: { $0 as? String == from.path }) {
                linked.append(from.path)
                entry[linkedKey] = linked
                photos[target] = entry
                changed = true
            }
            guard changed else { throw JSONFile.Unchanged() }
        }
        if !photos.isEmpty || old["photos"] != nil { out["photos"] = photos }
        if !buyers.isEmpty || old["buyers"] != nil { out["buyers"] = buyers }
        return out
    }

    /// EX1: the names of the agencies seeded once (`seedAgency`), so one removed by hand is not seeded again.
    static let seededKey = "seededAgencies"
    /// EXP1: the customers whose export requirements were seeded once.
    static let seededExportTargetsKey = "seededExportTargets"

    private static func buyerJSON(_ buyer: Buyer, over old: Any?, now: Date) throws -> [String: Any] {
        var entry = try record(old)
        for (key, value) in [("name", buyer.name), ("email", buyer.email), ("source", buyer.source), ("notes", buyer.notes)] {
            entry[key] = value.isEmpty ? nil : value
        }
        entry["created"] = entry["created"] ?? dates.string(from: buyer.created ?? now)
        CustomerCategory.write(buyer.category, into: &entry, default: .buyer)
        CustomerCategory.write(rfExcludesFreeSites: buyer.rfExcludesFreeSites, into: &entry)
        ExportTarget.write(buyer.exportTarget, into: &entry)
        entry["persona"] = buyer.persona
        return entry
    }

    private static func map(_ value: Any?) throws -> [String: Any] {
        guard let value else { return [:] }
        guard let map = value as? [String: Any] else { throw OtherShape() }
        return map
    }

    private static func record(_ value: Any?) throws -> [String: Any] { try map(value) }

    private static func licences(_ entry: [String: Any]) throws -> [Any] {
        guard let list = entry["licences"] else { return [] }
        guard let list = list as? [Any] else { throw OtherShape() }
        return list
    }

    /// The path first in the record's `paths`, the rest after it, at most `pathsKept`; another tool's `paths` that is
    /// not a list of text is left as it is.
    private static func notePath(_ entry: inout [String: Any], _ path: String) {
        let list = entry["paths"] as? [Any] ?? []
        guard entry["paths"] == nil || (entry["paths"] is [Any] && list.allSatisfy { $0 is String }) else { return }
        let paths = [path] + list.compactMap { $0 as? String }.filter { $0 != path }
        entry["paths"] = Array(paths.prefix(pathsKept))
    }

    /// Moves the provisional record for the photo's path under its hash: its licences not already there are added,
    /// its paths after the hash record's, its other keys kept where the hash record has none. True when it moved.
    private static func upgrade(_ photos: inout [String: Any], _ photo: LicencePhoto) throws -> Bool {
        guard photo.hash != nil else { return false }
        return try merge(&photos, from: photo.provisionalKey, into: photo.key)
    }

    /// The record under `fromKey` moved into the one under `intoKey` (LNK6 reuses it for Link to Original).
    private static func merge(_ photos: inout [String: Any], from fromKey: String, into intoKey: String) throws -> Bool {
        guard fromKey != intoKey, let provisional = photos[fromKey] else { return false }
        let from = try record(provisional)
        var into = try record(photos[intoKey])
        var list = try licences(into)
        let ids = Set(list.compactMap { ($0 as? [String: Any])?["id"] as? String })
        list += try licences(from).filter { item in ((item as? [String: Any])?["id"] as? String).map { !ids.contains($0) } ?? true }
        for (key, value) in from where into[key] == nil { into[key] = value }
        if !list.isEmpty { into["licences"] = list }
        let paths = ((into["paths"] as? [Any] ?? []) + (from["paths"] as? [Any] ?? [])).compactMap { $0 as? String }
        var unique: [String] = []
        for path in paths where !unique.contains(path) { unique.append(path) }
        into["paths"] = Array(unique.prefix(pathsKept))
        photos[intoKey] = into
        photos[fromKey] = nil
        return true
    }

    /// The licence's fields written over `base`; keys this version doesn't know (at every level) are kept. An empty
    /// field is taken off, and an object left empty with it.
    static func json(_ licence: Licence, over base: [String: Any]) -> [String: Any] {
        var out = base
        func set(_ key: String, _ value: String, in object: inout [String: Any]) { object[key] = value.isEmpty ? nil : value }
        out["id"] = licence.id
        var customer = base["customer"] as? [String: Any] ?? [:]
        customer["kind"] = licence.customer.kind
        customer["id"] = licence.customer.id
        out["customer"] = customer
        for (key, value) in [("type", licence.type), ("startDate", licence.startDate), ("endDate", licence.endDate),
                             ("territory", licence.territory), ("exclusivity", licence.exclusivity), ("fee", licence.fee),
                             ("invoice", licence.invoice), ("note", licence.note)] {
            set(key, value, in: &out)
        }
        func nested(_ key: String, _ fill: (inout [String: Any]) -> Void) {
            guard base[key] == nil || base[key] is [String: Any] else { return }
            var object = base[key] as? [String: Any] ?? [:]
            fill(&object)
            out[key] = object.isEmpty ? nil : object
        }
        nested("paid") { set("status", licence.paidStatus, in: &$0); set("date", licence.paidDate, in: &$0) }
        nested("release") { set("link", licence.release, in: &$0); set("file", licence.releaseFile, in: &$0) }
        nested("version") { set("id", licence.versionID, in: &$0); set("name", licence.versionName, in: &$0) }
        if base["publishedWhere"] == nil || base["publishedWhere"] is [Any] {
            let old = base["publishedWhere"] as? [Any] ?? []
            let list: [[String: Any]] = licence.published.map { p in
                var entry: [String: Any]
                if p.id.hasPrefix("index:"), let at = Int(p.id.dropFirst("index:".count)), at < old.count, let o = old[at] as? [String: Any] {
                    entry = o
                } else {
                    entry = (old.first { ($0 as? [String: Any])?["id"] as? String == p.id } as? [String: Any]) ?? ["id": p.id]
                }
                set("channel", p.channel, in: &entry)
                set("url", p.url, in: &entry)
                set("date", p.date, in: &entry)
                return entry
            }
            out["publishedWhere"] = list.isEmpty ? nil : list
        }
        // LNK3: written once, never changed after (an older build keeps it as an unknown key).
        if base[GrantedOn.key] == nil, let granted = licence.grantedOn { out[GrantedOn.key] = granted.json }
        out["created"] = base["created"] ?? dates.string(from: licence.created)
        if let updated = licence.updated { out["updated"] = dates.string(from: updated) }
        return out
    }
}

/// LIC1a: the words for licensing (the panel says only who a photo is licensed to; the rest is in the editor).
enum LicenceWords {
    static let unreadable = "LightTable's licences file (licences.json) can't be read, so licences can't be shown or changed until it can."
    static let downloading = "LightTable's licences file (licences.json) is still being downloaded from iCloud, so licences can't be changed for a moment."
    static let newer = "LightTable's licences file (licences.json) was written by a newer LightTable, so licences are shown and can't be changed here."
    static let otherShape = "LightTable's licences file (licences.json) holds something written by another tool, so licences can't be changed here."
    static let none = "Not licensed"
    static let reading = "Reading\u{2026}"
    static let example = "Not for the example photoshoot."
    static let add = "Add Licence\u{2026}"
    static let exclusiveAgency = "Exclusive agency"
    static let exclusiveAgencyHelp = "An agency that takes photos exclusively: while a licence to it runs, the photo can't be licensed to anyone else or put on any channel."
    static let rfExcludesFreeSites = "Royalty-free placements exclude free sites"
    static let rfExcludesFreeSitesHelp = "A royalty-free licence to this agency can't be added while the photo is released free (a Free site licence or a Pexels record), and the reverse. Rights-managed licences are not affected."
    static let types = ["Editorial", "Commercial", "Royalty-free", "Rights-managed", "Personal use", "Print", "Social media", "Advertising", "Exclusive buyout", "Free/CC License"]
    static let typePickerHelp = "Choose a common licence type"

    /// LIC-RENEW, in Add Licence: what the new licence takes from the ended one it renews; nil when nothing.
    static func renews(_ ended: Licence, as licence: Licence) -> String? {
        let terms = [licence.exclusivity.isEmpty ? ended.exclusivity : "", licence.territory.isEmpty ? ended.territory : ""].filter { !$0.isEmpty }
        return terms.isEmpty ? nil : "Renews the licence that ended \(ended.endDate). Carried over unless set below: \(terms.joined(separator: ", "))."
    }

    static func licensedTo(_ name: String) -> String { "Licensed to \(name)" }

    /// VC1d PLACEHOLDER WORDING: the version a licence covers, a quiet suffix on its line.
    static func version(_ name: String) -> String { "\(name) version" }
    /// VC1d, the customer page: the version a licence records; empty for one that records none (version 1, as before
    /// versions; the page reads no versions.json, which belongs to each photoshoot).
    static func recordedVersion(_ licence: Licence) -> String {
        licence.versionID.isEmpty ? "" : version(versionName(of: licence))
    }
    /// VC1d: the recorded name, else what a licence that records none covers.
    static func versionName(of licence: Licence) -> String {
        if !licence.versionName.isEmpty { return licence.versionName }
        return licence.coveredVersion == VersionFile.mainID ? VersionFile.defaultMainName : "Unnamed"
    }

    static func couldNot(_ error: Error) -> String {
        "The licence couldn't be saved: \(error.localizedDescription). Nothing was changed."
    }

    static func customerName(_ customer: LicenceCustomer, clients: [Client], buyers: [LicenceFile.Buyer]) -> String {
        switch customer.kind {
        case LicenceCustomer.client: clients.first { $0.id == customer.id }?.name ?? "a client not found (\(customer.id))"
        case LicenceCustomer.buyer: buyers.first { $0.id == customer.id }?.name ?? "a buyer not found"
        default: "a customer of another kind"
        }
    }
}
