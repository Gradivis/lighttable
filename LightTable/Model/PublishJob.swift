//
//  PublishJob.swift
//  LightTable
//
//  One publish of one gallery, start to finish, with its progress for the Publish sheet: check the gallery, make the
//  web variants into a staging folder, write manifest.json and config.json, ask the engine which contract versions it
//  accepts, upload, and mark the gallery live there.
//
//  The staging folder (`~/Library/Caches/LightTable/Publish/<CODE>-<id>/`) holds `upload/`, exactly the app-owned
//  files of `<CODE>/` on the server, and `state.json`, which records for each photo its modification date, size and
//  SHA-256, so a republish remakes only photos that changed. A photo whose date changed but whose bytes did not is
//  not remade. Nothing is uploaded unless every photo was made.
//
//  Full-size originals are never uploaded: they live on Proton Drive, behind the gallery's originals link. `upload/full/`
//  is kept, always empty, so the upload's delete pass inside `full/` clears any full-size files an older publish left.
//
//  A DEV publish first has the target confirm, on the server, that the DEV folder is apart from LIVE
//  (PublishTarget.confirmApartFromLive), for the sheet's publish and Artemis's alike; nothing goes up otherwise.
//
//  LIVE needs `confirmedLive`, which only the sheet's own confirmation sets. `stopReason` is asked before the engine is
//  first contacted and again before anything is uploaded; when it gives a reason the publish stops there (Artemis's
//  DEV publish uses it so that switching it off in Settings stops a publish already under way). `stop` (the sheet's
//  Stop) stops it wherever it is: the job is marked stopped at once and the running ssh or rsync is ended.
//  `publishing` lists every publish running in the app, the sheet's and Artemis's, so Artemis waits for both. A
//  stopped publish stays in it until `run` has returned (alpha 20), so no new publish of that gallery starts while its
//  cwebp or rsync children may still be writing; one that tries fails at once, saying it is still stopping. A `run`
//  that has still not returned `stopDeadline` (90 s) after Stop is given up on (alpha 21): its children were already
//  ended, so only the bookkeeping is released, and the sheet says LightTable gave up waiting.
//

import Foundation
import Observation

@MainActor
@Observable
final class PublishJob {
    enum PhotoStatus: Equatable {
        case waiting, making, made, unchanged
        case failed(String)
    }

    enum Phase: Equatable {
        case idle
        case checking
        case variants
        case writing
        /// A DEV publish checking on the server that the DEV folder is apart from LIVE.
        case server
        case engine
        case uploading(String)
        case done(URL?)
        case failed(String)
        /// Stopped by Stop: nothing more is sent, and anything an upload already sent stays as it is.
        case stopped(String)

        var finished: Bool {
            switch self {
            case .done, .failed, .stopped: true
            default: false
            }
        }
    }

    nonisolated static let stoppedMessage = "Stopped in LightTable. Nothing more was sent; anything already uploaded stays as it is, and the next publish puts it right."
    nonisolated static let stillStopping = "The last publish of this gallery is still stopping. Try again in a moment. Nothing was uploaded."
    nonisolated static let gaveUpWaiting = "Stopped in LightTable, which gave up waiting for the publish to wind down. Its ssh and rsync had already been ended, so nothing more was sent; anything already uploaded stays as it is, and the next publish puts it right."
    /// How long after Stop a publish whose `run` has not returned still counts as stopping (alpha 21).
    static var stopDeadline: Duration = .seconds(90)

    let environment: PublishEnvironment
    private(set) var phase: Phase = .idle
    /// The task running this publish, cancelled by `stop`; set by whoever starts it.
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored private var stopRequested = false
    /// True from the start of `run` until it returns, stopped or not.
    @ObservationIgnored private(set) var isRunning = false
    /// Set once `stopDeadline` has passed after Stop with `run` still not returned: only the bookkeeping is released.
    @ObservationIgnored private var gaveUp = false
    /// Called once, when the publish first finishes (published, failed or stopped).
    @ObservationIgnored var onFinish: ((Phase) -> Void)?
    /// The gallery folder this job publishes, once it has started.
    @ObservationIgnored private(set) var galleryFolder: URL?
    /// The persona's blank release form, set by whoever starts the job; uploaded only when a release is required.
    @ObservationIgnored var releaseForm: URL?

    /// Every publish started in this copy of the app, the sheet's and Artemis's; `publishing` is those not finished,
    /// and those stopped whose `run` has not returned yet (until `stopDeadline`).
    private static var started: [PublishJob] = []
    static var publishing: [PublishJob] { started.filter { !$0.phase.finished || $0.stopping } }
    /// Stopped (or otherwise finished) while its `run` is still winding down, and not yet given up on.
    var stopping: Bool { phase.finished && isRunning && !gaveUp }
    /// By photo key, in the order the photos go up.
    private(set) var order: [Photo.ID] = []
    private(set) var status: [Photo.ID: PhotoStatus] = [:]
    private(set) var names: [Photo.ID: String] = [:]

    var count: Int { order.count }
    var done: Int { status.values.filter { $0 == .made || $0 == .unchanged }.count }
    var unchanged: Int { status.values.filter { $0 == .unchanged }.count }
    var failures: [(Photo.ID, String)] {
        order.compactMap { id in if case let .failed(message) = status[id] { (id, message) } else { nil } }
    }

    init(environment: PublishEnvironment) { self.environment = environment }

    /// How the Publish sheet and publish_dev start a job (alpha 26): the form is named outright, so neither can forget it.
    convenience init(environment: PublishEnvironment, releaseForm: URL?) {
        self.init(environment: environment)
        self.releaseForm = releaseForm
    }

    static func stagingFolder(for gallery: Gallery) -> URL {
        let id = PublishPlan.sha256(gallery.folder.standardizedFileURL.path).prefix(10)
        return URL.cachesDirectory.appending(path: "LightTable/Publish/\(gallery.proofCode)-\(id)")
    }

    private struct Record: Codable, Equatable {
        var name: String
        var modified: Double
        var size: Int
        var sha256: String
        var aspect: Double
        var widths: [Int]
    }

    private struct State: Codable {
        /// Bumped when the variants are made differently, so all are remade.
        var preset = "w800-1200-2000-q\(WebVariants.quality)-srgb"
        var photos: [String: Record] = [:]
    }

    /// Runs the whole publish. Returns when it has finished or failed; `phase` says which.
    func run(gallery: Gallery, target: PublishTarget, staging: URL, confirmedLive: Bool = false,
             credentials: CredentialStore = .shared, hasher: @escaping (String) throws -> String = PublishPlan.bcrypt,
             stopReason: @MainActor () -> String? = { nil }) async {
        guard !stopRequested else { return }
        if Self.publishing.contains(where: { $0.stopping && $0.galleryFolder == gallery.folder }) { return fail(Self.stillStopping) }
        isRunning = true
        defer { isRunning = false }
        galleryFolder = gallery.folder
        Self.started = Self.publishing + [self]
        guard target.environment == environment else { return fail("The target is \(target.environment.label), not \(environment.label).") }
        guard environment == .dev || confirmedLive else { return fail("Publishing LIVE needs its own confirmation first.") }
        // Alpha 55: a gallery read as nothing is never published, before anything is made or stored.
        if gallery.sidecarNotReady { return fail(Gallery.unreadPublishProblem) }
        guard let cwebp = WebVariants.encoder else {
            return fail("LightTable needs cwebp to make WebP files. Install it with: brew install webp")
        }
        credentials.check()
        if let problem = credentials.failure { return fail(problem.message) }
        move(to: .checking)
        // The sheet's publish is never blocked by a latch an earlier publish tripped, only by one tripped during this one.
        let latchedBefore = LoginLatch.tripped
        /// Stop pressed, `stopReason` giving a reason, or a login failing during this publish (each failing it, saying so).
        func halted() -> Bool {
            if stopRequested { return true }
            if let reason = stopReason() { fail(reason + " Nothing was uploaded."); return true }
            if LoginLatch.tripped, !latchedBefore { fail(Self.loginFailed); return true }
            return false
        }
        gallery.flush()
        // Another Mac may have published since this gallery was read; its record on disk counts, not just ours.
        gallery.reloadPublishRecord()
        if let problem = gallery.masterRevProblem { return fail(problem) }
        if gallery.sidecarNotReady { return fail(Gallery.unreadPublishProblem) }
        // So every credential, the master's included, has an entry and a revision before config.json is written.
        if let problem = credentials.store(gallery) { return fail(problem) }
        if let problem = credentials.failure { return fail(problem.message) }
        do { try PublishPlan.check(gallery) } catch { return fail(error.localizedDescription) }

        let items = PublishPlan.items(of: gallery)
        guard !items.isEmpty else { return fail("There are no photos to publish (rejected photos and RAWs without a JPEG are left out).") }
        order = items.map(\.photo.id)
        names = Dictionary(uniqueKeysWithValues: items.map { ($0.photo.id, $0.name) })
        status = Dictionary(uniqueKeysWithValues: order.map { ($0, .waiting) })

        let upload = staging.appending(path: "upload")
        let stateURL = staging.appending(path: "state.json")
        let fm = FileManager.default
        do {
            for sub in AppOwned.folders { try fm.createDirectory(at: upload.appending(path: sub), withIntermediateDirectories: true) }
        } catch { return fail("Could not make the staging folder: \(error.localizedDescription)") }
        var state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))) ?? State()
        if state.preset != State().preset { state = State() }

        move(to: .variants)
        let made = await makeAll(items, upload: upload, records: state.photos, cwebp: cwebp)
        if stopRequested { return }
        state.photos = made
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateURL, options: .atomic) }
        if !failures.isEmpty {
            return fail("\(failures.count) of \(count) photos could not be made, so nothing was uploaded.")
        }
        prune(upload, keeping: made.values)
        do { try ReleaseForm.stage(releaseForm, required: gallery.releaseRequired, into: upload) } catch {
            return fail(error.localizedDescription)
        }

        if halted() { return }
        if environment == .dev {
            // The server's own view of the two folders, before the engine is asked and long before anything is sent.
            move(to: .server)
            do { try await target.confirmApartFromLive(code: gallery.proofCode) } catch { return fail(error.localizedDescription) }
            if halted() { return }
        }
        move(to: .engine)
        let live: [String: Any]?
        do {
            let engine = try await target.engine()
            let range = engine.contract
            guard range.contains(PublishPlan.contractVersion) else {
                return fail("The engine accepts contract \(range.lowerBound) to \(range.upperBound); this LightTable writes \(PublishPlan.contractVersion). Nothing was uploaded.")
            }
            // The engine's own list when it gives one; the app's copy otherwise (check() has applied that already).
            if (engine.reservedSlugs ?? PublishPlan.reservedSlugs).contains(gallery.slug) {
                return fail("The web address name \"\(gallery.slug)\" is reserved by the gallery engine. Choose another in Settings. Nothing was uploaded.")
            }
            // The revisions live now are the floor for the new ones, whatever this Mac's Keychain remembers.
            live = try PublishPlan.liveConfig(try await target.liveConfig(code: gallery.proofCode))
        } catch { return fail(error.localizedDescription) }
        let path: String?
        do { path = try await target.galleryPath() } catch { return fail(error.localizedDescription) }

        if halted() { return }
        move(to: .writing)
        let images = Dictionary(uniqueKeysWithValues: made.values.map { ($0.name, PublishPlan.Image(aspect: $0.aspect, widths: $0.widths)) })
        let config: [String: Any]
        do {
            let key = credentials.key(for: gallery)
            func make() throws -> [String: Any] {
                try PublishPlan.config(gallery: gallery, secrets: credentials.secrets(forKey: key)) { profile in
                    try credentials.pinHash(forKey: key, profile: profile, hasher: hasher)
                }
            }
            var built = try make()
            let raise = PublishPlan.raise(config: built, live: live)
            if !raise.isEmpty {
                credentials.raise(master: raise.master, profiles: raise.profiles, forKey: key)
                if let problem = credentials.failure { return fail(problem.message) }
                built = try make()
            }
            config = built
            try write(config, to: upload.appending(path: "config.json"))
            try write(PublishPlan.manifest(gallery: gallery, items: items, images: images), to: upload.appending(path: "manifest.json"))
        } catch { return fail(error.localizedDescription) }

        // Recorded before anything goes up: an upload that fails part-way may already have put config.json there.
        if let masterRev = PublishPlan.revision((config["master"] as? [String: Any])?["credential_rev"]), masterRev > gallery.publishedMasterRev ?? 0 {
            gallery.publishedMasterRev = masterRev
            gallery.flush()
        }

        if halted() { return }
        move(to: .uploading("Uploading"))
        do {
            try await target.upload(upload, code: gallery.proofCode) { [weak self] label in
                Task { @MainActor in self?.move(to: .uploading(label)) }
            }
        } catch { return fail(error.localizedDescription) }

        if stopRequested { return }
        if environment == .live { gallery.state = .live } else if gallery.state == .draft { gallery.state = .dev }
        gallery.publishedAt = .now
        // One path per gallery, for its LIVE links: a DEV install's path is used for this DEV link only (alpha 26).
        if environment == .live, let path { gallery.publishedPath = path }
        move(to: .done(target.link(slug: gallery.slug, path: path ?? gallery.urlPath)))
    }

    func fail(_ message: String) { move(to: .failed(message)) }

    nonisolated static let loginFailed = "An SSH login failed during this publish, so nothing more was sent and it was not retried: a host may block repeated failed logins. Nothing was uploaded."

    // MARK: Client page (alpha 28)

    static func clientStagingFolder(for client: Client) -> URL {
        let id = PublishPlan.sha256((client.folder ?? URL(fileURLWithPath: "/")).standardizedFileURL.path).prefix(10)
        return URL.cachesDirectory.appending(path: "LightTable/Publish/client-\(client.id)-\(id)")
    }

    /// Publishes a client's hub record, `<base>/clients/<code>/client.json`, to DEV only, through the same checks as a
    /// gallery's DEV publish: one publish at a time in the whole app, the server's own word that DEV is apart from LIVE,
    /// the engine's contract, and its reserved names. Nothing is retried. Done carries the hub's address.
    /// `otherClients` is every other client folder LightTable knows, in every persona, with its code, so two never share one.
    /// `needs` is what each of `galleries` requires, so a requirement no document meets yet still reaches the page.
    func runClientPage(client: Client, code: String, galleries: [String], documents: [ClientDocument],
                       needs: [ClientHub.GalleryNeeds], allGalleryCodes: [String],
                       otherClients: [ClientHub.Known], path: String, target: PublishTarget, staging: URL,
                       credentials: CredentialStore = .shared,
                       hasher: @escaping (String) throws -> String = PublishPlan.bcrypt) async {
        guard !stopRequested else { return }
        guard !Self.publishing.contains(where: { $0 !== self }) else { return fail("Another publish is running; one at a time. Nothing was uploaded.") }
        isRunning = true
        defer { isRunning = false }
        Self.started = Self.publishing + [self]
        guard environment == .dev, target.environment == .dev else { return fail("A client page publishes to DEV only in this version. Nothing was uploaded.") }
        guard !LoginLatch.tripped else { return fail(Self.loginFailed) }
        /// Stop pressed, or a login failed: then no further ssh or rsync is started.
        func halted() -> Bool {
            if stopRequested { return true }
            if LoginLatch.tripped { fail(Self.loginFailed); return true }
            return false
        }
        credentials.check()
        if let problem = credentials.failure { return fail(problem.message) }
        move(to: .checking)
        if let problem = ClientHub.codeProblem(code, galleryCodes: allGalleryCodes, otherClients: otherClients)
            ?? ClientHub.galleriesProblem(galleries + needs.map(\.code)
                                          + ServerDocuments.hubDocuments(documents, galleries: galleries).compactMap(\.gallery)) {
            return fail(problem + " Nothing was uploaded.")
        }
        let pin: (hash: String, rev: Int)
        do {
            guard let made = try ClientPIN.hash(for: client, store: credentials, hasher: hasher) else {
                return fail("Set a PIN for \(client.name)'s client page first. Nothing was uploaded.")
            }
            pin = made
        } catch { return fail(error.localizedDescription) }

        if halted() { return }
        move(to: .server)
        do { try await target.confirmApartFromLive(code: "\(ClientHub.folder)/\(code)") } catch { return fail(error.localizedDescription) }
        if halted() { return }
        move(to: .engine)
        do {
            let engine = try await target.engine()
            guard engine.contract.contains(PublishPlan.contractVersion) else {
                return fail("The engine accepts contract \(engine.contract.lowerBound) to \(engine.contract.upperBound); this LightTable writes \(PublishPlan.contractVersion). Nothing was uploaded.")
            }
            if let problem = ClientHub.codeProblem(code, galleryCodes: allGalleryCodes, otherClients: otherClients,
                                                   reserved: engine.reservedSlugs ?? PublishPlan.reservedSlugs) {
                return fail(problem + " Nothing was uploaded.")
            }
        } catch { return fail(error.localizedDescription) }
        if halted() { return }
        let served: String
        do { served = try await target.galleryPath() ?? path } catch { return fail(error.localizedDescription) }

        if halted() { return }
        move(to: .writing)
        let file = staging.appending(path: "\(ClientHub.folder)/\(code)/\(ClientStore.fileName)")
        do {
            // Only this client's own record is ever in the staging folder's clients/.
            let clients = staging.appending(path: ClientHub.folder)
            try? FileManager.default.removeItem(at: clients)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(ServerDocuments.clientFile(name: client.name, code: code, pinHash: pin.hash, credentialRev: pin.rev,
                                                 galleries: galleries, documents: documents, needs: needs), to: file)
        } catch { return fail("Could not write the client page: \(error.localizedDescription)") }

        if halted() { return }
        move(to: .uploading("Uploading the client page"))
        do { try await target.uploadClientPage(staging, code: code) } catch { return fail(error.localizedDescription) }
        if stopRequested { return }
        move(to: .done(ClientHub.link(address: target.address, path: served, code: code)))
    }

    /// Stops the publish. Before the upload nothing more is sent; during it the running rsync or ssh is ended (its task
    /// is cancelled). The job reads as stopped at once, so nothing is left waiting on a publish that has hung, and
    /// whatever the publish under way does next is not shown or recorded. The gallery's state is left as it was.
    func stop(_ message: String = PublishJob.stoppedMessage) {
        guard !phase.finished else { return }
        stopRequested = true
        move(to: .stopped(message))
        task?.cancel()
        Task { [weak self] in
            try? await Task.sleep(for: Self.stopDeadline)
            guard let self, isRunning else { return }
            gaveUp = true
            phase = .stopped(Self.gaveUpWaiting)
        }
    }

    /// Every change of phase goes through here; once stopped, none is made.
    private func move(to new: Phase) {
        if case .stopped = phase { return }
        phase = new
        if new.finished, let finished = onFinish {
            onFinish = nil
            finished(new)
        }
    }

    private func write(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    /// Makes what each photo needs, four at a time, off the main thread. Returns the records of the photos made or
    /// found unchanged, by photo key.
    private func makeAll(_ items: [PublishPlan.Item], upload: URL, records: [String: Record], cwebp: URL) async -> [String: Record] {
        var out: [String: Record] = [:]
        await withTaskGroup(of: (Photo.ID, Result<(Record, Bool), Error>).self) { group in
            var queue = items[...]
            var running = 0
            while true {
                while running < 4, !stopRequested, let item = queue.popFirst() {
                    status[item.photo.id] = .making
                    let previous = records[item.photo.id]
                    group.addTask {
                        (item.photo.id, Result { try Self.make(item, previous: previous, upload: upload, cwebp: cwebp) })
                    }
                    running += 1
                }
                guard let (id, result) = await group.next() else { break }
                running -= 1
                switch result {
                case let .success((record, remade)):
                    out[id] = record
                    status[id] = remade ? .made : .unchanged
                case let .failure(error):
                    status[id] = .failed(error.localizedDescription)
                }
            }
        }
        return out
    }

    /// One photo's variants, unless the record shows they are already there for these exact bytes. Returns the record
    /// and whether anything was made.
    nonisolated private static func make(_ item: PublishPlan.Item, previous: Record?, upload: URL, cwebp: URL) throws -> (Record, Bool) {
        let fm = FileManager.default
        let source = item.photo.url
        // Not URL.resourceValues: a URL caches them, and this one has been around since the folder was read.
        let attributes = try fm.attributesOfItem(atPath: source.path)
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let img = upload.appending(path: "img")

        func present(_ record: Record) -> Bool {
            record.name == item.name && record.widths.allSatisfy { fm.fileExists(atPath: img.appending(path: "\(item.name)-\($0).webp").path) }
        }
        if var record = previous, present(record) {
            if record.modified == modified, record.size == size { return (record, false) }
            if record.size == size, try WebVariants.hash(of: source) == record.sha256 {
                record.modified = modified
                return (record, false)
            }
        }
        let hash = try WebVariants.hash(of: source)
        let made = try WebVariants.make(from: source, name: item.name, into: img, cwebp: cwebp)
        return (Record(name: item.name, modified: modified, size: size, sha256: hash, aspect: made.aspect, widths: made.widths), true)
    }

    /// Removes staged files no published photo uses any more (renamed, rejected or removed), and everything in
    /// `full/`, which an older LightTable filled and which now always goes up empty.
    private func prune(_ upload: URL, keeping records: some Collection<Record>) {
        let fm = FileManager.default
        // The staging folder outlives a publish: anything at its top that is not app-owned (an alpha 28 documents.json)
        // goes, so the first rsync pass, which sends the whole folder, carries nothing else. The release form is staged
        // again after this when it is required.
        let owned = Set(AppOwned.files + AppOwned.folders)
        for name in (try? fm.contentsOfDirectory(atPath: upload.path)) ?? [] where !owned.contains(name) {
            try? fm.removeItem(at: upload.appending(path: name))
        }
        let img = Set(records.flatMap { r in r.widths.map { "\(r.name)-\($0).webp" } })
        for (sub, keep) in [("img", img), ("full", [])] {
            let folder = upload.appending(path: sub)
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {
                try? fm.removeItem(at: folder.appending(path: name))
            }
        }
    }
}
