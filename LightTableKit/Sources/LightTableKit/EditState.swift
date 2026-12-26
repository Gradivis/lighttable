//
//  EditState.swift
//  LightTableKit
//
//  E0: one photo's edit state is the engine's settings document (`develop.get`, the
//  JSON a sidecar's `lc:settings` holds) with the control edits over it (EditSettings, the fast layer a slider moves).
//  Commands that are not control values (crop, masks, spots) change the document through the engine, which gives the
//  new document back; the control edits are folded into it at that step. UndoHistory holds whole snapshots: one stack
//  for both, and never the engine's own `edit.undo`.
//

import Foundation

public struct EditState: Equatable, Sendable {
    /// The engine's settings document the controls sit on: as opened, or as the engine gave it after the last command.
    /// nil where the engine in use holds none (the CLI path), which edits by control values only, as before E0.
    public var document: String?
    public var controls: EditSettings
    /// Neural slice 3a: the neural brush strokes, oldest first. Part of the snapshot so one undo stack holds them too.
    public var neural: [NeuralStroke]
    /// HIST2: Neural Denoise (`lt:superDenoise`), part of the snapshot so its switch and Amount are undo steps and a
    /// Reset to Original (which turns it off) can be undone.
    public var superDenoise: SuperDenoiseSettings
    /// G1c: Film Grain (`lt:grain`); nil is none. Part of the snapshot, as Neural Denoise.
    public var grain: GrainSettings?

    public init(document: String? = nil, controls: EditSettings = EditSettings(), neural: [NeuralStroke] = [],
                superDenoise: SuperDenoiseSettings = SuperDenoiseSettings(), grain: GrainSettings? = nil) {
        self.document = document
        self.controls = controls
        self.neural = neural
        self.superDenoise = superDenoise
        self.grain = grain
    }

    /// `profile.id` of a settings document; `EditSettings.unknownProfile` when it names none (fail closed, never assumed
    /// `lc.color`). The engine's own documents always name one.
    public static func profileID(inSettings text: String) -> String {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        let id = (object?["profile"] as? [String: Any])?["id"] as? String
        return id.flatMap { $0.isEmpty ? nil : $0 } ?? EditSettings.unknownProfile
    }

    /// A settings document compact with sorted keys, as the engine's answers are kept; nil when it is not a JSON object.
    public static func canonical(_ text: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        return canonical(object)
    }

    public static func canonical(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// What changed from `opened` to `mine`, laid over `theirs` (the document as another app left it): my changes win,
    /// everything I did not touch is theirs. Objects are compared key by key; anything else (a number, a list) is one
    /// value, as the engine's own merge has it. `theirs` unchanged when I changed nothing; nil when one can't be read.
    /// E0b: a key `opened` has and `mine` does not is removed from theirs. The engine leaves a value out when it is the
    /// default (`skip_serializing_if`), so that is how a switch turned off or a value put back reads; the result goes to
    /// the engine whole (`lt.replaceSettings`), which reads a missing key as exactly that default. A removal inside an
    /// object they no longer have makes no empty object of it. S-A: an object I removed whole takes off only the keys
    /// it held as opened; whatever they added to it stays.
    /// Masks step 1: `masks` is merged mask by mask instead (MaskMerge.swift).
    public static func changes(from opened: String, to mine: String, over theirs: String) -> String? {
        merge(from: opened, to: mine, over: theirs)?.document
    }

    public struct Merge: Equatable, Sendable {
        public var document: String
        public var masks = MaskMerge()
    }

    /// `changes`, and what became of the masks. `saved`: my document as last written, which theirs started from, so a
    /// mask I saved since opening is not taken for one they added.
    public static func merge(from opened: String, saved: String? = nil, to mine: String, over theirs: String) -> Merge? {
        guard var before = object(opened), var after = object(mine), var result = object(theirs) else { return nil }
        let base = saved.flatMap(object) ?? before
        guard let old = masks(base), let own = masks(after), let their = masks(result) else {
            let patch = difference(before, after)
            if patch.isEmpty { return Merge(document: theirs) }
            merge(patch, into: &result)
            return canonical(result).map { Merge(document: $0) }
        }
        var merged = MergedMasks(before: old, mine: own, theirs: their)
        before["masks"] = nil
        after["masks"] = nil
        let patch = difference(before, after)
        merge(patch, into: &result)

        // The focus mask is mine only when I changed it: then it goes where my mask went. Theirs names their id already.
        var focus = focusMask(result)
        if let chosen = focusMask(after), chosen != focusMask(before) { focus = merged.resultID(ofMine: chosen) }
        if let focus { merged.keepOnlyLensBlurSubject(focus) }
        if focus.map({ !merged.contains($0) }) == true { focus = nil }

        let list = merged.list
        let listChanged = list as NSArray != their as NSArray
        if patch.isEmpty, !listChanged, focus == focusMask(result) { return Merge(document: theirs, masks: merged.summary) }
        if listChanged { result["masks"] = list }
        if focus != focusMask(result), var blur = result["lens_blur"] as? [String: Any] {
            blur["focus_mask"] = focus
            result["lens_blur"] = blur
        }
        return canonical(result).map { Merge(document: $0, masks: merged.summary) }
    }

    /// The document's masks: none for no key, nil when they are not a list of objects.
    private static func masks(_ document: [String: Any]) -> [[String: Any]]? {
        guard let list = document["masks"] else { return [] }
        return list as? [[String: Any]]
    }

    private static func focusMask(_ document: [String: Any]) -> NSObject? {
        (document["lens_blur"] as? [String: Any])?["focus_mask"] as? NSNumber
    }

    /// `patch` merged over `base` as the engine's `develop.merge` does it (objects key by key, anything else replaced).
    public static func merging(_ patch: String, over base: String) -> String? {
        guard let patch = object(patch), var result = object(base) else { return nil }
        merge(patch, into: &result)
        return canonical(result)
    }

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// Marks a key `difference` found removed. Never leaves this type: `merge` acts on it and nothing serialises it.
    private final class Removed {}
    private static let removed = Removed()

    private static func difference(_ before: [String: Any], _ after: [String: Any]) -> [String: Any] {
        var patch: [String: Any] = [:]
        for (key, value) in after {
            if let inner = value as? [String: Any], let old = before[key] as? [String: Any] {
                let deeper = difference(old, inner)
                if !deeper.isEmpty { patch[key] = deeper }
            } else if let old = before[key], (old as AnyObject).isEqual(value) {
                continue
            } else {
                patch[key] = value
            }
        }
        // S-A: an object removed whole takes off only the keys it held as opened; keys theirs added since stay.
        for (key, old) in before where after[key] == nil {
            patch[key] = (old as? [String: Any]).map { RemovedObject(difference($0, [:])) } ?? removed
        }
        return patch
    }

    /// Marks an object `difference` found removed whole: `inner` is the removal of each key it held as opened. The
    /// object itself goes only when none of theirs is left in it. Never leaves this type, as `Removed`.
    private final class RemovedObject {
        let inner: [String: Any]
        init(_ inner: [String: Any]) { self.inner = inner }
    }

    /// Public `merging` passes a parsed patch, which can hold no `Removed`, so it is the engine's merge exactly.
    private static func merge(_ patch: [String: Any], into base: inout [String: Any]) {
        for (key, value) in patch {
            if value is Removed {
                base[key] = nil
            } else if let whole = value as? RemovedObject {
                // Not an object on their side (gone, or one value now): a key I had, so mine (removed) wins.
                guard var existing = base[key] as? [String: Any] else { base[key] = nil; continue }
                merge(whole.inner, into: &existing)
                base[key] = existing.isEmpty ? nil : existing
            } else if let inner = value as? [String: Any] {
                var existing = base[key] as? [String: Any] ?? [:]
                merge(inner, into: &existing)
                // Empty only when `inner` held nothing but removals: nothing to make where they have no object.
                if base[key] is [String: Any] || !existing.isEmpty || inner.isEmpty { base[key] = existing }
            } else {
                base[key] = value
            }
        }
    }
}

/// One neural brush stroke as the sidecar's `lt:neuralStrokes` keeps it. The filled pixels are not here (3b).
public struct NeuralStroke: Equatable, Sendable, Codable {
    public struct Model: Equatable, Sendable, Codable {
        public var id: String
        public var version: String
        public var adapter: String

        public init(id: String, version: String, adapter: String) {
            self.id = id
            self.version = version
            self.adapter = adapter
        }
    }

    public struct Size: Equatable, Sendable, Codable {
        public var w: Int
        public var h: Int

        public init(w: Int, h: Int) {
            self.w = w
            self.h = h
        }
    }

    /// Lowercase UUID.
    public var id: String
    /// [x, y] pairs normalised to the picture with no crop.
    public var points: [[Double]]
    public var size: Double
    public var feather: Double
    public var engine: String
    public var model: Model
    /// The pixel size of the picture the stroke was filled on.
    public var basis: Size
    /// [x, y, w, h] in `basis` pixels.
    public var rect: [Int]
    /// NeuralSettingsHash of the edits the fill was made over.
    public var settingsHash: String
    /// Ids of earlier strokes whose rects meet this one.
    public var under: [String]
    /// ISO 8601 date.
    public var created: String

    public init(id: String = UUID().uuidString.lowercased(), points: [[Double]], size: Double, feather: Double, engine: String = "neural",
                model: Model, basis: Size, rect: [Int], settingsHash: String, under: [String] = [], created: String) {
        self.id = id
        self.points = points
        self.size = size
        self.feather = feather
        self.engine = engine
        self.model = model
        self.basis = basis
        self.rect = rect
        self.settingsHash = settingsHash
        self.under = under
        self.created = created
    }

    /// The edits under the stroke changed since it was filled.
    public func isStale(against currentHash: String) -> Bool { settingsHash != currentHash }
}

/// The text of `lt:neuralStrokes`: `{"v":1,"strokes":[...]}`. A newer `v` or text that can't be read is never written over.
public enum NeuralStrokesFile {
    public static let version = 1

    public enum Reading: Equatable, Sendable {
        /// Version 1 (or no property at all: no strokes).
        case strokes([NeuralStroke])
        /// A newer version: the strokes that could be read, shown but never written.
        case newer(Int, [NeuralStroke])
        case corrupt
    }

    private struct Envelope: Codable {
        var v: Int
        var strokes: [NeuralStroke]
    }

    /// Reads strokes one by one, so a newer version's strokes this build can read are still shown.
    private struct Loose: Decodable {
        var v: Int
        var strokes: [Maybe]

        struct Maybe: Decodable {
            var stroke: NeuralStroke?
            init(from decoder: Decoder) throws { stroke = try? NeuralStroke(from: decoder) }
        }
    }

    public static func encode(_ strokes: [NeuralStroke]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Plain value types of strings and numbers: encoding can't fail.
        let data = (try? encoder.encode(Envelope(v: version, strokes: strokes))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public static func read(_ text: String?) -> Reading {
        guard let text else { return .strokes([]) }
        let data = Data(text.utf8)
        guard let loose = try? JSONDecoder().decode(Loose.self, from: data) else { return .corrupt }
        if loose.v > version { return .newer(loose.v, loose.strokes.compactMap(\.stroke)) }
        guard loose.v == version, let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return .corrupt }
        return .strokes(envelope.strokes)
    }
}

extension NeuralStrokesFile.Reading {
    public var strokes: [NeuralStroke] {
        switch self {
        case let .strokes(list), let .newer(_, list): list
        case .corrupt: []
        }
    }

    /// Why neural strokes on this photo can't be changed (nil: they can).
    public var writeRefusal: String? {
        switch self {
        case .strokes: nil
        case let .newer(v, _): "These neural strokes were made by a newer LightTable (format \(v)), so this one only shows them."
        case .corrupt: "The neural strokes in this photo's sidecar can't be read, so they are left as they are."
        }
    }
}

/// An undo stack of whole snapshots. One step per gesture: a drag of one slider is one step however many values it passes.
public struct UndoHistory<State: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var current: State
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    /// The key of the gesture in progress, so its further changes replace the step rather than add one.
    private var gesture: String?

    public init(_ start: State) { current = start }

    /// HIST2: a history read back from disk: `steps` oldest first, the photo at `current` (held to the range), the
    /// ones before it to undo and the ones after it to redo. Nil for no steps.
    public init?(steps: [State], current: Int) {
        guard !steps.isEmpty else { return nil }
        let at = min(max(current, 0), steps.count - 1)
        self.current = steps[at]
        undoStack = Array(steps[..<at])
        redoStack = Array(steps[(at + 1)...].reversed())
    }

    /// HIST2: the steps a history capped at `newest` steps keeps besides the first (the Original, never dropped): the
    /// newest ones, unless the current step is older than they are, in which case the window starts at the current step
    /// (so it and the steps redo would bring next are kept). Indices into `steps`, ascending, and the current one's place.
    public static func kept(count: Int, current: Int, newest: Int) -> (indices: [Int], current: Int) {
        guard count > newest + 1 else { return (Array(0..<count), current) }
        var start = max(1, count - newest)
        if current >= 1, current < start { start = current }
        let indices = [0] + Array(start..<min(count, start + newest))
        return (indices, current == 0 ? 0 : current - start + 1)
    }

    /// HIST2: this history with at most `newest` steps besides the first; any open gesture ends.
    public func trimmed(keeping newest: Int) -> UndoHistory {
        let all = steps
        let kept = Self.kept(count: all.count, current: currentIndex, newest: newest)
        guard kept.indices.count < all.count else { return self }
        return UndoHistory(steps: kept.indices.map { all[$0] }, current: kept.current) ?? self
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Runs a change; returns whether it changed anything. A change with the same `gesture` as the open one extends
    /// that step (a drag); anything else starts a new step and clears redo.
    @discardableResult
    public mutating func apply(gesture key: String? = nil, _ change: (inout State) -> Void) -> Bool {
        var next = current
        change(&next)
        guard next != current else { return false }
        if let key, key == gesture, !undoStack.isEmpty {
            // The same gesture goes on: only the end state matters. If it ends where the step began, the step is dropped.
            if next == undoStack[undoStack.count - 1] { undoStack.removeLast(); gesture = nil }
        } else {
            undoStack.append(current)
            gesture = key
        }
        redoStack.removeAll()
        current = next
        return true
    }

    /// HIST2: a change that belongs to the step just made (one control turning another off), folded into it with the
    /// gesture left as it is. With no step to fold into it is a step of its own. Returns whether anything changed.
    @discardableResult
    public mutating func amend(_ change: (inout State) -> Void) -> Bool {
        guard !undoStack.isEmpty else { return apply(change) }
        var next = current
        change(&next)
        guard next != current else { return false }
        redoStack.removeAll()
        current = next
        return true
    }

    /// The pointer is up (or another control was chosen): the next change to the same control is a new step.
    public mutating func endGesture() { gesture = nil }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(current)
        current = previous
        gesture = nil
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(current)
        current = next
        gesture = nil
        return true
    }

    /// H1: every step, oldest first: the undone ones, the current one (at `currentIndex`), then the ones redo would bring.
    public var steps: [State] { undoStack + [current] + redoStack.reversed() }
    public var currentIndex: Int { undoStack.count }

    /// Goes to one of `steps` by undoing or redoing that many times, so it is exactly those transitions: nothing is
    /// dropped and the later steps stay for redo. False, with nothing changed, for the current step or one out of range.
    @discardableResult
    public mutating func jump(to index: Int) -> Bool {
        guard index != currentIndex, index >= 0, index <= undoStack.count + redoStack.count else { return false }
        while currentIndex > index { undo() }
        while currentIndex < index { redo() }
        return true
    }
}
