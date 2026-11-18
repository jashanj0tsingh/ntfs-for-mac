import Foundation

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

    public var breadcrumbs: [Breadcrumb] {
        Breadcrumbs.trail(root: URL(fileURLWithPath: rootPath), rootName: rootName, current: history.current)
    }

    public var visibleItems: [FileItem] {
        let filtered = filter.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        return filtered.sorted(by: sort)
    }

    public var selectedItems: [FileItem] { items.filter { selection.contains($0.id) } }

    // MARK: Loading & navigation

    public func reload() async {
        isLoading = true
        defer { isLoading = false }
        let (store, path, hidden) = (store, currentPath, showHidden)
        do {
            items = try await Task.detached(priority: .userInitiated) { try store.list(path, showHidden: hidden) }.value
            errorMessage = nil
            selection.formIntersection(items.map(\.id))
        } catch {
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
