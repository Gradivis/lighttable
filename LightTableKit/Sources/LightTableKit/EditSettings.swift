//
//  EditSettings.swift
//  LightTableKit
//
//  S3a step 1: one photo's edits as the editor holds them: only the controls that differ from the photo's own
//  settings, by control id (see ControlCatalogue for why ids and not the settings JSON). `EditHistory` is its undo
//  stack: one step per slider gesture, redo, reset a control, reset a section.
//

import Foundation

public struct EditSettings: Equatable, Sendable {
    /// The photo's own values as opened (its sidecar's), for the controls that are not at their default. Empty for an unedited photo.
    public private(set) var base: [String: Double]
    /// The controls changed from `base`: id to value. Never holds a value equal to the base.
    public private(set) var overrides: [String: Double]
    /// The engine's identity profile: what a photo without a profile of its own has.
    public static let defaultProfile = "lc.color"
    /// S-A: the base of a photo whose profile could not be read. Never an engine id and never sent: a revert to it is
    /// unavailable and writes nothing for the profile (fail closed, never `lc.color` over the photo's real profile).
    public static let unknownProfile = ""
    /// The profile id the photo has as opened (its sidecar's `profile.id`), or `unknownProfile`.
    public private(set) var baseProfile: String
    public var baseProfileKnown: Bool { baseProfile != Self.unknownProfile }
    /// The profile picked in the editor; nil while it is the photo's own. Never holds the base id.
    public private(set) var profileEdit: String?

    public init(base: [String: Double] = [:], overrides: [String: Double] = [:], baseProfile: String = EditSettings.defaultProfile, profileEdit: String? = nil) {
        self.base = base
        self.overrides = overrides
        self.baseProfile = baseProfile
        self.profileEdit = profileEdit == baseProfile || profileEdit == Self.unknownProfile ? nil : profileEdit
    }

    public var isEmpty: Bool { overrides.isEmpty && profileEdit == nil }

    /// The profile the editor shows: the pick, else the photo's own.
    public var profile: String { profileEdit ?? baseProfile }

    /// Picks a profile. Returns false when it is already the one shown; the photo's own id drops the edit. S-A follow-up:
    /// over an unknown base nothing can be picked, since a saved pick could never be put back to the photo's own.
    @discardableResult
    public mutating func setProfile(_ id: String) -> Bool {
        if id == profile || id == Self.unknownProfile || !baseProfileKnown { return false }
        profileEdit = id == baseProfile ? nil : id
        return true
    }

    /// What the slider shows: the edit, else the photo's own value, else the control's default.
    public func value(_ control: Control) -> Double { overrides[control.id] ?? base[control.id] ?? control.defaultValue }

    private func original(_ control: Control) -> Double { base[control.id] ?? control.defaultValue }

    /// Sets a control (held to its range). Returns false when nothing changed. A value equal to the photo's own drops the edit.
    @discardableResult
    public mutating func set(_ control: Control, to newValue: Double) -> Bool {
        let held = control.clamped(newValue)
        if held == value(control) { return false }
        if held == original(control) { overrides[control.id] = nil } else { overrides[control.id] = held }
        return true
    }

    /// Back to the photo's own value for one control.
    @discardableResult
    public mutating func reset(_ control: Control) -> Bool { overrides.removeValue(forKey: control.id) != nil }

    /// Back to the photo's own values for every control of a section.
    @discardableResult
    public mutating func reset(section: String, in catalogue: ControlCatalogue) -> Bool {
        var changed = false
        for control in catalogue.controls(in: section) where overrides.removeValue(forKey: control.id) != nil { changed = true }
        return changed
    }

    /// Back to the photo's own values for every control named (a panel of the editing panel's own layout).
    @discardableResult
    public mutating func reset(ids: some Sequence<String>) -> Bool {
        var changed = false
        for id in ids where overrides.removeValue(forKey: id) != nil { changed = true }
        return changed
    }

    /// The controls whose Reset goes to the photo's as-shot value (Lightroom's "As Shot"), not the control's default.
    public static let whiteBalanceIDs: Set<String> = ["wb.temp", "wb.tint"]

    /// Where Reset takes a control: the photo's as-shot value for white balance, else the control's default.
    public func resetTarget(_ control: Control) -> Double {
        Self.whiteBalanceIDs.contains(control.id) ? original(control) : control.defaultValue
    }

    /// Layout slice, as Lightroom's Reset: the control goes to its reset target, whatever the photo's own value was.
    /// Held as an override while the target differs from the photo's own value, so undo brings the old value back.
    @discardableResult
    public mutating func resetToDefault(_ control: Control) -> Bool { set(control, to: resetTarget(control)) }

    /// The same for every control named that the catalogue knows.
    @discardableResult
    public mutating func resetToDefault(ids: some Sequence<String>, in catalogue: ControlCatalogue) -> Bool {
        var changed = false
        for id in ids {
            if let control = catalogue[id], resetToDefault(control) { changed = true }
        }
        return changed
    }

    public func isAtDefault(_ control: Control) -> Bool { value(control) == resetTarget(control) }

    /// Lays another set of edits over these (the other's win); a result equal to the base drops out.
    public mutating func merge(_ other: EditSettings, in catalogue: ControlCatalogue) {
        for (id, value) in other.overrides {
            guard let control = catalogue[id] else { continue }
            set(control, to: value)
        }
        if let pick = other.profileEdit { setProfile(pick) }
    }

    /// The same edits over a newer base (the sidecar was changed by another app): an edit that now equals the photo's
    /// own value drops out, the rest are kept as they are.
    public func rebased(onto newBase: [String: Double], profile newProfile: String? = nil, in catalogue: ControlCatalogue) -> EditSettings {
        var result = EditSettings(base: newBase, baseProfile: newProfile ?? baseProfile)
        if let pick = profileEdit { result.setProfile(pick) }
        for (id, value) in overrides {
            guard let control = catalogue[id] else { continue }
            result.set(control, to: value)
        }
        return result
    }

    /// The overrides with the photo's own value added for every control `saved` holds that is back at its base: the sidecar
    /// still has the saved value, so the engine must be told the base again (it re-reads the sidecar otherwise).
    public func overrides(forcingSaved saved: [String: Double], in catalogue: ControlCatalogue) -> [String: Double] {
        var result = overrides
        for id in saved.keys where result[id] == nil {
            guard let control = catalogue[id] else { continue }
            result[id] = base[id] ?? control.defaultValue
        }
        return result
    }

    /// The edits against the photo's own settings, as the CLI takes them: `--set id=value`, sorted so the same edits
    /// always render the same command (and the same cache key).
    /// `forcingProfile`: a profile written to the sidecar earlier in this session is still there when the pick is undone,
    /// so the photo's own profile is named too (never left to whatever the engine reads back from disk).
    /// `forcingSaved`: the same for numeric controls written earlier and since returned to the photo's own value.
    public func cliArguments(in catalogue: ControlCatalogue, forcingProfile: Bool = false, forcingSaved saved: [String: Double] = [:]) -> [String] {
        // The profile goes first: it is applied before the numeric sets, so a Profile Amount edit lands on it.
        var arguments: [String] = profileEdit.map { ["--profile", $0] } ?? (forcingProfile && baseProfileKnown ? ["--profile", baseProfile] : [])
        let sent = overrides(forcingSaved: saved, in: catalogue)
        for id in sent.keys.sorted() {
            guard let control = catalogue[id], let value = sent[id] else { continue }
            arguments += ["--set", "\(id)=\(control.text(value))"]
        }
        return arguments
    }
}

/// The undo stack of the controls alone (S3a); the edit session's own is `UndoHistory<EditState>` (E0).
public typealias EditHistory = UndoHistory<EditSettings>

public extension UndoHistory where State == EditSettings {
    init() { self.init(EditSettings()) }
}
