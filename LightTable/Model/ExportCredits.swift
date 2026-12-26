//
//  ExportCredits.swift
//  LightTable
//
//  E1m: who each persona's exports credit, by persona id (Persona.id, the value galleries
//  carry). Kept in preferences.json (SET1; before, as JSON data under one UserDefaults key, imported once) under
//  `exportCredits`: {"<persona id>": {"artistName", "copyrightTemplate", "website"}}. None are written to begin
//  with. A persona with no record
//  (any new one) resolves to nil: nothing is credited. `{year}` in the copyright is the export's
//  year. The exporter never sees this, only the ExportMetadata it resolves to. No UI yet (E2). Wording is PLACEHOLDER.
//

import Foundation
import LightTableKit

struct PersonaCredit: Codable, Equatable {
    var artistName: String
    /// `{year}` is replaced by the export's year.
    var copyrightTemplate: String
    var website: String
}

enum ExportCredits {
    static let key = "exportCredits"

    /// The records written while preferences.json has none. There are none, so nothing is written.
    static let seeded: [String: PersonaCredit] = [:]

    /// The stored records, seeding them first if the key is absent. A value that can't be read gives none and is left
    /// as it is.
    static func records(in store: PreferencesStore = .shared) -> [String: PersonaCredit] {
        if store.holdsUnreadable(key) { return [:] }
        guard let stored = store.object(forKey: key) else {
            guard !seeded.isEmpty else { return [:] }
            save(seeded, in: store)
            return seeded
        }
        guard let records = decoded(stored) else { return [:] }
        return records
    }

    /// The records in a stored value; nil when it isn't a map of them.
    static func decoded(_ stored: Any) -> [String: PersonaCredit]? {
        guard stored is [String: Any], JSONSerialization.isValidJSONObject(stored),
              let data = try? JSONSerialization.data(withJSONObject: stored) else { return nil }
        return try? JSONDecoder().decode([String: PersonaCredit].self, from: data)
    }

    static func save(_ records: [String: PersonaCredit], in store: PreferencesStore = .shared) {
        guard let data = try? JSONEncoder().encode(records),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        store.set(json, forKey: key)
    }

    /// What an export for `persona` made in `year` credits, or nil when there is no record or it is all blank.
    static func metadata(for persona: String?, year: Int, in records: [String: PersonaCredit]) -> ExportMetadata? {
        guard let persona, let record = records[persona] else { return nil }
        let given = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s }
        let credit = ExportMetadata(artist: given(record.artistName),
                                    copyright: given(record.copyrightTemplate.replacingOccurrences(of: "{year}", with: String(year))),
                                    website: given(record.website))
        return credit.isEmpty ? nil : credit
    }
}
