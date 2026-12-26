//
//  PreviewTestSupport.swift
//  LightTableTests
//
//  Alpha 49: what the photoshoot's screen does for one side, done at once, for tests written before the preview cache.
//

import Foundation

extension PreviewCache {
    /// The side's previews by key, every missing one made (or copied from an old preview) first.
    static func fillNow(_ side: PhotoshootSide, _ shoot: Photoshoot) -> [String: URL] {
        let folder = URL(fileURLWithPath: side.stage.folder(of: shoot.record), isDirectory: true)
        let plan = plan(side, files: side.listing(of: shoot.record).files, listed: folder, shoot: shoot)
        var shown = plan.shown
        for work in plan.work { if let url = make(work) { shown[work.key] = url } }
        return shown
    }
}
