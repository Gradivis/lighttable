//
//  RegistrationSheet.swift
//  LightTable
//
//  Alpha 56: Forget, Re-point and Relocate Originals, one sheet for the window, asked for
//  from a card's menu, a Settings tab or a line on Home (`Library.registrationAction`). Old and new paths and what was
//  found are shown before anything is changed; the buttons keep their places while a check runs.
//

import AppKit
import SwiftUI

struct RegistrationSheet: View {
    let library: Library
    let navigator: Navigator
    let action: Library.RegistrationAction
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var checking = false
    @State private var repoint: RepointCheck?
    @State private var relocate: RelocateCheck?
    @State private var problem: String?
    /// Alpha 67: the photoshoot just removed, for the optional step that follows in this sheet.
    @State private var removed: Photoshoot?

    var body: some View {
        Group {
            switch action {
            case .forget where removed != nil: DeleteFilesSheet(library: library, shoot: removed!, close: { dismiss() })
            case let .forget(r): forgetBody(r)
            case let .archive(id): archiveBody(id)
            case let .repoint(r): moveBody(title: "Re-point", now: r.path, apply: "Re-point",
                                           hint: "Choose the folder \(RegistrationWords.quoted(r.name)) is in now. Only LightTable's listing changes, once the \(r.kind == .photoshoot ? "photoshoot.json" : "gallery.json") there is checked to have the same id.")
            case let .relocate(id): moveBody(title: "Relocate Originals", now: library.photoshoot(id)?.record.photoDumpPath ?? "", apply: "Relocate",
                                             hint: "Choose the folder this photoshoot's originals are in now. The recorded originals are looked for there by name and size; only photoshoot.json's originals location changes.")
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func forgetBody(_ r: Registration) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(r.kind == .photoshoot ? "Remove This Photoshoot" : "Remove Gallery").font(Theme.TypeScale.pageTitle)
            Text(RegistrationWords.forgetQuestion(r)).fixedSize(horizontal: false, vertical: true)
            Text(r.path).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head).textSelection(.enabled)
            if r.kind == .gallery {
                // Shown so the design is visible; taking the online copy down is a later, live feature.
                HStack(spacing: 8) {
                    Toggle(RegistrationWords.takeDown, isOn: .constant(false)).disabled(true)
                    Text(RegistrationWords.notAvailable).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                }
            }
            Text(problem ?? " ").foregroundStyle(.red).font(Theme.TypeScale.caption).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove") {
                    let gallery = library.galleries.first { Library.pathKey($0.folder) == Library.pathKey(r.folder) }?.id
                    let shoot = library.photoshoots.first { Library.pathKey($0.folder) == Library.pathKey(r.folder) }
                    problem = library.forget(r)
                    guard problem == nil else { return }
                    leave(r, gallery: gallery)
                    if let shoot, !shoot.isDemo { removed = shoot } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Alpha 60: Archive only hides; the online takedown is shown, disabled, as Remove Gallery's is.
    private func archiveBody(_ id: Photoshoot.ID) -> some View {
        let shoot = library.photoshoot(id)
        return VStack(alignment: .leading, spacing: 14) {
            Text(ArchiveWords.title).font(Theme.TypeScale.pageTitle)
            Text(ArchiveWords.question(shoot.map { library.summary(of: $0).name } ?? id.lastPathComponent)).fixedSize(horizontal: false, vertical: true)
            Text(id.path).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head).textSelection(.enabled)
            HStack(spacing: 8) {
                Toggle(RegistrationWords.takeDown, isOn: .constant(false)).disabled(true)
                Text(RegistrationWords.notAvailable).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            Text(problem ?? " ").foregroundStyle(.red).font(Theme.TypeScale.caption).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Archive") {
                    guard let shoot else { problem = RegistrationWords.notListed; return }
                    checking = true
                    Task {
                        problem = await library.archive(shoot)
                        checking = false
                        guard problem == nil else { return }
                        if case let .photoshoot(at) = navigator.current, Library.pathKey(at) == Library.pathKey(id) { navigator.go(.home) }
                        dismiss()
                    }
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(checking)
            }
        }
    }

    private func moveBody(title: String, now: String, apply: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Theme.TypeScale.pageTitle)
            VStack(alignment: .leading, spacing: 4) {
                Text("Now").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                Text(now.isEmpty ? "None recorded" : now).lineLimit(2).truncationMode(.head).textSelection(.enabled)
                Text("New").font(Theme.TypeScale.caption).foregroundStyle(.secondary).padding(.top, 4)
                HStack {
                    Text(folder?.path ?? "Not chosen yet").lineLimit(2).truncationMode(.head).foregroundStyle(folder == nil ? .secondary : .primary)
                    Spacer()
                    Button("Choose\u{2026}") { choose(hint) }.disabled(checking)
                }
            }
            .font(Theme.TypeScale.body)
            // One fixed area for the check's outcome, so the buttons below never move.
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if checking {
                        Text("Checking\u{2026}")
                    } else if let lines = repoint?.lines ?? relocate?.lines {
                        ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                    } else {
                        Text(hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Theme.TypeScale.caption)
            .frame(height: 130)
            HStack {
                Button("Check") { Task { await check() } }.disabled(folder == nil || checking)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(apply) { applyChecked() }
                    .glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(checking || !(repoint?.canApply ?? relocate?.canApply ?? false))
            }
        }
    }

    private func choose(_ message: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = message
        if panel.runModal() == .OK, let url = panel.url {
            folder = url.standardizedFileURL
            repoint = nil
            relocate = nil
            problem = nil
        }
    }

    private func check() async {
        guard let folder else { return }
        checking = true
        problem = nil
        switch action {
        case .forget, .archive: break
        case let .repoint(r): repoint = await library.repointCheck(r, to: folder)
        case let .relocate(id):
            if let shoot = library.photoshoot(id) { relocate = await library.relocateCheck(shoot, to: folder) }
        }
        checking = false
    }

    private func applyChecked() {
        switch action {
        case .forget, .archive: break
        case let .repoint(r):
            guard let repoint else { return }
            let gallery = library.galleries.first { Library.pathKey($0.folder) == Library.pathKey(r.folder) }?.id
            problem = library.repoint(repoint)
            guard problem == nil else { return }
            leave(r, gallery: gallery)
        case let .relocate(id):
            guard let relocate, let shoot = library.photoshoot(id) else { return }
            problem = library.relocateOriginals(relocate, of: shoot)
            guard problem == nil else { return }
        }
        dismiss()
    }

    /// The window never stays on a screen whose registration has gone.
    private func leave(_ r: Registration, gallery: Gallery.ID?) {
        if let gallery { navigator.forget(gallery) }
        if case let .photoshoot(id) = navigator.current, Library.pathKey(id) == Library.pathKey(r.folder) { navigator.go(.home) }
    }
}
