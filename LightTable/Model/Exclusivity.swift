//
//  Exclusivity.swift
//  LightTable
//
//  Slice EX1: an exclusive agency is a customer (a client or a buyer marked "Exclusive agency").
//  A live licence to it, or any licence marked exclusive, holds the photo: every other customer's licence and every
//  channel record is refused. Such a licence can't be added while the photo is anywhere else. One check over both
//  records a photo has: its channel records (picks.json) and its licences (licences.json). Pure; the callers refuse
//  with the reason it gives, as the webshop rules do. No override: the record is removed by hand.
//  CU1: a licence to a Free site customer blocks every exclusive licence for good.
//  AG1: an agency flagged `rfExcludesFreeSites` can't place a photo royalty-free
//  while it is released free anywhere, and the reverse; rights-managed licences to it are untouched.
//

import Foundation

enum Exclusivity {
    /// The licences of one photo, with the names their customers are shown by and which customers are exclusive agencies.
    struct Licensed: Equatable, Sendable {
        var licences: [Licence] = []
        var names: [LicenceCustomer: String] = [:]
        var agencies: Set<LicenceCustomer> = []
        /// CU1: customers in the Free site category; a licence to one never ends, like a released-free channel record.
        var freeSites: Set<LicenceCustomer> = []
        /// CU2: a buyer given a folder, as the client it became: one party.
        var aliases: [LicenceCustomer: LicenceCustomer] = [:]

        func party(_ customer: LicenceCustomer) -> LicenceCustomer { aliases[customer] ?? customer }

        func name(_ customer: LicenceCustomer) -> String { names[customer] ?? names[party(customer)] ?? "another customer" }

        /// Exclusive by its own field, or because its customer is an exclusive agency.
        func isExclusive(_ licence: Licence) -> Bool {
            licence.exclusivity == Licence.exclusive || agencies.contains(party(licence.customer))
        }

        func same(_ a: LicenceCustomer, _ b: LicenceCustomer) -> Bool { party(a) == party(b) }

        /// AG1: agencies whose royalty-free placements may not sit beside a free site.
        var rfExcludesFreeSites: Set<LicenceCustomer> = []

        /// FU1: a customer made inside the licence sheet counts as its category and switch say before it is saved.
        mutating func include(newBuyer: LicenceFile.Buyer, as customer: LicenceCustomer) {
            if newBuyer.category == .exclusiveAgency { agencies.insert(customer) }
            if newBuyer.category == .freeSite { freeSites.insert(customer) }
            if newBuyer.rfExcludesFreeSites { rfExcludesFreeSites.insert(customer) }
        }

        func isFreeSite(_ licence: Licence) -> Bool { freeSites.contains(party(licence.customer)) }

        /// AG1: a royalty-free licence to such an agency, until the end of its end date (none, or unreadable: for good).
        func placesRoyaltyFree(_ licence: Licence, today: String) -> Bool {
            licence.isRoyaltyFree && rfExcludesFreeSites.contains(party(licence.customer)) && !licence.hasEnded(today: today)
        }
    }

    /// Everything exclusivity reads about one photo.
    struct Photo: Equatable, Sendable {
        var channels: [ChannelRecord] = []
        var licensed = Licensed()
        var list: [SalesChannel] = []
    }

    /// What is being sent: a channel record added, or a licence saved (added, or edited by its id).
    enum Send: Equatable, Sendable {
        case channel(String)
        case licence(Licence)
    }

    /// yyyy-MM-dd for `now`, the day an end date is compared with.
    static func today(_ now: Date = .now) -> String { LicenceFile.day(now) }

    /// An exclusive licence holds until the end of its end date; with no end date (or one that can't be read) it holds.
    static func holds(_ licence: Licence, in licensed: Licensed, today: String) -> Bool {
        licensed.isExclusive(licence) && !licence.hasEnded(today: today)
    }

    /// An exclusive licence whose end date has passed no longer blocks anything. Only exclusive licences expire; every
    /// channel record (a released-free one included) and every other licence counts whatever its dates.
    private static func lapsed(_ licence: Licence, in licensed: Licensed, today: String) -> Bool {
        licensed.isExclusive(licence) && !holds(licence, in: licensed, today: today)
    }

    private static func channelName(_ id: String, _ list: [SalesChannel]) -> String { list.first { $0.id == id }?.name ?? id }

    /// The live exclusive licences: the customers holding the photo.
    private static func holders(_ licensed: Licensed, today: String) -> [Licence] {
        licensed.licences.filter { holds($0, in: licensed, today: today) }
    }

    /// Who holds the photo exclusively now, for the photo panel's "Exclusive: <holder>" line; nil when no one does.
    static func holder(of photo: Photo, now: Date = .now) -> String? {
        holders(photo.licensed, today: today(now)).first.map { photo.licensed.name($0.customer) }
    }

    static func line(_ holder: String) -> String { "Exclusive: \(holder)" }

    /// Why `send` can't be made for this photo, in plain words, or nil when it can.
    static func blocker(for send: Send, in photo: Photo, now: Date = .now) -> String? {
        exclusive(send, in: photo, today: today(now)) ?? royaltyFree(send, in: photo, today: today(now))
    }

    private static func exclusive(_ send: Send, in photo: Photo, today: String) -> String? {
        let licensed = photo.licensed
        switch send {
        case let .channel(id):
            guard let held = holders(licensed, today: today).first else { return nil }
            return heldBy(licensed.name(held.customer), so: "it can't also go on \(channelName(id, photo.list))")
        case let .licence(licence):
            let name = licensed.name(licence.customer)
            let previous = licensed.licences.first { $0.id == licence.id }
            let takes = holds(licence, in: licensed, today: today)
                && !(previous.map { holds($0, in: licensed, today: today) } ?? false)
            // Editing a licence already on the record (its paid status, say) is never blocked, unless it now becomes
            // one that holds the photo.
            guard previous == nil || takes else { return nil }
            var others = licensed
            others.licences.removeAll { $0.id == licence.id }
            // The holder's own further licences (a renewal) are the same party.
            if let held = holders(others, today: today).first(where: { !licensed.same($0.customer, licence.customer) }) {
                return heldBy(licensed.name(held.customer), so: "it can't also be licensed to \(name)")
            }
            guard takes else { return nil }
            if let record = photo.channels.compactMap(\.channel).first {
                let channel = channelName(record, photo.list)
                if SalesChannel.releasesFree(record, in: photo.list) {
                    return "This photo is released free on \(channel), which never ends, so it can't be licensed exclusively to \(name)."
                }
                return "This photo already has a \(channel) record, so it can't be licensed exclusively to \(name). Remove that record first if it should go."
            }
            if let free = others.licences.first(where: { !others.same($0.customer, licence.customer) && others.freeSites.contains(others.party($0.customer)) }) {
                return "This photo is released free on \(licensed.name(free.customer)), which never ends, so it can't be licensed exclusively to \(name)."
            }
            if let other = others.licences.first(where: { !others.same($0.customer, licence.customer) && !lapsed($0, in: others, today: today) }) {
                return "This photo is already licensed to \(licensed.name(other.customer)), so it can't be licensed exclusively to \(name). Remove that licence first if it should go."
            }
            return nil
        }
    }

    /// AG1: a royalty-free placement with a flagged agency and a free release (a released-free channel record, or a
    /// licence to a Free site customer) exclude each other. Edits follow EX1: refused only when the edit makes the
    /// licence one that excludes.
    private static func royaltyFree(_ send: Send, in photo: Photo, today: String) -> String? {
        let licensed = photo.licensed
        let placed = { (others: Licensed) in others.licences.first { others.placesRoyaltyFree($0, today: today) } }
        switch send {
        case let .channel(id):
            guard SalesChannel.releasesFree(id, in: photo.list), let rf = placed(licensed) else { return nil }
            return placedWith(licensed.name(rf.customer), so: "it can't also be released free on \(channelName(id, photo.list))")
        case let .licence(licence):
            let previous = licensed.licences.first { $0.id == licence.id }
            var others = licensed
            others.licences.removeAll { $0.id == licence.id }
            if licensed.placesRoyaltyFree(licence, today: today), !(previous.map { licensed.placesRoyaltyFree($0, today: today) } ?? false) {
                let agency = licensed.name(licence.customer)
                let free = photo.channels.compactMap(\.channel).first { SalesChannel.releasesFree($0, in: photo.list) }
                    .map { channelName($0, photo.list) }
                    ?? others.licences.first(where: others.isFreeSite).map { licensed.name($0.customer) }
                guard let free else { return nil }
                return "This photo is released free on \(free), which never ends, so it can't be placed royalty-free with \(agency). A rights-managed licence to \(agency) is still possible."
            }
            if licensed.isFreeSite(licence), !(previous.map(licensed.isFreeSite) ?? false), let rf = placed(others) {
                return placedWith(licensed.name(rf.customer), so: "it can't also be released free on \(licensed.name(licence.customer))")
            }
            return nil
        }
    }

    private static func placedWith(_ agency: String, so consequence: String) -> String {
        "This photo is placed royalty-free with \(agency), which doesn't take photos that are also on free sites, so \(consequence). Remove the \(agency) licence first if that has ended."
    }

    private static func heldBy(_ holder: String, so consequence: String) -> String {
        "This photo is held exclusively by \(holder), so \(consequence). Remove the \(holder) licence first if that has ended."
    }
}
