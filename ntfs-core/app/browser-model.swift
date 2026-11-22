import Foundation

/// An arrow key, for moving the selection.
public enum SelectionMove: Sendable { case left, right, up, down }

/// One folder view over any FileStore: listing, navigation, selection, folder ops.
@MainActor
@Observable
public final class BrowserModel {
    public let store: FileStore
    public let rootPath: String
    public let rootName: String

    public private(set) var items: [FileItem] = []
    public private(set) var isLoading = false
    public var errorMessage: String?
    public var selection: Set<String> = []
    public var sort = FileSort()
    public var filter = ""
    public var showHidden = false
    /// Goes up every time the folder is reloaded, so views showing other folders (columns) reload too.
    public private(set) var revision = 0
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var anchor: String?
    @ObservationIgnored private var listings: [String: [FileItem]] = [:]
    private var history: NavigationHistory

    public init(store: FileStore, rootPath: String, rootName: String) {
        self.store = store; self.rootPath = rootPath; self.rootName = rootName
        history = NavigationHistory(start: URL(fileURLWithPath: rootPath))
    }

    public var currentPath: String { history.current.path }
    public var isWritable: Bool { store.isWritable }
    public var canGoUp: Bool { currentPath != URL(fileURLWithPath: rootPath).path }
    public var canGoBack: Bool { history.canGoBack }
    public var canGoForward: Bool { history.canGoForward }

    /// The window title, like Finder's: the folder you're in. Empty at the top of the drive, which the header names.
    public var locationTitle: String { breadcrumbs.count > 1 ? breadcrumbs.last!.name : "" }

    /// Under the title: the path to that folder, "Drive › Photos".
    public var locationSubtitle: String {
        breadcrumbs.count > 1 ? breadcrumbs.dropLast().map(\.name).joined(separator: " › ") : ""
    }

    /// The folders above this one, nearest first, for the title's menu.
    public var enclosingFolders: [Breadcrumb] { Array(breadcrumbs.dropLast().reversed()) }

    public var breadcrumbs: [Breadcrumb] {
        Breadcrumbs.trail(root: URL(fileURLWithPath: rootPath), rootName: rootName, current: history.current)
    }

    public var visibleItems: [FileItem] {
        let filtered = filter.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        return filtered.sorted(by: sort)
    }

    public var selectedItems: [FileItem] { items.filter { selection.contains($0.id) } }

    // MARK: Loading & navigation

    /// Lists the current folder. Only the latest request applies its result: a slow listing of a
    /// folder the user has already left must never replace what's on screen.
    public func reload() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        let (store, path, hidden) = (store, currentPath, showHidden)
        let result = await Task.detached(priority: .userInitiated) { Result { try store.list(path, showHidden: hidden) } }.value
        guard generation == loadGeneration else { return }
        isLoading = false
        switch result {
        case .success(let listed):
            items = listed
            listings = [:]
            revision += 1
            errorMessage = nil
            selection.formIntersection(items.map(\.id))
        case .failure(let error):
            items = []
            errorMessage = error.localizedDescription
        }
    }

    /// Opens a folder (returns true). Files are left to the caller (preview / open).
    @discardableResult
    public func open(_ item: FileItem) async -> Bool {
        guard item.isDirectory else { return false }
        await navigate(to: item.path)
        return true
    }

    public func navigate(to path: String) async {
        let url = URL(fileURLWithPath: path)
        guard Breadcrumbs.isInside(url, root: URL(fileURLWithPath: rootPath)) else { return }
        history.visit(url)
        selection = []
        await reload()
    }

    public func goUp() async {
        guard canGoUp else { return }
        await navigate(to: (currentPath as NSString).deletingLastPathComponent)
    }

    public func goBack() async {
        guard history.goBack() != nil else { return }
        await reload()
    }

    public func goForward() async {
        guard history.goForward() != nil else { return }
        await reload()
    }

    // MARK: Clicking (icon and column views)

    /// A click on `item`: selects just it, or with ⌘ (`toggling`) adds or removes it, or with ⇧ (`extending`)
    /// selects the run from the last click to it.
    public func click(_ item: FileItem, toggling: Bool = false, extending: Bool = false) {
        let order = visibleItems.map(\.id)
        if extending, let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: item.id) {
            selection = Set(order[min(from, to)...max(from, to)])
            return
        }
        if toggling {
            if selection.remove(item.id) == nil { selection.insert(item.id) }
        } else {
            selection = [item.id]
        }
        anchor = item.id
    }

    /// Arrow keys in the icon grid (`columns` items per row), as in Finder: one item left or right, a row up or
    /// down. With nothing selected, the first item. Down from a row above a short last row lands on the last item.
    public func moveSelection(_ move: SelectionMove, columns: Int) {
        let order = visibleItems.map(\.id)
        guard !order.isEmpty else { return }
        let current = anchor.flatMap { order.firstIndex(of: $0) }
            ?? order.firstIndex { selection.contains($0) }
        guard let i = current else { select(order[0]); return }
        let n = max(columns, 1), last = order.count - 1
        let target: Int
        switch move {
        case .left: target = max(i - 1, 0)
        case .right: target = min(i + 1, last)
        case .up: target = i - n >= 0 ? i - n : i
        case .down: target = i + n <= last ? i + n : (i / n < last / n ? last : i)
        }
        select(order[target])
    }

    /// Arrow keys in the column view: up and down within the folder; right into the selected folder, selecting its
    /// first item; left back out to the enclosing folder, with the one you were in selected.
    public func moveInColumns(_ move: SelectionMove) async {
        switch move {
        case .up, .down:
            moveSelection(move, columns: 1)
        case .right:
            guard selection.count == 1, let folder = selectedItems.first, folder.isDirectory else { return }
            await navigate(to: folder.path)
            if let first = visibleItems.first { select(first.id) }
        case .left:
            guard canGoUp else { return }
            let from = currentPath
            await goUp()
            if let item = visibleItems.first(where: { $0.path == from }) { select(item.id) }
        }
    }

    private func select(_ id: String) {
        selection = [id]
        anchor = id
    }

    /// Folders shown as columns: from the root down to the current folder, plus the selected folder's contents
    /// when exactly one folder is selected.
    public var columnPaths: [String] {
        var paths = breadcrumbs.map(\.url.path)
        if selection.count == 1, let selected = selectedItems.first, selected.isDirectory { paths.append(selected.path) }
        return paths
    }

    /// Something new landed in `folders` (a running copy): re-list the ones on screen and nothing else, since
    /// listing a big folder holds the drive lock the copy is writing under.
    public func refresh(changed folders: Set<String>) async {
        let changed = Set(folders.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        if changed.contains(URL(fileURLWithPath: currentPath).standardizedFileURL.path) { await reload(); return }
        let stale = listings.keys.filter { changed.contains(URL(fileURLWithPath: $0).standardizedFileURL.path) }
        guard !stale.isEmpty else { return }
        for path in stale { listings[path] = nil }
        revision += 1
    }

    /// Another folder's contents, listed and sorted like the current one (kept until the next reload).
    public func listing(of path: String) async -> [FileItem] {
        if path == currentPath { return visibleItems }
        if let cached = listings[path] { return cached.sorted(by: sort) }
        let (store, hidden) = (store, showHidden)
        let listed = (try? await Task.detached(priority: .userInitiated) { try store.list(path, showHidden: hidden) }.value) ?? []
        listings[path] = listed
        return listed.sorted(by: sort)
    }

    /// A click on `item` in the column showing `folder`: that folder becomes the current one, with `item` selected.
    public func choose(_ item: FileItem, in folder: String) async {
        if folder != currentPath { await navigate(to: folder) }
        click(item)
    }

    // MARK: Folder operations

    /// Creates "untitled folder" (or "… 2"), selects it, returns its path.
    @discardableResult
    public func createFolder() async -> String? {
        guard isWritable else { errorMessage = TransferError.destinationReadOnly.localizedDescription; return nil }
        let name = UniqueName.make("untitled folder", taken: Set(items.map(\.name)))
        let path = store.join(currentPath, name)
        let store = store
        do {
            try await Task.detached { try store.createDirectory(path) }.value
            await reload()
            selection = [path]
            return path
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Says why an item can't be renamed right now (a running copy still needs it), or nil if it can.
    @ObservationIgnored public var renameBlocker: ((String) -> String?)?

    /// The item the Rename sheet is open for.
    public var renaming: FileItem?

    public var canRename: Bool { isWritable && selectedItems.count == 1 }

    /// Compress makes "Name.zip" beside one item, or "Archive.zip" beside several.
    public var canCompress: Bool { isWritable && !selectedItems.isEmpty }

    /// Opens the Rename sheet for `item` (a right-clicked one), or else the one selected item.
    public func beginRename(_ item: FileItem? = nil) {
        guard isWritable, let target = item ?? (canRename ? selectedItems.first : nil) else { return }
        renaming = target
    }

    /// Gives `item` a new name. Returns true once it has it (or already had it).
    @discardableResult
    public func rename(_ item: FileItem, to typed: String) async -> Bool {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == item.name { return true }
        guard !name.isEmpty else { errorMessage = "Please enter a name."; return false }
        guard isWritable else { errorMessage = TransferError.destinationReadOnly.localizedDescription; return false }
        if let reason = renameBlocker?(item.path) { errorMessage = reason; return false }
        let store = store
        let path = item.path
        do {
            try await Task.detached { try store.rename(path, to: name) }.value
        } catch {
            errorMessage = Self.renameMessage(for: error, name: name)
            return false
        }
        let folder = (path as NSString).deletingLastPathComponent
        let old = URL(fileURLWithPath: path), new = URL(fileURLWithPath: store.join(folder, name))
        let wasInIt = Breadcrumbs.isInside(history.current, root: old)
        history.moved(old, to: new)                     // the folder you're in, or one above it, keeps its new name
        selection = Set(selection.map { Breadcrumbs.moved(URL(fileURLWithPath: $0), from: old, to: new).path })
        if wasInIt {
            listings.removeAll()
            await reload()
        } else {
            await refresh(changed: [folder])
        }
        return true
    }

    private static func renameMessage(for error: Error, name: String) -> String {
        let code = (error as? NTFSError)?.code ?? (error as? POSIXError).map { $0.code.rawValue }
        switch code {
        case EEXIST: return "The name “\(name)” is already taken. Please choose a different name."
        case EINVAL where name.hasSuffix("."): return "Names on Windows drives can’t end with a dot."
        case EINVAL, EILSEQ: return "“\(name)” can’t be used as a name here. Avoid characters like : * ? \" < > | \\."
        case ENAMETOOLONG: return "That name is too long."
        default: return error.localizedDescription
        }
    }

    public func deleteSelection() async {
        let paths = Array(selection)
        let store = store
        do {
            try await Task.detached { for path in paths { try store.remove(path) } }.value
        } catch {
            errorMessage = error.localizedDescription
        }
        selection = []
        await reload()
    }
}
