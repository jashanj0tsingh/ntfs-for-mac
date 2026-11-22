import SwiftUI
import NTFSCore

/// Live copy progress, pinned to the bottom of the window.
struct TransferPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.transfers.isEmpty {
            VStack(alignment: .trailing, spacing: 10) {
                if model.endedTransferCount > 1 {
                    Button("Clear Finished") { model.dismissEnded() }
                        .buttonStyle(.glass)
                        .help("Remove every copy that has ended")
                }
                // Past two rows the panel scrolls, so it never covers much of the window.
                if model.transfers.count > 2 {
                    ScrollView { rows.padding(.vertical, 2) }
                        .frame(height: 220)
                } else {
                    rows
                }
            }
            .padding(14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var rows: some View {
        VStack(spacing: 10) {
            ForEach(model.transfers) { TransferRow(job: $0) }
        }
    }
}

/// One copy: a ring of data done vs left, the title with elapsed / time left, a filling bar, the numbers,
/// and the file being written.
private struct TransferRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let job: TransferJob

    var body: some View {
        // Only a running copy changes; an ended one is drawn once, with no timer.
        if job.isActive {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in row }
        } else {
            row
        }
    }

    @ViewBuilder private var row: some View {
            let s = job.progress.snapshot
            let isCancelling = job.isActive && job.progress.isCancelled
            let status = TransferStatus(s, isCancelling: isCancelling, kind: job.kind, bytes: Fmt.bytes, duration: Fmt.duration)
            HStack(spacing: 16) {
                ProgressRing(fraction: status.fraction, label: status.percent, state: s.state)
                    .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(job.title).font(.body.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(status.headline)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(isFailed(s.state) ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .fontWeight(isFailed(s.state) ? .semibold : .regular)
                            .lineLimit(1)
                    }
                    if let fraction = status.fraction {
                        FillingBar(fraction: fraction, isMoving: s.state == .running && !isCancelling, height: 7)
                    } else {
                        ScanningBar(height: 7)
                    }
                    Text(status.detail)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let item = status.currentItem {
                        Label(item, systemImage: "doc")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if job.isActive {
                    Button { job.cancel() } label: { Image(systemName: "xmark").frame(width: 14, height: 14) }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .help("Cancel")
                        .disabled(job.progress.isCancelled)
                } else {
                    Button("Dismiss") { model.dismiss(job) }.buttonStyle(.glass).controlSize(.large)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// A failure reads as bold text beside the ring's red warning sign: status colours never colour text.
    private func isFailed(_ state: TransferProgress.State) -> Bool {
        if case .failed = state { return true }
        return false
    }
}
