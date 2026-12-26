//
//  BeepGuard.swift
//  LightTable
//
//  Keeps the off-screen checks silent, and counts what would have made a sound. Installed only by the checks (and their
//  tests); in normal use the app keeps AppKit's own behaviour, beeping only for keys it does not support.
//
//  Two hooks. A key nothing handles ends at `noResponder(for: keyDown)`, on the window (NSWindow's own) or the
//  application (NSResponder's), which calls NSBeep: while swallowing, that is dropped and counted as `swallowed`.
//  And NSBeep itself, which AppKit also calls from inside (a text view at its end, a shortcut it refuses): its sound
//  goes through AppKit's stub for AudioServicesPlayAlertSound, whose GOT slot is pointed at a counter, so every such
//  call is counted as `beeps` and, while swallowing, makes no sound. The slot is found by reading NSBeep's own
//  instructions and is changed only when it holds exactly AudioServicesPlayAlertSound; on any other macOS layout
//  nothing is changed and `nsBeepHooked` stays false, which the navigation check treats as a failure.
//

import AppKit
import Darwin
import ObjectiveC

@MainActor
enum BeepGuard {
    /// Swallow unhandled keys, and silence NSBeep, instead of letting either make a sound.
    static var swallowing = false { didSet { silent = swallowing } }
    /// NSBeep calls that would have played the alert sound.
    static var beeps: Int { nsBeepCalls }
    /// Unhandled keys swallowed before they reached NSBeep.
    private(set) static var swallowed = 0
    /// Whether NSBeep's sound is hooked on this macOS.
    private(set) static var nsBeepHooked = false
    private static var installed = false

    nonisolated(unsafe) private static var nsBeepCalls = 0
    nonisolated(unsafe) private static var silent = false
    nonisolated(unsafe) private static var playAlert: (@convention(c) (UInt32) -> Void)?

    static func reset() { nsBeepCalls = 0; swallowed = 0 }

    static func install() {
        guard !installed else { return }
        installed = true
        for type in [NSResponder.self, NSWindow.self] as [AnyClass] { hook(type) }
        nsBeepHooked = hookNSBeep()
    }

    // MARK: Unhandled keys

    private typealias NoResponder = @convention(c) (AnyObject, Selector, Selector) -> Void

    private static func hook(_ type: AnyClass) {
        let selector = #selector(NSResponder.noResponder(for:))
        guard let method = class_getInstanceMethod(type, selector) else { return }
        // Inherited, and so already hooked on the superclass: hooking it again would count every key twice.
        if let parent = class_getSuperclass(type), let inherited = class_getInstanceMethod(parent, selector),
           method_getImplementation(inherited) == method_getImplementation(method) { return }
        let original = unsafeBitCast(method_getImplementation(method), to: NoResponder.self)
        let block: @convention(block) (AnyObject, Selector) -> Void = { object, event in
            if event == #selector(NSResponder.keyDown(with:)), MainActor.assumeIsolated({ BeepGuard.swallowing }) {
                MainActor.assumeIsolated { BeepGuard.swallowed += 1 }
                return
            }
            original(object, selector, event)
        }
        let implementation = imp_implementationWithBlock(block)
        // Added on the class itself first, so NSWindow's own override is the one replaced, not NSResponder's.
        if !class_addMethod(type, selector, implementation, method_getTypeEncoding(method)) {
            method_setImplementation(method, implementation)
        }
    }

    // MARK: NSBeep

    /// Told of each NSBeep as it happens, on the thread that beeped, so a check can say where.
    nonisolated(unsafe) static var onBeep: (() -> Void)?

    private static let counted: @convention(c) (UInt32) -> Void = { sound in
        BeepGuard.nsBeepCalls += 1
        BeepGuard.onBeep?()
        if !BeepGuard.silent { BeepGuard.playAlert?(sound) }
    }

    /// Without pointer-authentication bits, as an arm64 (not arm64e) process sees addresses.
    private static func address(_ p: UnsafeRawPointer?) -> UInt { UInt(bitPattern: p) & 0x0000_000F_FFFF_FFFF }

    /// The GOT slot of an auth stub, `adrp x17, P; add x17, x17, O; ldr x16, [x17]; braa x16, x17`, or nil.
    private static func slot(ofStub stub: UnsafePointer<UInt32>) -> UnsafeMutablePointer<UInt>? {
        let adrp = stub[0], add = stub[1]
        guard adrp & 0x9F00_001F == 0x9000_0011, add & 0xFFC0_03FF == 0x9100_0231,
              stub[2] == 0xF940_0230, stub[3] == 0xD71F_0A11 else { return nil }
        var pages = Int64((adrp >> 5) & 0x7FFFF) << 2 | Int64((adrp >> 29) & 3)
        if pages & (1 << 20) != 0 { pages -= 1 << 21 }
        let page = Int64(bitPattern: UInt64(address(stub) & ~0xFFF)) + (pages << 12)
        return UnsafeMutablePointer(bitPattern: UInt(page) + UInt((add >> 10) & 0xFFF))
    }

    private static func hookNSBeep() -> Bool {
        guard let alert = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AudioServicesPlayAlertSound"),
              let beep = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "NSBeep"),
              let code = UnsafePointer<UInt32>(bitPattern: address(beep)) else { return false }
        let target = address(alert)
        var found: UnsafeMutablePointer<UInt>?
        for i in 0..<80 where found == nil && code[i] & 0xFC00_0000 == 0x9400_0000 {
            var offset = Int(code[i] & 0x03FF_FFFF)
            if offset & (1 << 25) != 0 { offset -= 1 << 26 }
            if let slot = slot(ofStub: code + i + offset), slot.pointee & 0x0000_000F_FFFF_FFFF == target { found = slot }
        }
        guard let slot = found, slot.pointee == target else { return false }
        let page = vm_address_t(UInt(bitPattern: slot) & ~UInt(vm_page_size - 1))
        guard vm_protect(mach_task_self_, page, vm_size_t(vm_page_size), 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) == KERN_SUCCESS else { return false }
        playAlert = unsafeBitCast(target, to: (@convention(c) (UInt32) -> Void).self)
        slot.pointee = unsafeBitCast(counted, to: UInt.self)
        _ = vm_protect(mach_task_self_, page, vm_size_t(vm_page_size), 0, VM_PROT_READ)
        return slot.pointee == unsafeBitCast(counted, to: UInt.self)
    }
}
