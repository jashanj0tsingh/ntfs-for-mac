import SwiftUI
import NTFSCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedDriveID) {
            Section("This Mac") {
                ForEach(model.drives.filter { $0.kind == .mac }) { DriveRow(drive: $0).tag($0.id) }
            }
            Section("External Drives") {
                ForEach(model.drives.filter { $0.kind == .external }) { drive in
                    DriveRow(drive: drive)
                        .tag(drive.id)
                        .contextMenu {
                            if model.isWriting(drive) {
                                Button("Finish Writing") { Task { await model.finishWriting(drive) } }
                            } else if drive.needsWriteEnable {
                                Button("Enable Writing") { Task { await model.enableWriting(drive) } }
                            }
                            Button("Eject") { Task { await model.eject(drive) } }
                        }
                }
                if !model.drives.contains(where: { $0.kind == .external }) {
                    Text(model.isRefreshing ? "Looking for drives…" : "No external drives")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Powered by libntfs-3g").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Rescan drives")
                    .disabled(model.isRefreshing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

/// A drive in the sidebar. Everything uses text styles, so a selected (accent) row turns it all white; state is a
/// symbol, not a colour: a lock when read-only, a pencil while open for writing.
private struct DriveRow: View {
    @Environment(AppModel.self) private var model
    let drive: Drive

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: drive.symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(drive.name).lineLimit(1)
                    if let state {
                        Image(systemName: state.symbol)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help(state.help)
                            .accessibilityLabel(state.help)
                    }
                }
                Text("\(drive.fileSystem.displayName) · \(Fmt.bytes(drive.totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if drive.totalBytes > 0 && drive.isMounted && !model.isWriting(drive) { CapacityBar(used: drive.usedFraction, height: 3) }
            }
        }
        .padding(.vertical, 3)
    }

    private var state: (symbol: String, help: String)? {
        guard drive.kind == .external else { return nil }
        if model.isWriting(drive) { return ("pencil", "Open for writing") }
        return drive.isWritable ? nil : ("lock.fill", "Read-only")
    }
}
