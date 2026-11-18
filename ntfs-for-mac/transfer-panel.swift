import SwiftUI
import NTFSCore

/// Live copy progress, pinned to the bottom of the window.
struct TransferPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.transfers.isEmpty {
            VStack(spacing: 8) {
                ForEach(model.transfers) { TransferRow(job: $0) }
            }
            .padding(12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private struct TransferRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let job: TransferJob

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let s = job.progress.snapshot
            HStack(spacing: 14) {
                Image(systemName: icon(s.state))
                    .font(.title3)
                    .foregroundStyle(tint(s.state))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(job.title).font(.callout.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(s.fractionCompleted, format: .percent.precision(.fractionLength(0)))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    CapacityBar(used: s.fractionCompleted, height: 5)
                    Text(detail(s))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if job.isActive {
                    Button { job.cancel() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.glass)
                        .help("Cancel")
                } else {
                    Button("Dismiss") { model.dismiss(job) }.buttonStyle(.glass)
                }
            }
            .padding(12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func detail(_ s: TransferProgress.Snapshot) -> String {
        switch s.state {
        case .failed(let message): return message
        case .pending: return "Preparing…"
        default:
            var parts = ["\(Fmt.bytes(s.completedBytes)) of \(Fmt.bytes(s.totalBytes))", "\(s.completedFiles)/\(s.totalFiles) files"]
            if s.bytesPerSecond > 0 { parts.append(Fmt.rate(s.bytesPerSecond)) }
            if let eta = s.secondsRemaining { parts.append("\(Fmt.duration(eta)) left") }
            if !s.currentName.isEmpty { parts.append(s.currentName) }
            return parts.joined(separator: " · ")
        }
    }

    private func icon(_ state: TransferProgress.State) -> String {
        if case .failed = state { return "exclamationmark.triangle.fill" }
        return "arrow.right.doc.on.clipboard"
    }

    private func tint(_ state: TransferProgress.State) -> Color {
        if case .failed = state { return palette.danger.color }
        return palette.accent.color
    }
}
