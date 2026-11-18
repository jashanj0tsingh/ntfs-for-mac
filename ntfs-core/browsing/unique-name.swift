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
        // "photo 2" is a copy counter only when "photo" exists too; otherwise the number is part of
        // the name ("Taxes 2023" must become "Taxes 2023 2", not "Taxes 2024").
        if let match = stem.wholeMatch(of: /(.*) (\d+)/), let n = Int(match.2),
           lowered.contains("\(match.1)\(ext)".lowercased()) {
            stem = String(match.1); counter = n + 1
        }
        while lowered.contains("\(stem) \(counter)\(ext)".lowercased()) { counter += 1 }
        return "\(stem) \(counter)\(ext)"
    }
}
