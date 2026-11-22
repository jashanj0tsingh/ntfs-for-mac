/// One line of a folder view's right-click menu.
public enum MenuEntry: Equatable, Sendable {
    case open, getInfo, rename, copy, compress, skip, newFolder, paste, delete, divider
}

/// What a right-click offers, as in Finder: on items, what to do with them; on the folder's empty space, what to
/// make in it. Which entries are greyed out (read-only drive, nothing to paste) is the view's call.
public enum FolderMenu {
    /// `itemCount` 0 means a click on empty space. `inCurrentFolder` is false for another column, where the
    /// current folder's actions would land somewhere unexpected.
    public static func entries(itemCount: Int, inCurrentFolder: Bool, isWritable: Bool, canSkip: Bool) -> [MenuEntry] {
        if itemCount == 0 { return inCurrentFolder ? [.newFolder, .paste] : [] }
        var entries: [MenuEntry] = []
        if itemCount == 1 {
            entries.append(.open)
            if inCurrentFolder { entries.append(.getInfo) }
            if isWritable { entries.append(.rename) }
            entries.append(.divider)
        }
        entries += [.copy, .compress]
        if canSkip { entries.append(.skip) }
        if isWritable && inCurrentFolder { entries += [.divider, .delete] }
        return entries
    }
}
