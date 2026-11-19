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

    /// Where `url` ends up once the folder `old` (or `url` itself) is renamed to `new`; unchanged if it's elsewhere.
    public static func moved(_ url: URL, from old: URL, to new: URL) -> URL {
        guard isInside(url, root: old) else { return url }
        let extra = url.standardizedFileURL.pathComponents.dropFirst(old.standardizedFileURL.pathComponents.count)
        return extra.reduce(new) { $0.appendingPathComponent($1) }
    }

    public static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.pathComponents
        let rootPath = root.standardizedFileURL.pathComponents
        return path.count >= rootPath.count && Array(path.prefix(rootPath.count)) == rootPath
    }
}
