import AppKit

/// The originals loupe's left photo panel: whether it is open, the order of its sections and which are collapsed.
/// Pure, so tests can see it; the view keeps `encoded` in a scene's storage.
struct PhotoPanelModel: Equatable {
    enum Section: String, CaseIterable {
        case rating, contentRating, licensing, info

        var title: String {
            switch self {
            case .rating: "Rating"
            case .contentRating: "Content rating"
            case .licensing: "Licensing"
            case .info: "Info"
            }
        }

        var symbol: String {
            switch self {
            case .rating: "star"
            case .contentRating: "eye.trianglebadge.exclamationmark"
            case .licensing: "doc.text"
            case .info: "info.circle"
            }
        }
    }

    static let defaultOrder: [Section] = [.rating, .contentRating, .licensing, .info]

    var isOpen = false
    var order = PhotoPanelModel.defaultOrder
    var collapsed: Set<Section> = []

    init(isOpen: Bool = false, order: [Section] = PhotoPanelModel.defaultOrder, collapsed: Set<Section> = []) {
        self.isOpen = isOpen
        self.order = order
        self.collapsed = collapsed
    }

    /// A stored order made whole: unknown ids dropped, repeats ignored, missing sections put back in their default place.
    static func tidied(_ ids: [String]) -> [Section] {
        var seen = Set<Section>()
        var result = ids.compactMap(Section.init(rawValue:)).filter { seen.insert($0).inserted }
        for (index, section) in defaultOrder.enumerated() where !seen.contains(section) {
            result.insert(section, at: min(index, result.count))
        }
        return result
    }

    /// The order with `section` taken out and put before `target` (at the end when `target` is nil or not in the order).
    func moved(_ section: Section, before target: Section?) -> [Section] {
        if target == section { return order }
        var result = order.filter { $0 != section }
        let at = target.flatMap { result.firstIndex(of: $0) } ?? result.count
        result.insert(section, at: at)
        return result
    }

    /// The order with `section` taken out and put at `index` (counted once it is out), held to the list.
    func moved(_ section: Section, toIndex index: Int) -> [Section] {
        var result = order.filter { $0 != section }
        result.insert(section, at: min(max(index, 0), result.count))
        return result
    }

    /// The longest word of a section title, and its font (PhotoPanel's header Text): the panel never goes narrower than
    /// this word needs, so titles wrap by whole words and no word is split.
    static let longestTitleWord = "Licensing"
    static let titleFontSize: CGFloat = 11
    /// Everything on a header row besides the title: the panel's padding (12 each side, 6 trailing), the chevron (10),
    /// the section symbol (16), the grip (18) and the four 6-point gaps.
    static let headerChrome: CGFloat = 12 + 12 + 6 + 10 + 16 + 18 + 4 * 6
    /// Breathing room past the word, so rounding never pushes its last letter onto a line of its own.
    static let titleSlack: CGFloat = 3

    static let titleWordWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: titleFontSize, weight: .semibold)
        return (longestTitleWord as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }()

    /// The narrowest the left panel goes (the right one keeps `EditPanel.clamped`'s 240).
    static let leastWidth: CGFloat = headerChrome + titleWordWidth + titleSlack

    static func clampedWidth(_ width: CGFloat, window: CGFloat) -> CGFloat {
        min(max(width, leastWidth), InfoColumnWidth.most(inWindow: window))
    }

    /// Live reorder: the row `from` has been dragged `offset` points; the index it now belongs at (`ReorderSlot`).
    static func target(forOffset offset: CGFloat, rowHeights: [CGFloat], from: Int) -> Int {
        ReorderSlot.target(forOffset: offset, rowHeights: rowHeights, from: from)
    }

    mutating func toggleCollapsed(_ section: Section) {
        if collapsed.contains(section) { collapsed.remove(section) } else { collapsed.insert(section) }
    }

    /// `open|order|collapsed`, the two lists comma separated.
    var encoded: String {
        "\(isOpen ? 1 : 0)|\(order.map(\.rawValue).joined(separator: ","))|\(collapsed.map(\.rawValue).sorted().joined(separator: ","))"
    }

    init(decoding text: String) {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "0" || parts[0] == "1" else { self.init(); return }
        let list = { (part: String) in part.split(separator: ",").map(String.init) }
        self.init(isOpen: parts[0] == "1", order: Self.tidied(list(parts[1])),
                  collapsed: Set(list(parts[2]).compactMap(Section.init(rawValue:))))
    }
}
