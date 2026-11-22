import SwiftUI
import UniformTypeIdentifiers
import NTFSCore

enum Fmt {
    static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    static func rate(_ bytesPerSecond: Double) -> String { bytes(Int64(bytesPerSecond)) + "/s" }
    static func duration(_ seconds: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        return f.string(from: seconds) ?? "—"
    }
    static let date: Date.FormatStyle = .dateTime.day().month(.abbreviated).year().hour().minute()
}

/// Bar for work whose total isn't known yet: a short accent segment slides across, so it's clearly alive.
struct ScanningBar: View {
    var height: CGFloat = 6
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.animation) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            GeometryReader { geo in
                let segment = geo.size.width * 0.3
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.accent.track)
                    Capsule()
                        .fill(palette.accent.color)
                        .frame(width: segment)
                        .offset(x: (geo.size.width + segment) * phase - segment)
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
        .accessibilityLabel("Scanning")
    }
}

/// Copy progress that fills as data lands, with a soft sheen sliding across the filled part while it moves.
struct FillingBar: View {
    var fraction: Double
    var isMoving: Bool
    var height: CGFloat = 7
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geo in
            let filled = max(height, geo.size.width * min(max(fraction, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(palette.accent.track)
                Capsule()
                    .fill(palette.accent.color)
                    .overlay(alignment: .leading) { if isMoving { Sheen(width: filled) } }
                    .clipShape(Capsule())
                    .frame(width: filled)
                    .animation(.easeOut(duration: 0.4), value: filled)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("\(Int(fraction * 100)) percent copied")
    }

    private struct Sheen: View {
        var width: CGFloat

        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                let band = max(width * 0.35, 24)
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.3), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: (width + band) * phase - band)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Data done in the accent over the accent's track, with the percentage in the middle. Spins while the total is
/// still being counted. Status colours only for an outcome: a green tick when done, a red warning when it failed.
struct ProgressRing: View {
    var fraction: Double?
    var label: String?
    var state: TransferProgress.State
    var lineWidth: CGFloat = 6
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if let fraction {
                Circle().stroke(palette.accent.track, lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0), 1))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: fraction)
            } else {
                Circle().stroke(palette.accent.track, lineWidth: lineWidth)
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                    Circle()
                        .trim(from: 0, to: 0.22)
                        .stroke(palette.accent.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(turn * 360 - 90))
                }
            }
            center
        }
        .padding(lineWidth / 2)
        .accessibilityElement()
        .accessibilityLabel(label.map { "\($0) copied" } ?? "Counting")
    }

    private var ringColor: Color {
        switch state {
        case .finished: palette.success.color
        case .failed: palette.danger.color
        case .cancelled: palette.secondaryText.color
        default: palette.accent.color
        }
    }

    @ViewBuilder private var center: some View {
        switch state {
        case .finished:
            Image(systemName: "checkmark").font(.system(size: 17, weight: .bold)).foregroundStyle(palette.success.color)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(palette.danger.color)
        default:
            if let label {
                Text(label).font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.7)
            } else {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// How full a drive is: the accent over a lighter step of it, turning warning past 90 % and danger past 97 %
/// (ThemePalette.meter). On a selected row, whose background is the accent, it's drawn in white.
struct CapacityBar: View {
    var used: Double
    var height: CGFloat = 6
    @Environment(\.palette) private var palette
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let onAccent = prominence == .increased
        let fill = onAccent ? Color.white : palette.meter(used).color
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(onAccent ? Color.white.opacity(0.3) : palette.meter(used).track)
                Capsule()
                    .fill(fill)
                    .frame(width: max(height, geo.size.width * min(max(used, 0), 1)))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("\(Int(used * 100)) percent used")
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.separator.color))
    }
}

struct InfoRow: View {
    var label: String
    var value: String
    var mono = false
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(value)
                .font(mono ? .callout.monospaced() : .callout)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .font(.callout)
    }
}

/// A pill: neutral capsule, text in the secondary text colour, and an icon carrying any meaning (a status colour,
/// or the secondary colour when it's just a fact like "NTFS").
struct Badge: View {
    var text: String
    var systemImage: String
    var tint: Color? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage).foregroundStyle(tint ?? palette.secondaryText.color)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(palette.fill.color, in: Capsule())
    }
}

struct SectionLabel: View {
    var text: String
    @Environment(\.palette) private var palette
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
    }
}

/// Finder's icon for an item's type (cached per extension).
struct FileIcon: View {
    var item: FileItem
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: Self.icon(for: item))
            .resizable()
            .frame(width: size, height: size)
            .opacity(item.isHidden ? 0.5 : 1)
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func icon(for item: FileItem) -> NSImage {
        let key = item.isDirectory ? "/" : (item.name as NSString).pathExtension.lowercased()
        if let cached = cache[key] { return cached }
        let type: UTType = item.isDirectory ? .folder : (UTType(filenameExtension: key) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        cache[key] = image
        return image
    }
}

extension Drive {
    var symbol: String {
        switch kind {
        case .mac: "laptopcomputer"
        case .external: fileSystem == .ntfs ? "externaldrive.fill" : "externaldrive"
        }
    }
}
