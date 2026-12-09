import Foundation
import Testing
@testable import GemmaRunnerCore

/// Verifies the memory-probe parsing, the safety-fuse logic, and the CSV
/// exporter — all pure functions exercisable on macOS without `task_info`.
/// The mach call itself is in the app target; this pins its contract.
@Suite("Memory probe")
struct MemoryProbeTests {

    // MARK: ThermalState

    @Test("ThermalState maps ints and clamps out-of-range to critical")
    func thermalStateInitFromInt() {
        #expect(ThermalState(0) == .nominal)
        #expect(ThermalState(1) == .fair)
        #expect(ThermalState(2) == .serious)
        #expect(ThermalState(3) == .critical)
        // Out of range clamps to critical (the worst case).
        #expect(ThermalState(99) == .critical)
    }

    @Test("ThermalState orders nominal < fair < serious < critical")
    func thermalStateComparable() {
        #expect(ThermalState.nominal < .fair)
        #expect(ThermalState.fair < .serious)
        #expect(ThermalState.serious < .critical)
    }

    @Test("Serious thermal preserves generation seams while critical blocks model prewarm")
    func modelPrewarmThermalPolicy() {
        #expect(ModelPrewarmThermalPolicy.rejectionReason(for: .nominal) == nil)
        #expect(ModelPrewarmThermalPolicy.rejectionReason(for: .fair) == nil)
        #expect(ModelPrewarmThermalPolicy.rejectionReason(for: .serious) == nil)
        #expect(ModelPrewarmThermalPolicy.rejectionReason(for: .critical) == "thermal_critical")
    }

    // MARK: MemoryProbeParser

    @Test("Parsing carries every field through")
    func parseCarriesAllFields() {
        let raw = MemoryProbeParser.RawFields(
            physFootprint: 1_800_000_000,
            limitBytesRemaining: 1_000_000_000,
            internal: 600_000_000,
            compressed: 400_000_000,
            resident: 2_200_000_000
        )
        let sample = MemoryProbeParser.parse(raw, nowMs: 5_000, thermalState: .fair)
        #expect(sample.timestampMs == 5_000)
        #expect(sample.physFootprintBytes == 1_800_000_000)
        #expect(sample.limitBytesRemaining == 1_000_000_000)
        #expect(sample.internalBytes == 600_000_000)
        #expect(sample.compressedBytes == 400_000_000)
        #expect(sample.residentBytes == 2_200_000_000)
        #expect(sample.thermalState == .fair)
    }

    @Test("Optional fields survive as nil")
    func parseHandlesOptionalFieldsNil() {
        let raw = MemoryProbeParser.RawFields(
            physFootprint: 1_800_000_000,
            limitBytesRemaining: nil,
            internal: nil,
            compressed: nil,
            resident: nil
        )
        let sample = MemoryProbeParser.parse(raw, nowMs: 0, thermalState: .nominal)
        #expect(sample.physFootprintBytes == 1_800_000_000)
        #expect(sample.limitBytesRemaining == nil)
        #expect(sample.internalBytes == nil)
        #expect(sample.compressedBytes == nil)
        #expect(sample.residentBytes == nil)
    }

    // MARK: Safety fuse

    @Test("The fuse is not tripped under normal conditions")
    func fuseNotTrippedUnderNormalConditions() {
        let sample = MemorySample(
            timestampMs: 0, physFootprintBytes: 1_800_000_000,
            limitBytesRemaining: 1_000_000_000, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .fair
        )
        #expect(!sample.tripsFuse)
    }

    @Test("Critical thermal trips the fuse")
    func fuseTrippedOnCriticalThermal() {
        let sample = MemorySample(
            timestampMs: 0, physFootprintBytes: 1_800_000_000,
            limitBytesRemaining: 1_000_000_000, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .critical
        )
        #expect(sample.tripsFuse)
    }

    @Test("Jetsam proximity below the threshold trips the fuse")
    func fuseTrippedWhenJetsamProximityBelowThreshold() {
        // 200MB threshold; 150MB remaining trips it.
        let sample = MemorySample(
            timestampMs: 0, physFootprintBytes: 2_650_000_000,
            limitBytesRemaining: 150_000_000, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .serious
        )
        #expect(sample.tripsFuse)
    }

    @Test("Exactly at the threshold does not trip the fuse")
    func fuseNotTrippedAtExactlyThreshold() {
        // 200MB exactly: remaining == threshold, not < threshold.
        let exactly = MemorySafetyThreshold.jetsamProximityBytes
        let sample = MemorySample(
            timestampMs: 0, physFootprintBytes: 2_600_000_000,
            limitBytesRemaining: exactly, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .serious
        )
        #expect(!sample.tripsFuse)
    }

    @Test("An unknown limit leaves only thermal able to trip the fuse")
    func fuseNotTrippedWhenLimitUnknown() {
        // If limit_bytes_remaining is unavailable (nil), only thermal can trip.
        let sample = MemorySample(
            timestampMs: 0, physFootprintBytes: 2_900_000_000,
            limitBytesRemaining: nil, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .serious
        )
        #expect(!sample.tripsFuse)
    }

    // MARK: CSV export

    @Test("The CSV header columns are fixed")
    func csvHeaderColumns() {
        let columns = MemoryCsvExporter.header.split(separator: ",").map(String.init)
        #expect(columns == [
            "t_ms", "phys_footprint", "limit_remaining", "internal",
            "compressed", "resident", "thermal_state", "fuse_tripped",
        ])
    }

    @Test("A CSV row renders all fields")
    func csvRowRendersAllFields() {
        let sample = MemorySample(
            timestampMs: 12_000, physFootprintBytes: 1_800_000_000,
            limitBytesRemaining: 1_000_000_000, internalBytes: 600_000_000,
            compressedBytes: 400_000_000, residentBytes: 2_200_000_000,
            thermalState: .fair
        )
        let row = MemoryCsvExporter.row(sample)
        #expect(row == "12000,1800000000,1000000000,600000000,400000000,2200000000,fair,0")
    }

    @Test("A CSV row renders nil fields as empty")
    func csvRowRendersNilFieldsAsEmpty() {
        let sample = MemorySample(
            timestampMs: 0, physFootprintBytes: 1_800_000_000,
            limitBytesRemaining: nil, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .nominal
        )
        let row = MemoryCsvExporter.row(sample)
        #expect(row == "0,1800000000,,,,,nominal,0")
    }

    @Test("A CSV row marks a tripped fuse")
    func csvRowMarksFuseTripped() {
        let sample = MemorySample(
            timestampMs: 30_000, physFootprintBytes: 2_700_000_000,
            limitBytesRemaining: 100_000_000, internalBytes: nil, compressedBytes: nil,
            residentBytes: nil, thermalState: .critical
        )
        let row = MemoryCsvExporter.row(sample)
        #expect(row.hasSuffix(",critical,1"))
    }

    @Test("Export joins the header and the rows")
    func csvExportJoinsHeaderAndRows() {
        let samples = [
            MemorySample(timestampMs: 0, physFootprintBytes: 1_000_000_000,
                         limitBytesRemaining: 2_000_000_000, internalBytes: nil,
                         compressedBytes: nil, residentBytes: nil, thermalState: .nominal),
            MemorySample(timestampMs: 1_000, physFootprintBytes: 1_500_000_000,
                         limitBytesRemaining: 1_500_000_000, internalBytes: nil,
                         compressedBytes: nil, residentBytes: nil, thermalState: .fair),
        ]
        let csv = MemoryCsvExporter.export(samples)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #expect(lines.count == 3) // header + 2 rows
        #expect(lines[0] == MemoryCsvExporter.header)
        #expect(lines[1].hasPrefix("0,"))
        #expect(lines[2].hasPrefix("1000,"))
    }
}
