//
//  LensBlurDepth.swift
//  LightTable
//
//  LB3: Lens Blur learns what is near and far. Depth Anything V2 Small (Apple's Core
//  ML conversion, Apache-2.0; Base and Large are non-commercial and never used) is downloaded once from Settings into
//  LightTable's own Models folder, every file checked against its pinned SHA-256, and compiled there once. When Lens
//  Blur is first switched on for a photo with no stored map, PhotoSense estimates one and `lensBlur.setDepth` stores it
//  with the photo's settings (upstream PR #5150, docs/UPSTREAM.md), so renders and exports never need the model. Without
//  the model nothing changes: the subject alone stays in focus, as before.
//

import CryptoKit
import Foundation
import PhotoSense

enum LensBlurDepthWords {
    static let heading = "Models"
    static let title = "Lens Blur depth"
    static let help = "Depth Anything V2 Small (Apache-2.0), \(LensBlurDepthModel.sizeText). Lets Lens Blur tell near from far. Runs on this Mac; nothing is sent anywhere."
    static let download = "Download"
    static let downloading = "Downloading…"
    static let installed = "Installed"
    static let failed = "The download failed. Nothing was kept."
    static let all = [heading, title, help, download, downloading, installed, failed]
}

/// The pinned download and where it lives.
enum LensBlurDepthModel {
    struct File: Sendable {
        let path: String
        let bytes: Int
        let sha256: String
    }

    static let name = "DepthAnythingV2SmallF16"
    /// apple/coreml-depth-anything-v2-small at a fixed commit.
    static let base = URL(string: "https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/cfef6f6f2a70783dedc0bfae40cecbc2052285d3/DepthAnythingV2SmallF16.mlpackage/")!
    static let files = [
        File(path: "Manifest.json", bytes: 617, sha256: "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7"),
        File(path: "Data/com.apple.CoreML/model.mlmodel", bytes: 399_433, sha256: "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042"),
        File(path: "Data/com.apple.CoreML/weights/weight.bin", bytes: 49_419_072,
             sha256: "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"),
    ]
    static var sizeText: String { String(format: "%.1f MB", Double(files.reduce(0) { $0 + $1.bytes }) / 1_000_000) }

    /// LightTable's own Models folder (LaMa lives there too).
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "LightTable/Models", directoryHint: .isDirectory)
    }

    static func compiled(in folder: URL) -> URL { folder.appending(path: "\(name).mlmodelc", directoryHint: .isDirectory) }

    /// The compiled model, nil until a download has finished.
    static func installed(in folder: URL) -> URL? {
        let url = compiled(in: folder)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    enum Failure: Error, Equatable {
        case wrongFile(String)
    }

    /// Fetches every file into a folder of its own beside the model, checks each one's size and SHA-256, compiles the
    /// package, then moves the package and the compiled model into place. Any failure leaves nothing behind.
    /// `fetch`: a downloaded copy of the URL (a temporary file the caller may move).
    static func install(into folder: URL, files: [File] = files, base: URL = base,
                        fetch: @Sendable (URL) async throws -> URL = download) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appending(path: ".\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        let package = staging.appending(path: "\(name).mlpackage", directoryHint: .isDirectory)
        for file in files {
            let fetched = try await fetch(base.appending(path: file.path))
            guard try checks(fetched, file) else { throw Failure.wrongFile(file.path) }
            let target = package.appending(path: file.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: fetched, to: target)
        }
        let compiled = staging.appending(path: "\(name).mlmodelc", directoryHint: .isDirectory)
        try await DepthEstimator.compile(package, to: compiled)
        for (from, to) in [(package, folder.appending(path: "\(name).mlpackage", directoryHint: .isDirectory)), (compiled, Self.compiled(in: folder))] {
            if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: from) } else { try fm.moveItem(at: from, to: to) }
        }
    }

    static func checks(_ url: URL, _ file: File) throws -> Bool {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == file.bytes else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == file.sha256
    }

    @Sendable static func download(_ url: URL) async throws -> URL {
        let (file, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.wrongFile(url.lastPathComponent) }
        return file
    }
}

/// Settings' row: the model's state and its one-click download.
@MainActor @Observable
final class LensBlurDepthDownload {
    static let shared = LensBlurDepthDownload(folder: LensBlurDepthModel.folder)

    enum State: Equatable { case missing, downloading, installed, failed }

    let folder: URL
    private(set) var state: State

    init(folder: URL) {
        self.folder = folder
        state = LensBlurDepthModel.installed(in: folder) == nil ? .missing : .installed
    }

    func download() async {
        guard state != .downloading, state != .installed else { return }
        state = .downloading
        let folder = folder
        let done = (try? await Task.detached(priority: .utility) { try await LensBlurDepthModel.install(into: folder) }.value) != nil
        state = done ? .installed : .failed
    }
}

/// The map as the engine stores it, and whether a photo has one.
enum LensBlurDepth {
    static let label = "Lens Blur Depth"

    private static func object(_ text: String?) -> [String: Any]? {
        text.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }

    /// Whether the document already stores a depth map (estimated or, later, recorded).
    static func hasMap(_ document: String?) -> Bool {
        (object(document)?["lens_blur"] as? [String: Any])?["depth_map"] is [String: Any]
    }

    /// `lensBlur.setDepth`'s parameters: the bytes raw DEFLATE (what Apple's zlib writes), base64.
    static func setDepthParams(_ map: DepthMap) -> String? {
        guard let deflated = try? (Data(map.bytes) as NSData).compressed(using: .zlib) else { return nil }
        let params: [String: Any] = ["map": ["width": map.width, "height": map.height, "data": (deflated as Data).base64EncodedString()]]
        guard let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The depth of the photo as the engine's masks see it (`LensBlurSubject.picture`); nil when it can't be read.
    static func estimate(of original: URL, document: String?, model: URL) throws -> DepthMap? {
        guard let picture = LensBlurSubject.picture(of: original, document: document) else { return nil }
        return try DepthEstimator(modelURL: model).depthMap(picture)
    }

    /// LB6: the depth an iPhone recorded with the photo (Portrait mode), in the same frame and form as the estimate.
    static func recorded(of original: URL, document: String?) -> DepthMap? {
        RecordedAux.depthMap(original, then: LensBlurSubject.userOrientation(document))
    }

    /// The recorded depth when there is one, else the estimate with `model`; nil with neither.
    static func depth(of original: URL, document: String?, model: URL?) throws -> DepthMap? {
        if let recorded = recorded(of: original, document: document) { return recorded }
        return try model.flatMap { try estimate(of: original, document: document, model: $0) }
    }
}
