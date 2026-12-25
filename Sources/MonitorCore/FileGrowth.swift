// How much files grew, from what macOS says changed. The app reads the sizes
// (FolderWatcher); the counting here is pure.
//
// A big download is one file with hundreds of events in a batch: each file is
// measured once per batch, and a folder's growth is handed over as one sum.

import Foundation

/// The last size of each file seen. Kept by a 64-bit number made from the
/// path, not the path itself: that is a fraction of the memory, and the number
/// is different in every run (Swift seeds its hashes at random), so it can't
/// be prepared to clash. Two files that clash anyway cost one wrong size.
public struct FileSizes: Sendable {
    public static let maxTracked = 200_000
    private var sizes: [Int: UInt64] = [:]

    public init() {}

    public var count: Int { sizes.count }

    public mutating func forgetAll() { sizes.removeAll() }

    /// How much a file grew. `size` is nil when it is gone. A file seen for
    /// the first time counts whole when it was made just now, and not at all
    /// when it was moved here or was there before.
    public mutating func grew(_ path: String, size: UInt64?, created: Bool, renamed: Bool) -> UInt64 {
        let key = path.lowercased().hashValue
        guard let size else {
            sizes.removeValue(forKey: key)
            return 0
        }
        let before = sizes[key] ?? (created && !renamed ? 0 : size)
        if sizes.count >= FileSizes.maxTracked, sizes[key] == nil { sizes.removeAll() }
        sizes[key] = size
        return size > before ? size - before : 0
    }
}

/// What one batch of events adds up to.
public struct FileBatch {
    private var seen: Set<Int> = []
    /// Bytes per folder.
    public private(set) var folders: [String: UInt64] = [:]

    public init() {}

    /// True the first time a file is met in this batch.
    public mutating func isNew(_ path: String) -> Bool { seen.insert(path.hashValue).inserted }

    /// Adds a file's growth to its folder.
    public mutating func add(_ path: String, _ bytes: UInt64) {
        guard bytes > 0 else { return }
        let folder = (path as NSString).deletingLastPathComponent
        folders[folder.isEmpty ? "/" : folder, default: 0] &+= bytes
    }
}

/// How often a volume's free space is read.
public enum DrivePace {
    /// Names, kinds and new volumes, when nothing was mounted or ejected.
    public static let listSecs = 60.0
    /// A cloud volume, or one that is turned off: no alert depends on it.
    public static let slowSecs = 30.0

    /// `since`: seconds since the last time; nil when there was none.
    public static func listIsDue(since: Double?) -> Bool {
        guard let s = since else { return true }
        return s < 0 || s >= listSecs
    }

    public static func isDue(onDisk: Bool, watched: Bool, since: Double) -> Bool {
        (onDisk && watched) || since < 0 || since >= slowSecs
    }

    /// Free space moving less than this doesn't matter to any alert or graph.
    public static let sameBytes: UInt64 = 16 << 20

    /// Whether the full answer (with the space macOS can clear) is asked
    /// again. It takes thousands of times longer than the plain free space, so
    /// that is asked on every reading and the full one only when the plain one
    /// has moved since the last full answer, or `slowSecs` later. Only full
    /// answers are ever used, so space macOS clears can't look like growth.
    /// `plain`, `plainThen`: now, and at the last full answer; nil: not known.
    public static func fullIsDue(plain: UInt64?, plainThen: UInt64?, since: Double) -> Bool {
        guard let a = plain, let b = plainThen, since >= 0, since < slowSecs else { return true }
        return max(a, b) - min(a, b) >= sameBytes
    }
}
