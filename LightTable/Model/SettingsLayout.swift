//
//  SettingsLayout.swift
//  LightTable
//
//  Alpha 30. What a gallery's Settings tab shows and when: the wording that changes with a choice, and the notes that
//  appear only when something applies. Kept apart from the view so the rules can be tested without a window.
//

import Foundation

enum SettingsLayout {
    /// Whether More settings is open. Closed when the app starts; kept while it runs, for every gallery, and never saved.
    nonisolated(unsafe) static var moreOpen = false

    /// The Downloads choices as the Settings tab names them, in order.
    static func label(_ level: DownloadLevel) -> String {
        switch level {
        case .off: "No downloads"
        case .web: "Web size"
        case .full: "Full size"
        }
    }

    /// The one sentence under Downloads, for the choice made.
    static func downloadsNote(_ level: DownloadLevel) -> String {
        switch level {
        case .off: "Visitors can view but not download. A profile can still be given its own setting."
        case .web: "Visitors can download a 2000 px copy of each photo."
        case .full: "Visitors can download a 2000 px copy and see the originals link below. Originals are never uploaded."
        }
    }

    /// The originals link is asked for only when visitors are allowed full size, the one level that shows it.
    static func showsOriginalsLink(_ level: DownloadLevel) -> Bool { level.full }

    /// The gallery's address on the web, as visitors type it.
    static func webAddress(_ gallery: Gallery) -> String {
        "https://\(gallery.site.isEmpty ? "gallery.example.com" : gallery.site)\(gallery.urlPath)\(gallery.slug)/"
    }

    /// Only when the chosen cover has left the folder.
    static func coverMissingNote(_ gallery: Gallery) -> String? {
        guard let key = gallery.coverKey, gallery.cover?.id != key else { return nil }
        return "The chosen cover, \(key), isn't in the folder any more, so the card shows the first photo."
    }

    /// Only when the documents needed cannot be looked for: no client, or a client with no client folder.
    /// `clientHasFolder` is whether the gallery's client has a folder in the gallery's persona.
    static func documentsWarning(_ gallery: Gallery, clientHasFolder: Bool) -> String? {
        guard !gallery.requiredDocuments.isEmpty else { return nil }
        guard let client = gallery.client else { return "Choose a client above: the documents are looked for in their folder." }
        guard clientHasFolder else { return "\(client.name) has no client folder yet, so nothing can be found. Open their client page to make one." }
        return nil
    }
}
