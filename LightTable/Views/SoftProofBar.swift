//
//  SoftProofBar.swift
//  LightTable
//
//  SP1: while Soft Proof is on, this strip in the accent colour lies over the top of the loupe's picture (drawn over it,
//  so nothing moves), saying so and holding the proof's settings: profile, intent, black point compensation, paper and
//  ink, gamut warning. Settings only change the view (SoftProofModel); nothing here reaches the edit.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SoftProofBar: View {
    @Bindable var model: SoftProofModel

    var body: some View {
        HStack(spacing: 10) {
            Label(SoftProofWords.notice, systemImage: "printer.fill")
                .font(.system(size: 11, weight: .bold))
                .fixedSize()
                .hoverMessage(SoftProofWords.viewOnly)
            Menu {
                Button(SoftProofWords.genericProfile) { model.useGenericProfile() }
                Divider()
                Button(SoftProofWords.chooseProfile) { chooseProfile() }
            } label: {
                Text(profileLabel).lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .hoverMessage(SoftProofWords.profileHelp)
            // Every control in sight where the picture is wide enough; else intent and switches fold into one menu.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { options }
                Menu(SoftProofWords.options) {
                    Picker(SoftProofWords.title, selection: $model.settings.intent) {
                        ForEach(ProofIntent.allCases, id: \.self) { Text(SoftProofWords.intentName($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle(SoftProofWords.blackPoint, isOn: $model.settings.blackPointCompensation)
                        .disabled(model.settings.intent != .relative)
                    Toggle(SoftProofWords.paperInk, isOn: $model.settings.simulatePaperInk)
                    Toggle(SoftProofWords.gamutWarning, isOn: $model.settings.gamutWarning)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").lineLimit(1).truncationMode(.tail)
                    .hoverMessage(problem)
            }
            Spacer(minLength: 0)
            Button { model.isOn = false } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                .buttonStyle(.plain)
                .hoverMessage(SoftProofWords.turnOff)
                .accessibilityLabel(SoftProofWords.turnOff)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.system(size: 11))
        .foregroundStyle(.white)
        .focusable(false)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var options: some View {
        Picker(SoftProofWords.title, selection: $model.settings.intent) {
            ForEach(ProofIntent.allCases, id: \.self) { Text(SoftProofWords.intentName($0)).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .hoverMessage(SoftProofWords.intentHelp)
        Toggle(SoftProofWords.blackPoint, isOn: $model.settings.blackPointCompensation)
            .disabled(model.settings.intent != .relative)
            .fixedSize()
            .hoverMessage(SoftProofWords.blackPointHelp)
        Toggle(SoftProofWords.paperInk, isOn: $model.settings.simulatePaperInk)
            .fixedSize()
            .hoverMessage(SoftProofWords.paperInkHelp)
        Toggle(SoftProofWords.gamutWarning, isOn: $model.settings.gamutWarning)
            .fixedSize()
            .hoverMessage(SoftProofWords.gamutWarningHelp)
    }

    private var profileLabel: String {
        model.settings.profilePath == nil ? SoftProofWords.genericProfile : model.transform?.profileName ?? model.settings.profile.lastPathComponent
    }

    private func chooseProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "icc"), .init(filenameExtension: "icm")].compactMap { $0 }
        panel.directoryURL = URL(fileURLWithPath: "/Library/ColorSync/Profiles")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.useProfile(at: url)
    }
}

/// The View menu's Soft Proof (⌘Y), for the loupe on screen; off where there is none.
struct SoftProofCommands: Commands {
    @FocusedValue(\.softProofCommand) private var command

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Toggle(SoftProofWords.menuItem, isOn: Binding(get: { command?.isOn == true }, set: { _ in command?.toggle() }))
                .keyboardShortcut("y")
                .disabled(command == nil)
        }
    }
}

struct SoftProofCommand {
    var toggle: () -> Void
    var isOn: Bool
}

struct SoftProofCommandKey: FocusedValueKey { typealias Value = SoftProofCommand }

extension FocusedValues {
    var softProofCommand: SoftProofCommand? {
        get { self[SoftProofCommandKey.self] }
        set { self[SoftProofCommandKey.self] = newValue }
    }
}
