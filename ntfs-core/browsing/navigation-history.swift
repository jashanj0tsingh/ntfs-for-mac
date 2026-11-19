import Foundation

/// Browser-style back/forward stack.
public struct NavigationHistory: Sendable {
    public private(set) var current: URL
    private var back: [URL] = []
    private var forward: [URL] = []

    public init(start: URL) { current = start }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    public mutating func visit(_ url: URL) {
        guard url != current else { return }
        back.append(current)
        forward.removeAll()
        current = url
    }

    /// A folder was renamed: every visited place in it follows the new name.
    public mutating func moved(_ old: URL, to new: URL) {
        let follow = { Breadcrumbs.moved($0, from: old, to: new) }
        current = follow(current); back = back.map(follow); forward = forward.map(follow)
    }

    public mutating func goBack() -> URL? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        current = previous
        return previous
    }

    public mutating func goForward() -> URL? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        current = next
        return next
    }
}
