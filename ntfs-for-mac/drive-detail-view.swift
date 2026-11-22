import SwiftUI
import NTFSCore

/// A drive: a slim strip with its format, state and capacity, then its folders. The drive's actions (Enable
/// Writing, Eject) live in the toolbar and the File menu; the inspector is a column beside all of it.
struct DriveDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive
    @State private var showInspector = false

    var body: some View {
        VStack(spacing: 0) {
            DriveHeader(drive: drive)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)   // header stays put whatever is below
        // Beside the header and the folder alike, so opening it narrows both instead of covering the header.
        .inspector(isPresented: $showInspector) {
            Group {
                if let browser = model.browser(for: drive) {
                    ItemInspector(drive: drive, browser: browser)
                } else {
                    ContentUnavailableView("No Selection", systemImage: "info.circle")
                }
            }
            .inspectorColumnWidth(min: 240, ideal: 280, max: 360)
        }
        .toolbar { driveActions }
        .focusedSceneValue(\.inspectorShown, $showInspector)
        .animation(.easeOut(duration: 0.2), value: model.activity(for: drive))
        .navigationTitle(drive.name)
        .navigationSubtitle(subtitle)
    }

    /// Debug builds only: `NTFS_DRIVE_STATE=opening|handingBack|remounting|unmounted` shows that state, for snapshots.
    private var forcedState: DriveActivity? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["NTFS_DRIVE_STATE"] {
        case "opening": return .openingForWriting
        case "handingBack": return .handingBack
        case "remounting": return .remounting
        case "unmounted": return .idle
        default: return nil
        }
        #else
        return nil
        #endif
    }

    @ViewBuilder private var content: some View {
        if forcedState == nil, let browser = model.browser(for: drive) {
            BrowserView(drive: drive, browser: browser, showInspector: $showInspector)
        } else {
            switch forcedState ?? model.activity(for: drive) {
            case .openingForWriting:
                DriveStateView(symbol: "lock.open", title: "Opening “\(drive.name)” for writing…",
                               message: "Enter your password in the macOS prompt. The drive leaves Finder until you finish writing.",
                               working: true)
            case .handingBack:
                DriveStateView(symbol: "externaldrive.badge.checkmark", title: "Handing “\(drive.name)” back to macOS…",
                               message: "Your changes are saved. macOS is checking the drive; it reappears in Finder when that’s done.",
                               working: true)
            case .remounting:
                DriveStateView(symbol: "externaldrive.badge.timemachine", title: "Mounting “\(drive.name)”…",
                               message: "macOS is checking the drive. It appears here and in Finder when it’s ready.",
                               working: true)
            case .idle:
                DriveStateView(symbol: "externaldrive", title: "Not mounted",
                               message: "macOS hasn’t mounted “\(drive.name)”.", working: false) {
                    HStack(spacing: 10) {
                        Button("Mount") { Task { await model.mount(drive) } }
                            .buttonStyle(.glass)
                        if drive.needsWriteEnable {
                            Button("Enable Writing") { Task { await model.enableWriting(drive) } }
                        }
                    }
                    .controlSize(.large)
                }
            }
        }
    }

    /// The drive's primary action on its own, then Eject at the far trailing end, so Eject stays put whether or not
    /// the drive needs Enable Writing: only an NTFS drive macOS can't write to does (exFAT, FAT32 and the like are
    /// writable already). While writing, Finish Writing takes its place.
    @ToolbarContentBuilder private var driveActions: some ToolbarContent {
        if drive.kind == .external {
            if model.isWriting(drive) || drive.needsWriteEnable {
                ToolbarItem(placement: .primaryAction) {
                    if model.isWriting(drive) {
                        Button { Task { await model.finishWriting(drive) } } label: { Label("Finish Writing", systemImage: "checkmark") }
                            .labelStyle(.titleAndIcon)
                            .help("Save changes and hand the drive back to Finder")
                            .disabled(model.activity(for: drive) != .idle)
                    } else {
                        Button { Task { await model.enableWriting(drive) } } label: { Label("Enable Writing", systemImage: "pencil") }
                            .labelStyle(.titleAndIcon)
                            .help("macOS asks for an administrator password; the drive leaves Finder until you finish")
                            .disabled(model.activity(for: drive) != .idle)
                    }
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await model.eject(drive) } } label: { Label("Eject", systemImage: "eject") }
                    .help("Eject “\(drive.name)”")
                    .disabled(model.activity(for: drive) != .idle)
            }
        }
    }

    private var subtitle: String {
        if drive.kind == .mac { return "Home folder" }
        switch model.activity(for: drive) {
        case .openingForWriting: return "Opening for writing…"
        case .handingBack: return "Handing back to macOS…"
        case .remounting: return "Mounting…"
        case .idle: return model.isWriting(drive) || drive.isWritable ? "Read & Write" : "Read-only"
        }
    }
}

/// Fills the space under the header while the drive has no folder list to show.
private struct DriveStateView<Actions: View>: View {
    @Environment(\.palette) private var palette
    let symbol: String
    let title: String
    let message: String
    let working: Bool
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(palette.accent.color)
                .symbolEffect(.pulse, isActive: working)
            Text(title)
                .font(.title3.weight(.semibold))
                .fontDesign(.rounded)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.callout)
                .foregroundStyle(palette.secondaryText.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if working {
                ScanningBar(height: 4).frame(width: 180).padding(.top, 4)
            }
            actions.padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }
}

extension DriveStateView where Actions == EmptyView {
    init(symbol: String, title: String, message: String, working: Bool) {
        self.init(symbol: symbol, title: title, message: message, working: working) { EmptyView() }
    }
}

private struct DriveHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive

    private var info: NTFSVolumeInfo? { model.volumeInfo(for: drive) }

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: drive.symbol)
                    .font(.system(size: 24))
                    .foregroundStyle(palette.accent.color)
                    .frame(width: 48, height: 48)
                    .background(palette.accent.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(info?.label.isEmpty == false ? info!.label : drive.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Badge(text: drive.fileSystem.displayName, systemImage: "internaldrive", tint: palette.accent.color)
                        if let bus = drive.busProtocol {
                            Badge(text: bus, systemImage: "cable.connector", tint: palette.secondaryText.color)
                        }
                        stateBadge
                    }
                }
                Spacer(minLength: 0)
            }
            if let usage = model.usage(for: drive) {
                VStack(alignment: .leading, spacing: 10) {
                    CapacityBar(used: usage.fraction, height: 8)
                    HStack(alignment: .firstTextBaseline, spacing: 28) {
                        Metric(label: "Used", value: Fmt.bytes(usage.used), dot: palette.accent.color)
                        Metric(label: "Available", value: Fmt.bytes(usage.free), dot: palette.separator.color)
                        Metric(label: "Total", value: Fmt.bytes(usage.total))
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding([.horizontal, .top], 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var stateBadge: some View {
        if let info, info.isReadOnly, info.wasDirty {
            Badge(text: "Windows hibernated — read-only", systemImage: "exclamationmark.triangle.fill", tint: palette.warning.color)
        } else if drive.kind == .external {
            if (model.isWriting(drive) || drive.isWritable) && info?.isReadOnly != true {
                Badge(text: "Read & Write", systemImage: "checkmark.circle.fill", tint: palette.success.color)
            } else {
                Badge(text: "Read-only", systemImage: "lock.fill", tint: palette.warning.color)
            }
        }
    }
}

/// One figure under the capacity bar: a small label over a large number, with the bar colour it stands for.
private struct Metric: View {
    @Environment(\.palette) private var palette
    let label: String
    let value: String
    var dot: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
                Text(label.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(palette.secondaryText.color)
            }
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }
}
