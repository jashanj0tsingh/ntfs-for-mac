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

/// Bar for work whose total isn't known yet: a short gradient segment slides across, so it's clearly alive.
struct ScanningBar: View {
    var height: CGFloat = 6
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.animation) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            GeometryReader { geo in
                let segment = geo.size.width * 0.3
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.separator.color)
                    Capsule()
                        .fill(LinearGradient(colors: [palette.accent.color, palette.accentSecondary.color], startPoint: .leading, endPoint: .trailing))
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
                Capsule().fill(palette.separator.color)
                Capsule()
                    .fill(LinearGradient(colors: [palette.accent.color, palette.accentSecondary.color], startPoint: .leading, endPoint: .trailing))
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
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.45), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: (width + band) * phase - band)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Data done (green) against data left (soft red), with the percentage in the middle. Spins while the
/// total is still being counted; shows a tick when done and a warning sign when the copy failed.
struct ProgressRing: View {
    var fraction: Double?
    var label: String?
    var state: TransferProgress.State
    var lineWidth: CGFloat = 6
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if let fraction {
                Circle().stroke(palette.danger.color.opacity(0.22), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0), 1))
                    .stroke(palette.success.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: fraction)
            } else {
                Circle().stroke(palette.separator.color, lineWidth: lineWidth)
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
                    .foregroundStyle(palette.secondaryText.color)
            }
        }
    }
}

/// Thin used/free bar with the theme's violet→pink gradient.
struct CapacityBar: View {
    var used: Double
    var height: CGFloat = 6
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // Used in orange, what's available in green, as the figures under it say. Fills use the system
                // orange (the theme's warning colour is darkened for text and turns brown as a fill in light mode).
                Capsule().fill(palette.success.color.opacity(0.35))
                Capsule()
                    .fill(Color.orange)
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
            Text(label).foregroundStyle(palette.secondaryText.color)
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

struct Badge: View {
    var text: String
    var systemImage: String
    var tint: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

struct SectionLabel: View {
    var text: String
    @Environment(\.palette) private var palette
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(palette.secondaryText.color)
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
