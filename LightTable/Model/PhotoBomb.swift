//
//  PhotoBomb.swift
//  LightTable
//
//  Send to PhotoBomb: hands the chosen photos' original files, where they are in the Finals folder, to the PhotoBomb
//  app as ordinary document opens. Nothing in the folder is copied, moved or changed (ADR 0001); PhotoBomb treats what
//  it receives as read-only and strips location and camera data itself. Rejected photos are left out, as Publish leaves
//  them out, and the user is told how many. Before sending from a client gallery whose documents (the photo release
//  always among them) are not all signed, the user confirms; the user's own galleries send straight away.
//
//  Artemis's send_to_photobomb only asks (PhotoBombRequest on the gallery): nothing is sent until the user clicks Send in
//  the window, and then it goes through `request` like the menu item, the documents question included. Such a send is
//  confined to the gallery folder: just before opening, every file must still be an ordinary file (not a link) whose
//  real path is inside that folder, or nothing is sent.
//

import AppKit
import Observation

/// Finds PhotoBomb and opens files in it. The tests use a stand-in, so the real NSWorkspace is never asked.
protocol PhotoBombOpener {
    /// PhotoBomb's app, or nil when it is not installed.
    func appURL() -> URL?
    func open(_ files: [URL], with app: URL) async throws
}

struct WorkspaceOpener: PhotoBombOpener {
    func appURL() -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: PhotoBomb.bundleID) }

    func open(_ files: [URL], with app: URL) async throws {
        _ = try await NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// What one Send to PhotoBomb would do.
struct PhotoBombSend: Equatable {
    /// The originals, in the gallery's order.
    var files: [URL]
    /// Rejected photos among those chosen, left out.
    var rejected: Int
    /// For a client gallery, each required document not signed, worded as Publish words it; empty otherwise.
    var warnings: [String]
    /// When set, every file is checked again just before sending to be an ordinary file inside this folder.
    var confinedTo: URL? = nil
    /// Alpha 57: each file's content flags, as its photoshoot's picks.json holds them (raw values, sorted). Data only:
    /// PhotoBomb is still sent the files alone, as document opens.
    var content: [URL: [String]] = [:]
    /// Alpha 60: the files whose content flags can't be known (picks.json unreadable, a name changed, not a photoshoot's
    /// Finals), so never to be taken as safe for work.
    var contentUnknown: [URL] = []
}

/// What Artemis asked to send (send_to_photobomb), waiting in the gallery for the user's Send or Don't Send.
struct PhotoBombRequest: Equatable {
    /// The bridge's pending item id.
    let id: String
    let photos: [Photo.ID]
    let summary: String
}

enum PhotoBomb {
    static let bundleID = "com.dinidh.photobomb-poster"
    static let title = "Send to PhotoBomb"
    static let notInstalled = "PhotoBomb is not installed"
    /// ASK-UX-f: send_to_photobomb's answer while the Modules switch is off; it asks nothing.
    static let switchedOff = "PhotoBomb is switched off in Settings › Modules."
    static let onlyRejected = "Rejected photos are not sent to PhotoBomb"

    /// A gallery for a client, by its type or because it names one. Portfolio and press galleries with no client are
    /// the user's own.
    static func isClientGallery(_ gallery: Gallery) -> Bool { gallery.type == .client || gallery.client != nil }

    /// The photo release is checked for every client gallery, required for downloads or not: sending to PhotoBomb is
    /// for posting.
    static func required(_ requires: [String]) -> [String] {
        requires.contains(Requirements.release) ? requires : [Requirements.release] + requires
    }

    static func plan(_ ids: some Collection<Photo.ID>, photos: [Photo], marks: [Photo.ID: PhotoMark],
                     clientGallery: Bool, requirements: [RequirementItem], content: [Photo.ID: Set<String>] = [:],
                     unknown: Set<Photo.ID> = []) -> PhotoBombSend {
        let wanted = Set(ids)
        let chosen = photos.filter { wanted.contains($0.id) }
        let kept = chosen.filter { marks[$0.id]?.flag != .reject }
        return PhotoBombSend(files: kept.map(\.url), rejected: chosen.count - kept.count,
                             warnings: clientGallery ? Requirements.warnings(requirements) : [],
                             content: kept.reduce(into: [:]) { out, photo in
                                 if let flags = content[photo.id], !flags.isEmpty { out[photo.url] = flags.sorted() }
                             },
                             contentUnknown: kept.filter { unknown.contains($0.id) }.map(\.url))
    }

    /// Whether these photos would send anything; nil when they would, else why not.
    static func unavailable(_ ids: some Collection<Photo.ID>, marks: [Photo.ID: PhotoMark], installed: Bool) -> String? {
        if !installed { return notInstalled }
        if ids.isEmpty { return "Select photos to send to PhotoBomb" }
        if ids.allSatisfy({ marks[$0]?.flag == .reject }) { return onlyRejected }
        return nil
    }

    /// The files that are not ordinary files (a symbolic link, a folder, missing, or a hard link: one with another name
    /// that may be outside the folder) or whose real path is outside `folder`. Checked with lstat and realpath at the
    /// moment of asking, never from a cached listing.
    static func strayFiles(_ files: [URL], in folder: URL) -> [URL] {
        guard let root = realPath(folder.path) else { return files }
        return files.filter { url in
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  let real = realPath(url.path) else { return true }
            return !real.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Seconds after Don't Send before Artemis may ask again, about any gallery (alpha 20).
    static let askAgainAfter: TimeInterval = 60
    /// When the user last answered Don't Send to Artemis, in any gallery. Never saved.
    @MainActor static var declinedAt: Date?
    /// The longest gallery name shown in Artemis's question.
    static let shownNameLength = 60

    /// Text with every control and format character taken out (Unicode Cc and Cf: tabs and line breaks, zero-width
    /// characters, and the bidi overrides and isolates such as U+202E and U+2066 to U+2069 that can make a name read
    /// as something else).
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { ![.control, .format].contains($0.properties.generalCategory) }))
    }

    /// A gallery name for Artemis's question: plain, in quotes, cut to `shownNameLength` characters.
    static func shownName(_ name: String) -> String { "“" + cutName(name) + "”" }

    /// A name for one of Artemis's questions: plain and cut to `shownNameLength` characters, without the quotes.
    static func cutName(_ name: String) -> String {
        let clean = plain(name).trimmingCharacters(in: .whitespaces)
        return clean.count > shownNameLength ? String(clean.prefix(shownNameLength - 1)) + "…" : clean
    }

    static let strayRefusal = "Some of these photos are no longer ordinary files inside the gallery folder, so nothing was sent to PhotoBomb."

    static func leftOut(_ rejected: Int) -> String? {
        switch rejected {
        case 0: nil
        case 1: "1 rejected photo was left out."
        default: "\(rejected) rejected photos were left out."
        }
    }
}

/// The send itself, for the grid and the loupe: plans, asks when a client gallery's documents are not all signed,
/// opens, and says what was left out or went wrong.
@Observable
@MainActor
final class PhotoBombSender {
    @ObservationIgnored private let opener: PhotoBombOpener
    private(set) var app: URL?
    /// A send waiting for Send Anyway or Cancel.
    private(set) var pending: PhotoBombSend?
    /// Shown once a send is done: rejected photos left out, or why PhotoBomb would not open.
    var notice: String?

    init(opener: PhotoBombOpener = WorkspaceOpener()) {
        self.opener = opener
        app = opener.appURL()
    }

    var installed: Bool { app != nil }

    /// Looks for PhotoBomb again, so one installed while LightTable runs is found.
    func refresh() { app = opener.appURL() }

    func unavailable(_ ids: some Collection<Photo.ID>, in gallery: Gallery) -> String? {
        PhotoBomb.unavailable(ids, marks: gallery.marks, installed: installed)
    }

    func request(_ ids: some Collection<Photo.ID>, in gallery: Gallery, requirements: [RequirementItem], confinedTo: URL? = nil,
                 content: [Photo.ID: Set<String>] = [:], unknownContent: Set<Photo.ID> = []) async {
        refresh()
        guard unavailable(ids, in: gallery) == nil else { return }
        var plan = PhotoBomb.plan(ids, photos: gallery.photos, marks: gallery.marks,
                                  clientGallery: PhotoBomb.isClientGallery(gallery), requirements: requirements, content: content,
                                  unknown: unknownContent)
        plan.confinedTo = confinedTo
        if plan.warnings.isEmpty {
            await send(plan, tellLeftOut: true)
        } else {
            pending = plan
        }
    }

    /// The confirmation's text: what is not signed, then what is left out.
    var question: String {
        guard let pending else { return "" }
        return (["This client gallery's documents are not all signed:"] + pending.warnings + [PhotoBomb.leftOut(pending.rejected)].compactMap { $0 })
            .joined(separator: "\n")
    }

    func sendAnyway() async {
        guard let plan = pending else { return }
        pending = nil
        await send(plan, tellLeftOut: false)
    }

    func cancel() { pending = nil }

    /// The user's Send on Artemis's request: from here on exactly the menu item's send, confined to the gallery folder.
    func confirm(_ asked: PhotoBombRequest, in gallery: Gallery, requirements: [RequirementItem],
                 content: [Photo.ID: Set<String>] = [:], unknownContent: Set<Photo.ID> = []) async {
        guard gallery.photoBombRequest == asked else { return }
        gallery.photoBombRequest = nil
        await request(asked.photos, in: gallery, requirements: requirements, confinedTo: gallery.folder, content: content,
                      unknownContent: unknownContent)
    }

    /// The user's Don't Send: the request is dropped, nothing is sent, and Artemis may not ask again, about any gallery,
    /// for `PhotoBomb.askAgainAfter`.
    func dismiss(_ asked: PhotoBombRequest, in gallery: Gallery, at now: Date = Date()) {
        guard gallery.photoBombRequest == asked else { return }
        gallery.photoBombRequest = nil
        PhotoBomb.declinedAt = now
    }

    private func send(_ plan: PhotoBombSend, tellLeftOut: Bool) async {
        guard let app, !plan.files.isEmpty else { return }
        if let folder = plan.confinedTo, !PhotoBomb.strayFiles(plan.files, in: folder).isEmpty {
            notice = PhotoBomb.strayRefusal
            return
        }
        do {
            try await opener.open(plan.files, with: app)
            if tellLeftOut { notice = PhotoBomb.leftOut(plan.rejected) }
        } catch {
            notice = "PhotoBomb could not open the photos: \(error.localizedDescription)"
        }
    }
}

/// Send to PhotoBomb, for the grid and the loupe: why these photos can't be sent (nil when they can), and the send.
/// `shown` false (ASK-UX-f, the Modules switch off): no button, menu item or status chip.
struct PhotoBombAction {
    var unavailable: (Set<Photo.ID>) -> String?
    var send: (Set<Photo.ID>) -> Void
    var shown = true

    static let none = PhotoBombAction(unavailable: { _ in PhotoBomb.notInstalled }, send: { _ in })

    /// The chip for PhotoBomb's status of a photo, or nil while PhotoBomb is switched off.
    func chip(_ item: PhotoBombStatus.Item?) -> PhotoBombStatus.Chip? { shown ? item.map(PhotoBombStatus.chip) : nil }
}
