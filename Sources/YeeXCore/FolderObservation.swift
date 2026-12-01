import Foundation

public struct FolderObservation {
    public enum PollAction: Equatable { case keepPolling, scan, requireReload, idle }

    private static let maximumInitialPollRetries = 3
    public private(set) var scanning = false
    public private(set) var requiresReload = false
    private var retrying = false
    private var snapshot: Set<String>?
    private var initialPollRetries = 0
    private var changedDuringScan = false
    private var idlePolls = 0

    public init() {}

    public mutating func begin() {
        retrying = retrying || requiresReload
        requiresReload = false
        changedDuringScan = false
        scanning = true
    }

    /// Return true if a successful scan should be followed by another scan.
    public mutating func finish(_ result: ScanResult?) -> Bool {
        scanning = false
        if let result {
            snapshot = result.candidateNames
            initialPollRetries = 0
        } else {
            requiresReload = retrying || changedDuringScan || initialPollRetries >= Self.maximumInitialPollRetries
        }
        let scanAgain = result != nil && changedDuringScan
        changedDuringScan = false
        idlePolls = 0
        retrying = false
        return scanAgain
    }

    /// Return true if an automatic scan should begin.
    public mutating func changed() -> Bool {
        if scanning { changedDuringScan = true }
        return !scanning && !requiresReload
    }

    public mutating func poll(_ names: Set<String>) -> PollAction {
        guard !scanning, !requiresReload else { return .requireReload }
        // Only a successful scan establishes which entries the catalog has seen.
        if names != snapshot {
            if snapshot == nil { initialPollRetries += 1 }
            idlePolls = 0
            return .scan
        }
        idlePolls += 1
        if idlePolls >= 30 { idlePolls = 0; return .idle }
        return .keepPolling
    }
}
