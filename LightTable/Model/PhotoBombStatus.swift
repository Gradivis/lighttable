//
//  PhotoBombStatus.swift
//  LightTable
//
//  The PhotoBomb return path, part 1 (alpha 22): PhotoBomb keeps a JSON status file for the photos LightTable sent it,
//  and LightTable shows each one's state as a small chip on its grid tile and in the loupe. LightTable only reads the
//  file: never writes it, sends it anywhere or follows its links. It is read off the main actor every 5 s, and only
//  while a gallery's Photos section is on screen. Anything wrong with the file (missing, unreadable, over 4 MB, another
//  version, malformed) means no chips and no error; unknown states and fields are left out, and an unknown channel name
//  is kept as plain text (alpha 26). A photo whose
//  file changed since it was sent (its mtime no longer matches) gets no chip. Schema: docs/CONTRACT.md, "PhotoBomb
//  return path".
//

import Foundation
import Observation

enum PhotoBombStatus {
    /// Where PhotoBomb writes the file. The one place it is named.
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/PhotoBomb/status/lighttable-status.json")
    /// The file the window reads: none in a test, check or snapshot launch, so those never read the real one.
    nonisolated(unsafe) static var fileURL: URL? = ArtemisBridge.isHarnessLaunch ? nil : defaultURL
    static let maxBytes = 4 * 1024 * 1024
    static let interval: Duration = .seconds(5)
    static let reasonLength = 80

    enum State: String {
        case notSeen = "not_seen", refused, alreadyHere = "already_here", inPrepare = "in_prepare", queued,
             heldForApproval = "held_for_approval", posted, failed, removed, dryRun = "dry_run"
    }

    /// The most characters of a channel name PhotoBomb adds later (alpha 26) that are kept.
    static let channelNameLength = 40

    /// The most combining marks kept in a row (alpha 27), so a "zalgo" name cannot draw outside its chip.
    static let combiningMarksInARow = 2

    /// A channel's name. The three PhotoBomb started with have fixed labels and are matched exactly, so " bluesky" or
    /// "blue\u{200B}sky" is never Bluesky (alpha 27). A name it adds later (Mastodon, alpha 26) is taken as plain
    /// text: control and format characters (bidi included) taken out, combining marks cut to `combiningMarksInARow`
    /// in a row, the whole cut to `channelNameLength`, and labelled with its first letter capitalised.
    struct ChannelName: Hashable {
        let rawValue: String
        let isKnown: Bool

        static let bluesky = ChannelName(known: "bluesky")
        static let instagram = ChannelName(known: "instagram")
        static let reddit = ChannelName(known: "reddit")
        static let known: [ChannelName] = [.bluesky, .instagram, .reddit]

        private init(known name: String) { rawValue = name; isKnown = true }

        /// Nil when nothing is left of the name once it is made plain.
        init?(_ name: String) {
            if let known = Self.known.first(where: { $0.rawValue == name }) { self = known; return }
            let plain = PhotoBomb.plain(name).trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = String(Self.fewerMarks(plain).prefix(PhotoBombStatus.channelNameLength))
            guard !clean.isEmpty else { return nil }
            rawValue = clean
            isKnown = false
        }

        /// What Artemis is told (alpha 27): a known channel's name, or a later one's when it is `^[a-z0-9_-]{1,40}$`
        /// and not spelt like a known one; anything else is "other", so untrusted text never reaches Artemis.
        var artemisName: String {
            if isKnown { return rawValue }
            let safe = rawValue.range(of: "^[a-z0-9_-]{1,40}$", options: .regularExpression) != nil
            return safe && !Self.known.contains { $0.rawValue == rawValue } ? rawValue : "other"
        }

        private static func fewerMarks(_ text: String) -> String {
            var inARow = 0
            let kept = text.unicodeScalars.filter { scalar in
                guard [.nonspacingMark, .spacingMark, .enclosingMark].contains(scalar.properties.generalCategory) else {
                    inARow = 0
                    return true
                }
                inARow += 1
                return inARow <= PhotoBombStatus.combiningMarksInARow
            }
            return String(String.UnicodeScalarView(kept))
        }

        var label: String {
            switch self {
            case .bluesky: "Bluesky"
            case .instagram: "Instagram"
            case .reddit: "Reddit"
            default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
            }
        }
    }

    enum ChannelState: String { case queued, held, posted, failed, dryRun = "dry_run" }

    /// The link itself is never kept, only whether there was one: a dry run (alpha 23) is written as posted with no
    /// link in older files, so only a posted channel with an https link counts as publicly posted.
    struct Channel: Equatable {
        var name: ChannelName
        var state: ChannelState
        var problem: String?
        var hasLink = false

        var publiclyPosted: Bool { state == .posted && hasLink }
        /// For Artemis: posted without a link is `posted_no_link`, never `posted`.
        var reported: String { state == .posted && !hasLink ? "posted_no_link" : state.rawValue }
    }

    struct Item: Equatable {
        var path: String
        var mtime: Int?
        var state: State
        var reason: String?
        var channels: [Channel]

        /// For Artemis: posted with no publicly posted channel is `posted_no_link`.
        var reported: String {
            state == .posted && !channels.contains(where: \.publiclyPosted) ? "posted_no_link" : state.rawValue
        }
    }

    /// The items of a version 1 file, or nil for anything else. Items with an unknown state or no path are left out.
    static func parse(_ data: Data) -> [Item]? {
        guard data.count <= maxBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              integer(root["version"]) == 1,
              let items = root["items"] as? [[String: Any]] else { return nil }
        return items.compactMap { raw in
            guard let path = raw["path"] as? String, path.hasPrefix("/"),
                  let state = (raw["state"] as? String).flatMap(State.init) else { return nil }
            let channels = (raw["channels"] as? [[String: Any]] ?? []).compactMap { c -> Channel? in
                guard let name = (c["name"] as? String).flatMap({ ChannelName($0) }),
                      let state = (c["state"] as? String).flatMap(ChannelState.init) else { return nil }
                return Channel(name: name, state: state, problem: c["problem"] as? String,
                               hasLink: (c["link"] as? String)?.lowercased().hasPrefix("https://") == true)
            }
            // mtime 0 means PhotoBomb does not know it (a refused, missing file, say), so it matches by path alone.
            let mtime = integer(raw["mtime"]).flatMap { $0 == 0 ? nil : $0 }
            return Item(path: path, mtime: mtime, state: state, reason: raw["reason"] as? String, channels: channels)
        }
    }

    /// A whole JSON number; `true` is not 1 (JSONSerialization gives both as NSNumber, and `is Bool` cannot tell them
    /// apart).
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 1e15 else { return nil }
        return number.intValue
    }

    /// Reads the file, refusing anything but an ordinary file of at most `maxBytes`.
    static func read(_ url: URL) -> [Item]? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? Int.max) <= maxBytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { return nil }
        return parse(data)
    }

    /// The most item paths resolved in one reading, so a huge file costs little (alpha 23).
    static let maxResolved = 5000

    /// Each photo's item, matched by real path, and by mtime (whole seconds) when the item has one. Only items whose
    /// path starts with the gallery's folder, as opened or as its real path, are resolved at all.
    static func match(_ items: [Item], photos: [Photo], folder: URL) -> [Photo.ID: Item] {
        let prefixes = Set([folder.path, folder.standardizedFileURL.path, realPath(folder.path)].compactMap { $0 }.map { $0.hasSuffix("/") ? $0 : $0 + "/" })
        var byPath: [String: Item] = [:]
        for item in items.lazy.filter({ item in prefixes.contains { item.path.hasPrefix($0) } }).prefix(maxResolved) {
            byPath[realPath(item.path) ?? item.path] = item
        }
        var found: [Photo.ID: Item] = [:]
        for photo in photos {
            guard let real = realPath(photo.url.path), let item = byPath[real] else { continue }
            if let mtime = item.mtime {
                var info = stat()
                guard stat(real, &info) == 0, Int(info.st_mtimespec.tv_sec) == mtime else { continue }
            }
            found[photo.id] = item
        }
        return found
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    enum Tone { case quiet, progress, waiting, done, problem }

    struct Chip: Equatable {
        var label: String
        /// The typed reason for Failed and Refused, plain and cut to `reasonLength`.
        var detail: String?
        var tone: Tone

        var accessibilityLabel: String { "PhotoBomb: " + label + (detail.map { ", " + $0 } ?? "") }
    }

    /// The channels matching `which`, each named once, worded "Bluesky and Instagram": the schema's own three in its
    /// order, then any others in the order they appear.
    static func names(_ item: Item, _ which: (Channel) -> Bool) -> String? {
        let chosen = item.channels.filter(which).map(\.name)
        var labels: [String] = []
        for name in ChannelName.known.filter(chosen.contains) + chosen.filter({ !ChannelName.known.contains($0) })
        where !labels.contains(name.label) {
            labels.append(name.label)
        }
        return labels.isEmpty ? nil : ListFormatter.localizedString(byJoining: labels)
    }

    /// Posted: the publicly posted channels (with a link), then posted with no link, then dry runs.
    static func postedLabel(_ item: Item) -> (label: String, public: Bool) {
        let posted = names(item, \.publiclyPosted).map { "Posted to " + $0 }
        let noLink = item.channels.contains { $0.state == .posted && !$0.hasLink } || posted == nil ? "Marked posted, no link" : nil
        let dry = names(item) { $0.state == .dryRun }.map { "Dry run on " + $0 }
        let parts = [posted, noLink, dry].compactMap { $0 }
        return (parts.joined(separator: " · "), posted != nil)
    }

    static func chip(_ item: Item) -> Chip {
        switch item.state {
        case .notSeen, .alreadyHere: return Chip(label: "Sent", tone: .quiet)
        case .queued: return Chip(label: "Queued", tone: .quiet)
        case .inPrepare: return Chip(label: "In Prepare", tone: .progress)
        case .heldForApproval: return Chip(label: "Held for approval", tone: .waiting)
        case .dryRun: return Chip(label: "Dry run, not posted", tone: .quiet)
        case .posted:
            let posted = postedLabel(item)
            return Chip(label: posted.label, tone: posted.public ? .done : .waiting)
        case .failed:
            return Chip(label: "Failed", detail: shownReason(item.reason ?? item.channels.first { $0.state == .failed }?.problem), tone: .problem)
        case .refused: return Chip(label: "Refused", detail: shownReason(item.reason), tone: .problem)
        case .removed: return Chip(label: "Removed", tone: .quiet)
        }
    }

    static func shownReason(_ reason: String?) -> String? {
        guard let reason else { return nil }
        let clean = PhotoBomb.plain(reason).trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return nil }
        return clean.count > reasonLength ? String(clean.prefix(reasonLength - 1)) + "…" : clean
    }

    /// Reading on a timer while `watch` runs, for the gallery on screen.
    @MainActor static private(set) var watching = 0

    /// Reads the file now and every `interval` until cancelled (the gallery view's task ends it), putting each
    /// photo's item on the gallery.
    @MainActor static func watch(_ gallery: Gallery, file: URL?, every interval: Duration = interval) async {
        guard let file else { return }
        watching += 1
        defer { watching -= 1 }
        while !Task.isCancelled {
            let photos = gallery.photos, folder = gallery.folder
            let found = await Task.detached(priority: .utility) { read(file).map { match($0, photos: photos, folder: folder) } ?? [:] }.value
            if !Task.isCancelled, gallery.photoBombStatus != found { gallery.photoBombStatus = found }
            try? await Task.sleep(for: interval)
        }
    }
}
