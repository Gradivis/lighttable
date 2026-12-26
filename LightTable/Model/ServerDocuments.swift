//
//  ServerDocuments.swift
//  LightTable
//
//  What the server is told about a client's documents (docs/CONTRACT.md section 4.7): only `clients/<client code>/
//  client.json`, for the client hub. Since alpha 29 documents are shown only there, and a gallery's publish carries none.
//  It is built from an allow-list, key by key, never by copying a local record: an item carries its id, type, title,
//  status, dates, its gallery and the action the page offers, and nothing else. Document contents, file names, paths, the client's email, phone, notes and
//  CRM slug, PINs and link tokens never go in. The PIN goes up only as its bcrypt hash, in the hub file.
//
//  The client hub (`/c/<CODE>/`) is a page of all of a client's published galleries and documents behind one client PIN.
//  Its code is the client folder's name as a slug, upper-cased, and must not be a gallery's code or a slug the engine
//  keeps for itself. Its PIN lives in the Keychain beside the gallery PINs (ClientPIN).
//

import Foundation

enum ServerDocuments {
    static let version = 1
    /// Long enough for any real title; a pasted essay is cut.
    static let maxTitle = 120

    /// What the page offers for an item: the release form for a release, the consent tab for consent, nothing else.
    static func action(_ type: DocumentType) -> String {
        switch type {
        case .release: "release_form"
        case .consent: "consent"
        case .contract, .other: "none"
        }
    }

    /// Text fit to send: control characters made spaces, format characters (bidi overrides and isolates, zero-width
    /// marks) dropped, whitespace collapsed.
    static func clean(_ text: String) -> String {
        text.unicodeScalars.map { scalar -> String in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            case .format: ""
            default: String(scalar)
            }
        }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A title fit to send, cut to `maxTitle`. A title that came from the file's name (as one added from a PDF starts,
    /// `titleFromFile`), or that still reads as the file's name, becomes the type's label, so no file name goes up.
    static func title(_ document: ClientDocument) -> String {
        let text = clean(document.title)
        if text.isEmpty || document.titleFromFile || DocumentStore.isFileName(text, of: document.file) { return document.type.label }
        return String(text.prefix(maxTitle))
    }

    private static func day(_ date: Date?) -> Any { date.map { Gallery.day.string(from: $0) } ?? NSNull() }

    /// The engine's pattern for an item id (`lt_doc_item`); an item with any other id is dropped there.
    static let idPattern = "^[A-Za-z0-9_-]{1,40}$"

    /// `id` when the engine takes it, else a stable stand-in made from its hash, so the item still reaches the page.
    static func serverID(_ id: String) -> String {
        id.range(of: idPattern, options: .regularExpression) != nil ? id : "id-" + PublishPlan.sha256(id).prefix(16)
    }

    /// `need-<gallery>-<slug>` for a gallery's requirement with no document, within the engine's 40 characters: a long
    /// one is cut and ends in eight digits of its hash, so two that start alike still differ. The gallery's code is in it
    /// so two galleries missing the same document give two items.
    static func neededID(_ requirement: String, gallery: String) -> String {
        let named = Gallery.slugify(requirement).isEmpty ? "document" : Gallery.slugify(requirement)
        let slug = Gallery.slugify(gallery) + "-" + named
        guard slug.count > 35 else { return "need-" + slug }
        let cut = String(slug.prefix(26)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "need-\(cut)-" + PublishPlan.sha256(slug).prefix(8)
    }

    /// One item, from exactly these fields: `gallery` is the gallery's code, or null for all the client's galleries.
    static func item(_ document: ClientDocument, today: Date = .now) -> [String: Any] {
        ["id": serverID(document.id), "type": document.type.rawValue, "title": title(document),
         "status": document.status(on: today).rawValue, "sent": day(document.sent), "signed": day(document.signed),
         "expires": day(document.expires), "action": action(document.type),
         "gallery": document.gallery.map { $0.uppercased() } ?? NSNull()]
    }

    /// The client's documents the client page may show: those for all their galleries, and those for one of `galleries`
    /// (its published galleries). One for a draft, another persona's gallery or a code the engine can't keep stays off,
    /// since the engine would read an unusable code as null, "all galleries".
    static func hubDocuments(_ documents: [ClientDocument], galleries: [String]) -> [ClientDocument] {
        let published = Set(galleries.map { $0.uppercased() })
        return documents.filter { document in document.gallery.map { published.contains($0.uppercased()) } ?? true }
    }

    /// Every item the client page shows (alpha 29: documents appear only there): each of the client's documents for all
    /// their galleries or a published one (`hubDocuments`), then each requirement of their published galleries that no
    /// document meets yet, as needed and tagged with that gallery, so nothing a gallery needs goes missing. A requirement
    /// a document meets is that document's item already; one met by a document for all their galleries goes once, with
    /// a null gallery (the engine applies release and consent records to such items itself).
    static func hubItems(documents: [ClientDocument], galleries: [String], needs: [ClientHub.GalleryNeeds],
                         today: Date = .now) -> [[String: Any]] {
        let documents = hubDocuments(documents, galleries: galleries)
        let missing = needs.flatMap { need in
            need.checklist.filter { $0.document == nil }.map { requirement in
                ClientDocument(id: neededID(requirement.requirement, gallery: need.code),
                               type: DocumentType(rawValue: requirement.requirement) ?? .other, title: requirement.label,
                               gallery: need.code)
            }
        }
        return (documents + missing).map { item($0, today: today) }
    }

    /// `clients/<code>/client.json`: the client's name and code, the PIN's hash and revision, the codes of their published
    /// galleries and every item of `hubItems`. The only place documents reach the server.
    static func clientFile(name: String, code: String, pinHash: String, credentialRev: Int, galleries: [String],
                           documents: [ClientDocument], needs: [ClientHub.GalleryNeeds], today: Date = .now) -> [String: Any] {
        ["version": version, "name": clean(name), "code": code, "pin_hash": pinHash, "credential_rev": credentialRev,
         "galleries": galleries, "documents": hubItems(documents: documents, galleries: galleries, needs: needs, today: today)]
    }

    static func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }
}

enum ClientHub {
    /// The engine's own folder for hub records, denied to the web; the hub page is served at `<path>c/<CODE>/`.
    static let folder = "clients"
    static let urlSegment = "c"

    /// The client folder's name as a code: letters and digits (accents folded), runs of anything else one hyphen, upper case.
    static func code(for client: Client) -> String { code(forFolderName: client.folder?.lastPathComponent ?? client.id) }

    static func code(forFolderName name: String) -> String { Gallery.slugify(name).uppercased() }

    /// The engine's `lt_client_load` refuses a longer code.
    static let maxCode = 60

    /// One published gallery of the client and what it requires, for the client page's items (ServerDocuments.hubItems).
    struct GalleryNeeds: Equatable {
        var code: String
        var checklist: [RequirementItem]
    }

    /// Why the client page can't list these galleries: the hub keeps only codes of `^[A-Za-z0-9]{1,40}$`, so a longer
    /// one would vanish from it (gallery codes are refused over 40 at publish since alpha 29, PublishPlan.check).
    static func galleriesProblem(_ codes: [String]) -> String? {
        guard let bad = codes.first(where: { $0.range(of: "^[A-Za-z0-9]{1,\(PublishPlan.maxGalleryCode)}$", options: .regularExpression) == nil }) else { return nil }
        return "The gallery code \(bad) is longer than \(PublishPlan.maxGalleryCode) characters (or not letters and digits), so the client page would leave that gallery out. Give the gallery a shorter code."
    }

    /// Another client folder LightTable knows, in any persona: its code, and how to name it to the user.
    struct Known: Equatable {
        var code: String
        var folder: String
    }

    /// Why `code` can't be used: empty, too long, another client's code too, a gallery's code, or a slug the engine
    /// keeps (its live list when known).
    static func codeProblem(_ code: String, galleryCodes: [String], otherClients: [Known],
                            reserved: Set<String> = PublishPlan.reservedSlugs) -> String? {
        if code.isEmpty || code.range(of: "^[A-Z0-9]+(-[A-Z0-9]+)*$", options: .regularExpression) == nil {
            return "The client page code \"\(code)\" must be capital letters, digits and single hyphens. Rename the client's folder."
        }
        if code.count > maxCode {
            return "The client page code is \(code.count) characters; the gallery engine takes at most \(maxCode). Rename the client's folder to something shorter."
        }
        if let other = otherClients.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) {
            return "The client page code \(code) is also the code of the client folder \(other.folder), so one client page would replace the other. Rename one of the two folders."
        }
        if galleryCodes.contains(where: { $0.caseInsensitiveCompare(code) == .orderedSame }) {
            return "The client page code \(code) is also a gallery's code. Rename the client's folder so the two differ."
        }
        if reserved.contains(code.lowercased()) || [folder, urlSegment].contains(code.lowercased()) {
            return "The client page code \(code) is a name the gallery engine keeps for itself. Rename the client's folder."
        }
        return nil
    }

    /// Where the hub opens, under the same gallery path as the galleries.
    static func link(address: String, path: String, code: String) -> URL? {
        let host = address.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return nil }
        return URL(string: "https://\(host)\(GalleryPath.normalised(path) ?? GalleryPath.fallback)\(urlSegment)/\(code)/")
    }
}

/// A client's hub PIN, kept in the same Keychain item as the gallery PINs and in the same shape (CredentialStore, as a
/// master entry), keyed by the client's client.json so it can never share a gallery folder's entry. Its revision is
/// bumped whenever it changes. Never written to any sidecar, record or log.
enum ClientPIN {
    static func key(_ folder: URL) -> URL { ClientStore.recordURL(in: folder) }

    static func entry(for client: Client, store: CredentialStore = .shared) -> CredentialStore.Entry? {
        guard let folder = client.folder else { return nil }
        return store.secrets(for: key(folder)).master.flatMap { $0.pin.isEmpty ? nil : $0 }
    }

    static func pin(for client: Client, store: CredentialStore = .shared) -> String { entry(for: client, store: store)?.pin ?? "" }

    /// Why `pin` can't be a client PIN: 4 or more digits, and at most 72 bytes, all bcrypt reads.
    static func problem(_ pin: String) -> String? {
        if pin.utf8.count > 72 { return "A PIN may be at most 72 bytes; the engine refuses longer ones." }
        if pin.count < 4 || !pin.allSatisfy({ $0.isASCII && $0.isNumber }) { return "A PIN is 4 or more digits." }
        return nil
    }

    static func generate() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }

    static func set(_ pin: String, for client: Client, store: CredentialStore = .shared) throws {
        if let problem = problem(pin) { throw PublishPlan.Problem(message: problem) }
        guard let folder = client.folder else { throw PublishPlan.Problem(message: "Create the client's folder first.") }
        store.store(master: pin, profiles: [], for: key(folder))
        if let failure = store.failure { throw PublishPlan.Problem(message: failure.message) }
    }

    /// The PIN's bcrypt hash (made once and kept beside it) and its revision, or nil when there is no PIN.
    static func hash(for client: Client, store: CredentialStore = .shared,
                     hasher: (String) throws -> String = PublishPlan.bcrypt) throws -> (hash: String, rev: Int)? {
        guard let folder = client.folder, let entry = entry(for: client, store: store) else { return nil }
        if let problem = problem(entry.pin) { throw PublishPlan.Problem(message: problem) }
        guard let hash = try store.pinHash(for: key(folder), profile: nil, hasher: hasher) else { return nil }
        return (hash, store.secrets(for: key(folder)).master?.rev ?? 1)
    }
}
