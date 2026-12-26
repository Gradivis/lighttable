//
//  ClientHubViews.swift
//  LightTable
//
//  Alpha 28. "+ New contract", a menu of the templates in Application Support/LightTable/Templates, on a client's page
//  and in a gallery's documents needed; and the client page (the client hub): its code, address and PIN on the
//  client's page, and the sheet that publishes it, to DEV only. The PIN is shown here as a gallery's PINs are on the
//  Profiles tab; it goes to the server only as a bcrypt hash.
//

import SwiftUI

struct NewContractMenu: View {
    let library: Library
    let client: Client?
    /// The gallery the contract is for, or nil for all of the client's galleries.
    var galleryCode: String?
    @Binding var problem: String?
    var made: (ClientDocument) -> Void = { _ in }
    /// Read (and the folder seeded, the first time) when the menu appears, never on each redraw.
    @State private var templates: [ContractTemplate] = []

    var body: some View {
        Menu {
            if templates.isEmpty { Text("No templates in the Templates folder") }
            ForEach(templates) { template in
                Button(template.name) {
                    guard let client else { return }
                    do { made(try library.newContract(from: template, for: client, galleryCode: galleryCode)) } catch {
                        problem = error.localizedDescription
                    }
                }
            }
            Divider()
            Button("Show Templates Folder") { NSWorkspace.shared.activateFileViewerSelecting([ContractTemplates.folder]) }
        } label: {
            Label("New contract", systemImage: "plus")
        }
        .fixedSize()
        .disabled(client?.folder == nil)
        .help(client?.folder == nil ? "The client needs a client folder first"
              : "Add a contract from a template, as needed" + (galleryCode.map { " for \($0)" } ?? ""))
        .navigationTag("menu.newContract")
        .onAppear { templates = ContractTemplates.list() }
    }
}

/// The client page's code, address and PIN, on the client's own page.
struct ClientHubSection: View {
    let library: Library
    let client: Client
    let scope: PersonaScope
    @Binding var problem: String?
    @State private var pin = ""
    @State private var typed = ""

    private var code: String { ClientHub.code(for: client) }
    private var codeProblem: String? {
        ClientHub.codeProblem(code, galleryCodes: library.galleryCodes, otherClients: library.otherClientCodes(than: client))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Client page", detail: "One page of all their galleries and documents, behind one PIN")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Code").foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                        Text(code.isEmpty ? "None" : code).font(.system(size: 13, weight: .medium).monospaced()).textSelection(.enabled)
                        if let codeProblem { Text(codeProblem).font(Theme.TypeScale.caption).foregroundStyle(.red) }
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Address").foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                        Text(ClientHubSheet.address(library: library, client: client, scope: scope))
                            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 10) {
                        Text("PIN").foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                        Text(pin.isEmpty ? "None" : pin).font(.system(size: 15, weight: .medium).monospaced()).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button(pin.isEmpty ? "Generate PIN" : "New PIN") { set(ClientPIN.generate()) }
                            .help("A new six-digit PIN for the client page. One already published stops working once this is published.")
                            .navigationTag("clientPage.generatePIN")
                        TextField("PIN", text: $typed, prompt: Text("Your own PIN"))
                            .frame(width: 120).onSubmit { set(typed) }
                        Button("Set") { set(typed) }
                            .disabled(ClientPIN.problem(typed) != nil)
                            .help(ClientPIN.problem(typed) ?? "Use this PIN for the client page")
                            .navigationTag("clientPage.setPIN")
                        if !pin.isEmpty { Button("Copy") { copy(pin) }.help("Copy the PIN") }
                    }
                    Text("The PIN is kept in the Keychain with the gallery PINs; the server gets only its hash. DEV only for now; LIVE comes later.")
                        .font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                }
                .font(Theme.TypeScale.body)
            }
        }
        .task(id: client.folder) { pin = ClientPIN.pin(for: client) }
    }

    private func set(_ new: String) {
        do {
            try ClientPIN.set(new, for: client)
            pin = ClientPIN.pin(for: client)
            typed = ""
        } catch { problem = error.localizedDescription }
    }
}

/// Publishing a client page (PublishJob.runClientPage): exactly what goes up, then its progress and outcome. DEV only.
struct ClientHubSheet: View {
    let library: Library
    let client: Client
    let scope: PersonaScope
    @State private var job: PublishJob?
    @Environment(\.dismiss) private var dismiss

    private var code: String { ClientHub.code(for: client) }
    private var server: WebServer { Self.server(library, scope) }

    static func server(_ library: Library, _ scope: PersonaScope) -> WebServer {
        guard case let .persona(id) = scope else { return WebServer() }
        return library.personas.persona(id)?.server ?? WebServer()
    }
    private var running: Bool { job.map { $0.phase != .idle && !$0.phase.finished } ?? false }
    private var galleries: [String] { library.publishedGalleries(of: client, in: scope) }
    private var documents: [ClientDocument] { library.documents(for: client) }

    static let latched = "An SSH login failed during an earlier publish, and a host may block repeated failed logins. Publish a gallery successfully from its Publish sheet before publishing a client page. Nothing was uploaded."

    /// The path the galleries are served under: a published gallery's, else the default.
    static func path(library: Library, client: Client, scope: PersonaScope) -> String {
        library.galleries(in: scope).first { $0.client?.id == client.id && $0.publishedPath != nil }?.urlPath ?? GalleryPath.fallback
    }

    static func address(library: Library, client: Client, scope: PersonaScope) -> String {
        switch server(library, scope).target(.dev) {
        case let .success(target):
            return ClientHub.link(address: target.address, path: path(library: library, client: client, scope: scope),
                                  code: ClientHub.code(for: client))?.absoluteString ?? "DEV has no web address set"
        case let .failure(problem): return problem.message
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "person.crop.rectangle.stack").font(.system(size: 18)).foregroundStyle(.tint)
                    .frame(width: 40, height: 40).background(Theme.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Publish \(client.name)'s client page").font(.system(size: 17, weight: .semibold))
                    Text("One file, clients/\(code)/client.json, goes to DEV. The engine keeps it from the web; nothing else on the server changes.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            CredentialBanner(store: .shared)
            if LoginLatch.tripped {
                Text(Self.latched)
                    .font(Theme.TypeScale.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let job, job.phase != .idle { progress(job) } else { contents }
            HStack {
                Text("LIVE: not in this version").font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                Spacer()
                if running, let job { Button("Stop", role: .destructive) { job.stop() } }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running).navigationTag("sheet.cancel")
                Button { start() } label: {
                    HStack(spacing: 6) {
                        EnvironmentBadge(environment: .dev, onAccent: true)
                        Text(job?.phase.finished == true ? "Publish to DEV Again" : "Publish to DEV")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(running || CredentialStore.shared.failure != nil || LoginLatch.tripped)
            }
        }
        .padding(22)
        .frame(width: 560)
        .interactiveDismissDisabled(running)
    }

    /// Exactly what client.json will hold, field by field.
    private var contents: some View {
        let today = Date.now
        let items = Array(ServerDocuments.hubItems(documents: documents, galleries: galleries, needs: library.clientPageNeeds(of: client, in: scope, today: today),
                                                   today: today).enumerated())
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                EnvironmentBadge(environment: .dev).frame(width: 44, alignment: .leading)
                Text(Self.address(library: library, client: client, scope: scope)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(2).textSelection(.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    row("Name", client.name)
                    row("Code", code)
                    row("PIN", ClientPIN.pin(for: client).isEmpty ? "None set: set one on the client's page first" : "Its bcrypt hash only, with its revision")
                    row("Galleries", galleries.isEmpty ? "None published yet" : galleries.joined(separator: ", "))
                    Text("Documents (\(items.count))").font(.system(size: 12, weight: .medium)).padding(.top, 4)
                    if items.isEmpty { Text("None").font(.system(size: 12)).foregroundStyle(.secondary) }
                    ForEach(items, id: \.offset) { _, item in
                        Text(Self.describe(item) + " · " + (item["gallery"] as? String ?? "all galleries"))
                            .font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("Never sent: the documents themselves, file names, the client's email, phone, notes or CRM slug, the PIN itself.")
                        .font(Theme.TypeScale.small).foregroundStyle(.tertiary).padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .frame(maxHeight: 260)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
    }

    /// A server item as one line: title, status, dates.
    static func describe(_ item: [String: Any]) -> String {
        var parts = ["\(item["title"] as? String ?? "")", (item["status"] as? String ?? "").capitalized]
        for key in ["sent", "signed", "expires"] { if let day = item[key] as? String { parts.append("\(key) \(day)") } }
        return parts.joined(separator: " · ")
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.system(size: 12, weight: .medium)).frame(width: 72, alignment: .leading)
            Text(value).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func progress(_ job: PublishJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                EnvironmentBadge(environment: .dev, large: true)
                Text(headline(job)).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                if case let .done(url?) = job.phase { Button("Open") { NSWorkspace.shared.open(url) }.help(url.absoluteString) }
            }
            switch job.phase {
            case let .failed(message), let .stopped(message):
                Text(message).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            case let .done(url):
                Text(url?.absoluteString ?? "Published to the DEV folder.").font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
            default: ProgressView().controlSize(.small)
            }
        }
    }

    private func headline(_ job: PublishJob) -> String {
        switch job.phase {
        case .idle, .checking, .variants: "Checking the client page"
        case .server: "Checking on the server that DEV is apart from LIVE"
        case .engine: "Asking the engine which contract it accepts"
        case .writing: "Writing client.json"
        case let .uploading(step): step
        case .done: "Published to DEV"
        case .failed: "Not published to DEV"
        case .stopped: "Stopped publishing to DEV"
        }
    }

    private func start() {
        let new = PublishJob(environment: .dev)
        job = new
        guard !LoginLatch.tripped else { return new.fail(Self.latched) }
        // Alpha 55: never sent with documents: [] because documents.json couldn't be read.
        if let refusal = library.clientPageRefusal(for: client) { return new.fail(refusal) }
        switch server.target(.dev) {
        case let .failure(problem): new.fail(problem.message)
        case let .success(target):
            let watched = LoginLatch.watching(target)
            let (galleries, documents, codes) = (galleries, documents, library.galleryCodes)
            let others = library.otherClientCodes(than: client)
            let needs = library.clientPageNeeds(of: client, in: scope)
            let path = Self.path(library: library, client: client, scope: scope)
            new.task = Task {
                await new.runClientPage(client: client, code: code, galleries: galleries, documents: documents, needs: needs,
                                        allGalleryCodes: codes,
                                        otherClients: others, path: path, target: watched,
                                        staging: PublishJob.clientStagingFolder(for: client))
            }
        }
    }
}
