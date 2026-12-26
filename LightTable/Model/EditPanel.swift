//
//  EditPanel.swift
//  LightTable
//
//  S3a step 4: the testable part of the editing panel in the originals loupe (EditInspector, ControlSliderRow,
//  EditBanner): its wording in one place (PLACEHOLDER until the user supplies it), how a saving state reads, the one
//  banner row, the sections, the registry that keeps an original's edits while the loupe steps (EditSessions), and the
//  panel's own open, follow and close (LoupeEditor). Every write still goes through EditSession and SidecarWriter.
//

import AppKit
import os
import LightTableKit
import Observation

/// PLACEHOLDER wording for the panel, its banner, its prompts and the quit warning: swap the words here.
enum EditWords {
    static let title = "Edit"
    static let openHelp = "Edit this photo (E)"
    static let closeHelp = "Close the editing panel (E)"
    static let cannotEditHelp = "This photo can't be edited while its file can't be read"
    static let notOfferedHelp = "Editing isn't offered for these photos"
    static let undo = "Undo"
    static let redo = "Redo"
    static let undoHelp = "Undo the last change (⌘Z)"
    static let redoHelp = "Redo (⇧⌘Z)"
    // FB3: Copy Settings and Paste Settings. PLACEHOLDER wording.
    static let copySettings = "Copy Settings"
    static let copySettingsHelp = "Copy this photo's settings, choosing which (⇧⌘C)"
    static let pasteSettings = "Paste Settings"
    static let pasteSettingsHelp = "Paste the copied settings onto this photo (⇧⌘V)"
    static let pasteSettingsEmptyHelp = "Copy a photo's settings first (⇧⌘C)"
    // PRE1a: Paste Settings onto several photos (Save Current Edit as Preset's words are SavePresetWords). PLACEHOLDER wording.
    static let pasteToSelection = "Paste Settings to Selection"
    static let undoPasteToSelection = "Undo Paste to Selection"
    static func batchPasteProgress(_ run: BatchPaste.Run) -> String {
        if run.kind == .match { return MatchFrameWords.progress(run.done, run.total, frame: run.frame) }
        let verb = run.kind == .paste ? "Pasting settings" : "Putting settings back"
        return "\(verb): \(run.done) of \(run.total)"
    }
    static func batchPasteSummary(_ run: BatchPaste.Run) -> String {
        let photos = run.changed.count == 1 ? "1 photo" : "\(run.changed.count) photos"
        let lead = switch run.kind {
        case .paste: "Settings pasted onto \(photos)"
        case .match: "Matched \(photos) to " + (run.frame ?? "the frame")
        case .undo: "Settings put back on \(photos)"
        }
        let done = run.versions.sentence(lead)
        let skipped = run.skipped.isEmpty ? "" : " \(run.skipped.count) skipped."
        let stopped = run.stopped ? " Stopped before the rest." : ""
        return done + skipped + stopped
    }
    /// ALT-PASTE-TARGET: Reset to Original on several photos says what it did and to which version of each.
    static func resetSummary(_ changed: Int, _ versions: VersionTally) -> String {
        versions.sentence("Reset to Original on \(changed == 1 ? "1 photo" : "\(changed) photos")")
    }
    static let batchPasteStop = "Stop"
    static let batchPasteDone = "Done"
    static let batchPasteOffline = "Its file can't be reached (offline or missing)"
    static let batchPasteDeclined = "Last edited in Lightroom; left as it is"
    static let batchPasteNotSaved = "Pasted, but not saved yet: it stays open and saves when it can"
    static let batchPasteChangedSince = "Edited since the paste; left as it is"
    // ENG1: shown only while the photo's edits are on an older rendering process. PLACEHOLDER wording.
    static let updateProcess = "Update to Current Process"
    static let updateProcessHelp = "Update to Current Process: this photo was edited with an older engine; updating can change its look. A RAW gets Vivid lights, close to the look it already has, with more detail in the brightest colours"
    static let copySettingsTitle = "Copy Settings"
    static let copySettingsNote = "Only the ticked groups are pasted; the rest of the other photo's edits stay as they are. A ticked group that is at its default here resets it there."
    static let copySettingsButton = "Copy"
    static let checkAll = "Check All"
    static let checkNone = "Check None"
    static let copyGroupUnavailableHelp = "This photo can't give this group here"
    static let resetSection = "Reset"
    static let resetSectionHelp = "Back to the default for every control in this panel"
    /// The permanent line under the title: double-clicking a control's name goes back to its default (a restyled slider's
    /// track does too, but a plain click on it no longer jumps).
    static let resetHint = "Double-click a name to reset"
    static let opening = "Opening…"

    static let saved = "Saved"
    /// Masks step 1: after Keep Mine, when their masks were kept beside mine or replaced by it, or one I deleted had been
    /// changed (step 2B); nil when none. The line is cut at 240 pt with its icon, so each fits that.
    static func savedMasks(_ masks: MaskMerge) -> String? {
        if masks.deleted > 0 {
            let others = [(masks.kept, "kept"), (masks.replaced, "replaced")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
            switch others.count {
            case 0: return masks.deleted == 1 ? "Saved. Your deleted mask stays deleted." : "Saved. The \(masks.deleted) you deleted stay deleted."
            case 1: return "Saved. Masks: \(others[0]), \(masks.deleted) deleted."
            default: return "Saved. \(others.joined(separator: ", ")), \(masks.deleted) deleted."
            }
        }
        return switch (masks.kept, masks.replaced) {
        case (0, 0): nil
        case (1, 0): "Saved. Their new mask was kept."
        case let (kept, 0): "Saved. Their \(kept) new masks were kept."
        case (0, 1): "Saved. Your mask replaced theirs."
        case let (0, replaced): "Saved. Your \(replaced) masks replaced theirs."
        case let (kept, replaced): "Saved. Their masks: \(kept) kept, \(replaced) replaced."
        }
    }
    static let saving = "Saving"
    static let notSavedUnreachable = "Not saved: RAW Workbench is not connected"
    static func notSavedEngine(_ text: String) -> String { "Not saved: \(text)" }
    static let notSavedConflict = "Not saved: see the note below"

    static let declined = "Not edited here: Lightroom keeps this photo's edits."
    static func cannotOpen(_ text: String) -> String { "Can't edit: \(text)" }
    static let otherEngineHoldsEdits = "this photo has edits, made with the other engine, that are not saved yet. Switch the engine back in Settings > Editor Features to finish them."

    static func conflict(_ conflict: EditSession.Conflict) -> String {
        switch conflict {
        case .changedElsewhere: "The sidecar was changed by another app. Your edits are kept here, not saved."
        case .unreadable: "The sidecar can't be read. Your edits are kept here, not saved."
        case .notXMP: "The sidecar isn't one LightTable can write. Your edits are kept here, not saved."
        case let .other(text): "Couldn't save: \(text). Your edits are kept here."
        }
    }

    /// Crop slice (#2687): a crop straightened in Lightroom, which the engine reads turned the wrong way.
    static let cropFromLightroom = "This photo's crop was straightened in Lightroom, so it can't be cropped here yet. Other edits work as usual."
    /// #2687 on the CLI path, the saving line (PLACEHOLDER).
    static let notSavedCropFromLightroom = "Not saved: this photo's crop was straightened in Lightroom, so its edits can't be saved yet on this engine. They are kept until LightTable quits. The embedded engine can save them."

    /// Crop slice, the crop tool (PLACEHOLDER).
    static let cropToolHelp = "Crop and straighten this photo"
    static let cropToolCloseHelp = "Close the crop tool"
    static let cropToolUnavailableHelp = "Cropping isn't offered here"
    static let cropChecking = CropWords.checking
    static let cropUnavailable = CropWords.unavailable
    static let cropReset = "Reset"
    static let cropResetHelp = "Back to the whole photo, level, unflipped, with a free shape. Turns stay."
    static let turnFailed = CropWords.turnFailed
    static let turnLeft = "Rotate left"
    static let turnLeftHelp = "Turn the photo a quarter turn to the left"
    static let turnRight = "Rotate right"
    static let turnRightHelp = "Turn the photo a quarter turn to the right"
    static let flipHorizontal = "Flip horizontally"
    static let flipHorizontalHelp = "Mirror the photo left to right"
    static let flipVertical = "Flip vertically"
    static let flipVerticalHelp = "Mirror the photo top to bottom"
    static let cropShape = "Shape"
    static let cropShapeHelp = "Choose the shape the crop keeps"
    static let cropShapeOriginal = CropWords.shapeOriginal
    static let cropShapeFree = CropWords.shapeFree
    static let cropShapeCurrent = CropWords.shapeCurrent
    static let cropLock = "Lock"
    static let cropLockHelp = "Keep the crop's present shape while it is dragged"
    static func curveResetHelp(_ channel: String) -> String { "Reset the \(channel) curve" }
    static let cropUnlockHelp = "Let the crop take any shape"
    static let cropTurnShape = "Swap"
    static let cropTurnShapeHelp = "Swap the shape's width and height (X)"
    static let cropApply = "Apply"
    static let cropApplyHelp = "Keep this crop and close the crop tool (Return)"
    static let cropLevel = "Level"
    static let cropLevelHelp = "Drag a line along something that should be level or upright, and the photo is turned to match"
    static let cropLevelCloseHelp = "Go back to moving the frame"
    static let cropRuler = "Ruler"
    static let cropRulerHelp = "Drag a ruler along something that should be level or upright; the photo turns as you drag"
    static let cropRulerCloseHelp = "Put the ruler away and go back to moving the frame"
    static let cropAuto = "Auto"
    static let cropAutoHelp = "Level the photo by its horizon or upright lines"
    static let cropAutoNothing = "No horizon or upright lines to level by"
    /// V6 suggestions (rule A: shown, accepted with the tick, never applied by themselves). PLACEHOLDER wording.
    static let cropSuggested = "Suggested crop"
    static let cropSuggestedHelp = "A crop round what the eye goes to, in the locked shape if there is one"
    static func cropSuggestedLevel(_ degrees: Double) -> String { String(format: "Level %.1f°", degrees) }
    static let cropSuggestedLevelHelp = "Turn the photo so the horizon Vision found is level"
    static let suggestionAccept = "Accept"
    static let suggestionDismiss = "Dismiss"
    static let removeHotPixels = "Remove Hot Pixels"
    static let removeHotPixelsHelp = "Takes out single bright or dark pixels a sensor leaves, mostly in long exposures"

    static let keepMine = "Keep Mine"
    static let keepMineHelp = "Write your edits over the sidecar as it is now, even if Lightroom has taken it over since"
    static let keepMineNote = "Keep Mine writes over the sidecar, even one Lightroom now owns."
    static let loadTheirs = "Load Theirs"
    static let loadTheirsHelp = "Drop your edits and use the sidecar as it is now (asks first)"

    static let loadTheirsTitle = "Load the sidecar's edits?"
    static let loadTheirsMessage = "Your edits to this photo since it was opened are dropped. This can't be undone."

    static let lightroomTitle = "Lightroom edited this photo last"
    static let lightroomMessage = "Edits made here are saved for LightCraft. Lightroom will not see them."
    static let lightroomEdit = "Edit Here"

    static let quitTitle = "Some edits aren't saved"
    static func quitMessage(_ count: Int) -> String {
        "\(count == 1 ? "One photo has" : "\(count) photos have") edits that couldn't be saved to a sidecar. Quitting drops them."
    }
    static let quitAnyway = "Quit Anyway"
    static let cancel = "Cancel"

    static let presets = "Presets"
    /// ED1: the info row for the Preset last applied to the photo, and the note under the Presets title for the last one
    /// clicked anywhere (kept across launches).
    static let lastPresetInfo = "Preset"
    /// P0-FIX: while a clicked Preset's apply is still out the line says so; the name changes only once it has landed.
    static func lastPresetNote(_ name: String?, applying: Bool = false) -> String {
        applying ? presetApplying : name.map { "Last Preset: \($0)" } ?? ""
    }
    static let presetApplying = "Applying…"
    /// FB-PRESETLINE: under it, the Preset last applied to the photo on screen, when it has one.
    static func appliedPresetNote(_ name: String?) -> String { name.map { "Preset Applied to this photo: \($0)" } ?? "" }
    static let favourites = LightroomLayout.favouritesTitle
    /// EYE1: favourites are added and removed from a right-click on a panel's header or a group's heading.
    static let addFavourite = "Add to Favourites"
    static let removeFavourite = "Remove from Favourites"
    // PLACEHOLDER WORDING: The user to change. EYE1: the eye on a panel's header.
    static let showSection = "Show Section"
    static let hideSection = "Hide Section"
    static let showSectionHelp = "This section's adjustments are hidden on the photo. Click to show them again"
    static let hideSectionHelp = "Hide this section's adjustments on the photo, keeping their values"
    static let moveUp = "Move Up"
    static let moveDown = "Move Down"
    static let moveHelp = "Move this favourite up or down"
    static let dragHelp = "Drag to change the order of the Favourites"
    static let reorderHelp = "Show handles to change the order of the controls and sections"
    static let reorderDoneHelp = "Hide the handles for changing the order"
    static let reorderItemHelp = "Drag to change the order of this control"
    static let reorderPanelHelp = "Drag to change the order of this section"
    static let presetAmount = "Amount"
    static let presetAmountHelp = "Double-click to go back to 100"
    // PLACEHOLDER WORDING: The user to change.
    static let profile = "Profile"
    static let profileHelp = "How strongly the photo's profile applies. Double-click to go back to the default"
    // PLACEHOLDER WORDING: The user to change.
    static let profileAmount = "Amount"
    // PLACEHOLDER WORDING: The user to change. S-C: the Profile menu's lists (a context action on the menu stars the current profile).
    static let profileFavourites = "Favourites"
    static let profileRecent = "Recent"
    static let profileFavourite = "Add to Favourites"
    static let profileUnfavourite = "Remove from Favourites"
    /// BASE1. PLACEHOLDER wording for the user.
    static let standardBase = "Adobe-like base"
    static let standardBaseHelp = "Start this raw from a fixed look close to Lightroom's Adobe Standard instead of its camera's own JPEG, so Lightroom presets look as they did there. Imported Lightroom presets switch it on"
    /// HIGHLIGHTS-MENU. PLACEHOLDER wording for the user.
    static let highlights = "Highlight style"
    /// Shown in the menu where the photo has no choice.
    static let highlightsNone = "-"
    static func highlightsChoice(_ look: HighlightsLook) -> String {
        switch look {
        case .smooth: "Smooth"
        case .vividLights: "Vivid lights"
        }
    }
    static let highlightsHelp = "Smooth: bright areas fade gently to white. Vivid lights: strong colours stay strong; made for light trails and LEDs. Use Smooth when the sun is in the picture"
    static let highlightsRawOnly = "Highlight style is for RAW photos only, and not for Apple ProRAW, which has its own highlights"
    static let highlightsOldProcess = "This photo was edited with an engine too old for Highlight style: use Update to Current Process first"
    static let highlightsUnavailable = "Highlight style is not available here"
    static let highlightsNotKept = "The engine did not keep the Highlight style, so nothing was changed."
    static let profilePickerHelp = "Choose the photo's profile, the colour look its edits start from"
    static let profileColorHelp = "The Color profile is the plain starting point, so its Amount has no effect. Choose another profile to use it"
    static let profileUnavailable = "Profiles are not available here"
    // PLACEHOLDER WORDING: The user to change. S-A: the photo's own profile could not be read, so there is no going back to it.
    static let profileUnknown = "The photo's own profile could not be read"
    static let profileUnknownHelp = "The photo's own profile could not be read, so the profile can't be changed here. It is left as it is"
    // PLACEHOLDER WORDING: The user to change.
    static let presetRowHelp = "Rest on a preset to see it on the photo, click to apply it"
    static func presetAppliedLabel(_ amount: Int) -> String { "Applied at \(amount) percent" }
    /// UI-4: the first category tab, every preset (the photo as it is, before one is picked).
    static let presetsAllTab = "Original"
    /// FB1: the families are a dropdown; its first line shows every family.
    static let presetsAllFamilies = "All families"
    static let presetsFamilyPicker = "Preset family"
    // PLACEHOLDER WORDING: The user to change. PV1: the Presets box's two views.
    static let presetsVisual = "Visual"
    static let presetsList = "List"
    static let presetsVisualHelp = "Show each preset as a small picture of the photo"
    static let presetsListHelp = "Show the presets by name only"
    static func presetFamilyHelp(open: Bool) -> String { open ? "Fold this family away" : "Show this family's presets" }
    static let showPresetsFolder = "Show Presets Folder"
    static let showPresetsFolderHelp = "Show the folder of .lcpreset presets in Finder"
    /// RST1: the Develop menu, the filmstrip's right-click and the button under the Presets.
    static let developMenu = "Develop"
    static let resetToOriginal = "Reset to Original"
    static let reset = "Reset"
    static let resetToOriginalHelp = "Reset to Original: every LightTable edit off (crop, healing, masks, neural brush, Neural Denoise), "
        + "as one step Undo brings back. With several photos selected, each of them."
    static let noPresets = "No presets yet. Add .lcpreset files to the presets folder."
    static func presetProblems(_ files: Int) -> String {
        files == 1 ? "1 preset file has a problem" : "\(files) preset files have problems"
    }
    static func presetProblemHelp(_ file: String, _ reason: String) -> String { "\(file): \(reason)" }

    /// Every fixed line above, for the vocabulary check.
    static var all: [String] {
        [title, openHelp, closeHelp, cannotEditHelp, notOfferedHelp, undo, redo, undoHelp, redoHelp, resetSection, resetSectionHelp, resetHint,
         opening, saved, savedMasks(MaskMerge(kept: 1))!, savedMasks(MaskMerge(kept: 2))!, savedMasks(MaskMerge(replaced: 1))!,
         savedMasks(MaskMerge(replaced: 2))!, savedMasks(MaskMerge(kept: 2, replaced: 1))!,
         savedMasks(MaskMerge(deleted: 1))!, savedMasks(MaskMerge(deleted: 2))!, savedMasks(MaskMerge(kept: 2, deleted: 1))!,
         savedMasks(MaskMerge(kept: 2, replaced: 1, deleted: 1))!, saving, notSavedUnreachable, notSavedConflict, declined, keepMine, keepMineHelp,
         keepMineNote, loadTheirs, loadTheirsHelp, loadTheirsTitle, loadTheirsMessage, lightroomTitle, lightroomMessage,
         lightroomEdit, quitTitle, quitMessage(1), quitMessage(3), quitAnyway, cancel,
         presets, presetRowHelp, presetAmount, presetAmountHelp, profile, profileHelp, profileAmount, profilePickerHelp,
         profileColorHelp, profileUnavailable, profileUnknown, profileUnknownHelp, presetsAllTab, presetsAllFamilies, presetsFamilyPicker, showPresetsFolder,
         showPresetsFolderHelp, noPresets, presetProblems(1), presetProblems(3), cropFromLightroom, notSavedCropFromLightroom,
         cropToolHelp, cropToolCloseHelp, cropToolUnavailableHelp, cropChecking, cropUnavailable, cropReset, cropResetHelp,
         cropShape, cropShapeHelp, cropShapeOriginal, cropShapeFree, cropShapeCurrent, cropLock, cropLockHelp, cropUnlockHelp, curveResetHelp("RGB"),
         cropTurnShape, cropTurnShapeHelp, cropApply, cropApplyHelp, cropLevel, cropLevelHelp, cropLevelCloseHelp, cropRuler, cropRulerHelp, cropRulerCloseHelp,
         cropAuto, cropAutoHelp, cropAutoNothing, removeHotPixels, removeHotPixelsHelp,
         reorderHelp, reorderDoneHelp, reorderItemHelp, reorderPanelHelp,
         presetsVisual, presetsList, presetsVisualHelp, presetsListHelp, presetFamilyHelp(open: true), presetFamilyHelp(open: false),
         developMenu, resetToOriginal, reset, resetToOriginalHelp]
        + DockWords.all
        + HistoryWords.hist2cAll
        + AIDefringeWords.all
        + healAll
        + [EditSession.Conflict.changedElsewhere, .unreadable, .notXMP].map(conflict)
    }
}

enum EditPanel {
    /// The panel's default width (the user can drag it): the picture narrows by it, nothing else moves.
    static let width: CGFloat = 300
    /// A dragged width held to the same window-aware range as the info column.
    static func clamped(_ width: CGFloat, window: CGFloat) -> CGFloat { InfoColumnWidth.clamped(width, window: window) }
    /// The panel sits at the right edge, so a negative translation widens it.
    static func dragged(from start: CGFloat, translation: CGFloat, window: CGFloat) -> CGFloat {
        InfoColumnWidth.dragged(from: start, translation: translation, window: window)
    }
    /// The banner row's height while a conflict banner shows; with none there is no row (UI polish: the space went to the Presets box).
    static let bannerHeight: CGFloat = 78
    /// The long edge of an edit's picture while the panel is open.
    static let renderLongEdge = 2048

    /// The panels (LightroomLayout ids) open when the editing panel first shows, as in Lightroom; the rest start collapsed.
    static let openByDefault: Set<String> = ["basic"]
    /// Layout slice: opened again each time the editor opens, whatever was collapsed before.
    static let openOnEachOpen: Set<String> = ["crop"]
    /// Slice 2b: the Presets box has one fixed height (docs/UI-STABILITY.md): title, the scrolling list, the Amount row, a
    /// rule, the Profile row, the folder link and the note line, so nothing moves whatever the photo or the panel's own height.
    /// UI polish: the list is taller by the space the Edit box gave up (no Saved line there, no empty banner row), so the first
    /// panel below stays where it was (UIPolishTests).
    static let presetListHeight: CGFloat = 193
    /// The presets area is never shorter than this, however small the panel is dragged. 80 less the Highlight style row
    /// and its gap, so the left column still fits a 1280 by 820 window.
    static let presetListMinimumHeight: CGFloat = 54
    /// ControlSliderRow is 40 pt tall, and the Amount is one; so is the Profile row.
    static let presetAmountRowHeight: CGFloat = 40
    /// The Divider between the Amount row and the Profile row.
    static let presetRuleHeight: CGFloat = 1
    /// The views use these same constants, so a layout change moves the box and the tests that read it.
    static let presetStackSpacing: CGFloat = 4
    static let presetFolderRowHeight: CGFloat = 22
    static let presetNoteHeight: CGFloat = 16
    static let presetsTitleHeight: CGFloat = 16
    static let presetsTitleSpacing: CGFloat = 6
    /// The "Adobe-like base" switch under the Profile row.
    static let standardBaseRowHeight: CGFloat = 18
    /// HIGHLIGHTS-MENU: the Highlight style menu under the base switch.
    static let highlightsRowHeight: CGFloat = 22
    /// ED1: the "Last Preset" line under the Presets title.
    static let lastPresetNoteHeight: CGFloat = 14
    static let presetsBoxPadding: CGFloat = 8
    /// The Edit box's title row, and the spacing between its rows and between the two boxes.
    static let editTitleRowHeight: CGFloat = 24
    static let editBoxSpacing: CGFloat = 8
    static let boxesSpacing: CGFloat = 10
    /// The Profile row's number is typed under its own key: Basic's Profile row is the same control, and two rows
    /// sharing one key would both turn into fields and fight for focus.
    static let presetsProfileTypingID = "presets.profile"
    /// The profile drop-down's fixed width, so the Amount slider beside it never moves.
    static let profilePickerWidth: CGFloat = 120
    /// The engine ignores the Amount for its plain Color profile (pipeline `effective`: `lc.color` is the identity), so the slider is greyed there.
    /// S-A follow-up: inert too over an unknown profile, so no Amount is saved against a profile nobody could read.
    static func profileAmountIsInert(profile: String) -> Bool { profile == EditSettings.defaultProfile || profile == EditSettings.unknownProfile }
    /// Every row of the box, top to bottom, in the order PresetsView stacks them.
    static let presetsRows: [CGFloat] = [presetListHeight, presetAmountRowHeight, presetRuleHeight, presetAmountRowHeight,
                                         standardBaseRowHeight, highlightsRowHeight, presetFolderRowHeight, presetNoteHeight]
    static let presetsBoxHeight: CGFloat = presetsBoxPadding * 2 + presetsTitleHeight + presetsTitleSpacing
        + presetsRows.reduce(0, +) + presetStackSpacing * CGFloat(presetsRows.count - 1)
    /// The least the Presets panel can be drawn in: the box with its two "Preset" lines and the list at its shortest.
    static let presetsBoxMinimumHeight: CGFloat = presetsBoxHeight + lastPresetNoteHeight * 2
        - presetListHeight + presetListMinimumHeight
    static func presetsHeight(panel: CGFloat) -> CGFloat { presetsBoxHeight }
    /// The slide in and out.
    static let slideSeconds = 0.2

    struct Line: Equatable {
        enum Tone: Equatable { case quiet, busy, warning }
        var text: String
        var tone: Tone
    }

    /// The saving line under the panel's title.
    static func line(_ saving: EditSession.Saving, created: URL? = nil, masks: MaskMerge = MaskMerge()) -> Line {
        switch saving {
        case .saved: Line(text: EditWords.savedMasks(masks) ?? created.map { FirstSidecarWords.savedTo($0.lastPathComponent) } ?? EditWords.saved, tone: .quiet)
        case let .notSaved(.cannotCreate(reason)): Line(text: FirstSidecarWords.notSaved(reason), tone: .warning)
        case .pending, .saving: Line(text: EditWords.saving, tone: .busy)
        case .notSaved(.originalUnreachable): Line(text: EditWords.notSavedUnreachable, tone: .warning)
        case let .notSaved(.engineFailed(text)): Line(text: EditWords.notSavedEngine(text), tone: .warning)
        case let .notSaved(.cropFromLightroom(text)): Line(text: text, tone: .warning)
        case .conflict: Line(text: EditWords.notSavedConflict, tone: .warning)
        }
    }

    /// The Saved line (top bar): the saving state while editing, else why there is nothing to edit.
    @MainActor
    static func statusLine(phase: LoupeEditor.Phase, session: EditSession?) -> Line {
        switch phase {
        case .opening: Line(text: EditWords.opening, tone: .busy)
        case .declined: Line(text: EditWords.declined, tone: .warning)
        case let .failed(text): Line(text: text, tone: .warning)
        case .editing: session.map { line($0.saving, created: $0.createdSidecar, masks: $0.keptMasks) } ?? Line(text: EditWords.opening, tone: .busy)
        }
    }

    /// What the one banner row shows: a conflict with Keep Mine and Load Theirs, else nothing (the row stays, empty).
    struct Banner: Equatable {
        var message: String
        var note: String
    }

    static func banner(_ saving: EditSession.Saving) -> Banner? {
        guard case let .conflict(conflict) = saving else { return nil }
        return Banner(message: EditWords.conflict(conflict), note: EditWords.keepMineNote)
    }

    /// The engine's RGBA picture as an image to draw.
    static func image(_ rendered: RenderedImage) -> CGImage? {
        guard rendered.width > 0, rendered.height > 0, rendered.rgba.count >= rendered.stride * rendered.height,
              let provider = CGDataProvider(data: rendered.rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: rendered.width, height: rendered.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rendered.stride,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The edits of each original the editor has open, kept while the loupe steps: a session whose edits could not be
/// written (RAW Workbench gone, a conflict, a folder at the sidecar's name) stays here in memory, and the same session comes back when that
/// original is edited again. A session with nothing left unsaved is let go once the loupe moves on.
@MainActor
@Observable
final class EditSessions {
    static let shared = EditSessions()

    private(set) var sessions: [String: EditSession] = [:]
    @ObservationIgnored private var opening: [String: Task<EditSession?, Error>] = [:]
    @ObservationIgnored private var catalogues: [String: ControlCatalogue] = [:]
    /// Originals a panel is editing right now: `leave` saves their sessions but never closes or drops them (review fix).
    @ObservationIgnored private var attached: Set<String> = []
    /// LENS1b: photos a background job holds (`claim`), each with the opens waiting for its release.
    @ObservationIgnored private var claimed: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// P0-FIX: bumped each time `open` hands out a session, so a `leave` whose save was still running when the same photo was
    /// opened again (the loupe stepping back, a filmstrip copy, a batch) never closes the session now in use.
    @ObservationIgnored private var handedOut: [String: Int] = [:]

    func attach(_ original: URL, version: String? = nil) { attached.insert(Self.key(original, version: version)) }
    func detach(_ original: URL, version: String? = nil) { attached.remove(Self.key(original, version: version)) }

    /// VC1c: a version 2+ is kept apart from the photo's version 1 (the sidecar) and from its other versions, so an edit
    /// to one never reaches another. Version 1 keeps the key it always had.
    static func key(_ original: URL, version: String? = nil) -> String {
        let path = original.standardizedFileURL.path
        guard let version, version != VersionFile.mainID else { return path }
        return path + "~" + version
    }

    func session(for original: URL, version: String? = nil) -> EditSession? { sessions[Self.key(original, version: version)] }

    /// MIGRATE-WB: whether the editor holds a photo inside `folder` (open, or with edits not saved yet).
    func holds(inside folder: URL) -> Bool { sessions.keys.contains { Library.isInside($0, folder.path) } }

    /// Slice B: which engine (EditorEngine.key) each kept session was opened on. A session only talks to its own engine,
    /// so one kept across a switch of engines is never handed to the other.
    @ObservationIgnored private var engines: [String: String] = [:]

    /// The session kept for this original, else a new one (nil when the Lightroom question is declined).
    /// `engine` is the one the panel is on: a kept session from the other engine is saved and let go first, and when its
    /// edits cannot be saved yet, the panel says so rather than showing a picture the engine cannot draw.
    /// VC1c: `version` is the photo's version to edit (nil or version 1: the sidecar, as before).
    func open(_ original: URL, catalogue: ControlCatalogue, environment: EditSession.Environment, engine: String = "",
              version: VersionTarget? = nil, confirmLightroom: @escaping () async -> Bool) async throws -> EditSession? {
        if SidecarWriter.isFrozen(original) { throw RenderEngineError.other(MigrateWords.editRefused) }
        let id = version?.id
        let key = Self.key(original, version: id)
        while claimed[key] != nil {
            await withCheckedContinuation { waiting in
                if claimed[key] != nil { claimed[key]?.append(waiting) } else { waiting.resume() }
            }
        }
        if sessions[key] != nil, (engines[key] ?? engine) != engine {
            await leave(original, version: id)
            if sessions[key] != nil { throw RenderEngineError.other(EditWords.otherEngineHoldsEdits) }
        }
        if let kept = sessions[key] { handedOut[key, default: 0] &+= 1; return kept }
        if let running = opening[key] {
            let session = try await running.value
            handedOut[key, default: 0] &+= 1
            return session
        }
        let task = Task { try await EditSession.open(original, catalogue: catalogue, environment: environment, version: version,
                                                     confirmLightroom: confirmLightroom) }
        opening[key] = task
        defer { opening[key] = nil }
        let session = try await task.value
        if let session { sessions[key] = session; engines[key] = engine }
        handedOut[key, default: 0] &+= 1
        return session
    }

    /// Saves before the loupe steps or the panel closes. False while a conflict holds the step. A session left with
    /// nothing unsaved is closed and let go; one with edits only in memory is kept.
    @discardableResult
    func leave(_ original: URL, version: String? = nil) async -> Bool {
        let key = Self.key(original, version: version)
        guard let session = sessions[key] else { return true }
        // A drag cut off by the step or the close never sends its end: a kept session would come back drafting.
        session.endGesture()
        let handed = handedOut[key]
        let free = await session.flush()
        if handedOut[key] != handed {
            let name = original.lastPathComponent
            EditFlowLog.log.notice("kept \(name, privacy: .public) open: opened again while it was being saved")
        }
        if !session.hasUnsavedEdits, !session.stepHeld, !attached.contains(key), sessions[key] === session, handedOut[key] == handed {
            sessions[key] = nil
            engines[key] = nil
            // P0-FIX: closed in the same step it is let go (it was just saved), never after another wait.
            session.closeSaved()
        }
        return free
    }

    /// LENS1b: a photo held by a background job (the lens migration) for one step of its own, in a session of its own.
    /// Taken only when no session is kept or opening for it, in one step on the main actor, so the check and the hold
    /// can't be split; while held, `open` waits for `release` and then opens afresh from what the job wrote.
    func claim(_ original: URL, version: String? = nil) -> Bool {
        let key = Self.key(original, version: version)
        guard sessions[key] == nil, opening[key] == nil, claimed[key] == nil else { return false }
        claimed[key] = []
        return true
    }

    func release(_ original: URL, version: String? = nil) {
        for waiting in claimed.removeValue(forKey: Self.key(original, version: version)) ?? [] { waiting.resume() }
    }

    func isClaimed(_ original: URL, version: String? = nil) -> Bool { claimed[Self.key(original, version: version)] != nil }

    /// Edits that are only in memory: the quit warning's question.
    var unsaved: Int { sessions.values.filter(\.hasUnsavedEdits).count }

    /// Quitting: every session saves what it can; the ones that could not are kept and counted by `unsaved`.
    func flushAll() async {
        for session in Array(sessions.values) { await leave(session.original, version: session.version?.id) }
    }

    /// The control list, asked of the CLI once.
    func catalogue(cli: String, load: () async throws -> ControlCatalogue) async throws -> ControlCatalogue {
        if let known = catalogues[cli] { return known }
        let loaded = try await load()
        catalogues[cli] = loaded
        return loaded
    }
}

/// The panel in one loupe: open or not, and the session of the original on screen, which it follows as the loupe steps.
@MainActor
@Observable
final class LoupeEditor {
    enum Phase: Equatable {
        case opening
        case editing
        /// The Lightroom question was declined: no edits here.
        case declined
        case failed(String)
    }

    struct Context {
        var catalogue: () async throws -> ControlCatalogue
        var environment: (ControlCatalogue) -> EditSession.Environment
        var confirmLightroom: () async -> Bool
        /// Slice B: the engine's key, so a session kept across a switch of engines is not reused.
        var engine = ""
        /// VC1c: the photo's current version (version 1 when nil): what the panel, Paste to selection and Reset to
        /// Original open. Nil where versions can't be kept (no photoshoot), and then always version 1.
        var version: (@Sendable (URL) async -> VersionTarget?)? = nil

        /// The linked-in engine's context, as the loupe, Paste to selection and Artemis's edits open a photo on it.
        static func embedded(_ engine: EmbeddedRenderEngine, history: @escaping @Sendable (URL) async -> EditHistoryLocation?,
                             version: (@Sendable (URL) async -> VersionTarget?)?,
                             confirmLightroom: @escaping () async -> Bool) -> Context {
            Context(
                catalogue: { try await EditSessions.shared.catalogue(cli: engine.key) { try await engine.catalogue() } },
                environment: {
                    var environment = EditSession.Environment.embedded(engine, catalogue: $0)
                    environment.history = history
                    environment.depthModel = { LensBlurDepthModel.installed(in: LensBlurDepthModel.folder) }
                    return environment
                },
                confirmLightroom: confirmLightroom, engine: engine.key, version: version)
        }

        /// The engine EngineChoice names: the linked-in one when chosen and started, else the CLI in Settings. HIST2: the
        /// history is kept on the linked-in engine only (the CLI path keeps it in memory, as before).
        static func chosen(cli: String, history: @escaping @Sendable (URL) async -> EditHistoryLocation?,
                           version: (@Sendable (URL) async -> VersionTarget?)?, confirmLightroom: @escaping () async -> Bool) -> Context {
            if EngineChoice.embedded, let engine = EmbeddedRenderEngine.shared {
                return .embedded(engine, history: history, version: version, confirmLightroom: confirmLightroom)
            }
            let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner, start: CLIUntouched.live)
            return Context(
                catalogue: { try await EditSessions.shared.catalogue(cli: cli) { try await bridge.catalogue() } },
                environment: { .cli(bridge, catalogue: $0) },
                confirmLightroom: confirmLightroom, engine: "cli:\(cli)", version: version)
        }
    }

    let sessions: EditSessions
    @ObservationIgnored private let context: Context
    private(set) var isOpen = false
    /// S3a step 5: called after a save point (a step, the panel closing, the loupe leaving) so the grid's developed previews
    /// look at the changed sidecars again.
    @ObservationIgnored var onSaved: (() async -> Void)?
    /// PRE1a: the Paste button's batch (several photos checked, this one among them); true when it took the paste.
    @ObservationIgnored var pasteToMany: (() -> Bool)?
    private(set) var original: URL?
    /// VC1c: the version of `original` the panel edits; nil for version 1.
    private(set) var versionID: String?
    private(set) var phase: Phase = .opening
    private(set) var session: EditSession?
    private(set) var catalogue: ControlCatalogue?
    /// The panels shown open; Basic to begin with.
    var expanded = EditPanel.openByDefault.union([LightroomLayout.favouritesID])
    /// The starred groups, in the order the Favourites section shows them; kept in the app's own settings.
    private(set) var favourites: Favourites
    @ObservationIgnored let favouritesStore: FavouritesStore
    /// His own order of sections and controls; kept in preferences.json a moment after the last change.
    private(set) var panelOrder: PanelOrder.Saved
    /// Whether the drag handles show: this session only, off to begin with.
    var reordering = false
    /// What the dock's Edit place shows: the Develop panels, or History (H1) or Masks (step 2B) in place of them, chosen on
    /// the rail; this session only.
    enum DockView { case develop, history, masks }
    var dockView = DockView.develop
    var showingHistory: Bool { dockView == .history }
    var showingMasks: Bool { dockView == .masks }
    @ObservationIgnored private let panelOrderStore: PreferencesStore
    @ObservationIgnored private let panelOrderDelay: Duration
    @ObservationIgnored private var panelOrderSave: Task<Void, Never>?
    /// Shown or hidden as a preference, across photos, loupe closes and launches.
    @ObservationIgnored let preference: EditPanelPreference
    /// The Presets group: its listing, the preset chosen and its Amount, while the panel stays open.
    let presets: EditPresetPanel
    /// RF2: the Super Denoise row's job for the photo on screen.
    let superDenoise = SuperDenoiseRow()
    /// LB2: Lens Blur's refine brush, chosen in the panel and painted in the loupe.
    let lensBlurBrush = LensBlurBrushTool()
    /// LB4: Visualize Depth and the focal-range picker, chosen in the panel and used in the loupe.
    let lensBlurDepth = LensBlurDepthTool()
    /// DB-c: the Dodge and Burn brush, chosen in the panel and painted in the loupe.
    let dodgeBurnBrush = DodgeBurnBrushTool()
    /// Masks step 2B: the mask chosen in the Masks panel, its sliders, and whether the loupe shows it in red.
    let maskTool = MaskTool()
    @ObservationIgnored private var load = 0
    /// P0-FIX: the one reopen of a closed session running, and the follow running (with its photo), for others to wait on.
    @ObservationIgnored private var reopening: Task<EditSession?, Never>?
    @ObservationIgnored private var following: URL?
    @ObservationIgnored private var followToken = 0
    @ObservationIgnored private var followWaiters: [CheckedContinuation<Void, Never>] = []

    init(sessions: EditSessions, context: Context, presets: EditPresetPanel? = nil, preference: EditPanelPreference = .standard,
         favouritesStore: FavouritesStore = .standard, panelOrderStore: PreferencesStore = .shared,
         panelOrderDelay: Duration = .milliseconds(1500)) {
        self.panelOrderStore = panelOrderStore
        self.panelOrderDelay = panelOrderDelay
        self.panelOrder = PanelOrder.load(from: panelOrderStore)
        self.favouritesStore = favouritesStore
        self.favourites = favouritesStore.favourites
        self.sessions = sessions
        self.context = context
        self.presets = presets ?? EditPresetPanel()
        self.preference = preference
        self.presets.reopen = { [weak self] closed in await self?.reopen(closed) }
    }

    /// P0-FIX: the panel's session for the photo on screen, opened again when it was closed under the panel (a save on
    /// leaving that finished while the loupe stayed on the photo). Waits for a follow of this photo already running. Every
    /// apply and paste goes through this, so none is dropped as "the photo was closed". Nil when the panel is shut or on no
    /// photo.
    func liveSession() async -> EditSession? {
        if session == nil, let original { await followEnded(of: original) }
        guard let session else { return nil }
        return session.isClosed ? await reopen(session) : session
    }

    /// P0-FIX: `closed` was the panel's session; it is opened again for the same photo and handed back. One reopen at a
    /// time: every caller (the loupe's watch, a step, a paste, a preset) waits for the one running. The Presets panel's
    /// state (its click in flight, its generation) is left alone: this is the same photo, not a new one.
    func reopen(_ closed: EditSession) async -> EditSession? {
        guard isOpen, let original, closed.original == original else { return nil }
        if let session, session !== closed, !session.isClosed { return session }
        if let running = reopening { return await running.value }
        if following == original {
            await followEnded(of: original)
            if let session, !session.isClosed { return session }
        }
        let name = original.lastPathComponent
        EditFlowLog.log.error("the panel held a closed edit of \(name, privacy: .public); opening the photo again")
        let task = Task { await reopenNow(original) }
        reopening = task
        defer { reopening = nil }
        return await task.value
    }

    private func reopenNow(_ original: URL) async -> EditSession? {
        let mine = load
        do {
            let catalogue = try await context.catalogue()
            let target = await context.version?(original)
            let id = Self.versionID(target)
            guard mine == load, self.original == original, id == versionID else { return nil }
            let opened = try await sessions.open(original, catalogue: catalogue, environment: context.environment(catalogue),
                                                 engine: context.engine, version: target, confirmLightroom: context.confirmLightroom)
            guard let opened else { return nil }
            guard mine == load, self.original == original, id == versionID else {
                await sessions.leave(original, version: id)
                return nil
            }
            self.catalogue = catalogue
            sessions.attach(original, version: id)
            opened.endGesture()
            forwardEdits(of: opened)
            session = opened
            phase = .editing
            return opened
        } catch {
            let (name, words) = (original.lastPathComponent, Self.words(error))
            EditFlowLog.log.error("could not open \(name, privacy: .public) again: \(words, privacy: .public)")
            return nil
        }
    }

    /// P0-FIX: an edit made on `session` after it was closed lands on the photo opened again, in order.
    private func forwardEdits(of session: EditSession) {
        session.forwardWhenClosed = { [weak self] apply in
            Task { @MainActor in
                guard let live = await self?.reopen(session) else {
                    let name = session.original.lastPathComponent
                    EditFlowLog.log.error("edit on \(name, privacy: .public) after it was closed: dropped, the photo is no longer shown")
                    return
                }
                apply(live)
            }
        }
    }

    /// P0-FIX: the loupe's Paste onto the photo on screen: never onto a closed session, and pasted again (once) on the
    /// photo opened afresh when it was closed while the paste was worked out.
    @discardableResult
    func pasteOntoShown(_ copyPaste: EditCopyPaste = .shared) async -> Bool {
        guard let live = await liveSession() else {
            copyPaste.report(.dropped(PasteWords.closed), target: original?.lastPathComponent ?? "", groups: copyPaste.clipboard?.groups ?? [])
            return false
        }
        let changed = (try? await copyPaste.paste(into: live)) ?? false
        guard !changed, live.isClosed, let again = await liveSession(), again !== live else { return changed }
        return (try? await copyPaste.paste(into: again)) ?? false
    }

    func toggleFavourite(group key: String) { changeFavourites { $0.toggle(key) } }
    func toggleFavourite(panel: LightroomLayout.Panel) { changeFavourites { $0.toggle(panel) } }
    func moveFavourite(_ key: String, by step: Int) {
        let visible = favouritesPanel?.groups.map(\.key) ?? []
        changeFavourites { $0.move(key, by: step, visible: visible) }
    }
    func moveFavourite(_ key: String, onto target: String) { changeFavourites { $0.move(key, onto: target) } }

    private func changeFavourites(_ change: (inout Favourites) -> Void) {
        change(&favourites)
        favouritesStore.write(favourites)
    }

    /// The Favourites section's content: nil (so the section is not drawn) until something is starred.
    var favouritesPanel: LightroomLayout.Panel? {
        catalogue.flatMap { LightroomLayout.favouritesPanel(keys: favourites.keys, in: orderedPanels(for: $0)) }
    }

    /// The sections in his order, with the controls of each group in his order.
    func orderedPanels(for catalogue: ControlCatalogue) -> [LightroomLayout.Panel] {
        PanelOrder.apply(panelOrder, to: LightroomLayout.panels(for: catalogue))
    }

    func moveControl(_ id: String, onto target: String, group key: String) {
        guard let catalogue else { return }
        changePanelOrder { PanelOrder.movedItem(id, onto: target, group: key, in: $0, panels: orderedPanels(for: catalogue)) }
    }

    func moveSection(_ id: String, onto target: String) {
        guard let catalogue else { return }
        changePanelOrder { PanelOrder.movedPanel(id, onto: target, in: $0, panels: orderedPanels(for: catalogue)) }
    }

    /// Each change restarts the wait, so a run of drags is written once.
    private func changePanelOrder(_ change: (PanelOrder.Saved) -> PanelOrder.Saved) {
        let changed = change(panelOrder)
        guard changed != panelOrder else { return }
        panelOrder = changed
        panelOrderSave?.cancel()
        let (store, delay) = (panelOrderStore, panelOrderDelay)
        panelOrderSave = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            PanelOrder.save(changed, to: store)
        }
    }

    /// The slider button or E: shows or hides the panel and keeps that as the preference.
    func toggle(_ original: URL) async {
        preference.set(!isOpen)
        if isOpen { await close() } else { await open(original) }
    }

    /// The loupe opening on an original: the panel comes with it when it was left shown.
    /// `editable` is false for an offline or missing original: the panel is not opened on a file it cannot reach.
    func appear(_ original: URL, editable: Bool = true) async {
        if preference.shown, editable, !isOpen { await open(original) }
    }

    /// E or the Edit button: opens the panel on this original. The presets are read again each time it opens.
    func open(_ original: URL) async {
        if !isOpen { Task { await presets.refresh() }; expanded.formUnion(EditPanel.openOnEachOpen) }
        isOpen = true
        await follow(original)
    }

    /// The loupe is on another original: the panel opens its session (the kept one, if any).
    func follow(_ original: URL) async {
        guard isOpen else { return }
        followToken &+= 1
        let mine = followToken
        following = original
        await followNow(original)
        guard mine == followToken else { return }
        following = nil
        for waiter in followWaiters { waiter.resume() }
        followWaiters = []
    }

    /// P0-FIX: returns once the follow of `original` running now (if any) has ended.
    private func followEnded(of original: URL) async {
        guard following == original else { return }
        await withCheckedContinuation { followWaiters.append($0) }
    }

    private func followNow(_ original: URL) async {
        load += 1
        let mine = load
        if let previous = self.original, previous != original { sessions.detach(previous, version: versionID) }
        session?.endGesture()
        presets.leave(session, closing: false)
        self.original = original
        session = nil
        phase = .opening
        do {
            let catalogue = try await context.catalogue()
            let target = await context.version?(original)
            guard mine == load else { return }
            let id = Self.versionID(target)
            versionID = id
            let opened = try await sessions.open(original, catalogue: catalogue, environment: context.environment(catalogue),
                                                 engine: context.engine, version: target, confirmLightroom: context.confirmLightroom)
            guard mine == load else {
                // Another original took the panel while this one opened: let this one go if nothing is using it.
                if self.original != original || versionID != id { await sessions.leave(original, version: id) }
                return
            }
            self.catalogue = catalogue
            if let opened { sessions.attach(original, version: id); forwardEdits(of: opened) }
            // A kept session's last drag may have gone on after it was left (a late slider value): it starts settled.
            opened?.endGesture()
            session = opened
            phase = opened == nil ? .declined : .editing
        } catch {
            guard mine == load else { return }
            phase = .failed(Self.words(error))
        }
    }

    /// Closes the panel (hidden, or the loupe going), saving first; edits that can't be saved stay in `sessions`.
    func close() async {
        isOpen = false
        load += 1
        let (leaving, version) = (original, versionID)
        session?.endGesture()
        presets.leave(session, closing: true)
        (session, original, versionID, phase) = (nil, nil, nil, .opening)
        if let leaving { sessions.detach(leaving, version: version) }
        if let leaving { await sessions.leave(leaving, version: version); await onSaved?() }
    }

    /// Before the loupe steps: saves; false (and the panel shows the banner) while a conflict holds the step.
    func step(from original: URL) async -> Bool {
        let version = original == self.original ? versionID : nil
        if sessions.session(for: original, version: version)?.stepHeld == true {
            if !isOpen || self.original != original { await open(original) }
            return false
        }
        sessions.detach(original, version: version)
        let free = await sessions.leave(original, version: version)
        // A conflict that came up during the save holds the step: the panel shows its banner on this photo.
        if !free {
            if isOpen, self.original == original { sessions.attach(original, version: version) } else { await open(original) }
        }
        return free
    }

    /// The session kept for this photo's version on screen (version 1 for a photo the panel is not on).
    func keptSession(for original: URL) -> EditSession? {
        sessions.session(for: original, version: original == self.original ? versionID : nil)
    }

    static func versionID(_ target: VersionTarget?) -> String? {
        target.flatMap { $0.id == VersionFile.mainID ? nil : $0.id }
    }

    // MARK: VC1c, versions

    /// Before the version strip changes this photo's version: what is on screen is saved and let go, as a step saves it.
    /// False while a conflict holds it (the panel shows the banner).
    func leaveVersion(of original: URL) async -> Bool {
        guard isOpen, self.original == original else { return true }
        session?.endGesture()
        return await step(from: original)
    }

    /// After the strip changed the version: the panel opens the photo's current one.
    func followVersion(of original: URL) async {
        guard isOpen, self.original == original else { return }
        session = nil
        await follow(original)
    }

    /// New Version's edit: the version on screen's as a save would write it now, saved first. With the panel not on this
    /// photo, a session is opened for it and let go again.
    func currentEdit(of original: URL) async throws -> VersionEdit {
        if isOpen, self.original == original, let session {
            session.endGesture()
            _ = await session.flush()
            return try await session.currentEdit()
        }
        return try await borrowing(original) { session, _ in try await session.currentEdit() }
    }

    /// Copy Settings from the filmstrip: any photo's snapshot, with the controls the sheet groups.
    func copySnapshot(of original: URL) async throws -> (EditClipboard, ControlCatalogue) {
        if isOpen, self.original == original, let session, let catalogue {
            return (try await session.copySnapshot(), catalogue)
        }
        return try await borrowing(original) { session, catalogue in (try await session.copySnapshot(), catalogue) }
    }

    private func borrowing<T>(_ original: URL, _ read: (EditSession, ControlCatalogue) async throws -> T) async throws -> T {
        let catalogue = try await context.catalogue()
        let target = await context.version?(original)
        let id = Self.versionID(target)
        guard let opened = try await sessions.open(original, catalogue: catalogue, environment: context.environment(catalogue),
                                                   engine: context.engine, version: target, confirmLightroom: context.confirmLightroom)
        else { throw RenderEngineError.other(EditWords.batchPasteDeclined) }
        do {
            let result = try await read(opened, catalogue)
            await sessions.leave(original, version: id)
            return result
        } catch {
            await sessions.leave(original, version: id)
            throw error
        }
    }

    /// The panel's picture applies: open and editing, whether or not there are edits yet, so the first edit does not
    /// change which picture (and so which look) is shown.
    var showsEdits: Bool { isOpen && session != nil }

    static func words(_ error: Error) -> String {
        switch error {
        case RenderEngineError.originalUnreachable: PreviewCache.offlineLine
        case let RenderEngineError.other(text): EditWords.cannotOpen(text)
        default: EditWords.cannotOpen(error.localizedDescription)
        }
    }
}

/// CRASH-UNDO: the editor on the standard undo path. While the editor is open it sits after its window's content view
/// (and its hosting controller) in the responder chain, so Edit › Undo and Redo (⌘Z, ⇧⌘Z: the system's items, unchanged) reach it after a
/// text field being edited and before the window's own undo manager: the field's typing first, then the editor's
/// steps, never an older step of the window's (a bulk edit, a rating). Validated when the menu or key asks, so its
/// titles and enabling are never stale. Sheets, save and open panels, alerts and other windows have chains of their
/// own and never meet it.
@MainActor
final class EditorUndoBridge: NSResponder, NSMenuItemValidation {
    weak var history: (any EditorHistory)?
    private weak var window: NSWindow?
    private var firstResponderWatch: NSKeyValueObservation?
    private var keyWatch: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { true }

    func install(in window: NSWindow) {
        if self.window !== window {
            remove()
            self.window = window
            firstResponderWatch = window.observe(\.firstResponder) { [weak self] window, _ in
                MainActor.assumeIsolated { self?.follow(window) }
            }
            keyWatch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                              queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated { if let window { self?.follow(window) } }
            }
        }
        follow(window)
    }

    func remove() {
        firstResponderWatch = nil
        if let keyWatch { NotificationCenter.default.removeObserver(keyWatch) }
        keyWatch = nil
        if let window {
            var link: NSResponder? = window.contentView
            while let current = link, current !== self, current !== window {
                if current.nextResponder === self { current.nextResponder = nextResponder; break }
                link = current.nextResponder
            }
            if window.firstResponder === self { window.makeFirstResponder(nil) }
        }
        nextResponder = nil
        window = nil
    }

    /// Run when the window's first responder changes and when it becomes key: back on the chain if SwiftUI or AppKit
    /// set the content view's next responder again, and never the window as its own first responder (its own Undo
    /// would reach the older steps), so the bridge takes that place; keys pass on to the window as before.
    private func follow(_ window: NSWindow) {
        if let content = window.contentView, !reached(from: content, in: window) { insert(after: content, in: window) }
        if window.firstResponder === window { window.makeFirstResponder(self) }
    }

    /// BUG-UNDO-KEY: just before the window, not straight after the content view. A SwiftUI window's content view has
    /// its hosting controller as next responder, and setting a view's next responder then sets the controller's
    /// instead (AppKit since 10.10), which looped back and left the bridge off the chain, so ⌘Z never reached it.
    private func insert(after content: NSView, in window: NSWindow) {
        var last: NSResponder = content
        while let next = last.nextResponder, next !== window { last = next }
        nextResponder = last.nextResponder
        last.nextResponder = self
    }

    private func reached(from start: NSResponder, in window: NSWindow) -> Bool {
        var link: NSResponder? = start
        while let current = link, current !== window {
            if current === self { return true }
            link = current.nextResponder
        }
        return false
    }

    /// The undo manager of the text field being edited. AppKit's field editor keeps the typing on a manager of its own
    /// that passes on to the window's once its typing runs out (canUndo, undo and the menu title all follow on), while
    /// its action names stay its own: a step is the field's only while it has a name (Typing, Paste, Cut and so on).
    private var field: UndoManager? {
        guard let window, let text = window.firstResponder as? NSText, let manager = text.undoManager,
              manager !== window.undoManager else { return nil }
        return manager
    }

    private var typingToUndo: UndoManager? {
        field.flatMap { $0.canUndo && !$0.undoActionName.isEmpty ? $0 : nil }
    }

    private var typingToRedo: UndoManager? {
        field.flatMap { $0.canRedo && !$0.redoActionName.isEmpty ? $0 : nil }
    }

    @objc func undo(_ sender: Any?) {
        if let typing = typingToUndo { typing.undo() } else { history?.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if let typing = typingToRedo { typing.redo() } else { history?.redo() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undo(_:)) {
            if let typing = typingToUndo { item.title = typing.undoMenuItemTitle; return true }
            item.title = EditWords.undo
            return history?.canUndo == true
        }
        if item.action == #selector(redo(_:)) {
            if let typing = typingToRedo { item.title = typing.redoMenuItemTitle; return true }
            item.title = EditWords.redo
            return history?.canRedo == true
        }
        return true
    }
}

@MainActor
protocol EditorHistory: AnyObject {
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    @discardableResult func undo() -> Bool
    @discardableResult func redo() -> Bool
}

extension EditSession: EditorHistory {}
