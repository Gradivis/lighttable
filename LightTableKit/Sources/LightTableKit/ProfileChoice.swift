//
//  ProfileChoice.swift
//  LightTableKit
//
//  One entry of the engine's `profiles.list` (id, name, group), for the Profile drop-down in the Presets box. The ids
//  and groups are the engine's own; LightTable adds none.
//

import Foundation

public struct ProfileChoice: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let group: String

    public init(id: String, name: String, group: String) {
        self.id = id
        self.name = name
        self.group = group
    }

    /// `profiles.list`'s result: entries without an id are skipped; a missing name shows the id, a missing group "Other".
    /// A camera profile's name carries its camera model, so two of one name for different bodies can be told apart
    /// in the menu, Favourites and Recent (which all keep ids, so only the label changes).
    public static func decode(_ list: [[String: Any]]) -> [ProfileChoice] {
        list.compactMap { entry in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            var name = (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            if let model = (entry["cameraModel"] as? String)?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
                // PLACEHOLDER WORDING: The user to change.
                name = "\(name) (\(model))"
            }
            let group = (entry["group"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Other"
            return ProfileChoice(id: id, name: name, group: group)
        }
    }

    /// The choices by group, groups in the order the engine first lists them, each group's entries in the engine's order.
    public static func grouped(_ choices: [ProfileChoice]) -> [(group: String, choices: [ProfileChoice])] {
        var order: [String] = []
        var byGroup: [String: [ProfileChoice]] = [:]
        for choice in choices {
            if byGroup[choice.group] == nil { order.append(choice.group) }
            byGroup[choice.group, default: []].append(choice)
        }
        return order.map { ($0, byGroup[$0] ?? []) }
    }
}
