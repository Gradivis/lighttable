import CoreGraphics
import Foundation

/// The two short lists under the sidebar's main items, and the status word a gallery card carries.
enum SidebarRecents {
    static let limit = 5
    /// The menu's width: full, or icons only while a photo is open in the editor (FB2).
    static let fullWidth: CGFloat = 196
    static let compactWidth: CGFloat = 56
    static func menuWidth(compact: Bool) -> CGFloat { compact ? compactWidth : fullWidth }
    /// STAGE1: icons only on a photoshoot's screen (its stage timeline beside it) and while a photo is open; full elsewhere.
    static func compact(on screen: Screen, loupeOpen: Bool) -> Bool {
        if case .photoshoot = screen { return true }
        return loupeOpen
    }
    static let noPhotoshoots = "No recent photoshoots"
    static let noGalleries = "No recent galleries"

    struct Row: Equatable, Identifiable {
        let id: URL
        let name: String
        /// The photoshoot's last update, for the quiet line under its name (nil for a gallery row).
        var date: Date?
    }

    /// The quiet line under a photoshoot's name: Today, Yesterday, else the day and month (with the year once it is not this one).
    static func dateLine(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy")
        return formatter.string(from: date)
    }

    /// The date a gallery sorts by: when it was published, or for a gallery published before that was recorded, the
    /// sidecar's last change.
    static func date(publishedAt: Date?, fileDate: Date?) -> Date { publishedAt ?? fileDate ?? .distantPast }

    /// A gallery as the list sees it.
    struct GalleryFact {
        let id: URL
        let name: String
        let state: PublishState
        let date: Date
    }

    /// The last five photoshoots created or edited, latest update first (the Photoshoots page's own order).
    static func photoshoots(_ shoots: [Photoshoot], updated: (Photoshoot) -> Date) -> [Row] {
        PhotoshootSort.latest.sorted(shoots, updated: updated).prefix(limit)
            .map { Row(id: $0.id, name: $0.record.name, date: updated($0)) }
    }

    /// The last five published galleries (Live or on dev), most recent first; ties fall back to the name.
    static func galleries(_ facts: [GalleryFact]) -> [Row] {
        facts.filter { $0.state != .draft }
            .sorted { a, b in
                a.date == b.date ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.date > b.date
            }
            .prefix(limit)
            .map { Row(id: $0.id, name: $0.name) }
    }
}

extension PublishState {
    /// What a gallery card says about where the gallery is. Unlike the chip elsewhere, an offline gallery says so.
    var cardStatus: String {
        switch self {
        case .live: "Live"
        case .dev: "Dev preview"
        case .draft: "Not live"
        }
    }
}
