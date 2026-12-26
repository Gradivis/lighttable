import Foundation

/// BA2: before and after, as on Mobile and as Lightroom's \. A click on the button or \ latches the
/// original on and off; holding the button shows it only while held. One loupe owns it, and full screen (F) is handed the
/// same value, so a latched original carries in and out. Another photo or a new edit turns it off.
struct BeforeAfterModel: Equatable {
    static let label = "ORIGINAL"
    static let symbol = "square.split.2x1"
    static let key = "\\"
    static let help = "Before and after (\\): click to show the original, hold to look while held"
    /// A press is a hold once it has lasted this long, otherwise a click on release (Mobile's figure).
    static let holdSeconds = 0.25

    private(set) var latched = false
    private(set) var held = false
    /// The photo and edits revision last seen; a change to either turns the original off.
    private var seen: Seen?

    struct Seen: Equatable {
        var photo: String
        var revision: Int?
        /// VC1d: the version on screen (nil while not known): another one is another "after", so the original goes off.
        var version: String?
    }

    var showsOriginal: Bool { latched || held }

    /// Plain \ and never while a number or field is being typed; command, option and control with it are left alone.
    static func isTheKey(_ characters: String, otherModifiers: Bool, typing: Bool) -> Bool {
        !typing && !otherModifiers && characters == key
    }

    mutating func toggle() { latched.toggle() }

    mutating func hold(_ on: Bool) { held = on }

    mutating func reset() { latched = false; held = false }

    /// The photo on screen and its edits' revision (nil with no editing session): another photo, or an edit made, turns
    /// the original off. The editor opening or closing on the same photo (nil to a revision or back) is not an edit.
    /// VC1d: so does another version of the photo (each session counts its own revisions, so two can be equal).
    mutating func observe(photo: String, revision: Int?, version: String? = nil) {
        let now = Seen(photo: photo, revision: revision, version: version)
        if let seen {
            let edited = seen.revision != nil && revision != nil && seen.revision != revision
            let otherVersion = seen.version != nil && version != nil && seen.version != version
            if seen.photo != photo || edited || otherVersion { reset() }
        }
        seen = now
    }
}
