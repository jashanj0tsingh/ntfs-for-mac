import SwiftUI
import QuickLook
import NTFSCore

struct BrowserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    let drive: Drive
    @Bindable var browser: BrowserModel

    @State private var sortOrder = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]
    @State private var previewURL: URL?
    @Binding var showInspector: Bool
    @State private var confirmDelete = false
    @State private var isDropTarget = false
    @State private var newName = ""
    @AppStorage("folderViewStyle") private var style: FolderViewStyle = .list

    var body: some View {
        VStack(spacing: 0) {
            // At the top of the drive the window title already names it; the path bar earns its place deeper in.
            if browser.breadcrumbs.count > 1 {
                PathBar(browser: browser)
                Divider()
            }
            folder
            Divider()
            statusBar
        }
        .searchable(text: $browser.filter, placement: .toolbar, prompt: "Filter this folder")
        .toolbar { toolbar }
        .quickLookPreview($previewURL)
        .focusedSceneValue(\.browser, browser)
        .focusedSceneValue(\.quickLook, quickLookAction)
        .task { await browser.reload() }
        .onChange(of: sortOrder) { _, order in browser.sort = FileSort(order.first) }
        .confirmationDialog(deleteTitle, isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.delete(browser.selectedItems, in: browser) }
        } message: {
            Text("The items are deleted permanently. This can’t be undone.")
        }
        .alert("Couldn’t complete that", isPresented: Binding(get: { browser.errorMessage != nil }, set: { if !$0 { browser.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(browser.errorMessage ?? "") }
    }

    // MARK: Folder views

    /// The folder in the chosen view, with copy, paste, delete, Quick Look and drop working the same in each.
    private var folder: some View {
        Group {
            switch style {
            case .list: table
            case .icons:
                IconGrid(browser: browser, draggable: draggable, open: activate) { contextMenu(for: $0) }
                    .focusable()
                    .focusEffectDisabled()
            case .columns:
                ColumnBrowser(browser: browser, draggable: draggable, open: activate) { contextMenu(for: $0, inCurrentFolder: $1) }
                    .focusable()
                    .focusEffectDisabled()
            }
        }
        .background(palette.background.color)
        // On the folder, not the table, so Rename… works in every view.
        .alert("Rename", isPresented: Binding(get: { browser.renaming != nil }, set: { if !$0 { browser.renaming = nil } }),
               presenting: browser.renaming) { item in
            TextField("Name", text: $newName)
            Button("Rename") { Task { await browser.rename(item, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Enter a new name for “\(item.name)”.")
        }
        .onChange(of: browser.renaming) { _, item in if let item { newName = item.name } }
        .onKeyPress(.space) {
            guard let item = browser.selectedItems.first else { return .ignored }
            Task { await preview(item) }
            return .handled
        }
        .onCommand(#selector(NSText.copy(_:))) { model.copy(browser.selectedItems, from: browser) }
        .onCommand(#selector(NSText.paste(_:))) { Task { await model.paste(into: browser) } }
        .onDeleteCommand { if browser.isWritable && !browser.selection.isEmpty { confirmDelete = true } }
        .overlay {
            if browser.isLoading && browser.items.isEmpty {
                ProgressView()
            } else if browser.visibleItems.isEmpty && browser.errorMessage == nil && style != .columns {
                ContentUnavailableView(browser.filter.isEmpty ? "Empty folder" : "No matches",
                                       systemImage: browser.filter.isEmpty ? "folder" : "magnifyingglass",
                                       description: Text(browser.filter.isEmpty && browser.isWritable ? "Drop files here or paste with ⌘V." : ""))
            }
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.accent.color, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(palette.accent.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard browser.isWritable else { return false }
            Task { await model.importURLs(urls.filter(\.isFileURL), into: browser) }
            return true
        } isTargeted: { isDropTarget = $0 && browser.isWritable }
    }

    /// Only macOS-mounted files can be dragged to Finder; in-process NTFS paths mean nothing to other apps.
    private var draggable: Bool { browser.store is LocalFileStore }

    /// Double-click or Open: folders open in place, files in Quick Look.
    private func activate(_ item: FileItem) {
        Task { if !(await browser.open(item)) { await preview(item) } }
    }

    private var table: some View {
        Table(of: FileItem.self, selection: $browser.selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                HStack(spacing: 8) {
                    FileIcon(item: item)
                    Text(item.name).lineLimit(1)
                        .foregroundStyle(item.isHidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))   // white when selected
                }
            }
            .width(min: 220, ideal: 360)
            TableColumn("Date Modified", value: \.sortDate) { item in
                Text(item.modified.map { $0.formatted(Fmt.date) } ?? "—").foregroundStyle(.secondary)
            }
            .width(min: 140, ideal: 170)
            TableColumn("Size", value: \.sortSize) { item in
                Text(item.size.map(Fmt.bytes) ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Kind", value: \.kind) { item in
                Text(item.kind).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 120)
        } rows: {
            // Drag-out lives on the row: a drag gesture inside a cell swallows that cell's double-click.
            let draggable = draggable
            ForEach(browser.visibleItems) { item in
                TableRow(item).itemProvider { draggable ? NSItemProvider(contentsOf: item.url) : nil }
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { ids in
            contextMenu(for: browser.visibleItems.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            guard ids.count == 1, let item = browser.visibleItems.first(where: { ids.contains($0.id) }) else { return }
            activate(item)
        }
    }

    /// `inCurrentFolder` is false for items in another column, where only Open, Copy and Skip apply.
    @ViewBuilder
    private func contextMenu(for items: [FileItem], inCurrentFolder: Bool = true) -> some View {
        if items.count == 1, let item = items.first {
            Button(item.isDirectory ? "Open" : "Quick Look") { activate(item) }
            if inCurrentFolder { Button("Get Info") { showInspector = true } }
            if browser.isWritable { Button("Rename…") { browser.beginRename(item) } }
            Divider()
        }
        if !items.isEmpty {
            Button("Copy") { model.copy(items, from: browser) }
            // Dim, don't hide: on a read-only drive it's there but greyed, so it's clear it exists.
            Button(Self.compressTitle(items)) { model.compress(items, in: browser) }
                .disabled(!browser.isWritable)
        }
        // Only while a copy that includes these items hasn't reached them yet.
        let skippable = items.filter { model.canSkip($0, in: browser) }
        if !skippable.isEmpty {
            Button(skippable.count == 1 ? "Skip in Current Copy" : "Skip \(skippable.count) Items in Current Copy") {
                for item in skippable { model.skip(item, in: browser) }
            }
        }
        if browser.isWritable && inCurrentFolder {
            Button("Paste") { Task { await model.paste(into: browser) } }.disabled(!model.canPaste(into: browser))
            Button("New Folder") { Task { await browser.createFolder() } }
            if !items.isEmpty {
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = true }
            }
        }
    }

    /// "Compress “Name”", or "Compress 3 Items", as Finder words it.
    static func compressTitle(_ items: [FileItem]) -> String {
        switch items.count {
        case 0: "Compress"
        case 1: "Compress “\(items[0].name)”"
        default: "Compress \(items.count) Items"
        }
    }

    private func preview(_ item: FileItem) async {
        guard !item.isDirectory else { return }
        previewURL = await model.previewURL(for: item, in: browser)
    }

    private var deleteTitle: String {
        let count = browser.selection.count
        return count == 1 ? "Delete “\(browser.selectedItems.first?.name ?? "item")”?" : "Delete \(count) items?"
    }

    // MARK: Status bar & toolbar

    /// Like Finder's status bar: counts and the space available, centred, and nothing critical (Apple HIG: people
    /// often move windows so the bottom edge is off screen). Read-only is said in the title and the header.
    private var statusBar: some View {
        Text(StatusLine.text(itemCount: browser.visibleItems.count, selectedCount: browser.selection.count,
                             available: model.usage(for: drive).map { Fmt.bytes($0.free) }))
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
    }

    /// Quick Look for the menu bar (⌘Y), when a file is selected. Equal while the file is the same, so the menu
    /// isn't rebuilt (and this view redrawn) on every update.
    private var quickLookAction: QuickLookAction? {
        guard let item = browser.selectedItems.first, !item.isDirectory else { return nil }
        return QuickLookAction(item: item) { Task { await preview(item) } }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { Task { await browser.goBack() } } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!browser.canGoBack)
            Button { Task { await browser.goForward() } } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!browser.canGoForward)
            Button { Task { await browser.goUp() } } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                .help("Go up to the enclosing folder (⌘↑)")
                .disabled(!browser.canGoUp)
        }
        ToolbarItem {
            Picker("View", selection: $style) {
                ForEach(FolderViewStyle.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Show items as icons, in a list, or in columns")
        }
        ToolbarItemGroup {
            Button { Task { await browser.createFolder() } } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                .disabled(!browser.isWritable)
            Button { model.copy(browser.selectedItems, from: browser) } label: { Label("Copy", systemImage: "doc.on.doc") }
                .disabled(browser.selection.isEmpty)
            Button { Task { await model.paste(into: browser) } } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                .disabled(!model.canPaste(into: browser))
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                .disabled(browser.selection.isEmpty || !browser.isWritable)
        }
        ToolbarItemGroup {
            Button { if let item = browser.selectedItems.first { Task { await preview(item) } } } label: { Label("Quick Look", systemImage: "eye") }
                .disabled(browser.selectedItems.first?.isDirectory != false)
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "info.circle") }
                .help(showInspector ? "Hide Inspector" : "Show Inspector")
        }
    }
}

private struct PathBar: View {
    @Environment(\.palette) private var palette
    let browser: BrowserModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(browser.breadcrumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.secondary) }
                    Button(crumb.name) { Task { await browser.navigate(to: crumb.url.path) } }
                        .buttonStyle(.borderless)
                        .foregroundStyle(index == browser.breadcrumbs.count - 1 ? palette.text.color : palette.secondaryText.color)
                        .fontWeight(index == browser.breadcrumbs.count - 1 ? .semibold : .regular)
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
    }
}

extension FileItem {
    var sortSize: Int64 { size ?? -1 }
    var sortDate: Date { modified ?? .distantPast }
}

extension FileSort {
    init(_ comparator: KeyPathComparator<FileItem>?) {
        let ascending = comparator?.order != .reverse
        switch comparator?.keyPath {
        case \FileItem.sortSize: self.init(key: .size, ascending: ascending)
        case \FileItem.sortDate: self.init(key: .modified, ascending: ascending)
        default: self.init(key: .name, ascending: ascending)
        }
    }
}
