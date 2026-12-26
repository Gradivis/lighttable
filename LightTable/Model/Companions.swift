//
//  Companions.swift
//  LightTable
//
//  RF3: the files that travel with a RAW beside it. Super Denoise's result (`<stem>.superdenoise.dng`) is one: copied
//  to the Vault with the finals, and moved to the Trash with its RAW, never a photo of its own. LL-c: a stack's record
//  (`<stack-stem>.stack.json`) is moved to the Trash with the stack's DNG.
//

import Foundation

enum Companions {
    /// The Super Denoise result of the original called `original`, if `names` (a folder listing) has it; the name in any case.
    static func derivedNames(of original: String, in names: [String]) -> [String] {
        let wanted = SuperDenoisePaths.derived(for: URL(fileURLWithPath: "/" + original)).lastPathComponent.lowercased()
        // LL-c: a stack's record goes with its DNG.
        return names.filter { $0.lowercased() == wanted } + StackRecord.names(of: original, in: names)
    }

    /// The Super Denoise result beside `raw`, if it is a regular file there.
    static func derived(of raw: URL) -> URL? {
        let url = SuperDenoisePaths.derived(for: raw)
        return Cleanup.stamp(url)?.regular == true ? url : nil
    }
}
