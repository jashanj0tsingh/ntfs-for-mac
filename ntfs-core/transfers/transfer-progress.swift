import Foundation
import Synchronization

/// Thread-safe progress shared between the copy threads and the UI.
public final class TransferProgress: Sendable {
    public enum State: Equatable, Sendable { case pending, running, finished, cancelled, failed(String) }

    public struct Snapshot: Equatable, Sendable {
        public var state: State = .pending
        public var totalBytes: Int64 = 0
        public var completedBytes: Int64 = 0
        public var totalFiles = 0
        public var completedFiles = 0
        public var currentName = ""
        public var bytesPerSecond: Double = 0
        public var secondsRemaining: TimeInterval?
        /// True while the source is still being scanned: totals are still growing and there's no time estimate.
        public var isScanning = false

        public var fractionCompleted: Double { totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0 }
    }

    private struct Inner {
        var snapshot = Snapshot()
        var meter = ThroughputMeter()
        var cancelled = false
        var startedAt: TimeInterval?, scanFinishedAt: TimeInterval?, firstByteAt: TimeInterval?, endedAt: TimeInterval?
        var onChange: (@Sendable (Snapshot) -> Void)?
    }

    private let inner = Mutex(Inner())
    private let clock: @Sendable () -> TimeInterval

    public init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    /// Called (on the copy thread) after every change.
    public var onChange: (@Sendable (Snapshot) -> Void)? {
        get { inner.withLock { $0.onChange } }
        set { inner.withLock { $0.onChange = newValue } }
    }

    public var snapshot: Snapshot { inner.withLock { $0.snapshot } }
    public var isCancelled: Bool { inner.withLock { $0.cancelled } }
    public func cancel() { inner.withLock { $0.cancelled = true } }

    /// Timings and totals for the log.
    public var report: TransferReport {
        let now = clock()
        return inner.withLock { inner in
            let started = inner.startedAt ?? now, ended = inner.endedAt ?? now
            let sending = inner.firstByteAt.map { ended - $0 } ?? 0
            return TransferReport(state: inner.snapshot.state, files: inner.snapshot.completedFiles,
                                  bytes: inner.snapshot.completedBytes, duration: ended - started,
                                  scanDuration: inner.scanFinishedAt.map { $0 - started },
                                  timeToFirstByte: inner.firstByteAt.map { $0 - started },
                                  averageBytesPerSecond: sending > 0 ? Double(inner.snapshot.completedBytes) / sending : 0)
        }
    }

    func begin(totalBytes: Int64, totalFiles: Int) {
        let now = clock()
        inner.withLock { $0.startedAt = now; $0.scanFinishedAt = now }
        update { s, _ in s.state = .running; s.totalBytes = totalBytes; s.totalFiles = totalFiles }
    }

    /// Starts a copy whose totals grow as the source is scanned (`discovered`) until `finishScanning`.
    func beginScanning() {
        let now = clock()
        inner.withLock { $0.startedAt = now }
        update { s, _ in s.state = .running; s.isScanning = true }
    }

    func discovered(bytes: Int64) { update { s, _ in s.totalBytes += bytes; s.totalFiles += 1 } }

    func finishScanning() {
        let now = clock()
        inner.withLock { $0.scanFinishedAt = now }
        update { s, _ in s.isScanning = false }
    }

    func startFile(_ name: String) { update { s, _ in s.currentName = name } }

    func advance(bytes: Int64) {
        let now = clock()
        inner.withLock { if $0.firstByteAt == nil { $0.firstByteAt = now } }
        update { s, meter in
            s.completedBytes += bytes
            meter.record(totalBytes: s.completedBytes, at: now)
            s.bytesPerSecond = meter.bytesPerSecond
            s.secondsRemaining = s.isScanning ? nil : meter.secondsRemaining(forBytes: s.totalBytes - s.completedBytes)
        }
    }

    func finishFile() { update { s, _ in s.completedFiles += 1 } }

    func end(_ state: State) {
        let now = clock()
        inner.withLock { $0.endedAt = now }
        update { s, _ in s.state = state; s.secondsRemaining = nil }
    }

    private func update(_ body: (inout Snapshot, inout ThroughputMeter) -> Void) {
        let (snapshot, callback) = inner.withLock { inner -> (Snapshot, (@Sendable (Snapshot) -> Void)?) in
            body(&inner.snapshot, &inner.meter)
            return (inner.snapshot, inner.onChange)
        }
        callback?(snapshot)   // outside the lock so the callback may call cancel()
    }
}
