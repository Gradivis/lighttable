//
//  PhotoMarks.swift
//  LightTable
//
//  Alpha 57: quality stars (0 to 5, the image's quality) and content flags (several per image) on a photoshoot's
//  images, Originals and Finals, kept in picks.json beside the picks and the deletion flags, under
//  `photos.<originals|finals>.<key>`, by the same keys picks use. Internal only: they filter the photoshoot's grid and
//  go to PhotoBomb as data; nothing published, exported or written into a gallery reads them, and nothing is gated by
//  them. The only blur is Public mode (PublicMode.swift), in this app's own display only.
//

import Foundation

/// A content flag. Several may be set on one image; none set means safe for work. The values are PhotoBomb's own rating
/// model (`Rating` in photobomb-poster's Models.swift: none, nudity, sexual, explicit, `none` being safe for work), so a
/// flag goes to PhotoBomb by its raw value as it is. Stored by raw value, so a flag this version does not know (a later
/// one, or another tool's) is read, kept on every write and counts as a flag; only these are offered.
enum ContentFlag: String, CaseIterable, Hashable {
    case nudity, sexual, explicit

    var label: String {
        switch self {
        case .nudity: "Nudity"
        case .sexual: "Sexual"
        case .explicit: "Explicit"
        }
    }

    /// Bluesky's self-label for each flag (`com.atproto.label.defs#selfLabels`), as PhotoBomb's Bluesky adapter maps its
    /// ratings (`BlueskyAdapter.selfLabels`): explicit is Bluesky's `porn`. Bluesky's other adult self-label,
    /// `graphic-media`, has no PhotoBomb rating and so no flag here.
    static let blueskySelfLabels: [ContentFlag: String] = [.nudity: "nudity", .sexual: "sexual", .explicit: "porn"]

    var blueskySelfLabel: String { Self.blueskySelfLabels[self] ?? rawValue }

    /// The highest level among these flag names, by the case order (nudity < sexual < explicit), nil when none is
    /// known: the gallery sidecar's derived `photos.<key>.content`. Names this version does not know are ignored.
    static func highest(_ names: some Collection<String>) -> ContentFlag? {
        allCases.last { names.contains($0.rawValue) }
    }

    /// The labels of the flags in `stored`, known ones first in this order, then any others as stored.
    static func labels(_ stored: Set<String>) -> [String] {
        let known = allCases.filter { stored.contains($0.rawValue) }
        return known.map(\.label) + stored.subtracting(known.map(\.rawValue)).sorted()
    }
}

/// One change to the images named: a star rating (0 takes it off), or one content flag set or cleared.
enum PhotoChange: Equatable, Sendable {
    case rating(Int)
    case content(ContentFlag, Bool)
    /// ED1: the Preset last applied in the editor (nil: none since an undo).
    case preset(LastPreset?)
    /// SP2: the photo's print layer (nil: none). Never part of the edit or its undo.
    case print(PrintLayer?)

    var label: String {
        switch self {
        case let .rating(stars): stars == 0 ? "No Quality Rating" : "Quality \(stars) Star\(stars == 1 ? "" : "s")"
        case let .content(flag, on): on ? "Mark \(flag.label)" : "Clear \(flag.label)"
        case .preset: "the last Preset"
        case .print: PrintLayerWords.label
        }
    }

    /// A content flag on the images named: set on all of them unless every one has it already, then cleared.
    static func toggle(_ flag: ContentFlag, names: Set<String>, content: [String: Set<String>]) -> PhotoChange {
        .content(flag, !names.allSatisfy { content[$0]?.contains(flag.rawValue) == true })
    }
}

/// SM1: how the star filter reads its stars: that many and above (as before), or exactly that many.
enum RatingMatch: String, CaseIterable {
    case atLeast, exactly

    var label: String { self == .atLeast ? "And above" : "Exactly" }
    /// Beside the stars: "+" or "=".
    var mark: String { self == .atLeast ? "+" : "=" }

    /// No stars chosen passes everything either way.
    func passes(_ rating: Int, stars: Int) -> Bool {
        guard stars > 0 else { return true }
        return self == .atLeast ? rating >= stars : rating == stars
    }
}

/// The photoshoot grid's star and content filters, applied together with its Show filter.
struct PhotoMarksFilter: Equatable {
    enum Content: Hashable {
        case any, unflagged
        case flag(ContentFlag)
        /// Slice C1: finals included in the webshop.
        case licensed

        var label: String {
            switch self {
            case .any: "Any Content"
            case .unflagged: "No Content Flags"
            case let .flag(flag): flag.label
            case .licensed: "Licensed photos"
            }
        }

        static var all: [Content] { [.any, .unflagged] + ContentFlag.allCases.map(Content.flag) + [.licensed] }

        /// The choices the menu offers: Licensed photos only on Finals, and only while the Webshop is shown (ED1).
        static func offered(finals: Bool, webshop: Bool) -> [Content] { all.filter { $0 != .licensed || (finals && webshop) } }
    }

    /// ED1: with the Webshop hidden, a Licensed photos filter left on would hide photos for a reason no longer shown.
    func withoutWebshop() -> PhotoMarksFilter {
        var filter = self
        if filter.content == .licensed { filter.content = .any }
        return filter
    }

    var minRating = 0
    var ratingMatch = RatingMatch.atLeast
    var content: Content = .any
    /// SG2: only finals with an analysis suggestion waiting for an answer.
    var hasSuggestions = false
    /// DK3: only originals picked for Final Selection with no final yet (`UneditedPicks`).
    var uneditedPicks = false

    /// How many of `total` photos a filter hides, for the "N hidden by filter" note (never negative).
    static func hiddenCount(total: Int, shown: Int) -> Int { max(0, total - shown) }

    /// The note's words; empty when nothing is hidden, so its slot stays but shows nothing.
    static func hiddenNote(_ hidden: Int) -> String { hidden > 0 ? "\(hidden) hidden by filter" : "" }

    func passes(rating: Int, content flags: Set<String>, licensed: Bool = false, suggestions: Bool = false, uneditedPick: Bool = false) -> Bool {
        guard ratingMatch.passes(rating, stars: minRating), !hasSuggestions || suggestions, !uneditedPicks || uneditedPick else { return false }
        return switch content {
        case .any: true
        case .unflagged: flags.isEmpty
        case let .flag(flag): flags.contains(flag.rawValue)
        case .licensed: licensed
        }
    }
}

extension PhotoshootPicks {
    static let marksKey = "photos"

    /// Reads `photos` into `ratings` and `content`. A rating that is not a whole number from 1 to 5, and flags that
    /// are not strings, are read as none (and kept in the file); a single string is read as one flag.
    mutating func readMarks(_ json: [String: Any]?) {
        let photos = json?[Self.marksKey] as? [String: Any] ?? [:]
        for side in PhotoshootSide.allCases {
            let entries = photos[side.rawValue] as? [String: Any] ?? [:]
            for (name, value) in entries {
                guard let entry = value as? [String: Any] else { continue }
                if let stars = Self.stars(entry["rating"]) { ratings[side, default: [:]][name] = stars }
                let flags = Set(Self.flagValues(entry["content"]).compactMap { $0 as? String })
                if !flags.isEmpty { content[side, default: [:]][name] = flags }
                if let preset = Self.preset(entry[Self.presetKey]) { presets[side, default: [:]][name] = preset }
                if case let .layer(layer) = PrintLayer.read(entry[PrintLayer.key]), !layer.isEmpty { prints[side, default: [:]][name] = layer }
            }
        }
        readWebshop(photos[PhotoshootSide.finals.rawValue] as? [String: Any] ?? [:])
    }

    /// A whole number from 1 to 5 (not a boolean), else nil.
    private static func stars(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let stars = Int(exactly: number.doubleValue), (1...5).contains(stars) else { return nil }
        return stars
    }

    /// ED1: `{"id", "name"}`, both strings; anything else reads as none and is left in the file until the next apply.
    static let presetKey = "preset"
    private static func preset(_ value: Any?) -> LastPreset? {
        guard let entry = value as? [String: Any], let id = entry["id"] as? String, let name = entry["name"] as? String else { return nil }
        return LastPreset(id: id, name: name)
    }

    private static func flagValues(_ value: Any?) -> [Any] {
        if let list = value as? [Any] { return list }
        return value.map { [$0] } ?? []
    }

    /// The change in memory, as `mark` writes it.
    mutating func change(_ name: String, side: PhotoshootSide, _ change: PhotoChange) {
        switch change {
        case let .rating(stars): ratings[side, default: [:]][name] = stars == 0 ? nil : stars
        case let .content(flag, on):
            var flags = content[side]?[name] ?? []
            if on { flags.insert(flag.rawValue) } else { flags.remove(flag.rawValue) }
            content[side, default: [:]][name] = flags.isEmpty ? nil : flags
        case let .preset(preset): presets[side, default: [:]][name] = preset
        case let .print(layer): prints[side, default: [:]][name] = layer?.isEmpty == false ? layer : nil
        }
    }

    func rating(_ name: String, side: PhotoshootSide) -> Int { ratings[side]?[name] ?? 0 }

    /// Writes `change` for `names` on one side by coordinated replace, leaving picks, flags, other entries' and other
    /// sides' marks and every key it does not know as they are. Touches no photo file. `photos`, the side or a named
    /// entry of another kind (another tool's) refuses the whole write, said as any refused save is (review fix 2).
    /// "No Quality Rating" takes off only a rating this version reads; one of another kind is left (review fix 1).
    static func mark(_ names: Set<String>, _ change: PhotoChange, side: PhotoshootSide, in folder: URL,
                     photoshoot: String) throws -> PhotoshootPicks? {
        gate?(.write, folder)
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: version) { old in
            var out = old
            guard let photos = old[marksKey].map({ $0 as? [String: Any] }) ?? [:],
                  var entries = photos[side.rawValue].map({ $0 as? [String: Any] }) ?? [:] else {
                throw JSONFile.Unreadable(name: fileName)
            }
            for name in names {
                guard var entry = entries[name].map({ $0 as? [String: Any] }) ?? [:] else { throw JSONFile.Unreadable(name: fileName) }
                switch change {
                case .rating(0): if stars(entry["rating"]) != nil { entry["rating"] = nil }
                case let .rating(stars): entry["rating"] = stars
                case let .content(flag, on):
                    var list = flagValues(entry["content"]).filter { ($0 as? String) != flag.rawValue }
                    if on { list.append(flag.rawValue) }
                    entry["content"] = list.isEmpty ? nil : list
                case let .preset(preset): entry[presetKey] = preset.map { ["id": $0.id, "name": $0.name] }
                case let .print(layer):
                    // SP2: a print layer of another shape or a newer version is never written over.
                    if PrintLayer.read(entry[PrintLayer.key]) == .unreadable { throw JSONFile.Unreadable(name: fileName) }
                    entry[PrintLayer.key] = layer.flatMap { $0.isEmpty ? nil : $0.json(over: entry[PrintLayer.key]) }
                }
                entries[name] = entry.isEmpty ? nil : entry
            }
            var updated = photos
            updated[side.rawValue] = entries.isEmpty ? nil : entries
            out[marksKey] = updated.isEmpty ? nil : updated
            out["version"] = 1
            out["photoshoot"] = photoshoot
            return out
        }
        return readChecked(in: folder)
    }
}

/// 207-A: he rates and flags the CR2s, so a final with no stars of its own shows its original's
/// stars, and one with no content flags of its own shows its original's flags (each field on its own), through the
/// finals-originals match. Only read: nothing is copied into the Finals side of picks.json.
enum FinalMarks {
    /// `originalOf`: a final's key in its Finals folder to its original's key in the RAW Workbench.
    static func ratings(_ own: [String: Int], originals: [String: Int], originalOf: [String: String]) -> [String: Int] {
        readThrough(own, originals: originals, originalOf: originalOf) { $0 > 0 }
    }

    static func content(_ own: [String: Set<String>], originals: [String: Set<String>], originalOf: [String: String]) -> [String: Set<String>] {
        readThrough(own, originals: originals, originalOf: originalOf) { !$0.isEmpty }
    }

    private static func readThrough<Value>(_ own: [String: Value], originals: [String: Value], originalOf: [String: String],
                                           isSet: (Value) -> Bool) -> [String: Value] {
        var out = own
        for (final, original) in originalOf where !(own[final].map(isSet) ?? false) {
            if let value = originals[original], isSet(value) { out[final] = value }
        }
        return out
    }
}
