//
//  MixerColourPicker.swift
//  LightTable
//
//  Colour Mixer ring picker (the user's Darkroom cue "great-for-color"): eight rings, one set of Hue, Saturation and
//  Luminance sliders for the selected colour. Display only: the layout table and the control ids are unchanged, and the
//  selection is view state, never part of a photo's edits.
//

enum MixerColourPicker {
    static let colours = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
    static let defaultColour = "red"

    static func valid(_ colour: String) -> String { colours.contains(colour) ? colour : defaultColour }

    static func controlIDs(for colour: String) -> [String] {
        ["hue", "sat", "lum"].map { "mixer.\(colour).\($0)" }
    }

    /// A small dot on the ring when any of the colour's three controls is off its default.
    static func hasEdits(_ colour: String, isDefault: (String) -> Bool) -> Bool {
        controlIDs(for: colour).contains { !isDefault($0) }
    }

    /// A group's ids as shown: a mixer control of another colour is hidden, everything else passes through.
    static func shownIDs(_ ids: [String], selected: String) -> [String] {
        ids.filter { id in
            let parts = id.split(separator: ".")
            guard parts.count == 3, parts[0] == "mixer" else { return true }
            return parts[1] == selected
        }
    }
}
