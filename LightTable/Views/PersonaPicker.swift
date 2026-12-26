//
//  PersonaPicker.swift
//  LightTable
//
//  The first screen: one card per persona (its cover, name and how many galleries it has), then Unassigned for the
//  galleries with no persona (only while there are some), then a card to add one. Choosing a card opens that persona's Home. Personas are
//  added, edited and deleted here; deleting one only forgets it, and its galleries show under Unassigned.
//

import SwiftUI

struct PersonaPicker: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    @State private var adding = false
    @State private var editing: Persona?
    @State private var deleting: Persona?

    private var context: PersonaContext { PersonaContext(library: library, navigator: navigator) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Choose a persona").font(Theme.TypeScale.pageTitle)
                            Text("Each persona has its own galleries, branding and web server. Switch any time from the top bar.")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button { adding = true } label: {
                            Label("New Persona", systemImage: "plus").padding(.horizontal, 2)
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .help("Add a business identity with its own galleries, branding and web server")
                        .navigationTag("newPersona")
                    }
                    LazyVGrid(columns: Theme.cardColumns, alignment: .leading, spacing: 32) {
                        ForEach(library.visiblePersonas) { persona in
                            PersonaCard(title: persona.name.isEmpty ? "Untitled" : persona.name,
                                        subtitle: subtitle(for: persona),
                                        count: library.galleries(in: .persona(persona.id)).count,
                                        cover: cover(for: persona), accent: Color(hex: persona.accentHex) ?? Theme.accent,
                                        logo: library.personas.imageURL(.logo, for: persona), example: persona.isExample) {
                                navigator.choose(.persona(persona.id))
                            }
                            .navigationTag("card.persona")
                            .contextMenu {
                                Button("Open") { navigator.choose(.persona(persona.id)) }
                                Button("Edit Persona…") { editing = persona }
                                Divider()
                                Button("Delete Persona…", role: .destructive) { deleting = persona }
                            }
                        }
                        if library.showsUnassigned {
                            PersonaCard(title: "Unassigned", subtitle: "Galleries with no persona yet", count: library.galleries(in: .unassigned).count,
                                        cover: nil, accent: .secondary, logo: nil, example: false, neutral: true) {
                                navigator.choose(.unassigned)
                            }
                        }
                        AddPersonaCard { adding = true }
                    }
                }
                .padding(.horizontal, Theme.pageInset)
                .padding(.top, Theme.pageTop)
                .padding(.bottom, 48)
                .frame(maxWidth: Theme.pageMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.well)
        .sheet(isPresented: $adding) {
            NewPersonaSheet(registry: library.personas) { editing = $0 }.navigationTag("sheet.newPersona")
        }
        .sheet(item: $editing) { persona in PersonaSheet(context: context, id: persona.id) }
        .confirmationDialog(deleting.map { "Delete \($0.name.isEmpty ? "this persona" : $0.name)?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { persona in
            Button("Delete Persona", role: .destructive) {
                library.personas.delete(persona.id)
                navigator.forget(persona: persona.id)
            }
        } message: { persona in
            let count = library.galleries(in: .persona(persona.id)).count
            Text("Its branding, web server settings and API key are removed from LightTable. \(count == 1 ? "Its gallery shows" : "Its \(count) galleries show") under Unassigned; no folder or gallery.json is changed.")
        }
    }

    private func subtitle(for persona: Persona) -> String {
        if !persona.businessName.isEmpty, persona.businessName != persona.name { return persona.businessName }
        if !persona.tagline.isEmpty { return persona.tagline }
        return persona.server.siteAddress
    }

    /// The persona's own cover, or else its first gallery's cover photo.
    private func cover(for persona: Persona) -> URL? {
        library.personas.imageURL(.cover, for: persona) ?? library.galleries(in: .persona(persona.id)).lazy.compactMap(\.cover).first?.url
    }
}

private struct PersonaCard: View {
    let title: String
    let subtitle: String
    let count: Int
    let cover: URL?
    let accent: Color
    let logo: URL?
    let example: Bool
    var neutral = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Color.clear
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay {
                        if let cover {
                            Thumbnail(url: cover, fill: true)
                        } else if neutral {
                            ZStack {
                                Theme.raised
                                Image(systemName: "tray").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                            }
                        } else {
                            LinearGradient(colors: [accent.opacity(0.85), accent.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                                .overlay {
                                    Text(String(title.prefix(1)).uppercased())
                                        .font(.system(size: 44, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9))
                                }
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let logo, let image = NSImage(contentsOf: logo) {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(height: 26)
                                .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                                .padding(10)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
                    .shadow(color: .black.opacity(hovering ? 0.16 : 0.06), radius: hovering ? ChromeStyle.hoverShadowRadius : ChromeStyle.restShadowRadius, y: hovering ? 3 : 1)
                    .offset(y: hovering ? -2 : 0)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title).font(Theme.TypeScale.headline).lineLimit(1)
                        if example {
                            Text("Example").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1.5).background(Theme.raised, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                        }
                    }
                    HStack(spacing: 8) {
                        Text(subtitle.isEmpty ? " " : subtitle).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(count == 1 ? "1 gallery" : "\(count) galleries")
                            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .animation(Theme.quick, value: hovering)
        .onHover { hovering = $0 }
        .help("Open \(title)")
        .accessibilityLabel("\(title), \(count == 1 ? "1 gallery" : "\(count) galleries")")
    }
}

private struct AddPersonaCard: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Color.clear
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "plus").font(.system(size: 22, weight: .light))
                            Text("New Persona").font(.system(size: 13, weight: .medium))
                            Text("A business with its own branding and server").font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(hovering ? Theme.accent : .secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    }
                    .background(hovering ? Theme.accent.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .strokeBorder(hovering ? Theme.accent.opacity(0.6) : Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .animation(Theme.quick, value: hovering)
        .onHover { hovering = $0 }
        .help("Add a persona")
    }
}

/// The persona switcher at the start of Home's and Clients' top bars: the persona's mark and name, opening a list
/// to switch straight to another or go back to the picker (⇧⌘P).
/// The persona switcher (alpha 27): a pill in a fixed spot at the top bar's far right, with the persona's accent,
/// name and a chevron, and a fixed width so it never moves. It is the quick swap; the sidebar's Personas opens the
/// full picker, where personas are added and edited. On the picker before any persona is chosen it is dimmed.
struct PersonaSwitcher: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    /// Called when a persona (or All Personas) is chosen, so the window can leave the search field.
    var onChoose: () -> Void = {}
    @State private var open = false
    @Environment(\.controlDensity) private var density

    static let width: CGFloat = 210

    private var current: Persona? { library.personas.persona(navigator.personaID) }
    private var accent: Color { current.flatMap { Color(hex: $0.accentHex) } ?? Theme.accent }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                PersonaDot(persona: current, logo: current.flatMap { library.personas.imageURL(.logo, for: $0) })
                Text(navigator.canGoHome ? current.map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "Unassigned" : "Choose a persona")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.leading, 6).padding(.trailing, 12)
            // Fixed, so it never moves with the name; `LIGHTTABLE_REGRESSION=moving-icons` (Debug) sizes it to the name.
            .frame(width: Regression.on(.movingIcons) ? nil : Self.width, height: max(32, density.controlHeight))
            .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: density.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: density.corner, style: .continuous).strokeBorder(navigator.canGoHome ? accent.opacity(0.85) : Theme.hairline, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: density.corner, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!navigator.canGoHome)
        .opacity(navigator.canGoHome ? 1 : 0.5)
        .help(navigator.canGoHome ? "Switch persona (the full list is Personas in the sidebar, ⇧⌘P)" : "Choose a persona first")
        .accessibilityLabel("Persona: \(current?.name ?? "Unassigned"). Switch persona")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(library.visiblePersonas) { persona in
                    row(persona.name.isEmpty ? "Untitled" : persona.name, persona: persona, scope: .persona(persona.id))
                }
                row("Unassigned", persona: nil, scope: .unassigned)
                Divider().padding(.vertical, 4)
                Button {
                    open = false
                    onChoose()
                    navigator.go(.personas)
                } label: {
                    Label("All Personas", systemImage: "person").font(Theme.TypeScale.body)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 5)
                }
                .buttonStyle(QuietButtonStyle())
            }
            .padding(8)
            .frame(width: 240)
        }
    }

    private func row(_ title: String, persona: Persona?, scope: PersonaScope) -> some View {
        let chosen = navigator.scope == scope
        return Button {
            open = false
            onChoose()
            navigator.choose(scope)
        } label: {
            HStack(spacing: 9) {
                PersonaDot(persona: persona, logo: persona.flatMap { library.personas.imageURL(.logo, for: $0) }, size: 18)
                Text(title).font(Theme.TypeScale.body).lineLimit(1)
                Spacer(minLength: 6)
                Text("\(library.galleries(in: scope).count)").font(Theme.TypeScale.small).foregroundStyle(.tertiary).monospacedDigit()
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent).opacity(chosen ? 1 : 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(selected: chosen))
        .navigationTag("switcher.persona")
    }
}

/// A persona's logo, or its initial in its accent colour.
struct PersonaDot: View {
    let persona: Persona?
    let logo: URL?
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let logo, let image = NSImage(contentsOf: logo) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(2).background(Theme.card)
            } else if let persona {
                (Color(hex: persona.accentHex) ?? Theme.accent)
                    .overlay {
                        Text(String(persona.name.prefix(1)).uppercased())
                            .font(.system(size: size * 0.55, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    }
            } else {
                Theme.raised.overlay { Image(systemName: "tray").font(.system(size: size * 0.5)).foregroundStyle(.secondary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * ChromeStyle.avatarCornerFraction, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * ChromeStyle.avatarCornerFraction, style: .continuous).strokeBorder(Theme.hairline))
    }
}
