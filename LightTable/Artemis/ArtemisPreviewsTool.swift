//
//  ArtemisPreviewsTool.swift
//  LightTable
//
//  MCP-PREVIEWS: get_previews, so an agent can match finals by eye without opening the full files. It hands back the
//  path of a small picture LightTable already keeps on disk: the photoshoot's finals preview in PreviewCache
//  (Application Support/LightTable/Previews, up to 1600 px, WebP or an old JPEG) or a grid thumbnail in Thumbnails'
//  disk cache (Caches/LightTable/Thumbnails, 720 or 1600 px JPEG). Nothing is decoded, rendered, copied or written: a
//  file with neither is `not_cached`. Only each picture's header is read, for its size. A path, not the picture itself:
//  the agent then opens only the ones it needs, where image content would carry every picture into its context.
//

import Foundation
import ImageIO

extension ArtemisTools {
    static let previewsDefaultMax = 24
    static let previewsHardMax = 100

    var previewTools: [Tool] {
        [Tool(name: "get_previews",
              description: "Small previews LightTable already keeps for a photoshoot's finals, so photos can be matched by eye without opening the full files. Give the photoshoot and either folder (Finals, V1 Finals, V2 Finals, a subfolder of the photoshoot such as Stock, or an absolute folder path inside it; the folder and one level below) or items (file names, with or without extension, found in the photoshoot's folder or its Finals folders, or absolute paths inside it). Each item: file, path_of_preview (a picture file on this Mac to open) or null, width, height, source (preview cache or thumbnail cache), status (ok, not_cached, not_found, refused with reason). Never a new render: a file with no cached preview is not_cached. long_edge picks the smallest cached size at or above it (else the largest there is); without it the smallest. Hidden-flagged files are included; dot-named ones are not. Read only: nothing is written.",
              inputSchema: ["type": "object", "properties": [
                  "photoshoot": ["type": "string", "description": "The photoshoot's id from list_photoshoots, or its exact name."],
                  "folder": ["type": "string", "description": "Finals, V1 Finals, V2 Finals, a subfolder name such as Stock, or an absolute folder path inside the photoshoot."],
                  "items": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": .number(Double(Self.previewsHardMax)),
                            "description": "File names (with or without extension) or absolute paths."],
                  "max": ["type": "integer", "minimum": 1, "maximum": .number(Double(Self.previewsHardMax)),
                          "description": "At most this many files from a folder (default 24)."],
                  "long_edge": ["type": "integer", "minimum": 1, "description": "Pixels wanted on the long edge; never rendered, only chosen among cached sizes."]],
                  "required": ["photoshoot"], "additionalProperties": false]) { [self] a in
            try only(a, ["photoshoot", "folder", "items", "max", "long_edge"])
            return .ok(try await previews(a))
        }]
    }

    private func previews(_ a: [String: JSON]) async throws -> JSON {
        let shoot = try photoshootByIDOrName(a)
        let folderArg = try optionalString(a, "folder")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = try a["items"].map { value -> [String] in
            guard let values = value.arrayValue, !values.isEmpty else { throw ToolError("items must list at least one file.") }
            guard values.count <= Self.previewsHardMax else { throw ToolError("At most \(Self.previewsHardMax) items at a time.") }
            return try values.map { guard let text = $0.stringValue, !text.isEmpty else { throw ToolError("Each item must be a file name or path.") }; return text }
        }
        guard (folderArg?.isEmpty == false) != (items != nil) else { throw ToolError("Give either folder or items, not both.") }
        let max = try optionalInt(a, "max", in: 1...Self.previewsHardMax) ?? Self.previewsDefaultMax
        let longEdge = try optionalInt(a, "long_edge", in: 1...Int.max)
        let input = PreviewLookup.Shoot(shoot: shoot, finalsFolders: FinalsVersions.folders(of: shoot.record),
                                        currentFinals: shoot.record.finalsPath, workingCopy: library.originalsFolder(of: shoot))
        let answer = try await Task.detached(priority: .userInitiated) { () -> PreviewLookup.Answer in
            if let items { return PreviewLookup.items(items, in: input, longEdge: longEdge) }
            return try PreviewLookup.folder(folderArg ?? "", in: input, max: max, longEdge: longEdge)
        }.value
        var out: [String: JSON] = ["photoshoot": .string(shoot.record.name), "items": .array(answer.items.map(\.json))]
        if let folder = answer.folder {
            out["folder"] = .string(folder.path)
            out["total"] = .number(Double(answer.total))
            out["truncated"] = .bool(answer.total > answer.items.count)
        }
        return .object(out)
    }
}

/// Off the main thread: finds each final and the cached pictures LightTable already has for it. Reads listings and
/// picture headers only.
enum PreviewLookup {
    struct Shoot: @unchecked Sendable {
        let shoot: Photoshoot
        let finalsFolders: [URL]
        let currentFinals: String
        let workingCopy: URL?
    }

    struct Item: Equatable {
        var file: String
        var preview: URL?
        var width: Int?
        var height: Int?
        var source: String?
        var status: String
        var reason: String?

        var json: JSON {
            var out: [String: JSON] = [
                "file": .string(file), "path_of_preview": preview.map { .string($0.path) } ?? .null,
                "width": width.map { .number(Double($0)) } ?? .null, "height": height.map { .number(Double($0)) } ?? .null,
                "source": source.map(JSON.string) ?? .null, "status": .string(status),
            ]
            if let reason { out["reason"] = .string(reason) }
            return .object(out)
        }

        static func notFound(_ file: String, _ why: String) -> Item { Item(file: file, status: "not_found", reason: why) }
        static func refused(_ file: String, _ why: String) -> Item { Item(file: file, status: "refused", reason: why) }
    }

    struct Answer {
        var folder: URL?
        var total = 0
        var items: [Item]
    }

    struct Candidate {
        let url: URL
        let width: Int
        let height: Int
        let source: String
        var longEdge: Int { Swift.max(width, height) }
    }

    static func folder(_ name: String, in shoot: Shoot, max: Int, longEdge: Int?) throws -> Answer {
        let folder = try resolveFolder(name, in: shoot)
        let listing = Originals.list(folder.path)
        if case .unreachable = listing { throw ToolError("The folder \(folder.path) can't be read now (offline or downloading).") }
        let files = listing.files
        return Answer(folder: folder, total: files.count, items: files.prefix(max).map { look($0, in: shoot, longEdge: longEdge) })
    }

    static func items(_ items: [String], in shoot: Shoot, longEdge: Int?) -> Answer {
        let finals = FinalOriginal.listedFinals(folder: shoot.shoot.folder, finalsFolders: shoot.finalsFolders, workingCopy: shoot.workingCopy)
        return Answer(items: items.map { item in
            let file: URL
            if item.hasPrefix("/") {
                file = URL(fileURLWithPath: item).standardizedFileURL
                guard inside(file, shoot) else { return .refused(item, "Not inside the photoshoot's folder or its Finals folders.") }
                guard !file.lastPathComponent.hasPrefix(".") else { return .refused(item, "Dot-named files are not listed.") }
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return .notFound(item, "No file at that path.") }
            } else {
                let named = FinalOriginal.named(item, among: finals)
                guard let first = named.first else { return .notFound(item, "No file of that name in the photoshoot's folder or its Finals folders.") }
                guard named.count == 1 else { return .refused(item, "More than one file has that name; give its path.") }
                file = first
            }
            return look(file, in: shoot, longEdge: longEdge)
        })
    }

    /// Finals, V1 Finals or V2 Finals, a folder directly in the photoshoot's folder, or an absolute path inside it.
    static func resolveFolder(_ name: String, in shoot: Shoot) throws -> URL {
        let current = shoot.currentFinals.isEmpty ? nil : URL(fileURLWithPath: shoot.currentFinals, isDirectory: true)
        let folder: URL
        switch name {
        case _ where name.hasPrefix("/"):
            folder = URL(fileURLWithPath: name, isDirectory: true).standardizedFileURL
            guard inside(folder, shoot) || shoot.finalsFolders.contains(where: { Library.pathKey($0) == Library.pathKey(folder) }) else {
                throw ToolError("That folder is not inside the photoshoot's folder or its Finals folders.")
            }
        case _ where name.caseInsensitiveCompare(FinalsVersions.finals) == .orderedSame:
            guard let current else { throw ToolError("The photoshoot has no Finals folder.") }
            folder = current
        case _ where name.caseInsensitiveCompare(FinalsVersions.v1) == .orderedSame:
            guard let v1 = FinalsVersions.v1Folder(finalsPath: shoot.currentFinals) else { throw ToolError("The photoshoot has not started V2, so it has no V1 Finals.") }
            folder = v1
        case _ where name.caseInsensitiveCompare(FinalsVersions.v2) == .orderedSame:
            guard let current, FinalsVersions.isV2(current) else { throw ToolError("The photoshoot has not started V2.") }
            folder = current
        default:
            guard !name.contains("/"), !name.hasPrefix(".") else { throw ToolError("folder must be a folder's name in the photoshoot or an absolute path.") }
            let children = (try? FileManager.default.contentsOfDirectory(at: shoot.shoot.folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            guard let child = children.first(where: { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame && PhotoshootPlan.isFolder($0) }) else {
                throw ToolError("No folder \"\(name)\" in the photoshoot's folder.")
            }
            folder = child
        }
        guard PhotoshootPlan.isFolder(folder) else { throw ToolError("No folder at \(folder.path).") }
        return folder
    }

    private static func inside(_ url: URL, _ shoot: Shoot) -> Bool {
        let path = Library.pathKey(url)
        return ([shoot.shoot.folder] + shoot.finalsFolders).contains { path.hasPrefix(Library.pathKey($0) + "/") || path == Library.pathKey($0) }
    }

    /// The cached pictures there are for `file`, one chosen: the smallest at or above `longEdge`, else the largest; the
    /// smallest when no size is asked.
    static func look(_ file: URL, in shoot: Shoot, longEdge: Int?) -> Item {
        let found = candidates(file, in: shoot)
        let sorted = found.sorted { $0.longEdge < $1.longEdge }
        let chosen = longEdge.map { want in sorted.first { $0.longEdge >= want } ?? sorted.last } ?? sorted.first
        guard let chosen else { return Item(file: file.path, status: "not_cached") }
        return Item(file: file.path, preview: chosen.url, width: chosen.width, height: chosen.height, source: chosen.source, status: "ok")
    }

    static func candidates(_ file: URL, in shoot: Shoot) -> [Candidate] {
        var urls: [(URL, String)] = []
        let parent = Library.pathKey(file.deletingLastPathComponent())
        // A final's preview is keyed by its path in the Finals folder it is listed under (the folder or one level down).
        for finals in shoot.finalsFolders {
            let top = Library.pathKey(finals)
            guard parent == top || parent.hasPrefix(top + "/") else { continue }
            let key = Originals.key(file, in: finals)
            if let hit = PreviewCache.cached(.finals, key, file: file, shoot: shoot.shoot, index: [:]) { urls.append((hit, "preview cache")) }
        }
        for size in Set([Thumbnails.pixelSize, Thumbnails.largePixelSize]).sorted() where Thumbnails.keepsOnDisk(file) {
            guard let key = Thumbnails.cacheKey(for: file, pixelSize: size) else { continue }
            let hit = Thumbnails.folder.appending(path: key + ".jpg")
            if FileManager.default.fileExists(atPath: hit.path) { urls.append((hit, "thumbnail cache")) }
        }
        return urls.compactMap { url, source in pixelSize(url).map { Candidate(url: url, width: $0.width, height: $0.height, source: source) } }
    }

    /// The picture's own size from its header, turned by its orientation; nothing is decoded.
    static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        let turned = ((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? (height, width) : (width, height)
    }
}
