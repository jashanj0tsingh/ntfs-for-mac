import Foundation
import os
import Synchronization

/// Where copy metrics go: the unified log in the app (Console.app, or
/// `log show --predicate 'subsystem == "io.github.ntfs-for-mac"' --info`), a recorder in tests.
/// Lines carry numbers and drive ids only — never file or folder names.
public protocol TransferLogging: Sendable {
    func log(_ line: String)
}

public struct SystemTransferLog: TransferLogging {
    private let logger = Logger(subsystem: "io.github.ntfs-for-mac", category: "transfers")
    public init() {}
    public func log(_ line: String) { logger.notice("\(line, privacy: .public)") }
}

/// How a copy went, for the log.
public struct TransferReport: Equatable, Sendable {
    public var state: TransferProgress.State
    public var files: Int
    public var bytes: Int64
    public var duration: TimeInterval
    /// Nil if the scan never finished (e.g. cancelled while scanning); 0 when the plan was known up front.
    public var scanDuration: TimeInterval?
    public var timeToFirstByte: TimeInterval?
    /// Measured from the first byte written, so scanning before it doesn't dilute the drive's real speed.
    public var averageBytesPerSecond: Double

    public var summaryLine: String {
        var line = "\(state.word) in \(fixed(duration, 1)) s · \(files) files · \(megabytes(bytes)) MB · "
            + "\(fixed(averageBytesPerSecond / 1e6, 1)) MB/s from first byte"
        if let scanDuration { line += " · scan \(fixed(scanDuration, 1)) s" }
        if let timeToFirstByte { line += " · first byte after \(fixed(timeToFirstByte, 2)) s" }
        return line
    }
}

extension TransferProgress.State {
    /// The state without any failure message (it may contain paths).
    var word: String {
        switch self {
        case .pending: "pending"
        case .running: "running"
        case .finished: "finished"
        case .cancelled: "cancelled"
        case .failed: "failed"
        }
    }
}

extension TransferProgress.Snapshot {
    /// One heartbeat line: numbers only.
    public var metricsLine: String {
        var line = "\(state.word)\(isScanning ? " (scanning)" : "") · \(completedFiles)/\(totalFiles) files · "
            + "\(megabytes(completedBytes))/\(megabytes(totalBytes)) MB · \(fixed(bytesPerSecond / 1e6, 1)) MB/s"
        if !isScanning, let secondsRemaining { line += " · \(Int(secondsRemaining.rounded())) s left" }
        return line
    }
}

extension NTFSIOStats {
    public func since(_ earlier: NTFSIOStats) -> NTFSIOStats {
        NTFSIOStats(reads: reads - earlier.reads, writes: writes - earlier.writes,
                    readBytes: readBytes - earlier.readBytes, writeBytes: writeBytes - earlier.writeBytes)
    }

    /// Raw device requests: how many, how much, and the average request size (small = seeking, large = streaming).
    public var line: String { "\(part(reads, readBytes, "reads")) · \(part(writes, writeBytes, "writes"))" }

    private func part(_ count: Int64, _ bytes: Int64, _ noun: String) -> String {
        guard count > 0 else { return "0 \(noun)" }
        return "\(count) \(noun) (\(megabytes(bytes)) MB, avg \(fixed(Double(bytes) / Double(count) / 1e3, 1)) KB)"
    }
}

private func megabytes(_ bytes: Int64) -> String { fixed(Double(bytes) / 1e6, 1) }
private func fixed(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }

/// Logs one copy: a start line, a heartbeat at most every `interval` seconds, then a summary and each NTFS
/// volume's raw I/O. Every line is tagged with a short job id.
final class TransferMetricsLog: Sendable {
    private let log: TransferLogging
    private let interval: TimeInterval
    private let tag = "[\(UUID().uuidString.prefix(8))]"
    private let sourceID: String, destinationID: String
    private let volumes: [(id: String, volume: NTFSVolume, before: NTFSIOStats)]
    private let lastBeat = Mutex<TimeInterval>(-.infinity)

    init(log: TransferLogging, interval: TimeInterval, source: FileStore, destination: FileStore) {
        self.log = log; self.interval = interval
        sourceID = source.id; destinationID = destination.id
        var seen = Set<ObjectIdentifier>()
        volumes = [source, destination].compactMap { $0 as? NTFSFileStore }.compactMap { store in
            guard seen.insert(ObjectIdentifier(store.volume)).inserted else { return nil }   // same volume both sides
            return (store.id, store.volume, store.volume.ioStats())
        }
    }

    func start(items: Int, progress: TransferProgress) {
        log.log("\(tag) start \(sourceID) → \(destinationID) · \(items) item\(items == 1 ? "" : "s")")
        progress.onChange = { [self] snapshot in
            let now = ProcessInfo.processInfo.systemUptime
            let due = lastBeat.withLock { last in
                guard now - last >= interval else { return false }
                last = now
                return true
            }
            if due && snapshot.state == .running { log.log("\(tag) \(snapshot.metricsLine)") }
        }
    }

    func finish(_ progress: TransferProgress) {
        progress.onChange = nil
        log.log("\(tag) \(progress.report.summaryLine)")
        for entry in volumes {
            log.log("\(tag) \(entry.id) I/O: \(entry.volume.ioStats().since(entry.before).line)")
        }
    }
}
