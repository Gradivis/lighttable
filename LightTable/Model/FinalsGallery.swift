//
//  FinalsGallery.swift
//  LightTable
//
//  FIN3: New Photoshoot no longer makes a gallery. The Finals view's
//  Send finals to gallery makes one from the whole Finals folder and links it in photoshoot.json, or opens the one
//  already linked (`Library.sendFinalsToGallery`). It asks first; Cancel writes nothing.
//

import Foundation

/// What the confirm sheet of Send finals to gallery says, worked out without writing anything.
struct FinalsGalleryPlan: Equatable, Identifiable {
    let photoshoot: String
    /// Files in the Finals folder, as the Finals view counts them.
    let finals: Int
    /// The linked gallery's name, when the photoshoot has one listed.
    let linked: String?
    var id: String { photoshoot + "\n" + (linked ?? "") }

    static let button = "Send finals to gallery"
    static let help = "Make a gallery of this photoshoot's whole Finals folder and link it, or open the one already linked (asks first)"
    static let noFinals = "No finals yet: export some to Finals first"
    static let demo = "Not for the example photoshoot"
    static let noFolder = "The Finals folder isn't there, so no gallery was made."
    static let outside = "The Finals folder isn't inside the photoshoot's folder, so no gallery was made."

    /// Why the button is dimmed, or nil when it can be used.
    func refusal(isDemo: Bool) -> String? { isDemo ? Self.demo : finals == 0 ? Self.noFinals : nil }

    var makesGallery: Bool { linked == nil }
    var title: String { makesGallery ? "Send finals to a new gallery?" : "Open the linked gallery?" }
    var confirm: String { makesGallery ? "Make Gallery" : "Open Gallery" }

    var message: String {
        let count = finals == 1 ? "1 final" : "\(finals.formatted()) finals"
        if let linked {
            return "\u{201C}\(photoshoot)\u{201D} already has the linked gallery \u{201C}\(linked)\u{201D}, which shows its whole Finals folder (\(count) now). Nothing is written; the gallery opens."
        }
        return "Makes a new gallery of the whole Finals folder of \u{201C}\(photoshoot)\u{201D} (\(count) now) and links it to the photoshoot. Nothing in Finals is copied, moved or changed. The gallery opens once it is made."
    }
}
