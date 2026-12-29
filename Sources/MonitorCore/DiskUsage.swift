// Folder sizes for the Disks screen (owner, 21 Dec): click a drive to see
// its folders, biggest first, and open a folder to see inside it.
//
// The walk runs on a background queue (see DiskScanner in the app), reads
// one folder at a time and keeps only a running total per row, never a list
// of files, so a drive with millions of files doesn't use much memory. It
// stays on the drive (another drive mounted inside is skipped), never
// follows a symbolic link, counts an app or other package as one item, and
// counts what it can read of a folder it isn't allowed into.
//
// Paths are shown on screen only. They are never logged or sent.

/// One entry of a folder, as the app reads it with lstat.
public struct FSNode: Equatable, Sendable {
    public var name: String
    public var isDir: Bool
    public var isSymlink: Bool
    /// An .app, .bundle, .photoslibrary and the like: one item to Finder.
    public var isPackage: Bool
    /// The file system it is on (st_dev).
    public var device: UInt64
    /// Space it takes on disk (allocated blocks); a folder's own entry only.
    public var bytes: UInt64
    /// How many files this entry stands for. The app reads a folder's files
    /// as one entry with their total, so a folder with a million files
    /// doesn't make a million entries in memory.
    public var count: Int

    public init(name: String, isDir: Bool = false, isSymlink: Bool = false, isPackage: Bool = false, device: UInt64 = 1, bytes: UInt64 = 0,
                count: Int = 1) {
        self.count = max(count, 0)
        self.name = name
        self.isDir = isDir
        self.isSymlink = isSymlink
        self.isPackage = isPackage
        self.device = device
        self.bytes = bytes
    }
}

public struct FolderRow: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case folder, package, files }
    public var name: String
    public var path: String
    public var kind: Kind
    public var bytes: UInt64
    /// Files and folders counted, this one included.
    public var items: Int
    /// Folders inside that couldn't be read (no permission).
    public var unreadable: Int

    public var canOpen: Bool { kind == .folder }
}

public struct FolderScan: Equatable, Sendable {
    public var path: String
    /// Biggest first.
    public var rows: [FolderRow] = []
    public var total: UInt64 = 0
    public var items = 0
    public var done = false
    public var cancelled = false
    /// Stopped after `FolderSizer.maxItems` items.
    public var stoppedEarly = false
    /// The folder itself couldn't be read.
    public var rootError = false
    /// The row being added up right now.
    public var current: String?

    public init(path: String) { self.path = path }

    public var unreadable: Int { rows.reduce(0) { $0 + $1.unreadable } }
}

public struct FolderSizer: Sendable {
    public static let looseFilesName = L("Files in this folder")

    public var root: String
    /// File systems the walk may enter. Empty means any (tests).
    public var devices: Set<UInt64>
    /// Paths never entered.
    public var skip: Set<String>
    public var maxItems: Int
    public var progressEvery: Int

    public init(root: String, devices: Set<UInt64>, skip: Set<String> = [], maxItems: Int = 20_000_000, progressEvery: Int = 2000) {
        self.root = root
        self.devices = devices
        self.skip = skip
        self.maxItems = max(maxItems, 1)
        self.progressEvery = max(progressEvery, 1)
    }

    /// On the startup disk, "/" and the Data volume are one drive to the user
    /// (macOS joins them with firmlinks). /System/Volumes holds the Data
    /// volume a second time, so it is skipped or everything counts twice.
    public static func skipPaths(mount: String) -> Set<String> {
        mount == "/" ? ["/System/Volumes"] : []
    }

    public static func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    /// "/Users/a/Downloads" -> "/Users/a"; never above `root`.
    public static func parent(_ path: String, root: String) -> String? {
        guard path != root, path.count > root.count else { return nil }
        guard let slash = path.lastIndex(of: "/") else { return nil }
        let up = slash == path.startIndex ? "/" : String(path[..<slash])
        return up.count < root.count ? root : up
    }

    public static func sorted(_ rows: [FolderRow]) -> [FolderRow] {
        rows.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            let a = $0.name.lowercased(), b = $1.name.lowercased()
            return a != b ? a < b : $0.path < $1.path
        }
    }

    private func allowed(_ n: FSNode) -> Bool { devices.isEmpty || devices.contains(n.device) }

    /// Adds up every row of `root`. `list(path, isRoot)` reads one folder;
    /// it throws when the folder can't be read. `progress` gets partial
    /// results now and then; `cancelled` is checked before every folder.
    public func run(list: (String, Bool) throws -> [FSNode], cancelled: () -> Bool, progress: (FolderScan) -> Void) -> FolderScan {
        var scan = FolderScan(path: root)
        let top: [FSNode]
        do {
            top = try list(root, true)
        } catch {
            scan.rootError = true
            scan.done = true
            return scan
        }
        var rows: [FolderRow] = []
        var loose = FolderRow(name: FolderSizer.looseFilesName, path: root, kind: .files, bytes: 0, items: 0, unreadable: 0)
        var count = 0
        var nextProgress = progressEvery

        func snapshot(_ current: FolderRow?) -> FolderScan {
            var s = scan
            var r = rows
            if let c = current { r.append(c) }
            if loose.items > 0 { r.append(loose) }
            s.rows = FolderSizer.sorted(r)
            s.total = r.reduce(UInt64(0)) { $0 &+ $1.bytes }
            s.items = count
            s.current = current?.name
            return s
        }

        // Files first: they take no walking.
        for n in top where !n.isSymlink && !n.isDir {
            loose.bytes &+= n.bytes
            loose.items += n.count
            count += n.count
        }
        let folders = top.filter { $0.isDir && !$0.isSymlink && allowed($0) && !skip.contains(FolderSizer.join(root, $0.name)) }
            .sorted { $0.name < $1.name }
        outer: for n in folders {
            if cancelled() {
                var s = snapshot(nil)
                s.cancelled = true
                return s
            }
            let path = FolderSizer.join(root, n.name)
            var row = FolderRow(name: n.name, path: path, kind: n.isPackage ? .package : .folder, bytes: n.bytes, items: 1, unreadable: 0)
            count += 1
            var stack = [path]
            while let dir = stack.popLast() {
                if cancelled() {
                    var s = snapshot(row)
                    s.cancelled = true
                    return s
                }
                if count >= maxItems {
                    scan.stoppedEarly = true
                    rows.append(row)
                    break outer
                }
                let kids: [FSNode]
                do {
                    kids = try list(dir, false)
                } catch {
                    row.unreadable += 1
                    continue
                }
                for k in kids where !k.isSymlink {
                    if k.isDir {
                        let kp = FolderSizer.join(dir, k.name)
                        // Another drive mounted here, or a path to skip.
                        guard allowed(k), !skip.contains(kp) else { continue }
                        stack.append(kp)
                    }
                    row.bytes &+= k.bytes
                    row.items += k.count
                    count += k.count
                }
                if count >= nextProgress {
                    nextProgress = count + progressEvery
                    progress(snapshot(row))
                }
            }
            rows.append(row)
        }
        var s = snapshot(nil)
        s.done = true
        return s
    }
}
