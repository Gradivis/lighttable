//
//  FinalsLicensingState.swift
//  LightTable
//
//  Slice C1b: what the Finals licensing panel shows for one final, as a pure function of what is read (its webshop
//  block, its channel records and the channel list). The view only draws it; the rules stay in WebshopRules.
//

import Foundation

struct LicensingControl: Equatable {
    let right: WebshopRight
    let isOn: Bool
    let isEnabled: Bool
    /// Plain words under the checkbox, or nil.
    let explanation: String?
}

struct FinalsLicensingState: Equatable {
    let include: Bool
    let title: String
    let controls: [LicensingControl]
    let warnings: [String]
    let channelCount: Int

    static let commercialCaption = "Commercial includes editorial use."

    func control(_ right: WebshopRight) -> LicensingControl { controls.first { $0.right == right }! }

    static let titleLimit = 120

    /// Trimmed, line breaks turned into single spaces, capped by Character count so nothing breaks mid-character.
    static func normalisedTitle(_ text: String) -> String {
        let joined = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(joined.prefix(titleLimit)).trimmingCharacters(in: .whitespaces)
    }

    /// The title to write, or nil for no write: only what the user typed, and only when it differs from what is saved.
    static func titleToCommit(draft: String, edited: Bool, saved: String?) -> String? {
        guard edited else { return nil }
        let title = normalisedTitle(draft)
        return title == (saved ?? "") ? nil : title
    }

    /// The rights show when the final is included, or when any is on (so a hand-edited file cannot trap them).
    var showsRights: Bool { include || controls.contains { $0.isOn } }

    /// With include off only rights already on can be touched, and only to turn them off.
    func isInteractive(_ control: LicensingControl) -> Bool { include ? control.isEnabled : control.isOn }

    /// Each distinct sentence once, in a fixed order.
    var explanations: [String] { Array(Set(controls.compactMap(\.explanation))).sorted() }

    /// A right that would be refused if turned on is disabled, but one already on stays enabled so it can be turned
    /// off (a reduction is always allowed), whatever the file holds.
    static func make(webshop: Webshop?, channels: [ChannelRecord], list: [SalesChannel], edition: ChannelEdition? = nil) -> FinalsLicensingState {
        let rights = webshop?.rights ?? WebshopRights()
        let controls = WebshopRight.allCases.map { right -> LicensingControl in
            let isOn = rights[right]
            let verdict = WebshopRules.check(.right(right, true), webshop: webshop, channels: channels, list: list)
            let enabled = isOn || verdict.reason == nil
            var explanation = verdict.reason ?? verdict.note
            if explanation == nil, right == .commercial { explanation = commercialCaption }
            if explanation == nil, right == .limited, rights.limited {
                explanation = WebshopRules.limitedNote
            }
            return LicensingControl(right: right, isOn: isOn, isEnabled: enabled, explanation: explanation)
        }
        return FinalsLicensingState(include: webshop?.include ?? false, title: webshop?.title ?? "", controls: controls,
                                    warnings: WebshopRules.warnings(webshop: webshop, channels: channels, list: list, edition: edition),
                                    channelCount: channels.count)
    }
}

/// The Sync to Shop button is a placeholder until the shop sync exists: greyed, with no action.
enum FinalsLicensingSync {
    static let syncIsInert = true
    static let help = "Syncing with the shop comes later"
}
