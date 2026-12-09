// Numeric priority ordering for `ActionValidator`, ported from
// `src/engine/actionValidator.js:8` (`PRIORITY_RANK`).
//
// `Priority` (FirstAidDomain) is declared DESCENDING — critical, high, normal, low,
// silent — so `allCases.firstIndex(of:)` would assign critical=0 … silent=4, the
// inverse of what the JS ladder needs. JS ranks ascending: silent < low < normal <
// high < critical, so a lower rank interrupts a higher one. This table reproduces
// that exactly, per the doc comment at `ProtocolEnums.swift:20-21`.

/// Ascending rank of a priority string, matching JS `PRIORITY_RANK`.
///
/// Unknown values fall back to `normal` (rank 2), mirroring `normalizePriority` in
/// `actionValidator.js`, which defaults an unrecognised priority to `"normal"` before
/// any rank lookup happens.
enum PriorityRank {
    static let table: [String: Int] = [
        "silent": 0,
        "low": 1,
        "normal": 2,
        "high": 3,
        "critical": 4,
    ]

    /// Rank of `priority`, or `normal`'s rank if the string is not in the table.
    static func rank(_ priority: String) -> Int {
        table[priority] ?? table["normal"]!
    }

    /// Rank of `critical`; the bar `isLowerPriorityInterruptingCritical` compares
    /// against.
    static let critical = 4
}
