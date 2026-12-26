//
//  ExampleCustomers.swift
//  LightTableTests
//
//  Made-up customers, export requirements and sales channels for the tests. The app itself starts with none of them:
//  its customer and channel lists are empty until the user adds to them.
//

import Foundation

extension SalesChannel {
    static let examples = [
        SalesChannel(id: "own-shop", name: "Own shop"),
        SalesChannel(id: "marketplace", name: "Marketplace"),
        SalesChannel(id: "stock", name: "Stock"),
        SalesChannel(id: "pexels", name: "Pexels", releasedFree: true),
        SalesChannel(id: "exhibition", name: "Exhibition"),
        SalesChannel(id: "direct-sale", name: "Direct sale"),
    ]
}

extension ExportPresetSeeds {
    /// Every number here is invented; none is a real agency's or marketplace's term.
    /// Agencia: a hard minimum long side, the export is off below it.
    static let agencia = ExportTarget(minLongSide: 5432, blocks: true)
    /// Marketplace Art: both sides and a file size, which only warn. Marked as not confirmed.
    static let marketplaceArt = ExportTarget(minLongSide: 2345, minShortSide: 1234, maxMegabytes: 77, confirmed: false)

    /// Customer name and requirements, put on that customer's record once (licences.json `seededExportTargets`).
    static let customers: [(name: String, target: ExportTarget)] = [("Agencia", agencia), ("Marketplace Art", marketplaceArt)]
    /// Marketplace Art is no customer yet: seeded as an agency kept in licences.json, as Agencia is.
    static let marketplaceArtBuyer = LicenceFile.Buyer(id: "marketplace-art", name: "Marketplace Art", source: "Sales channel", category: .agency)
}

extension Library {
    /// Two invented agencies, one per rule the tests need: Testagency is exclusive (EX1);
    /// Agencia is not, and its royalty-free placements exclude free sites (AG1).
    static let seededAgencies = [LicenceFile.Buyer(id: "testagency", name: "Testagency", source: "Agency", category: .exclusiveAgency),
                                 LicenceFile.Buyer(id: "agencia", name: "Agencia", source: "Agency", category: .agency, rfExcludesFreeSites: true)]

    /// EX1: adds each seeded agency as a buyer once, unless a client or buyer of that name exists (licences.json notes
    /// it was seeded, so one removed by hand stays removed). Nothing is written while licences.json can't be.
    func seedExclusiveAgencies(_ agencies: [LicenceFile.Buyer] = seededAgencies) async {
        guard licences.writable, licences.problem == nil else { return }
        for agency in agencies {
            let named = { (name: String) in name.caseInsensitiveCompare(agency.name) == .orderedSame }
            if allClients.contains(where: { named($0.name) }) || licences.buyers.contains(where: { named($0.name) }) { continue }
            _ = await changeLicences(.seedAgency(agency))
        }
    }

    /// EXP1: Marketplace Art as an agency (once, as Agencia was), then each seeded customer's requirements once: on its
    /// client.json when a client of that name has a folder, else on the buyer of that name. A record that already holds
    /// requirements (even ones this build can't read) is left as it is. Nothing is written while licences.json can't be.
    func seedExportPresets(_ seeds: [(name: String, target: ExportTarget)] = ExportPresetSeeds.customers) async {
        await seedExclusiveAgencies([ExportPresetSeeds.marketplaceArtBuyer])
        guard licences.writable, licences.problem == nil else { return }
        for (name, target) in seeds where !licences.seededExportTargets.contains(name) {
            let named = { (other: String) in other.caseInsensitiveCompare(name) == .orderedSame }
            var buyerID: String?
            if var client = allClients.first(where: { named($0.name) && $0.folder != nil }), let folder = client.folder {
                if JSONFile.read(ClientStore.recordURL(in: folder))?[ExportTarget.key] == nil {
                    client.exportTarget = target
                    guard (try? ClientStore.write(client)) != nil else { continue }
                    reloadClients()
                }
            } else {
                buyerID = licences.buyers.first { named($0.name) }?.id
            }
            _ = await changeLicences(.seedExportTarget(name: name, target: target, buyerID: buyerID))
        }
    }
}
