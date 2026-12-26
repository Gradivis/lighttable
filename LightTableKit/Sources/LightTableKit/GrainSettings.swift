//
//  GrainSettings.swift
//  LightTableKit
//
//  GRAIN1 slice G1c: the photo's Film Grain, LightTable's own `lt:grain` in its sidecar
//  (never in `lc:settings`: the engine drops keys it does not know). `{"v":1,"amount","size","roughness","colour",
//  "tone","iso","seed"}`; no property is no Film Grain. Fields this build does not know are kept on every write; a newer
//  `v` or text that can't be read is never written over (the `lt:neuralStrokes` rule). The seed is the photo's own:
//  made when Film Grain is first switched on, never copied by paste or presets.
//

import Foundation

public struct GrainSettings: Equatable, Sendable {
    public static let version = 1
    /// The ISO levels the engine knows (grain1/model.rs); another number is kept as stored and the engine draws 400.
    public static let isoLevels = [100, 400, 800, 3200]
    public static let knownKeys: Set<String> = ["v", "amount", "size", "roughness", "colour", "tone", "iso", "seed"]

    public var amount: Double { didSet { amount = Self.clamp(amount, 0...100, 0) } }
    public var size: Double { didSet { size = Self.clamp(size, 0...100, 25) } }
    public var roughness: Double { didSet { roughness = Self.clamp(roughness, 0...100, 50) } }
    public var colour: Double { didSet { colour = Self.clamp(colour, 0...100, 0) } }
    public var tone: Double { didSet { tone = Self.clamp(tone, -100...100, 0) } }
    public var iso: Int
    public var seed: UInt32
    /// The fields a newer build wrote that this one does not know, as sorted JSON object text (nil: none).
    public var unknown: String?

    public init(amount: Double = 0, size: Double = 25, roughness: Double = 50, colour: Double = 0, tone: Double = 0, iso: Int = 400,
                seed: UInt32, unknown: String? = nil) {
        self.amount = Self.clamp(amount, 0...100, 0)
        self.size = Self.clamp(size, 0...100, 25)
        self.roughness = Self.clamp(roughness, 0...100, 50)
        self.colour = Self.clamp(colour, 0...100, 0)
        self.tone = Self.clamp(tone, -100...100, 0)
        self.iso = iso
        self.seed = seed
        self.unknown = unknown
    }

    /// Film Grain switched on for the first time on a photo: the defaults with a seed of its own.
    public static func switchedOn() -> GrainSettings { GrainSettings(seed: freshSeed()) }

    /// Never 0, the engine's default seed (the same pattern on every photo).
    public static func freshSeed() -> UInt32 { UInt32.random(in: 1...UInt32.max) }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }

    // MARK: Writing

    /// The known fields; `seed` false for a preset, which never carries one.
    public func object(seed withSeed: Bool = true) -> [String: Any] {
        var out: [String: Any] = ["v": Self.version, "amount": amount, "size": size, "roughness": roughness, "colour": colour,
                                  "tone": tone, "iso": iso]
        if withSeed { out["seed"] = seed }
        return out
    }

    /// The known fields over the unknown ones: what the sidecar and a history step keep.
    public var stored: [String: Any] {
        var out = unknown.flatMap(Self.object) ?? [:]
        for (key, value) in object() { out[key] = value }
        return out
    }

    /// The sidecar's text, sorted keys.
    public var json: String { Self.text(stored) }

    /// What `lt.grain` takes: the known fields only (the engine refuses a known key of the wrong type).
    public var engineObject: [String: Any] {
        var out = object()
        out["v"] = nil
        return out
    }

    /// Paste and presets (Q4): these settings onto a photo that has `target` (nil: none), with the target's own seed, or
    /// a fresh one when it has none; never this one's. The target's unknown fields stay, this one's are not copied.
    public func pasted(over target: GrainSettings?) -> GrainSettings {
        var out = self
        out.seed = target?.seed ?? Self.freshSeed()
        out.unknown = target?.unknown
        return out
    }

    // MARK: Reading

    /// What a sidecar's text says. No text: no Film Grain, writable. Version 1: its settings, writable. A newer version
    /// or text that can't be read: no Film Grain drawn, and the text is never written over or removed.
    public struct Reading: Equatable, Sendable {
        public var grain: GrainSettings?
        public var writable: Bool
        /// The newer version found, for the words; nil otherwise.
        public var newer: Int?

        public init(grain: GrainSettings?, writable: Bool, newer: Int? = nil) {
            (self.grain, self.writable, self.newer) = (grain, writable, newer)
        }

        public var writeRefusal: String? {
            if let newer { return "Film Grain on this photo was set by a newer LightTable (format \(newer)), so this one leaves it as it is." }
            return writable ? nil : "Film Grain in this photo's sidecar can't be read, so it is left as it is."
        }
    }

    public static func read(_ text: String?) -> Reading {
        guard let text else { return Reading(grain: nil, writable: true) }
        guard let object = object(text), let v = whole(object["v"]) else { return Reading(grain: nil, writable: false) }
        if v > version { return Reading(grain: nil, writable: false, newer: v) }
        guard v == version, let grain = settings(object) else { return Reading(grain: nil, writable: false) }
        return Reading(grain: grain, writable: true)
    }

    /// A version 1 object's settings: a missing or bad field at its default (seed 0, the engine's), every key this build
    /// does not know kept. Nil for another version.
    public static func settings(_ object: [String: Any]) -> GrainSettings? {
        guard whole(object["v"]) == version else { return nil }
        let number = { (key: String, fallback: Double) -> Double in
            guard let n = object[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return fallback }
            return n.doubleValue
        }
        let iso = whole(object["iso"]) ?? 400
        let seed = whole(object["seed"]).flatMap { UInt32(exactly: $0) } ?? 0
        let rest = object.filter { !knownKeys.contains($0.key) }
        return GrainSettings(amount: number("amount", 0), size: number("size", 25), roughness: number("roughness", 50),
                             colour: number("colour", 0), tone: number("tone", 0), iso: iso, seed: seed,
                             unknown: rest.isEmpty ? nil : text(rest))
    }

    /// A preset's `ltGrain` (no seed): its settings with seed 0, which `pasted(over:)` replaces. Nil when it is not a
    /// version 1 object.
    public static func preset(_ value: Any?) -> GrainSettings? { (value as? [String: Any]).flatMap(settings) }

    private static func whole(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == n.doubleValue.rounded() else { return nil }
        return Int(exactly: n.doubleValue)
    }

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func text(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
