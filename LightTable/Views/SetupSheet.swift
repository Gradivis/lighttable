//
//  SetupSheet.swift
//  LightTable
//
//  W1: the Setup sheet over the main window, one step per page, and the Home line shown
//  after Set Up Later. The steps' rules and every write are in Setup.swift; this view only shows them. Return is
//  Continue (Finish on the last step), Esc is Back (Set Up Later on Welcome).
//

import AppKit
import SwiftUI

struct SetupSheet: View {
    @Bindable var centre: SetupCentre
    let library: Library
    let onFinish: (String) -> Void

    /// The folder picker; a check can put a fake one here so no real picker opens.
    static var choose: @MainActor (String) -> URL? = { message in
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }
    static var disk = SetupDisk.live

    @State private var check: SetupFolderCheck?
    @State private var checkAgain = 0
    @State private var finishing = false
    @State private var failure: String?
    @AccessibilityFocusState private var problemFocused: Bool

    private var step: SetupStep { centre.step }
    private var home: URL { Self.disk.home }

    /// The folder the step on screen checks, nil on steps without one.
    private var folder: URL? {
        switch step {
        case .finals: centre.draft.finalsFolder(home: home)
        case .workbench: centre.draft.workbenchFolder(home: home)
        case .clients: centre.draft.clients
        default: nil
        }
    }

    private var canContinue: Bool { !finishing && SetupChecks.canContinue(step, draft: centre.draft, check: check) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                stepList
                Rectangle().fill(Theme.hairline).frame(width: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(step.number).font(Theme.TypeScale.small).foregroundStyle(.secondary)
                        Text(SetupWords.title(step)).font(Theme.TypeScale.sheetTitle).accessibilityAddTraits(.isHeader)
                        Text(SetupWords.lead(step)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        page
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            footer
        }
        .frame(minWidth: 720, minHeight: 520)
        .interactiveDismissDisabled()
        .task(id: "\(step.rawValue)|\(folder?.path ?? "")|\(checkAgain)") { await runCheck() }
        .navigationTag("sheet.setup")
    }

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(SetupWords.sheetTitle).font(Theme.TypeScale.headline).padding(.bottom, 8)
            ForEach(SetupStep.allCases) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.rawValue < step.rawValue ? "checkmark.circle.fill" : item == step ? "circle.inset.filled" : "circle")
                        .foregroundStyle(item.rawValue <= step.rawValue ? Theme.accent : Color.secondary)
                    Text(SetupWords.stepName(item)).fontWeight(item == step ? .semibold : .regular)
                    if item.skippable { Text(SetupWords.optional).font(Theme.TypeScale.small).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(item == step ? .isSelected : [])
            }
            Spacer()
        }
        .padding(20)
        .frame(width: 190, alignment: .leading)
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome:
            Text("Card \u{2192} \(RawWorkbench.name) \u{2192} Finals \u{2192} Gallery").font(Theme.TypeScale.body)
                .accessibilityLabel("Card, then \(RawWorkbench.name), then Finals, then Gallery")
            Text(SetupWords.welcomeNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        case .you: youPage
        case .finals:
            folderCard(SetupWords.finalsName, chosen: centre.draft.finals != nil, choose: chooseFinals, reset: { centre.draft.finals = nil })
            Text(SetupWords.finalsNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        case .workbench:
            folderCard(RawWorkbench.locationRow, chosen: centre.draft.workbench != nil, choose: chooseWorkbench, reset: { centre.draft.workbench = nil })
            VStack(alignment: .leading, spacing: 4) {
                Text("\(SetupWords.thisMac): \(SetupWords.thisMacNote)")
                Text("\(SetupWords.externalDrive): \(SetupWords.externalNote)")
            }
            .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        case .clients:
            if centre.draft.clients == nil {
                HStack {
                    Text(SetupWords.clientsNone).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(SetupWords.choose, action: chooseClients)
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            } else {
                folderCard(SetupWords.clientsName, chosen: true, choose: chooseClients, reset: { centre.draft.clients = nil })
                Text(SetupWords.clientsNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
        case .done: donePage
        }
    }

    private var youPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SetupWords.nameLabel).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            TextField(SetupWords.namePlaceholder, text: $centre.draft.personaName)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(SetupWords.nameLabel)
            if let problem = centre.draft.nameProblem {
                Label(problem, systemImage: "info.circle").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            Text(SetupWords.accentLabel).font(Theme.TypeScale.caption).foregroundStyle(.secondary).padding(.top, 6)
            HStack(spacing: 8) {
                ForEach(Array(SetupWords.accents.enumerated()), id: \.offset) { index, hex in
                    let chosen = centre.draft.accentHex == hex
                    Button { centre.draft.accentHex = hex } label: {
                        Circle().fill(Color(hex: hex) ?? Theme.accent).frame(width: 22, height: 22)
                            .overlay(Circle().stroke(chosen ? Color.primary : .clear, lineWidth: 2).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Colour \(index + 1)")
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            Text(SetupWords.youNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var donePage: some View {
        let draft = centre.draft
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                summary("Persona", draft.cleanName)
                summary("Finals", RawWorkbench.shortPath(draft.finalsFolder(home: home), home: home))
                summary(RawWorkbench.name, RawWorkbench.shortPath(draft.workbenchFolder(home: home), home: home))
                summary(SetupWords.clientsName, draft.clients.map { RawWorkbench.shortPath($0, home: home) } ?? SetupWords.skipped)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(SetupWords.nextTitle).font(Theme.TypeScale.headline)
                ForEach(SetupWords.nextSteps, id: \.self) { Label($0, systemImage: "square") }
            }
            Toggle(isOn: $centre.draft.keepExamplePhotoshoots) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(SetupWords.keepExamples)
                    Text(SetupWords.keepExamplesNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($problemFocused)
            }
        }
    }

    private func summary(_ label: String, _ value: String) -> some View {
        Text(SetupWords.summary(label, value)).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
    }

    private func folderCard(_ label: String, chosen: Bool, choose: @escaping () -> Void, reset: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(folder.map { RawWorkbench.shortPath($0, home: home) } ?? "").font(.system(.body, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(SetupWords.choose, action: choose)
            }
            if chosen, step != .clients { Button(SetupWords.useSuggested, action: reset).buttonStyle(.link) }
            if chosen, step == .clients { Button(SetupWords.noClients, action: reset).buttonStyle(.link) }
            checkLines
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder private var checkLines: some View {
        if let check {
            if let problem = check.problem {
                VStack(alignment: .leading, spacing: 6) {
                    Label(SetupWords.problem(problem, folder: folderName), systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityFocused($problemFocused)
                    if case .offline = problem {
                        HStack {
                            Button(SetupWords.checkAgain) { checkAgain += 1 }
                            if step == .workbench { Button(RawWorkbench.useDefault) { centre.draft.workbench = nil } }
                        }
                    }
                }
            } else {
                Label(check.notes.contains(.willBeMade) ? SetupWords.willBeMade : SetupWords.canBeUsed, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            ForEach(Array(check.notes.enumerated()), id: \.offset) { _, note in
                if let text = noteText(note, free: check.free) {
                    Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            if step == .workbench, check.isFine, let free = check.free, !check.notes.contains(where: { if case .lowSpace = $0 { true } else { false } }) {
                Text(SetupWords.space(free: Self.bytes(free))).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
        } else if folder != nil {
            Label(SetupWords.checking, systemImage: "hourglass").foregroundStyle(.secondary)
        }
    }

    private var folderName: String {
        switch step {
        case .finals: SetupWords.finalsName
        case .workbench: RawWorkbench.name
        default: SetupWords.clientsName
        }
    }

    private func noteText(_ note: SetupFolderCheck.Note, free: Int64?) -> String? {
        switch note {
        case .willBeMade: nil
        case let .lowSpace(free): SetupWords.lowSpace(free: Self.bytes(free), typical: Self.bytes(SetupChecks.typicalPhotoshoot))
        case .sameDriveAsVault: SetupWords.sameDriveAsVault
        case let .hasPhotoFolders(count): SetupWords.hasPhotos(count)
        case .inICloud: SetupWords.inICloud
        }
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    private var footer: some View {
        HStack {
            if step == .welcome {
                Button(SetupWords.later) { centre.later() }.keyboardShortcut(.cancelAction).disabled(finishing)
            } else {
                Button(SetupWords.later) { centre.later() }.disabled(finishing)
            }
            Spacer()
            if let previous = step.previous {
                Button(SetupWords.back) { go(previous) }.keyboardShortcut(.cancelAction).disabled(finishing)
            }
            if step.skippable, centre.draft.clients == nil, let next = step.next {
                Button(SetupWords.skip) { go(next) }
            }
            if step == .done {
                Button(SetupWords.finish, action: finish).keyboardShortcut(.defaultAction).disabled(finishing)
            } else if let next = step.next {
                Button(SetupWords.next) { go(next) }.keyboardShortcut(.defaultAction).disabled(!canContinue)
            }
        }
        .padding(16)
    }

    private func go(_ to: SetupStep) {
        failure = nil
        withAnimation(nil) { centre.step = to }
    }

    private func runCheck() async {
        check = nil
        guard let folder else { return }
        let disk = Self.disk, vault = library.places.photographyVault?.path, step = step
        let found = await Task.detached(priority: .userInitiated) { () -> SetupFolderCheck in
            switch step {
            case .finals: SetupChecks.finals(folder, disk: disk)
            case .workbench: SetupChecks.workbench(folder, vault: vault, disk: disk)
            default: SetupChecks.clients(folder, disk: disk)
            }
        }.value
        guard !Task.isCancelled else { return }
        check = found
        if found.problem != nil { problemFocused = true }
    }

    private func pick(_ message: String) -> URL? { Self.choose(message) }

    private func chooseFinals() {
        if let url = pick("Choose the folder your finished photos go in. Nothing in it is moved or renamed.") { centre.draft.finals = url }
    }

    private func chooseWorkbench() {
        if let url = pick("Choose where the \(RawWorkbench.name) goes: a folder on this Mac or on a drive plugged into it.") { centre.draft.workbench = url }
    }

    private func chooseClients() {
        if let url = pick("Choose the folder LightTable makes one folder per client in.") { centre.draft.clients = url }
    }

    private func finish() {
        finishing = true
        failure = nil
        let draft = centre.draft, disk = Self.disk, vault = library.places.photographyVault?.path
        Task {
            defer { finishing = false }
            if let problem = await Task.detached(priority: .userInitiated, operation: { SetupApply.recheck(draft, vault: vault, disk: disk) }).value {
                failure = problem.message
                problemFocused = true
                return
            }
            let made = SetupApply.apply(draft, personas: library.personas, places: library.places, preferences: library.preferences,
                                        disk: disk, makeFolder: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) })
            switch made {
            case let .success(id):
                // Set even when unchanged, so every persona list is drawn again without the example personas.
                library.showDemo = draft.keepExamplePhotoshoots
                centre.finished()
                onFinish(id)
            case let .failure(problem):
                failure = problem.message
                problemFocused = true
            }
        }
    }
}

/// W1: the line at the top of Home after Set Up Later, until Setup is finished or the line hidden.
struct SetupHomeLine: View {
    @Bindable var centre: SetupCentre
    let library: Library

    var body: some View {
        if centre.record.showsHomeLine, !centre.showing {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars")
                Text(SetupWords.homeLine).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(SetupWords.continueSetup) { centre.open(library: library) }
                Button(SetupWords.hide) { centre.hideHomeLine() }.buttonStyle(.link)
            }
            .font(Theme.TypeScale.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.accent.opacity(0.12))
            .accessibilityElement(children: .contain)
            .navigationTag("banner.setup")
        }
    }
}
