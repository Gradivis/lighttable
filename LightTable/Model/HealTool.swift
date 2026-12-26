//
//  HealTool.swift
//  LightTable
//
//  Heal tool slice: the testable part of the heal tool in the originals loupe. The picture is
//  the engine's crop-off render, the same one the crop tool draws over: the whole oriented photo, unturned, flips kept. That
//  is the spots' own frame up to the flips ("The coordinate frame"), so a pointer maps to a
//  spot position by undoing the flips and dividing by the picture's size; nothing about the crop or the straighten enters.
//  Every change is an engine spot command through `EditSession.perform` (one undo step), a drag one command gesture.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation

/// The modes the tool offers. Fill (content-aware, CPU only, slow on a full raw) is not offered: a later option.
enum HealMode: String, CaseIterable, Sendable {
    case heal, clone, remove

    init?(_ mode: HealSpot.Mode) { self.init(rawValue: mode.rawValue) }

    var words: String {
        switch self {
        case .heal: EditWords.healModeHeal
        case .clone: EditWords.healModeClone
        case .remove: EditWords.healModeRemove
        }
    }

    var help: String {
        switch self {
        case .heal: EditWords.healModeHealHelp
        case .clone: EditWords.healModeCloneHelp
        case .remove: EditWords.healModeRemoveHelp
        }
    }
}

/// What a pointer takes hold of: a spot's target circle, or the selected spot's source circle.
enum HealHit: Equatable {
    case target(Int)
    case source(Int)
}

/// Where the spots are on screen, and what a pointer position means for them.
struct HealFrame: Equatable {
    /// A circle is grabbed from at least this far from its centre, however small it is drawn.
    static let minReach: CGFloat = 8

    /// How the picture is drawn, in the oriented photo's pixels (`picture`): the crop-off picture is the whole frame, no
    /// turn, the document's flips; the cropped one (HEAL-UX Q5) the document's crop, straighten and flips too.
    private let display: EditGeometry
    /// The oriented photo's size, in the picture's pixels (for a cropped picture, what its crop is a part of).
    let picture: CGSize
    /// Where the picture is drawn, in the overlay's space.
    let image: CGRect

    /// nil when the document is not a settings object or the picture has no size.
    init?(document: String, picture: CGSize, in image: CGRect) {
        self.init(framing: EditGeometry(settings: document, source: picture), picture: picture, in: image)
    }

    /// The crop-off picture (the whole oriented photo, `picture` its size), from a framing already read
    /// (`EditSession.framing(source:)`, parsed once per document).
    init?(framing: EditGeometry?, picture: CGSize, in image: CGRect) {
        guard picture.width > 0, picture.height > 0, image.width > 0, image.height > 0, let real = framing else { return nil }
        display = EditGeometry(source: picture, flipH: real.flipH, flipV: real.flipV)
        self.picture = picture
        self.image = image
    }

    /// HEAL-UX Q5 (the heal view shows his crop): the loupe's own picture, the crop of `cropped`
    /// pixels, cut from the oriented photo turned by the straighten. The oriented size follows from the crop's share of it,
    /// so the spots' frame needs nothing the picture does not already hold.
    init?(framing: EditGeometry?, cropped: CGSize, in image: CGRect) {
        guard cropped.width > 0, cropped.height > 0, image.width > 0, image.height > 0, let real = framing,
              real.crop.width > 0, real.crop.height > 0 else { return nil }
        let oriented = CGSize(width: cropped.width / real.crop.width, height: cropped.height / real.crop.height)
        display = EditGeometry(source: oriented, crop: real.crop, angle: real.angle, flipH: real.flipH, flipV: real.flipV)
        picture = oriented
        self.image = image
    }

    /// A spot position (normalised to the oriented photo) on screen.
    func screen(fromSpot point: CGPoint) -> CGPoint {
        let turned = display.straightened(fromOriented: CGPoint(x: point.x * picture.width, y: point.y * picture.height))
        let out = display.output(fromStraightened: turned, size: image.size)
        return CGPoint(x: image.minX + out.x, y: image.minY + out.y)
    }

    /// A screen position as a spot position, normalised to the oriented photo (not clamped to 0...1).
    func spot(fromScreen point: CGPoint) -> CGPoint {
        let turned = display.straightened(fromOutput: CGPoint(x: point.x - image.minX, y: point.y - image.minY), size: image.size)
        let pixels = display.oriented(fromStraightened: turned)
        return CGPoint(x: pixels.x / picture.width, y: pixels.y / picture.height)
    }

    /// A spot's radius on screen: `size` is a fraction of the oriented photo's long edge.
    func radius(of size: Double) -> CGFloat {
        CGFloat(size) * max(picture.width, picture.height) * image.width / (display.crop.width * picture.width)
    }

    /// The pointer's ring for a spot of `size` and `feather`: its edge (never under 3 points) and where the feather
    /// starts, the engine's inner radius `r * (1 - 0.8 * feather / 100)`.
    func ring(size: Double, feather: Double) -> (outer: CGFloat, inner: CGFloat) {
        let outer = max(radius(of: size), 3)
        return (outer, outer * (1 - 0.8 * CGFloat(min(max(feather, 0), 100)) / 100))
    }

    static func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }

    /// What a mouse-down at `point` takes hold of: the selected spot's target, then its source circle, then the nearest of
    /// the other spots' targets (the later one on a tie, it is drawn on top).
    func hit(spots: [HealSpot?], selected: Int?, at point: CGPoint) -> HealHit? {
        func reach(_ spot: HealSpot) -> CGFloat { max(radius(of: spot.size), Self.minReach) }
        func distance(_ spot: CGPoint) -> CGFloat {
            let at = screen(fromSpot: spot)
            return hypot(at.x - point.x, at.y - point.y)
        }
        if let selected, spots.indices.contains(selected), let spot = spots[selected] {
            if let centre = spot.centre, distance(centre) <= reach(spot) { return .target(selected) }
            if let source = spot.source, distance(source) <= reach(spot) { return .source(selected) }
        }
        var best: (index: Int, distance: CGFloat)?
        for (index, spot) in spots.enumerated() where index != selected {
            guard let spot, let centre = spot.centre else { continue }
            let d = distance(centre)
            if d <= reach(spot), best == nil || d <= best!.distance { best = (index, d) }
        }
        return best.map { .target($0.index) }
    }

    /// S2: the neural stroke a press at `point` lands on: within its brush radius of its path, the nearest (the later one
    /// on a tie, it is drawn on top). Asked only when no spot was hit.
    func hitStroke(_ strokes: [NeuralStroke], at point: CGPoint) -> String? {
        var best: (id: String, distance: CGFloat)?
        for stroke in strokes {
            let path = stroke.points.compactMap { $0.count == 2 ? screen(fromSpot: CGPoint(x: $0[0], y: $0[1])) : nil }
            guard let d = Self.distance(from: point, to: path), d <= max(radius(of: stroke.size), Self.minReach) else { continue }
            if best == nil || d <= best!.distance { best = (stroke.id, d) }
        }
        return best?.id
    }

    /// How far `p` is from the polyline `path` (a single point is its own path); nil for no points.
    static func distance(from p: CGPoint, to path: [CGPoint]) -> CGFloat? {
        guard let first = path.first else { return nil }
        var best = hypot(p.x - first.x, p.y - first.y)
        for (a, b) in zip(path, path.dropFirst()) {
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1)
            best = min(best, hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)))
        }
        return best
    }
}

/// S2: what the right-click menu's Delete acts on: a spot, or a neural stroke by its id.
enum HealTarget: Equatable {
    case spot(Int)
    case stroke(String)
}

/// S2: how Remove All Healing looks. Never the accent colour: a quiet button with light text and a faint fill when it can
/// be pressed; dim text and no fill when it can't, so the two are told apart.
enum HealRemoveAllLook: Equatable {
    case quiet
    case unavailable

    static func of(enabled: Bool) -> HealRemoveAllLook { enabled ? .quiet : .unavailable }
    var usesAccent: Bool { false }
    var textOpacity: Double { self == .quiet ? 0.85 : 0.3 }
    var fillOpacity: Double { self == .quiet ? 0.12 : 0 }
}

/// What the heal tool shows for this photo: its tools, or why not.
enum HealToolState: Equatable {
    /// The engine holds no document here (the CLI path): no spot commands exist.
    case unavailable
    case ready

    @MainActor
    static func of(_ session: EditSession) -> HealToolState { session.document == nil ? .unavailable : .ready }

    var message: String? { self == .unavailable ? EditWords.healUnavailable : nil }
}

/// One drag of a heal control (a spot, a source, a slider): a command gesture, so one undo step, or none when cancelled.
/// Only the newest pending piece of work waits behind the one in flight. The gesture is ALWAYS ended (an open one blocks the
/// idle save): by `end` (mouse-up, tool close, loss of focus) once the work sent has returned, or dropped by `cancel` (Esc).
@MainActor
final class HealGestureDriver {
    typealias Work = (EditSession.CommandGesture) async throws -> Void

    private struct Queued {
        var work: Work?
        var endRequested = false
    }

    private let session: EditSession
    private var gesture: EditSession.CommandGesture?
    private var pending: Work?
    private var ending = false
    private var pump: Task<Void, Never>?
    private var generation = 0
    private var queued: Queued?
    private var startQueued = false

    /// Called when a piece of work throws (the drag then ends with what it has).
    var onFailure: (() -> Void)?

    /// A change made outside any drag (a queued brush change) is on its way: a drag that begins now waits for its answer,
    /// so the drag starts from the spots as that change left them and never overwrites it.
    var held = false {
        didSet { if !held { startFromQueue() } }
    }

    /// Asked when a queued drag is about to start: false drops it (the spots changed under it, its index may be another spot).
    var mayStart: () -> Bool = { true }

    /// The loupe draws drafts while a drag of this driver moves (`beginCommandGesture(drafts:)`).
    private let drafts: Bool

    init(session: EditSession, drafts: Bool = false) {
        self.session = session
        self.drafts = drafts
    }

    var isActive: Bool { gesture != nil || startQueued }

    /// The drag has let go and its last answer is still on its way: new work cannot join it.
    var isEnding: Bool { gesture != nil && (ending || startQueued) }

    /// A drag begins. One still sending its last answer drains first, and a held one waits, so the session never closes
    /// its gesture early and no answer overwrites another.
    func begin() {
        if gesture != nil || held {
            startQueued = true
            queued = Queued()
            endNow()
            return
        }
        start()
    }

    private func start() {
        generation &+= 1
        pump = nil
        pending = nil
        ending = false
        gesture = session.beginCommandGesture(drafts: drafts)
    }

    func push(_ work: @escaping Work) {
        if startQueued {
            queued?.work = work
            return
        }
        guard gesture != nil, !ending else { return }
        pending = work
        startPump()
    }

    func end() {
        if startQueued {
            queued?.endRequested = true
            return
        }
        endNow()
    }

    private func endNow() {
        guard gesture != nil else { return }
        ending = true
        if pump == nil { finish() }
    }

    /// Esc: the state before the drag comes back at once, no undo step, any answer still on its way is dropped.
    func cancel() {
        if startQueued {
            startQueued = false
            queued = nil
            return
        }
        guard let open = gesture else { return }
        generation &+= 1
        pump = nil
        pending = nil
        ending = false
        gesture = nil
        session.cancelCommandGesture(open)
    }

    /// Returns once nothing is in flight (for tests, and a caller that must not go on before the end).
    func settled() async {
        while let running = pump { await running.value; if pump == running { pump = nil } }
    }

    private func startPump() {
        guard pump == nil, let open = gesture else { return }
        let mine = generation
        pump = Task { [weak self] in
            guard let self else { return }
            while mine == self.generation, let work = self.pending {
                self.pending = nil
                do { try await work(open) } catch {
                    if mine == self.generation {
                        self.onFailure?()
                        self.pump = nil
                        self.finish()
                    }
                    return
                }
            }
            guard mine == self.generation else { return }
            self.pump = nil
            if self.ending { self.finish() }
        }
    }

    private func finish() {
        guard let open = gesture else { return }
        gesture = nil
        pending = nil
        ending = false
        session.endCommandGesture(open)
        startFromQueue()
    }

    private func startFromQueue() {
        guard startQueued, gesture == nil, !held, let next = queued else { return }
        startQueued = false
        queued = nil
        guard mayStart() else { return }
        start()
        if let work = next.work { push(work) }
        if next.endRequested { end() }
    }
}

/// The heal tool of one loupe: whether it was asked for, the spot selected, the brush (mode, size, feather, opacity), and
/// everything a pointer or a control does to the spots.
@MainActor
@Observable
final class HealToolModel {
    /// The most spots one photo gets in the tool (the engine has no cap of its own; ruled 2026-11-27).
    static let maxSpots = 64
    /// A mouse-down that moves less than this (points) and takes hold of nothing is a click: it adds a spot.
    static let clickSlop: CGFloat = 4
    /// The engine's own clamp for a spot's size (a fraction of the long edge).
    static let sizeRange: ClosedRange<Double> = 0.001...0.25
    /// HEAL-SIZE (the user, alpha 177: "no fine tuning at smaller sizes"): the slider moves the size by equal ratios, so a
    /// point of track is the same step (about 10%) at every size, not 26 px of a 6000 px photo.
    static let sizeScale = BrushSize.scale

    static func sizeText(_ size: Double) -> String { BrushSize.text(size) }

    /// HEAL-UX-d, the decision (2026-12-10, "so I can test it, we might revert"): false is the ruling. The brush
    /// (mode, size, feather, opacity) is for the NEXT spot only: a new spot is not left selected, selecting a spot does
    /// not take its settings into the brush, and a brush change never edits the selected spot. true is the tool as it was
    /// before (the selected spot follows the brush); this one switch is the whole difference.
    var brushEditsSelection = false

    private(set) var wanted = false
    private(set) var selected: Int?
    /// A plain line for the last thing that was refused or failed; cleared by the next thing that worked, and when the spots
    /// change some other way (an undo, a redo).
    private(set) var notice: String?
    private(set) var mode = HealMode.heal
    /// The mode the picker shows: the selected spot's, which is none for a Fill spot (not offered here).
    private(set) var shownMode: HealMode? = .heal
    private(set) var size = 0.02
    private(set) var feather = 50.0
    private(set) var opacity = 100.0
    /// The engine the next brush stroke uses: the one the last stroke used, kept in preferences.json.
    private(set) var brushEngine: BrushEngine
    /// Neural slice 3c: the fill service, the app's one warm filler; a test gives its own with a fake filler.
    @ObservationIgnored var neuralService: NeuralFillService = .shared
    /// Neural slice 3c: whether the neural brush is switched on (a test feature until 3f; a test gives its own answer).
    @ObservationIgnored var neuralEnabled: () -> Bool = { NeuralBrushSwitch.on(in: .shared) }
    private let preferences: PreferencesStore

    init(preferences: PreferencesStore = .shared) {
        self.preferences = preferences
        brushEngine = BrushEngine.lastUsed(in: preferences)
    }

    private struct Drag {
        enum Kind { case target(Int), source(Int), add, stroke }
        var kind: Kind
        var start: CGPoint
        /// Where the spot (or its source) is, less where the pointer took hold, in spot units: no jump on the first move.
        var grab: CGSize
        var moved = false
        /// HEAL-UX Q3: a press on empty picture that moved became a brushed stroke (once per press, so after an Esc the
        /// rest of the press paints nothing).
        var painted = false
    }

    /// Observed only through `isDragging`, which changes at the press and the release, never on each move.
    @ObservationIgnored private var drag: Drag? {
        didSet { if isDragging != (drag != nil) { isDragging = drag != nil } }
    }
    @ObservationIgnored private var driver: HealGestureDriver?
    @ObservationIgnored private var driverSession: EditSession?
    /// The spots as the tool last knew them: its own commands update it, so a different list (an undo or redo moved the
    /// indices under the selection) is told apart from the tool's own changes.
    @ObservationIgnored private var knownSpots: [HealSpot?] = []
    /// One-off brush changes wait here in order, so each is its own step and the last value wins.
    private struct Update {
        var index: Int
        /// Which selection it was made on: a different one (an undo, another spot clicked) drops it.
        var epoch: Int
        var fields: [String: Any]
    }

    @ObservationIgnored private var updates: [Update] = []
    @ObservationIgnored private var selectionEpoch = 0
    /// Remove all is running: the pointer, Delete, Next source and the brush wait until it is done.
    private(set) var removingAll = false

    private func choose(_ index: Int?) {
        if selected != index { selectionEpoch &+= 1 }
        selected = index
        selectedStroke = nil
    }

    /// S2: the neural stroke selected (by id), never at the same time as a spot.
    private(set) var selectedStroke: String?

    /// The selected stroke if it is still on the photo.
    func strokeSelection(in session: EditSession) -> String? {
        guard let selectedStroke, session.neuralStrokes.contains(where: { $0.id == selectedStroke }) else { return nil }
        return selectedStroke
    }

    /// Selects a neural stroke (a spot selected goes); one that is not on the photo selects nothing.
    func selectStroke(_ id: String?, in session: EditSession) {
        select(nil, in: session)
        guard let id, session.neuralStrokes.contains(where: { $0.id == id }) else { return }
        selectedStroke = id
    }

    /// What the right-click menu at `point` acts on: a spot (or the selected spot's source) first, then a neural stroke.
    func target(at point: CGPoint, frame: HealFrame, in session: EditSession) -> HealTarget? {
        guard frame.image.contains(point) else { return nil }
        switch frame.hit(spots: session.spots, selected: selection(in: session), at: point) {
        case .target(let index)?, .source(let index)?: return .spot(index)
        case nil: return frame.hitStroke(session.neuralStrokes, at: point).map(HealTarget.stroke)
        }
    }

    /// The right-click menu's Delete: selects `target`, then the same path as the Delete key.
    @discardableResult
    func delete(_ target: HealTarget, in session: EditSession) async -> Bool {
        guard !removingAll else { return false }
        switch target {
        case let .spot(index): select(index, in: session)
        case let .stroke(id): selectStroke(id, in: session)
        }
        return await deleteSelected(in: session)
    }
    @ObservationIgnored private var updater: Task<Void, Never>?
    /// A queued brush change has been sent and its answer is not back: a drag or Remove all that starts now waits for it.
    @ObservationIgnored private(set) var updateInFlight = false {
        didSet { driver?.held = updateInFlight }
    }
    /// Test seam: runs before each delete of Remove all (it may throw, as an engine failure would).
    @ObservationIgnored var beforeEachRemoval: ((Int) async throws -> Void)?

    /// A pointer is down on the picture. The loupe holds its crop-off picture still meanwhile (as for a crop drag): a new
    /// picture landing mid-drag replaced the overlay, which ended the drag a few points in (B6).
    private(set) var isDragging = false

    func open() {
        wanted = true
        warmNeural()
    }

    /// HEAL-UX-f: with the neural brush chosen, its model gets ready while the person looks for the first blemish.
    private func warmNeural() {
        if brushEngine == .neural, neuralEnabled() { neuralService.warm() }
    }

    /// The tool closes: a drag still going ends where it is (as one step).
    func close() {
        wanted = false
        choose(nil)
        shownMode = mode
        notice = nil
        cancelStroke()
        cancelNeuralFill()
        neuralService.forgetPicture()
        drag = nil
        driver?.end()
    }

    /// The window or the app lost focus: a drag still going ends where it is.
    func focusLost() {
        cancelStroke()
        if case .add? = drag?.kind { EditFlowLog.log.notice("heal click dropped: the heal view went away before the release") }
        drag = nil
        driver?.end()
    }

    /// Esc: a drag going is cancelled; else an open tool closes. False when there was nothing for Esc to do here.
    func escape() -> Bool {
        if cancelStroke() { return true }
        if let open = drag {
            drag = nil
            // Only a spot or a source drag has a gesture of its own to cancel; a press on nothing must not reach back and
            // cancel the previous drag, which is still sending its last answer.
            switch open.kind {
            case .target, .source:
                driver?.cancel()
                // The spots are back as they were when the drag began: still the ones the selection was made on.
                if let driverSession { adopt(driverSession) }
            case .add, .stroke: break
            }
            return true
        }
        guard wanted else { return false }
        // HEAL-UX-d: a selected spot or stroke is let go first; the next Esc closes the tool.
        if !brushEditsSelection, selected != nil || selectedStroke != nil {
            choose(nil)
            shownMode = mode
            return true
        }
        close()
        return true
    }

    /// Returns once nothing is in flight: the drag's last answer and every queued brush change.
    func settled() async {
        while true {
            await driver?.settled()
            guard let running = updater else { return }
            await running.value
        }
    }

    /// The selected spot if it is still the one that was selected: an undo or redo that changed the spots clears it.
    func selection(in session: EditSession) -> Int? {
        guard let selected, session.spots == knownSpots, session.spots.indices.contains(selected),
              session.spots[selected] != nil else { return nil }
        return selected
    }

    /// The spots changed some way other than the tool's own commands (an undo, a redo): the selection and the line go.
    /// Not while Remove all runs: its own deletes would clear the selection and its line (it settles up at its end).
    func reconcile(in session: EditSession) {
        guard !removingAll, session.spots != knownSpots else { return }
        knownSpots = session.spots
        choose(nil)
        shownMode = mode
        notice = nil
    }

    private func adopt(_ session: EditSession) { knownSpots = session.spots }

    func capReached(_ session: EditSession) -> Bool { session.spots.count >= Self.maxSpots }

    /// The line for the cap or the last refusal: shown in a fixed place, so nothing moves when it comes. The cap's line comes
    /// from the count, so an undo takes it away; a refusal's line goes when the spots change under it.
    func message(for session: EditSession) -> String? {
        if isFilling { return EditWords.neuralFilling }
        if capReached(session) { return EditWords.healCap }
        return session.spots == knownSpots ? notice : nil
    }

    private func driver(for session: EditSession) -> HealGestureDriver {
        if let driver, driverSession === session { return driver }
        driver?.end()
        let made = HealGestureDriver(session: session)
        made.onFailure = { [weak self] in self?.notice = EditWords.healCouldNot }
        made.held = updateInFlight
        made.mayStart = { [weak self] in self?.knownSpots == session.spots }
        (driver, driverSession) = (made, session)
        return made
    }

    static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Selecting

    /// Selects a spot and takes its settings as the brush, so the controls show it.
    func select(_ index: Int?, in session: EditSession) {
        // Another selection, or the same index over changed spots, is a new one for anything queued.
        if knownSpots != session.spots { selectionEpoch &+= 1 }
        // The same spot again while a brush change for it is queued or on its way: the brush already holds the new values.
        let keepBrush = index == selected && knownSpots == session.spots && updater != nil
        knownSpots = session.spots
        guard let index, session.spots.indices.contains(index), let spot = session.spots[index] else {
            choose(nil)
            shownMode = mode
            return
        }
        choose(index)
        guard !keepBrush, brushEditsSelection else { return }
        if let own = HealMode(spot.mode) { mode = own }
        shownMode = HealMode(spot.mode)
        size = spot.size
        feather = spot.feather
        opacity = spot.opacity
    }

    // MARK: Pointer

    /// Mouse-down: a spot (or the selected spot's source) is taken hold of and selected; empty picture waits for the mouse-up.
    func pointerDown(at point: CGPoint, frame: HealFrame, in session: EditSession) {
        guard !removingAll, frame.image.contains(point) else {
            let reason = removingAll ? "Remove All is running" : "outside the picture"
            EditFlowLog.log.notice("heal press ignored: \(reason, privacy: .public)")
            return
        }
        if drag != nil { focusLost() }
        reconcile(in: session)
        let spots = session.spots
        let spot = frame.spot(fromScreen: point)
        func grab(_ target: CGPoint) -> CGSize { CGSize(width: target.x - spot.x, height: target.y - spot.y) }
        switch frame.hit(spots: spots, selected: selection(in: session), at: point) {
        case let .target(index)?:
            select(index, in: session)
            guard let centre = spots[index]?.centre else { return }
            drag = Drag(kind: .target(index), start: point, grab: grab(centre))
            driver(for: session).begin()
        case let .source(index)?:
            guard let source = spots[index]?.source else { return }
            drag = Drag(kind: .source(index), start: point, grab: grab(source))
            driver(for: session).begin()
        case nil:
            // S2: a press on a neural stroke selects it (and adds no spot); a press on nothing adds a spot at the mouse-up.
            if let id = frame.hitStroke(session.neuralStrokes, at: point) {
                selectStroke(id, in: session)
                drag = Drag(kind: .stroke, start: point, grab: .zero)
            } else {
                drag = Drag(kind: .add, start: point, grab: .zero)
            }
        }
    }

    func pointerMoved(to point: CGPoint, frame: HealFrame, in session: EditSession) {
        guard var open = drag else { return }
        if !open.moved, hypot(point.x - open.start.x, point.y - open.start.y) > Self.clickSlop { open.moved = true }
        drag = open
        guard open.moved else { return }
        let spot = frame.spot(fromScreen: point)
        let to = HealFrame.clamped(CGPoint(x: spot.x + open.grab.width, y: spot.y + open.grab.height))
        switch open.kind {
        case let .target(index):
            driver(for: session).push { gesture in
                if try await session.moveSpot(index, to: to, in: gesture) { self.adopt(session) }
            }
        case let .source(index):
            driver(for: session).push { gesture in
                guard session.spots.indices.contains(index), let centre = session.spots[index]?.centre else { return }
                let params = Self.json(["index": index, "source": [to.x - centre.x, to.y - centre.y]])
                if try await session.perform("spot.update", params: params, in: gesture) { self.adopt(session) }
            }
        case .add:
            // the decision (Q3, 2026-12-10): a drag on empty picture paints a brushed spot; a click places one.
            if !open.painted {
                open.painted = true
                drag = open
                var capture = BrushStrokeCapture(size: size, picture: frame.picture)
                capture.add(HealFrame.clamped(frame.spot(fromScreen: open.start)))
                stroke = capture
            }
            stroke?.add(HealFrame.clamped(frame.spot(fromScreen: point)))
        case .stroke:
            break
        }
    }

    /// Mouse-up: a drag ends where it is; a click on nothing adds a spot (the task returned, for a caller that must wait).
    @discardableResult
    func pointerUp(frame: HealFrame, in session: EditSession) -> Task<Void, Never>? {
        guard let open = drag else { return nil }
        drag = nil
        switch open.kind {
        case .target, .source:
            driver?.end()
            return nil
        case .stroke:
            return nil
        case .add:
            if open.painted {
                guard stroke != nil else { return nil }
                let engine = brushEngine
                return Task { _ = await finishStroke(engine: engine, in: session) }
            }
            guard !open.moved else { return nil }
            let at = HealFrame.clamped(frame.spot(fromScreen: open.start))
            return Task { _ = await add(at: at, in: session) }
        }
    }

    // MARK: Commands

    /// Adds a spot at `point` (normalised to the oriented photo) with the brush; the engine picks its source. Refused with a
    /// plain message at the cap. The new spot is selected.
    @discardableResult
    func add(at point: CGPoint, in session: EditSession) async -> Bool {
        guard !removingAll else {
            EditFlowLog.log.notice("heal spot not added: Remove All is running")
            return false
        }
        reconcile(in: session)
        let before = session.spots.count
        // At the cap nothing is sent; the line for it comes from the count (`message(for:)`).
        guard before < Self.maxSpots else {
            EditFlowLog.log.notice("heal spot not added: the photo has \(before) spots, the cap")
            return false
        }
        let at = HealFrame.clamped(point)
        let params = Self.json(["mode": mode.rawValue, "points": [[at.x, at.y]], "size": size, "feather": feather, "opacity": opacity])
        do {
            let changed = try await session.perform("spot.add", params: params)
            notice = nil
            if changed, session.spots.count > before {
                adopt(session)
                choose(brushEditsSelection ? session.spots.count - 1 : nil)
                shownMode = mode
            } else {
                EditFlowLog.log.notice("heal spot dropped: the engine's answer was not applied (changed \(changed), spots \(before) -> \(session.spots.count))")
            }
            return changed
        } catch {
            EditFlowLog.log.error("heal spot refused: \(error.localizedDescription, privacy: .public)")
            notice = EditWords.healCouldNot
            return false
        }
    }

    /// A painted brush stroke (`BrushStrokeCapture.points`, normalised to the oriented photo) filled by `engine`, which
    /// becomes the next stroke's default whatever happens. Classic: one engine spot in the brush's mode with the stroke's
    /// points (the engine keeps one per quarter brush size since 0.22, first and last kept: LightCraft #2359) and the
    /// brush's size, feather and opacity, its source picked by the engine and moved on until it clears the stroke; one undo
    /// step, refused at the cap as a click is. Neural: filled by the neural brush (`addNeuralStroke`).
    func addStroke(points: [CGPoint], engine: BrushEngine, picture: CGSize? = nil, in session: EditSession) async -> BrushStrokeResult {
        if brushEngine != engine { brushEngine = engine }
        engine.remember(in: preferences)
        guard !points.isEmpty else { return .refused(.noPoints) }
        guard !removingAll else { return .refused(.busy) }
        switch engine {
        case .neural:
            return await addNeuralStroke(points: points, in: session)
        case .classic:
            break
        }
        reconcile(in: session)
        let before = session.spots.count
        // At the cap nothing is sent; the line for it comes from the count (`message(for:)`).
        guard before < Self.maxSpots else { return .refused(.cap) }
        let path = points.map(HealFrame.clamped).map { [$0.x, $0.y] }
        // HEAL-UX-j, the decision (Q2, 2026-12-10): a brushed spot in the brush's own mode (Heal, Clone or Remove) with
        // a source, as Lightroom's, rendered on the GPU; no longer content-aware Fill, which the GPU leaves to the CPU for
        // every later render of the photo (a white balance move measured 79 ms with no spots, 285 ms with one Fill stroke).
        let params = Self.json(["mode": mode.rawValue, "points": path, "size": size, "feather": feather, "opacity": opacity])
        // The add and any source moves are one gesture: one undo step.
        let gesture = session.beginCommandGesture()
        defer { session.endCommandGesture(gesture) }
        do {
            let changed = try await session.perform("spot.add", params: params, in: gesture)
            notice = nil
            guard changed, session.spots.count > before else {
                EditFlowLog.log.notice("heal stroke dropped: the engine's answer was not applied (changed \(changed), spots \(before) -> \(session.spots.count))")
                return .refused(.failed)
            }
            let index = session.spots.count - 1
            try await clearSource(of: index, picture: picture, in: session, gesture: gesture)
            adopt(session)
            choose(brushEditsSelection ? index : nil)
            shownMode = mode
            return .added(index)
        } catch {
            EditFlowLog.log.error("heal stroke refused: \(error.localizedDescription, privacy: .public)")
            notice = EditWords.healCouldNot
            return .refused(.failed)
        }
    }

    /// The most times a brushed spot's source is moved on to clear the stroke.
    static let sourceTries = 8

    /// The engine picks a stroke's source by its first point's surroundings, so it may land on the stroke itself (the
    /// blemish copied back over itself). While it does, the next-best source is asked for (`spot.refreshSource`), at
    /// most `sourceTries` times; when none fits the last one stays. `picture`: the oriented photo's size, for distances
    /// (a normalised x and y are different lengths); square when unknown.
    private func clearSource(of index: Int, picture: CGSize?, in session: EditSession, gesture: EditSession.CommandGesture) async throws {
        for _ in 0..<Self.sourceTries {
            guard let spot = session.spots.indices.contains(index) ? session.spots[index] : nil,
                  spot.points.count > 1, let offset = spot.sourceOffset,
                  Self.sourceOverlaps(points: spot.points, offset: offset, size: spot.size, picture: picture) else { return }
            guard (try? await session.perform("spot.refreshSource", params: Self.json(["index": index]), in: gesture)) == true else { return }
        }
    }

    /// Whether a stroke of `points` and radius `size` (long edges), copied from `offset` away, reads any of itself: some
    /// point of the copied path within two radii of the stroke's path (its segments, not only its kept points).
    static func sourceOverlaps(points: [CGPoint], offset: CGPoint, size: Double, picture: CGSize?) -> Bool {
        let (w, h) = picture.map { ($0.width, $0.height) } ?? (1, 1)
        let reach = 2 * CGFloat(size) * max(w, h)
        let target = points.map { CGPoint(x: $0.x * w, y: $0.y * h) }
        let source = target.map { CGPoint(x: $0.x + offset.x * w, y: $0.y + offset.y * h) }
        func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1)
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }
        func segments(_ path: [CGPoint]) -> [(CGPoint, CGPoint)] { path.count == 1 ? [(path[0], path[0])] : Array(zip(path, path.dropFirst())) }
        // Two paths come within `reach` where an end of one segment is that close to the other segment, or they cross.
        for (a, b) in segments(source) {
            for (c, d) in segments(target) {
                if min(distance(a, c, d), distance(b, c, d), distance(c, a, b), distance(d, a, b)) < reach { return true }
                let cross = { (p: CGPoint, q: CGPoint, r: CGPoint) in (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
                if cross(a, b, c) * cross(a, b, d) < 0, cross(c, d, a) * cross(c, d, b) < 0 { return true }
            }
        }
        return false
    }

    // MARK: Neural stroke (slice 3c)

    /// A neural fill this tool started is running.
    private(set) var isFilling = false

    /// Stops this tool's neural fill, if one is running: nothing is written and no step is added.
    func cancelNeuralFill() {
        if isFilling { neuralService.cancel() }
    }

    /// Fills the stroke with the neural filler on the developed picture with the crop off, then writes the patch, then
    /// adds the stroke as one step, in that order. The stroke keeps the hash of the edits it was filled over, so an edit
    /// made meanwhile leaves it stale, never dropped. A failed or cancelled fill changes nothing; a patch written whose
    /// step is then refused stays where it is (an orphan, never deleted).
    private func addNeuralStroke(points: [CGPoint], in session: EditSession) async -> BrushStrokeResult {
        guard neuralEnabled() else { notice = EditWords.brushNeuralOff; return .refused(.neuralOff) }
        guard session.neuralWriteRefusal == nil else { notice = EditWords.brushNeuralLocked; return .refused(.neuralLocked) }
        // HEAL-UX-f: a stroke painted while another fills waits its turn (it was refused: "That didn't work").
        await neuralService.idle()
        let stroke: NeuralStroke
        switch await neuralStroke(points: points, size: size, feather: feather, earlier: session.neuralStrokes, in: session) {
        case let .success(made): stroke = made
        case let .failure(refusal): return .refused(refusal)
        }
        guard session.addNeuralStroke(stroke) else {
            notice = EditWords.brushNeuralLocked
            return .refused(.neuralLocked)
        }
        notice = nil
        return .neuralAdded(stroke.id)
    }

    /// Neural slice 3e: fills `strokeID` again from its saved points, size and feather on the developed picture as it
    /// is now, over only the strokes before it, and puts the new stroke (a new id, a new patch file) in its place as ONE
    /// undo step. The old patch file stays on disk, so Undo brings the old stroke back whole. Never run by itself: only
    /// when the person asks. Cancelling and edits made meanwhile behave as for a new stroke.
    func redoNeuralFill(strokeID: String, in session: EditSession) async -> BrushStrokeResult {
        guard neuralEnabled() else { notice = EditWords.brushNeuralOff; return .refused(.neuralOff) }
        guard session.neuralWriteRefusal == nil else { notice = EditWords.brushNeuralLocked; return .refused(.neuralLocked) }
        guard !isFilling, !neuralService.isRunning else { notice = EditWords.neuralBusy; return .refused(.busy) }
        guard let index = session.neuralStrokes.firstIndex(where: { $0.id == strokeID }) else {
            notice = EditWords.healCouldNot
            return .refused(.failed)
        }
        let old = session.neuralStrokes[index]
        guard neuralStatus(of: old, in: session).canRedo else {
            notice = EditWords.neuralModelNotInstalled(id: old.model.id, version: old.model.version)
            return .refused(.modelMissing)
        }
        let points = old.points.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        let stroke: NeuralStroke
        switch await neuralStroke(points: points, size: old.size, feather: old.feather,
                                  earlier: Array(session.neuralStrokes.prefix(index)), in: session) {
        case let .success(made): stroke = made
        case let .failure(refusal): return .refused(refusal)
        }
        guard session.replaceNeuralStroke(strokeID, with: stroke) else {
            notice = session.neuralWriteRefusal == nil ? EditWords.healCouldNot : EditWords.brushNeuralLocked
            return .refused(session.neuralWriteRefusal == nil ? .failed : .neuralLocked)
        }
        notice = nil
        return .neuralAdded(stroke.id)
    }

    /// The stroke's status now, with the model the fill service would use.
    func neuralStatus(of stroke: NeuralStroke, in session: EditSession) -> NeuralStrokeStatus {
        NeuralStrokeStatus.of(stroke, in: session, installed: neuralService.installedModel())
    }

    /// The first stroke whose fill is not current, with its status, for the heal bar's strip; nil when all are current.
    func neuralAttention(in session: EditSession) -> (stroke: NeuralStroke, status: NeuralStrokeStatus)? {
        guard neuralEnabled() || !session.neuralStrokes.isEmpty else { return nil }
        let installed = neuralService.installedModel()
        for stroke in session.neuralStrokes {
            let status = NeuralStrokeStatus.of(stroke, in: session, installed: installed)
            if status != .current { return (stroke, status) }
        }
        return nil
    }

    /// The fill both a new stroke and a redo make: on the crop-off developed picture, over `earlier`, with the patch
    /// written before the stroke is returned. A failed or cancelled fill writes nothing; the notice is set as before.
    private func neuralStroke(points: [CGPoint], size: Double, feather: Double, earlier: [NeuralStroke],
                              in session: EditSession) async -> Result<NeuralStroke, BrushStrokeRefusal> {
        let started = session.history.current
        let sidecar = session.patchSidecar
        let path = points.map(HealFrame.clamped)
        let picture = session.neuralPicture(arguments: session.renderArguments)
        let region = session.neuralRegion(arguments: session.renderArguments)
        // HEAL-UX-i: strokes on the same edits share one developed picture.
        let pictureKey = ([session.original.path] + session.renderArguments).joined(separator: "\u{1}")
        let service = neuralService
        session.cancelNeuralFill = { service.cancel() }
        isFilling = true
        let filled: NeuralFill
        do {
            defer {
                isFilling = false
                session.cancelNeuralFill = nil
            }
            filled = try await service.fill(points: path, size: size, earlier: earlier, sidecar: sidecar, pictureKey: pictureKey,
                                        region: region, picture: picture)
        } catch NeuralFillError.modelMissing {
            notice = EditWords.brushNeuralNoModel
            return .failure(.modelMissing)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            notice = EditWords.healCouldNot
            return .failure(.failed)
        }
        let id = UUID().uuidString.lowercased()
        do {
            try NeuralPatchStore.write(filled.patch, id: id, sidecar: sidecar)
        } catch {
            notice = EditWords.healCouldNot
            return .failure(.failed)
        }
        let under = NeuralFillInput.under(earlier, basis: filled.basis, rect: filled.rect)
        let stroke = NeuralStroke(id: id, points: path.map { [Double($0.x), Double($0.y)] }, size: size, feather: feather, model: filled.model,
                                  basis: filled.basis, rect: [filled.rect.x, filled.rect.y, filled.rect.width, filled.rect.height],
                                  settingsHash: NeuralSettingsHash.hash(of: started, engineVersion: PreviewKey.engineVersion, under: under),
                                  under: under, created: ISO8601DateFormatter().string(from: .now))
        return .success(stroke)
    }

    // MARK: Brush stroke in progress (the view only forwards the pointer)

    /// The stroke being painted: nil when no brush press is down. The view draws it as a live polyline.
    private(set) var stroke: BrushStrokeCapture?

    /// A brush press at `spot` (normalised to the oriented photo) on a picture of `picture`; the loupe holds still meanwhile.
    func beginStroke(at spot: CGPoint, picture: CGSize) {
        guard stroke == nil, !removingAll, drag == nil else { return }
        var capture = BrushStrokeCapture(size: size, picture: picture)
        capture.add(spot)
        stroke = capture
        isDragging = true
    }

    func extendStroke(to spot: CGPoint) { stroke?.add(spot) }

    /// The segmented toggle: the next stroke's engine, remembered at once.
    func setBrushEngine(_ engine: BrushEngine) {
        brushEngine = engine
        engine.remember(in: preferences)
        if wanted { warmNeural() }
    }

    /// The press is released: the stroke is sent with `engine`. nil when no stroke was going.
    @discardableResult
    func finishStroke(engine: BrushEngine, in session: EditSession) async -> BrushStrokeResult? {
        guard let capture = stroke else { return nil }
        stroke = nil
        isDragging = false
        // HEAL-UX-f: the painted stroke stays on screen until its fill lands (a neural one takes seconds).
        let id = UUID()
        landing[id] = capture
        defer { landing[id] = nil }
        let result = await addStroke(points: capture.points, engine: engine, picture: capture.picture, in: session)
        switch result {
        case .refused(.busy), .refused(.noPoints): notice = EditWords.healCouldNot
        case .added, .neuralAdded, .refused: break
        }
        return result
    }

    /// Strokes let go of whose fill has not landed yet (drawn tinted where they were painted).
    private(set) var landing: [UUID: BrushStrokeCapture] = [:]

    /// Drops a stroke in progress without sending it. False when there was none.
    @discardableResult
    func cancelStroke() -> Bool {
        guard stroke != nil else { return false }
        stroke = nil
        isDragging = false
        return true
    }

    /// Delete / Backspace: the selected spot goes (later ones move down one index), or the selected neural stroke (S2,
    /// one undo step; a newer build's strokes are never deleted).
    @discardableResult
    func deleteSelected(in session: EditSession) async -> Bool {
        guard !removingAll else { return false }
        guard let index = selection(in: session) else {
            guard let id = strokeSelection(in: session) else { return false }
            guard session.deleteNeuralStroke(id) else {
                notice = session.neuralWriteRefusal == nil ? EditWords.healCouldNot : EditWords.brushNeuralLocked
                return false
            }
            selectedStroke = nil
            notice = nil
            return true
        }
        do {
            let changed = try await session.perform("spot.delete", params: Self.json(["index": index]))
            if changed { adopt(session) }
            choose(nil)
            shownMode = mode
            notice = nil
            return changed
        } catch {
            notice = EditWords.healCouldNot
            return false
        }
    }

    /// "Next source": the engine's next-best source for the selected spot; a plain message when none fits.
    @discardableResult
    func nextSource(in session: EditSession) async -> Bool {
        guard !removingAll, let index = selection(in: session) else { return false }
        do {
            let changed = try await session.perform("spot.refreshSource", params: Self.json(["index": index]))
            if changed { adopt(session) }
            notice = nil
            return changed
        } catch {
            notice = EditWords.healNoOtherSource
            return false
        }
    }

    /// Every spot goes, as ONE undo step (undo brings them all back). Last index first, so each index stays valid.
    /// All or nothing: a delete that fails, or a gesture that something else closed under it, cancels the lot (the state
    /// before comes back, no step). When the gesture was already closed and its deletes are kept, the line counts the
    /// deletes THIS run made (not whatever else changed the spots) and promises nothing about undo. It does not start while
    /// another command gesture is open (a plain line says so), and while it runs the tool ignores the pointer, Delete and the
    /// brush (`removingAll`). A brush change already on its way lands first, as its own step. False when it removed nothing.
    @discardableResult
    func removeAll(in session: EditSession) async -> Bool {
        guard !removingAll else { return false }
        func busy() -> Bool {
            guard session.commandGestureIsOpen || driver?.isActive == true else { return false }
            reconcile(in: session)
            notice = EditWords.healCouldNot
            return true
        }
        guard !busy() else { return false }
        if updateInFlight {
            removingAll = true
            while updateInFlight, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            removingAll = false
            guard !Task.isCancelled, !busy() else { return false }
        }
        reconcile(in: session)
        let count = session.spots.count
        // Slice 3f: the neural strokes leave in the same step; a newer-format photo's strokes are never cleared.
        let strokesLocked = !session.neuralStrokes.isEmpty && session.neuralWriteRefusal != nil
        guard count > 0 || !session.neuralStrokes.isEmpty else { return false }
        if count == 0, strokesLocked {
            notice = EditWords.brushNeuralLocked
            return false
        }
        let before = session.document
        removingAll = true
        let gesture = session.beginCommandGesture()
        var removed = 0
        var completed = true
        for index in (0..<count).reversed() {
            do {
                try await beforeEachRemoval?(index)
                guard try await session.perform("spot.delete", params: Self.json(["index": index]), in: gesture) else {
                    completed = false
                    break
                }
                removed += 1
            } catch {
                completed = false
                break
            }
        }
        removingAll = false
        if completed {
            let cleared = !strokesLocked && session.clearNeuralStrokes(in: gesture)
            session.endCommandGesture(gesture)
            adopt(session)
            choose(nil)
            shownMode = mode
            notice = strokesLocked ? EditWords.healRemoveAllNeuralKept : nil
            return session.document != before || cleared
        }
        if session.cancelCommandGesture(gesture) {
            // Back to the spots (and the selection) it began with; the line survives the overlay's next reconcile.
            adopt(session)
            notice = EditWords.healRemoveAllFailed
            return false
        }
        // Something closed the gesture first (an undo, an edit, another gesture): the spots are no longer ones the tool knows.
        reconcile(in: session)
        notice = EditWords.healRemoveAllInterrupted(removed, of: count)
        return removed > 0
    }

    // MARK: Brush

    func setMode(_ new: HealMode, in session: EditSession) {
        mode = new
        shownMode = new
        update(["mode": new.rawValue], in: session)
    }

    func setSize(_ value: Double, in session: EditSession) {
        size = min(max(value, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        update(["size": size], in: session)
    }

    func setFeather(_ value: Double, in session: EditSession) {
        feather = min(max(value, 0), 100)
        update(["feather": feather], in: session)
    }

    func setOpacity(_ value: Double, in session: EditSession) {
        opacity = min(max(value, 0), 100)
        update(["opacity": opacity], in: session)
    }

    /// A slider is taken hold of: its changes are one undo step (only while a spot is selected).
    func beginAdjust(in session: EditSession) {
        guard brushEditsSelection, !removingAll, selection(in: session) != nil else { return }
        driver(for: session).begin()
    }

    func endAdjust() { driver?.end() }

    /// A drag is on, or Remove all, or any other command gesture: a change sent without a gesture now would close it.
    private func gestureBusy(in session: EditSession) -> Bool {
        driver?.isActive == true || removingAll || session.commandGestureIsOpen
    }

    /// A change of the brush goes to the selected spot: inside a slider drag as part of its gesture; else, in the order they
    /// came, each as its own step (one still being sent never drops the next, and a change made while a drag is still
    /// finishing, or a new one under way, waits for it, then lands on the spot as it ended). Consecutive queued changes to
    /// the same field(s) that are still waiting merge into one (size, mode, size stays three steps), and one queued for a
    /// selection that is gone is dropped.
    private func update(_ fields: [String: Any], in session: EditSession) {
        guard brushEditsSelection, !removingAll, let index = selection(in: session) else { return }
        if let driver, driverSession === session, driver.isActive, !driver.isEnding {
            let params = Self.json(fields.merging(["index": index]) { $1 })
            driver.push { gesture in
                if try await session.perform("spot.update", params: params, in: gesture) { self.adopt(session) }
            }
            return
        }
        if let last = updates.last, last.index == index, last.epoch == selectionEpoch, Set(last.fields.keys) == Set(fields.keys) {
            updates[updates.count - 1].fields = fields
        } else {
            updates.append(Update(index: index, epoch: selectionEpoch, fields: fields))
        }
        guard updater == nil else { return }
        updater = Task { [weak self] in
            while let self, !self.updates.isEmpty {
                let next = self.updates.removeFirst()
                // Never inside an open gesture (a drag's, Remove all's, any other): a change made without one would close
                // it. The wait ends when the selection goes (closing the tool clears it) or the task is cancelled.
                while self.gestureBusy(in: session), self.selectionEpoch == next.epoch, !Task.isCancelled {
                    if let driver = self.driver, driver.isActive { await driver.settled() }
                    if self.gestureBusy(in: session) { try? await Task.sleep(for: .milliseconds(20)) }
                }
                guard !Task.isCancelled, self.selection(in: session) == next.index, self.selectionEpoch == next.epoch else { continue }
                self.updateInFlight = true
                do {
                    let params = Self.json(next.fields.merging(["index": next.index]) { $1 })
                    if try await session.perform("spot.update", params: params) { self.adopt(session) }
                } catch {
                    self.notice = EditWords.healCouldNot
                }
                self.updateInFlight = false
            }
            self?.updater = nil
        }
    }
}

// MARK: Words (PLACEHOLDER WORDING: The user to change)

extension EditWords {
    static let healToolUnavailableHelp = "Spots aren't offered here"
    static let healUnavailable = "Spots aren't available for this photo here."
    static let healMode = "Mode"
    static let healModeHeal = "Heal"
    static let healModeClone = "Clone"
    static let healModeRemove = "Remove"
    static let healModeHealHelp = "Heal: the source's texture with the spot's own tone"
    static let healModeCloneHelp = "Clone: the source copied over the spot"
    static let healModeRemoveHelp = "Remove: heal, with a source the tool picks"
    static let healModeHelp = "How the spot is filled. Changes the selected spot (a Fill spot becomes the mode you pick), and the next one you add"
    static let healRemoveAllFailed = "Couldn't remove the spots, so all of them are still there."
    static func healRemoveAllInterrupted(_ removed: Int, of total: Int) -> String {
        "Remove all was interrupted: it removed \(removed) of \(total) spots."
    }
    static let healSize = "Size"
    static let healSizeHelp = "The spot's radius. Changes the selected spot, and the next one you add"
    static let healFeather = "Feather"
    static let healFeatherHelp = "How soft the spot's edge is. Changes the selected spot, and the next one you add"
    static let healOpacity = "Opacity"
    static let healOpacityHelp = "How strongly the spot shows. Changes the selected spot, and the next one you add"
    static let healNextSource = "Next source"
    static let healNextSourceHelp = "Try another place to copy from for the selected spot"
    static let healRemoveAll = "Remove All Healing"
    static let healRemoveAllHelp = "Take every spot and neural stroke off this photo (one undo step)"
    static let healRemoveAllTitle = "Remove all healing?"
    static let healRemoveAllMessage = "Every spot on this photo is removed. Undo brings them back."
    // PLACEHOLDER WORDING: The user to change (3f).
    /// The confirmation when the photo also has neural strokes (`healRemoveAllMessage` when it has none).
    static func healRemoveAllWithStrokes(_ strokes: Int) -> String {
        guard strokes > 0 else { return healRemoveAllMessage }
        let which = strokes == 1 ? "its neural stroke" : "all \(strokes) of its neural strokes"
        return "Every spot on this photo and \(which) are removed, as one step. Undo brings them back."
    }
    static let healRemoveAllNeuralKept = "The spots were removed. This photo's neural strokes were made by a newer LightTable or can't be read, so they were left."
    static let healRemoveAllButton = "Remove All Healing"
    static let healDeleteHelp = "Delete takes the selected spot or neural stroke off"
    /// The one item of the right-click menu on a spot or a neural stroke.
    static let healDelete = "Delete"
    static let healCap = "This photo has the most spots the tool takes (64). Delete one to add another."
    static let healNoOtherSource = "No other source fits this spot."
    static let healCouldNot = "That didn't work, so nothing changed."
    static let brushEngine = "Engine"
    static let brushEngineHelp = "How a painted stroke is filled: Classic with the spot machinery, Neural with the neural brush. Remembered for the next stroke"
    static let brushClassic = "Classic"
    static let brushNeural = "Neural"
    // PLACEHOLDER WORDING: The user to change (3c).
    static let brushNeuralOff = "The neural brush is switched off, so nothing changed."
    static let brushNeuralLocked = "This photo's neural strokes were made by a newer LightTable or can't be read, so nothing changed."
    static let brushNeuralNoModel = "The neural brush's model isn't installed, so nothing changed."
    // PLACEHOLDER WORDING: The user to change (3e).
    static let neuralFilling = "Filling..."
    static let neuralStale = "The edits have changed since this neural fill was made."
    static let neuralRedoNeeded = "A newer model is installed. Redo the fill to use it."
    static let neuralBusy = "A neural fill is already running, so nothing changed."
    static let neuralRedo = "Redo fill"
    static let neuralRedoHelp = "Fill this stroke again on the photo as it is now (one undo step)"
    static func neuralModelNotInstalled(id: String, version: String) -> String { "made with \(id) \(version); model not installed" }
    static let healCanvasHelp = "Click to add a spot, or drag over a blemish to paint one. Drag a spot to move it, or its source circle to choose where it copies from."

    /// Every fixed heal line, for the vocabulary check.
    static var healAll: [String] {
        [healToolUnavailableHelp, healUnavailable, healMode, healModeHeal, healModeClone,
         healModeRemove, healModeHealHelp, healModeCloneHelp, healModeRemoveHelp, healModeHelp, healSize, healSizeHelp,
         healFeather, healFeatherHelp, healOpacity, healOpacityHelp, healNextSource, healNextSourceHelp, healRemoveAll,
         healRemoveAllHelp, healRemoveAllTitle, healRemoveAllMessage, healRemoveAllWithStrokes(1), healRemoveAllWithStrokes(3),
         healRemoveAllNeuralKept, healRemoveAllButton, healDeleteHelp, healDelete, healCap,
         healNoOtherSource, healCouldNot, healRemoveAllFailed, healRemoveAllInterrupted(2, of: 5), healCanvasHelp,
         brushEngine, brushEngineHelp, brushClassic, brushNeural, brushNeuralOff,
         brushNeuralLocked, brushNeuralNoModel, neuralFilling, neuralStale, neuralRedoNeeded, neuralBusy, neuralRedo, neuralRedoHelp,
         neuralModelNotInstalled(id: "lama", version: "1+LaMa.mlpackage")]
    }
}
