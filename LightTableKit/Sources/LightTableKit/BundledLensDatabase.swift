import Foundation

/// LENS1: lensfun's lens database (`data/db` at one commit, CC BY-SA 3.0, `Lensfun/SOURCE.txt`), shipped so the embedded
/// engine applies lens profile corrections as Lightroom and LightCraft do. The engine reads `<config>/lensfun`
/// (`lensfun_download::default_dir`, the wrapper sets the config folder) only once its `SOURCE.txt` marker is there, so
/// the marker is written last. LightCraft downloads the same files at run time; LightTable never downloads them.
public enum BundledLensDatabase {
    public static let marker = "SOURCE.txt"

    public static func folder(in configFolder: URL) -> URL { configFolder.appending(path: "lensfun", directoryHint: .isDirectory) }

    /// The bundled database files and the licence beside them, without the marker.
    public static var files: [URL] {
        guard let bundled else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent != marker }.sorted { $0.path < $1.path }
    }

    private static var bundled: URL? { Bundle.module.url(forResource: "Lensfun", withExtension: nil) }

    private static var bundledMarker: Data? { bundled.flatMap { try? Data(contentsOf: $0.appending(path: marker)) } }

    /// The folder already holds this build's database: the same marker and every file at its bundled size.
    public static func isInstalled(in configFolder: URL) -> Bool {
        let target = folder(in: configFolder)
        guard let want = bundledMarker, (try? Data(contentsOf: target.appending(path: marker))) == want else { return false }
        return files.allSatisfy { size(of: target.appending(path: $0.lastPathComponent)) == size(of: $0) }
    }

    /// Puts this build's database in `configFolder`'s lensfun folder unless it is there already: the marker goes first,
    /// each file is replaced, database files of another commit are removed, and the marker is written last, so the
    /// engine never reads a half-copied folder. Answers whether it copied anything.
    @discardableResult
    public static func install(into configFolder: URL) -> Bool {
        guard let mark = bundledMarker, !isInstalled(in: configFolder) else { return false }
        let fm = FileManager.default
        let target = folder(in: configFolder)
        guard (try? fm.createDirectory(at: target, withIntermediateDirectories: true)) != nil else { return false }
        try? fm.removeItem(at: target.appending(path: marker))
        let names = Set(files.map(\.lastPathComponent))
        for stale in (try? fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)) ?? []
        where stale.pathExtension.lowercased() == "xml" && !names.contains(stale.lastPathComponent) {
            try? fm.removeItem(at: stale)
        }
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  (try? data.write(to: target.appending(path: file.lastPathComponent), options: .atomic)) != nil else { return false }
        }
        guard (try? mark.write(to: target.appending(path: marker), options: .atomic)) != nil else { return false }
        return true
    }

    private static func size(of url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }
}
