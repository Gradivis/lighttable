//
//  DenoiseRules.swift
//  LightTable
//
//  LL-d: Classic Denoise amounts by camera model and ISO band, one
//  JSON file beside preferences.json and the Presets folder (Application Support/LightTable, kept across updates):
//  `denoise-rules.json`, `{"version": 1, "rules": [{"camera": "Canon EOS 5D Mark III", "isoFrom": 3200, "isoTo": 6399,
//  "amount": 30}]}`. `camera` empty: any camera; `isoTo` absent: and above. The first rule that matches wins, in the
//  order Settings lists them. Classic only: a rule never turns Neural Denoise on. Keys this version does not know stay.
//

import Foundation
import LightTableKit
import Observation

struct DenoiseRule: Equatable, Identifiable, Sendable {
    var id = UUID()
    /// The camera's model as its files say it (TIFF Model), matched ignoring case and spaces at either end; empty: any.
    var camera: String
    var isoFrom: Int
    /// Inclusive; nil: no upper end.
    var isoTo: Int?
    /// Classic Denoise's slider, 0 to 100.
    var amount: Int

    func matches(model: String?, iso: Int) -> Bool {
        let wanted = camera.trimmingCharacters(in: .whitespaces)
        if !wanted.isEmpty {
            guard let model, model.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(wanted) == .orderedSame else { return false }
        }
        return iso >= isoFrom && isoTo.map { iso <= $0 } ?? true
    }

    /// One line for Settings and a skipped photo's reason: "Canon EOS R6m2, ISO 3200 to 6399: 30".
    var summary: String {
        let who = camera.trimmingCharacters(in: .whitespaces).isEmpty ? "Any camera" : camera
        let band = isoTo.map { "ISO \(isoFrom) to \($0)" } ?? "ISO \(isoFrom) and above"
        return "\(who), \(band): \(amount)"
    }
}

enum DenoiseRuleWords {
    static let section = "Denoise Rules"
    static let footer = "A Classic Denoise amount by camera and ISO. It is the start value of a photo opened untouched for the first time (kept when it is first saved), and Apply Denoise Rule sets it on checked photos. The first rule that matches is used. Neural Denoise is never turned on by a rule."
    static let apply = "Apply Denoise Rule"
    static let noRule = "no denoise rule matches its camera and ISO"
    static let noISO = "its files give no ISO"
    static let neuralOn = "Neural Denoise is on: a rule sets Classic Denoise only"
}

@MainActor
@Observable
final class DenoiseRules {
    nonisolated static let fileName = "denoise-rules.json"
    static let version = 1
    static let shared = DenoiseRules()

    private(set) var rules: [DenoiseRule] = []
    /// A file that can't be read (or is newer) is never written over; Settings says so.
    private(set) var problem: String?
    @ObservationIgnored let url: URL

    init(folder: URL = AppSettings.defaultFolder) {
        url = folder.appending(path: Self.fileName)
        reload()
    }

    func reload() {
        problem = nil
        guard FileManager.default.fileExists(atPath: url.path) else { rules = []; return }
        guard let object = JSONFile.read(url) else { problem = "\(Self.fileName) can't be read, so it is left as it is."; rules = []; return }
        if let v = object["version"] as? Int, v > Self.version {
            problem = "\(Self.fileName) was written by a newer LightTable, so it is read only."
        }
        rules = Self.rules(in: object)
    }

    nonisolated static func rules(in object: [String: Any]) -> [DenoiseRule] {
        (object["rules"] as? [[String: Any]] ?? []).compactMap { row in
            guard let from = row["isoFrom"] as? Int, let amount = row["amount"] as? Int else { return nil }
            return DenoiseRule(camera: row["camera"] as? String ?? "", isoFrom: max(0, from), isoTo: row["isoTo"] as? Int,
                               amount: min(100, max(0, amount)))
        }
    }

    /// Saves `rules` in this order. Unknown keys at the top and in each row (matched by place) stay.
    func save(_ new: [DenoiseRule]) throws {
        guard problem == nil else { throw CocoaError(.fileWriteNoPermission) }
        try JSONFile.write(url, version: Self.version) { old in
            var out = old
            let oldRows = old["rules"] as? [[String: Any]] ?? []
            out["rules"] = new.enumerated().map { index, rule -> [String: Any] in
                var row = index < oldRows.count ? oldRows[index] : [:]
                row["camera"] = rule.camera.trimmingCharacters(in: .whitespaces)
                row["isoFrom"] = rule.isoFrom
                row["isoTo"] = rule.isoTo ?? NSNull()
                row["amount"] = rule.amount
                return row
            }
            out["version"] = Self.version
            return out
        }
        rules = new
    }

    /// The amount the first matching rule gives a photo of `model` at `iso`; nil when none does (or the ISO is unknown).
    nonisolated static func amount(in rules: [DenoiseRule], model: String?, iso: Int?) -> Int? {
        guard let iso else { return nil }
        return rules.first { $0.matches(model: model, iso: iso) }?.amount
    }
}

/// LL-e: a rule's amount as a start value, and Apply Denoise Rule on checked photos.
enum DenoiseStart {
    /// The rules as the file has them, read off the main actor (the engine reads them when an untouched photo opens).
    nonisolated static func read(folder: URL = AppSettings.defaultFolder) -> [DenoiseRule] {
        JSONFile.read(folder.appending(path: DenoiseRules.fileName)).map(DenoiseRules.rules(in:)) ?? []
    }

    /// `settings` (an engine settings document) with Classic Denoise at `amount`: `enhance.denoise`, its own switch left
    /// to follow the amount. Nil when the document can't be read. Neural Denoise is LightTable's own and not in it.
    nonisolated static func setting(_ amount: Int, in settings: String) -> String? {
        guard var object = (try? JSONSerialization.jsonObject(with: Data(settings.utf8))) as? [String: Any] else { return nil }
        var enhance = object["enhance"] as? [String: Any] ?? [:]
        enhance["denoise"] = Double(amount)
        enhance["denoise_on"] = nil
        object["enhance"] = enhance
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The start of a photo opened untouched: `settings` with the matching rule's amount, else as it is.
    nonisolated static func applied(to settings: String, model: String?, iso: Int?, rules: [DenoiseRule]) -> String {
        guard let amount = DenoiseRules.amount(in: rules, model: model, iso: iso), amount > 0 else { return settings }
        return setting(amount, in: settings) ?? settings
    }
}

/// LL-e: Apply Denoise Rule on checked photos: each opened as its own edit session (EditSessions, as Paste Settings to
/// Selection), Classic Denoise set to its rule's amount as one edit, saved and let go. A photo with Neural Denoise on,
/// with no matching rule or no ISO is skipped and listed with why. Never turns Neural Denoise on.
@MainActor
enum DenoiseRuleApply {
    struct Summary: Equatable {
        var changed: [URL] = []
        /// ALT-PASTE-TARGET: which version of each changed photo took it.
        var versions = VersionTally()
        var skipped: [(file: URL, reason: String)] = []

        static func == (a: Summary, b: Summary) -> Bool {
            a.changed == b.changed && a.versions == b.versions && a.skipped.map(\.file) == b.skipped.map(\.file) && a.skipped.map(\.reason) == b.skipped.map(\.reason)
        }

        var text: String {
            var lines = [versions.sentence("Classic Denoise set on \(changed.count) \(changed.count == 1 ? "photo" : "photos")")]
            lines += skipped.map { "\($0.file.lastPathComponent): \($0.reason)." }
            return lines.joined(separator: "\n")
        }
    }

    /// What camera and ISO a file says (ImageIO, blocking).
    typealias Reader = @Sendable (URL) -> (model: String?, iso: Int?)
    static let fileFacts: Reader = { url in let d = PhotoDetails.read(url); return (d.model, d.iso) }

    static func apply(to files: [URL], rules: [DenoiseRule], context: LoupeEditor.Context, sessions: EditSessions = .shared,
                      facts: @escaping Reader = fileFacts) async -> Summary {
        var summary = Summary()
        let catalogue: ControlCatalogue
        do { catalogue = try await context.catalogue() } catch {
            summary.skipped = files.map { ($0, error.localizedDescription) }
            return summary
        }
        guard let classic = catalogue[DenoiseWords.classicID] else {
            summary.skipped = files.map { ($0, "the engine has no Classic Denoise") }
            return summary
        }
        let confirm = BatchPaste.askingOnce(context.confirmLightroom)
        for file in files {
            let read = await Task.detached { facts(file) }.value
            guard read.iso != nil else { summary.skipped.append((file, DenoiseRuleWords.noISO)); continue }
            guard let amount = DenoiseRules.amount(in: rules, model: read.model, iso: read.iso) else {
                summary.skipped.append((file, DenoiseRuleWords.noRule)); continue
            }
            let target = await context.version?(file)
            let id = LoupeEditor.versionID(target)
            do {
                guard let session = try await sessions.open(file, catalogue: catalogue, environment: context.environment(catalogue),
                                                            engine: context.engine, version: target, confirmLightroom: confirm)
                else { summary.skipped.append((file, "it could not be opened")); continue }
                if session.superDenoise.on {
                    await sessions.leave(file, version: id)
                    summary.skipped.append((file, DenoiseRuleWords.neuralOn)); continue
                }
                let changed = session.edit { _ = $0.set(classic, to: Double(amount)) }
                let saved = await sessions.leave(file, version: id)
                if !saved { summary.skipped.append((file, "it could not be saved")) } else if changed {
                    summary.changed.append(file)
                    summary.versions.add(await VersionTally.name(of: target))
                }
            } catch {
                await sessions.leave(file, version: id)
                summary.skipped.append((file, error.localizedDescription))
            }
        }
        return summary
    }
}
