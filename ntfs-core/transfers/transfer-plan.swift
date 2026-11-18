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

    /// `isCancelled` is checked before each folder is listed, so a long scan stops promptly.
    public static func plan(sources: [String], from source: FileStore, into directory: String, on destination: FileStore,
                            policy: ConflictPolicy, isCancelled: () -> Bool = { false }) throws -> TransferPlan {
        var plan = TransferPlan()
        var taken = Set(try destination.list(directory, showHidden: true).map(\.name))

        for path in sources {
            if source.id == destination.id, Breadcrumbs.isInside(URL(fileURLWithPath: directory), root: URL(fileURLWithPath: path)) {
                throw TransferError.destinationInsideSource
            }
            let item = try source.item(at: path)
            if isJunk(item) { plan.skipped.append(path); continue }

            let conflict = taken.contains { $0.lowercased() == item.name.lowercased() }
            let name: String
            switch (conflict, policy) {
            case (true, .skip): plan.skipped.append(path); continue
            case (true, .keepBoth): name = UniqueName.make(item.name, taken: taken)
            default: name = item.name
            }
            taken.insert(name)
            try walk(item, source: source, to: destination.join(directory, name), destination: destination,
                     isCancelled: isCancelled, into: &plan)
        }
        return plan
    }

    private static func walk(_ item: FileItem, source: FileStore, to target: String, destination: FileStore,
                             isCancelled: () -> Bool, into plan: inout TransferPlan) throws {
        if item.isDirectory {
            if isCancelled() { throw TransferError.cancelled }
            plan.steps.append(TransferStep(sourcePath: item.path, destinationPath: target, isDirectory: true, size: 0, modified: item.modified))
            let children = try source.list(item.path, showHidden: true)
            for child in children where !isJunk(child) && !child.isDirectory {
                plan.steps.append(fileStep(child, to: destination.join(target, child.name)))
            }
            for child in children where !isJunk(child) && child.isDirectory {
                try walk(child, source: source, to: destination.join(target, child.name), destination: destination,
                         isCancelled: isCancelled, into: &plan)
            }
            plan.skipped += children.filter(isJunk).map(\.path)
        } else {
            plan.steps.append(fileStep(item, to: target))
        }
    }

    private static func fileStep(_ item: FileItem, to target: String) -> TransferStep {
        TransferStep(sourcePath: item.path, destinationPath: target, isDirectory: false, size: item.size ?? 0, modified: item.modified)
    }

    private static func isJunk(_ item: FileItem) -> Bool {
        item.isSymlink || junk.contains(item.name) || item.name.hasPrefix("._")
    }
}
