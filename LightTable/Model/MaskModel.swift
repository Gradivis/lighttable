//
//  MaskModel.swift
//  LightTable
//
//  Masks step 2B: the Masks panel's model. The photo's masks as its settings document holds them
//  (PhotoMasks), the names kept for LightTable's own masks (MaskNames), the sliders of one mask (MaskSliders), where a new
//  mask goes (MaskPlace), what a change to the masks is called in History (MaskHistory), and what the panel does (MaskTool).
//  Step 2C: MaskTool also holds a mask being drawn or dragged on the photo (the sums are in MaskHandles.swift).
//  Every command names its mask by id. The list leaves out Lens Blur's own mask, so a row's number is never the mask's place
//  in the engine's list: moves are worked out from the ids.
//

import CoreGraphics
import Foundation
import LightTableKit
import Observation

enum MaskWords {
    static let title = "Masks"
    static let openHelp = "Show the masks"
    static let closeHelp = "Back to the Develop panels"
    static let hint = "Adjust part of the photo"
    static let addLinear = "Add Linear"
    static let addLinearHelp = "Draw a mask that fades out along a drag on the photo. Shift keeps it level, upright or at a step of 15 degrees"
    static let addRadial = "Add Radial"
    static let addRadialHelp = "Draw an oval mask with a drag on the photo, from its middle outwards. Shift makes it a circle"
    static let empty = "No masks yet. Choose Add Linear or Add Radial, then drag on the photo to draw one."
    static let drawLinear = "Drag on the photo from the full edge of the mask to where it ends, or click to place one."
    static let drawRadial = "Drag on the photo from the middle of the mask outwards, or click to place one."
    static let handles = "The chosen mask on the photo: drag its handles to move or change it"
    static let pins = "Other masks on the photo: click one to choose it"
    static let unavailable = "Masks are not available for this photo here."
    static let show = "Show Mask"
    static let hide = "Hide Mask"
    static let showHelp = "This mask does nothing while it is hidden. Click to show it again"
    static let hideHelp = "Hide this mask, keeping its settings"
    static let actionsHelp = "Rename, invert, duplicate, move or delete this mask"
    static let brushActionsHelp = "Delete this mask"
    static let rename = "Rename"
    static let invert = "Invert"
    static let duplicate = "Duplicate"
    static let moveUp = "Move Up"
    static let moveDown = "Move Down"
    static let delete = "Delete Mask"
    static let dragHelp = "Drag to change the order of the masks"
    static let inverted = "Inverted"
    static let overlay = "Show in Red"
    static let overlayHelp = "Show in red what the chosen mask covers (O). It is never exported, and it waits while a slider moves or Soft Proof is on"
    static let choose = "Choose a mask to adjust it."
    static let brush = "Painted with Retouch, where its Strength is set."
    static let couldNot = "That could not be done. The masks are as they were."
    static let brushName = "Dodge and Burn are the brushes' own names. Choose another."
    static let lensBlurName = "Lens Blur uses that name for its own mask. Choose another."
    static let noName = "A mask needs a name."

    static func kind(_ kind: PhotoMask.Kind) -> String {
        switch kind {
        case .linear: "Linear"
        case .radial: "Radial"
        case .brush: "Brush"
        case .other: "Other"
        }
    }

    static func draw(_ shape: MaskPlace.Shape) -> String { shape == .linear ? drawLinear : drawRadial }

    static let all = [title, openHelp, closeHelp, hint, addLinear, addLinearHelp, addRadial, addRadialHelp, empty, drawLinear, drawRadial, handles,
                      pins, unavailable, show, hide,
                      showHelp, hideHelp, actionsHelp, brushActionsHelp, rename, invert, duplicate, moveUp, moveDown, delete, dragHelp, inverted,
                      overlay, overlayHelp, choose, brush, couldNot, brushName, lensBlurName, noName]
        + [PhotoMask.Kind.linear, .radial, .brush, .other].map(kind) + MaskSliders.groups.flatMap { [$0.title] + $0.controls.map(\.label) }
        + MaskHistory.all
}

/// One mask as the settings document holds it.
struct PhotoMask: Equatable, Identifiable {
    enum Kind: Equatable {
        case linear, radial
        /// Dodge or Burn, or one of theirs kept by Keep Mine ("Dodge 2"): painted by the brushes, which find it by its name.
        case brush
        /// Anything else, from a preset or a sidecar: its sliders work, its shape can't be edited yet.
        case other

        var symbol: String {
            switch self {
            case .linear: "square.tophalf.filled"
            case .radial: "circle.circle"
            case .brush: "paintbrush.pointed"
            case .other: "circle.dashed"
            }
        }
    }

    var id: UInt32
    var name: String
    var visible: Bool
    var invert: Bool
    var kind: Kind
    /// Its adjustments, by the engine's names; one that is not there is at its default.
    var adjust: [String: Double]
    /// Step 2C: a linear or radial mask's shape, which the photo shows handles for; nil for any other.
    var shape: MaskShape?

    /// Dodge and Burn can only be hidden or deleted here.
    var isEditable: Bool { kind != .brush }
}

/// The photo's masks, in the engine's order.
struct PhotoMasks: Equatable {
    /// The masks the panel lists: all but Lens Blur's own.
    private(set) var listed: [PhotoMask] = []
    /// Every mask's id in the engine's order, the unlisted one too.
    private(set) var order: [UInt32] = []

    init() {}

    init(document: String?) {
        let settings = document.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        for mask in settings?["masks"] as? [[String: Any]] ?? [] {
            guard let id = (mask["id"] as? NSNumber)?.uint32Value else { continue }
            order.append(id)
            let name = mask["name"] as? String ?? ""
            // By name and shape: a gradient a preset happens to call so is a mask like any other.
            if LensBlurSubject.isOwn(mask) { continue }
            let kind = Self.kind(mask)
            let shape = [.linear, .radial].contains(kind) ? ((mask["components"] as? [[String: Any]])?.first?["shape"] as? [String: Any]).flatMap(MaskShape.init(stored:)) : nil
            listed.append(PhotoMask(id: id, name: name, visible: mask["visible"] as? Bool ?? true, invert: mask["invert"] as? Bool ?? false, kind: kind,
                                    adjust: (mask["adjust"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }, shape: shape))
        }
    }

    /// The kinds of the shapes a mask of the document is made of.
    static func kinds(_ mask: [String: Any]) -> [String] {
        (mask["components"] as? [[String: Any]] ?? []).map { ($0["shape"] as? [String: Any])?["kind"] as? String ?? "" }
    }

    /// Whether brush strokes are all a mask is made of.
    static func isPainted(_ mask: [String: Any]) -> Bool {
        let kinds = kinds(mask)
        return !kinds.isEmpty && kinds.allSatisfy { $0 == "brush" }
    }

    private static func kind(_ mask: [String: Any]) -> PhotoMask.Kind {
        if MaskNames.isBrushMask(mask["name"] as? String ?? ""), isPainted(mask) { return .brush }
        switch kinds(mask) {
        case ["linear"]: return .linear
        case ["radial"]: return .radial
        default: return .other
        }
    }

    subscript(id: UInt32?) -> PhotoMask? { listed.first { $0.id == id } }

    /// The engine's place for a mask dropped onto the listed mask `target`: after it when moving down, before it when moving
    /// up, whatever unlisted mask lies between. nil when there is nowhere to go.
    func place(of id: UInt32, onto target: UInt32) -> Int? {
        id != target && order.contains(id) ? order.firstIndex(of: target) : nil
    }

    /// The listed mask above (-1) or below (+1) this one.
    func neighbour(of id: UInt32, by step: Int) -> UInt32? {
        guard let index = listed.firstIndex(where: { $0.id == id }), listed.indices.contains(index + step) else { return nil }
        return listed[index + step].id
    }
}

/// The names LightTable finds its own masks by.
enum MaskNames {
    /// "Dodge", "Burn" as the brushes make them, and "Dodge 2" as Keep Mine names theirs.
    static func isBrushMask(_ name: String) -> Bool { name.wholeMatch(of: /(Dodge|Burn)( \d+)?/) != nil }

    /// Why a mask can't be given this name, nil when it can: the brushes would paint on it or delete it, and Lens Blur
    /// would put its subject in it. Capitals and the spaces round it make no difference.
    static func refusal(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.isEmpty { return MaskWords.noName }
        if name.wholeMatch(of: /(dodge|burn)\s*\d*/) != nil { return MaskWords.brushName }
        return name == LensBlurSubject.maskName.lowercased() ? MaskWords.lensBlurName : nil
    }
}

/// The sliders of one mask: the engine's local adjustments (`LocalAdjustments`), with its own limits (`clamp_local`).
enum MaskSliders {
    struct Group: Equatable {
        var title: String
        var controls: [Control]
    }

    static let prefix = "mask."
    static let amount = control("amount", "Amount", 0...200, defaultValue: 100)
    static let groups: [Group] = [
        Group(title: "Mask", controls: [amount]),
        Group(title: "Light", controls: [
            control("exposure", "Exposure", -4...4, step: 0.01, decimals: 2), control("contrast", "Contrast"), control("highlights", "Highlights"),
            control("shadows", "Shadows"), control("whites", "Whites"), control("blacks", "Blacks"),
        ]),
        Group(title: "Colour", controls: [
            control("temp", "Temp"), control("tint", "Tint"), control("hue", "Hue"), control("saturation", "Saturation"),
        ]),
        Group(title: "Detail", controls: [
            control("texture", "Texture"), control("clarity", "Clarity"), control("sharpness", "Sharpness"), control("noise", "Noise"),
        ]),
    ]

    private static func control(_ key: String, _ label: String, _ range: ClosedRange<Double> = -100...100, defaultValue: Double = 0,
                                step: Double = 1, decimals: Int = 0) -> Control {
        Control(id: prefix + key, label: label, section: "mask", min: range.lowerBound, max: range.upperBound, defaultValue: defaultValue,
                step: step, decimals: decimals, track: "centered")
    }

    /// The engine's name for a slider's adjustment.
    static func key(_ control: Control) -> String { String(control.id.dropFirst(prefix.count)) }

    static func value(_ control: Control, of mask: PhotoMask?) -> Double { mask?.adjust[key(control)] ?? control.defaultValue }
}

/// Where a new mask goes when it is placed with a click: a shape round that point of the picture as cropped and corrected,
/// given in the frame masks are kept in.
enum MaskPlace {
    enum Shape: Equatable { case linear, radial }

    /// Fractions of the picture. Linear: where the fade begins (all of the mask above it) and ends. Radial: the middle, and
    /// the oval's edge to the right and below, half the picture across.
    static func picturePoints(_ shape: Shape, at middle: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> [CGPoint] {
        switch shape {
        case .linear: [CGPoint(x: middle.x, y: middle.y - 0.15), CGPoint(x: middle.x, y: middle.y + 0.15)]
        case .radial: [middle, CGPoint(x: middle.x + 0.25, y: middle.y), CGPoint(x: middle.x, y: middle.y + 0.25)]
        }
    }

    /// `mask.add`'s params, from those points in the mask's frame, which is `size` (only its shape counts). nil when one of
    /// them has no place there.
    static func params(_ shape: Shape, points: [CGPoint?], size: CGSize) -> String? {
        self.shape(shape, points: points, size: size).flatMap { MaskTool.json($0.added) }
    }

    /// The shape those points make.
    static func shape(_ shape: Shape, points: [CGPoint?], size: CGSize) -> MaskShape? {
        let points = points.compactMap { $0 }
        guard points.count == picturePoints(shape).count, size.width > 0, size.height > 0 else { return nil }
        switch shape {
        case .linear: return .linear(start: points[0], end: points[1])
        case .radial:
            // Radii are fractions of the long edge, and the angle turns there.
            let long = max(size.width, size.height)
            func arm(_ edge: CGPoint) -> CGVector {
                CGVector(dx: (edge.x - points[0].x) * size.width / long, dy: (edge.y - points[0].y) * size.height / long)
            }
            let (across, down) = (arm(points[1]), arm(points[2]))
            var angle = atan2(across.dy, across.dx) * 180 / .pi
            if angle > 90 { angle -= 180 } else if angle <= -90 { angle += 180 }
            return .radial(center: points[0], rx: Double(hypot(across.dx, across.dy)), ry: Double(hypot(down.dx, down.dy)), angle: Double(angle),
                           feather: 50, invert: false)
        }
    }
}

/// What a change to the masks is called in History.
enum MaskHistory {
    static let linear = "Linear mask"
    static let radial = "Radial mask"
    static let duplicated = "Duplicate mask"
    static let deleted = "Delete mask"
    static let reordered = "Reorder masks"
    static let renamed = "Rename mask"
    static let inverted = "Invert mask"
    static let shown = "Show mask"
    static let hidden = "Hide mask"
    static let adjusted = "Mask adjustments"
    static func adjusted(_ control: Control) -> String { "Mask \(control.label.lowercased())" }

    static let all = [linear, radial, duplicated, deleted, reordered, renamed, inverted, shown, hidden, adjusted]
        + MaskSliders.groups.flatMap(\.controls).map(adjusted)

    /// The name of one change from `old` to `new` (the document's `masks`); "Masks" for a brush stroke, or several at once.
    static func label(from old: Any?, to new: Any?) -> String {
        let (old, new) = (old as? [[String: Any]] ?? [], new as? [[String: Any]] ?? [])
        let (before, after) = (old.map(id), new.map(id))
        let changed = new.filter { mask in old.contains { id($0) == id(mask) && !($0 as NSDictionary).isEqual(to: mask) } }
        if changed.isEmpty {
            let (added, gone) = (new.filter { !before.contains(id($0)) }, old.filter { !after.contains(id($0)) })
            switch (added.count, gone.count) {
            case (1, 0): return name(added: added[0], to: old)
            case (0, 1): return deleted
            case (0, 0) where before != after: return reordered
            default: return HistoryWords.masks
            }
        }
        guard changed.count == 1, before == after, let was = old.first(where: { id($0) == id(changed[0]) }) else { return HistoryWords.masks }
        return name(change: changed[0], from: was)
    }

    private static func id(_ mask: [String: Any]) -> NSObject { mask["id"] as? NSObject ?? NSNull() }

    private static func differ(_ key: String, _ a: [String: Any], _ b: [String: Any]) -> Bool { (a[key] as? NSObject) != (b[key] as? NSObject) }

    private static func name(added mask: [String: Any], to old: [[String: Any]]) -> String {
        if old.contains(where: { !differ("components", $0, mask) && mask["name"] as? String == "\($0["name"] as? String ?? "") copy" }) { return duplicated }
        return shape(mask) ?? HistoryWords.masks
    }

    private static func shape(_ mask: [String: Any]) -> String? {
        let kinds = (mask["components"] as? [[String: Any]] ?? []).map { ($0["shape"] as? [String: Any])?["kind"] as? String }
        return kinds == ["linear"] ? linear : kinds == ["radial"] ? radial : nil
    }

    private static func name(change mask: [String: Any], from was: [String: Any]) -> String {
        let keys = Set(mask.keys).union(was.keys).filter { differ($0, mask, was) }
        switch keys {
        case ["name"]: return renamed
        case ["invert"]: return inverted
        case ["visible"]: return mask["visible"] as? Bool ?? true ? shown : hidden
        case ["components"]: return shape(mask) ?? HistoryWords.masks
        case ["adjust"]:
            let (new, old) = (mask["adjust"] as? [String: Any] ?? [:], was["adjust"] as? [String: Any] ?? [:])
            let moved = Set(new.keys).union(old.keys).filter { differ($0, new, old) }
            let control = MaskSliders.groups.flatMap(\.controls).first { moved == [MaskSliders.key($0)] }
            return control.map(adjusted) ?? adjusted
        default: return HistoryWords.masks
        }
    }
}

/// The Masks panel of one loupe window: the mask chosen, whether it is shown in red, and everything the panel does.
/// A slider's drag is one command gesture (HealGestureDriver, drafting), so one undo step; every other action is a step of
/// its own. They run one after the other, a drag begun meanwhile waiting its turn, so none starts from a stale list.
@MainActor
@Observable
final class MaskTool {
    /// The photo (and version) the choice belongs to: ids are per photo, so another photo's mask 1 is not this one's.
    private var photo: String?
    private var chosen: UInt32?
    private(set) var showsOverlay = false
    /// The last thing asked for failed; cleared by the next one that works.
    private(set) var notice: String?
    /// The slider being dragged and its value, until the photo's own has caught up.
    private var moving: (control: String, value: Double)?

    /// Step 2C: Add Linear or Add Radial is on: the next drag on the photo draws that shape.
    private(set) var drawing: MaskPlace.Shape?
    /// The shape under the pointer while one is drawn or a handle is dragged, until the photo's own has caught up.
    private(set) var live: MaskShape?
    /// What the pointer holds.
    private var hold: Hold?
    /// Where the picture's points lie in the frame masks are kept in, for the photo as it is cropped and corrected.
    private(set) var map: MaskMap?
    /// The photo's framing has changed and its new map is still to come: the handles are drawn but can't be taken.
    private(set) var mapIsOld = false
    @ObservationIgnored private var framing: NSDictionary?
    /// A slider has moved since it was taken: the red steps aside so that its effect can be seen.
    private var sliding = false
    @ObservationIgnored private var slideStart: Double?

    private struct Hold {
        /// A new mask's: its id once the engine has made it, and what was chosen before, for Esc.
        final class Drawn {
            var id: UInt32?
            let before: (chosen: UInt32?, overlay: Bool)
            init(before: (UInt32?, Bool)) { self.before = before }
        }
        enum What {
            case drawing(MaskPlace.Shape, Drawn)
            case handle(MaskDrag, UInt32)
        }
        let what: What
        let start: CGPoint
        /// The same place in fractions of the picture, which a zoom meanwhile leaves alone; nil without a map.
        var place: CGPoint?
        /// The pointer has gone far enough to be a drag, not a click.
        var moved = false
    }

    @ObservationIgnored private var driver: (session: ObjectIdentifier, driver: HealGestureDriver)?
    @ObservationIgnored private var dragging = false
    @ObservationIgnored private var actions: Task<Void, Never>?
    @ObservationIgnored private var waiting = 0

    private static func key(_ session: EditSession) -> String { EditSessions.key(session.original, version: session.version?.id) }

    nonisolated static func json(_ object: [String: Any]) -> String? {
        // (a number that is not finite is an exception there, not an error)
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The chosen mask; nil when it is another photo's, or gone (an undo, a delete elsewhere).
    func selected(in session: EditSession) -> PhotoMask? {
        guard let chosen, photo == Self.key(session) else { return nil }
        return session.masks[chosen]
    }

    /// The mask the loupe draws in red: none while a slider moves, nor while a new one waits to be drawn.
    func overlay(in session: EditSession) -> UInt32? {
        guard showsOverlay, !sliding, let selected = selected(in: session) else { return nil }
        if drawing != nil {
            guard case let .drawing(_, drawn) = hold?.what, drawn.id == selected.id else { return nil }
        }
        return selected.id
    }

    /// What a slider shows: the value under the pointer while it moves, else the mask's own.
    func value(_ control: Control, in session: EditSession) -> Double {
        if let moving, moving.control == control.id { return moving.value }
        return MaskSliders.value(control, of: selected(in: session))
    }

    // MARK: Following the photo

    /// The panel shows `session`'s photo (nil: the panel is shut). Called whenever the photo or its edits change.
    func follow(_ session: EditSession?) {
        guard let session else {
            showsOverlay = false
            putAway()
            return
        }
        if photo != Self.key(session) {
            putAway()
            (photo, chosen, showsOverlay, notice) = (Self.key(session), nil, false, nil)
            (map, framing, mapIsOld) = (nil, nil, false)
        }
        if chosen != nil, session.masks[chosen] == nil { (chosen, showsOverlay) = (nil, false) }
    }

    /// Ends a drag where it is, so no gesture (and no draft) is left open behind a panel that has gone.
    private func letGo() {
        driver?.driver.end()
        (dragging, moving, sliding) = (false, nil, false)
        (hold, live) = (nil, nil)
    }

    /// The handles go off the photo (the panel shut, another tool, Soft Proof): a drag ends where it is, and Add is off.
    func putAway() {
        letGo()
        drawing = nil
    }

    func select(_ id: UInt32, in session: EditSession) {
        guard session.masks[id] != nil else { return }
        follow(session)
        (chosen, notice, moving, drawing) = (id, nil, nil, nil)
    }

    func toggleOverlay(in session: EditSession) { showsOverlay = !showsOverlay && selected(in: session) != nil }

    // MARK: Actions, one undo step each

    /// The default shape round `middle` of the picture (a fraction of its width and height): a click while Add is on.
    func add(_ shape: MaskPlace.Shape, at middle: CGPoint = CGPoint(x: 0.5, y: 0.5), in session: EditSession) {
        act(in: session) { [self] in
            guard try await selectNew(in: session, { try await session.addMask(shape, at: middle) }) else { return }
            // Its sliders are all at rest, so without the red nothing would be seen.
            showsOverlay = true
        }
    }

    func duplicate(_ id: UInt32, in session: EditSession) {
        guard session.masks[id]?.isEditable == true else { return }
        act(in: session) { [self] in _ = try await selectNew(in: session) { try await Self.send("mask.duplicate", ["id": Int(id)], to: session) } }
    }

    /// Runs `make` and chooses the mask it made. False when it made none, or the panel has gone to another photo.
    private func selectNew(in session: EditSession, _ make: () async throws -> Bool) async throws -> Bool {
        let known = Set(session.masks.order)
        guard try await make(), photo == Self.key(session), let new = session.masks.order.first(where: { !known.contains($0) }) else { return false }
        select(new, in: session)
        return true
    }

    func setVisible(_ id: UInt32, _ visible: Bool, in session: EditSession) { send("mask.visible", ["id": Int(id), "visible": visible], in: session) }

    func delete(_ id: UInt32, in session: EditSession) {
        act(in: session) { [self] in
            // The engine gives a deleted mask's id to the next one made, so the choice goes with it.
            if try await Self.send("mask.delete", ["id": Int(id)], to: session), chosen == id, photo == Self.key(session) { (chosen, showsOverlay) = (nil, false) }
        }
    }

    /// Delete or Backspace: the chosen mask, Dodge and Burn included, as its menu does. Not while a handle is held.
    func deleteSelected(in session: EditSession) {
        guard hold == nil, let id = selected(in: session)?.id else { return }
        delete(id, in: session)
    }

    func invert(_ id: UInt32, in session: EditSession) {
        guard session.masks[id]?.isEditable == true else { return }
        send("mask.invert", ["id": Int(id)], in: session)
    }

    /// False (and nothing is sent) for a name that is kept for LightTable's own masks, or none.
    @discardableResult
    func rename(_ id: UInt32, to name: String, in session: EditSession) -> Bool {
        guard session.masks[id]?.isEditable == true, MaskNames.refusal(name) == nil else { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != session.masks[id]?.name { send("mask.rename", ["id": Int(id), "name": name], in: session) }
        return true
    }

    /// Puts a mask where the listed mask `target` is.
    func move(_ id: UInt32, onto target: UInt32, in session: EditSession) {
        guard session.masks[id]?.isEditable == true else { return }
        act(in: session) {
            guard let place = session.masks.place(of: id, onto: target) else { return }
            _ = try await Self.send("mask.move", ["id": Int(id), "to": place], to: session)
        }
    }

    private func send(_ command: String, _ params: [String: Any], in session: EditSession) {
        let text = Self.json(params)
        act(in: session) { if let text { _ = try await session.perform(command, params: text) } }
    }

    private static func send(_ command: String, _ params: [String: Any], to session: EditSession) async throws -> Bool {
        guard let text = json(params) else { return false }
        return try await session.perform(command, params: text)
    }

    private func act(in session: EditSession, _ work: @escaping () async throws -> Void) {
        let (before, drag) = (actions, driver(for: session))
        // A drag already let go, its answer still to come, goes first (a double-click sets, then resets); one begun after
        // this waits for it.
        let letGo = drag.isActive && !dragging
        waiting += 1
        if !letGo { drag.held = true }
        actions = Task { [self] in
            await before?.value
            if letGo { drag.held = false }
            await drag.settled()
            drag.held = true
            do {
                try await work()
                notice = nil
            } catch { notice = MaskWords.couldNot }
            waiting -= 1
            if waiting == 0 { drag.held = false }
        }
    }

    // MARK: Sliders

    /// A slider's new value for the chosen mask: part of the drag going on, or a step of its own (typed, reset).
    func set(_ control: Control, to value: Double, dragging isDrag: Bool, in session: EditSession) {
        guard value.isFinite, let mask = selected(in: session), mask.isEditable else { return }
        let (id, held) = (mask.id, control.clamped(value))
        guard let params = Self.json(["id": Int(id), "values": [MaskSliders.key(control): held]]) else { return }
        moving = (control.id, held)
        guard isDrag else {
            act(in: session) { _ = try await session.perform("mask.adjust", params: params) }
            return settleSlider(session)
        }
        let drag = driver(for: session)
        if !dragging {
            (dragging, slideStart) = (true, held)
            drag.begin()
        } else if held != slideStart {
            // Not at the press: a click on the track would blink the red.
            sliding = true
        }
        drag.push { gesture in _ = try await session.perform("mask.adjust", params: params, in: gesture) }
    }

    func endDrag(in session: EditSession) {
        guard dragging else { return }
        dragging = false
        driver(for: session).end()
        settleSlider(session)
    }

    func reset(_ control: Control, in session: EditSession) { set(control, to: control.defaultValue, dragging: false, in: session) }

    /// The slider follows the photo again once what was sent is in it.
    private func settleSlider(_ session: EditSession) {
        Task {
            await settled()
            if !dragging { (moving, sliding) = (nil, false) }
        }
    }

    // MARK: Drawing and handles on the photo (step 2C)

    /// What the photo shows a mask with: the shape under the pointer, else the chosen mask's own; nil with neither, or while
    /// a new one waits to be drawn.
    func shown(in session: EditSession) -> MaskShape? { live ?? (drawing == nil ? selected(in: session)?.shape : nil) }

    /// The other linear and radial masks in the list, each with a pin on the photo.
    func pins(in session: EditSession) -> [PhotoMask] {
        guard drawing == nil else { return [] }
        let chosen = selected(in: session)?.id
        return session.masks.listed.filter { $0.shape != nil && $0.id != chosen }
    }

    /// A mask is waiting to be drawn, or the pointer holds a handle.
    var isBusy: Bool { drawing != nil || hold != nil }
    /// A shape is being drawn or changed on the photo now.
    var isDragging: Bool { hold?.moved == true }
    /// The side a drag of the turning handle keeps it on.
    var heldTurnEdge: Int? {
        if case let .handle(drag, _) = hold?.what { return drag.turnEdge }
        return nil
    }

    /// Add Linear, Add Radial: on, or off again when it already was.
    func arm(_ shape: MaskPlace.Shape, in session: EditSession) {
        guard hold == nil else { return }
        follow(session)
        (drawing, notice) = (drawing == shape ? nil : shape, nil)
    }

    /// A press on the photo while Add is on.
    func pressToDraw(at point: CGPoint, on canvas: MaskCanvas?) {
        guard hold == nil, let drawing else { return }
        hold = Hold(what: .drawing(drawing, Hold.Drawn(before: (chosen, showsOverlay))), start: point, place: canvas?.picture(point))
    }

    /// A press on the chosen mask's handles.
    func press(_ handle: MaskHandle, at point: CGPoint, on canvas: MaskCanvas, turnEdge: Int = 3, in session: EditSession) {
        guard hold == nil, !mapIsOld, let shape = shown(in: session), let id = selected(in: session)?.id,
              let drag = MaskDrag(handle, of: shape, at: point, turnEdge: turnEdge, on: canvas) else { return }
        hold = Hold(what: .handle(drag, id), start: point)
    }

    /// The pointer moves: the outline at once, the photo as fast as the engine can. `even`: Shift is held.
    func move(to point: CGPoint, even: Bool, on canvas: MaskCanvas?, in session: EditSession) {
        guard var held = hold, let canvas else { return }
        let far = hypot(point.x - held.start.x, point.y - held.start.y)
        let shape: MaskShape?
        switch held.what {
        case let .drawing(kind, _):
            guard held.moved || far >= 4, let place = held.place else { return }
            shape = MaskGeometry.drawn(kind, from: canvas.screen(ofPicture: place), to: point, even: even, on: canvas)
        case let .handle(drag, _):
            guard held.moved || far >= 2 else { return }
            shape = drag.shape(at: point, even: even, on: canvas)
        }
        // Nowhere in the photo: it stays where it last was.
        guard let shape, shape != live else { return }
        let drag = driver(for: session)
        if !held.moved {
            held.moved = true
            hold = held
            dragging = true
            drag.begin()
        }
        live = shape
        switch held.what {
        case let .handle(_, id): push(shape, to: id, drag, session)
        case let .drawing(_, drawn):
            drag.push { [self] gesture in
                if let id = drawn.id {
                    guard let params = Self.json(["id": Int(id), "shape": shape.stored]) else { return }
                    _ = try await session.perform("mask.update", params: params, in: gesture)
                    return
                }
                let known = Set(session.masks.order)
                guard let params = Self.json(shape.added), try await session.perform("mask.add", params: params, in: gesture),
                      photo == Self.key(session), let new = session.masks.order.first(where: { !known.contains($0) }) else { return }
                drawn.id = new
                (chosen, showsOverlay, notice) = (new, true, nil)
            }
        }
    }

    private func push(_ shape: MaskShape, to id: UInt32, _ drag: HealGestureDriver, _ session: EditSession) {
        guard let params = Self.json(["id": Int(id), "shape": shape.stored]) else { return }
        drag.push { gesture in _ = try await session.perform("mask.update", params: params, in: gesture) }
    }

    /// The press is released at `point`. While Add is on a click puts the default shape there; either way Add is then off.
    func release(at point: CGPoint, even: Bool, on canvas: MaskCanvas?, in session: EditSession) {
        move(to: point, even: even, on: canvas, in: session)
        guard let held = hold else { return }
        hold = nil
        if case let .drawing(kind, _) = held.what {
            drawing = nil
            // A click; also a drag that began or stayed where the photo has no place, which can only say it did not work.
            if !held.moved { if let place = held.place { add(kind, at: place, in: session) } else { notice = MaskWords.couldNot } }
        }
        guard held.moved else { return }
        dragging = false
        driver(for: session).end()
        Task {
            await settled()
            // One begun meanwhile has its own.
            if hold == nil { live = nil }
        }
    }

    /// Esc: a drag on the photo goes back to how it was, with no undo step; else Add is off. False when there was neither.
    func escape() -> Bool {
        if let held = hold {
            hold = nil
            guard held.moved else { return true }
            driver?.driver.cancel()
            (dragging, live) = (false, nil)
            if case let .drawing(_, drawn) = held.what { (chosen, showsOverlay) = drawn.before }
            return true
        }
        guard drawing != nil else { return false }
        drawing = nil
        return true
    }

    /// The window is no longer the one in front: a drag ends where it is.
    func focusLost() {
        if isDragging { putAway() } else { hold = nil }
    }

    /// O shows and hides the red while the Masks panel is open (Retouch, whose Dodge it is, is closed then).
    nonisolated static func isOverlayKey(_ characters: String, open: Bool, typing: Bool = false, otherModifiers: Bool = false) -> Bool {
        open && !typing && !otherModifiers && characters.lowercased() == "o"
    }

    /// Asks the engine for the map when the photo's framing may have changed: anything in its settings but the masks.
    func refreshMap(for session: EditSession) async {
        guard photo == Self.key(session), hold == nil, !session.interacting, let document = session.document,
              var settings = (try? JSONSerialization.jsonObject(with: Data(document.utf8))) as? [String: Any] else { return }
        settings["masks"] = session.edits.overrides
        let wanted = settings as NSDictionary
        if map != nil, framing == wanted { mapIsOld = false; return }
        mapIsOld = true
        let place = try? await session.maskPlace(MaskMap.nodes)
        guard !Task.isCancelled, photo == Self.key(session) else { return }
        map = place.flatMap { MaskMap(points: $0.points, size: $0.size) }
        (framing, mapIsOld) = (map == nil ? nil : wanted, false)
    }

    private func driver(for session: EditSession) -> HealGestureDriver {
        if let driver, driver.session == ObjectIdentifier(session) { return driver.driver }
        letGo()
        let fresh = HealGestureDriver(session: session, drafts: true)
        fresh.onFailure = { [weak self] in self?.notice = MaskWords.couldNot }
        driver = (ObjectIdentifier(session), fresh)
        return fresh
    }

    /// Returns once nothing is on its way to the engine.
    func settled() async {
        await actions?.value
        await driver?.driver.settled()
    }
}
