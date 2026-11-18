import Foundation

/// What the transfer panel shows for one copy. Formatting is injected so the app can use the system's
/// byte and duration styles.
public struct TransferStatus: Equatable {
    /// "42%", "Scanning…", "Cancelling…", "Failed"…
    public var headline: String
    /// Nil while the total is still unknown: the bar slides instead of filling.
    public var fraction: Double?
    public var detail: String
    /// The file being written, shown on its own line so a long or slow file is visible.
    public var currentItem: String?

    public init(_ s: TransferProgress.Snapshot, isCancelling: Bool,
                bytes: (Int64) -> String, duration: (TimeInterval) -> String) {
        let copied = "\(s.completedFiles) files (\(bytes(s.completedBytes)))"
        let rate = s.bytesPerSecond > 0 ? "\(bytes(Int64(s.bytesPerSecond)))/s" : nil
        currentItem = nil
        switch s.state {
        case .pending:
            headline = "Starting…"; fraction = nil; detail = "Preparing…"
        case .failed(let message):
            headline = "Failed"; fraction = s.fractionCompleted; detail = message
        case .cancelled:
            headline = "Cancelled"; fraction = s.fractionCompleted; detail = "Copied \(copied) before stopping"
        case .finished:
            headline = "Done"; fraction = 1; detail = "Copied \(copied)"
        case .running where isCancelling:
            headline = "Cancelling…"; fraction = s.fractionCompleted
            detail = "Finishing the current chunk and removing the partial file"
        case .running where s.isScanning:
            headline = "Scanning…"; fraction = nil
            detail = (["Found \(s.totalFiles) files (\(bytes(s.totalBytes)))",
                       "copied \(s.completedFiles) (\(bytes(s.completedBytes)))"] + [rate].compactMap { $0 })
                .joined(separator: " · ")
            currentItem = s.currentName.isEmpty ? nil : s.currentName
        case .running:
            let fraction = s.fractionCompleted
            headline = "\(Int((fraction * 100).rounded(.down)))%"
            self.fraction = fraction
            detail = (["\(bytes(s.completedBytes)) of \(bytes(s.totalBytes))", "\(s.completedFiles) of \(s.totalFiles) files",
                       rate, s.secondsRemaining.map { "\(duration($0)) left" }].compactMap { $0 })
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
