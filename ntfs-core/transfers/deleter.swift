import Foundation

/// Deletes files and folders the way a copy runs, so a big delete shows progress: everything is counted first,
/// then files go one by one (each reported to `progress`), and folders last, deepest first. Cancelling stops
/// between files; what's deleted by then stays deleted. Symlinks are deleted, never followed.
public enum Deleter {
    public static func run(paths: [String], in store: FileStore, progress: TransferProgress) throws {
        do {
            if progress.isCancelled { throw TransferError.cancelled }
            guard store.isWritable else { throw TransferError.destinationReadOnly }
            progress.beginScanning()
            var files: [FileItem] = []
            var folders: [FileItem] = []                    // parents before children; deleted in reverse
            func walk(_ item: FileItem) throws {
                if progress.isCancelled { throw TransferError.cancelled }
                guard item.isDirectory && !item.isSymlink else { files.append(item); return }
                folders.append(item)
                for child in try store.list(item.path, showHidden: true) { try walk(child) }
            }
            for path in paths { try walk(try store.item(at: path)) }
            progress.begin(totalBytes: files.reduce(0) { $0 + ($1.size ?? 0) }, totalFiles: files.count)

            for file in files {
                if progress.isCancelled { throw TransferError.cancelled }
                progress.startFile(file.name)
                try store.remove(file.path)
                progress.advance(bytes: file.size ?? 0)
                progress.finishFile()
                progress.added(to: (file.path as NSString).deletingLastPathComponent)
            }
            for folder in folders.reversed() {
                if progress.isCancelled { throw TransferError.cancelled }
                try store.remove(folder.path)
                progress.added(to: (folder.path as NSString).deletingLastPathComponent)
            }
            progress.end(.finished)
        } catch {
            progress.end(error as? TransferError == .cancelled ? .cancelled : .failed(error.localizedDescription))
            throw error
        }
    }
}
