//
//  SectionEye.swift
//  LightTable
//
//  EYE1: the eye on an editing panel's header shows or hides that panel's adjustments on
//  the photo, as Lightroom's panel switch. Only the four panels that are exactly one of the engine's own sections get one:
//  the engine keeps the switch in the settings document (`disabled_sections`, so the sidecar's `lc:settings`), keeps every
//  value, and leaves the section out of every render (loupe, grid, export, finals, versions, LightTable Mobile). The other
//  panels share an engine section with another panel, so they have no eye. Copy/paste never carries the switch.
//

import Foundation

enum SectionEye {
    /// Editing panel id to the engine's section id.
    static let sections: [String: String] = [
        "lensCorrections": "optics", "lensBlur": "lensBlur", "transform": "geometry", "calibration": "calibration",
    ]

    static func section(forPanel id: String) -> String? { sections[id] }

    /// The engine section a control belongs to, by its catalogue id's prefix (`optics.distortion`), among the four.
    static func section(forControl id: String) -> String? {
        guard let prefix = id.split(separator: ".").first.map(String.init) else { return nil }
        return Set(sections.values).contains(prefix) ? prefix : nil
    }

    private static func settings(_ document: String?) -> [String: Any]? {
        document.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    /// Whether the section shows on the photo. nil: no document (the CLI path), so no eye.
    static func isOn(_ section: String, document: String?) -> Bool? {
        guard let settings = settings(document) else { return nil }
        return !((settings["disabled_sections"] as? [String]) ?? []).contains(section)
    }

    /// The `develop.merge` parameters that switch the section on or off, every other section left as it is. nil when
    /// there is no document or nothing would change.
    static func mergeParams(_ section: String, on: Bool, document: String?) -> String? {
        guard let settings = settings(document) else { return nil }
        let off = (settings["disabled_sections"] as? [String]) ?? []
        guard off.contains(section) == on else { return nil }
        let next = on ? off.filter { $0 != section } : off + [section]
        let params: [String: Any] = ["label": on ? EditWords.showSection : EditWords.hideSection,
                                     "settings": ["disabled_sections": next]]
        guard let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
