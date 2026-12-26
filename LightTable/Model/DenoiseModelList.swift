import Foundation

/// One entry of the denoise model picker: the built-in Classic denoiser or a model from the engine's list.
struct DenoiseModelChoice: Equatable, Sendable, Identifiable {
    /// Classic stands for the engine's `null` model (its built-in denoiser); no engine model has an empty id.
    static let classicID = ""

    var id: String
    var name: String
    var licenceName: String
    var sizeBytes: Int
    var installed: Bool
    var selected: Bool
    var isClassic: Bool { id == Self.classicID }
}

/// Reads the engine's `denoise.models.list` answer and writes `denoise.models.select`.
enum DenoiseModelList {
    static let classicName = "Classic"

    /// Classic first, then installed models, then the ones not installed, each in the engine's order. Classic is
    /// selected when no model is chosen; a broken answer still offers Classic.
    static func parse(_ answer: [String: Any]) -> [DenoiseModelChoice] {
        let rows = (answer["models"] as? [[String: Any]] ?? []).compactMap { row -> DenoiseModelChoice? in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let name = (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            let licence = (row["licence"] as? [String: Any])?["name"] as? String ?? ""
            return DenoiseModelChoice(id: id, name: name, licenceName: licence, sizeBytes: (row["sizeBytes"] as? NSNumber)?.intValue ?? 0,
                                      installed: row["installed"] as? Bool ?? false, selected: row["selected"] as? Bool ?? false)
        }
        let chosen = (answer["model"] as? String) ?? ""
        let classicSelected = chosen.isEmpty || !rows.contains { $0.selected && $0.installed }
        let classic = DenoiseModelChoice(id: DenoiseModelChoice.classicID, name: classicName, licenceName: "", sizeBytes: 0,
                                         installed: true, selected: classicSelected)
        let fixed = rows.map { row in
            var row = row
            row.selected = row.selected && row.installed && !classicSelected
            return row
        }
        return [classic] + fixed.filter(\.installed) + fixed.filter { !$0.installed }
    }

    static func parse(json: String) -> [DenoiseModelChoice] {
        parse((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:])
    }

    /// The engine command that chooses `id` (Classic sends `null`).
    static func selectCommand(_ id: String) -> (id: String, params: [String: Any]) {
        ("denoise.models.select", ["id": id == DenoiseModelChoice.classicID ? NSNull() : id])
    }

    /// The models on disk besides Classic, for the line under the picker.
    static func installedLine(_ choices: [DenoiseModelChoice]) -> String {
        let names = choices.filter { $0.installed && !$0.isClassic }.map(\.name)
        return "Installed: " + (names.isEmpty ? "none" : names.joined(separator: ", "))
    }
}
