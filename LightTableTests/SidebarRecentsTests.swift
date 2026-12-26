import XCTest

@MainActor
final class SidebarRecentsTests: XCTestCase {
    private func recentShoot(_ name: String) -> Photoshoot {
        let record = PhotoshootRecord(id: name, name: name, kind: .client, persona: "p", client: nil, created: Date(timeIntervalSince1970: 0),
                                      finalsPath: "", photoDumpPath: "", backups: [], galleries: [])
        return Photoshoot(folder: URL(fileURLWithPath: "/tmp/recents-\(name)"), record: record)
    }

    func testRecentPhotoshootsAreTheLatestFiveNewestFirst() {
        let shoots = (1...7).map { recentShoot("S\($0)") }
        let rows = SidebarRecents.photoshoots(shoots) { Date(timeIntervalSince1970: Double(Int($0.record.name.dropFirst())!)) }
        XCTAssertEqual(rows.map(\.name), ["S7", "S6", "S5", "S4", "S3"])
        XCTAssertEqual(SidebarRecents.photoshoots([]) { _ in .now }, [])
    }

    private func fact(_ name: String, _ state: PublishState, _ seconds: Double) -> SidebarRecents.GalleryFact {
        .init(id: URL(fileURLWithPath: "/tmp/recents-g-\(name)"), name: name, state: state, date: Date(timeIntervalSince1970: seconds))
    }

    func testLatestGalleriesAreOnlyPublishedOnesMostRecentFirstCappedAtFive() {
        var facts = (1...6).map { fact("G\($0)", .live, Double($0)) }
        facts.append(fact("Offline", .draft, 100))
        facts.append(fact("Preview", .dev, 3.5))
        let names = SidebarRecents.galleries(facts).map(\.name)
        XCTAssertEqual(names, ["G6", "G5", "G4", "Preview", "G3"])
    }

    func testGalleryDatePrefersThePublishDateAndFallsBackToTheFileDate() {
        let published = Date(timeIntervalSince1970: 10), file = Date(timeIntervalSince1970: 99)
        XCTAssertEqual(SidebarRecents.date(publishedAt: published, fileDate: file), published)
        XCTAssertEqual(SidebarRecents.date(publishedAt: nil, fileDate: file), file)
        XCTAssertEqual(SidebarRecents.date(publishedAt: nil, fileDate: nil), .distantPast)
    }

    func testAnEditedOlderGalleryDoesNotJumpAheadOfALaterPublish() {
        let early = SidebarRecents.date(publishedAt: Date(timeIntervalSince1970: 1), fileDate: Date(timeIntervalSince1970: 500))
        let late = SidebarRecents.date(publishedAt: Date(timeIntervalSince1970: 2), fileDate: Date(timeIntervalSince1970: 100))
        XCTAssertLessThan(early, late)
    }

    func testNoPublishedGalleryGivesAnEmptyList() {
        XCTAssertTrue(SidebarRecents.galleries([fact("A", .draft, 1)]).isEmpty)
        XCTAssertEqual(SidebarRecents.noGalleries, "No recent galleries")
        XCTAssertEqual(SidebarRecents.noPhotoshoots, "No recent photoshoots")
    }

    func testTheMenuIsNarrowOnlyWhileAPhotoIsOpenInTheEditor() {
        XCTAssertEqual(SidebarRecents.menuWidth(compact: false), SidebarRecents.fullWidth)
        XCTAssertEqual(SidebarRecents.menuWidth(compact: true), SidebarRecents.compactWidth)
        XCTAssertLessThan(SidebarRecents.compactWidth, SidebarRecents.fullWidth)
    }

    func testPhotoshootRowsCarryTheirUpdateDateForTheQuietLine() {
        let shoot = recentShoot("S1")
        let date = Date(timeIntervalSince1970: 1234)
        XCTAssertEqual(SidebarRecents.photoshoots([shoot]) { _ in date }.first?.date, date)
    }

    func testTheDateLineSaysTodayYesterdayThenTheDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
        let now = day(2026, 11, 30)
        func line(_ date: Date) -> String { SidebarRecents.dateLine(date, now: now, calendar: calendar, locale: locale) }
        XCTAssertEqual(line(day(2026, 11, 30)), "Today")
        XCTAssertEqual(line(day(2026, 11, 29)), "Yesterday")
        XCTAssertEqual(line(day(2026, 11, 3)), "3 Nov")
        XCTAssertEqual(line(day(2025, 11, 3)), "3 Nov 2025")
    }

    func testGalleryCardStatusNamesEveryState() {
        XCTAssertEqual(PublishState.live.cardStatus, "Live")
        XCTAssertEqual(PublishState.dev.cardStatus, "Dev preview")
        XCTAssertEqual(PublishState.draft.cardStatus, "Not live")
    }
}
