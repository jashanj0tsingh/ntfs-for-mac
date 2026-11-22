import Foundation

/// What a job in the transfer panel does, for how it's worded.
public enum TransferKind: Equatable, Sendable {
    case copy, compress, delete

    /// "Copied 12 files", "Deleted 12 files".
    var pastVerb: String {
        switch self {
        case .copy: "Copied"
        case .compress: "Compressed"
        case .delete: "Deleted"
        }
    }

    var whileCancelling: String {
        switch self {
        case .copy: "Finishing the current chunk and removing the partial file"
        case .compress: "Removing the partial archive"
        case .delete: "Stopping after the current file"
        }
    }
}

/// What the transfer panel shows for one copy. Formatting is injected so the app can use the system's
/// byte and duration styles.
public struct TransferStatus: Equatable {
    /// Beside the title: "12m elapsed · 1h 5m left", "Scanning · 2m elapsed", "Cancelling…", "Done in 3h"…
    public var headline: String
    /// In the ring: "42%". Nil while the total is still unknown.
    public var percent: String?
    /// Nil while the total is still unknown: the bar slides instead of filling.
    public var fraction: Double?
    public var detail: String
    /// The file being written, shown on its own line so a long or slow file is visible.
    public var currentItem: String?

    public init(_ s: TransferProgress.Snapshot, isCancelling: Bool, kind: TransferKind = .copy,
                bytes: (Int64) -> String, duration: (TimeInterval) -> String) {
        let copied = "\(s.completedFiles) files (\(bytes(s.completedBytes)))"
        let rate = s.bytesPerSecond > 0 ? "\(bytes(Int64(s.bytesPerSecond)))/s" : nil
        let elapsed = "\(duration(s.elapsed)) elapsed"
        let percent = "\(Int((s.fractionCompleted * 100).rounded(.down)))%"
        currentItem = nil
        self.percent = percent
        switch s.state {
        case .pending:
            headline = "Starting…"; fraction = nil; detail = "Preparing…"; self.percent = nil
        case .failed(let message):
            headline = "Failed"; fraction = s.fractionCompleted; detail = message
        case .cancelled:
            headline = "Cancelled after \(duration(s.elapsed))"; fraction = s.fractionCompleted; detail = "\(kind.pastVerb) \(copied) before stopping"
        case .finished:
            headline = "Done in \(duration(s.elapsed))"; fraction = 1; self.percent = "100%"; detail = "\(kind.pastVerb) \(copied)"
        case .running where isCancelling:
            headline = "Cancelling…"; fraction = s.fractionCompleted
            detail = kind.whileCancelling
        case .running where s.isScanning:
            headline = "Scanning · \(elapsed)"; fraction = nil; self.percent = nil
            detail = (["Found \(s.totalFiles) files (\(bytes(s.totalBytes)))",
                       "\(kind.pastVerb.lowercased()) \(s.completedFiles) (\(bytes(s.completedBytes)))"] + [rate].compactMap { $0 })
                .joined(separator: " · ")
            currentItem = s.currentName.isEmpty ? nil : s.currentName
        case .running:
            headline = ([elapsed] + [s.secondsRemaining.map { "\(duration($0)) left" }].compactMap { $0 }).joined(separator: " · ")
            fraction = s.fractionCompleted
            detail = (["\(bytes(s.completedBytes)) of \(bytes(s.totalBytes))", "\(s.completedFiles) of \(s.totalFiles) files",
                       rate].compactMap { $0 })
                .joined(separator: " · ")
            currentItem = s.currentName.isEmpty ? nil : s.currentName
        }
        switch s.state {
        case .running where !isCancelling, .finished, .cancelled:
            if s.skippedItems > 0 { detail += " · \(s.skippedItems) skipped" }
        default: break
        }
    }
}
