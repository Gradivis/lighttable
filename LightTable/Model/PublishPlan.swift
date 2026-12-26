//
//  PublishPlan.swift
//  LightTable
//
//  What a gallery publishes as, under docs/CONTRACT.md: each photo's manifest name, the sets in display order, and
//  the two app-owned files, `manifest.json` (section 3) and `config.json` (sections 4 and 5). Rejected photos are
//  left out. Nothing here touches the disk or the network.
//

import CryptoKit
import Foundation

enum PublishPlan {
    static let contractVersion = 1

    /// Gallery slugs the engine keeps for itself (its folders, gallery files and legacy galleries), as engine
    /// 1.0.0-alpha.3 lists them. The engine's live list, `reserved_slugs` from `bin/version.php`, is used instead
    /// whenever the engine gives one; this is the fallback and the check made before anything is sent.
    /// A site's own extra reserved slugs come only from that live list.
    /// The engine's client page keeps only gallery codes of `^[A-Za-z0-9]{1,40}$` and drops longer ones (alpha 29).
    static let maxGalleryCode = 40

    static let reservedSlugs: Set<String> = ["bin", "copy", "engine", "lib", "skin", "route", "sessions", "logs", "favourites",
                                             "consents", "release", "full", "img", "editorial", "press", "test",
                                             // The client hub's record folder and the URL segment its page is served under (alpha 28).
                                             "clients", "c"]

    /// Set keys the manifest makes itself: the "All" set and the Image Consent set.
    static let generatedSetKeys: Set<String> = ["all", "consent"]

    struct Item: Equatable {
        let photo: Photo
        /// The manifest name: `^[a-z0-9]+(-[a-z0-9]+)*$`, unique in the gallery and stable while the photo keeps its
        /// path, because favourites and consent are keyed by it.
        let name: String
    }

    struct Problem: Error, LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// The photos that go up, in the gallery's order, rejects and lone RAWs left out.
    static func items(of gallery: Gallery) -> [Item] {
        let photos = gallery.photos.filter { gallery.mark($0.id).flag != .reject && !LightCraft.isRaw($0.url) }
        let names = names(for: photos.map(\.id))
        return photos.map { Item(photo: $0, name: names[$0.id]!) }
    }

    /// GP1: a gallery RAW has no JPEG beside it (FolderScan lists RAW+JPEG as the JPEG), so its web files would be
    /// ImageIO's unedited rendering; Publish skips it. Rejected RAWs are not counted, they are left out anyway.
    static func skippedRaws(of gallery: Gallery) -> Int {
        gallery.photos.filter { gallery.mark($0.id).flag != .reject && LightCraft.isRaw($0.url) }.count
    }

    static func rawSkipNote(_ gallery: Gallery) -> String? {
        let count = skippedRaws(of: gallery)
        guard count > 0 else { return nil }
        return count == 1 ? "1 RAW photo without a JPEG was not published." : "\(count) RAW photos without a JPEG were not published."
    }

    /// Names from each photo's path without its extension (`Ceremony/IMG_0142.jpg` is `ceremony-img-0142`). Clashes
    /// get -2, -3 in order of path, so a name never depends on the display order.
    static func names(for keys: [String]) -> [String: String] {
        var taken = Set<String>()
        var out: [String: String] = [:]
        for key in keys.sorted() {
            let stem = Gallery.slugify((key as NSString).deletingPathExtension)
            out[key] = Gallery.uniqueSlug(for: stem, taken: taken, fallback: "photo")
            taken.insert(out[key]!)
        }
        return out
    }

    /// The sets as the gallery shows them: "All" first when it has loose photos and subfolders too, then one per
    /// subfolder; a flat folder is one set. Empty sets are left out.
    /// A folder whose key would clash with a generated set ("All", "Consent") or another folder's gets -2, -3.
    static func sets(of gallery: Gallery, items: [Item]) -> [(key: String, label: String, items: [Item])] {
        var taken = generatedSetKeys
        return gallery.sets.compactMap { set in
            let members = items.filter { set.contains($0.photo) }
            guard !members.isEmpty else { return nil }
            guard let folder = set.key else { return ("all", set.label, members) }
            let key = Gallery.uniqueSlug(for: folder, taken: taken, fallback: "set")
            taken.insert(key)
            return (key, set.label, members)
        }
    }

    struct Image: Equatable {
        var aspect: Double
        var widths: [Int]
    }

    static func manifest(gallery: Gallery, items: [Item], images: [String: Image], generated: Date = .now) -> [String: Any] {
        func entry(_ item: Item) -> [String: Any] {
            let image = images[item.name]!
            return ["name": item.name, "aspect": image.aspect, "widths": image.widths, "download_name": item.photo.name]
        }
        var sets: [[String: Any]] = sets(of: gallery, items: items).map { ["key": $0.key, "label": $0.label, "images": $0.items.map(entry)] }
        if gallery.consent {
            sets.append(["key": "consent", "label": "Image Consent", "action": "consent",
                         "images": items.map { ["name": $0.name, "aspect": images[$0.name]!.aspect, "widths": images[$0.name]!.widths] }])
        }
        return ["contract_version": contractVersion, "generated": ISO8601DateFormatter().string(from: generated),
                "variants": WebVariants.widths, "sets": sets]
    }

    /// PINs as bcrypt hashes (PHP's `password_verify`), links as SHA-256 hex; never plaintext. `pinHash` gives the
    /// bcrypt hash of a profile's PIN (nil for the master), or nil when there is no PIN.
    static func config(gallery: Gallery, secrets: CredentialStore.Secrets, pinHash: (String?) throws -> String?) throws -> [String: Any] {
        try check(gallery)
        func downloads(_ level: DownloadLevel) -> [String: Bool] { ["web": level.web, "full": level.full] }
        let profiles = try gallery.profiles.map { p -> [String: Any] in
            var e: [String: Any] = ["id": p.id, "name": p.name, "credential_rev": secrets.profiles[p.id]?.rev ?? 1]
            if !p.email.isEmpty { e["email"] = p.email }
            if let hash = try pinHash(p.id) { e["pin_hash"] = hash }
            if !p.linkToken.isEmpty { e["link_hash"] = sha256(p.linkToken) }
            if let d = p.downloads { e["downloads"] = downloads(d) }
            return e
        }
        var master: [String: Any] = ["enabled": gallery.master.enabled, "open": gallery.master.open, "credential_rev": secrets.master?.rev ?? 1]
        if gallery.master.enabled, let hash = try pinHash(nil) { master["pin_hash"] = hash }
        var galleryDownloads: [String: Any] = downloads(gallery.downloads)
        galleryDownloads["master"] = gallery.masterDownloads == .off ? "none" : gallery.masterDownloads.rawValue
        if let link = gallery.sidecarValue("download_link") as? String, !link.isEmpty { galleryDownloads["external_url"] = link }
        if let link = OriginalsLink.normalised(gallery.originalsURL) { galleryDownloads["originals_url"] = link }
        let email = gallery.sidecarValue("email") as? [String: Any]
        return ["contract_version": contractVersion, "name": gallery.name, "code": gallery.proofCode, "slug": gallery.slug,
                "type": gallery.type.rawValue, "profiles": profiles, "master": master, "downloads": galleryDownloads,
                "release": ["required": gallery.releaseRequired], "consent": gallery.consent,
                "email": ["notify_owner_on_favourites": email?["notify_owner_on_favourites"] as? Bool ?? false]]
    }

    /// What the engine needs to be true before anything is written: a safe code and slug, valid profile ids, every
    /// profile reachable, and PINs unique (the gate finds a visitor by PIN alone).
    static func check(_ gallery: Gallery) throws {
        if gallery.sidecarNotReady { throw Problem(message: Gallery.unreadPublishProblem) }
        if gallery.proofCode.isEmpty || gallery.proofCode.contains(where: { !($0.isASCII && ($0.isUppercase || $0.isNumber)) }) {
            throw Problem(message: "The gallery code \"\(gallery.proofCode)\" must be capital letters and digits only.")
        }
        if gallery.proofCode.count > maxGalleryCode {
            throw Problem(message: "The gallery code \"\(gallery.proofCode)\" is \(gallery.proofCode.count) characters; the gallery engine's client page takes at most \(maxGalleryCode). Give the gallery a shorter code.")
        }
        if !Gallery.isSlug(gallery.slug) {
            throw Problem(message: "The web address name \"\(gallery.slug)\" must be lowercase letters a to z, digits and single hyphens.")
        }
        if reservedSlugs.contains(gallery.slug) {
            throw Problem(message: "The web address name \"\(gallery.slug)\" is already used by the gallery engine. Choose another in Settings.")
        }
        for item in items(of: gallery) where !Gallery.isSlug(item.name) {
            throw Problem(message: "\(item.photo.id) would be published as \"\(item.name)\", which the engine can't accept.")
        }
        for p in gallery.profiles {
            if p.id.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) == nil {
                throw Problem(message: "The profile id \"\(p.id)\" must be 1 to 40 lowercase letters, digits or hyphens.")
            }
            if p.pin.isEmpty, p.linkToken.isEmpty { throw Problem(message: "\(p.name) has neither a PIN nor a link, so could never get in.") }
        }
        // bcrypt reads only the first 72 bytes, and the engine refuses longer PINs.
        for (pin, name) in gallery.profiles.map({ ($0.pin, $0.name) }) + [(gallery.master.pin, "The Master PIN")] where pin.utf8.count > 72 {
            throw Problem(message: "\(name)'s PIN is longer than 72 bytes, which the engine refuses. Use a shorter one.")
        }
        if let problem = OriginalsLink.problem(gallery.originalsURL) {
            throw Problem(message: "The originals link can't be published: \(problem) Fix it in Settings › Downloads.")
        }
        if gallery.master.enabled, !gallery.master.open, gallery.master.pin.isEmpty {
            throw Problem(message: "The Master PIN is on but empty. Set one, make it open, or turn it off.")
        }
        if let problem = gallery.masterRevProblem { throw Problem(message: problem) }
        // Who has each PIN, by name, so a clash can be told without ever showing the PIN itself.
        var holder: [String: String] = [:]
        let pins = gallery.profiles.map { ($0.pin, $0.name) } + (gallery.master.enabled ? [(gallery.master.pin, "the Master PIN")] : [])
        for (pin, name) in pins where !pin.isEmpty {
            if let other = holder[pin] { throw Problem(message: "\(other) and \(name) have the same PIN; each needs its own.") }
            holder[pin] = name
        }
    }

    // MARK: Revisions already live

    /// The highest `credential_rev` LightTable writes or accepts: the engine compares revisions as PHP integers, and
    /// staying within 32 bits means adding one can never overflow anywhere.
    static let maxRevision = Int(Int32.max)

    /// A JSON value as a revision: a whole number (not a boolean or a fraction) from 1 to `maxRevision`, or nil.
    static func revision(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number) else { return nil }
        let n = number.int64Value
        return (1...Int64(maxRevision)).contains(n) ? Int(n) : nil
    }

    /// The gallery's config.json as it is now on the target, or nil when there is none (a first publish). Anything it
    /// can't read with certainty is refused, not guessed: the revisions in it are the floor for the new ones.
    static func liveConfig(_ data: Data?) throws -> [String: Any]? {
        guard let data else { return nil }
        let unknown = Problem(message: "The gallery's config.json on the server could not be read, so LightTable can't tell which PIN and link revisions are live there and has uploaded nothing. Check that file on the server (or remove it, which ends every visitor's session), then publish again.")
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unknown }
        if let master = config["master"] {
            guard let m = master as? [String: Any], revision(m["credential_rev"]) != nil else { throw unknown }
        }
        if let profiles = config["profiles"] {
            guard let list = profiles as? [[String: Any]] else { throw unknown }
            for p in list where !(p["id"] is String) || revision(p["credential_rev"]) == nil { throw unknown }
        }
        return config
    }

    /// The revisions new credentials must be raised to so none repeats or goes below one already live: for the master
    /// and each profile id in both, live + 1 when the new one is lower, or equal while its credential differs (new
    /// hashes, or the gallery closed since), as after a lost or missed Keychain entry. Empty when nothing needs it.
    struct Raise: Equatable {
        var master: Int?
        var profiles: [String: Int] = [:]
        var isEmpty: Bool { master == nil && profiles.isEmpty }
    }

    static func raise(config: [String: Any], live: [String: Any]?) -> Raise {
        guard let live else { return Raise() }
        func needed(_ new: [String: Any], _ old: [String: Any], differs: Bool) -> Int? {
            guard let n = revision(new["credential_rev"]), let o = revision(old["credential_rev"]) else { return nil }
            return n < o || (n == o && differs) ? o + 1 : nil
        }
        var out = Raise()
        if let new = config["master"] as? [String: Any], let old = live["master"] as? [String: Any] {
            let lost = { (key: String) in old[key] as? Bool == true && new[key] as? Bool != true }
            out.master = needed(new, old, differs: new["pin_hash"] as? String != old["pin_hash"] as? String || lost("open") || lost("enabled"))
        }
        var olds: [String: [String: Any]] = [:]
        for p in live["profiles"] as? [[String: Any]] ?? [] {
            guard let id = p["id"] as? String else { continue }
            if (revision(p["credential_rev"]) ?? 0) >= (revision(olds[id]?["credential_rev"]) ?? 0) { olds[id] = p }
        }
        for new in config["profiles"] as? [[String: Any]] ?? [] {
            guard let id = new["id"] as? String, let old = olds[id] else { continue }
            let differs = new["pin_hash"] as? String != old["pin_hash"] as? String || new["link_hash"] as? String != old["link_hash"] as? String
            if let rev = needed(new, old, differs: differs) { out.profiles[id] = rev }
        }
        return out
    }

    /// The Publish sheet's reminder, which never blocks: who may see an originals link while the gallery has no valid
    /// one to show them. Nil when there is nothing to say.
    static func originalsWarning(_ gallery: Gallery) -> String? {
        let viewers = gallery.originalsLinkViewers
        guard !viewers.isEmpty, !OriginalsLink.isValid(gallery.originalsURL) else { return nil }
        let names = viewers.count == 1 ? viewers[0] : viewers.dropLast().joined(separator: ", ") + " and " + viewers.last!
        return "\(names) can see an originals link, but none is set. Add the Proton Drive link in Settings › Downloads."
    }

    /// Consent is one per gallery in contract v1 (section 8): every profile ticks the same selection, so one can untick
    /// another's choices, and the Master PIN can read them (`selection.php` GET). Warned about when more than one visitor
    /// can reach it; what visitors are told about it is the user's to word.
    static func consentWarning(_ gallery: Gallery) -> String? {
        guard gallery.consent else { return nil }
        let visitors = gallery.profiles.map(\.name) + (gallery.master.enabled ? ["the Master PIN"] : [])
        guard visitors.count > 1 else { return nil }
        let names = visitors.dropLast().joined(separator: ", ") + " and " + visitors.last!
        return "Image consent is shared by \(names): any profile can change the ticks another made, and whoever signs may be"
            + " shown to the others. What visitors are told about this: \(Placeholder.marker)."
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A bcrypt hash PHP's `password_verify` accepts, from macOS's own `htpasswd`. The PIN goes in on stdin, never in
    /// the arguments, where other processes could read it.
    static func bcrypt(_ pin: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/htpasswd")
        process.arguments = ["-niBC", "10", "x"]
        process.environment = LightCraft.childEnvironment()
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data(pin.utf8))
        try input.fileHandleForWriting.close()
        let line = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, line.hasPrefix("x:$2") else { throw Problem(message: "A PIN could not be hashed (htpasswd failed).") }
        return String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
