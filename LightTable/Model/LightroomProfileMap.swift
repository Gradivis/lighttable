//
//  LightroomProfileMap.swift
//  LightTable
//
//  PP1: the profile a Lightroom preset names in `crs:CameraProfile`, which the engine's
//  `preset.import` leaves unmapped, matched to the nearest built-in LightCraft profile. Every match is approximate: no
//  Adobe or camera-maker profile is reproduced, the preset only gets the closest look LightCraft has, and the import
//  sheet says so. Names not in the table stay unmapped. `crs:Look` stays the engine's own (`profile_refs.rs`).
//

import Foundation

enum LightroomProfileMap {
    /// Lightroom `CameraProfile` names (lower case, single spaces) and the LightCraft profile standing in for each.
    static let table: [String: String] = [
        // Lightroom's default before 2018; the engine stands its starting look in for it too (docs/xmp-interop.md).
        "adobe standard": "lc.color",
        // Camera Matching: the maker's own JPEG looks.
        "camera standard": "lc.color",
        "camera neutral": "lc.neutral",
        "camera vivid": "lc.vivid",
        "camera landscape": "lc.landscape",
        "camera portrait": "lc.portrait",
        "camera monochrome": "lc.mono",
        // Fujifilm's Camera Matching names.
        "camera provia/standard": "lc.color",
        "camera velvia/vivid": "lc.vivid",
        "camera astia/soft": "lc.portrait",
        "camera acros": "lc.mono",
    ]

    /// The engine's own names for the profiles above (`profiles.list`, group Basic), for the import sheet.
    static let names = ["lc.color": "Color", "lc.neutral": "Neutral", "lc.vivid": "Vivid", "lc.landscape": "Landscape",
                        "lc.portrait": "Portrait", "lc.mono": "Monochrome"]

    /// The LightCraft profile id for a `CameraProfile` name; nil when there is no honest stand-in.
    static func profileID(forCameraProfile name: String) -> String? {
        table[name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()]
    }

    /// The `CameraProfile` a preset file names: an XMP attribute or element, or an `.lrtemplate` field. nil for any
    /// other file (a zip) or when it names none.
    static func cameraProfile(inFile url: URL) -> String? {
        guard ["xmp", "lrtemplate"].contains(url.pathExtension.lowercased()),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return cameraProfile(inText: text)
    }

    static func cameraProfile(inText text: String) -> String? {
        let pattern = /CameraProfile\s*(?:=\s*"|>)([^"<]*)/
        guard let match = text.firstMatch(of: pattern) else { return nil }
        let name = match.1.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
