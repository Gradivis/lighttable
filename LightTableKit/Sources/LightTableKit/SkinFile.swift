//
//  SkinFile.swift
//  LightTableKit
//
//  SK2 (theme sprint T2): a skin on disk, format version 1, one JSON file `<name>.ltskin`:
//
//      { "format": "lighttable-skin", "version": 1,
//        "manifest": { "name": …, "author": …, "version": …, "licence": … },
//        "colours": { "well": {"light": 0.965, "dark": "#1B1B1B"}, "loupe": 0.055, "accent": "#FF8800", … },
//        "type": { "body": {"size": 13, "weight": "regular"}, "panelTitleSize": 12, … },
//        "spacing": {…}, "radii": {…}, "shadows": {…}, "lines": {…}, "glitch": {…}, "motion": {…},
//        "panelLayout": { … the same object as preferences.json's panelLayout … } }
//
//  Data only: nothing in a skin is ever run. Read as preferences are: every token is optional, a bad value falls back to
//  the standard skin's (and is listed in `problems`), keys this version does not know are kept when the file is written.
//

import Foundation

public struct SkinManifest: Equatable, Sendable {
    public var name: String
    public var author: String
    public var version: String
    public var licence: String

    public init(name: String, author: String = "", version: String = "", licence: String = "") {
        self.name = name
        self.author = author
        self.version = version
        self.licence = licence
    }
}

public enum SkinFileError: Error, Equatable, LocalizedError {
    case notJSON
    case notASkin

    public var errorDescription: String? {
        switch self {
        case .notJSON: "This file can't be read as JSON."
        case .notASkin: "This is not a LightTable skin (it has no \"format\": \"lighttable-skin\")."
        }
    }
}

public struct SkinFile {
    public static let fileExtension = "ltskin"
    public static let format = "lighttable-skin"
    public static let formatVersion = 1

    public var manifest: SkinManifest
    public var skin: Skin
    /// The skin's panel layout, as given: the app reads it with its own `PanelLayout(json:)`. Nil: none, or not an object.
    public var panelLayout: [String: Any]?
    /// What was ignored while reading, one line each (`radii.corner: …`).
    public private(set) var problems: [String] = []
    /// The file as read, so a write keeps what this version does not know.
    private var raw: [String: Any] = [:]

    public init(manifest: SkinManifest, skin: Skin, panelLayout: [String: Any]? = nil) {
        self.manifest = manifest
        self.skin = skin
        self.panelLayout = panelLayout
    }

    public init(data: Data) throws {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { throw SkinFileError.notJSON }
        guard let object = json as? [String: Any], object["format"] as? String == Self.format else { throw SkinFileError.notASkin }
        raw = object
        let manifest = object["manifest"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String { manifest[key] as? String ?? "" }
        self.manifest = SkinManifest(name: text("name"), author: text("author"), version: text("version"), licence: text("licence"))
        skin = Skin()
        if let version = SkinJSON.number(object["version"]), version > Double(Self.formatVersion) {
            problems.append("version: made for a newer LightTable (format \(Int(version))); what this version knows is used")
        }
        var groups: [Skin.Group: [String: Any]] = [:]
        for group in Skin.Group.allCases {
            guard let value = object[group.rawValue] else { continue }
            if let dictionary = value as? [String: Any] { groups[group] = dictionary } else { problems.append("\(group.rawValue): not a group of tokens; ignored") }
        }
        for metric in Skin.Metric.allCases {
            guard let value = groups[metric.group]?[metric.rawValue] else { continue }
            if let number = SkinJSON.number(value), metric.range.contains(number) {
                skin[metric] = number
            } else {
                problems.append("\(metric.group.rawValue).\(metric.rawValue): \(Self.describe(value)) is not a number from \(Self.describe(metric.range.lowerBound)) to \(Self.describe(metric.range.upperBound)); the default \(Self.describe(metric.standard)) is used")
            }
        }
        for style in Skin.TextStyle.allCases {
            guard let value = groups[.type]?[style.rawValue] else { continue }
            if let font = SkinFont(json: value) { skin[style] = font } else { problems.append("type.\(style.rawValue): not a size from 8 to 48 and a known weight; the default is used") }
        }
        for role in Skin.ColourRole.allCases {
            guard let value = groups[.colours]?[role.rawValue] else { continue }
            if let pair = SkinColourPair(json: value) { skin[role] = pair } else { problems.append(Self.colourProblem(role.rawValue)) }
        }
        for tint in Skin.Tint.allCases {
            guard let value = groups[.colours]?[tint.rawValue], !(value is NSNull) else { continue }
            if let pair = SkinColourPair(json: value) { skin[tint] = pair } else { problems.append(Self.colourProblem(tint.rawValue)) }
        }
        if let layout = object["panelLayout"] {
            if let dictionary = layout as? [String: Any] { panelLayout = dictionary } else { problems.append("panelLayout: not an object; ignored") }
        }
    }

    private static func colourProblem(_ name: String) -> String {
        "colours.\(name): not a grey from 0 to 1, a #RRGGBB colour, or {\"light\", \"dark\"} of those; the default is used"
    }

    private static func describe(_ value: Any) -> String {
        if let number = SkinJSON.number(value) { return number == number.rounded() ? String(Int(number)) : String(number) }
        if let text = value as? String { return "\"\(text)\"" }
        return "that value"
    }

    /// The file as JSON: every token of the skin, over what was read (so unknown keys, in each group too, stay).
    public var json: [String: Any] {
        var out = raw
        out["format"] = Self.format
        out["version"] = max(Self.formatVersion, Int(SkinJSON.number(raw["version"]) ?? 0))
        var manifestOut = raw["manifest"] as? [String: Any] ?? [:]
        manifestOut["name"] = manifest.name
        manifestOut["author"] = manifest.author
        manifestOut["version"] = manifest.version
        manifestOut["licence"] = manifest.licence
        out["manifest"] = manifestOut
        var groups: [Skin.Group: [String: Any]] = [:]
        for group in Skin.Group.allCases { groups[group] = raw[group.rawValue] as? [String: Any] ?? [:] }
        for metric in Skin.Metric.allCases { groups[metric.group]?[metric.rawValue] = skin[metric] }
        for style in Skin.TextStyle.allCases { groups[.type]?[style.rawValue] = skin[style].json }
        for role in Skin.ColourRole.allCases { groups[.colours]?[role.rawValue] = skin[role].json }
        for tint in Skin.Tint.allCases { groups[.colours]?[tint.rawValue] = skin[tint]?.json }
        for (group, values) in groups { out[group.rawValue] = values }
        out["panelLayout"] = panelLayout
        return out
    }

    public func data() throws -> Data {
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    }
}
