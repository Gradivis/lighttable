//
//  WorkbenchAwayBanner.swift
//  LightTable
//
//  Slice 2a-UI-1: the line at the top of a photoshoot while its RAW Workbench is not connected, with a button to
//  designate a temporary working folder (TemporaryWorkingFolder.swift). Shows the choice only; it lists nothing.
//

import AppKit
import SwiftUI

struct WorkbenchAwayBanner: View {
    let library: Library
    let shoot: Photoshoot
    @State private var notice: String?
    /// Bumped after a pick so the body re-reads the choice (the Library's record is not observed).
    @State private var recorded = 0

    typealias Display = WorkbenchAwayState

    static let line = "The RAW Workbench is not connected."
    static let chooseButton = "Use a temporary working folder"
    static let anotherButton = "Choose another folder"
    static let prompt = "Use this folder"

    static func state(away: Bool, demo: Bool, chosen: URL?) -> Display {
        WorkbenchAwayState.of(away: away, demo: demo, chosen: chosen)
    }

    /// The folder picker; the model only takes the chosen URL, so the tests need no panel.
    static var chooseFolder: @MainActor () -> URL? = {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    var body: some View {
        let _ = recorded
        let state = Self.state(away: library.workbenchAway(shoot), demo: shoot.isDemo,
                               chosen: library.temporaryWorkingFolders.folder(for: shoot))
        if state != .hidden {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange)
                    Text(headline(state)).font(Theme.TypeScale.caption).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    Button(state == .noneChosen ? Self.chooseButton : Self.anotherButton) { pick() }
                }
                if let notice {
                    Text(notice).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12))
        }
    }

    private func headline(_ state: Display) -> String {
        if case .chosen(let folder) = state { return "Working in a temporary folder: \(RawWorkbench.shortPath(folder))" }
        return Self.line
    }

    private func pick() {
        guard let folder = Self.chooseFolder() else { return }
        notice = library.chooseTemporaryWorkingFolder(shoot, folder: folder)
        recorded += 1
    }
}
