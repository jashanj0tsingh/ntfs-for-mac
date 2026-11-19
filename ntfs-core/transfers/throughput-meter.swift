import Foundation

/// Transfer rate over a sliding time window (seconds), for a steady speed / ETA readout.
public struct ThroughputMeter: Sendable {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private let window: TimeInterval

    public init(window: TimeInterval = 3) { self.window = window }

    public mutating func record(totalBytes: Int64, at time: TimeInterval) {
        samples.append((time, totalBytes))
        while let first = samples.first, time - first.time > window { samples.removeFirst() }
    }

    public var bytesPerSecond: Double {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return 0 }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }

    public func secondsRemaining(forBytes remaining: Int64) -> TimeInterval? {
        let rate = bytesPerSecond
        return rate > 0 ? Double(remaining) / rate : nil
    }
}
