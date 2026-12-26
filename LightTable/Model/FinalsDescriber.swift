//
//  FinalsDescriber.swift
//  LightTable
//
//  AN1: the describer the app runs, all on this Mac. Apple's on-device model (FoundationModels)
//  takes images only from macOS 27, and LightTable targets macOS 26, so it is given what Apple Vision sees instead: the
//  scene labels, how many people are in the picture (counted, never recognised), the main colours and how dark it is,
//  and the words of the file's name. It writes the caption and keywords from those. Nothing leaves the Mac.
//

import CoreGraphics
import CoreImage
import Foundation
import FoundationModels
import ImageIO
import PhotoSense

/// The Mac's part of `PhotoLook` (the rest is in PhotoSense): the title words of a file's name, and the read Analyse
/// Finals gives the model.
extension PhotoLook {
    /// Camera and export prefixes, never a title.
    static let nameNoise: Set<String> = ["img", "dsc", "dscf", "dscn", "jpg", "jpeg", "tif", "tiff", "edit", "edited", "final", "copy", "export", "web"]

    static func nameWords(_ file: URL) -> [String] {
        CaptionWords.words(file.deletingPathExtension().lastPathComponent)
            .filter { $0.count >= 3 && $0.allSatisfy(\.isLetter) && !nameNoise.contains($0) }
    }

    static func read(_ file: URL) async throws -> PhotoLook {
        guard let image = image(file) else { throw AnalysisProblem(reason: "\(file.lastPathComponent) couldn't be decoded.") }
        let labels = try await VisionRequests.labels(image)
        let people = try await VisionRequests.humans(image).count
        let tones = tones(image)
        return PhotoLook(labels: labels, people: people, colours: tones.colours, palette: tones.palette, dark: tones.dark,
                         nameWords: nameWords(file))
    }
}

/// The words the model is given, and what is kept of its answer. Pure, so tests can pin them.
enum CaptionPrompt {
    static let instructions = """
        You write short stock-photo captions and keywords, like those on Pexels, from notes about a photo. Use only what the \
        notes say. Never name anyone or guess who they are, their age, ethnicity, gender or anything else about a person; \
        say "a person" or "two people". Plain British English.
        """

    static func prompt(_ look: PhotoLook) -> String {
        var lines = ["Notes about the photo:"]
        lines.append("Scene labels, likeliest first: \(look.labels.isEmpty ? "none" : look.labels.joined(separator: ", ")).")
        lines.append("People in it: \(look.people == 0 ? "none seen" : look.people == 1 ? "one" : String(look.people)).")
        switch look.palette {
        case .colour: lines.append("It is in colour. Main colours: \(look.colours.isEmpty ? "muted" : look.colours.joined(separator: ", ")).")
        case .blackAndWhite: lines.append("It is black and white.")
        case .toned: lines.append("It is a toned monochrome: one tint, like sepia, not full colour.")
        }
        if look.dark { lines.append("It is mostly dark (low key).") }
        if !look.nameWords.isEmpty { lines.append("Words in its file name, a title perhaps (use only if they fit): \(look.nameWords.joined(separator: ", ")).") }
        lines.append("Write a caption of one or two sentences and up to 12 keywords.")
        return lines.joined(separator: "\n")
    }

    /// The caption cut to its first two sentences; the model's keywords with the look's own, tidied.
    static func finished(description: String, keywords: [String], look: PhotoLook) -> GeneratedCaption {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            if let sentence { sentences.append(sentence.trimmingCharacters(in: .whitespaces)) }
            if sentences.count == 2 { stop = true }
        }
        return GeneratedCaption(description: sentences.isEmpty ? text : sentences.joined(separator: " "),
                                keywords: CaptionWords.tidied(keywords + look.keywords))
    }
}

@Generable
struct CaptionDraft {
    @Guide(description: "One or two sentences describing what the photo shows.")
    var caption: String
    @Guide(description: "Single words or short phrases someone might search for.", .maximumCount(12))
    var keywords: [String]
}

/// Apple Vision's notes, written up by Apple's on-device model.
struct AppleDescriber: PhotoDescriber {
    /// CAP1 kept the id though the colour reading changed: a new id would re-run every generated analysis, and only
    /// the frames tagged black and white are to be redone (AnalysisMigration).
    let model = "apple-fm-vision-1"

    func unavailable() async -> String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled): "Apple Intelligence is off, so Finals get Vision's readings and keyword suggestions but no written captions."
        case .unavailable(.modelNotReady): "Apple's on-device model is still getting ready; Finals get written captions once it is."
        case .unavailable: "This Mac can't run Apple's on-device model, so Finals get Vision's readings and keyword suggestions but no written captions."
        }
    }

    func describe(_ photo: URL) async throws -> GeneratedCaption {
        let look = try await PhotoLook.read(photo)
        let session = LanguageModelSession(model: SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations),
                                           instructions: CaptionPrompt.instructions)
        let draft = try await session.respond(to: CaptionPrompt.prompt(look), generating: CaptionDraft.self).content
        return CaptionPrompt.finished(description: draft.caption, keywords: draft.keywords, look: look)
    }
}

/// V2: what Apple Vision reads of a final, kept as facts in its `vision` block. Needs no
/// language model, so it runs with Apple Intelligence off. Sharpness is read inside the first attention box (where the eye
/// goes), else over the whole frame; V0 showed the aesthetics score is no blur signal. Text uses the accurate reader
/// (about 130 ms), which is why the whole read waits for the Mac to be idle.
struct AppleVision: VisionReader {
    var version: Int { VisionRecord.currentVersion }

    func read(_ photo: URL) async throws -> VisionRecord {
        guard let image = PhotoLook.image(photo) else { throw AnalysisProblem(reason: "\(photo.lastPathComponent) couldn't be decoded.") }
        let saliency = try await VisionRequests.saliency(image)
        let text = try await VisionRequests.text(image, accurate: true)
        return VisionRecord(labels: try await VisionRequests.labels(image), people: try await VisionRequests.humans(image).count,
                            sharpness: Sharpness.laplacianVariance(image, region: saliency.attention.first),
                            attention: saliency.attention, objectness: saliency.objectness,
                            aesthetics: try await VisionRequests.aesthetics(image), text: text.isEmpty ? nil : text,
                            horizon: try await VisionRequests.horizon(image))
    }
}

/// Idle: nothing typed or clicked for two minutes, the Mac not hot and not in Low Power Mode. Checked every 30 seconds.
struct MacIdleGate: IdleGate {
    var idleSeconds: Double = 120

    var isIdle: Bool {
        let anyInput = CGEventType(rawValue: ~0)!
        let info = ProcessInfo.processInfo
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) >= idleSeconds
            && info.thermalState.rawValue <= ProcessInfo.ThermalState.fair.rawValue && !info.isLowPowerModeEnabled
    }

    func waitUntilIdle() async {
        while !Task.isCancelled, !isIdle { try? await Task.sleep(for: .seconds(30)) }
    }
}
