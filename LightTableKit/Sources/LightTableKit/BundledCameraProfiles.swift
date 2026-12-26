import Foundation

/// RAF1: camera colour profiles LightTable ships for cameras LightCraft has none for (an X-T2, and since CP1 a Canon
/// EOS 5D Mark III, fitted with `lightcraft-cli calibrate` on the user's own RAFs and CR2s). The engine reads `<config>/camera-profiles/<model>.json`
/// (LightCraft `camera_profiles::dir`, the wrapper sets the config folder), so each is copied there before the engine
/// starts. A file already there is left alone: it may be one the user fitted himself.
public enum BundledCameraProfiles {
    public static func folder(in configFolder: URL) -> URL { configFolder.appending(path: "camera-profiles", directoryHint: .isDirectory) }

    /// The profiles in the package, by file name.
    public static var files: [URL] {
        (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "CameraProfiles") ?? []).sorted { $0.path < $1.path }
    }

    /// Copies each shipped profile into `configFolder`'s profile folder unless one of that name is there. Answers what it copied.
    @discardableResult
    public static func install(into configFolder: URL) -> [String] {
        let target = folder(in: configFolder)
        let fm = FileManager.default
        var copied: [String] = []
        for file in files where !fm.fileExists(atPath: target.appending(path: file.lastPathComponent).path) {
            guard (try? fm.createDirectory(at: target, withIntermediateDirectories: true)) != nil,
                  (try? fm.copyItem(at: file, to: target.appending(path: file.lastPathComponent))) != nil else { continue }
            copied.append(file.lastPathComponent)
        }
        return copied
    }
}
