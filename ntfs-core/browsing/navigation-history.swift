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
