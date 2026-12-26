//
//  ArtemisMemoryTool.swift
//  LightTable
//
//  MEM1 (MCP-MEMORY): get_engine_memory, a read Artemis can poll while the user edits: the process's own memory footprint
//  (what Activity Monitor's Memory column shows) and the engine wrapper's stage caches, the pictures it keeps per photo
//  between renders. Nothing is written and no picture is rendered; the stage read waits only for a render already on
//  the engine's queue.
//

import Darwin
import Foundation

extension ArtemisTools {
    var memoryTools: [Tool] {
        [Tool(name: "get_engine_memory",
              description: "LightTable's memory now, fast enough to poll: process_footprint_bytes (the app's whole footprint, as Activity Monitor's Memory column), photos_known (photos the develop engine has opened since launch), and the engine's stage caches, the pictures it keeps between renders: stages (fit renders, one cache per photo) and region_stages (zoomed renders), each with count, bytes (intermediate pictures) and gpu_bytes (the GPU renderer's buffers kept with them); the decoded sources the caches keep are not in bytes, and stages adds source_bytes_estimate, those sources estimated from their sizes (the newest photo's is usually shared with the engine's own source cache). engine_running is false when the develop engine could not start, and the cache fields are then null. Read only: nothing is written.",
              inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]) { [self] a in
            try only(a, [])
            return .ok(await engineMemoryAnswer())
        }]
    }

    private func engineMemoryAnswer() async -> JSON {
        let started = ContinuousClock.now
        let reading = await engineMemory()
        let elapsed = started.duration(to: .now)
        func n(_ value: Int) -> JSON { .number(Double(value)) }
        func caches(_ c: EngineMemoryReading.Caches?) -> JSON {
            guard let c else { return .null }
            var out: [String: JSON] = ["count": n(c.count), "bytes": n(c.bytes), "gpu_bytes": n(c.gpuBytes)]
            if let estimate = c.sourceBytesEstimate { out["source_bytes_estimate"] = n(estimate) }
            return .object(out)
        }
        return [
            "process_footprint_bytes": ProcessFootprint.bytes().map(n) ?? .null,
            "engine_running": .bool(reading != nil),
            "photos_known": n(reading?.photosKnown ?? 0),
            "stages": caches(reading?.stages),
            "region_stages": caches(reading?.regionStages),
            "elapsed_ms": n(Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)),
        ]
    }
}

/// The process's physical footprint (`TASK_VM_INFO`'s `phys_footprint`), read only. Nil if the kernel refuses.
enum ProcessFootprint {
    static func bytes() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : nil
    }
}
