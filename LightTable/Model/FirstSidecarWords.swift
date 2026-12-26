//
//  FirstSidecarWords.swift
//  LightTable
//
//  First sidecar: the words for a sidecar LightTable makes itself, in one place.
//  PLACEHOLDER wording until the user supplies it.
//

import Foundation
import LightTableKit

enum FirstSidecarWords {
    static func savedTo(_ name: String) -> String { "Saved to \(name)" }
    static func notSaved(_ reason: String) -> String { "Not saved: \(reason)" }

    static let folderMissing = "the folder beside the photo can't be found"
    static let cannotWrite = "the folder beside the photo can't be written to"
    static let notWritten = "the new XMP did not read back, so it was not written"

    static func reason(_ refusal: SidecarWriter.Refusal) -> String {
        switch refusal {
        case .folderMissing: folderMissing
        case .cannotWrite: cannotWrite
        default: notWritten
        }
    }

    /// Every fixed line above, for the vocabulary check.
    static var all: [String] { [savedTo("IMG_0001.xmp"), notSaved(cannotWrite), folderMissing, cannotWrite, notWritten] }
}
