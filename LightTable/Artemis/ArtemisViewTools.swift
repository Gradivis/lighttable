//
//  ArtemisViewTools.swift
//  LightTable
//
//  TOOLS2, group 1, clip helpers for recording the landing page: open_view shows a photoshoot at
//  Import, Culling, the Editor or Finals (at one photo, in the grid, the editor or Decision mode), or a persona's Collages
//  or Galleries; set_presentation sizes the window, hides or shows the side panels (as Shift+Tab does) and switches Public
//  Mode on. Neither writes a record. Public Mode uncovers flagged photos when it goes off, so off (restore included)
//  always asks.
//

import AppKit

/// What open_view asked of a photoshoot's screen; the screen takes it once it has listed the photos (PhotoshootView).
struct ShootViewAsk: Equatable {
    enum Mode: String, CaseIterable { case grid, editor, decision }

    var id = UUID()
    let shoot: Photoshoot.ID
    let stage: StageDefinition.ID
    /// The photo, by its key on the stage's side; nil for the stage's own start.
    let key: String?
    let mode: Mode

    /// The Editor stage's own click: the first culled photo with no edit.
    var landsOnEdit: Bool { stage == "edit" && mode == .editor && key == nil }

    /// The filter that shows what was asked for: the stage's own with no photo named, else whichever lists the photo.
    func filter(rejected: Set<String>) -> OriginalsFilter {
        guard let key else { return mode == .decision ? .all : PhotoshootStages.stage(stage)?.view.filter ?? .all }
        return rejected.contains(key) ? .flagged : .all
    }
}

/// The window as set_presentation reads and changes it; a test gives its own.
@MainActor
protocol PresentationHost: AnyObject {
    /// The main window's frame; nil while it is closed.
    var frame: CGRect? { get }
    /// Why the window can't be sized now, or nil.
    var sizeRefusal: String? { get }
    func setFrame(_ frame: CGRect)
    /// The part of the window's screen a window may cover; nil while it is closed.
    var room: CGRect? { get }
    var panelsHidden: Bool { get set }
    var publicMode: Bool { get set }
}

@MainActor
final class AppPresentation: PresentationHost {
    private var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible } }

    var frame: CGRect? { window?.frame }
    var room: CGRect? { (window?.screen ?? NSScreen.main)?.visibleFrame }
    var sizeRefusal: String? {
        guard let window else { return "LightTable's main window is closed." }
        return window.styleMask.contains(.fullScreen) || DisplayFill.shared.isActive ? "The window fills the screen; leave full screen first." : nil
    }
    func setFrame(_ frame: CGRect) { window?.setFrame(frame, display: true) }
    var panelsHidden: Bool {
        get { SidePanels.shared.hidden }
        set { SidePanels.shared.hidden = newValue }
    }
    var publicMode: Bool {
        get { UISettings.shared.publicMode }
        set { UISettings.shared.publicMode = newValue }
    }
}

/// How the window was before the first set_presentation, for `restore`. In memory only.
struct PresentationSnapshot: Equatable {
    var frame: CGRect?
    var panelsHidden: Bool
    var publicMode: Bool

    static let smallest = CGSize(width: 960, height: 600)

    /// `size` with the window's top left corner where it is, moved only as far as it must to stay on the screen.
    static func resized(_ frame: CGRect, to size: CGSize, in room: CGRect) -> CGRect {
        var out = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        out.origin.x = max(room.minX, min(out.minX, room.maxX - size.width))
        out.origin.y = max(room.minY, min(out.minY, room.maxY - size.height))
        return out
    }
}

extension ArtemisTools {
    static let viewToolNames = ["open_view", "set_presentation"]
    /// open_view's views: a photoshoot's stages by what they are called on screen, then the persona's own pages.
    static let stageViews: [(name: String, stage: StageDefinition.ID)] = [("import", "ingest"), ("cull", "cull"), ("edit", "edit"), ("finals", "finals")]
    static let pageViews: [(name: String, screen: Screen)] = [("collages", .collages), ("galleries", .galleries)]

    var viewTools: [Tool] {
        [
            Tool(name: "open_view",
                 description: "Show a page of LightTable's window in one step: a photoshoot at import, cull, edit or finals, or a persona's collages or galleries. With photo, the photoshoot opens at that photo: mode grid (highlighted and scrolled to), editor (large, with the editing panel; a final has no editor and opens large) or decision (Decision mode, cull only). Without photo, mode grid shows the page, editor opens the first culled photo with no edit yet (edit only) and decision starts where Decision mode was left. mode left out: editor for edit without a photo, else grid. For recording clips. Writes no mark, edit or record itself; opening a photoshoot does only what opening it by hand does. The page appears a moment after the answer; get_navigation_state says which screen is up. Refused while a sheet or alert is open.",
                 inputSchema: ["type": "object", "properties": [
                    "view": ["type": "string", "enum": .array((Self.stageViews.map(\.name) + Self.pageViews.map(\.name)).map(JSON.string))],
                    "photoshoot": ["type": "string", "description": "For import, cull, edit and finals: the photoshoot's id from list_photoshoots, or its exact name. An example photoshoot is allowed."],
                    "photo": ["type": "string", "description": "A photo by its path in the RAW Workbench (or Finals) folder, its file name, or its name without extension."],
                    "mode": ["type": "string", "enum": .array(ShootViewAsk.Mode.allCases.map { .string($0.rawValue) })],
                    "persona": ["type": "string", "description": "For collages and galleries: a persona id or \"unassigned\"; the one on screen when left out."]],
                    "required": ["view"], "additionalProperties": false]) { [self] a in .ok(try openView(a)) },
            Tool(name: "set_presentation",
                 description: "Set how LightTable's window looks for a recording: width and height (points, at least \(Int(PresentationSnapshot.smallest.width)) by \(Int(PresentationSnapshot.smallest.height)); it stays on its screen), side_panels (false hides them as Shift+Tab does: the photoshoot's info column and the editor's sidebars) and public_mode (true blurs every photo with a content flag, on this screen only). restore true puts back the size, place, panels and Public Mode from before the first change; say it on its own. Turning Public Mode off, by public_mode false or restore, needs confirmation: it waits for the user's Do It while the rest is done at once. Changes no photo or record. Answers how the window is now.",
                 inputSchema: ["type": "object", "properties": [
                    "width": ["type": "integer", "minimum": .number(PresentationSnapshot.smallest.width), "maximum": 10000],
                    "height": ["type": "integer", "minimum": .number(PresentationSnapshot.smallest.height), "maximum": 10000],
                    "side_panels": ["type": "boolean"], "public_mode": ["type": "boolean"], "restore": ["type": "boolean"]],
                    "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try setPresentation(a) },
        ]
    }

    // MARK: open_view

    private func openView(_ a: [String: JSON]) throws -> JSON {
        try only(a, ["view", "photoshoot", "photo", "mode", "persona"])
        guard !underSheet() else { throw ToolError("A sheet or alert is open in LightTable; nothing moves until the user closes it.") }
        let view = try optionalString(a, "view") ?? ""
        let modeText = try optionalString(a, "mode")
        guard let mode = ShootViewAsk.Mode(rawValue: modeText ?? ShootViewAsk.Mode.grid.rawValue) else { throw ToolError("mode must be grid, editor or decision.") }
        if let page = Self.pageViews.first(where: { $0.name == view }) {
            guard a["photoshoot"] == nil, a["photo"] == nil, modeText == nil else { throw ToolError("photoshoot, photo and mode go with import, cull, edit or finals.") }
            guard let persona = try optionalString(a, "persona") else {
                guard navigator.canGoHome else { throw ToolError("No persona is chosen in the window; say persona.") }
                navigator.go(page.screen)
                return navigationState()
            }
            navigator.go(page.screen, scope: try scope(persona))
            return navigationState()
        }
        guard let stage = Self.stageViews.first(where: { $0.name == view }).flatMap({ PhotoshootStages.stage($0.stage) }) else {
            throw ToolError("view must be one of \((Self.stageViews.map(\.name) + Self.pageViews.map(\.name)).joined(separator: ", ")).")
        }
        guard a["persona"] == nil else { throw ToolError("persona goes with collages or galleries; a photoshoot has its own.") }
        let shoot = try viewedPhotoshoot(a)
        let key = try optionalString(a, "photo").map { try sideKeys([$0], stage.view.side, of: shoot)[0] }
        let chosen = modeText == nil && stage.id == "edit" && key == nil ? .editor : mode
        if chosen == .decision {
            guard stage.id == "cull" else { throw ToolError("Decision mode opens from cull.") }
            guard !shoot.isDemo else { throw ToolError("Decision mode is not for an example photoshoot.") }
            if let key, library.currentPicks(of: shoot)?.flagged[key] != nil { throw ToolError("\(key) is Rejected, and Decision mode leaves Rejected originals out.") }
        }
        guard chosen != .editor || key != nil || stage.id == "edit" else { throw ToolError("Say which photo to open in the editor.") }
        library.viewAsk = ShootViewAsk(shoot: shoot.id, stage: stage.id, key: key, mode: chosen)
        navigator.go(.photoshoot(shoot.id), scope: library.scope(of: shoot))
        var out = navigationState().objectValue ?? [:]
        out["view"] = .string(view)
        out["photo"] = key.map(JSON.string) ?? .null
        out["mode"] = .string(chosen.rawValue)
        return .object(out)
    }

    /// As `photoshootByIDOrName`, with the examples too: showing one is what they are for.
    private func viewedPhotoshoot(_ a: [String: JSON]) throws -> Photoshoot {
        if let text = try optionalString(a, "photoshoot"),
           let demo = library.allPhotoshoots.first(where: { $0.isDemo && (Self.id(of: $0) == text || $0.record.name == text) }) { return demo }
        return try photoshootByIDOrName(a)
    }

    /// Photos on one side of a photoshoot by key, file name or stem (any case), each found once, as their keys.
    func sideKeys(_ names: [String], _ side: PhotoshootSide, of shoot: Photoshoot) throws -> [String] {
        let what = side == .originals ? "original" : "final"
        let place = side == .originals ? "RAW Workbench folder" : "Finals folder"
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        let listing = side.listing(of: shoot.record)
        switch listing {
        case .files, .empty: break
        case .notRecorded, .unreachable: throw ToolError("\(shoot.record.name) has no \(place) that can be reached now.")
        }
        let files = listing.files.map { (key: Originals.key($0, in: folder), name: $0.lastPathComponent.lowercased(), stem: $0.deletingPathExtension().lastPathComponent.lowercased()) }
        let keys = Set(files.map(\.key))
        let byName = Dictionary(grouping: files, by: \.name), byStem = Dictionary(grouping: files, by: \.stem)
        var out: [String] = []
        for asked in names {
            let text = asked.trimmingCharacters(in: .whitespacesAndNewlines)
            if keys.contains(text) { out.append(text); continue }
            let found = byName[text.lowercased()] ?? byStem[text.lowercased()] ?? []
            guard found.count == 1 else {
                throw ToolError(found.isEmpty ? "No \(what) \u{201C}\(text)\u{201D} in \(shoot.record.name)'s \(place)."
                                              : "\u{201C}\(text)\u{201D} names more than one \(what) (\(found.map(\.key).joined(separator: ", "))); give its path.")
            }
            out.append(found[0].key)
        }
        return out
    }

    // MARK: set_presentation

    private func setPresentation(_ a: [String: JSON]) throws -> ToolResult {
        try only(a, ["width", "height", "side_panels", "public_mode", "restore"])
        if restoreWaits, !presentation.publicMode { (presentationBefore, restoreWaits) = (nil, false) }
        let width = try optionalInt(a, "width", in: Int(PresentationSnapshot.smallest.width)...10000)
        let height = try optionalInt(a, "height", in: Int(PresentationSnapshot.smallest.height)...10000)
        let panels = try boolean(a, "side_panels"), publicMode = try boolean(a, "public_mode")
        let now = PresentationSnapshot(frame: presentation.frame, panelsHidden: presentation.panelsHidden, publicMode: presentation.publicMode)
        var next = now
        let restoring = try boolean(a, "restore") == true
        if restoring {
            guard width == nil, height == nil, panels == nil, publicMode == nil else { throw ToolError("restore goes on its own.") }
            guard let before = presentationBefore else { throw ToolError("Nothing to restore: set_presentation has changed nothing since LightTable started, or it was restored already.") }
            next = before
            if before.frame == nil { next.frame = now.frame }
        } else {
            guard width != nil || height != nil || panels != nil || publicMode != nil else { throw ToolError("Say what to change: width, height, side_panels, public_mode or restore.") }
            if let panels { next.panelsHidden = !panels }
            if let publicMode { next.publicMode = publicMode }
            if width != nil || height != nil, let frame = now.frame, let room = presentation.room {
                let size = CGSize(width: width.map(CGFloat.init) ?? frame.width, height: height.map(CGFloat.init) ?? frame.height)
                guard size.width <= room.width, size.height <= room.height else {
                    throw ToolError("That is larger than the screen has room for (\(Int(room.width)) by \(Int(room.height)) points). Nothing was changed.")
                }
                next.frame = PresentationSnapshot.resized(frame, to: size, in: room)
            }
        }
        if width != nil || height != nil || next.frame != now.frame, let refusal = presentation.sizeRefusal { throw ToolError(refusal + " Nothing was changed.") }

        // Asked first, so a question that can't be asked now (Don't a moment ago) changes nothing else either.
        let uncovers = now.publicMode && !next.publicMode
        let answer = uncovers ? try ask(Self.publicModeOffQuestion, .turnOffPublicMode, then: "Anything else asked for is done already.") : nil
        if let frame = next.frame, frame != now.frame { presentation.setFrame(frame) }
        if next.panelsHidden != now.panelsHidden { presentation.panelsHidden = next.panelsHidden }
        if next.publicMode, !now.publicMode { presentation.publicMode = true }
        restoreWaits = restoring && uncovers
        presentationBefore = restoring && !uncovers ? nil : presentationBefore ?? now
        return answer ?? .ok(presentationState())
    }

    private func presentationState() -> JSON {
        ["width": presentation.frame.map { .number(Double($0.width)) } ?? .null, "height": presentation.frame.map { .number(Double($0.height)) } ?? .null,
         "side_panels": .bool(!presentation.panelsHidden), "public_mode": .bool(presentation.publicMode), "can_restore": .bool(presentationBefore != nil)]
    }

    static let publicModeOffQuestion = ArtemisAsk(title: "Turn Public Mode off?", facts: [.init("On screen", "photos with a content flag are shown clearly again")],
                                                  footer: "Only what this screen shows changes. No photo, flag or gallery is touched.")
}
