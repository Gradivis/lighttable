//
//  ProfilesTab.swift
//  LightTable
//
//  Who can open the gallery (contract section 5): the Master PIN, which only browses, then each named profile with
//  its own PIN and link. PINs are unique within a gallery because the gate looks a visitor up by PIN alone.
//

import SwiftUI

struct ProfilesTab: View {
    @Bindable var gallery: Gallery
    @State private var editing: Profile?
    @State private var isNew = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                section("Master PIN", note: "One shared PIN for anyone you trust to look. It can browse every photo but can't save favourites, sign consent or upload a release.") {
                    MasterCard(gallery: gallery)
                }
                section("Profiles", note: "Each person gets their own PIN and private link, and keeps their own favourites.") {
                    VStack(spacing: 10) {
                        ForEach(gallery.profiles) { profile in
                            ProfileCard(gallery: gallery, profile: profile) {
                                isNew = false
                                editing = profile
                            } onRemove: {
                                gallery.profiles.removeAll { $0.id == profile.id }
                            }
                        }
                        Button {
                            isNew = true
                            editing = Profile(id: "", name: "", pin: gallery.freshPIN(), linkToken: Gallery.freshToken())
                        } label: {
                            Label("Add Profile", systemImage: "person.badge.plus")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, Theme.pageTop)
            .padding(.bottom, 28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $editing) { profile in
            ProfileEditor(gallery: gallery, profile: profile, isNew: isNew) { saved in
                if let index = gallery.profiles.firstIndex(where: { $0.id == profile.id }), !isNew {
                    gallery.profiles[index] = saved
                } else {
                    gallery.profiles.append(saved)
                }
            }
        }
    }

    private func section(_ title: String, note: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(note).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            content()
        }
    }
}

private struct MasterCard: View {
    @Bindable var gallery: Gallery

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "eye")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 38, height: 38)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Master PIN").font(.system(size: 13.5, weight: .semibold))
                        Text("Browse only")
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                            .foregroundStyle(.secondary)
                    }
                    Text(gallery.master.open ? "Open to anyone with the gallery address, no PIN needed" : downloadsLine)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                PINLabel(pin: gallery.master.pin, dimmed: !gallery.master.enabled || gallery.master.open)
                Menu {
                    Toggle("Master PIN on", isOn: $gallery.master.enabled)
                    Toggle("Open without a PIN", isOn: $gallery.master.open)
                    Divider()
                    Button("New PIN") { gallery.master.pin = gallery.freshPIN() }
                    Button("Copy PIN") { copy(gallery.master.pin) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More: turn the master PIN on or off, make a new PIN or copy it")
            }
        }
        .opacity(gallery.master.enabled ? 1 : 0.6)
    }

    private var downloadsLine: String {
        switch gallery.masterDownloads {
        case .off: "Can browse; downloads off"
        case .web: "Can browse and download web size"
        case .full: "Can browse, download web size and see the originals link"
        }
    }
}

private struct ProfileCard: View {
    let gallery: Gallery
    let profile: Profile
    let onEdit: () -> Void
    let onRemove: () -> Void
    @State private var copied = false

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 14) {
                Avatar(name: profile.name)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(profile.name).font(.system(size: 13.5, weight: .semibold))
                        if let d = profile.downloads {
                            Text(d == .off ? "No downloads" : "Downloads: \(d.label.lowercased())")
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                                .foregroundStyle(.tint)
                        }
                    }
                    if !profile.email.isEmpty {
                        Text(profile.email).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "link").font(.system(size: 10))
                        Text(shortLink).lineLimit(1).truncationMode(.middle)
                            .help(gallery.link(for: profile))
                        Button(copied ? "Copied" : "Copy Link") {
                            copy(gallery.link(for: profile))
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                        .help("Copy \(profile.name)'s private link")
                    }
                    .font(.system(size: 11.5).monospaced())
                    .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 12)
                PINLabel(pin: profile.pin)
                Button("Edit…", action: onEdit).help("Edit \(profile.name): name, email, PIN, link and downloads")
                Menu {
                    Button("Edit…", action: onEdit)
                    Button("Copy PIN") { copy(profile.pin) }
                    Button("Copy Link") { copy(gallery.link(for: profile)) }
                    Divider()
                    Button("Remove Profile", role: .destructive, action: onRemove)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More: copy the PIN or link, or remove this profile")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
    }

    /// The link without its scheme and with the token shortened; the full link is in the tooltip and on Copy.
    private var shortLink: String {
        let full = gallery.link(for: profile).replacingOccurrences(of: "https://", with: "")
        let token = profile.linkToken
        guard token.count > 12 else { return full }
        return full.replacingOccurrences(of: token, with: token.prefix(6) + "…" + token.suffix(4))
    }
}

private struct PINLabel: View {
    let pin: String
    var dimmed = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("PIN").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary).kerning(0.6)
            Text(pin.isEmpty ? "None" : grouped).font(.system(size: 15, weight: .medium).monospaced())
                .foregroundStyle(dimmed ? .tertiary : .primary)
                .textSelection(.enabled)
        }
    }

    private var grouped: String {
        guard pin.count == 6 else { return pin }
        return pin.prefix(3) + " " + pin.suffix(3)
    }
}

struct Avatar: View {
    let name: String

    var body: some View {
        let initials = name.split(separator: " ").compactMap { $0.first(where: \.isLetter) }.prefix(2).map(String.init).joined()
        Text(initials.isEmpty ? "?" : initials.uppercased())
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Color(hue: stableHue, saturation: 0.32, brightness: 0.62), in: Circle())
    }

    /// The same colour for the same name on every launch (String.hashValue is seeded per process).
    private var stableHue: Double {
        Double(name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 997 }) / 997
    }
}

struct ProfileEditor: View {
    let gallery: Gallery
    @State var profile: Profile
    let isNew: Bool
    let onSave: (Profile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var override: Bool

    init(gallery: Gallery, profile: Profile, isNew: Bool, onSave: @escaping (Profile) -> Void) {
        self.gallery = gallery
        _profile = State(initialValue: profile)
        self.isNew = isNew
        self.onSave = onSave
        _override = State(initialValue: profile.downloads != nil)
    }

    private var pinClash: Bool {
        profile.pin == gallery.master.pin || gallery.profiles.contains { $0.pin == profile.pin && ($0.id != profile.id || isNew) }
    }

    private var pinValid: Bool { profile.pin.count >= 4 && profile.pin.allSatisfy(\.isNumber) && !pinClash }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New Profile" : "Edit Profile").font(.system(size: 17, weight: .semibold)).padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $profile.name, prompt: Text("Anna Ferreira"))
                TextField("Email", text: $profile.email, prompt: Text("Optional, for the invitation"))
                HStack {
                    TextField("PIN", text: $profile.pin).font(.body.monospaced())
                    Button("New PIN") { profile.pin = gallery.freshPIN() }
                }
                if pinClash {
                    Text("Another visitor of this gallery already has that PIN.").font(.caption).foregroundStyle(.red)
                }
                LabeledContent("Link") {
                    HStack {
                        Text(gallery.link(for: profile)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("New Link") { profile.linkToken = Gallery.freshToken() }
                    }
                }
                Toggle("Own download setting", isOn: $override)
                if override {
                    Picker("Downloads", selection: Binding(get: { profile.downloads ?? gallery.downloads }, set: { profile.downloads = $0 })) {
                        ForEach(DownloadLevel.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Profile" : "Save") {
                    var saved = profile
                    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                    saved.downloads = override ? (profile.downloads ?? gallery.downloads) : nil
                    if isNew { saved.id = uniqueID(for: saved.name) }
                    onSave(saved)
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty || !pinValid)
            }
            .padding(20)
        }
        .frame(width: 480)
    }

    /// The contract's profile id: lowercase letters, digits and hyphens, never reused within the gallery.
    private func uniqueID(for name: String) -> String {
        let base = String(Gallery.slugify(name).prefix(36)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stem = base.isEmpty ? "visitor" : base
        var candidate = stem
        var n = 2
        while gallery.profiles.contains(where: { $0.id == candidate }) {
            candidate = "\(stem)-\(n)"
            n += 1
        }
        return candidate
    }
}

func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
