//
//  ExportFileName.swift
//  LightTable
//
//  FNAME1: the Export sheet's Prefix and Suffix. A file is `prefix + stem + suffix + "." + extension`, the suffix before
//  the extension. Pure, so it is tested without the sheet. The last values typed are kept in preferences.json
//  (`exportFileName`, {"prefix", "suffix"}), as the subfolder is.
//

import Foundation
import LightTableKit

enum ExportFileName {
    static let key = "exportFileName"
    /// The most bytes a file name can have on this file system.
    static let byteLimit = 255

    /// The whole file name. With no prefix and no suffix it is the stem and extension exactly as before (nothing is
    /// cleaned). Otherwise: a "/" or ":" typed in either becomes "-", control characters go, the ends of each are
    /// trimmed of spaces, leading dots of the whole name go (never a hidden file), and when the name would pass 255
    /// bytes the stem is cut from its end (whole characters), then the suffix, then the prefix: the extension is never cut.
    static func name(stem: String, prefix: String, suffix: String, ext: String) -> String {
        let (prefix, suffix) = (clean(prefix), clean(suffix))
        if prefix.isEmpty, suffix.isEmpty { return stem + "." + ext }
        var (head, middle, tail) = (prefix, stem, suffix)
        func bytes() -> Int { head.utf8.count + middle.utf8.count + tail.utf8.count + 1 + ext.utf8.count }
        while bytes() > byteLimit {
            if !middle.isEmpty { middle.removeLast() } else if !tail.isEmpty { tail.removeLast() } else if !head.isEmpty { head.removeLast() } else { break }
        }
        var joined = head + middle + tail
        while joined.hasPrefix(".") { joined.removeFirst() }
        return joined + "." + ext
    }

    /// The name the sheet shows for `original` (its first photo), with the settings' own extension; nil with no photo.
    /// FV2: with `shoot`, the photoshoot's name goes before it (`prefix(typed:stem:shoot:)`).
    static func example(original: URL?, versionName: String?, settings: ExportSettings, shoot: String? = nil) -> String? {
        guard let original else { return nil }
        let settings = Self.settings(settings, for: original, versionName: versionName, shoot: shoot)
        return name(stem: VersionNaming.exportStem(original, versionName: versionName), prefix: settings.namePrefix,
                    suffix: settings.nameSuffix, ext: settings.format.fileExtension)
    }

    /// The name `settings` give `original`'s file.
    static func name(of original: URL, versionName: String?, settings: ExportSettings, shoot: String? = nil) -> String {
        example(original: original, versionName: versionName, settings: settings, shoot: shoot) ?? ""
    }

    // MARK: FV2: the photoshoot's name before every export of a photoshoot's photo

    /// The photoshoot's name with each run of spaces as one hyphen, then a hyphen: "Test Photoshoot" is "Test-Photoshoot-".
    /// LT-PHOTOSHOOT-RENAME: brackets go, so "Forest Cabin (Elba)" is "Forest-Cabin-Elba-".
    /// LT-RENAME-UI: a run of hyphens is one, so "Nova Nights - Part One" is "Nova-Nights-Part-One-", not "Nova-Nights---Part-One-".
    static func shootPrefix(_ shoot: String) -> String {
        let prefix = collapsed(legacyShootPrefix(shoot))
        return prefix == "-" ? "" : prefix
    }

    /// Every spelling a photoshoot's finals may start with: the prefix, and the one before LT-RENAME-UI (hyphen runs kept)
    /// when it differs, longest first.
    static func shootPrefixes(_ shoot: String) -> [String] {
        let (now, before) = (shootPrefix(shoot), legacyShootPrefix(shoot))
        return now == before || now.isEmpty ? [now] : [before, now]
    }

    private static func legacyShootPrefix(_ shoot: String) -> String {
        let words = clean(shoot).filter { !"()[]".contains($0) }.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? "" : words.joined(separator: "-") + "-"
    }

    private static func collapsed(_ text: String) -> String {
        var out = text
        while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
        return out
    }

    /// `stem` with the photoshoot's prefix before it, unless it starts with it already (in any case): never doubled.
    /// LT-PHOTOSHOOT-RENAME: nor put before a stem that starts with an earlier name's prefix (`aliases`).
    static func shootStem(_ stem: String, shoot: String?, aliases: [String] = []) -> String {
        guard let shoot, case let prefix = shootPrefix(shoot), !prefix.isEmpty, !hasShootPrefix(stem, shoot: shoot, aliases: aliases) else { return stem }
        return prefix + stem
    }

    /// Whether `stem` starts with the prefix of the photoshoot's name or of any of its earlier names (any case).
    static func hasShootPrefix(_ stem: String, shoot: String, aliases: [String] = []) -> Bool {
        ([shoot] + aliases).flatMap(shootPrefixes).contains { !$0.isEmpty && hasShootPrefix(stem, $0) }
    }

    /// The prefix a photoshoot's photo is named with: the photoshoot's, then the one typed; only the typed one when the
    /// stem or the typed prefix already holds the photoshoot's (spaces read as hyphens, any case).
    static func prefix(typed: String, stem: String, shoot: String?, aliases: [String] = []) -> String {
        guard let shoot, case let prefix = shootPrefix(shoot), !prefix.isEmpty else { return typed }
        let typedClean = clean(typed)
        let typedAsName = collapsed(typedClean.split(whereSeparator: \.isWhitespace).joined(separator: "-"))
        if hasShootPrefix(stem, shoot: shoot, aliases: aliases) || typedAsName.lowercased().contains(String(prefix.dropLast()).lowercased()) { return typed }
        return prefix + typedClean
    }

    /// `settings` for one photo of a photoshoot: its name prefix as `prefix(typed:stem:shoot:)` gives it.
    static func settings(_ settings: ExportSettings, for original: URL, versionName: String?, shoot: String?, aliases: [String] = []) -> ExportSettings {
        guard shoot != nil else { return settings }
        var out = settings
        out.namePrefix = prefix(typed: settings.namePrefix, stem: VersionNaming.exportStem(original, versionName: versionName), shoot: shoot, aliases: aliases)
        return out
    }

    private static func hasShootPrefix(_ stem: String, _ prefix: String) -> Bool {
        stem.lowercased().hasPrefix(prefix.lowercased())
    }

    private static func clean(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
    }

    /// The last prefix and suffix typed; empty when none, or when something else is stored there.
    static func last(in store: PreferencesStore = .shared) -> (prefix: String, suffix: String) {
        let stored = store.object(forKey: key) as? [String: Any]
        return (stored?["prefix"] as? String ?? "", stored?["suffix"] as? String ?? "")
    }

    /// Left as it is when something unreadable is stored there; other keys of a stored entry are kept.
    static func remember(prefix: String, suffix: String, in store: PreferencesStore = .shared) {
        if store.holdsUnreadable(key) { return }
        var all: [String: Any] = [:]
        if let stored = store.object(forKey: key) {
            guard let known = stored as? [String: Any] else { return }
            all = known
        }
        all["prefix"] = prefix
        all["suffix"] = suffix
        store.set(all, forKey: key)
    }
}
