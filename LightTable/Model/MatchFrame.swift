//
//  MatchFrame.swift
//  LightTable
//
//  MATCH1: Match to This Frame. A reference photo's colour and tone settings go onto other photos
//  of its photoshoot: the checked ones, else (after one question) every photo in the photoshoot. It is Paste Settings to
//  Selection with fixed groups (BatchPaste: each photo opened, pasted, saved through the loupe's own save path; one Undo
//  for the whole run; a progress sheet with Stop), plus one difference: exposure is matched to the frame's look rather than
//  copied, moved by the difference in how much light each photo was given (shutter, aperture, ISO), as Lightroom's Match
//  Total Exposures does. Nothing tied to one photo's framing, lens or pixels is ever carried. Decisions:
// 
//

import Foundation
import LightTableKit

@MainActor
enum MatchFrame {
    /// The Copy Settings groups a match carries: colour and tone. Never Crop and geometry, Spots and red eye, Masks, Lens
    /// corrections, Lens blur (each tied to one photo's framing, lens or depth), nor Vignette and grain (decision 3). Of
    /// Detail and Denoise only Classic Denoise goes (`EditClipboard.classicDenoise`, 207-A: , never onto
    /// a photo with Neural Denoise on; sharpening and the Detail noise reduction sliders stay each photo's own, and Neural
    /// Denoise (made for each photo from its own pixels) is never carried. Neural brush strokes are never pasted by any paste.
    static let groups: Set<String> = ["profile", "color", "light", "effects", "curve", "mixer", "bwMix", "grading", "calibration"]

    nonisolated static let exposureControl = "light.exposure"

    /// What the action does with the photos it was given.
    enum Plan: Equatable {
        /// Other photos are checked: they are matched at once.
        case selected([URL])
        /// Only the frame is checked (or nothing): every photo in the photoshoot, after `MatchFrameWords.wholeQuestion`.
        case wholePhotoshoot([URL])

        var files: [URL] {
            switch self {
            case let .selected(files), let .wholePhotoshoot(files): files
            }
        }

        var asksFirst: Bool { if case .wholePhotoshoot = self { true } else { false } }
    }

    /// `checked` shown photos other than the frame, in the grid's order; else every photo of `photoshoot` but the frame.
    /// A Rejected photo is never a target, nor a checked one a filter hides.
    static func plan(reference: URL, checked: Set<URL>, shown: [URL], photoshoot: [URL], rejected: Set<URL>) -> Plan {
        let others = shown.filter { checked.contains($0) && $0 != reference && !rejected.contains($0) }
        if !others.isEmpty { return .selected(others) }
        return .wholePhotoshoot(photoshoot.filter { $0 != reference && !rejected.contains($0) })
    }

    // MARK: Exposure

    /// Stops of light the target was given less than the frame (shutter time × ISO ÷ f-number²), so the target's exposure
    /// is the frame's plus this. 0 when either photo lacks any of the three, rounded to a hundredth of a stop.
    nonisolated static func exposureShift(reference: PhotoDetails, target: PhotoDetails) -> Double {
        guard let a = light(reference), let b = light(target) else { return 0 }
        return (log2(a / b) * 100).rounded() / 100
    }

    private nonisolated static func light(_ d: PhotoDetails) -> Double? {
        guard let t = d.exposureTime, let n = d.fNumber, let iso = d.iso, t > 0, n > 0, iso > 0 else { return nil }
        return t * Double(iso) / (n * n)
    }

    /// The frame's copy for one target: its exposure moved by `shift`, held to the slider's range, in both the values
    /// (the CLI path) and the document (the linked-in engine, where Basic tone is taken from it whole).
    nonisolated static func clipboard(_ clip: EditClipboard, shifted shift: Double, control: Control?) -> EditClipboard {
        guard shift != 0 else { return clip }
        var out = clip
        let start = clip.values[exposureControl] ?? control?.defaultValue ?? 0
        var value = start + shift
        if let control { value = min(max(value, control.min), control.max) }
        value = (value * 100).rounded() / 100
        out.values[exposureControl] = value
        if let text = clip.document, var object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            var light = object["light"] as? [String: Any] ?? [:]
            light["exposure"] = value
            object["light"] = light
            out.document = EditState.canonical(object) ?? text
        }
        return out
    }

    // MARK: Run

    /// Reads the frame's current version as Copy Settings does (nothing of it changes or is saved by reading), then
    /// pastes its colour and tone onto each target through `batch` (one Undo for the run). A problem with the frame
    /// itself comes back as words and nothing is pasted; each target that can't be matched is listed in the run.
    @discardableResult
    static func run(reference: URL, targets: [URL], context: LoupeEditor.Context, sessions: EditSessions = .shared,
                    batch: BatchPaste = .shared, details: @escaping @Sendable (URL) -> PhotoDetails = { PhotoDetails.read($0) },
                    saved: (() async -> Void)? = nil) async -> String? {
        let targets = targets.filter { $0 != reference }
        guard !targets.isEmpty else { return MatchFrameWords.nothingToMatch }
        guard !batch.isRunning else { return MatchFrameWords.busy }
        let catalogue: ControlCatalogue
        var clip: EditClipboard
        let version = await context.version?(reference)
        let id = LoupeEditor.versionID(version)
        do {
            catalogue = try await context.catalogue()
            guard let session = try await sessions.open(reference, catalogue: catalogue, environment: context.environment(catalogue),
                                                        engine: context.engine, version: version, confirmLightroom: context.confirmLightroom)
            else { return MatchFrameWords.frameDeclined }
            clip = try await session.copySnapshot()
            await sessions.leave(reference, version: id)
        } catch {
            await sessions.leave(reference, version: id)
            return MatchFrameWords.frameUnreadable(BatchPaste.words(error))
        }
        clip.groups = groups.subtracting(clip.unavailable)
        clip.classicDenoise = true
        let frame = await Task.detached(priority: .userInitiated) { details(reference) }.value
        let control = catalogue[exposureControl]
        await batch.paste(clip, to: targets, context: context, sessions: sessions, kind: .match, frame: reference.lastPathComponent, adjust: { file, clip in
            let target = await Task.detached(priority: .userInitiated) { details(file) }.value
            return Self.clipboard(clip, shifted: Self.exposureShift(reference: frame, target: target), control: control)
        }, saved: saved)
        return nil
    }
}

/// MATCH1's words. PLACEHOLDER wording, except the whole-photoshoot question, which is the user's.
enum MatchFrameWords {
    static let menuItem = "Match to This Frame"
    /// 207-A: the right-click and Photo menu item names the frame.
    static func menuItem(_ frame: String) -> String { "Match to This Frame (\(frame))" }
    static let wholeQuestion = "This will match all photos in this photoshoot to this frame's editing. Are you sure?"
    static func wholeButton(_ count: Int) -> String { count == 1 ? "Match 1 Photo" : "Match \(count) Photos" }
    static func wholeMessage(_ frame: String) -> String {
        "Colour, tone and Classic Denoise from \(frame); exposure is matched to its look. Neural Denoise is not carried: turn it on for the other photos yourself, and a photo that has it on keeps its own denoise. Crops, retouching, masks, lens settings and sharpening stay each photo's own. Rejected photos are left out. Edit › Undo Paste to Selection puts them back."
    }
    static let nothingToMatch = "There are no other photos to match to this frame."
    static let busy = "Another paste or match is still running."
    static let frameDeclined = "This frame's edits are Lightroom's; open it in LightTable first."
    static func frameUnreadable(_ why: String) -> String { "This frame's settings couldn't be read: \(why)" }
    static let title = "Match to This Frame"
    static func progress(_ done: Int, _ total: Int, frame: String? = nil) -> String { "Matching to \(frame ?? "the frame"): \(done) of \(total)" }
    static let undo = "Undo Match"
}
