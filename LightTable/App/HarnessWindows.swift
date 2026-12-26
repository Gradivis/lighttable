//
//  HarnessWindows.swift
//  LightTable
//
//  Keeps every window of an off-screen harness (`--check-navigation`, `--snapshot`) off every screen and invisible,
//  and stops the run the moment one is not. Only ever installed in a harness process, whose windows are all its own;
//  the real app never calls it.
//
//  Why (2026-11-15): the check set its titled window's frame to -30000, -30000 and ordered it in, and AppKit's
//  `constrainFrameRect(_:to:)` pulled it back onto the bottom-left of the screen, where it flashed through its sheets
//  over the Dock while the user worked. So: the frame is never constrained, every window is transparent, ignores the
//  mouse, has no shadow or animation, sits below the desktop and out of Mission Control and window cycling, and a
//  watch fails the run (orders every window out, exits 3) if any window is visible, overlaps a screen, or the app
//  could activate.
//

#if DEBUG
import AppKit
import CoreGraphics

@MainActor
enum HarnessWindows {
    static let parking = NSPoint(x: -30000, y: -30000)
    private static var installed = false
    private static var keptClasses: Set<ObjectIdentifier> = []
    private static var watch: Timer?
    private static var policyWatch: NSKeyValueObservation?
    /// Held, since `NSRunningApplication.current` hands out a new object each time and an observed one must outlive its observer.
    private static let thisApp = NSRunningApplication.current

    /// Before any window exists (applicationWillFinishLaunching).
    static func install() {
        guard !installed else { return }
        installed = true
        NSApp.setActivationPolicy(.prohibited)
        refuseActivation()
        // Alpha 36: a guarded run was stopped once with the policy back at regular and nothing in the app setting it,
        // so a change now prints who made it (the guard still stops the run).
        policyWatch = thisApp.observe(\.activationPolicy, options: [.new]) { app, _ in
            print("Activation policy changed to \(app.activationPolicy.rawValue):\n"
                  + Thread.callStackSymbols.prefix(30).map { "    " + $0 }.joined(separator: "\n"))
        }
        // In memory only (the argument domain), so nothing is written to the app's defaults the real copy reads.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["NSAutomaticWindowAnimationsEnabled"] = false
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        keepFrames(in: NSWindow.self)
        hideOnOrdering()
        hideSheets()
    }

    static func hide(_ window: NSWindow) {
        keepFrames(in: type(of: window))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        if window.sheetParent == nil, overlapsAScreen(window.frame) { window.setFrameOrigin(parking) }
    }

    /// Fails the run at once if anything shows; then keeps checking five times a second until the process exits.
    static func startWatching(_ when: String) {
        stopIfShown(when)
        guard watch == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in MainActor.assumeIsolated { stopIfShown("while running") } }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .modalPanel)
        watch = timer
    }

    static func stopIfShown(_ when: String) {
        // The policy has been seen to turn regular with nothing in the process setting it (no setActivationPolicy call),
        // so it is put back; the run still stops if that fails or the app is active.
        if NSApp.activationPolicy() != .prohibited, !NSApp.isActive {
            print("Activation policy was \(NSApp.activationPolicy().rawValue) (\(when), \(NavigationCheck.doing)); put back to prohibited")
            NSApp.setActivationPolicy(.prohibited)
        }
        let found = problems()
        guard !found.isEmpty else { return }
        for window in NSApp.windows { window.orderOut(nil) }
        print("HARNESS WINDOW SHOWN (\(when), \(NavigationCheck.doing)), run stopped:\n  " + found.joined(separator: "\n  "))
        exit(3)
    }

    /// Everything that would let a person see or reach a harness window, from AppKit's view and the window server's.
    static func problems() -> [String] {
        var found: [String] = []
        if NSApp.activationPolicy() != .prohibited { found.append("the app could activate (policy \(NSApp.activationPolicy().rawValue))") }
        if NSApp.isActive { found.append("the app is active") }
        for window in NSApp.windows where window.isVisible {
            let name = "\(type(of: window)) #\(window.windowNumber)"
            if window.alphaValue != 0 { found.append("\(name) has alpha \(window.alphaValue)") }
            if !window.ignoresMouseEvents { found.append("\(name) takes the mouse") }
            if overlapsAScreen(window.frame) { found.append("\(name) at \(NSStringFromRect(window.frame)) overlaps a screen") }
        }
        let displays = displayBounds()
        for entry in serverWindows() where (entry[kCGWindowIsOnscreen as String] as? Bool) == true {
            let bounds = self.bounds(entry)
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1
            let number = entry[kCGWindowNumber as String] as? Int ?? 0
            if alpha != 0 { found.append("window server #\(number) has alpha \(alpha)") }
            if displays.contains(where: { !$0.intersection(bounds).isEmpty }) {
                found.append("window server #\(number) at \(NSStringFromRect(bounds)) overlaps a display")
            }
        }
        return found
    }

    /// The window server's frames for this process's windows, for the report.
    static func measured() -> [String] {
        serverWindows().map { entry in
            let onscreen = (entry[kCGWindowIsOnscreen as String] as? Bool) == true
            return "#\(entry[kCGWindowNumber as String] as? Int ?? 0) \(NSStringFromRect(bounds(entry))) alpha \(entry[kCGWindowAlpha as String] as? Double ?? -1) layer \(entry[kCGWindowLayer as String] as? Int ?? 0)\(onscreen ? " ordered in" : "")"
        }
    }

    // MARK: Hooks

    /// Anything asking to make the app activatable again is refused and named, so the run can finish.
    private static func refuseActivation() {
        let selector = #selector(NSApplication.setActivationPolicy(_:))
        guard let method = class_getInstanceMethod(type(of: NSApp!), selector) else { return }
        typealias SetPolicy = @convention(c) (NSApplication, Selector, Int) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: SetPolicy.self)
        let refuse: @convention(block) (NSApplication, Int) -> Bool = { app, policy in
            if policy == NSApplication.ActivationPolicy.prohibited.rawValue { return original(app, selector, policy) }
            print("Activation policy \(policy) refused, asked by:\n"
                  + Thread.callStackSymbols.dropFirst().prefix(30).map { "    " + $0 }.joined(separator: "\n"))
            return false
        }
        method_setImplementation(method, imp_implementationWithBlock(refuse))
    }

    private static func overlapsAScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { !$0.frame.intersection(frame).isEmpty }
    }

    private static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    private static func serverWindows() -> [[String: Any]] {
        let pid = ProcessInfo.processInfo.processIdentifier
        let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
    }

    private static func bounds(_ entry: [String: Any]) -> CGRect {
        guard let dictionary = entry[kCGWindowBounds as String] as? NSDictionary else { return .zero }
        return CGRect(dictionaryRepresentation: dictionary) ?? .zero
    }

    /// AppKit pulls a titled window back onto a screen when it is ordered in; this class (and every subclass met, in
    /// case it overrides) keeps the frame it is given.
    private static func keepFrames(in type: AnyClass) {
        guard keptClasses.insert(ObjectIdentifier(type)).inserted else { return }
        let selector = #selector(NSWindow.constrainFrameRect(_:to:))
        if let method = class_getInstanceMethod(type, selector) {
            let keep: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, frame, _ in frame }
            let implementation = imp_implementationWithBlock(keep)
            class_addMethod(type, selector, implementation, method_getTypeEncoding(method))
            if let own = class_getInstanceMethod(type, selector) { method_setImplementation(own, implementation) }
        }
        offScreenFrames(in: type)
    }

    /// Beginning a sheet moves its parent back onto a screen (so the sheet can be seen) by a path that never asks
    /// `constrainFrameRect`, and the sheet follows. So every frame setter keeps a window off every screen: a window
    /// is parked, a sheet placed at the top middle of its parent, as AppKit places it.
    static func offScreen(_ window: NSWindow, _ frame: NSRect) -> NSRect {
        // Ending a sheet moves the parent back by as much as beginning it moved it, so a parked parent would drift
        // further out with every sheet; it is held at the parking place instead.
        if window.sheetParent == nil, frame.minX < parking.x || frame.minY < parking.y { return NSRect(origin: parking, size: frame.size) }
        guard overlapsAScreen(frame) else { return frame }
        var moved = frame
        if let parent = window.sheetParent {
            moved.origin = NSPoint(x: parent.frame.midX - frame.width / 2, y: parent.frame.minY + parent.contentLayoutRect.maxY - frame.height)
            if overlapsAScreen(moved) { moved.origin = parking }
        } else {
            moved.origin = parking
        }
        return moved
    }

    private static func offScreenFrames(in type: AnyClass) {
        func wrap(_ selector: Selector, _ make: (IMP) -> Any) {
            guard let method = class_getInstanceMethod(type, selector) else { return }
            let implementation = imp_implementationWithBlock(make(method_getImplementation(method)))
            if !class_addMethod(type, selector, implementation, method_getTypeEncoding(method)) {
                method_setImplementation(method, implementation)
            }
        }
        wrap(#selector(NSWindow.setFrame(_:display:))) { old in
            typealias Set = @convention(c) (NSWindow, Selector, NSRect, Bool) -> Void
            let original = unsafeBitCast(old, to: Set.self)
            let block: @convention(block) (NSWindow, NSRect, Bool) -> Void = { window, frame, display in
                original(window, #selector(NSWindow.setFrame(_:display:)), MainActor.assumeIsolated { offScreen(window, frame) }, display)
            }
            return block
        }
        wrap(#selector(NSWindow.setFrame(_:display:animate:))) { old in
            typealias Set = @convention(c) (NSWindow, Selector, NSRect, Bool, Bool) -> Void
            let original = unsafeBitCast(old, to: Set.self)
            let block: @convention(block) (NSWindow, NSRect, Bool, Bool) -> Void = { window, frame, display, _ in
                original(window, #selector(NSWindow.setFrame(_:display:animate:)), MainActor.assumeIsolated { offScreen(window, frame) }, display, false)
            }
            return block
        }
        wrap(#selector(NSWindow.setFrameOrigin(_:))) { old in
            typealias Set = @convention(c) (NSWindow, Selector, NSPoint) -> Void
            let original = unsafeBitCast(old, to: Set.self)
            let block: @convention(block) (NSWindow, NSPoint) -> Void = { window, origin in
                let frame = MainActor.assumeIsolated { offScreen(window, NSRect(origin: origin, size: window.frame.size)) }
                original(window, #selector(NSWindow.setFrameOrigin(_:)), frame.origin)
            }
            return block
        }
        wrap(#selector(NSWindow.setFrameTopLeftPoint(_:))) { old in
            typealias Set = @convention(c) (NSWindow, Selector, NSPoint) -> Void
            let original = unsafeBitCast(old, to: Set.self)
            let block: @convention(block) (NSWindow, NSPoint) -> Void = { window, point in
                let size = window.frame.size
                let frame = MainActor.assumeIsolated { offScreen(window, NSRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height)) }
                original(window, #selector(NSWindow.setFrameTopLeftPoint(_:)), NSPoint(x: frame.minX, y: frame.maxY))
            }
            return block
        }
    }

    /// Every way into the window list (orderFront, makeKeyAndOrderFront, orderFrontRegardless) goes through
    /// `orderWindow:relativeTo:`; the window is hidden before it is ordered in and again after AppKit has placed it.
    private static func hideOnOrdering() {
        let selector = #selector(NSWindow.order(_:relativeTo:))
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Order = @convention(c) (NSWindow, Selector, NSWindow.OrderingMode, Int) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Order.self)
        let hiding: @convention(block) (NSWindow, NSWindow.OrderingMode, Int) -> Void = { window, mode, other in
            if mode != .out { MainActor.assumeIsolated { hide(window) } }
            original(window, selector, mode, other)
            if mode != .out { MainActor.assumeIsolated { hide(window) } }
        }
        method_setImplementation(method, imp_implementationWithBlock(hiding))
    }

    /// Sheets (SwiftUI's and alerts') are begun on their parent; hidden before they are shown.
    private static func hideSheets() {
        for selector in [#selector(NSWindow.beginSheet(_:completionHandler:)), #selector(NSWindow.beginCriticalSheet(_:completionHandler:))] {
            guard let method = class_getInstanceMethod(NSWindow.self, selector) else { continue }
            typealias Begin = @convention(c) (NSWindow, Selector, NSWindow, AnyObject?) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Begin.self)
            let hiding: @convention(block) (NSWindow, NSWindow, AnyObject?) -> Void = { parent, sheet, handler in
                MainActor.assumeIsolated { hide(sheet) }
                original(parent, selector, sheet, handler)
                MainActor.assumeIsolated { hide(sheet) }
            }
            method_setImplementation(method, imp_implementationWithBlock(hiding))
        }
    }
}
#endif
