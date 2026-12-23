// The last folder sizes of each folder looked at on the Disks screen, so it
// shows them at once next time and can say which folder grew. Kept in a
// local file only: folder names are never logged or sent.

import Foundation

public struct CachedScan: Codable, Equatable, Sendable {
    /// Seconds since 1970.
    public var at: Double
    public var total: UInt64
    public var rows: [FolderRow]
    /// Each row's size at an earlier scan, by path, and when that was.
    public var base: [String: UInt64]?
    public var baseAt: Double?
}

public struct FolderCache: Codable, Equatable, Sendable {
    public static let maxFolders = 100
    /// Growth is measured against sizes at least this old, so looking again a
    /// minute later doesn't reset it to nothing.
    public static let baseAge = 3600.0
    /// Smaller changes aren't worth saying.
    public static let minChange: Int64 = 100 * 1024 * 1024

    public var scans: [String: CachedScan] = [:]

    public init() {}

    /// Keeps a finished scan.
    public mutating func store(_ scan: FolderScan, at: Double) {
        guard scan.done, !scan.cancelled, !scan.rootError else { return }
        var new = CachedScan(at: at, total: scan.total, rows: scan.rows)
        if let old = scans[scan.path] {
            if old.base != nil, at - old.at < FolderCache.baseAge {
                new.base = old.base
                new.baseAt = old.baseAt
            } else {
                new.base = Dictionary(old.rows.map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
                new.baseAt = old.at
            }
        }
        scans[scan.path] = new
        while scans.count > FolderCache.maxFolders, let oldest = scans.min(by: { $0.value.at < $1.value.at })?.key {
            scans[oldest] = nil
        }
    }

    /// How much this row grew (or shrank) since the earlier sizes, and when
    /// those were read. Nil when unknown or small.
    public func change(in folder: String, _ row: FolderRow) -> (bytes: Int64, since: Double)? {
        guard let s = scans[folder], let was = s.base?[row.path], let t = s.baseAt else { return nil }
        let d = Int64(clamping: row.bytes) - Int64(clamping: was)
        return abs(d) >= FolderCache.minChange ? (d, t) : nil
    }
}
