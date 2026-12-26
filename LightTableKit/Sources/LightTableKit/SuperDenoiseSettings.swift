//
//  SuperDenoiseSettings.swift
//  LightTableKit
//
//  Slice RF2: the photo's Neural Denoise setting (`lt:superDenoise` in its sidecar). HIST2 moved it from the Mac app
//  into the kit, because it is now part of an edit snapshot (EditState) and so of the undo stack and the saved history.
//

import Foundation

/// Super Denoise for one photo: on or off, and how much of the denoised picture is mixed in (0...100, 30 to begin with).
public struct SuperDenoiseSettings: Equatable, Sendable {
    public static let defaultAmount = 30
    public static let range = 0...100

    public var on: Bool
    public var amount: Int { didSet { amount = Self.clamped(amount) } }

    public init(on: Bool = false, amount: Int = defaultAmount) {
        self.on = on
        self.amount = Self.clamped(amount)
    }

    /// The mix, 0...1.
    public var t: Double { Double(amount) / 100 }
    /// Something to mix in: on, with an Amount above 0. Otherwise the picture is today's alone.
    public var blends: Bool { on && amount > 0 }

    public static func clamped(_ amount: Int) -> Int { min(range.upperBound, max(range.lowerBound, amount)) }

    /// `{"amount":30,"on":true}`.
    public var json: String { "{\"amount\":\(amount),\"on\":\(on)}" }

    /// What a sidecar's text says. No text: the defaults, writable. A JSON object: its fields, a missing or bad one at its
    /// default. Anything else: the defaults, and the text is never written over (as unreadable neural strokes).
    public struct Reading: Equatable, Sendable {
        public var settings: SuperDenoiseSettings
        public var writable: Bool

        public init(settings: SuperDenoiseSettings, writable: Bool) {
            self.settings = settings
            self.writable = writable
        }
    }

    public static func read(_ text: String?) -> Reading {
        guard let text else { return Reading(settings: SuperDenoiseSettings(), writable: true) }
        guard let data = text.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return Reading(settings: SuperDenoiseSettings(), writable: false)
        }
        return Reading(settings: settings(object), writable: true)
    }

    /// The fields of a JSON object, a missing or bad one at its default.
    public static func settings(_ object: [String: Any]) -> SuperDenoiseSettings {
        let on = (object["on"] as? Bool) ?? false
        let amount = (object["amount"] as? NSNumber).flatMap { number -> Int? in
            let value = number.doubleValue
            return value.isFinite ? Int(value.rounded()) : nil
        } ?? defaultAmount
        return SuperDenoiseSettings(on: on, amount: amount)
    }
}
