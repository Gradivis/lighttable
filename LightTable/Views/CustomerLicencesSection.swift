//
//  CustomerLicencesSection.swift
//  LightTable
//
//  CU2: a customer page's Licences, read-only. Every photo licensed to the customer, as small
//  thumbnails with the licence details in a tooltip, or as a list (Thumbnails or List kept in preferences.json's `ui`).
//  Thumbnails come from the thumbnail cache; a photo whose file can't be found shows a placeholder with its name.
//  Nothing here changes a licence.
//  LIC3: a photo whose drive is away shows LightTable's cached preview of it; clicking one opens
//  its photoshoot (or gallery) when its file is reachable, else says which drive it is on. Looked for again when a drive
//  comes or goes.
//

import LightTableKit
import SwiftUI

struct CustomerLicencesSection: View {
    let photos: [CustomerPhoto]
    /// LIC3: the photoshoots whose cached previews stand in for a photo whose drive is away.
    var shoots: [Photoshoot] = []
    /// LIC4: the clients, whose folders a licence's release reference is relative to.
    var clients: [Client] = []
    /// LIC3: opens a reachable file in the app.
    var open: (URL) -> Void = { _ in }
    var settings: UISettings = .shared
    @State private var seen: [String: Seen] = [:]
    @State private var volumes = 0
    @State private var note: String?

    private struct Seen {
        var whereabouts: CustomerPhoto.Whereabouts
        var preview: URL?
    }

    private struct Lookup: Hashable {
        var paths: [[String]]
        var shoots: Int
        var volumes: Int
    }

    private static let words: [PresetsViewMode: (name: String, help: String)] = [
        .visual: ("Thumbnails", "Show the licensed photos as small thumbnails; hover over one for its licence"),
        .list: ("List", "Show the licences as a list"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SectionTitle(title: "Licences", detail: photos.count == 1 ? "1 photo" : "\(photos.count) photos")
                Spacer(minLength: 8)
                ViewModeSwitch(mode: settings.customerLicencesView, words: Self.words, onPage: true) { settings.customerLicencesView = $0 }
            }
            if let note { Text(note).font(Theme.TypeScale.caption).foregroundStyle(.secondary) }
            if settings.customerLicencesView == .list { list } else { grid }
        }
        .task(id: Lookup(paths: photos.map(\.paths), shoots: shoots.count, volumes: volumes)) {
            seen = photos.reduce(into: [:]) { out, photo in
                let whereabouts = photo.whereabouts()
                if case .file = whereabouts { out[photo.key] = Seen(whereabouts: whereabouts) } else {
                    out[photo.key] = Seen(whereabouts: whereabouts, preview: photo.cachedPreview(in: shoots))
                }
            }
            note = nil
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in volumes += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in volumes += 1 }
    }

    private func thumb(_ photo: CustomerPhoto, side: CGFloat) -> some View {
        let found = seen[photo.key]
        let image: URL? = switch found?.whereabouts {
        case let .file(url): url
        case nil: photo.file()
        default: found?.preview
        }
        return Button { click(photo, found?.whereabouts) } label: { LicencePhotoThumb(name: photo.name, image: image, side: side) }
            .buttonStyle(.plain)
    }

    private func click(_ photo: CustomerPhoto, _ whereabouts: CustomerPhoto.Whereabouts?) {
        switch whereabouts ?? photo.whereabouts() {
        case let .file(url): note = nil; open(url)
        case let .offline(volume): note = "\(photo.name): \(CustomerPhotoWords.notConnected(volume))."
        case .missing: note = "\(photo.name): \(CustomerPhotoWords.missing)."
        }
    }

    private func release(_ licence: Licence) -> ReleaseLink.State {
        ReleaseLink.state(of: licence, folder: ReleaseLink.folder(for: licence.customer, clients: clients))
    }

    private func status(_ photo: CustomerPhoto) -> [String] {
        switch seen[photo.key]?.whereabouts {
        case let .offline(volume): [CustomerPhotoWords.notConnected(volume)]
        case .missing: [CustomerPhotoWords.missing]
        default: []
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(photos) { photo in
                thumb(photo, side: 96)
                    .help(([photo.name] + status(photo) + photo.licences.map { LicenceSummary.details($0, release: release($0)) }).joined(separator: "\n"))
            }
        }
    }

    private var list: some View {
        let rows = photos.flatMap { photo in photo.licences.map { (photo, $0) } }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.1.id) { index, row in
                HStack(spacing: 12) {
                    thumb(row.0, side: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.0.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text([row.1.type.isEmpty ? "No type" : row.1.type, LicenceSummary.version(row.1), LicenceSummary.dates(row.1)].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let delivered = DeliveryWords.newest(row.1) {
                            Text(delivered).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        ReleaseLine(state: release(row.1)).foregroundStyle(.secondary)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(LicenceSummary.paid(row.1)).font(Theme.TypeScale.caption).foregroundStyle(row.1.isPaid ? .primary : .secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .help(LicenceSummary.details(row.1, release: release(row.1)))
                if index < rows.count - 1 { Divider().padding(.leading, 64) }
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// A licensed photo's thumbnail, of its file or (LIC3) its cached preview, or its name on a quiet placeholder when
/// there is neither.
private struct LicencePhotoThumb: View {
    let name: String
    let image: URL?
    let side: CGFloat

    var body: some View {
        Color.clear.frame(width: side, height: side)
            .overlay {
                if let image {
                    Thumbnail(url: image, fill: true, unreadable: side > 60 ? name : nil)
                } else {
                    Theme.raised.overlay {
                        if side > 60 {
                            Text(name).font(.system(size: 10)).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).lineLimit(3).padding(6)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).strokeBorder(Theme.hairline))
            .contentShape(Rectangle())
            .accessibilityLabel(name)
    }
}

/// CU2: a licence in words, for the tooltip and the list.
enum LicenceSummary {
    static func version(_ licence: Licence) -> String { LicenceWords.recordedVersion(licence) }

    static func dates(_ licence: Licence) -> String {
        switch (licence.startDate.isEmpty, licence.endDate.isEmpty) {
        case (true, true): ""
        case (false, true): "from \(licence.startDate)"
        case (true, false): "until \(licence.endDate)"
        case (false, false): "\(licence.startDate) to \(licence.endDate)"
        }
    }

    static func paid(_ licence: Licence) -> String {
        switch licence.paidStatus {
        case "paid": licence.paidDate.isEmpty ? "Paid" : "Paid \(licence.paidDate)"
        case "unpaid": "Unpaid"
        case "": "Paid: not said"
        default: licence.paidStatus
        }
    }

    /// Type, dates, territory, exclusivity, fee and paid, where it was published, each delivery (LIC4) and the release,
    /// in one line each that has one.
    static func details(_ licence: Licence, release: ReleaseLink.State = .none) -> String {
        let exclusive = switch licence.exclusivity {
        case Licence.exclusive: "Exclusive"
        case Licence.nonExclusive: "Non-exclusive"
        default: licence.exclusivity
        }
        let places = licence.published.filter { !$0.delivered }.map { [$0.channel, $0.url].filter { !$0.isEmpty }.joined(separator: " ") }.filter { !$0.isEmpty }
        let releaseLine = switch release {
        case .none: ""
        case let .found(url): DeliveryWords.release(url.lastPathComponent)
        case .missing: DeliveryWords.releaseMissing
        }
        return ([licence.type.isEmpty ? "Licence" : licence.type, version(licence), dates(licence), licence.territory, exclusive,
                 [licence.fee, paid(licence)].filter { !$0.isEmpty }.joined(separator: " · "),
                 places.isEmpty ? "" : "Published: " + places.joined(separator: ", ")]
                + licence.published.filter(\.delivered).map(DeliveryWords.line) + [releaseLine])
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
