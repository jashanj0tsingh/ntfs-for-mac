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

/// Thin used/free bar with the theme's violet→pink gradient.
struct CapacityBar: View {
    var used: Double
    var height: CGFloat = 6
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.separator.color)
                Capsule()
                    .fill(LinearGradient(colors: [palette.accent.color, palette.accentSecondary.color], startPoint: .leading, endPoint: .trailing))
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
