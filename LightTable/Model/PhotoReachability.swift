import Foundation

/// Which drives holding photos are not connected, found once per drive (never per photo) and off the main thread by the caller.
/// A photo off /Volumes (the startup disk, an iCloud placeholder) is never unreachable: only a missing drive is.
struct PhotoReachability: Equatable {
    /// Drive folder path (`/Volumes/<name>`) to the drive's name, for the drives that are not connected.
    private(set) var missingDrives: [String: String] = [:]

    static func scan(_ paths: [String], guard guardian: VolumeGuard) -> PhotoReachability {
        var result = PhotoReachability()
        var seen = Set<String>()
        for path in paths {
            guard let root = guardian.volumeRoot(of: path), seen.insert(root.path).inserted else { continue }
            if guardian.state(of: path, recorded: nil) == .notConnected { result.missingDrives[root.path] = root.lastPathComponent }
        }
        return result
    }

    /// The drive's name when this photo's drive is not connected, else nil. Lexical only, safe to call from a tile.
    func unreachableDrive(for path: String, guard guardian: VolumeGuard) -> String? {
        guard !missingDrives.isEmpty, let root = guardian.volumeRoot(of: path) else { return nil }
        return missingDrives[root.path]
    }
}
