//
//  Requirements.swift
//  LightTable
//
//  Which documents a gallery needs from its client (`requires` in gallery.json, contract section 4.4) and how far
//  each has got. Pure functions over the client's document list, so the checklist, the Home chip and the Publish
//  warning all agree. Publishing is only warned, never blocked.
//

import Foundation

/// How far one required document has got, worst first.
enum RequirementStatus: Int, Comparable, CaseIterable {
    case missing, expired, needed, sent, signed

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    init(_ status: DocumentStatus) {
        switch status {
        case .needed: self = .needed
        case .sent: self = .sent
        case .signed: self = .signed
        case .expired: self = .expired
        }
    }

    var label: String {
        switch self {
        case .missing: "Missing"
        case .expired: "Expired"
        case .needed: "Needed"
        case .sent: "Sent"
        case .signed: "Signed"
        }
    }

    var symbol: String {
        switch self {
        case .missing: "exclamationmark.circle"
        case .expired: "clock.badge.exclamationmark"
        case .needed: "circle.dashed"
        case .sent: "paperplane"
        case .signed: "checkmark.circle.fill"
        }
    }
}

struct RequirementItem: Identifiable, Hashable {
    let requirement: String
    let status: RequirementStatus
    /// The document that decided the status, or nil when there is none.
    let document: ClientDocument?
    var id: String { requirement }
    var label: String { Requirements.label(requirement) }
}

enum Requirements {
    static let release = DocumentType.release.rawValue
    static let contract = DocumentType.contract.rawValue
    static let consent = DocumentType.consent.rawValue
    static let builtIn = [release, contract, consent]

    /// What a gallery needs before `requires` is ever edited: a release when "Photo release required" is on, image
    /// consent when "Image consent" is.
    static func derived(release: Bool, consent: Bool) -> [String] {
        (release ? [Self.release] : []) + (consent ? [Self.consent] : [])
    }

    static func label(_ requirement: String) -> String {
        DocumentType(rawValue: requirement).map(\.label) ?? requirement
    }

    /// A built-in requirement is met by a document of that type; one of the user's own names by an "Other" document
    /// with that title, compared without regard to case or accents.
    static func matches(_ document: ClientDocument, _ requirement: String) -> Bool {
        if let type = DocumentType(rawValue: requirement), type != .other { return document.type == type }
        return document.type == .other && Tags.key(document.title) == Tags.key(requirement)
    }

    static func applies(_ document: ClientDocument, to galleryCode: String) -> Bool {
        document.gallery.map { $0.caseInsensitiveCompare(galleryCode) == .orderedSame } ?? true
    }

    /// One line per required document. Among the client's documents of the right kind for this gallery, one made for
    /// this gallery counts before one for all of the client's galleries, then the furthest along wins.
    static func checklist(requires: [String], documents: [ClientDocument], galleryCode: String, today: Date = .now) -> [RequirementItem] {
        requires.map { requirement in
            let candidates = documents.filter { matches($0, requirement) && applies($0, to: galleryCode) }
            let best = candidates.max { a, b in
                let ka = (a.gallery != nil, RequirementStatus(a.status(on: today)))
                let kb = (b.gallery != nil, RequirementStatus(b.status(on: today)))
                return ka.0 == kb.0 ? ka.1 < kb.1 : !ka.0
            }
            return RequirementItem(requirement: requirement, status: best.map { RequirementStatus($0.status(on: today)) } ?? .missing, document: best)
        }
    }

    /// What the Publish sheet warns about: every required document not signed, by name.
    static func warnings(_ items: [RequirementItem]) -> [String] {
        items.filter { $0.status != .signed }.map { item in
            switch item.status {
            case .missing: "\(item.label) is missing."
            case .needed: "\(item.label) is still needed."
            case .sent: "\(item.label) was sent but isn't signed yet."
            case .expired: "\(item.label) has expired."
            case .signed: ""
            }
        }
    }

    /// For the Home card's chip: how many are signed, and the worst status among them.
    static func summary(_ items: [RequirementItem]) -> (signed: Int, total: Int, worst: RequirementStatus)? {
        guard let worst = items.map(\.status).min() else { return nil }
        return (items.filter { $0.status == .signed }.count, items.count, worst)
    }
}
