//
//  NeuralStrokeStatus.swift
//  LightTable
//
//  Neural brush, slice 3e: what state one neural stroke's fill is in, so the heal tool can show it and offer a redo.
//  A redo is only ever offered, never run by itself; the cached patch always stays shown until one is made.
//

import Foundation
import LightTableKit

enum NeuralStrokeStatus: Equatable, Sendable {
    /// Filled over the edits as they are, with the model installed now.
    case current
    /// The edits it was filled over have changed since.
    case stale
    /// The model it was made with is not installed: its patch stays, and it can't be filled again.
    case modelMissing
    /// The same model is installed in a newer version: its patch stays, and filling it again is offered.
    case modelNewer

    var canRedo: Bool { self != .modelMissing }

    /// `currentHash` is NeuralSettingsHash of the edits now (with this stroke's `under`); `installed` is the model a
    /// fill would use now, nil when none is installed.
    static func of(_ stroke: NeuralStroke, currentHash: String, installed: NeuralStroke.Model?) -> NeuralStrokeStatus {
        guard let installed, installed.id == stroke.model.id else { return .modelMissing }
        if stroke.isStale(against: currentHash) { return .stale }
        let newer = installed.version.compare(stroke.model.version, options: .numeric) == .orderedDescending
            || (installed.version == stroke.model.version && installed.adapter.compare(stroke.model.adapter, options: .numeric) == .orderedDescending)
        return newer ? .modelNewer : .current
    }

    /// The stroke's status against `session`'s edits as they are now.
    @MainActor
    static func of(_ stroke: NeuralStroke, in session: EditSession, installed: NeuralStroke.Model?) -> NeuralStrokeStatus {
        let hash = NeuralSettingsHash.hash(of: session.history.current, engineVersion: PreviewKey.engineVersion, under: stroke.under)
        return of(stroke, currentHash: hash, installed: installed)
    }

    /// The line the heal tool shows for a stroke in this state, nil when there is nothing to say.
    func words(for stroke: NeuralStroke) -> String? {
        switch self {
        case .current: nil
        case .stale: EditWords.neuralStale
        case .modelNewer: EditWords.neuralRedoNeeded
        case .modelMissing: EditWords.neuralModelNotInstalled(id: stroke.model.id, version: stroke.model.version)
        }
    }
}
