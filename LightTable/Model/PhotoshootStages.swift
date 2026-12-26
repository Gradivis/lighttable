//
//  PhotoshootStages.swift
//  LightTable
//
//  STAGE1 (the stage views mockup): the photoshoot's stage timeline. Stages are data, an ordered
//  list of definitions (id, label, count line, done test, the view a click shows), so more stages or dated events can
//  be added later without touching the column. Done comes only from facts the app already has; a stage never locks.
//

import Foundation

/// What the timeline reads about one photoshoot. Every count is from records LightTable already keeps.
struct PhotoshootFacts: Equatable {
    /// Originals copied and checked by import (originals.json).
    var verified = 0
    var ingesting = false
    /// Originals listed in the RAW Workbench, Rejected included.
    var originals = 0
    /// Of those, the ones with no stars, not Rejected and not culled.
    var undecided = 0
    /// Of those, the culled ones (`Keepers.isCulled`: picks or 3 stars and above).
    var culled = 0
    /// EDL1: of the culled ones, those with an edit (`DevelopedOriginals.edited`).
    var editedCulled = 0
    /// Originals picked for Final Selection (P), and those with no final yet.
    var picked = 0
    var uneditedPicks = 0
    /// Files in the Finals folder, and how many Update finals would make again.
    var finals = 0
    var outOfDate = 0
    /// Sent to the Photography Vault and marked Complete; a send running now.
    var complete = false
    var sendingToVault = false
    /// The Vault page's verdict in three words (`VaultReport.timeline`), read off the main thread with the counts.
    var vault = VaultTimeline.notBackedUp
}

/// The view a stage's click shows: the closest one that exists today.
struct StageView: Equatable {
    let side: PhotoshootSide
    let filter: OriginalsFilter
}

struct StageDefinition: Identifiable {
    let id: String
    let label: String
    let help: String
    let view: StageView
    let count: (PhotoshootFacts) -> String
    let done: (PhotoshootFacts) -> Bool
}

enum PhotoshootStages {
    static let width: Double = 168

    static let all: [StageDefinition] = [
        StageDefinition(id: "ingest", label: "Import", help: "Copying the originals into the RAW Workbench and checking each copy",
                        view: StageView(side: .originals, filter: .all),
                        count: { $0.ingesting ? "Importing" : "\($0.verified.formatted()) Originals Imported" },
                        done: { $0.verified > 0 && !$0.ingesting }),
        StageDefinition(id: "cull", label: "Culling", help: "Deciding which originals stay: stars, Decide Later or Reject",
                        view: StageView(side: .originals, filter: .all),
                        count: { "\($0.undecided.formatted()) Left to Review\n\($0.culled.formatted()) Photos Picked" },
                        done: { $0.originals > 0 && $0.undecided == 0 }),
        // FIN2: finals are exports, so Edit is done once anything is exported; no Final Selection.
        // EDL1: a click opens the first culled photo with no edit (else the first culled) in the editor.
        StageDefinition(id: "edit", label: "Editor",
                        help: "The culled originals (picks or 3 stars and above), edited and exported to Finals. Opens the first culled photo with no edit yet",
                        view: StageView(side: .originals, filter: .keepers),
                        count: { "\($0.editedCulled.formatted()) of \($0.culled.formatted()) Photos Edited" },
                        done: { $0.finals > 0 }),
        StageDefinition(id: "finals", label: "Finals", help: "The photoshoot's finals as exported, with Historical Edits, collages and videos",
                        view: StageView(side: .finals, filter: .all),
                        count: { "\($0.finals.formatted()) Finals Exported" },
                        done: { $0.finals > 0 && $0.outOfDate == 0 }),
        // BATCH6: a click shows the Vault page (VaultReportPanel) in place of the grid.
        StageDefinition(id: "vault", label: "Vault", help: VaultPageWords.stageHelp,
                        view: StageView(side: .finals, filter: .all),
                        count: { $0.sendingToVault ? "Sending" : $0.vault.words },
                        done: { $0.complete }),
    ]

    static func stage(_ id: String) -> StageDefinition? { all.first { $0.id == id } }

    /// The undecided originals: no stars, not Rejected and not culled (CULL1: a pick with no stars is decided).
    static func undecided(_ keys: [String], ratings: [String: Int], rejected: Set<String>, picked: Set<String> = []) -> Int {
        keys.count { key in
            let stars = ratings[key] ?? 0
            return stars == 0 && !rejected.contains(key) && !Keepers.isCulled(stars: stars, picked: picked.contains(key))
        }
    }

    /// The culled originals (`Keepers.isCulled`).
    static func culled(_ keys: [String], ratings: [String: Int], rejected: Set<String>, picked: Set<String>) -> Int {
        culledKeys(keys, ratings: ratings, rejected: rejected, picked: picked).count
    }

    /// The culled originals among `keys`, in their order.
    static func culledKeys(_ keys: [String], ratings: [String: Int], rejected: Set<String>, picked: Set<String>) -> [String] {
        keys.filter { Keepers.isCulled(stars: ratings[$0] ?? 0, picked: picked.contains($0), rejected: rejected.contains($0)) }
    }
}

/// BATCH2: what the photoshoot's header and filter row offer for the stage and side shown. Ingest
/// is the originals only, with no Show tabs; Cull has the tabs and Launch Decision Mode in the primary slot, without the
/// Lightroom catalog, Clean Up RAW Workbench and Show in Finder icons; the Finals side has Send finals to gallery and
/// Send Finals to Vault there instead of the ingest button. No stage chosen, and Edit, keep the header as it was.
enum StageHeader: Equatable {
    case ingest, cull, finals, vault, other

    enum Primary: Equatable { case ingestAnotherCard, launchDecisionMode, sendFinals, none }

    /// 207-B: `.vault` is the Vault stage's page, which sits on the Finals side.
    init(stage: String?, side: PhotoshootSide) {
        if side == .finals { self = stage == "vault" ? .vault : .finals; return }
        self = switch stage {
        case "ingest": .ingest
        case "cull": .cull
        default: .other
        }
    }

    var primary: Primary {
        switch self {
        case .cull: .launchDecisionMode
        case .finals: .sendFinals
        case .vault: .none
        case .ingest, .other: .ingestAnotherCard
        }
    }

    var showsFilterTabs: Bool { self != .ingest }
    /// 208-F: Import has no quality-stars or content filter and no Apple score order.
    var showsMarksFilters: Bool { self != .ingest }
    /// 207-B: Finals keeps only Open Finals in Finder of the icons; the Vault page has two buttons.
    var showsCatalogue: Bool { self == .ingest || self == .other }
    var showsFinder: Bool { self == .ingest || self == .other || self == .finals }
    var showsCleanUp: Bool { self == .ingest || self == .other }
    var showsBackUp: Bool { self != .finals && self != .vault }
    var showsVaultButtons: Bool { self == .vault }
    /// 208-D4: the view's name, large and in capitals at the header's top right; none on Edit or with no stage.
    var viewTitle: String? {
        switch self {
        case .ingest: "IMPORT"
        case .cull: "CULLING"
        case .finals: "FINALS"
        case .vault: "VAULT"
        case .other: nil
        }
    }
    /// Kept for the group the Cull stage drops: the catalogue, Show in Finder and Clean Up icons.
    var showsFolderIcons: Bool { showsCatalogue }
}

/// EDL1: where a click on the Edit stage lands in the editor.
enum EditLanding {
    /// The first culled photo with no edit, else the first culled photo; nil when nothing is culled. `culled` is in grid order.
    static func target(culled: [String], edited: Set<String>) -> String? {
        culled.first { !edited.contains($0) } ?? culled.first
    }

    /// Said under the grid when there is no culled photo to open.
    static func note(culledTotal: Int) -> String {
        culledTotal == 0 ? "No photo is culled yet, so there is nothing to edit."
            : "None of the culled photos passes the filters, so none was opened."
    }
}

/// 208-D4: the titles the editor's top bar shows left of Undo and Redo.
enum LoupeViewTitle {
    static let decisionMode = "DECISION MODE"
    static let rawEditor = "RAW EDITOR"

    /// Decision mode while it runs; the Raw Editor while its panel is open; none for the plain preview.
    static func title(deciding: Bool, editorOpen: Bool) -> String? {
        deciding ? decisionMode : editorOpen ? rawEditor : nil
    }
}

/// 208-D5: the words of the photoshoot's storage block, which replaced the Send Finals to Vault
/// block: whether the Photography Vault is connected and the backup status (the Vault page's own three-state verdict).
enum PhotoshootStorageWords {
    static let title = "Storage"
    static let backupHelp = "The Vault page's verdict on this photoshoot's backup; the page has the detail"

    struct VaultLine: Equatable {
        let text: String
        let connected: Bool
    }

    /// Connected when the drive allows writing (a folder on this Mac counts, as for every other Vault action).
    static func vault(setUp: Bool, state: VolumeState?) -> VaultLine {
        guard setUp else { return VaultLine(text: "Photography Vault not set up", connected: false) }
        return state?.allowsWriting == true ? VaultLine(text: "Photography Vault connected", connected: true)
            : VaultLine(text: "Photography Vault not connected", connected: false)
    }

    static func backup(_ status: VaultTimeline) -> String { "Backup: " + status.words }
}

/// 211-D: in the editor and Decision mode the stage timeline is a drawer. One setting shared by
/// both modes, remembered between launches; never set means closed, so it collapses on entering them. Other views
/// always show the full panel.
struct TimelineDrawer: Equatable {
    static let defaultsKey = "timelineDrawerOpen"
    static let stripWidth: Double = 28

    private(set) var openInModes: Bool

    init(defaults: UserDefaults = .standard) {
        openInModes = defaults.bool(forKey: Self.defaultsKey)
    }

    mutating func toggle(defaults: UserDefaults = .standard) {
        openInModes.toggle()
        defaults.set(openInModes, forKey: Self.defaultsKey)
    }

    /// The full panel: always outside the editor and Decision mode, else only when the drawer was left open.
    func showsFullPanel(inEditorOrDecision modes: Bool) -> Bool { !modes || openInModes }

    func width(inEditorOrDecision modes: Bool) -> Double {
        showsFullPanel(inEditorOrDecision: modes) ? PhotoshootStages.width : Self.stripWidth
    }

    /// The chevron below the timeline icon: right-facing when closed, left-facing when open.
    var chevron: String { openInModes ? "chevron.left" : "chevron.right" }
    var help: String { openInModes ? "Close the timeline" : "Open the timeline" }
}
