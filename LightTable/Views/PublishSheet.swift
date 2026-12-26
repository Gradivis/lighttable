//
//  PublishSheet.swift
//  LightTable
//
//  Publishing one gallery (PublishJob): what it will do, then live progress photo by photo, then the outcome.
//  "Publish to DEV" is the everyday action and opens the gallery's DEV address when it is done. LIVE is a separate,
//  red button behind its own confirmation, and only there once the persona's web server has a LIVE folder. DEV and
//  LIVE are told apart everywhere by a coloured badge. Nothing is ever retried by itself; Try Again is a button.
//

import SwiftUI

struct PublishSheet: View {
    let gallery: Gallery
    /// The gallery's required documents; any not signed are warned about, and publishing still goes ahead.
    let requirements: [RequirementItem]
    /// The persona's web server, which says where DEV and LIVE are.
    let server: WebServer
    /// Makes each publish (`Library.publishJob`), which carries the persona's blank release form.
    let library: Library
    @State private var job: PublishJob?
    @State private var confirmingLive = false
    @Environment(\.dismiss) private var dismiss

    init(gallery: Gallery, requirements: [RequirementItem], server: WebServer, library: Library, job: PublishJob? = nil) {
        self.gallery = gallery
        self.requirements = requirements
        self.server = server
        self.library = library
        _job = State(initialValue: job)
    }

    /// The persona's blank release form, uploaded with a gallery that requires a release.
    private var releaseForm: URL? { library.releaseForm(for: gallery) }

    private var running: Bool { job.map { $0.phase != .idle && !$0.phase.finished } ?? false }
    /// Artemis's publish, which this sheet only watches: it goes on without the sheet, so the sheet may close.
    private var watching: Bool { job.map { $0 === gallery.artemisPublish } ?? false }
    private var credentialProblem: CredentialStore.Problem? { CredentialStore.shared.failure }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "paperplane.fill").font(.system(size: 18)).foregroundStyle(.tint)
                    .frame(width: 40, height: 40).background(Theme.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Publish \(gallery.name)").font(.system(size: 17, weight: .semibold))
                    Text("Web-size copies, the manifest and the gallery's settings go to the server. The originals stay in the Finals folder.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            CredentialBanner(store: .shared)
            warnings

            if let job, job.phase != .idle {
                progress(job)
            } else {
                destinations
                steps
            }

            HStack {
                Button(role: .destructive) { confirmingLive = true } label: {
                    HStack(spacing: 6) {
                        EnvironmentBadge(environment: .live)
                        Text("Publish to LIVE…")
                    }
                }
                .disabled(running || credentialProblem != nil || (try? server.target(.live).get()) == nil)
                .help(liveHelp)
                Spacer()
                if running, let job {
                    Button("Stop", role: .destructive) { job.stop() }
                        .help("Stop this publish: nothing more is sent, and an upload under way is ended")
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running && !watching).navigationTag("sheet.cancel")
                Button { start(.dev) } label: {
                    HStack(spacing: 6) {
                        EnvironmentBadge(environment: .dev, onAccent: true)
                        Text(job?.phase.finished == true && job?.environment == .dev ? "Publish to DEV Again" : "Publish to DEV")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(running || credentialProblem != nil)
                .help("Upload to DEV and open the DEV address when done")
            }
        }
        .padding(22)
        .frame(width: 560)
        .interactiveDismissDisabled(running && !watching)
        .alert("Publish \(gallery.name) LIVE?", isPresented: $confirmingLive) {
            Button("Cancel", role: .cancel) {}
            Button("Publish LIVE", role: .destructive) { start(.live, confirmed: true) }
        } message: {
            Text("This replaces what visitors see at \(address(.live)). Favourites, releases and consents on the server are left as they are.")
        }
    }

    private var liveHelp: String {
        switch server.target(.live) {
        case .success: "Upload to LIVE, after a confirmation"
        case let .failure(problem): problem.message
        }
    }

    private func address(_ environment: PublishEnvironment) -> String {
        switch server.target(environment) {
        case let .success(target as LocalFolderTarget): return "the folder \(target.root.path)/\(gallery.proofCode)"
        case let .success(target): return target.link(slug: gallery.slug, path: gallery.urlPath)?.absoluteString ?? "\(environment.label), no web address set"
        case let .failure(problem): return problem.message
        }
    }

    private func start(_ environment: PublishEnvironment, confirmed: Bool = false) {
        let new = library.publishJob(environment, for: gallery)
        job = new
        guard case let .success(target) = server.target(environment) else {
            if case let .failure(problem) = server.target(environment) { new.fail(problem.message) }
            return
        }
        new.task = Task {
            await new.run(gallery: gallery, target: target, staging: PublishJob.stagingFolder(for: gallery), confirmedLive: confirmed)
            LoginLatch.sheetPublishFinished(new.phase)
            if environment == .dev, case let .done(url?) = new.phase { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: Before

    @ViewBuilder private var warnings: some View {
        let warnings = Requirements.warnings(requirements)
        if !warnings.isEmpty {
            reminder(gallery.client == nil ? "No client for the documents this gallery needs" : "Documents not signed yet", warnings)
        }
        if let originals = PublishPlan.originalsWarning(gallery) {
            reminder("No originals link", [originals])
        }
        if let form = ReleaseForm.warning(for: gallery, form: releaseForm) {
            reminder("No blank release form", [form])
        }
        if let consent = PublishPlan.consentWarning(gallery) {
            reminder("Image consent is shared", [consent])
        }
    }

    private func reminder(_ title: String, _ lines: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.orange).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                ForEach(lines, id: \.self) { Text($0) }
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("You can still publish; this is only a reminder.").font(Theme.TypeScale.small).foregroundStyle(.tertiary).padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Color.orange.opacity(0.25)))
        .accessibilityElement(children: .combine)
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(PublishEnvironment.allCases, id: \.self) { environment in
                HStack(spacing: 10) {
                    EnvironmentBadge(environment: environment).frame(width: 44, alignment: .leading)
                    Text(address(environment)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var steps: some View {
        let items = PublishPlan.items(of: gallery)
        let count = items.count
        let rejected = gallery.photos.count - count - PublishPlan.skippedRaws(of: gallery)
        var rows: [(String, String, String)] = [
            ("photo.stack", "Make web variants",
             "\(count) photos at up to 800, 1200 and 2000 px wide, as WebP" + (rejected > 0 ? "; \(rejected) rejected left out" : "")
                + ". Photos that haven't changed since the last publish are not made again."
                + (PublishPlan.rawSkipNote(gallery).map { " " + $0 } ?? "")),
            ("list.bullet.rectangle", "Write manifest.json and config.json",
             "Sets in the order on the Photos tab" + (gallery.consent ? ", plus Image Consent" : "")
                + "; \(gallery.profiles.count) \(gallery.profiles.count == 1 ? "profile" : "profiles") and the Master PIN, PINs and links as hashes only."),
            ("arrow.up.circle", "Upload", "Only LightTable's own files. Favourites, releases and consents on the server are left alone."),
        ]
        rows.append(("externaldrive.badge.minus", "No full-size files",
                     "Full-size originals stay on Proton Drive and are not uploaded. Any an older publish left in full/ on the server are deleted, to save space; nothing outside img/ and full/ is deleted."))
        if OriginalsLink.isValid(gallery.originalsURL), !gallery.originalsLinkViewers.isEmpty {
            rows.append(("link", "Originals link", "Shown to \(gallery.originalsLinkViewers.joined(separator: ", ")), opening \(URLComponents(string: gallery.originalsURL)?.host ?? "Proton Drive")."))
        }
        if gallery.releaseRequired {
            rows.append(("signature", "Release required", "Downloads stay locked until a signed release is in. "
                         + (releaseForm == nil ? "No blank release form goes up: none is chosen for this persona." : "The persona's blank release form goes up as release-form.pdf.")))
        }
        if !gallery.requiredDocuments.isEmpty {
            rows.append(("doc.text", "No documents", "Nothing about documents goes up with the gallery, and its page shows none. They appear only on the client page, which Publish Client Page… on the client's screen sends."))
        }
        rows.append(("envelope", "Invitations not sent", Invitation.summary(for: gallery).text))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: row.0).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.1).font(.system(size: 13, weight: .medium))
                        Text(row.2).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 9)
                if index < rows.count - 1 { Divider().padding(.leading, 34) }
            }
        }
        .padding(.horizontal, 14)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    // MARK: During and after

    private func progress(_ job: PublishJob) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                EnvironmentBadge(environment: job.environment, large: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(job)).font(.system(size: 14, weight: .semibold))
                    Text(address(job.environment)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if case let .done(url?) = job.phase {
                    Button("Open") { NSWorkspace.shared.open(url) }.help(url.absoluteString)
                }
            }
            if job.count > 0, !job.phase.finished {
                // JOBS-UNIFY: the shared job line and words; Stop stays in the buttons.
                JobFocus(job: .publish(job))
                // Always there (a space when none is unchanged), so nothing below moves.
                Text(job.unchanged > 0 ? JobWords.publishUnchanged(job.unchanged) : " ").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if job.count > 0 {
                Text("\(job.done) of \(job.count) photos ready" + (job.unchanged > 0 ? ", \(job.unchanged) unchanged since last time" : ""))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            switch job.phase {
            case let .failed(message): outcome(message, icon: "xmark.octagon.fill", colour: .red)
            case let .stopped(message): outcome(message, icon: "stop.circle.fill", colour: .orange)
            default: EmptyView()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(job.order, id: \.self) { id in
                        PhotoRow(id: id, name: job.names[id] ?? "", status: job.status[id] ?? .waiting)
                    }
                }
            }
            .frame(height: 220)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
    }

    private func outcome(_ message: String, icon: String, colour: Color) -> some View {
        Label { Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: icon).foregroundStyle(colour)
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colour.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    private func headline(_ job: PublishJob) -> String {
        switch job.phase {
        case .idle, .checking: "Checking the gallery"
        case .variants: "Making web variants"
        case .writing: "Writing the manifest and settings"
        case .server: "Checking on the server that DEV is apart from LIVE"
        case .engine: "Asking the engine which contract it accepts"
        case let .uploading(step): step
        case .done: "Published to \(job.environment.label)"
        case .failed: "Not published to \(job.environment.label)"
        case .stopped: "Stopped publishing to \(job.environment.label)"
        }
    }
}

private struct PhotoRow: View {
    let id: Photo.ID
    let name: String
    let status: PublishJob.PhotoStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(id).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                if case let .failed(message) = status {
                    Text(message).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .help(name.isEmpty ? id : "\(id) is published as \(name)")
    }

    @ViewBuilder private var icon: some View {
        switch status {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .making: ProgressView().controlSize(.mini)
        case .made: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .unchanged: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private var label: String {
        switch status {
        case .waiting: "Waiting"
        case .making: "Making"
        case .made: "Made"
        case .unchanged: "Unchanged"
        case .failed: "Failed"
        }
    }
}

/// Says plainly when gallery PINs and links are not being saved (CredentialStore.failure). Shown at the foot of
/// the main window and at the top of the Publish sheet; publishing stays off while it is there.
struct CredentialBanner: View {
    let store: CredentialStore

    var body: some View {
        if let problem = store.failure {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "key.slash").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keychain problem: PINs and links are not being saved").font(.system(size: 13, weight: .semibold))
                    Text(problem.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }
}

/// DEV in the accent colour, LIVE in red, so the two are never confused.
struct EnvironmentBadge: View {
    let environment: PublishEnvironment
    var large = false
    /// On a prominent (accent-filled) button, where the badge must stand out against the fill.
    var onAccent = false

    var body: some View {
        let colour: Color = environment == .live ? .red : Theme.accent
        Text(environment.label)
            .font(.system(size: large ? 12 : 10, weight: .bold, design: .rounded))
            .foregroundStyle(onAccent ? colour : .white)
            .padding(.horizontal, large ? 8 : 5)
            .padding(.vertical, large ? 4 : 1)
            .background(onAccent ? Color.white : colour, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
            .accessibilityLabel(environment == .live ? "Live" : "Dev")
    }
}
