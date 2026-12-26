import AppKit
import SwiftUI
import XCTest

@MainActor
final class AppKitToolTipTests: XCTestCase {
    /// An offscreen window that is never ordered in.
    private func toolTips<V: View>(_ view: V) -> [String] {
        let host = NSHostingView(rootView: view.frame(width: 100, height: 100))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        func walk(_ view: NSView) -> [String] { (view.toolTip.map { [$0] } ?? []) + view.subviews.flatMap(walk) }
        return walk(host)
    }

    private var button: some View { Button {} label: { Image(systemName: "scope") }.buttonStyle(.plain) }

    func testHelpAndHoverMessageLayAnAppKitToolTip() {
        XCTAssertEqual(toolTips(button.hoverMessage("Scope")), ["Scope"])
        XCTAssertEqual(toolTips(button.help("Literal")), ["Literal"])
    }

    func testEmptyTextHasNoToolTip() {
        XCTAssertEqual(toolTips(button.hoverMessage("")), [])
    }
}
