import SwiftUI
import NTFSCore

/// ⌘I panel: details of the selection (or the current folder), with folder totals computed in the background.
struct ItemInspector: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive
    let browser: BrowserModel

    @State private var summary: FolderSummary?
    @State private var measuring = false

    private var items: [FileItem] { browser.selectedItems }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if items.count == 1, let item = items.first {
                    single(item)
                } else if items.count > 1 {
                    multiple
                } else {
                    folderHere
                }
            }
            .padding(16)
        }
        .background(palette.background.color)
        .task(id: items.map(\.id)) { await measure() }
    }

    private func single(_ item: FileItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 10) {
                FileIcon(item: item, size: 72)
                Text(item.name).font(.headline).fontDesign(.rounded).multilineTextAlignment(.center).textSelection(.enabled)
                Text(item.kind).font(.caption).foregroundStyle(palette.secondaryText.color)
            }
            .frame(maxWidth: .infinity)
            Card {
                SectionLabel(text: "Info")
                if item.isDirectory {
                    InfoRow(label: "Contents", value: summaryText)
                    InfoRow(label: "Size", value: summary.map { Fmt.bytes($0.bytes) } ?? (measuring ? "Calculating…" : "—"))
                } else {
                    InfoRow(label: "Size", value: item.size.map { "\(Fmt.bytes($0)) (\($0.formatted()) bytes)" } ?? "—")
                }
                InfoRow(label: "Modified", value: item.modified.map { $0.formatted(Fmt.date) } ?? "—")
                InfoRow(label: "Where", value: (item.path as NSString).deletingLastPathComponent, mono: true)
                if item.isHidden { InfoRow(label: "Attributes", value: "Hidden") }
            }
            if !item.isDirectory {
                Button { Task { if let url = await model.previewURL(for: item, in: browser) { NSWorkspace.shared.open(url) } } } label: {
                    Label(browser.store is LocalFileStore ? "Open" : "Open a Copy", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .help(browser.store is LocalFileStore ? "Open with the default app" : "Opens a temporary copy; changes aren’t saved to the drive")
            }
        }
    }

    private var multiple: some View {
        Card {
            SectionLabel(text: "\(items.count) items selected")
            let files = items.filter { !$0.isDirectory }
            InfoRow(label: "Files", value: "\(files.count)")
            InfoRow(label: "Folders", value: "\(items.count - files.count)")
            InfoRow(label: "Size of files", value: Fmt.bytes(files.reduce(0) { $0 + ($1.size ?? 0) }))
        }
    }

    private var folderHere: some View {
        Card {
            SectionLabel(text: "This folder")
            InfoRow(label: "Name", value: browser.breadcrumbs.last?.name ?? drive.name)
            InfoRow(label: "Items", value: "\(browser.items.count)")
            InfoRow(label: "Path", value: browser.currentPath, mono: true)
            InfoRow(label: "Drive", value: "\(drive.name) · \(drive.fileSystem.displayName)")
            if let info = model.volumeInfo(for: drive) {
                InfoRow(label: "NTFS version", value: info.version)
                InfoRow(label: "Cluster size", value: Fmt.bytes(Int64(info.clusterSize)))
            }
        }
    }

    private var summaryText: String {
        guard let summary else { return measuring ? "Calculating…" : "—" }
        return "\(summary.files.formatted()) files, \(summary.folders.formatted()) folders"
    }

    private func measure() async {
        summary = nil
        guard items.count == 1, let item = items.first, item.isDirectory else { return }
        measuring = true
        let result = await model.summary(of: item, in: browser)
        if !Task.isCancelled { summary = result; measuring = false }
    }
}
