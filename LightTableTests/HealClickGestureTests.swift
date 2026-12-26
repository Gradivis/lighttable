//
//  HealClickGestureTests.swift
//  LightTableTests
//
//  HEAL-FIX: the loupe's gesture stack with the heal tool over it (HEAL-UX Q5), rebuilt here as OriginalLoupe builds it
//  (the views are not compiled into the tests): the tool's zero-distance drag in an overlay, then the loupe's own
//  click-to-zoom tap and drag-to-pan on the view around it. A click is sent through AppKit's own event path to a
//  transparent window off every screen (as VersionUITests does), so nothing is seen and nothing takes focus.
//

import AppKit
import SwiftUI
import XCTest

@MainActor
final class HealClickGestureTests: XCTestCase {
    final class Counts {
        var toolChanged = 0
        var toolEnded = 0
        var loupeTap = 0
        var loupePan = 0
    }

    private struct Stack: View {
        let counts: Counts

        var body: some View {
            Color.gray
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { _ in counts.toolChanged += 1 }
                            .onEnded { _ in counts.toolEnded += 1 })
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { _ in counts.loupeTap += 1 })
                .gesture(DragGesture(minimumDistance: 4).onChanged { _ in counts.loupePan += 1 })
        }
    }

    /// An AppKit view over the picture that never takes a click (the loupe's ScrollCatcher and PointerTracker).
    private struct ClickThrough: NSViewRepresentable {
        final class Through: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
        func makeNSView(context: Context) -> Through { Through() }
        func updateNSView(_ view: Through, context: Context) {}
    }

    /// Stands in for HealToolModel: `isDragging` is observed and flips at the press and the release.
    @Observable final class Tool {
        var isDragging = false
        @ObservationIgnored var ended = 0
        @ObservationIgnored var lost = 0
    }

    /// The heal overlay as HealOverlay builds it: the canvases, the hit area with hover, drag, context menu, and the bars.
    private struct Overlay: View {
        let tool: Tool
        @State private var hover: CGPoint?
        @State private var grabbed = false

        var body: some View {
            ZStack {
                Canvas { _, _ in }.allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in if case .active(let at) = phase { hover = at } else { hover = nil } }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { _ in if !grabbed { grabbed = true; tool.isDragging = true } }
                        .onEnded { _ in grabbed = false; tool.isDragging = false; tool.ended += 1 })
                    .contextMenu { Button("Delete") {} }
                    .accessibilityLabel("Heal")
                VStack { HStack { Text(" ").allowsHitTesting(false); Spacer(minLength: 0) }; Spacer(minLength: 0) }.padding(8)
                VStack { Spacer(minLength: 0); HStack { Button("Next") {} }.padding(6).background(.ultraThinMaterial) }.padding(8)
            }
            .onDisappear { if grabbed { tool.lost += 1 }; grabbed = false }
        }
    }

    /// OriginalLoupe's picture with the heal tool over it (HEAL-UX-e): the render task keyed by the tool's drag,
    /// `.id(rendered)`, the zoomable picture's gestures and overlays, the outer context menu and padding.
    private struct Loupe: View {
        let tool: Tool
        let counts: Counts
        /// The photo has edits: a restarted render keeps the last picture (no edits: it is cleared until the new one lands).
        let edited: Bool
        /// HEAL-FIX: the render key counts the heal tool's drag (c406874) or not (1cd442c).
        let keyCountsHealDrag: Bool
        @State private var picture: Int? = 0

        var body: some View {
            let rendered = picture != nil
            Group {
                zoomable(heals: rendered).id(rendered)
            }
            .contextMenu { Button("Duplicate") {} }
            .padding(16)
            .task(id: keyCountsHealDrag ? tool.isDragging : false) {
                if !edited, picture != nil { picture = nil }
                try? await Task.sleep(for: .milliseconds(20))
                if !Task.isCancelled { picture = (picture ?? 0) + 1 }
            }
        }

        private func zoomable(heals: Bool) -> some View {
            Color.gray
                .overlay { if heals { Overlay(tool: tool) } }
                .contentShape(Rectangle())
                .pointerStyle(.default)
                .gesture(SpatialTapGesture().onEnded { _ in counts.loupeTap += 1 })
                .gesture(DragGesture(minimumDistance: 4).onChanged { _ in counts.loupePan += 1 })
                .overlay { ClickThrough() }
                .simultaneousGesture(MagnifyGesture().onChanged { _ in })
                .overlay { ClickThrough() }
                .transition(.opacity)
        }
    }

    private func clickLoupe(edited: Bool, keyCountsHealDrag: Bool) -> (tool: Tool, counts: Counts) {
        _ = NSApplication.shared
        let (tool, counts) = (Tool(), Counts())
        let window = hosted(Loupe(tool: tool, counts: counts, edited: edited, keyCountsHealDrag: keyCountsHealDrag), width: 300, height: 200)
        defer { window.close() }
        click(window, at: CGPoint(x: 150, y: 100))
        print("HEAL-FIX loupe edited \(edited) key counts heal drag \(keyCountsHealDrag): ended \(tool.ended), lost \(tool.lost), tap \(counts.loupeTap)")
        return (tool, counts)
    }

    func testOnTheLoupesStackAClickReachesTheHealToolWithAndWithoutEdits() {
        for edited in [false, true] {
            let (tool, counts) = clickLoupe(edited: edited, keyCountsHealDrag: false)
            XCTAssertEqual(tool.ended, 1, "edited \(edited): the release reached the tool")
            XCTAssertEqual(tool.lost, 0)
            XCTAssertEqual(counts.loupeTap, 0)
        }
    }

    /// c406874's render key, recorded for comparison (printed, not asserted: it is the old behaviour).
    func testTheOldRenderKeyOnTheLoupesStack() {
        for edited in [false, true] { _ = clickLoupe(edited: edited, keyCountsHealDrag: true) }
    }

    private func hosted(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return window
    }

    private func click(_ window: NSWindow, at point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    func testAClickOnTheHealToolReachesTheToolNotTheLoupesZoom() {
        _ = NSApplication.shared
        let counts = Counts()
        let window = hosted(Stack(counts: counts), width: 300, height: 200)
        defer { window.close() }
        click(window, at: CGPoint(x: 150, y: 100))
        print("HEAL-FIX gestures: tool changed \(counts.toolChanged) ended \(counts.toolEnded), loupe tap \(counts.loupeTap) pan \(counts.loupePan)")
        XCTAssertGreaterThan(counts.toolChanged, 0, "the press reached the tool")
        XCTAssertEqual(counts.toolEnded, 1, "the release reached the tool")
        XCTAssertEqual(counts.loupeTap, 0, "the loupe did not also take the click as a zoom")
    }
}
