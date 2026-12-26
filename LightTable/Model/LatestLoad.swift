//
//  LatestLoad.swift
//  LightTable
//
//  Alpha 50 review: a value loaded for whatever is shown now (the ingest sheet's capture time for the photo clicked).
//  A new key clears the old value at once, and an answer for a key no longer current (a slow read of a photo clicked
//  before) is dropped, so the panel never shows one photo's details beside another.
//

import Foundation
import Observation

@MainActor
@Observable
final class LatestLoad<Key: Hashable & Sendable, Value: Sendable> {
    private(set) var key: Key?
    private(set) var value: Value?

    init() {}

    func load(_ key: Key, _ loader: @escaping @Sendable (Key) async -> Value?) async {
        if self.key != key { value = nil }
        self.key = key
        let loaded = await loader(key)
        guard !Task.isCancelled, self.key == key else { return }
        value = loaded
    }
}
