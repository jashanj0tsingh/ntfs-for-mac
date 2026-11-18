#if DEBUG
import AppKit

/// Debug builds only: `NTFS_SNAPSHOT=/path/out.png` renders the main window to a PNG a few seconds after
/// launch (no Screen Recording permission needed — the app draws its own window), then quits. `NTFS_THEME` picks a theme, `NTFS_SELECT` a drive id.
enum DebugSnapshot {
    @MainActor static func scheduleIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["NTFS_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
               let view = window.contentView?.superview ?? window.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                // Note: the macOS 26 glass sidebar is composited by the window server and isn't captured.
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            // A demo copy (`NTFS_TRANSFER`) never finishes, so the normal quit would wait for it forever.
            if ProcessInfo.processInfo.environment["NTFS_TRANSFER"] != nil { exit(0) }
            NSApp.terminate(nil)
        }
    }
}
#endif
