//
//  ArtemisPublishAndSend.swift
//  LightTable
//
//  Slice 3 of the Artemis bridge: two tools that act beyond gallery.json.
//
//  publish_dev publishes one gallery, named only by its id, to its persona's DEV target through the Publish sheet's
//  own PublishJob, so every check it makes applies. The Allow DEV publish switch is read inside the tool on every call
//  and again (with Allow Artemis) before the engine is asked and before anything is uploaded. A target that is not
//  DEV, DEV folders that are missing, padded, the LIVE folder or inside it (or LIVE inside DEV), and a DEV address that
//  is the LIVE site's are all refused, as typed; the publish then has the server resolve both folders and refuses
//  unless they are apart there too (RsyncTarget.confirmApartFromLive), as every DEV publish does. One publish per gallery and one at a time in all; the window shows the job on the
//  gallery's Publish button and in its Publish sheet. The answer has no PIN, token, link, credential or full path.
//
//  send_to_photobomb never sends: it checks the photos (named, or the grid's selection), leaves rejected ones out, and
//  answers needs_confirmation, with the request waiting in the gallery for the user's Send or Don't Send in the window
//  (gate rule 3: it acts on the user's own photos). Send then goes through the menu item's own code, with the client
//  documents question as a second click when it applies, and is confined to the gallery folder at the moment of sending.
//

import Foundation

/// Set when an ssh or rsync in an Artemis publish failed at the login: status 255, or ssh's own words for a refused or
/// dropped login. Hosts commonly block repeated failed logins, so from then on publish_dev refuses, for the
/// rest of this run of the app, until the user publishes successfully from the Publish sheet (which clears it). The
/// sheet's own publish is never blocked by it. In memory only, never saved.
@MainActor
enum LoginLatch {
    private(set) static var tripped = false
    static func trip() { tripped = true }
    /// The Publish sheet's publish has finished: only a successful one clears the latch.
    static func sheetPublishFinished(_ phase: PublishJob.Phase) { if case .done = phase { tripped = false } }

    static let refusal = "An SSH login failed during an earlier publish. Do not retry: a host may block repeated failed logins. publish_dev stays refused until the user publishes successfully from the Publish sheet. Not published."

    nonisolated static func isLoginFailure(_ output: ConnectionTest.Output) -> Bool {
        guard output.status != 0 else { return false }
        if output.status == 255 { return true }
        let markers = ["Permission denied (", "Host key verification failed", "Connection refused", "Connection timed out",
                       "Connection closed by", "Connection reset", "kex_exchange_identification", "Too many authentication failures",
                       "Could not resolve hostname", "Control socket connect", "mux_client", "connection unexpectedly closed"]
        return markers.contains { output.stderr.contains($0) }
    }

    /// `target` with every ssh and rsync it runs watched for a failed login.
    static func watching(_ target: PublishTarget) -> PublishTarget {
        guard var rsync = target as? RsyncTarget else { return target }
        let inner = rsync.runner
        rsync.runner = { executable, arguments in
            let output = await inner(executable, arguments)
            if isLoginFailure(output) { await MainActor.run { trip() } }
            return output
        }
        return rsync
    }
}

/// Runs one DEV publish of `gallery` to `target` into `job`; stops early when `stopReason` gives a reason.
typealias DevPublisher = @MainActor (_ job: PublishJob, _ gallery: Gallery, _ target: PublishTarget,
                                     _ stopReason: @escaping @MainActor () -> String?) async -> Void

extension ArtemisTools {
    /// The Publish sheet's publish, into the same staging folder, with the same credentials.
    nonisolated static let realPublisher: DevPublisher = { job, gallery, target, stopReason in
        await job.run(gallery: gallery, target: target, staging: PublishJob.stagingFolder(for: gallery), stopReason: stopReason)
    }

    var sliceThree: [Tool] {
        let gallery: JSON = ["type": "string", "description": "The gallery's id, from list_galleries."]
        return [
            Tool(name: "publish_dev",
                 description: "Publish a gallery to its persona's DEV site (never LIVE), as Publish to DEV does, with all its checks. Only while Allow DEV publish is on. Answers when done, or after about 90 s that it is still running (get_publish_status shows how far it has got).",
                 inputSchema: ["type": "object", "properties": ["gallery": gallery], "required": ["gallery"], "additionalProperties": false]) { [self] a in
                .ok(try await publishDev(a))
            },
            Tool(name: "send_to_photobomb",
                 description: "Ask to send photos' original files to PhotoBomb, as Send to PhotoBomb does; rejected photos are left out. Nothing is sent until the user clicks Send in LightTable. The gallery must be on screen; with no photos named, its selection in the grid is used.",
                 inputSchema: ["type": "object",
                               "properties": ["gallery": gallery,
                                              "photos": ["type": "array", "items": ["type": "string"], "minItems": 1,
                                                         "description": "Photos by name within the gallery; absent for the grid's selection."]],
                               "required": ["gallery"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in
                try sendToPhotoBomb(a)
            },
        ]
    }

    // MARK: publish_dev

    private func publishDev(_ a: [String: JSON]) async throws -> JSON {
        try onlyArguments(a, ["gallery"])
        guard switches.devPublish else { throw ToolError("DEV publishing is switched off in Settings") }
        guard !LoginLatch.tripped else { throw ToolError(LoginLatch.refusal) }
        let g = try gallery(a)
        guard !underSheet() else { throw ToolError("A sheet or alert is open in LightTable; nothing is published until the user closes it.") }
        if PublishJob.publishing.contains(where: { $0.stopping && $0.galleryFolder == g.folder }) { throw ToolError(PublishJob.stillStopping) }
        // Artemis's own publishes and the Publish sheet's alike (PublishJob.publishing).
        if g.artemisPublish.map({ !$0.phase.finished }) ?? false || PublishJob.publishing.contains(where: { $0.galleryFolder == g.folder }) {
            throw ToolError("\(g.name) is already publishing. get_publish_status shows how far the assistant's publish has got.")
        }
        if library.all.contains(where: { $0.artemisPublish.map { !$0.phase.finished } ?? false }) || !PublishJob.publishing.isEmpty {
            throw ToolError("Another gallery is publishing; one publish at a time.")
        }
        guard let server = library.personas.persona(library.shownPersona(of: g))?.server else {
            throw ToolError("This gallery has no persona, so it has no DEV site. Not published.")
        }
        if let problem = Self.devProblem(server) { throw ToolError(problem + " Not published.") }
        let target: PublishTarget
        switch devTarget(server) {
        case let .success(resolved): target = LoginLatch.watching(resolved)
        case let .failure(problem): throw ToolError(Self.scrubbed(problem.message))
        }
        guard target.environment == .dev else { throw ToolError("That target is not DEV. The assistant only ever publishes to DEV. Not published.") }
        do { try PublishPlan.check(g) } catch { throw ToolError(Self.scrubbed(error.localizedDescription) + " Not published.") }

        let job = library.publishJob(.dev, for: g)
        let galleryID = Self.id(of: g)
        // One line when it finishes: the gallery's id and the outcome only, never a message, path or address.
        job.onFinish = { [audit] phase in
            audit?.record(AuditEntry(tool: "publish_dev", arguments: ["gallery": .string(galleryID), "event": "finished"],
                                     resultCode: Self.outcome(phase)))
        }
        g.artemisPublish = job
        let switches = switches
        let stopReason: @MainActor () -> String? = {
            if !switches.enabled { return "Assistant was switched off in Settings while publishing." }
            if !switches.devPublish { return "DEV publishing was switched off in Settings while publishing." }
            return nil
        }
        job.task = Task { [publisher] in
            await publisher(job, g, target, stopReason)
            if !job.phase.finished { job.fail("The publish stopped before it finished.") }
        }
        let clock = ContinuousClock()
        let deadline = clock.now + publishWait
        while !job.phase.finished, clock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        return publishSummary(job, gallery: g)
    }

    func publishSummary(_ job: PublishJob, gallery g: Gallery) -> JSON {
        var out: [String: JSON] = ["gallery": .string(g.name), "environment": "dev", "gallery_state": .string(g.state.rawValue),
                                   "photos": .number(Double(job.count)), "ready": .number(Double(job.done)),
                                   "unchanged": .number(Double(job.unchanged)), "failed_photos": .number(Double(job.failures.count))]
        if let note = PublishPlan.rawSkipNote(g) { out["note"] = .string(note) }
        switch job.phase {
        case .done: out["status"] = "published"
        case let .failed(message):
            out["status"] = "failed"
            out["message"] = .string(Self.scrubbed(message))
        case let .stopped(message):
            out["status"] = "stopped"
            out["message"] = .string(Self.scrubbed(message))
        case .idle, .checking: out["status"] = "running"; out["step"] = "checking"
        case .variants: out["status"] = "running"; out["step"] = "making web variants"
        case .writing: out["status"] = "running"; out["step"] = "writing the manifest and settings"
        case .server: out["status"] = "running"; out["step"] = "checking DEV is apart from LIVE on the server"
        case .engine: out["status"] = "running"; out["step"] = "asking the engine"
        case .uploading: out["status"] = "running"; out["step"] = "uploading"
        }
        let warnings = Requirements.warnings(library.requirements(for: g)) + [PublishPlan.originalsWarning(g)].compactMap { $0 }
        out["reminders"] = .array(warnings.map(JSON.string))
        return .object(out)
    }

    /// The audit's word for how a publish ended.
    nonisolated static func outcome(_ phase: PublishJob.Phase) -> String {
        switch phase {
        case .done: "published"
        case .stopped: "stopped"
        default: "failed"
        }
    }

    /// Why this persona's DEV target can't be trusted to be DEV, or nil.
    nonisolated static func devProblem(_ server: WebServer) -> String? {
        let dev = server.devPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let live = server.livePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if dev.isEmpty { return "DEV is not set up for this gallery's persona (Settings › Web Server)." }
        if dev != server.devPath { return "The DEV folder in Settings › Web Server starts or ends with spaces, so which folder it means is not clear." }
        if !server.host.trimmingCharacters(in: .whitespaces).isEmpty, live.isEmpty {
            return "This persona has a server but no LIVE folder in Settings › Web Server, so DEV can't be checked apart from LIVE."
        }
        let a = comparable(dev)
        if WebServer.isRootOrHome(a) { return "The DEV folder is the server's root or a home folder itself, so DEV can't be told apart from LIVE." }
        if !live.isEmpty {
            if server.devAndLiveAreOneFolder { return "The DEV and LIVE folders are the same folder." }
            let b = comparable(live)
            if WebServer.isRootOrHome(b) { return "The LIVE folder is the server's root or a home folder itself, so DEV can't be told apart from LIVE." }
            if a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") {
                return "One of the DEV and LIVE folders is inside the other, so DEV can't be told apart from LIVE."
            }
        }
        let devHost = host(server.devAddress).lowercased()
        if !devHost.isEmpty, devHost == host(server.siteAddress).lowercased() {
            return "The DEV address is the LIVE site's address."
        }
        return nil
    }

    /// A folder as typed, made comparable (WebServer.remoteKey), without case. Only the first, cheap line: the publish
    /// itself then has the server resolve both folders (RsyncTarget.confirmApartFromLive).
    private nonisolated static func comparable(_ path: String) -> String { WebServer.remoteKey(path).lowercased() }

    /// A message for Artemis: its first line only (no tool output), with every address, SSH login (`user@host:` and
    /// the folder after it) and path of two or more parts replaced, so no full path, link, user name or remote folder
    /// leaves the app.
    nonisolated static func scrubbed(_ message: String) -> String {
        let first = message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return first.replacingOccurrences(of: #"[A-Za-z][A-Za-z0-9+.-]*://\S+"#, with: "[address]", options: .regularExpression)
            .replacingOccurrences(of: #"[^\s@]+@[^\s:]+(:\S*)?"#, with: "[login]", options: .regularExpression)
            .replacingOccurrences(of: #"~?(/[^\s/:'"]+){2,}/?"#, with: "[path]", options: .regularExpression)
    }

    // MARK: send_to_photobomb

    private func sendToPhotoBomb(_ a: [String: JSON]) throws -> ToolResult {
        try onlyArguments(a, ["gallery", "photos"])
        guard switches.photoBomb else { throw ToolError(PhotoBomb.switchedOff) }
        let g = try gallery(a)
        guard navigator.current.galleryID == g.id else {
            throw ToolError("Send to PhotoBomb asks the user first, in the gallery's window: navigate to the gallery first.")
        }
        guard !underSheet() else { throw ToolError("A sheet or alert is open in LightTable; nothing changes under it until the user closes it.") }
        guard photoBomb.appURL() != nil else { throw ToolError(PhotoBomb.notInstalled + ".") }
        guard g.photoBombRequest == nil else { throw ToolError("A Send to PhotoBomb request is already waiting for the user in this gallery.") }
        if let declined = PhotoBomb.declinedAt, Date().timeIntervalSince(declined) < PhotoBomb.askAgainAfter {
            let wait = Int((PhotoBomb.askAgainAfter - Date().timeIntervalSince(declined)).rounded(.up))
            throw ToolError("The user said Don't Send a moment ago; nothing was asked. Ask again, about any gallery, in \(wait) s at the earliest, and only if the user wants it.")
        }
        let ids: [Photo.ID]
        if a["photos"] == nil || a["photos"] == .null {
            ids = g.photos.map(\.id).filter(g.shownSelection.contains)
            guard !ids.isEmpty else { throw ToolError("Nothing is selected in the grid. Name the photos, or select them first (select_photos).") }
        } else {
            ids = try photoIDs(a, in: g)
        }
        let plan = PhotoBomb.plan(ids, photos: g.photos, marks: g.marks, clientGallery: PhotoBomb.isClientGallery(g),
                                  requirements: library.requirements(for: g, requires: PhotoBomb.required(g.requiredDocuments)))
        guard !plan.files.isEmpty else { throw ToolError(PhotoBomb.onlyRejected + "; nothing was asked.") }
        let stray = PhotoBomb.strayFiles(plan.files, in: g.folder)
        guard stray.isEmpty else {
            throw ToolError("\(stray.count) of these photos are not ordinary files inside the gallery folder (a link, or elsewhere), so nothing was asked.")
        }
        let kept = g.photos.filter { photo in ids.contains(photo.id) && g.mark(photo.id).flag != .reject }.map(\.id)
        // ASK-UX-a: the alert's text as every Artemis question now reads: a question, then one fact per line.
        var question = ArtemisAsk(title: "Send \(ArtemisAsk.count(kept.count, "photo")) to PhotoBomb?",
                                  facts: [.init("Gallery", PhotoBomb.cutName(g.name)), .init("Photos", ArtemisAsk.count(kept.count, "photo"))],
                                  footer: "Send opens these photos in PhotoBomb.")
        if let leftOut = PhotoBomb.leftOut(plan.rejected) { question.facts.append(.init("Left out", leftOut)) }
        if !plan.warnings.isEmpty { question.facts.append(.init("Documents", "This client gallery's documents are not all signed; LightTable asks about that next.")) }
        let summary = question.cleaned().plain
        let pending = PendingItem(summary: summary)
        g.photoBombRequest = PhotoBombRequest(id: pending.id, photos: kept, summary: summary)
        return .needsConfirmation(pending)
    }

    // MARK: Helpers

    /// Refuses any argument the tool does not take, so nothing like a target, path, host or slug can be slipped in.
    private func onlyArguments(_ a: [String: JSON], _ allowed: Set<String>) throws {
        let extra = Set(a.keys).subtracting(allowed)
        guard extra.isEmpty else {
            throw ToolError("This tool takes only \(allowed.sorted().joined(separator: " and ")); not \(extra.sorted().joined(separator: ", ")).")
        }
    }
}
