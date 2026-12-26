//
//  ResetToOriginal.swift
//  LightTable
//
//  RST1: Reset to Original on the photo in the loupe or on every selected photo, from the Develop
//  menu (⇧⌘R), the filmstrip's right-click and the Reset button under the Presets. Each photo is opened as an edit
//  session of its own (EditSessions, so the one in the loupe is its kept session), reset by EditSession.resetToOriginal
//  (one undo step there, kept in that photo's history), then saved and let go as the loupe's own step saves it. What a
//  reset clears and keeps (`crs:`, `.lt-patches`, the `.superdenoise.dng`) is the session's rule, not this file's.
// 
//

import Foundation
import LightTableKit
import Observation
import SwiftUI

@MainActor
@Observable
final class ResetToOriginal {
    static let shared = ResetToOriginal()

    private(set) var isRunning = false
    /// ALT-PASTE-TARGET: which version of each photo the last reset changed.
    private(set) var lastVersions = VersionTally()

    /// The photos a reset would act on: the loupe's photo, or the whole selection when it holds several including that
    /// one; with no loupe, the selection. None where photos can't be edited (finals, the example photoshoot, offline).
    static func targets(loupe: URL?, editable: Bool, selected: Set<URL>) -> Set<URL> {
        guard editable else { return [] }
        guard let loupe else { return selected }
        return selected.count > 1 && selected.contains(loupe) ? selected : [loupe]
    }

    /// The menu item, the filmstrip item and the button are on: there is a photo and no reset is under way.
    func canRun(_ files: some Collection<URL>) -> Bool { !files.isEmpty && !isRunning }

    /// Each of `files` in turn, back to its Original as its own undo step, saved. A photo that can't be opened (offline,
    /// unreadable, the Lightroom question declined, asked once) is left as it is. The photos that changed.
    @discardableResult
    func reset(_ files: [URL], context: LoupeEditor.Context, sessions: EditSessions) async -> [URL] {
        guard canRun(files) else { return [] }
        isRunning = true
        lastVersions = VersionTally()
        defer { isRunning = false }
        guard let catalogue = try? await context.catalogue() else { return [] }
        let confirm = BatchPaste.askingOnce(context.confirmLightroom)
        var changed: [URL] = []
        for file in files {
            // VC1c: each photo's current version is the one reset.
            let target = await context.version?(file)
            let id = LoupeEditor.versionID(target)
            do {
                guard let session = try await sessions.open(file, catalogue: catalogue, environment: context.environment(catalogue),
                                                            engine: context.engine, version: target, confirmLightroom: confirm) else { continue }
                let reset = session.resetToOriginal()
                if await sessions.leave(file, version: id), reset {
                    changed.append(file)
                    lastVersions.add(await VersionTally.name(of: target))
                }
            } catch {
                await sessions.leave(file, version: id)
            }
        }
        return changed
    }
}

/// RST1: the Develop menu's Reset to Original for what is on screen; nil while there is nothing it can act on.
struct ResetToOriginalCommand {
    var run: () -> Void

    @MainActor
    static func make(files: [URL], reset: ResetToOriginal, run: @escaping () -> Void) -> ResetToOriginalCommand? {
        reset.canRun(files) ? ResetToOriginalCommand(run: run) : nil
    }
}

struct ResetToOriginalCommandKey: FocusedValueKey { typealias Value = ResetToOriginalCommand }

extension FocusedValues {
    var resetToOriginalCommand: ResetToOriginalCommand? {
        get { self[ResetToOriginalCommandKey.self] }
        set { self[ResetToOriginalCommandKey.self] = newValue }
    }
}
