import Foundation
import Darwin
import GemmaRunnerCore

// MARK: - SystemMemoryProbe

/// Concrete `MemoryProbing`: reads `task_info(mach_task_self_, TASK_VM_INFO, …)`
/// once per call and parses it into a `MemorySample`.
///
/// `task_vm_info` is the struct the kernel fills for the current task. The
/// fields we care about:
/// - `phys_footprint`: the jetsam-billed budget (the headline number).
/// - `limit_bytes_remaining`: best "distance to jetsam" signal.
/// - `internal` + `compressed`: the dirty decomposition.
/// - `resident_size`: overstates pressure (counts clean pages) — recorded,
///   never used for gating.
///
/// The `TASK_VM_INFO` flavor returns a `task_vm_info_data_t` whose
/// `info_count` must be `TASK_VM_INFO_COUNT`. On older SDKs the struct is
/// smaller; we size defensively and read only the fields present in the
/// current SDK.
final class SystemMemoryProbe: MemoryProbing, @unchecked Sendable {

    func sample(nowMs: Int, thermalState: ThermalState) -> MemorySample {
        var info = task_vm_info_data_t()
        // The struct's full element count. The kernel fills up to the flavor's
        // current revision; fields beyond `count` are left uninitialised, so we
        // only read `limit_bytes_remaining` when the kernel reported the full
        // (rev4+) count.
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kresult = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebounced in
                task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    rebounced,
                    &count
                )
            }
        }
        guard kresult == KERN_SUCCESS else {
            // Could not read vm info — return a zero sample so the harness can
            // still record the timestamp + thermal state.
            return MemorySample(
                timestampMs: nowMs,
                physFootprintBytes: 0,
                limitBytesRemaining: nil,
                internalBytes: nil,
                compressedBytes: nil,
                residentBytes: nil,
                thermalState: thermalState
            )
        }
        // `limit_bytes_remaining` is a rev4 field. Only trust it when the kernel
        // filled at least the rev4 count. Compute rev4 count the same way the
        // SDK macro does (subtract the rev5+ tail).
        let rev4Count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size) - 2
        let hasLimit = count >= rev4Count
        let raw = MemoryProbeParser.RawFields(
            physFootprint: Int(info.phys_footprint),
            limitBytesRemaining: hasLimit ? Int(info.limit_bytes_remaining) : nil,
            internal: Int(info.internal),
            compressed: Int(info.compressed),
            resident: Int(info.resident_size)
        )
        return MemoryProbeParser.parse(raw, nowMs: nowMs, thermalState: thermalState)
    }
}
