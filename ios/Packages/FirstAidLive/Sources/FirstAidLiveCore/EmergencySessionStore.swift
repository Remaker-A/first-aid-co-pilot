import Foundation

/// The reason a checkpoint is being saved. The file store is synchronous and
/// always atomic; a coordinator uses this value to decide whether it may coalesce
/// a high-frequency CPR update before it reaches the store.
public enum EmergencySessionSaveUrgency: Equatable, Sendable {
    case routine
    case immediate
    case backgroundFlush
}

/// Persistence boundary for the one active emergency snapshot.
///
/// The Core protocol deliberately accepts an already-selected directory. The iOS
/// adapter owns Application Support lookup and file-protection policy; macOS tests
/// can inject a temporary directory without depending on a sandbox.
public protocol EmergencySessionPersisting: AnyObject {
    func loadRecoverable(now: String) -> EmergencySessionSnapshot?
    func loadStored(now: String) -> EmergencySessionSnapshot?
    func save(_ snapshot: EmergencySessionSnapshot, urgency: EmergencySessionSaveUrgency) throws
    func markReportOnly(sessionID: String) throws
    func delete()
    func purgeExpired(now: String)
}

public enum EmergencySessionStoreError: Error, Equatable, Sendable {
    case unsupportedSnapshot
    case fileProtectionNotApplied
    case sessionNotFound
    case sessionIDMismatch
}

/// JSON file implementation retaining exactly one snapshot. A replacement is
/// written beside the destination and atomically swapped in, so a termination
/// cannot leave a partially encoded session mistaken for a real emergency.
public final class FileEmergencySessionStore: EmergencySessionPersisting {
    public static let defaultFilename = "active-emergency-session.json"

    public let directory: URL
    public let snapshotURL: URL
    /// A known, short-lived staging path. It is always removed before reads and
    /// writes, so an interruption cannot grow an unbounded set of temporary
    /// files beside the one supported snapshot.
    public let temporaryURL: URL

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Platform policy supplied by the host. Core owns atomic replacement, but
    /// deliberately does not choose iOS file-protection attributes itself.
    private let fileProtectionApplier: (URL) throws -> Void

    public init(
        directory: URL,
        filename: String = FileEmergencySessionStore.defaultFilename,
        fileManager: FileManager = .default,
        fileProtectionApplier: @escaping (URL) throws -> Void
    ) {
        self.directory = directory
        self.snapshotURL = directory.appendingPathComponent(filename, isDirectory: false)
        self.temporaryURL = directory.appendingPathComponent(".\(filename).tmp", isDirectory: false)
        self.fileManager = fileManager
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        self.fileProtectionApplier = fileProtectionApplier
    }

    public func loadRecoverable(now: String) -> EmergencySessionSnapshot? {
        guard let snapshot = loadStored(now: now), snapshot.disposition == .recoverable else {
            return nil
        }
        return snapshot
    }

    /// Reads either a recoverable or report-only record. This is intentionally
    /// separate from `loadRecoverable`: an abandoned session must remain available
    /// for handover without ever returning to the launch recovery card.
    public func loadStored(now: String) -> EmergencySessionSnapshot? {
        cleanupTemporaryFile()
        guard fileManager.fileExists(atPath: snapshotURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: snapshotURL)
            let snapshot = try decoder.decode(EmergencySessionSnapshot.self, from: data)
            guard snapshot.isSupported(), !snapshot.isExpired(now: now) else {
                delete()
                return nil
            }
            return snapshot
        } catch {
            // Fail closed. A partial/corrupt or future-version file must not be
            // presented as a clinical recovery candidate on the next launch.
            delete()
            return nil
        }
    }

    public func save(_ snapshot: EmergencySessionSnapshot, urgency: EmergencySessionSaveUrgency) throws {
        guard snapshot.isSupported() else { throw EmergencySessionStoreError.unsupportedSnapshot }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let data = try encoder.encode(snapshot)
        cleanupTemporaryFile()
        var replacedSnapshot = false
        do {
            // This path is never read as a snapshot. A complete synchronous
            // write followed by a same-directory replace/move gives the durable
            // destination its atomic boundary while leaving one cleanable file
            // if the process dies before that boundary.
            try data.write(to: temporaryURL)
            try applyFileProtection(to: temporaryURL)

            if fileManager.fileExists(atPath: snapshotURL.path) {
                _ = try fileManager.replaceItemAt(snapshotURL, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: snapshotURL)
            }
            replacedSnapshot = true
            try applyFileProtection(to: snapshotURL)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            // If protection could not be verified after replacement, fail closed
            // rather than retaining a medical snapshot with unknown at-rest
            // protection. A later checkpoint can safely recreate it.
            if replacedSnapshot {
                try? fileManager.removeItem(at: snapshotURL)
            }
            throw error
        }
    }

    public func markReportOnly(sessionID: String) throws {
        guard let snapshot = readWithoutExpiryCheck() else {
            throw EmergencySessionStoreError.sessionNotFound
        }
        guard snapshot.sessionID == sessionID else {
            throw EmergencySessionStoreError.sessionIDMismatch
        }
        guard snapshot.isSupported() else {
            delete()
            return
        }
        var reportOnly = snapshot
        reportOnly.disposition = .reportOnly
        try save(reportOnly, urgency: .immediate)
    }

    public func delete() {
        if fileManager.fileExists(atPath: snapshotURL.path) {
            try? fileManager.removeItem(at: snapshotURL)
        }
        cleanupTemporaryFile()
    }

    public func purgeExpired(now: String) {
        _ = loadStored(now: now)
    }

    private func readWithoutExpiryCheck() -> EmergencySessionSnapshot? {
        cleanupTemporaryFile()
        guard fileManager.fileExists(atPath: snapshotURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: snapshotURL)
            return try decoder.decode(EmergencySessionSnapshot.self, from: data)
        } catch {
            delete()
            return nil
        }
    }

    private func cleanupTemporaryFile() {
        guard fileManager.fileExists(atPath: temporaryURL.path) else { return }
        try? fileManager.removeItem(at: temporaryURL)
    }

    private func applyFileProtection(to url: URL) throws {
        try fileProtectionApplier(url)
    }
}
