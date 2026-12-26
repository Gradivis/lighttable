//
//  EditOwner.swift
//  LightTableKit
//
//  Alpha 70: which app edited a sidecar last. SidecarWriter leaves `lt:editor`,
//  `lt:edited` and `lt:crs` (a digest of the Adobe `crs:` adjustments as written) on every write; this is the one place
//  that decides the owner from them, else from EditApp.of (kit seam S3: moved from the app).
//

import Foundation

public enum EditOwner {
    /// The marker SidecarWriter left, read with the shared SidecarReader; nil when there is none or it can't be read.
    public static func marker(_ sidecar: URL) -> (app: EditApp, written: Date?, crs: String?)? {
        guard let reader = SidecarReader.read(sidecar), let app = reader.lt["editor"].flatMap(EditApp.init) else { return nil }
        return (app, reader.lt["edited"].flatMap(SidecarWriter.date), reader.lt["crs"])
    }

    /// The marker's app while the `crs:` adjustments are as LightTable left them. When they changed, only Lightroom
    /// (or another Adobe app) writes those, so it edited after LightTable, which keeps the marker as unknown XMP.
    /// No marker, or an unreadable sidecar: EditApp.of, as before alpha 70.
    public static func owner(_ sidecar: URL?) -> EditApp {
        guard let sidecar else { return .none }
        if let reader = SidecarReader.read(sidecar), let app = reader.lt["editor"].flatMap(EditApp.init) {
            return reader.lt["crs"] == reader.crsDigest ? app : .lightroom
        }
        return EditApp.of(sidecar)
    }
}
