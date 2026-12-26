//
//  IsolatedRunGuardTests.swift
//  LightTableTests
//
//  The refuse-to-start decision: the isolated copy must not run without its data
//  root. Only the pure decision is tested; nothing launches or exits a process.
//

import XCTest

final class IsolatedRunGuardTests: XCTestCase {
    private let isolated = "com.hyperhumans.lighttable.isolated"

    func testTheIsolatedCopyWithoutADataRootMustRefuse() {
        XCTAssertTrue(IsolatedRun.mustRefuse(bundleID: isolated, dataRoot: nil))
        XCTAssertTrue(IsolatedRun.mustRefuse(bundleID: isolated, dataRoot: ""))
    }

    func testTheIsolatedCopyWithADataRootMayStart() {
        XCTAssertFalse(IsolatedRun.mustRefuse(bundleID: isolated, dataRoot: "/tmp/lt-root"))
    }

    func testAnyOtherBundleIsNeverRefused() {
        for id: String? in ["com.hyperhumans.lighttable", "com.hyperhumans.lighttable.debug", nil] {
            for root: String? in [nil, "", "/tmp/lt-root"] {
                XCTAssertFalse(IsolatedRun.mustRefuse(bundleID: id, dataRoot: root), "\(id ?? "nil") / \(root ?? "nil")")
            }
        }
    }

    func testTheTestHostIsNotRefused() {
        let host = Bundle.main.bundleIdentifier
        XCTAssertNotEqual(host, isolated)
        XCTAssertFalse(IsolatedRun.mustRefuse(bundleID: host, dataRoot: nil))
    }
}
