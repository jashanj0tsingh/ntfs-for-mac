import Foundation

/// The subset of `diskutil info -plist` we care about.
public struct DiskInfo: Equatable, Sendable {
    public var deviceIdentifier: String
    public var deviceNode: String
    public var parentWholeDisk: String?
    public var volumeName: String?
    public var mountPoint: String?
    public var fileSystem: FileSystemKind?
    public var content: String?
    public var busProtocol: String?
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var isWritableVolume: Bool
    public var isInternal: Bool
    public var isEjectable: Bool
}

public enum DiskutilParserError: Error, Equatable {
    case notAPropertyList
    case missingField(String)
}

/// Pure parsing of `diskutil … -plist` output, so it is testable with recorded fixtures.
public enum DiskutilParser {
    public static func parseInfo(_ data: Data) throws -> DiskInfo {
        let dict = try dictionary(from: data)
        guard let id = dict["DeviceIdentifier"] as? String else { throw DiskutilParserError.missingField("DeviceIdentifier") }
        let content = dict["Content"] as? String
        return DiskInfo(
            deviceIdentifier: id,
            deviceNode: (dict["DeviceNode"] as? String) ?? "/dev/\(id)",
            parentWholeDisk: dict["ParentWholeDisk"] as? String,
            volumeName: nonEmpty(dict["VolumeName"]),
            mountPoint: nonEmpty(dict["MountPoint"]),
            fileSystem: FileSystemKind(diskutilType: dict["FilesystemType"] as? String, content: content),
            content: content,
            busProtocol: dict["BusProtocol"] as? String,
            totalBytes: int64(dict["TotalSize"]) ?? int64(dict["Size"]) ?? 0,
            freeBytes: int64(dict["FreeSpace"]) ?? int64(dict["APFSContainerFree"]) ?? 0,
            isWritableVolume: (dict["WritableVolume"] as? Bool) ?? false,
            isInternal: (dict["Internal"] as? Bool) ?? false,
            isEjectable: (dict["Ejectable"] as? Bool) ?? false)
    }

    /// Every partition / APFS volume identifier listed by `diskutil list -plist external`, in order.
    public static func parseVolumeIdentifiers(_ data: Data) throws -> [String] {
        let dict = try dictionary(from: data)
        let disks = (dict["AllDisksAndPartitions"] as? [[String: Any]]) ?? []
        return disks.flatMap { disk -> [String] in
            let children = ((disk["Partitions"] as? [[String: Any]]) ?? []) + ((disk["APFSVolumes"] as? [[String: Any]]) ?? [])
            if children.isEmpty, let whole = disk["DeviceIdentifier"] as? String,
               let content = disk["Content"] as? String, !content.isEmpty, !content.hasSuffix("_partition_scheme") {
                return [whole]   // unpartitioned "superfloppy" volume
            }
            return children.compactMap { $0["DeviceIdentifier"] as? String }
        }
    }

    private static func dictionary(from data: Data) throws -> [String: Any] {
        guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw DiskutilParserError.notAPropertyList
        }
        return dict
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    private static func int64(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }
}
