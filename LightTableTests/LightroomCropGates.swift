//
//  LightroomCropGates.swift
//  LightTableTests
//
//  FIN1: neither engine path reads Lightroom's `crs:` any more, so the app no longer installs the #2687 crop gate or the
//  CLI save refusal (EditSession.Environment defaults to none). The refusal plumbing itself is kept, so the tests of it
//  put the old gates back explicitly with this.
//

import Foundation

extension EditSession.Environment {
    func withLightroomCropGates() -> Self {
        var environment = self
        environment.cropRefusal = { original, sidecar, document in
            await Task.detached { EditSession.cropRefusal(of: original, sidecar: sidecar, document: document) }.value
        }
        environment.saveRefusal = { original, sidecar in
            await Task.detached { EditSession.cliSaveRefusal(of: original, sidecar: sidecar) }.value
        }
        return environment
    }
}
