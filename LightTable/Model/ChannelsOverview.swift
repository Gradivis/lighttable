//
//  ChannelsOverview.swift
//  LightTable
//
//  Slice C1c: the Channels section under Videos on the Finals side, read only. Pure: rows from what is read.
//

import Foundation

struct ChannelsOverviewRow: Equatable, Identifiable {
    let key: String
    let fileName: String
    let title: String
    /// "Channel: status" for each record, comma separated.
    let channelsText: String
    /// Public prints still unallocated (EDN1c: still free in the edition register); nil unless Limited edition is on,
    /// or while the register's view of the image is not known.
    let remaining: Int?
    let totalSold: Int

    var id: String { key }

    var remainingText: String { remaining.map(String.init) ?? "-" }
}

enum ChannelsOverview {
    static let emptyLine = "No photos on a channel yet."
    static let unreadableLine = "Photoshoot data unreadable"

    /// EDN1c: with `prints` (each final's edition prints, by key), what is left and sold comes from the register; a key
    /// missing from it is a final whose image is not known yet.
    static func rows(webshop: [String: Webshop], channels: [String: [ChannelRecord]], list: [SalesChannel],
                     prints: [String: [EditionPrint]]? = nil,
                     filterChannel: String? = nil, filterStatus: ChannelStatus? = nil) -> [ChannelsOverviewRow] {
        let filtering = filterChannel != nil || filterStatus != nil
        let keys = Set(webshop.filter { $0.value.include }.keys).union(channels.filter { !$0.value.isEmpty }.keys)
        return keys.sorted().compactMap { key in
            let records = channels[key] ?? []
            if filtering {
                let match = records.contains { record in
                    (filterChannel == nil || record.channel == filterChannel) && (filterStatus == nil || record.status == filterStatus)
                }
                guard match else { return nil }
            }
            let block = webshop[key]
            let texts = records.compactMap { record -> String? in
                guard record.readable, let id = record.channel else { return nil }
                let name = list.first { $0.id == id }?.name ?? id
                return "\(name): \(record.status?.label ?? "No status")"
            }
            let limited = block?.rights.limited ?? false
            if let prints {
                let known = prints[key]
                let held = known.map { EditionRules.active(EditionPrint.publicKind, in: $0) } ?? []
                return ChannelsOverviewRow(key: key, fileName: (key as NSString).lastPathComponent, title: block?.title ?? "",
                                           channelsText: texts.joined(separator: ", "),
                                           remaining: limited && known != nil ? max(0, EditionRules.publicPrints - held.count) : nil,
                                           totalSold: held.filter { $0.state == EditionPrint.sold }.count)
            }
            let allocated = records.compactMap(\.editionAllocation).reduce(0, +)
            return ChannelsOverviewRow(key: key, fileName: (key as NSString).lastPathComponent, title: block?.title ?? "",
                                       channelsText: texts.joined(separator: ", "),
                                       remaining: limited ? max(0, WebshopEdition.publicPrints - allocated) : nil,
                                       totalSold: records.compactMap(\.sold).reduce(0, +))
        }
    }
}
