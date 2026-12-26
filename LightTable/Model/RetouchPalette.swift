//
//  RetouchPalette.swift
//  LightTable
//
//  RET-a: the Retouch palette's model, no views. Retouch (the rail item, or J) opens
//  on the palette tool used last in this run of the app (Heal the first time); the palette's tools are Heal (the heal
//  tool as it was) and Dodge and Burn (the dodge and burn brush), one at a time. Which tool is active is read from the
//  tools themselves, so anything that puts one down (Esc, another tool, another photo) closes the palette with it.
//  The slots are fixed: the three tools, then disabled placeholders kept for later retouch tools, so adding one never
//  moves a button (docs/UI-STABILITY.md).
//

import Foundation
import LightTableKit
import Observation

enum RetouchTool: String, CaseIterable, Sendable {
    case heal, dodge, burn

    var word: String {
        switch self {
        case .heal: RetouchWords.heal
        case .dodge: DodgeBurnWords.dodge
        case .burn: DodgeBurnWords.burn
        }
    }

    var symbol: String {
        switch self {
        case .heal: "bandage"
        case .dodge: "sun.max"
        case .burn: "flame"
        }
    }

    var help: String {
        switch self {
        case .heal: RetouchWords.healHelp
        case .dodge: RetouchWords.dodgeHelp
        case .burn: RetouchWords.burnHelp
        }
    }

    /// The dodge and burn brush's mode for this tool; nil for Heal.
    var dodgeBurnMode: DodgeBurnMode? {
        switch self {
        case .heal: nil
        case .dodge: .dodge
        case .burn: .burn
        }
    }

    /// Inside Retouch: H, O and B pick Heal, Dodge and Burn. Not 1, 2 and 3: digits 0 to 5 are the loupe's star ratings.
    /// O is Photoshop's Dodge and Burn key; D is left alone (decision mode) and J opens Retouch itself.
    var key: String {
        switch self {
        case .heal: "h"
        case .dodge: "o"
        case .burn: "b"
        }
    }

    static func forKey(_ characters: String) -> RetouchTool? {
        let key = characters.lowercased()
        return allCases.first { $0.key == key }
    }
}

/// One place in the palette row: a tool, or a placeholder (no tool) that is shown disabled and can never be chosen.
struct RetouchSlot: Equatable, Sendable {
    let tool: RetouchTool?
    var isEnabled: Bool { tool != nil }
}

// PLACEHOLDER WORDING: The user to change.
enum RetouchWords {
    static let title = "Retouch"
    static let heal = "Heal"
    static let healHelp = "Heal, clone or remove blemishes with spots (H)"
    static let dodgeHelp = "Paint on the photo what should be lighter (O)"
    static let burnHelp = "Paint on the photo what should be darker (B)"
    static let placeholderHelp = "Room for another retouch tool, coming later"
    static let railHelp = "Retouch: heal, dodge and burn (J)"
    static let railCloseHelp = "Close Retouch"
    static let all = [title, heal, healHelp, dodgeHelp, burnHelp, placeholderHelp, railHelp, railCloseHelp]
}

/// The tools on the loupe's photo that Retouch works beside: its own two, and the ones it puts away when it opens.
@MainActor
struct RetouchTools {
    let heal: HealToolModel
    let dodgeBurn: DodgeBurnBrushTool?
    let crop: CropToolModel
    let redEye: RedEyeToolModel
    let lensBlurBrush: LensBlurBrushTool?
}

@MainActor
@Observable
final class RetouchPalette {
    /// The palette of this run of the app: the last tool used carries from one loupe and photo to the next.
    static let session = RetouchPalette()

    static let placeholderCount = 3
    static let slots: [RetouchSlot] = RetouchTool.allCases.map { RetouchSlot(tool: $0) }
        + Array(repeating: RetouchSlot(tool: nil), count: placeholderCount)

    /// The tool Retouch opens on; Heal until another is chosen.
    private(set) var lastUsed: RetouchTool = .heal

    /// The palette tool on the photo now, read from the tools; nil when Retouch is closed.
    static func active(in tools: RetouchTools) -> RetouchTool? {
        if tools.heal.wanted { return .heal }
        switch tools.dodgeBurn?.mode {
        case .dodge: return .dodge
        case .burn: return .burn
        case nil: return nil
        }
    }

    static func isOpen(_ tools: RetouchTools) -> Bool { active(in: tools) != nil }

    /// The loupe key that picks a palette tool: H, O or B, only while Retouch is open, never while a number is typed or
    /// with Command, Option or Control held (Shift is fine, as for every loupe letter).
    static func key(_ characters: String, open: Bool, typing: Bool = false, otherModifiers: Bool = false) -> RetouchTool? {
        guard open, !typing, !otherModifiers else { return nil }
        return RetouchTool.forKey(characters)
    }

    /// Picks a palette tool and puts the other down: Heal is the heal tool opened, Dodge or Burn the brush in that mode.
    /// False, and nothing changes (not even the last tool used), for Dodge or Burn with no brush to choose.
    @discardableResult
    func select(_ tool: RetouchTool, in tools: RetouchTools) -> Bool {
        if let mode = tool.dodgeBurnMode {
            guard let brush = tools.dodgeBurn else { return false }
            lastUsed = tool
            tools.heal.close()
            if brush.mode != mode { brush.choose(mode) }
        } else {
            lastUsed = tool
            tools.dodgeBurn?.close()
            if !tools.heal.wanted { tools.heal.open() }
        }
        return true
    }

    /// A slot's button: false (and nothing changes) for a placeholder.
    @discardableResult
    func select(_ slot: RetouchSlot, in tools: RetouchTools) -> Bool {
        guard let tool = slot.tool else { return false }
        return select(tool, in: tools)
    }

    /// Retouch opens on the last tool used; Crop, Red Eye and a Lens Blur brush are put away (they share the picture).
    func open(in tools: RetouchTools) {
        tools.crop.close()
        tools.redEye.close()
        tools.lensBlurBrush?.close()
        select(lastUsed, in: tools)
    }

    /// Every retouch tool put down.
    func close(in tools: RetouchTools) {
        tools.heal.close()
        tools.dodgeBurn?.close()
    }

    /// The rail button: opens Retouch, or closes it when it is open.
    func toggle(in tools: RetouchTools) {
        if Self.isOpen(tools) { close(in: tools) } else { open(in: tools) }
    }
}
