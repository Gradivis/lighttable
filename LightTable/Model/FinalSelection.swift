//
//  FinalSelection.swift
//  LightTable
//
//  DK3: the originals picked for Final Selection (P, picks.json `stages.picked`) that have no final
//  yet, shown by the Unedited Picks filter in the grid and the strip, and counted by Export Final Selection's warning
//  before it runs the existing Export to Finals on the picks.
//

import Foundation

enum UneditedPicks {
    /// The picks with no final of their photo (FinalsMatching's own photo rule, so a raw's camera JPEG final counts),
    /// never a Rejected one.
    static func keys(picked: Set<String>, matching: FinalsMatching, rejected: Set<String>) -> Set<String> {
        let covered = Set(matching.matched.values.map(FinalsMatching.photo))
        return picked.subtracting(rejected).filter { !covered.contains(FinalsMatching.photo($0)) }
    }

    static func label(_ count: Int) -> String { "Unedited Picks (\(count))" }
    static let help = "Show only the originals picked for Final Selection (P) that have no edit in the Edits folder yet"
    /// FIN2: anything in Finals is the final selection, so the filter is hidden; the code stays.
    static let offered = false
}

enum FinalSelectionExport {
    /// FIN2: hidden with the Final Selection stage; plain Export to Finals stays. The code stays in place.
    static let offered = false
    static let button = "Export Final Selection"
    static let help = "Export the originals picked for Final Selection (P) that have no edit yet to the Edits folder, as Export to Finals does; picks that already have one are asked about"
    static let nothingPicked = "No original is picked for Final Selection yet (P in Decision mode)"

    /// The ask before exporting: nil when every pick already has an edit, so the export starts straight away.
    static func warning(unedited: Int, total: Int) -> (title: String, detail: String)? {
        guard unedited > 0 else { return nil }
        return ("\(unedited) unedited final\(unedited == 1 ? "" : "s"), proceed?",
                "\(unedited) of the \(total) originals picked for Final Selection have no edit in the Edits folder yet. Proceed exports them with LightTable's edits, as Export to Finals does.")
    }

    /// The picked originals that are in the Originals folder now, in name order; never a Rejected one.
    static func files(picked: Set<String>, rejected: Set<String>, in folder: URL, exists: (URL) -> Bool) -> [URL] {
        picked.subtracting(rejected).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { folder.appending(path: $0) }.filter(exists)
    }
}

/// what Export Final Selection does with picks that already have an edit. Skip is first and the
/// default; a second copy is the exporter's own next free number (-2); Overwrite first moves the old edit into the
/// photoshoot's Historical Edits (never deleted), so the new export takes its name.
enum ExistingEdits: CaseIterable, Equatable {
    case skip, secondCopy, overwrite

    var label: String {
        switch self {
        case .skip: "Skip"
        case .secondCopy: "Save as second copy"
        case .overwrite: "Overwrite"
        }
    }
}

/// The steps of one Export Final Selection: the unedited warning (when any pick has no edit), then once the question
/// about the picks that have one (when any do), then the export of what was chosen.
struct FinalSelectionFlow: Equatable {
    enum Step: Equatable { case warning, existing, export([URL]), done }

    let unedited: [URL]
    let edited: [URL]
    private(set) var step: Step
    private(set) var choice: ExistingEdits?

    init(unedited: [URL], edited: [URL]) {
        (self.unedited, self.edited) = (unedited, edited)
        step = !unedited.isEmpty ? .warning : !edited.isEmpty ? .existing : .done
    }

    /// The old edits are moved to Historical Edits before the export.
    var retiring: Bool { choice == .overwrite }

    mutating func proceed() {
        guard step == .warning else { return }
        step = edited.isEmpty ? .export(unedited) : .existing
    }

    mutating func cancel() { step = .done }

    mutating func choose(_ choice: ExistingEdits) {
        guard step == .existing else { return }
        self.choice = choice
        let files = unedited + (choice == .skip ? [] : edited)
        step = files.isEmpty ? .done : .export(files)
    }
}

extension FinalSelectionExport {
    static func existingQuestion(_ count: Int) -> String {
        count == 1 ? "1 pick already has an edit" : "\(count) picks already have an edit"
    }

    static let existingDetail = "Skip leaves them as they are. Save as second copy exports them beside their edit (-2). Overwrite moves each old edit into this photoshoot's Historical Edits folder first, never deleting it."

    static func split(_ files: [URL], in folder: URL, unedited: Set<String>) -> (unedited: [URL], edited: [URL]) {
        let isUnedited = { (url: URL) in unedited.contains(Originals.key(url, in: folder)) }
        return (files.filter(isUnedited), files.filter { !isUnedited($0) })
    }

    /// Every final matched to the photo of one of `keys` (a raw and its camera JPEG are one photo), in name order.
    static func edits(of keys: [String], matching: FinalsMatching) -> [String] {
        let photos = Set(keys.map(FinalsMatching.photo))
        return matching.matched.filter { photos.contains(FinalsMatching.photo($0.value)) }.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Overwrite's first step: the old edits into Historical Edits, refusing the whole move if any name is taken there.
    static func retire(_ names: [String], finalsFolder: URL, shootFolder: URL) throws {
        _ = try HistoricalEdits.retire(names.map { finalsFolder.appending(path: $0) }, finalsFolder: finalsFolder, shootFolder: shootFolder)
    }
}
