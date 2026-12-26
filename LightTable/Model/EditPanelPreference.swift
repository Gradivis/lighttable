//
//  EditPanelPreference.swift
//  LightTable
//
//  Dock slice: whether the editing panel is shown is a preference, kept across photos, loupe
//  closes and launches until the slider button or E hides it. Only the preference: the editing itself is EditSession's.
//  A store that can't be read or written just means "not shown".
//

import Foundation

struct EditPanelPreference {
    static let key = "LightTable.editPanelShown"

    var load: () throws -> Any?
    var save: (Bool) throws -> Void

    var shown: Bool { ((try? load()) ?? nil) as? Bool ?? false }

    func set(_ shown: Bool) { try? save(shown) }

    /// SET1: in preferences.json's `ui` map.
    static var standard: EditPanelPreference { preferences(.shared) }

    static func preferences(_ store: PreferencesStore) -> EditPanelPreference {
        EditPanelPreference(load: { UISettings.value(key, in: store) }, save: { store.setUI($0, forKey: key) })
    }
}
