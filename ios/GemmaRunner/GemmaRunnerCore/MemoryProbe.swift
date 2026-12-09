import Foundation

// MARK: - ThermalState

/// `ProcessInfo.ThermalState` re-exposed as a stable, Sendable, test-friendly
/// enum so the core logic (and `swift test`) does not depend on UIKit/Founda­
/// tion process-info quirks. Maps 1:1 to the iOS values.
public enum ThermalState: Int, Sendable, Comparable, Codable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    /// `ProcessInfo.ProcessInfo.thermalState` raw mapping.
    public init(_ state: Int) {
        switch state {
        case 0: self = .nominal
        case 1: self = .fair
        case 2: self = .serious
        default: self = .critical
        }
    }

    public var displayName: String {
        switch self {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        }
    }

    public static func < (lhs: ThermalState, rhs: ThermalState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Prevents a multi-gigabyte model initialization only at critical thermal
/// pressure. A serious state still admits the shared generation runtime so
/// open-question, proactive-polish and handover seams remain available; the
/// live-turn policy independently keeps synchronous NLU disabled there.
public enum ModelPrewarmThermalPolicy {
    public static func rejectionReason(for state: ThermalState) -> String? {
        switch state {
        case .nominal, .fair, .serious:
            return nil
        case .critical:
            return "thermal_critical"
        }
    }
}

// MARK: - MemorySample

/// One `task_info(TASK_VM_INFO)` snapshot. All sizes in bytes.
///
/// - `physFootprint`: the jetsam-billed budget (the headline number for "how
///   close am I to being killed"). This is what to gate on.
/// - `limitBytesRemaining`: best "distance to jetsam" signal.
/// - `internal` + `compressed`: the dirty-memory decomposition (what the OS
///   can't reclaim). Use these for the dirty-vs-clean breakdown.
/// - `residentSize`: overstates pressure (counts clean pages) — recorded but
///   never used for go/no-go gating.
public struct MemorySample: Sendable, Equatable {
    public let timestampMs: Int
    public let physFootprintBytes: Int
    public let limitBytesRemaining: Int?
    public let internalBytes: Int?
    public let compressedBytes: Int?
    public let residentBytes: Int?
    public let thermalState: ThermalState

    public init(
        timestampMs: Int,
        physFootprintBytes: Int,
        limitBytesRemaining: Int?,
        internalBytes: Int?,
        compressedBytes: Int?,
        residentBytes: Int?,
        thermalState: ThermalState
    ) {
        self.timestampMs = timestampMs
        self.physFootprintBytes = physFootprintBytes
        self.limitBytesRemaining = limitBytesRemaining
        self.internalBytes = internalBytes
        self.compressedBytes = compressedBytes
        self.residentBytes = residentBytes
        self.thermalState = thermalState
    }
}

// MARK: - MemoryProbe protocol + parsing

/// Reads a single `task_vm_info` snapshot. The concrete implementation lives in
/// the app target (it calls `task_info`); the protocol lets the core logic and
/// `swift test` exercise the parsing/decision math without mach.
public protocol MemoryProbing: Sendable {
    /// Monotonic milliseconds since probe start (caller supplies the clock).
    func sample(nowMs: Int, thermalState: ThermalState) -> MemorySample
}

/// Pure parser: turns a raw `task_vm_info` field dictionary into a
/// `MemorySample`. Used by the concrete probe and by unit tests.
public enum MemoryProbeParser {
    /// Keys match the `task_vm_info` struct fields returned by
    /// `task_info(mach_task_self_, TASK_VM_INFO, ...)`.
    public struct RawFields {
        public let physFootprint: Int
        public let limitBytesRemaining: Int?
        public let `internal`: Int?
        public let compressed: Int?
        public let resident: Int?

        public init(
            physFootprint: Int,
            limitBytesRemaining: Int?,
            internal: Int?,
            compressed: Int?,
            resident: Int?
        ) {
            self.physFootprint = physFootprint
            self.limitBytesRemaining = limitBytesRemaining
            self.`internal` = `internal`
            self.compressed = compressed
            self.resident = resident
        }
    }

    public static func parse(
        _ raw: RawFields,
        nowMs: Int,
        thermalState: ThermalState
    ) -> MemorySample {
        MemorySample(
            timestampMs: nowMs,
            physFootprintBytes: raw.physFootprint,
            limitBytesRemaining: raw.limitBytesRemaining,
            internalBytes: raw.`internal`,
            compressedBytes: raw.compressed,
            residentBytes: raw.resident,
            thermalState: thermalState
        )
    }
}

// MARK: - MemoryVerdict helpers

/// Safety thresholds for the go/no-go memory/thermal decision.
public enum MemorySafetyThreshold {
    /// If `limitBytesRemaining` drops below this, stop immediately — we are
    /// within one allocation spike of a jetsam kill.
    public static let jetsamProximityBytes: Int = 200 * 1_024 * 1_024

    /// Ceiling to gate against when the kernel does not report
    /// `limit_bytes_remaining`.
    ///
    /// This build ships WITHOUT `com.apple.developer.kernel.increased-memory-limit`
    /// (a free personal team cannot provision it), so the applicable jetsam line is
    /// the default ~1.4GB for an app on an 8GB device — NOT the ~2.8GB figure that
    /// only applies once the entitlement is granted. Gating against the larger
    /// number here would silently convert an over-the-line run into a GO.
    ///
    /// Raise this to ~2_800_000_000 only once the entitlement is actually present
    /// in the signed build.
    public static let assumedCeilingBytes: Int = 1_400_000_000
}

extension MemorySample {
    /// True when this sample trips the safety fuse (stop the run).
    public var tripsFuse: Bool {
        if thermalState == .critical { return true }
        if let remaining = limitBytesRemaining,
           remaining < MemorySafetyThreshold.jetsamProximityBytes {
            return true
        }
        return false
    }
}

// MARK: - CSV export

/// Renders a run's memory samples to a CSV for the technical-report appendix.
///
/// Columns: `t_ms, phys_footprint, limit_remaining, internal, compressed,
/// resident, thermal_state, fuse_tripped`
public enum MemoryCsvExporter {
    public static let header = "t_ms,phys_footprint,limit_remaining,internal,compressed,resident,thermal_state,fuse_tripped"

    public static func row(_ sample: MemorySample) -> String {
        func opt(_ v: Int?) -> String { v.map(String.init) ?? "" }
        return [
            "\(sample.timestampMs)",
            "\(sample.physFootprintBytes)",
            opt(sample.limitBytesRemaining),
            opt(sample.internalBytes),
            opt(sample.compressedBytes),
            opt(sample.residentBytes),
            sample.thermalState.displayName,
            sample.tripsFuse ? "1" : "0",
        ].joined(separator: ",")
    }

    public static func export(_ samples: [MemorySample]) -> String {
        ([header] + samples.map(row)).joined(separator: "\n")
    }
}
