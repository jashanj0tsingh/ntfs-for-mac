import SwiftUI
import NTFSCore

/// Header card with the drive's basic info and actions, above its file browser.
struct DriveDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive

    var body: some View {
        VStack(spacing: 0) {
            DriveHeader(drive: drive)
                .padding([.horizontal, .top], 16)
                .padding(.bottom, 10)
            if let browser = model.browser(for: drive) {
                BrowserView(drive: drive, browser: browser)
            } else {
                ContentUnavailableView {
                    Label("Not mounted", systemImage: "externaldrive.badge.xmark")
                } description: {
                    Text("macOS hasn’t mounted this drive. Enable writing to open it directly.")
                }
            }
        }
        .navigationTitle(drive.name)
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        if drive.kind == .mac { return "Home folder" }
        return model.isWriting(drive) || drive.isWritable ? "Read & Write" : "Read-only"
    }
}

private struct DriveHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive

    private var info: NTFSVolumeInfo? { model.volumeInfo(for: drive) }
    private var total: Int64 { info?.totalBytes ?? drive.totalBytes }
    private var free: Int64 { info?.freeBytes ?? drive.freeBytes }

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: drive.symbol)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(palette.accent.color)
                    .frame(width: 50, height: 50)
                    .background(palette.accent.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(info?.label.isEmpty == false ? info!.label : drive.name)
                        .font(.title2.weight(.semibold))
                        .fontDesign(.rounded)
                    HStack(spacing: 6) {
                        Badge(text: drive.fileSystem.displayName, systemImage: "internaldrive", tint: palette.accent.color)
                        if let bus = drive.busProtocol { Badge(text: bus, systemImage: "cable.connector", tint: palette.secondaryText.color) }
                        statusBadge
                    }
                }
                Spacer()
                actions
            }
            if total > 0 && (drive.isMounted || info != nil) {
                VStack(alignment: .leading, spacing: 6) {
                    CapacityBar(used: Double(max(0, total - free)) / Double(total), height: 8)
                    HStack {
                        Text("\(Fmt.bytes(max(0, total - free))) used of \(Fmt.bytes(total))")
                        Spacer()
                        Text("\(Fmt.bytes(free)) free")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText.color)
                }
            }
        }
    }

    @ViewBuilder private var statusBadge: some View {
        if let info, info.isReadOnly {
            Badge(text: info.wasDirty ? "Windows hibernated — read-only" : "Read-only", systemImage: "exclamationmark.triangle.fill", tint: palette.warning.color)
        } else if model.isWriting(drive) || drive.isWritable {
            Badge(text: "Writable", systemImage: "checkmark.circle.fill", tint: palette.success.color)
        } else {
            Badge(text: "Read-only", systemImage: "lock.fill", tint: palette.warning.color)
        }
    }

    @ViewBuilder private var actions: some View {
        if drive.kind == .external {
            HStack(spacing: 8) {
                if drive.fileSystem == .ntfs {
                    if model.isWriting(drive) {
                        Button { Task { await model.finishWriting(drive) } } label: { Label("Finish Writing", systemImage: "checkmark") }
                            .buttonStyle(.glass)
                            .help("Flush changes and hand the drive back to Finder")
                    } else {
                        Button { Task { await model.enableWriting(drive) } } label: { Label("Enable Writing", systemImage: "pencil") }
                            .buttonStyle(.glassProminent)
                            .help("macOS asks for an administrator password; the drive leaves Finder until you finish")
                    }
                }
                Button { Task { await model.eject(drive) } } label: { Image(systemName: "eject.fill") }
                    .buttonStyle(.glass)
                    .help("Eject")
            }
            .controlSize(.large)
            .disabled(model.busyMessage != nil)
        }
    }
}
