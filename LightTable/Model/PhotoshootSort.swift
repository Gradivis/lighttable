import Foundation

/// How Home orders its photoshoot cards: latest update until another is chosen; the choice is remembered.
enum PhotoshootSort: String, CaseIterable, Hashable {
    case latest, name, shootDate

    static let initial: PhotoshootSort = .latest
    static let defaultsKey = "photoshootSort"

    var label: String {
        switch self {
        case .latest: "Latest update"
        case .name: "Name"
        case .shootDate: "Photoshoot date"
        }
    }

    /// `updated`: when each photoshoot last changed (its photoshoot.json). A photoshoot with no date of shoot sorts by its
    /// latest update among the dated ones; every order falls back to the name so it never jumps.
    func sorted(_ shoots: [Photoshoot], updated: (Photoshoot) -> Date) -> [Photoshoot] {
        func byName(_ a: Photoshoot, _ b: Photoshoot) -> Bool { a.record.name.localizedStandardCompare(b.record.name) == .orderedAscending }
        func key(_ s: Photoshoot) -> Date { ShootDay.date(s.record.shootDay) ?? updated(s) }
        return shoots.sorted { a, b in
            switch self {
            case .name: return byName(a, b)
            case .latest:
                let (x, y) = (updated(a), updated(b))
                return x == y ? byName(a, b) : x > y
            case .shootDate:
                let (x, y) = (key(a), key(b))
                return x == y ? byName(a, b) : x > y
            }
        }
    }
}

/// PIN1: up to four photoshoots kept at the top of Home whatever the order, in the order pinned.
/// Kept in preferences.json's `ui` map as `pinnedPhotoshoots`: a JSON list of photoshoot record ids, as text.
enum PhotoshootPins {
    static let key = "pinnedPhotoshoots"
    static let limit = 4
    // PLACEHOLDER WORDING: The user to change.
    static let pinLabel = "Pin Photoshoot to Top"
    static let unpinLabel = "Unpin Photoshoot"
    static let full = "Only four photoshoots can be pinned to the top. Unpin one of them first."

    /// Text that is not a JSON list of strings reads as no pins.
    static func ids(text: String?) -> [String] {
        guard let data = text?.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return list
    }

    static func text(_ ids: [String]) -> String {
        (try? JSONSerialization.data(withJSONObject: ids)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// The pinned ones first, in the order pinned, then the rest in the order given.
    static func ordered(_ shoots: [Photoshoot], pins: [String]) -> [Photoshoot] {
        let pinned = pins.compactMap { id in shoots.first { $0.record.id == id } }
        return pinned + shoots.filter { !pins.contains($0.record.id) }
    }

    /// The pins with `id` added last, or nil when four are pinned already. Pins of photoshoots no longer listed
    /// (`listed`) are dropped first, so they never hold a place.
    static func pinning(_ id: String, to pins: [String], listed: Set<String>) -> [String]? {
        let live = pins.filter(listed.contains)
        if live.contains(id) { return live }
        return live.count < limit ? live + [id] : nil
    }
}

/// A photoshoot's date of shoot, kept as `yyyy-MM-dd` text in its photoshoot.json (`shootDay`).
enum ShootDay {
    private static var calendar: Calendar {
        // Local, so a date picked in New Photoshoot is the day on the picker whatever the zone.
        Calendar(identifier: .gregorian)
    }

    static func date(_ day: String?) -> Date? {
        guard let day, day.count == 10 else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        return date.flatMap { string($0) == day ? $0 : nil }
    }

    static func string(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The day most files were captured on (the earliest of a tie), from camera dates as `yyyy-MM-dd`; invalid ones ignored.
    static func mostCommon(of days: [String]) -> String? {
        let valid = days.filter { date($0) != nil }
        let counts = Dictionary(grouping: valid, by: { $0 }).mapValues(\.count)
        return counts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
    }

    /// The most common capture day among up to `limit` files in a folder (its subfolders too); nil when none carries one.
    static func captured(in folder: URL, limit: Int = 200) -> String? {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsPackageDescendants]) else { return nil }
        var days: [String] = []
        var looked = 0
        for url in DotNamed.visible(walk) where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            looked += 1
            if let day = CaptureFacts.read(url).day { days.append(day) }
            if looked >= limit { break }
        }
        return mostCommon(of: days)
    }
}

/// Slice S8: the words and conversions of the photoshoot date row in a photoshoot's settings page.
enum ShootDayRow {
    static let notSet = "Not set"
    static let setButton = "Set date"
    static let clearButton = "Clear"
    static let clearHelp = "A cleared date is filled from the photos' capture dates at the next import"

    /// What the row shows for a record's day; an unreadable day counts as not set.
    static func shown(_ day: String?) -> String { ShootDay.date(day) == nil ? notSet : day ?? notSet }

    static func date(for day: String?) -> Date? { ShootDay.date(day) }

    static func picked(_ date: Date) -> String { ShootDay.string(date) }

    static func canClear(_ day: String?) -> Bool { ShootDay.date(day) != nil }
}
