//
//  VolumeGuard.swift
//  LightTable
//
//  Alpha 63: the RAW Workbench lives on its own drive, /Volumes/RAW Workbench. A folder
//  under /Volumes/<name> counts as connected only when <name> is a real mounted drive (not a plain folder on the
//  startup disk standing in for it), on this Mac, and, once recorded, the same drive by its volume UUID. Nothing is
//  ever written, and no folder made, under a drive that is not connected. Written for any drive (slice H reuses it).
//

import Foundation

/// What macOS says about the drive holding a folder; read through `VolumeProbe` so tests use fake drives.
struct VolumeFacts: Equatable {
    /// The root of the drive the folder is on.
    var mountPoint: String
    var uuid: String?
    var isLocal: Bool
}

struct VolumeProbe {
    var volumesRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
    var bootRoot = URL(fileURLWithPath: "/", isDirectory: true)
    /// Nil when nothing is at that path.
    var facts: (URL) -> VolumeFacts?

    static let live = VolumeProbe(facts: { url in
        guard PhotoshootPlan.isFolder(url),
              let v = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey, .volumeIsLocalKey]) else { return nil }
        return VolumeFacts(mountPoint: v.volume?.path ?? "", uuid: v.volumeUUIDString, isLocal: v.volumeIsLocal ?? false)
    })
}

enum VolumeState: Equatable {
    /// Not under /Volumes (a folder on the startup disk, as before alpha 63): no drive to check.
    case onThisMac
    case connected
    /// A real drive on this Mac, with no UUID recorded yet to compare.
    case notRecorded
    case notConnected
    /// A plain folder standing in for the drive, a network drive, or another drive than the one recorded.
    case wrongVolume

    var allowsWriting: Bool { [.onThisMac, .connected, .notRecorded].contains(self) }
}

struct VolumeGuard {
    /// What the drive is to him: "RAW Workbench".
    let name: String
    var probe = VolumeProbe.live
    /// False for a destination that may be a network drive (Backup Drive): only a stand-in folder or the startup disk counts as wrong.
    var requireLocal = true

    /// Lexical only: `standardizedFileURL` drops /private only for paths that exist, which a missing drive's don't.
    static func clean(_ path: String) -> String { URL(fileURLWithPath: path).path }

    /// `/Volumes/<name>` for a path inside it (or the drive itself), else nil.
    func volumeRoot(of path: String) -> URL? {
        let base = Self.clean(probe.volumesRoot.path)
        let p = Self.clean(path)
        guard p.hasPrefix(base + "/") else { return nil }
        guard let first = p.dropFirst(base.count + 1).split(separator: "/").first else { return nil }
        return probe.volumesRoot.appending(path: String(first), directoryHint: .isDirectory)
    }

    func state(of path: String, recorded: String?) -> VolumeState {
        guard let root = volumeRoot(of: path) else { return .onThisMac }
        guard let facts = probe.facts(root) else { return .notConnected }
        let boot = probe.facts(probe.bootRoot)
        if facts.mountPoint != Self.clean(root.path) || (facts.uuid != nil && facts.uuid == boot?.uuid) || (requireLocal && !facts.isLocal) {
            return .wrongVolume
        }
        guard let recorded else { return .notRecorded }
        return facts.uuid == recorded ? .connected : .wrongVolume
    }

    /// The drive's UUID to record for `path`, only when it is a real drive on this Mac; nil otherwise.
    func uuidToRecord(_ path: String) -> String? {
        guard let root = volumeRoot(of: path), state(of: path, recorded: nil) == .notRecorded else { return nil }
        return probe.facts(root)?.uuid
    }

    /// The fixed status line.
    func line(_ state: VolumeState) -> String {
        switch state {
        case .onThisMac: "\(name) on this Mac"
        case .connected: "\(name) connected"
        case .notRecorded: "\(name) connected (its drive is recorded when you next choose it)"
        case .notConnected: "\(name) not connected"
        case .wrongVolume: "This is not the \(name) volume"
        }
    }

    /// Why nothing can be written there now, or nil.
    func refusal(_ path: String, recorded: String?) -> String? {
        let state = state(of: path, recorded: recorded)
        let drive = volumeRoot(of: path)?.lastPathComponent ?? name
        switch state {
        case .notConnected: return "The \(name) drive (\(drive)) is not connected, so nothing was done. Connect it and try again."
        case .wrongVolume: return "The drive at /Volumes/\(drive) is not the \(name) volume, so nothing was done."
        default: return nil
        }
    }
}
