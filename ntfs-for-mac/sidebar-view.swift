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
                            if drive.fileSystem == .ntfs {
                                if model.isWriting(drive) {
                                    Button("Finish Writing") { Task { await model.finishWriting(drive) } }
                                } else {
                                    Button("Enable Writing") { Task { await model.enableWriting(drive) } }
                                }
                            }
                            Button("Eject") { Task { await model.eject(drive) } }
                        }
                }
                if !model.drives.contains(where: { $0.kind == .external }) {
                    Text(model.isRefreshing ? "Looking for drives…" : "No external drives")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText.color)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Powered by libntfs-3g").font(.caption2).foregroundStyle(palette.secondaryText.color)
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

private struct DriveRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: drive.symbol)
                .font(.title3)
                .foregroundStyle(model.isWriting(drive) ? palette.accent.color : palette.secondaryText.color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(drive.name).lineLimit(1)
                    if drive.kind == .external {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                            .help(model.isWriting(drive) || drive.isWritable ? "Read & write" : "Read-only")
                    }
                }
                Text("\(drive.fileSystem.displayName) · \(Fmt.bytes(drive.totalBytes))")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText.color)
                if drive.totalBytes > 0 && drive.isMounted && !model.isWriting(drive) { CapacityBar(used: drive.usedFraction, height: 3) }
            }
        }
        .padding(.vertical, 3)
    }

    private var statusColor: Color {
        (model.isWriting(drive) || drive.isWritable) ? palette.success.color : palette.warning.color
    }
}
