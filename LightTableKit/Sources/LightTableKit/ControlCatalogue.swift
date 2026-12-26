//
//  ControlCatalogue.swift
//  LightTableKit
//
//  S3a step 1: the develop controls the first editor offers, as `lightcraft-cli controls --json` lists them (0.21.1:
//  125 controls). A snapshot is kept as a test fixture; a contract test compares it with the live CLI so a LightCraft
//  release that moves or renames a control is noticed. Control ids are the CLI's (`light.exposure`, `mixer.red.hue`);
//  they are NOT paths into the `lc:settings` JSON (that uses snake_case and other names), so edits are held and
//  rendered by id (`render --set id=value`) and only the save step ever touches the settings JSON.
//

import Foundation

public struct Control: Equatable, Sendable, Codable {
    public var id: String
    public var label: String
    public var section: String
    public var min: Double
    public var max: Double
    public var defaultValue: Double
    public var step: Double
    public var decimals: Int
    /// How the slider's track is drawn (`plain`, `centered`, `temp`, `tint`, `hue`, `sat`, `lum`, `gradient`, `rainbow`).
    public var track: String

    public init(id: String, label: String, section: String, min: Double, max: Double, defaultValue: Double,
                step: Double, decimals: Int, track: String) {
        self.id = id
        self.label = label
        self.section = section
        self.min = min
        self.max = max
        self.defaultValue = defaultValue
        self.step = step
        self.decimals = decimals
        self.track = track
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, section, min, max, step, decimals, track
        case defaultValue = "default"
    }

    private struct Track: Codable { var kind: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        section = try c.decode(String.self, forKey: .section)
        min = try c.decode(Double.self, forKey: .min)
        max = try c.decode(Double.self, forKey: .max)
        defaultValue = try c.decode(Double.self, forKey: .defaultValue)
        step = try c.decode(Double.self, forKey: .step)
        decimals = try c.decode(Int.self, forKey: .decimals)
        track = try c.decode(Track.self, forKey: .track).kind
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(section, forKey: .section)
        try c.encode(min, forKey: .min)
        try c.encode(max, forKey: .max)
        try c.encode(defaultValue, forKey: .defaultValue)
        try c.encode(step, forKey: .step)
        try c.encode(decimals, forKey: .decimals)
        try c.encode(Track(kind: track), forKey: .track)
    }

    /// A value held to the control's range and its decimals.
    public func clamped(_ value: Double) -> Double {
        let held = Swift.min(Swift.max(value, min), max)
        let scale = pow(10.0, Double(decimals))
        return (held * scale).rounded() / scale
    }

    /// The value as the CLI's `--set id=value` takes it.
    public func text(_ value: Double) -> String {
        String(format: "%.\(decimals)f", clamped(value))
    }
}

public struct ControlCatalogue: Equatable, Sendable {
    public let controls: [Control]
    private let index: [String: Int]

    public init(_ controls: [Control]) {
        self.controls = controls
        var built: [String: Int] = [:]
        for (position, control) in controls.enumerated() where built[control.id] == nil { built[control.id] = position }
        index = built
    }

    /// `lightcraft-cli controls --json`'s output (a JSON array; the live `value` field is ignored).
    public static func decode(_ data: Data) throws -> ControlCatalogue {
        ControlCatalogue(try JSONDecoder().decode([Control].self, from: data))
    }

    public subscript(id: String) -> Control? { index[id].map { controls[$0] } }

    /// Sections in the order the CLI lists them first.
    public var sections: [String] {
        var seen = Set<String>()
        return controls.compactMap { seen.insert($0.section).inserted ? $0.section : nil }
    }

    public func controls(in section: String) -> [Control] { controls.filter { $0.section == section } }

    /// What a newer CLI's list differs by from this snapshot. `missing` and `changed` fail the contract; `added` is only reported.
    public struct Difference: Equatable, Sendable {
        public var missing: [String] = []
        public var changed: [String] = []
        public var added: [String] = []
        public var isCompatible: Bool { missing.isEmpty && changed.isEmpty }
    }

    /// This snapshot against the live list: every id here must still be there with the same range, default and decimals.
    public func difference(from live: ControlCatalogue) -> Difference {
        var result = Difference()
        for control in controls {
            guard let now = live[control.id] else { result.missing.append(control.id); continue }
            if now.min != control.min || now.max != control.max || now.defaultValue != control.defaultValue
                || now.decimals != control.decimals { result.changed.append(control.id) }
        }
        result.added = live.controls.map(\.id).filter { self[$0] == nil }
        return result
    }
}
