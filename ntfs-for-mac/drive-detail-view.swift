import SwiftUI
import NTFSCore

/// A drive: a header card with its name, format, state, capacity and actions, then its folders. The inspector is
/// a column beside all of it.
struct DriveDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive
    @State private var showInspector = false

    var body: some View {
        VStack(spacing: 0) {
            DriveHeader(drive: drive)
                .padding([.horizontal, .top], 16)
                .padding(.bottom, 10)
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
        .focusedSceneValue(\.inspectorShown, $showInspector)
        .animation(.easeOut(duration: 0.2), value: model.activity(for: drive))
        // With a folder showing, the browser titles the window with where you are. Without one (opening, handing
        // back, not mounted) the drive's name and state say what's happening.
        .navigationTitle(model.browser(for: drive) == nil ? drive.name : "")
        .navigationSubtitle(model.browser(for: drive) == nil ? subtitle : "")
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
                .foregroundStyle(.secondary)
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
                        Badge(text: drive.fileSystem.displayName, systemImage: "internaldrive")
                        if let bus = drive.busProtocol { Badge(text: bus, systemImage: "cable.connector") }
                        statusBadge
                    }
                }
                Spacer()
                actions
            }
            if let usage = model.usage(for: drive) {
                VStack(alignment: .leading, spacing: 6) {
                    CapacityBar(used: usage.fraction, height: 8)
                    HStack {
                        KeyedFigure(key: palette.meter(usage.fraction), filled: true, figure: Fmt.bytes(usage.used),
                                    rest: "used of \(Fmt.bytes(usage.total))")
                        Spacer()
                        KeyedFigure(key: palette.meter(usage.fraction), filled: false, figure: Fmt.bytes(usage.free), rest: "free")
                    }
                    .font(.callout.monospacedDigit())
                }
            }
        }
    }

    /// Facts are neutral pills; a status colour only where there's a status: writable (good), or a hibernated
    /// Windows drive (warning: it needs Windows to shut down fully). Plain read-only is just a fact.
    @ViewBuilder private var statusBadge: some View {
        if let info, info.isReadOnly, info.wasDirty {
            Badge(text: "Windows hibernated — read-only", systemImage: "exclamationmark.triangle.fill", tint: palette.warning.color)
        } else if (model.isWriting(drive) || drive.isWritable) && info?.isReadOnly != true {
            Badge(text: "Writable", systemImage: "checkmark.circle.fill", tint: palette.success.color)
        } else {
            Badge(text: "Read-only", systemImage: "lock.fill")
        }
    }

    @ViewBuilder private var actions: some View {
        if drive.kind == .external {
            HStack(spacing: 8) {
                if model.isWriting(drive) || drive.needsWriteEnable {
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
            .disabled(model.activity(for: drive) != .idle)
        }
    }
}

/// A figure under the capacity bar, keyed to it: a filled dot for the used part, a ring for the free part, both in
/// the bar's colour. The text stays in text colours (status colours are too faint to read as text).
private struct KeyedFigure: View {
    let key: Swatch
    let filled: Bool
    let figure: String
    let rest: String

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if filled { Circle().fill(key.color) } else { Circle().strokeBorder(key.color, lineWidth: 1.5) }
            }
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
            Text(figure).fontWeight(.semibold)
            Text(rest).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
