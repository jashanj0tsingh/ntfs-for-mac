import Foundation

public enum UniqueName {
    /// Finder-style "name 2.ext". Comparison is case-insensitive because NTFS and APFS (default) are.
    public static func make(_ name: String, taken: Set<String>) -> String {
        let lowered = Set(taken.map { $0.lowercased() })
        guard lowered.contains(name.lowercased()) else { return name }

        let ns = name as NSString
        let hasExtension = !ns.pathExtension.isEmpty && !ns.deletingPathExtension.isEmpty
        var stem = hasExtension ? ns.deletingPathExtension : name
        let ext = hasExtension ? "." + ns.pathExtension : ""
        var counter = 2
        if let match = stem.wholeMatch(of: /(.*) (\d+)/), let n = Int(match.2) {
            stem = String(match.1); counter = n + 1
        }
        while lowered.contains("\(stem) \(counter)\(ext)".lowercased()) { counter += 1 }
        return "\(stem) \(counter)\(ext)"
    }
}
