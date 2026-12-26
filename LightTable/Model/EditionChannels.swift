//
//  EditionChannels.swift
//  LightTable
//
//  EDN1c: the sales channels read the edition register. A channel's sold count is the
//  register's prints on it, never picks.json's `sold`, which is imported into the register once and then left as it
//  was on disk. An allocation (still picks.json's `edition_allocation`) limits how many of the 7 a channel may sell,
//  never which numbers: numbers run in global sale order.
//

import Foundation

/// What one image's edition register says about its channels.
struct ChannelEdition: Equatable, Sendable {
    /// Public prints holding a place in the edition (sold, reserved or another tool's state), per channel id.
    var held: [String: Int] = [:]
    /// Channels whose picks.json `sold` count is in the register already.
    var imported: Set<String> = []

    init(prints: [EditionPrint], imported: Set<String> = []) {
        for print in EditionRules.active(EditionPrint.publicKind, in: prints) where !print.channel.isEmpty {
            held[print.channel, default: 0] += 1
        }
        self.imported = imported
    }

    init(_ contents: EditionFile.Contents, photo: LicencePhoto) {
        self.init(prints: contents.prints(for: photo), imported: contents.importedSold(for: photo))
    }

    func held(on channel: String?) -> Int { channel.flatMap { held[$0] } ?? 0 }

    /// picks.json `sold` counts (per channel id, summed) not imported yet.
    func pending(_ channels: [ChannelRecord]) -> [String: Int] {
        var out: [String: Int] = [:]
        for record in channels where record.readable {
            guard let channel = record.channel, let sold = record.sold, sold > 0, !imported.contains(channel) else { continue }
            out[channel] = WebshopJSON.saturatingSum(out[channel] ?? 0, sold)
        }
        return out
    }

    /// Why a print can't be recorded on `channel` because its allocation is used up, or nil. Only a public print counts
    /// against an allocation; a channel without one may sell any of the 7.
    func allocationRefusal(_ print: EditionPrint, allocations: [String: Int], list: [SalesChannel]) -> String? {
        guard print.kind == EditionPrint.publicKind, print.isActive, let cap = allocations[print.channel],
              held(on: print.channel) >= cap else { return nil }
        return EditionWords.allocationUsed(list.first { $0.id == print.channel }?.name ?? print.channel, cap: cap)
    }
}

/// The one-time import of picks.json `sold` counts into the register.
enum EditionImport {
    struct Item: Equatable, Sendable {
        /// The final's path in the Finals folder.
        let key: String
        let counts: [String: Int]
    }

    /// The finals with Limited edition ticked whose picks.json `sold` counts are not in the register yet. `edition`
    /// gives the register's view of a final's image, nil while its image is not known (it is then left for later).
    /// A final that is not a limited edition is never imported: the register holds limited editions only.
    static func pending(webshop: [String: Webshop], channels: [String: [ChannelRecord]],
                        edition: (String) -> ChannelEdition?) -> [Item] {
        channels.keys.sorted().compactMap { key in
            guard webshop[key]?.rights.limited == true, let records = channels[key], let known = edition(key) else { return nil }
            let counts = known.pending(records)
            return counts.isEmpty ? nil : Item(key: key, counts: counts)
        }
    }
}
