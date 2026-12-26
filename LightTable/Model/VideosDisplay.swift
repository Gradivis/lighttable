//
//  VideosDisplay.swift
//  LightTable
//
//  Showing the photoshoot's finished videos under Collages ("Shown, not played"): a
//  listing of the Videos folder, a poster frame and a few read-only facts per video, nothing played. Read only: nothing
//  is created, written, moved or deleted in or beside the Videos folder, and an iCloud video that is not downloaded is
//  never read (that would download it).
//

import AVFoundation
import Foundation
import UniformTypeIdentifiers

extension VideosFolder {
    /// What the photoshoot's screen shows: the Videos folder's own files and those in the folders directly inside it.
    static let displayExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// The finished videos to show, by path: directly in the Videos folder and one level down (like Originals.list);
    /// nothing deeper, nothing hidden, no links. A missing or unreadable folder is an empty list.
    static func finished(in shootFolder: URL) -> [URL] {
        let root = folder(in: shootFolder)
        func entries(_ folder: URL) -> [(URL, mode_t)] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { name in
                guard !name.hasPrefix(".") else { return nil }
                let url = folder.appending(path: name)
                var info = stat()
                return lstat(url.path, &info) == 0 ? (url, info.st_mode & S_IFMT) : nil
            }
        }
        var out: [URL] = []
        for (url, kind) in entries(root) {
            if kind == S_IFREG, displayExtensions.contains(url.pathExtension.lowercased()) {
                out.append(url)
            } else if kind == S_IFDIR {
                out += entries(url).filter { $0.1 == S_IFREG && displayExtensions.contains($0.0.pathExtension.lowercased()) }.map(\.0)
            }
        }
        return out.sorted { $0.path < $1.path }
    }
}

/// One listed video with what a stat says; `notDownloaded` is an iCloud file whose contents are not on this Mac.
struct VideoItem: Equatable, Identifiable {
    var url: URL
    var size: Int64
    var notDownloaded: Bool
    var id: URL { url }

    static func items(in shootFolder: URL) -> [VideoItem] {
        VideosFolder.finished(in: shootFolder).map { url in
            var info = stat()
            let size = lstat(url.path, &info) == 0 ? Int64(info.st_size) : 0
            return VideoItem(url: url, size: size, notDownloaded: JSONFile.isDataless(url))
        }
    }
}

/// What AVFoundation reported for one video; every part optional, since a file may give only some.
struct VideoFacts: Equatable {
    var duration: Double?
    var videoCodec: String?
    var audioCodec: String?
    var width: Int?
    var height: Int?
}

enum VideoState: Equatable {
    case notDownloaded
    case reading
    case unavailable
    case read(VideoFacts)
}

enum VideoWords {
    /// m:ss, or h:mm:ss from an hour up; to the nearest second.
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// A plain name for a codec's four-character code; an unknown code is shown as it is.
    static func codecName(_ code: String) -> String {
        switch code.trimmingCharacters(in: .whitespaces) {
        case "avc1", "avc3": "H.264"
        case "hvc1", "hev1": "HEVC"
        case "av01": "AV1"
        case "mp4v": "MPEG-4 video"
        case "jpeg", "mjpa", "mjpb": "Motion JPEG"
        case "apch": "Apple ProRes 422 HQ"
        case "apcn": "Apple ProRes 422"
        case "apcs": "Apple ProRes 422 LT"
        case "apco": "Apple ProRes 422 Proxy"
        case "ap4h": "Apple ProRes 4444"
        case "ap4x": "Apple ProRes 4444 XQ"
        case "mp4a", "aac": "AAC"
        case "lpcm": "PCM"
        case "alac": "Apple Lossless"
        case "ac-3": "Dolby Digital"
        case "ec-3": "Dolby Digital Plus"
        case "ulaw": "µ-law"
        case let other: other
        }
    }

    /// The four-character code of a media subtype, as text ("avc1").
    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        return String(bytes: bytes, encoding: .macOSRoman) ?? "\(code)"
    }

    /// The file type in words, with its extension: "QuickTime movie (.mov)".
    static func format(extension ext: String) -> String {
        let lower = ext.lowercased()
        let name = UTType(filenameExtension: lower)?.localizedDescription ?? "Video"
        return lower.isEmpty ? name : "\(name) (.\(lower))"
    }

    /// The read-only lines for the info panel, from facts already read. Pure, so it is tested without a video.
    static func infoLines(name: String, extension ext: String, size: Int64?, state: VideoState) -> [String] {
        var lines = [name, "Format: \(format(extension: ext))"]
        switch state {
        case .notDownloaded:
            lines.append("Not downloaded")
        case .reading:
            lines.append("Reading...")
        case .unavailable:
            lines.append("Not available")
        case let .read(facts):
            lines.append("Duration: " + (facts.duration.map(duration) ?? "Not available"))
            let codecs = [facts.videoCodec, facts.audioCodec].compactMap { $0 }.map(codecName)
            lines.append("Codec: " + (codecs.isEmpty ? "Not available" : codecs.joined(separator: ", ")))
            if let w = facts.width, let h = facts.height, w > 0, h > 0 { lines.append("Frame size: \(w) x \(h)") }
        }
        if let size { lines.append("Size: " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        return lines
    }
}

/// One video's read: facts and a small poster frame. Never writes anything.
struct VideoRead {
    var facts: VideoFacts?
    var poster: CGImage?
}

enum VideoReader {
    /// Off the main thread by the caller; the poster is small and kept in memory by the caller only.
    static func read(_ url: URL) async -> VideoRead {
        let asset = AVURLAsset(url: url)
        var facts = VideoFacts()
        var any = false
        if let d = try? await asset.load(.duration), d.isNumeric { facts.duration = d.seconds; any = true }
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let formats = try? await track.load(.formatDescriptions), let f = formats.first {
                facts.videoCodec = VideoWords.fourCC(CMFormatDescriptionGetMediaSubType(f)); any = true
            }
            if let size = try? await track.load(.naturalSize), size.width > 0 {
                facts.width = Int(size.width.rounded()); facts.height = Int(size.height.rounded()); any = true
            }
        }
        if let track = try? await asset.loadTracks(withMediaType: .audio).first,
           let formats = try? await track.load(.formatDescriptions), let f = formats.first {
            facts.audioCodec = VideoWords.fourCC(CMFormatDescriptionGetMediaSubType(f)); any = true
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        let at = CMTime(seconds: min(1, (facts.duration ?? 0) / 2), preferredTimescale: 600)
        let poster = try? await generator.image(at: at).image
        return VideoRead(facts: any ? facts : nil, poster: poster)
    }
}
