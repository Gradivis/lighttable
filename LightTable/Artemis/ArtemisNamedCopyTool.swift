//
//  ArtemisNamedCopyTool.swift
//  LightTable
//
//  MCP-MOVE (2026-12-12): copy_originals_named copies chosen originals, by file name, stem or number range, from a
//  folder into a photoshoot's RAW Workbench folder through Library.copyIntoWorkbench (Ingest's checked copy: the same
//  name and bytes skipped, the same name and other bytes copied beside, never replaced; the source only read). The one
//  relaxation of the ingest rules (approved 2026-12-12): the source may be inside another photoshoot's RAW Workbench
//  folder, read only. Behind the same switch as ingest: off, it asks with the matched names and Do It matches again.
//

import Foundation

/// MCP-MOVE: what copy_originals_named was asked and the files it matched; Do It refuses when they now differ.
struct NamedCopy: Equatable {
    var shoot: Photoshoot.ID
    var source: URL
    var names: [String]
    /// The matched files' paths, in the source's order.
    var files: [String]
}

struct NamedMatch: Equatable {
    var name: String
    var range: Bool
    var files: [URL]
}

extension ArtemisTools {
    var namedCopyTools: [Tool] {
        let allow = " Runs at once when Allow the assistant to ingest and back up is on in Settings › Assistant; otherwise it needs confirmation: nothing happens until the user chooses Do It in LightTable."
        return [
            Tool(name: "copy_originals_named",
                 description: "Copy chosen photos and clips from a folder into a photoshoot's RAW Workbench folder, as ingest does but only the files named: each name is an exact file name, a stem without extension (any photo or clip extension), or a range \"5DM04154-5DM04292\" or \"04154-04292\" (the same prefix at both ends, compared without case; the number at the end of each file's stem, both ends included; a range with no prefix matches any prefix). Files are found in source and the folders below it, at most \(Library.maxNamedFiles) in all; a range of more than \(Library.maxNamedRange) numbers is refused. A name matching nothing (a range with two prefixes or the higher number first included) is reported and the others still go; refused only when nothing matches. Ingest's rules: each copy is checked by reading it back; the same name and bytes is skipped (already_there); the same name and other bytes is a conflict copied beside the file there, which is never replaced; the source is only read, never moved, changed or deleted. Unlike ingest, source may be another photoshoot's RAW Workbench folder or a folder inside it (copy only); never this photoshoot's own RAW Workbench folder or its own folder, the Photography Vault or a backup destination. Refused while an ingest into the photoshoot runs, while a run from another card can still be resumed, or when its RAW Workbench folder can't be reached or made. Returns at once with files_planned and each name's matches; follow it with get_job." + allow,
                 inputSchema: ["type": "object", "properties": [
                    "photoshoot": ["type": "string", "description": "The photoshoot to copy into, by its id from list_photoshoots."],
                    "source": ["type": "string", "description": "An absolute path to the folder to copy from, there now. Only read."],
                    "names": ["type": "array", "minItems": 1, "maxItems": .number(Double(Library.maxNamedEntries)), "items": ["type": "string"],
                              "description": "File names, stems or ranges."]],
                    "required": ["photoshoot", "source", "names"], "additionalProperties": false],
                 mayNeedConfirmation: true) { [self] a in try await copyOriginalsNamed(a) },
        ]
    }

    private func copyOriginalsNamed(_ a: [String: JSON]) async throws -> ToolResult {
        try only(a, ["photoshoot", "source", "names"])
        let shoot = try photoshootArgument(a)
        let source = try folder(a, "source")
        guard let values = a["names"]?.arrayValue, !values.isEmpty else { throw ToolError("names must list at least one file name, stem or range.") }
        guard values.count <= Library.maxNamedEntries else { throw ToolError("At most \(Library.maxNamedEntries) names at a time.") }
        let names = try values.map { value -> String in
            guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw ToolError("Each name is text: a file name, a stem or a range.") }
            guard !text.contains("/"), !Self.hasHiddenCharacters(text) else { throw ToolError("\u{201C}\(text)\u{201D}: give a file name, not a path, with no control or formatting characters.") }
            return text
        }
        let (copy, matches) = try await library.artemisNamedCopy(shoot, from: source, names: names)
        let found: JSON = .array(matches.map { match in
            ["name": .string(match.name), "kind": .string(match.range ? "range" : "name"), "matched": .number(Double(match.files.count)),
             "files": .array(match.files.prefix(20).map { .string($0.lastPathComponent) })]
        })
        let missing = matches.filter(\.files.isEmpty).map(\.name)
        guard switches.ingest else {
            return try ask(library.artemisNamedCopyQuestion(shoot, copy, missing: missing), .copyOriginalsNamed(copy))
        }
        let planned = try await library.artemisCopyNamed(copy)
        return .ok(["photoshoot": .string(Self.id(of: shoot)), "files_planned": .number(Double(planned)), "started": true,
                    "names": found, "not_found": .array(missing.map(JSON.string))])
    }
}

extension Library {
    static let maxNamedEntries = 100
    static let maxNamedFiles = 500
    static let maxNamedRange = 2_000

    /// A range "5DM04154-5DM04292" as (prefix, low, high), prefix lowercased; nil when the text is not one (two
    /// prefixes or the higher number first, as "IMG_0001-edit2" or "2024-12": a name that matches nothing); thrown only
    /// for a range over the limit.
    nonisolated static func namedRange(_ text: String) throws -> (prefix: String, low: Int, high: Int)? {
        let ends = text.split(separator: "-", omittingEmptySubsequences: false)
        guard ends.count == 2, let low = numbered(ends[0]), let high = numbered(ends[1]),
              low.prefix == high.prefix, low.number <= high.number else { return nil }
        guard high.number - low.number < maxNamedRange else {
            throw ToolError("\u{201C}\(text)\u{201D} spans more than \(maxNamedRange) numbers. Nothing was copied.")
        }
        return (low.prefix, low.number, high.number)
    }

    /// A stem's prefix (lowercased) and the number it ends in, or nil when it ends in no digit.
    nonisolated static func numbered(_ stem: some StringProtocol) -> (prefix: String, number: Int)? {
        let digits = stem.reversed().prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 18, let number = Int(String(digits.reversed())) else { return nil }
        return (String(stem.dropLast(digits.count)).lowercased(), number)
    }

    /// The files each name matches in `source` and below (a name or stem first, a range when nothing has that name),
    /// checked as ingest checks a source but with another photoshoot's RAW Workbench folder allowed. Thrown when
    /// nothing matches, or too much does.
    func artemisNamedCopy(_ shoot: Photoshoot, from source: URL, names: [String]) async throws -> (NamedCopy, [NamedMatch]) {
        try artemisIngestCheck(shoot, from: source, otherWorkbenchAllowed: true)
        let files = try await originalsToCopy(in: source)
        let keys = files.map { file in
            let stem = file.deletingPathExtension().lastPathComponent
            return (file: file, name: file.lastPathComponent.lowercased(), stem: stem.lowercased(), number: Self.numbered(stem))
        }
        var matches: [NamedMatch] = []
        for name in names {
            let key = name.lowercased()
            let named = keys.filter { $0.name == key || $0.stem == key }.map(\.file)
            if !named.isEmpty {
                matches.append(.init(name: name, range: false, files: named))
            } else if let range = try Self.namedRange(name) {
                let inRange = keys.filter { k in
                    guard let n = k.number else { return false }
                    return (range.prefix.isEmpty || n.prefix == range.prefix) && (range.low...range.high).contains(n.number)
                }.map(\.file)
                matches.append(.init(name: name, range: true, files: inRange))
            } else {
                matches.append(.init(name: name, range: false, files: []))
            }
        }
        let chosen = Set(matches.flatMap(\.files))
        let ordered = files.filter(chosen.contains)
        guard !ordered.isEmpty else { throw ToolError("None of the names matches a photo or clip in \(PhotoshootPlan.shown(source)) or the folders in it. Nothing was copied.") }
        guard ordered.count <= Self.maxNamedFiles else {
            throw ToolError("The names match \(ordered.count) files; at most \(Self.maxNamedFiles) at a time. Nothing was copied.")
        }
        return (NamedCopy(shoot: shoot.id, source: source, names: names, files: ordered.map(\.path)), matches)
    }

    func artemisNamedCopyQuestion(_ shoot: Photoshoot, _ copy: NamedCopy, missing: [String]) -> ArtemisAsk {
        var facts: [ArtemisAsk.Fact] = [.init("Photoshoot", shoot.record.name), .init("From", PhotoshootPlan.shown(copy.source))]
        if let other = photoshoots.first(where: { $0.id != shoot.id && !$0.record.photoDumpPath.isEmpty && Self.isInside(copy.source.path, $0.record.photoDumpPath) }) {
            facts.append(.init("Source", "the photoshoot \u{201C}\(other.record.name)\u{201D}'s \(RawWorkbench.name) folder, only read"))
        }
        facts.append(.init("Into", "its \(RawWorkbench.name) folder"))
        var question = ArtemisAsk(title: "Copy \(ArtemisAsk.count(copy.files.count, "file")) into \u{201C}\(shoot.record.name)\u{201D}?", facts: facts,
                                  footer: "Each copy is checked. A file already there with the same name and bytes is skipped; one with the same name and other bytes is copied beside it. Nothing in the source or the photoshoot is replaced, moved or deleted.")
        question.sections.append(.init("Files (\(copy.files.count))", copy.files.map { Ingest.relative(URL(fileURLWithPath: $0), in: copy.source) }))
        if !missing.isEmpty { question.sections.append(.init("Not found (\(missing.count))", missing)) }
        return question
    }

    /// Matches the names again and starts the copy, refused when the files matched are not the ones asked for.
    func artemisCopyNamed(_ asked: NamedCopy) async throws -> Int {
        guard let shoot = photoshoot(asked.shoot) else { throw ToolError("That photoshoot is not listed any more, so nothing was copied.") }
        let (fresh, _) = try await artemisNamedCopy(shoot, from: asked.source, names: asked.names)
        guard fresh == asked else {
            throw ToolError("The files those names match have changed since the assistant asked, so nothing was copied. Ask the assistant again.")
        }
        return try await copyIntoWorkbench(shoot, from: asked.source, files: fresh.files.map { URL(fileURLWithPath: $0) }, otherWorkbenchAllowed: true)
    }
}
