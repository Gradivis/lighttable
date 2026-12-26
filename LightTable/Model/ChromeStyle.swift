import CoreGraphics
import LightTableKit

/// The one home for the chrome's polished numbers (buttons, cards, chips, shadows) outside the editor. Small radii and
/// quiet shadows keep the app reading as a tool; `ChromeStyleTests` caps every value so the bubbly look cannot creep back.
/// SK1: each number is the active skin's (`Skin.Metric` of the same name); the standard skin's are the values these
/// were, pinned by `SkinPinTests`.
///
/// Accent rule: the accent colour marks only the active or selected state and the single primary action on a screen.
/// The RGB glitch edge is one cue on the selected control, never a second decoration.
enum ChromeStyle {
    private static var skin: Skin { ActiveSkin.current }

    /// Buttons, cards, fields, pill tabs and sidebar rows.
    static var corner: CGFloat { CGFloat(skin[.corner]) }
    /// Photo and video tiles.
    static var tileCorner: CGFloat { CGFloat(skin[.tileCorner]) }
    /// Status chips and badges, in place of capsules.
    static var chipCorner: CGFloat { CGFloat(skin[.chipCorner]) }
    /// The avatar squircle's radius as a fraction of its side.
    static var avatarCornerFraction: CGFloat { CGFloat(skin[.avatarCornerFraction]) }
    static var hairlineOpacity: Double { skin[.hairlineOpacity] }
    static var controlHeight: CGFloat { CGFloat(skin[.controlHeight]) }
    /// The flat dark panel behind overlay bars and status notes on a photo.
    static var panelOpacity: Double { skin[.panelOpacity] }
    static var hoverShadowRadius: CGFloat { CGFloat(skin[.hoverShadowRadius]) }
    static var restShadowRadius: CGFloat { CGFloat(skin[.restShadowRadius]) }
    static var cardPadding: CGFloat { CGFloat(skin[.cardPadding]) }
    /// The accent line a live reorder draws where the dragged row will land.
    static var insertionLineHeight: CGFloat { CGFloat(skin[.insertionLineHeight]) }
    /// The glitch edge on the floating glass bar: finer than a selected tool's.
    static var glassEdgeLineWidth: CGFloat { CGFloat(skin[.glassEdgeLineWidth]) }
    static var glassEdgeNudge: CGFloat { CGFloat(skin[.glassEdgeNudge]) }

    /// Edit panel headers (Darkroom baseline): small, medium weight, muted sub-headers, quiet text Reset.
    static var panelTitleSize: CGFloat { CGFloat(skin[.panelTitleSize]) }
    static var sectionTitleSize: CGFloat { CGFloat(skin[.sectionTitleSize]) }
    static var subheadingSize: CGFloat { CGFloat(skin[.subheadingSize]) }
    static var subheadingOpacity: Double { skin[.subheadingOpacity] }
    /// The headings of the groups inside a panel (White Balance, Denoise): with the open title's RGB ghost split.
    static var groupHeadingSize: CGFloat { CGFloat(skin[.groupHeadingSize]) }
    static var groupHeadingOpacity: Double { skin[.groupHeadingOpacity] }
    static var groupHeadingHeight: CGFloat { CGFloat(skin[.groupHeadingHeight]) }
    static var resetSize: CGFloat { CGFloat(skin[.resetSize]) }
    static var resetOpacity: Double { skin[.resetOpacity] }

    /// TITLE1: an open section's title is larger and carries the RGB ghost split (GlitchStarStyle);
    /// a closed one stays at `sectionTitleSize`. The header keeps one height either way, so nothing beside it moves.
    static var expandedSectionTitleSize: CGFloat { CGFloat(skin[.expandedSectionTitleSize]) }
    static var sectionHeaderHeight: CGFloat { CGFloat(skin[.sectionHeaderHeight]) }
    /// The space between the editing panel's sections.
    static var sectionSpacing: CGFloat { CGFloat(skin[.sectionSpacing]) }
    /// The single-line divider between a panel's groups: about 1 pt, a subdued accent, with more room
    /// above it (after the group above) than below (before the next title).
    static var dividerWidth: CGFloat { CGFloat(skin[.dividerWidth]) }
    static var dividerOpacity: Double { skin[.dividerOpacity] }
    static var dividerSpaceAbove: CGFloat { CGFloat(skin[.dividerSpaceAbove]) }
    static var dividerSpaceBelow: CGFloat { CGFloat(skin[.dividerSpaceBelow]) }
    /// Above and below the rule that splits one group's rows (Tone's halves, Presence).
    static var rowRuleSpace: CGFloat { CGFloat(skin[.rowRuleSpace]) }

    /// SCROLL1: the side panels' scrollers, drawn this strong (AppKit's are 1) and given this much room at the trailing edge.
    static var scrollerOpacity: CGFloat { CGFloat(skin[.scrollerOpacity]) }
    static var scrollerGutter: CGFloat { CGFloat(skin[.scrollerGutter]) }
}
