//
//  HighlightsLook.swift
//  LightTable
//
//  HIGHLIGHTS-MENU: how a raw's bright areas are drawn, per photo, apart from its profile: the engine's
//  `profile.highlights`, left out of the document until one is chosen. Left out, process V1007 on is Smooth; an older
//  process keeps the look it always had, which from V5 to V1006 is what Vivid lights draws there (HL1; V1007
//  adds detail in the brightest colours). A look that is named holds on every process from V5; before it all draw the same.
//

import Foundation
import LightTableKit

enum HighlightsLook: String, CaseIterable, Sendable {
    case smooth
    case vividLights = "vivid_lights"

    /// The processes that drew a raw with HL1's highlights without saying so in the document.
    nonisolated static let vividProcesses = firstProcess...1006

    /// The first process that draws the two apart. On an older one the menu shows no choice.
    nonisolated static let firstProcess = 5

    /// What the menu says a raw's highlights are; nil on a process that draws them the same.
    nonisolated static func choice(inSettings document: String) -> HighlightsLook? {
        (EditSession.process(inSettings: document) ?? 1) >= firstProcess ? shown(inSettings: document) : nil
    }

    /// The `profile.highlights` a settings document names; nil when it names none, or one this build does not know.
    nonisolated static func stored(inSettings document: String) -> HighlightsLook? {
        text(inSettings: document).flatMap(HighlightsLook.init(rawValue:))
    }

    /// The look to carry from a raw: the one named, else its process's own.
    nonisolated static func shown(inSettings document: String) -> HighlightsLook {
        stored(inSettings: document) ?? (vividProcesses.contains(EditSession.process(inSettings: document) ?? 1) ? .vividLights : .smooth)
    }

    /// A move to the current process would turn this raw's highlights smooth unless Vivid lights is named first.
    nonisolated static func needsNaming(inSettings document: String) -> Bool {
        text(inSettings: document) == nil && shown(inSettings: document) == .vividLights
    }

    /// `document` drawing its highlights as `look`, which is named only where the document would draw them otherwise.
    nonisolated static func keeping(_ look: HighlightsLook?, in document: String) -> String {
        guard let look, shown(inSettings: document) != look, var settings = object(document) else { return document }
        var profile = settings["profile"] as? [String: Any] ?? [:]
        profile["highlights"] = look.rawValue
        settings["profile"] = profile
        return EditState.canonical(settings) ?? document
    }

    var mergeParams: String { #"{"settings":{"profile":{"highlights":"\#(rawValue)"}}}"# }

    /// The choice means something for this photo: a raw, not Apple ProRAW, which the engine draws with its own tone.
    /// Every Apple DNG counts as ProRAW: the engine also asks for the file's tone curve, which is not read here.
    nonisolated static func applies(to original: URL, make: (URL) -> String? = { PhotoDetails.read($0).make }) -> Bool {
        guard LightCraft.isRaw(original) else { return false }
        guard original.pathExtension.lowercased() == "dng" else { return true }
        return make(original)?.caseInsensitiveCompare("apple") != .orderedSame
    }

    private nonisolated static func text(inSettings document: String) -> String? {
        (object(document)?["profile"] as? [String: Any])?["highlights"] as? String
    }

    private nonisolated static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}
