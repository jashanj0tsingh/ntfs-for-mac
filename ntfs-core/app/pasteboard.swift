import AppKit

/// The system clipboard, as far as files are concerned (Finder interop for ⌘C / ⌘V).
@MainActor
public protocol PasteboardClient: AnyObject {
    var changeCount: Int { get }
    func writeFileURLs(_ urls: [URL])
    func readFileURLs() -> [URL]
    func clear()
}

@MainActor
public final class SystemPasteboard: PasteboardClient {
    private let board: NSPasteboard

    public init(_ board: NSPasteboard = .general) { self.board = board }

    public var changeCount: Int { board.changeCount }

    public func writeFileURLs(_ urls: [URL]) {
        board.clearContents()
        board.writeObjects(urls as [NSURL])
    }

    public func readFileURLs() -> [URL] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    public func clear() { board.clearContents() }
}
