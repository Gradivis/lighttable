//
//  CheckoutBanner.swift
//  LightTable
//
//  LOCAL-WB: on a checked-out photoshoot's screen, its lock state (Locked, in orange, while the RAW Workbench is
//  plugged in; Checked out, quietly, while it works from the Local RAW Workbench card or the card is out).
//  LOCAL-WB-UI: with a Sync Back… button always on it, enabled when both drives are in, and the one Sync Back ask
//  (SyncBackAsk) that this banner, Photoshoots' banner and the photoshoot's Settings share.
//

import AppKit
import SwiftUI

struct CheckoutBanner: View {
    let library: Library
    let shoot: Photoshoot
    /// Bumped when a drive comes or goes, so the lock is read again (and sidecar writes frozen or thawed with it).
    @State private var volumes = 0
    @State private var syncing: Photoshoot?
    @State private var notice: String?

    var body: some View {
        // A stack, not a Group, so the outcome's alert still shows once the sync back has hidden the banner.
        VStack(spacing: 0) { content }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in volumesChanged() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in volumesChanged() }
            .syncBackAsk(library: library, shoot: $syncing, notice: $notice)
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") { notice = nil } }
    }

    private func volumesChanged() {
        library.refreshCheckouts()
        volumes += 1
    }

    @ViewBuilder private var content: some View {
        let _ = volumes
        if let shown = library.checkoutShown(shoot) {
            let locked = shown == .locked
            let line = library.checkoutLock(shoot) ?? (shown == .onCard ? LocalWorkbenchWords.onCard : LocalWorkbenchWords.cardAway)
            let blocked = library.syncBackBlocked(shoot)
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: locked ? "lock.fill" : "externaldrive.connected.to.line.below").foregroundStyle(locked ? Color.orange : Color.secondary)
                Text(shown.badge).font(Theme.TypeScale.caption).fontWeight(.semibold)
                    .foregroundStyle(locked ? Color.orange : Color.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(locked ? Color.orange : Color.secondary.opacity(0.5)))
                Text(line).font(Theme.TypeScale.caption).fontWeight(locked ? .semibold : .regular)
                    .foregroundStyle(locked ? Color.primary : Color.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(LocalWorkbenchWords.syncBackButton) { syncing = shoot }
                    .disabled(blocked != nil)
                    .help(blocked ?? LocalWorkbenchWords.syncBackHelp)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(locked ? Color.orange.opacity(0.12) : Color.clear)
        }
    }
}

/// LOCAL-WB-UI: the one Sync Back ask, asked first, then Library.syncBack; its outcome (or why not) goes in `notice`.
struct SyncBackAsk: ViewModifier {
    let library: Library
    @Binding var shoot: Photoshoot?
    @Binding var notice: String?

    func body(content: Content) -> some View {
        content.alert(LocalWorkbenchWords.syncBack, isPresented: Binding(get: { shoot != nil }, set: { if !$0 { shoot = nil } }), presenting: shoot) { asked in
            Button("Sync Back") {
                Task {
                    do { notice = try await library.syncBack(asked).lines.joined(separator: " ") } catch {
                        notice = (error as? ToolError)?.message ?? error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            Text(LocalWorkbenchWords.syncBackAsk(asked.record.name))
        }
    }
}

extension View {
    func syncBackAsk(library: Library, shoot: Binding<Photoshoot?>, notice: Binding<String?>) -> some View {
        modifier(SyncBackAsk(library: library, shoot: shoot, notice: notice))
    }
}
