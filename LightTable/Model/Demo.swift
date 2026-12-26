//
//  Demo.swift
//  LightTable
//
//  Three example galleries, so the app looks full on first launch. Placeholder photos are generated only into an
//  empty example folder; scripts/example-photos.sh can fill them with copies of real photos first.
//  They live in ~/Library/Application Support/LightTable/Examples as ordinary Finals folders, two with subfolders
//  (so they show sets) and with their own sidecars, so everything works on them exactly as on a real gallery.
//  View › Show Example Galleries hides them. Their web addresses are fictional (example.com and example.org).
//

import AppKit
import UniformTypeIdentifiers

enum Demo {
    struct Spec {
        let name: String
        /// Subfolder and photo count; "" is loose photos in the gallery folder itself.
        let sets: [(String, Int)]
        let seed: UInt64
        let prefix: String
        let night: Bool
        /// Sky, glow and ground colours the photos are drawn from.
        let palettes: [(NSColor, NSColor, NSColor)]
        let configure: (Gallery) -> Void

        var count: Int { sets.reduce(0) { $0 + $1.1 } }
    }

    /// Snapshots point this at a temporary folder, so they always draw generated placeholders, never real photos.
    /// The unit tests get a temporary folder of their own, as PreviewCache.root.
    static var folder = NSClassFromString("XCTestCase") != nil
        ? FileManager.default.runTemporaryDirectory.appending(path: "LightTableTestExamples-\(getpid())/Examples", directoryHint: .isDirectory)
        : URL.applicationSupportDirectory.appending(path: "LightTable/Examples")

    static let specs: [Spec] = [
        Spec(name: "Anna & Tomás, Sintra", sets: [("", 4), ("Getting Ready", 8), ("Ceremony", 10), ("Portraits", 10)], seed: 7, prefix: "AT", night: false, palettes: [
            (rgb(0xF6D5B8), rgb(0xE79A84), rgb(0x5B4A55)),
            (rgb(0xFBE7C6), rgb(0xC9D7C1), rgb(0x46574A)),
            (rgb(0xE8E2F0), rgb(0xBFA6C9), rgb(0x4B4157)),
            (rgb(0xFFF1DE), rgb(0xF2B880), rgb(0x6A4E3A)),
        ]) { g in
            g.type = .client
            g.site = "gallery.example.com"
            g.downloads = .full
            g.originalsURL = "https://drive.proton.me/urls/EXAMPLE#example"
            g.releaseRequired = true
            g.consent = true
            g.state = .dev
            g.profiles = [
                Profile(id: "anna", name: "Anna Ferreira", email: "anna@example.com", pin: "418302", linkToken: Gallery.freshToken()),
                Profile(id: "tomas", name: "Tomás Ribeiro", email: "tomas@example.com", pin: "730915", linkToken: Gallery.freshToken()),
                Profile(id: "helena", name: "Helena (Anna's mum)", pin: "264871", linkToken: Gallery.freshToken(), downloads: .web),
            ]
            g.master = MasterAccess(enabled: true, open: false, pin: "905517")
            g.client = Client(name: "Anna Ferreira & Tomás Ribeiro", email: "anna@example.com",
                              notes: "Wedding in Sintra. Album proofs due a month after the day.")
            seedCull(g)
        },
        Spec(name: "Street & Protest", sets: [("", 20)], seed: 23, prefix: "NN", night: true, palettes: [
            (rgb(0x0F1030), rgb(0x5B2A86), rgb(0x05050F)),
            (rgb(0x091A2F), rgb(0x1F7A8C), rgb(0x03080F)),
            (rgb(0x1A0B24), rgb(0xD64F8C), rgb(0x07030B)),
            (rgb(0x14142B), rgb(0xF29E4C), rgb(0x06060E)),
        ]) { g in
            g.type = .press
            g.site = "press.example.org"
            g.downloads = .web
            g.masterDownloads = .web
            g.profiles = [
                Profile(id: "mara", name: "Mara Okafor", email: "mara@example.com", pin: "552190", linkToken: Gallery.freshToken()),
            ]
            g.master = MasterAccess(enabled: true, open: true, pin: "118844")
            g.client = Client(name: "The Example Post", email: "picture.desk@example.org", notes: "Picture desk. Web-size downloads only.")
            seedCull(g)
        },
        Spec(name: "Coastal Portraits", sets: [("Morning", 9), ("Golden Hour", 9)], seed: 41, prefix: "CP", night: false, palettes: [
            (rgb(0xDCE9F2), rgb(0x9CC3D5), rgb(0x3E5A66)),
            (rgb(0xF4EBDD), rgb(0xD9C3A5), rgb(0x5E5A4E)),
            (rgb(0xFCE3C4), rgb(0xF3A76B), rgb(0x45505A)),
        ]) { g in
            g.type = .portfolio
            g.site = "gallery.example.com"
            g.state = .live
            g.downloads = .off
            g.master = MasterAccess(enabled: true, open: true, pin: "330276")
        },
    ]

    /// Each example's persona (by name), tags, and the set whose first photo is its cover.
    static let alphaThree: [String: (persona: String, tags: [String], coverSet: String?)] = [
        "Anna & Tomás, Sintra": ("Studio", ["Wedding", "Portrait"], "Portraits"),
        "Street & Protest": ("Studio", ["Editorial", "Street"], nil),
        "Coastal Portraits": ("Portfolio", ["Portrait", "Travel"], "Golden Hour"),
    ]

    /// The example Studio persona's Clients and Templates folders, beside the example galleries.
    static var clientsFolder: URL { folder.deletingLastPathComponent().appending(path: "Example Clients", directoryHint: .isDirectory) }
    static var templatesFolder: URL { folder.deletingLastPathComponent().appending(path: "Example Templates", directoryHint: .isDirectory) }

    /// Gives the example Studio persona its Clients and Templates folders, and fills them the first time only:
    /// made-up clients (example.com addresses, a drama-range phone number) with placeholder PDFs drawn here.
    @MainActor
    static func prepareClients(personas: PersonaRegistry, galleries: [Gallery]) {
        guard var studio = personas.personas.first(where: { $0.isExample && $0.name == "Studio" }) else { return }
        if studio.clientsFolder == nil || studio.templatesFolder == nil {
            if !FileManager.default.fileExists(atPath: templatesFolder.path) {
                try? FileManager.default.createDirectory(at: templatesFolder, withIntermediateDirectories: true)
                for name in ["Wedding contract", "Photo release", "Image consent form"] {
                    placeholderPDF(title: name, subtitle: "Template", to: templatesFolder.appending(path: name + ".pdf"))
                }
            }
            if !FileManager.default.fileExists(atPath: clientsFolder.path) {
                try? FileManager.default.createDirectory(at: clientsFolder, withIntermediateDirectories: true)
                fillClients(studio: studio.id, galleries: galleries)
            }
            studio.clientsFolder = studio.clientsFolder ?? FolderRef(clientsFolder)
            studio.templatesFolder = studio.templatesFolder ?? FolderRef(templatesFolder)
            personas.update(studio)
        }
        if let wedding = galleries.first(where: { $0.folder.lastPathComponent == specs[0].name }), wedding.requires == nil {
            wedding.requires = [Requirements.contract, Requirements.release, Requirements.consent]
        }
    }

    /// Two made-up photoshoots for the examples (alpha 34), in memory only, never written: the wedding with its
    /// gallery, and one with no gallery, a normal state.
    @MainActor
    static func photoshoots(personas: PersonaRegistry, galleries: [Gallery]) -> [Photoshoot] {
        func persona(_ name: String) -> String { personas.personas.first { $0.isExample && $0.name == name }?.id ?? "" }
        let wedding = specs[0].name
        let client = galleries.first { $0.folder.lastPathComponent == wedding }?.client?.id
        // Alpha 35: the wedding's originals are its own example photos, so its screen has a grid to pick from; alpha 39:
        // its Finals are the same example photos, so the Finals side has one too.
        func record(_ name: String, _ kind: GalleryType, _ persona: String, client: String?, galleries: [String]) -> PhotoshootRecord {
            let examples = galleries.first.map { folder.appending(path: $0).path } ?? ""
            return PhotoshootRecord(id: "example-" + Gallery.uniqueSlug(for: name, taken: [], fallback: "photoshoot"), name: name, kind: kind,
                                    persona: persona, client: client, created: .distantPast, finalsPath: examples,
                                    photoDumpPath: examples, backups: [],
                             galleries: galleries.map { .init(folder: $0, sidecar: $0 + "/" + Gallery.sidecarName) })
        }
        return [
            Photoshoot(folder: folder, record: record(wedding, .client, persona("Studio"), client: client, galleries: [wedding]), isDemo: true),
            Photoshoot(folder: folder.appending(path: "Rooftops at Dusk", directoryHint: .isDirectory),
                       record: record("Rooftops at Dusk", .portfolio, persona("Portfolio"), client: nil, galleries: []), isDemo: true),
        ]
    }

    @MainActor
    private static func fillClients(studio: String, galleries: [Gallery]) {
        let day = { (offset: Int) in Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: .now)) }
        let weddingCode = galleries.first { $0.folder.lastPathComponent == specs[0].name }?.proofCode
        func make(_ client: Client, phone: String, documents: [(ClientDocument, Bool)]) {
            var record = client
            record.persona = studio
            record.phone = phone
            guard let made = try? ClientStore.create(record, in: clientsFolder), let folder = made.folder else { return }
            var list: [ClientDocument] = []
            for (document, hasFile) in documents {
                var d = document
                if hasFile {
                    let files = DocumentStore.filesFolder(folder)
                    try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
                    let name = d.title + ".pdf"
                    placeholderPDF(title: d.title, subtitle: made.name, to: files.appending(path: name))
                    d.file = name
                }
                list.append(d)
            }
            try? DocumentStore.write(list, in: folder)
        }
        make(Client(name: "Anna Ferreira & Tomás Ribeiro", email: "anna@example.com", notes: "Wedding in Sintra. Album proofs due a month after the day."),
             phone: "+44 20 7946 0018", documents: [
                (ClientDocument(type: .contract, title: "Wedding contract", status: .signed, sent: day(-60), signed: day(-52)), true),
                (ClientDocument(type: .release, title: "Photo release", status: .sent, sent: day(-3), gallery: weddingCode), true),
                (ClientDocument(type: .consent, title: "Image consent", status: .needed, gallery: weddingCode), false),
             ])
        make(Client(name: "The Example Post", email: "picture.desk@example.org", notes: "Picture desk. Web-size downloads only."),
             phone: "+44 20 7946 0144", documents: [
                (ClientDocument(type: .contract, title: "Licence agreement 2025", status: .signed, sent: day(-400), signed: day(-395), expires: day(-30)), true),
                (ClientDocument(type: .other, title: "Accreditation letter", status: .signed, signed: day(-20)), true),
             ])
        make(Client(name: "Jordan Lee", email: "jordan@example.com", notes: "Portrait photoshoot, date to be set."),
             phone: "", documents: [
                (ClientDocument(type: .contract, title: "Portrait contract", status: .needed), false),
             ])
    }

    /// A one-page PDF with a title and a line of grey text bars, standing in for a real document.
    static func placeholderPDF(title: String, subtitle: String, to url: URL) {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (title as NSString).draw(at: CGPoint(x: 64, y: 740), withAttributes: [.font: NSFont.systemFont(ofSize: 26, weight: .semibold)])
        (subtitle + " · placeholder, not a real document" as NSString).draw(at: CGPoint(x: 64, y: 712),
            withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.gray])
        ctx.setFillColor(NSColor(white: 0.88, alpha: 1).cgColor)
        for line in 0..<18 {
            ctx.fill(CGRect(x: 64, y: 660 - CGFloat(line) * 24, width: line % 5 == 4 ? 280 : 467, height: 9))
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
    }

    /// The example galleries' folders, generating any that are missing. Slow the first time only.
    static func prepare() async -> [URL] {
        await Task.detached(priority: .userInitiated) {
            specs.map { spec in
                let url = folder.appending(path: spec.name)
                // Photos already there (scripts/example-photos.sh copies real ones in) are kept as they are.
                if FolderScan.photos(in: url).isEmpty { generate(spec, into: url) }
                return url
            }
        }.value
    }

    @MainActor
    static func configureIfNew(_ gallery: Gallery) {
        guard !FileManager.default.fileExists(atPath: gallery.sidecarURL.path),
              let spec = specs.first(where: { $0.name == gallery.folder.lastPathComponent }) else { return }
        gallery.name = spec.name
        spec.configure(gallery)
        gallery.save()
    }

    /// Alpha 3's fields for an example gallery made before them: its example persona, tags and cover. Left alone
    /// once the gallery has a persona or tags of its own.
    @MainActor
    static func fillPersonaAndTags(_ gallery: Gallery, personas: PersonaRegistry) {
        guard gallery.persona == nil, gallery.tags.isEmpty, let extra = alphaThree[gallery.folder.lastPathComponent] else { return }
        gallery.persona = personas.personas.first { $0.isExample && $0.name == extra.persona }?.id
        gallery.tags = extra.tags
        if let set = extra.coverSet { gallery.coverKey = gallery.photos.first { $0.set == set }?.id }
    }

    /// A first pass already made, so ratings and flags show on first launch.
    private static func seedCull(_ gallery: Gallery) {
        for (index, photo) in gallery.photos.enumerated() {
            let rating = [0, 3, 0, 4, 2, 5, 0, 3, 0, 1, 4, 0][index % 12]
            gallery.setRating(rating, for: [photo.id])
            if rating >= 4 { gallery.toggleFlag(.pick, for: [photo.id]) }
            if index % 9 == 8 { gallery.toggleFlag(.reject, for: [photo.id]) }
        }
    }

    // MARK: Drawing

    private static func generate(_ spec: Spec, into url: URL) {
        var rng = SplitMix(seed: spec.seed)
        var number = 2140
        for (set, count) in spec.sets {
            let dir = set.isEmpty ? url : url.appending(path: set)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for _ in 0..<count {
                number += 3
                let portrait = rng.next() % 3 == 0
                let size = portrait ? CGSize(width: 1200, height: 1800) : CGSize(width: 1800, height: 1200)
                let palette = spec.palettes[Int(rng.next() % UInt64(spec.palettes.count))]
                guard let image = draw(size: size, palette: palette, night: spec.night, rng: &rng) else { continue }
                let file = dir.appending(path: String(format: "%@_%04d.jpg", spec.prefix, number))
                guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                CGImageDestinationFinalize(destination)
            }
        }
    }

    private static func draw(size: CGSize, palette: (NSColor, NSColor, NSColor), night: Bool, rng: inout SplitMix) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let (top, bottom, ground) = palette
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let sky = CGGradient(colorsSpace: space, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width * rng.unit(0.2, 0.8), y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

        // A sun or a streetlight glow.
        let glow = CGPoint(x: size.width * rng.unit(0.15, 0.85), y: size.height * rng.unit(0.45, 0.8))
        let glowColour = (night ? bottom : NSColor.white).withAlphaComponent(night ? 0.75 : 0.65)
        let radial = CGGradient(colorsSpace: space, colors: [glowColour.cgColor, glowColour.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(radial, startCenter: glow, startRadius: 0, endCenter: glow, endRadius: size.width * rng.unit(0.25, 0.5), options: [])

        // Bokeh.
        for _ in 0..<Int(rng.unit(8, night ? 40 : 18)) {
            let r = size.width * rng.unit(0.01, night ? 0.05 : 0.035)
            let c = CGPoint(x: size.width * rng.unit(0, 1), y: size.height * rng.unit(0.25, 1))
            let colour = (rng.next() % 2 == 0 ? bottom : NSColor.white).withAlphaComponent(rng.unit(0.08, night ? 0.4 : 0.22))
            ctx.setFillColor(colour.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }

        // Two layers of rolling ground, the far one lighter.
        for layer in 0..<2 {
            let base = size.height * (layer == 0 ? rng.unit(0.3, 0.42) : rng.unit(0.12, 0.24))
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: base))
            var x: CGFloat = 0
            while x < size.width {
                let step = size.width * rng.unit(0.15, 0.35)
                path.addQuadCurve(to: CGPoint(x: x + step, y: base + size.height * rng.unit(-0.06, 0.08)),
                                  control: CGPoint(x: x + step / 2, y: base + size.height * rng.unit(-0.04, 0.12)))
                x += step
            }
            path.addLine(to: CGPoint(x: x, y: 0))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(ground.withAlphaComponent(layer == 0 ? 0.55 : 0.92).cgColor)
            ctx.fillPath()
        }

        // A soft vignette, as a lens would.
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let vignette = CGGradient(colorsSpace: space, colors: [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.28).cgColor] as CFArray, locations: [0.55, 1])!
        ctx.drawRadialGradient(vignette, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: hypot(size.width, size.height) / 2, options: [.drawsAfterEndLocation])
        return ctx.makeImage()
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// A seeded generator, so the demo photos come out the same on every Mac.
struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        low + (high - low) * CGFloat(next() % 10_000) / 10_000
    }
}
