import Foundation

public enum ConflictPolicy: Sendable { case keepBoth, replace, skip }

public enum TransferError: Error, Equatable, LocalizedError {
    case destinationInsideSource
    case destinationReadOnly
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .destinationInsideSource: "A folder can’t be copied into itself."
        case .destinationReadOnly: "The destination is read-only. Enable writing on the drive first."
        case .cancelled: "The copy was cancelled."
        }
    }
}

public struct TransferStep: Equatable, Sendable {
    public var sourcePath: String
    public var destinationPath: String
    public var isDirectory: Bool
    public var size: Int64
    public var modified: Date?
    /// Where the item sits within the copy, e.g. "Movies/2015/clip.mkv" (for display).
    public var relativePath = ""
}

public struct TransferPlan: Equatable, Sendable {
    /// Folders appear before their contents.
    public var steps: [TransferStep] = []
    /// Items deliberately not copied (symlinks, Finder/AppleDouble litter, skipped conflicts).
    public var skipped: [String] = []
    public var totalBytes: Int64 { steps.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) } }
    public var fileCount: Int { steps.filter { !$0.isDirectory }.count }
}

public enum TransferPlanner {
    private static let junk: Set<String> = [".DS_Store", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems"]

    /// Builds the whole plan up front. Copies use `walk` instead, so writing starts while scanning continues.
    public static func plan(sources: [String], from source: FileStore, into directory: String, on destination: FileStore,
                            policy: ConflictPolicy, isCancelled: () -> Bool = { false },
                            skip: (String) -> Bool = { _ in false }) throws -> TransferPlan {
        var steps: [TransferStep] = [], skipped: [String] = []
        try walk(sources: sources, from: source, into: directory, on: destination, policy: policy, isCancelled: isCancelled,
                 skip: skip, skipped: { skipped.append($0) }, emit: { steps.append($0) })
        return TransferPlan(steps: steps, skipped: skipped)
    }

    /// Emits every step as it is found: folders before their contents. Every source is checked (exists, not
    /// copied into itself, name clash resolved) before the first step is emitted. `isCancelled` is checked
    /// before each folder is listed, so a long scan stops promptly. `skip` is asked once for each item, just before
    /// it's emitted; returning true leaves it, and everything inside it, out (a skipped folder isn't even listed).
    public static func walk(sources: [String], from source: FileStore, into directory: String, on destination: FileStore,
                            policy: ConflictPolicy, isCancelled: () -> Bool = { false }, skip: (String) -> Bool = { _ in false },
                            skipped: (String) -> Void = { _ in }, resolved: ([FileItem]) -> Void = { _ in },
                            emit: (TransferStep) throws -> Void) throws {
        var taken = Set(try destination.list(directory, showHidden: true).map(\.name))
        var roots: [(item: FileItem, target: String, relative: String)] = []
        for path in sources {
            if source.id == destination.id, Breadcrumbs.isInside(URL(fileURLWithPath: directory), root: URL(fileURLWithPath: path)) {
                throw TransferError.destinationInsideSource
            }
            let item = try source.item(at: path)
            if isJunk(item) { skipped(path); continue }

            let conflict = taken.contains { $0.lowercased() == item.name.lowercased() }
            let name: String
            switch (conflict, policy) {
            case (true, .skip): skipped(path); continue
            case (true, .keepBoth): name = UniqueName.make(item.name, taken: taken)
            default: name = item.name
            }
            taken.insert(name)
            roots.append((item, destination.join(directory, name), name))
        }
        resolved(roots.map(\.item))
        for root in roots where !skip(root.item.path) {
            try walk(root.item, source: source, to: root.target, relative: root.relative, destination: destination,
                     isCancelled: isCancelled, skip: skip, skipped: skipped, emit: emit)
        }
    }

    private static func walk(_ item: FileItem, source: FileStore, to target: String, relative: String, destination: FileStore,
                             isCancelled: () -> Bool, skip: (String) -> Bool, skipped: (String) -> Void,
                             emit: (TransferStep) throws -> Void) throws {
        if item.isDirectory {
            if isCancelled() { throw TransferError.cancelled }
            try emit(TransferStep(sourcePath: item.path, destinationPath: target, isDirectory: true, size: 0,
                                  modified: item.modified, relativePath: relative))
            let children = try source.list(item.path, showHidden: true)
            for child in children where !isJunk(child) && !child.isDirectory && !skip(child.path) {
                try emit(fileStep(child, to: destination.join(target, child.name), relative: relative + "/" + child.name))
            }
            for child in children where !isJunk(child) && child.isDirectory && !skip(child.path) {
                try walk(child, source: source, to: destination.join(target, child.name), relative: relative + "/" + child.name,
                         destination: destination,
                         isCancelled: isCancelled, skip: skip, skipped: skipped, emit: emit)
            }
            children.filter(isJunk).forEach { skipped($0.path) }
        } else {
            try emit(fileStep(item, to: target, relative: relative))
        }
    }

    /// Adds up what copying `roots` will write, much faster than the copy can walk it (it only lists folders),
    /// so the copy can show a total and a time estimate early. Reports to `progress` as it goes and remembers
    /// each folder's total, so skipping a folder later takes it off. Skipped folders aren't listed; files are
    /// always counted (a skipped file's size is taken off when it's skipped). Stops quietly, without claiming a
    /// total, if `shouldStop` turns true or a folder can't be listed.
    static func count(_ roots: [FileItem], in store: FileStore, progress: TransferProgress, shouldStop: () -> Bool) {
        func count(_ item: FileItem) throws -> Totals {
            guard item.isDirectory else {
                progress.counted(files: 1, bytes: item.size ?? 0)
                return Totals(files: 1, bytes: item.size ?? 0)
            }
            if shouldStop() { throw ProducerStop() }
            guard !progress.isSkipped(item.path) else { return Totals() }
            let children = try store.list(item.path, showHidden: true).filter { !isJunk($0) }
            var total = Totals()
            for file in children where !file.isDirectory { total.add(1, file.size ?? 0) }
            progress.counted(files: total.files, bytes: total.bytes)
            for folder in children where folder.isDirectory {
                let inside = try count(folder)
                total.add(inside.files, inside.bytes)
            }
            progress.countedFolder(item.path, files: total.files, bytes: total.bytes)
            return total
        }
        do {
            for root in roots where !isJunk(root) { _ = try count(root) }
            progress.finishCounting()
        } catch {}
    }

    private struct ProducerStop: Error {}

    private static func fileStep(_ item: FileItem, to target: String, relative: String) -> TransferStep {
        TransferStep(sourcePath: item.path, destinationPath: target, isDirectory: false, size: item.size ?? 0,
                     modified: item.modified, relativePath: relative)
    }

    private static func isJunk(_ item: FileItem) -> Bool {
        item.isSymlink || junk.contains(item.name) || item.name.hasPrefix("._")
    }
}
