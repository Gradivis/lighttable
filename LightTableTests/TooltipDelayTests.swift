import XCTest

final class TooltipDelayTests: XCTestCase {
    func testRegisteredDelayIsReadBackAndNeverPersisted() throws {
        let suiteName = "lt-tooltip-test-" + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }

        TooltipDelay.register(in: suite)

        XCTAssertEqual(suite.integer(forKey: TooltipDelay.key), 400)
        let persisted = suite.persistentDomain(forName: suiteName)
        XCTAssertTrue(persisted == nil || persisted?[TooltipDelay.key] == nil)
    }

    func testDelayIsInASensibleRange() {
        XCTAssertGreaterThanOrEqual(TooltipDelay.milliseconds, 200)
        XCTAssertLessThanOrEqual(TooltipDelay.milliseconds, 800)
    }
}
