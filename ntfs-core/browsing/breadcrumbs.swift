import Foundation

public struct Breadcrumb: Hashable, Sendable {
    public var name: String
    public var url: URL
}

public enum Breadcrumbs {
    /// Path segments from the drive root down to `current`.
    public static func trail(root: URL, rootName: String, current: URL) -> [Breadcrumb] {
        let rootCrumb = Breadcrumb(name: rootName, url: root)
        guard isInside(current, root: root) else { return [rootCrumb] }
        let extra = current.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count)
        var url = root
        return [rootCrumb] + extra.map { component in
            url = url.appendingPathComponent(component)
            return Breadcrumb(name: component, url: url)
        }
    }

    public static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.pathComponents
        let rootPath = root.standardizedFileURL.pathComponents
        return path.count >= rootPath.count && Array(path.prefix(rootPath.count)) == rootPath
    }
}
