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
            Divider()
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
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: drive.symbol)
                .font(.title2)
                .foregroundStyle(palette.accent.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    Text(details).foregroundStyle(palette.secondaryText.color)
                    state
                    Spacer(minLength: 12)
                    if let usage = model.usage(for: drive) {
                        Text("\(Fmt.bytes(usage.used)) used of \(Fmt.bytes(usage.total)) · \(Fmt.bytes(usage.free)) available")
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryText.color)
                            .lineLimit(1)
                    }
                }
                .font(.callout)
                if let usage = model.usage(for: drive) { CapacityBar(used: usage.fraction, height: 6) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// "NTFS · USB"
    private var details: String {
        ([drive.fileSystem.displayName] + (drive.busProtocol.map { [$0] } ?? [])).joined(separator: " · ")
    }

    /// Read-only is a state, not a problem, so it's quiet; only a hibernated Windows drive gets the warning colour.
    @ViewBuilder private var state: some View {
        if let info, info.isReadOnly, info.wasDirty {
            Label("Windows hibernated — read-only", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning.color)
        } else if drive.kind == .external {
            if (model.isWriting(drive) || drive.isWritable) && info?.isReadOnly != true {
                Label("Read & Write", systemImage: "pencil").foregroundStyle(palette.success.color)
            } else {
                Label("Read-only", systemImage: "lock.fill").foregroundStyle(palette.secondaryText.color)
            }
        }
    }
}
