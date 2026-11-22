import SwiftUI
import NTFSCore

/// How a folder is shown, as in Finder.
enum FolderViewStyle: String, CaseIterable, Identifiable {
    case icons, list, columns

    var id: String { rawValue }
    var title: String {
        switch self {
        case .icons: "Icons"
        case .list: "List"
        case .columns: "Columns"
        }
    }
    var symbol: String {
        switch self {
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        }
    }
    var shortcut: KeyEquivalent {
        switch self {
        case .icons: "1"
        case .list: "2"
        case .columns: "3"
        }
    }
}

/// What a click in the icon or column view does, read from the current mouse event.
@MainActor
enum Click {
    static var isDouble: Bool { (NSApp.currentEvent?.clickCount ?? 1) >= 2 }
    static var toggles: Bool { NSEvent.modifierFlags.contains(.command) }
    static var extends: Bool { NSEvent.modifierFlags.contains(.shift) }
}

/// Lets a file be dragged out to Finder. Only macOS-mounted files: in-process NTFS paths mean nothing to other apps.
private struct DragOut: ViewModifier {
    let item: FileItem
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        } else {
            content
        }
    }
}

/// Large icons in a grid. Click selects (⌘ toggles, ⇧ extends), double-click opens.
struct IconGrid<Menu: View>: View {
    let browser: BrowserModel
    let draggable: Bool
    let open: (FileItem) -> Void
    @ViewBuilder let menu: ([FileItem]) -> Menu

    private static var cellMinimum: CGFloat { 104 }
    private static var cellSpacing: CGFloat { 6 }
    private static var padding: CGFloat { 16 }

    var body: some View {
        GeometryReader { geo in
            // How many icons fit a row, as the adaptive grid lays them out: what ↑ and ↓ move by.
            let columns = max(1, Int((geo.size.width - 2 * Self.padding + Self.cellSpacing) / (Self.cellMinimum + Self.cellSpacing)))
            ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cellMinimum, maximum: 128), spacing: Self.cellSpacing, alignment: .top)], spacing: 10) {
                    ForEach(browser.visibleItems) { item in
                        IconCell(item: item, isSelected: browser.selection.contains(item.id))
                            .id(item.id)
                            .onTapGesture { click(item) }
                            .contextMenu { menu(browser.selection.contains(item.id) ? browser.selectedItems : [item]) }
                            .modifier(DragOut(item: item, enabled: draggable))
                    }
                }
                .padding(Self.padding)
                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { browser.selection = [] }        // a click on empty space clears the selection
                .contextMenu { menu([]) }                       // and a right-click there is the folder's own menu
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in browser.moveSelection(SelectionMove(direction), columns: columns) }
            .onChange(of: browser.selection) { _, selection in
                if selection.count == 1, let id = selection.first { proxy.scrollTo(id) }   // keep it in view
            }
            }
        }
    }

    private func click(_ item: FileItem) {
        if Click.isDouble { open(item); return }
        browser.click(item, toggling: Click.toggles, extending: Click.extends)
    }
}

private struct IconCell: View {
    let item: FileItem
    let isSelected: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 5) {
            FileIcon(item: item, size: 56)
                .padding(5)
                .background(isSelected ? palette.selection.color : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(item.name)
                .font(.callout)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .foregroundStyle(isSelected ? Color.white : item.isHidden ? palette.secondaryText.color : palette.text.color)
                .background(isSelected ? palette.accent.color : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .help(item.name)
    }
}

/// Finder-style columns: one per folder from the root down to the current one, plus the selected folder's
/// contents. Clicking in any column moves there.
struct ColumnBrowser<Menu: View>: View {
    let browser: BrowserModel
    let draggable: Bool
    let open: (FileItem) -> Void
    @ViewBuilder let menu: (_ items: [FileItem], _ inCurrentFolder: Bool) -> Menu

    var body: some View {
        let paths = browser.columnPaths
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(paths.enumerated()), id: \.element) { index, path in
                        FolderColumn(browser: browser, path: path,
                                     highlighted: index + 1 < paths.count ? [paths[index + 1]] : browser.selection,
                                     draggable: draggable, open: open, menu: menu)
                            .frame(width: 250)
                            .id(path)
                        Divider()
                    }
                }
            }
            .onChange(of: paths) { _, paths in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(paths.last, anchor: .trailing) }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in Task { await browser.moveInColumns(SelectionMove(direction)) } }
    }
}

extension SelectionMove {
    init(_ direction: MoveCommandDirection) {
        switch direction {
        case .left: self = .left
        case .right: self = .right
        case .up: self = .up
        default: self = .down
        }
    }
}

private struct FolderColumn<Menu: View>: View {
    let browser: BrowserModel
    let path: String
    let highlighted: Set<String>
    let draggable: Bool
    let open: (FileItem) -> Void
    @ViewBuilder let menu: ([FileItem], Bool) -> Menu
    @State private var items: [FileItem] = []
    @Environment(\.palette) private var palette

    private var isCurrent: Bool { path == browser.currentPath }

    var body: some View {
        let shown = isCurrent ? browser.visibleItems : items
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(shown) { item in
                    row(item, isSelected: highlighted.contains(item.id))
                        .onTapGesture { Task { await click(item) } }
                        .contextMenu {
                            menu(isCurrent && browser.selection.contains(item.id) ? browser.selectedItems : [item], isCurrent)
                        }
                        .modifier(DragOut(item: item, enabled: draggable))
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .contentShape(Rectangle())
        .contextMenu { menu([], isCurrent) }        // empty space: New Folder, Paste (current column only)
        .overlay {
            if shown.isEmpty && !isCurrent { Text("Empty").font(.callout).foregroundStyle(.secondary) }
        }
        .task(id: "\(path)#\(browser.revision)#\(browser.sort.hashValue)") {
            if !isCurrent { items = await browser.listing(of: path) }
        }
    }

    private func row(_ item: FileItem, isSelected: Bool) -> some View {
        HStack(spacing: 7) {
            FileIcon(item: item, size: 16)
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if item.isDirectory {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : palette.secondaryText.color)
            }
        }
        .font(.callout)
        .foregroundStyle(isSelected ? Color.white : item.isHidden ? palette.secondaryText.color : palette.text.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isSelected ? palette.accent.color : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
    }

    private func click(_ item: FileItem) async {
        let double = Click.isDouble, toggles = Click.toggles, extends = Click.extends
        if !isCurrent {
            await browser.choose(item, in: path)
        } else if !double {
            browser.click(item, toggling: toggles, extending: extends)
        }
        if double { open(item) }
    }
}
