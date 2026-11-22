import Foundation

/// The line at the bottom of a folder, worded like Finder's: "12 items, 1.2 TB available" or
/// "3 of 12 selected, 1.2 TB available". `available` is the drive's free space, already formatted.
public enum StatusLine {
    public static func text(itemCount: Int, selectedCount: Int, available: String?) -> String {
        let count = selectedCount > 0 ? "\(selectedCount) of \(itemCount) selected"
                                      : "\(itemCount) item\(itemCount == 1 ? "" : "s")"
        guard let available else { return count }
        return "\(count), \(available) available"
    }
}
