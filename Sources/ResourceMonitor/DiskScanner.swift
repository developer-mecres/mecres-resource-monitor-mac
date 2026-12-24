// Counts folder sizes for the Disks screen, off the main thread. Paths are
// never logged or sent.

import AppKit
import Darwin
import MonitorCore

/// The one flag shared between the main actor and a scan's queue.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Reads one folder with readdir and lstat: never follows a link, and gives
/// the space each file takes on disk (allocated blocks).
enum DiskLister {
    static func device(_ path: String) -> UInt64? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return UInt64(bitPattern: Int64(st.st_dev))
    }

    /// `beat` is called now and then, for the watchdog.
    static func list(_ path: String, _ isRoot: Bool, beat: () -> Void = {}) throws -> [FSNode] {
        guard let dir = opendir(path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        var out: [FSNode] = []
        // Files are added into one entry; only folders are kept one by one.
        var fileBytes: UInt64 = 0
        var files = 0
        var read = 0
        beat()
        while let ent = readdir(dir) {
            read += 1
            if read % 256 == 0 { beat() }
            let len = Int(ent.pointee.d_namlen)
            let name = withUnsafeBytes(of: ent.pointee.d_name) { String(decoding: $0.prefix(len), as: UTF8.self) }
            if name == "." || name == ".." || name.isEmpty { continue }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK { continue } // Never followed, never counted.
            let isDir = type == S_IFDIR
            let bytes = UInt64(max(st.st_blocks, 0)) &* 512
            guard isDir else {
                fileBytes &+= bytes
                files += 1
                continue
            }
            var pkg = false
            if isRoot {
                // Only the rows shown need it: an .app is one item there.
                let u = URL(fileURLWithPath: FolderSizer.join(path, name), isDirectory: true)
                pkg = (try? u.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
            }
            out.append(FSNode(name: name, isDir: true, isPackage: pkg, device: UInt64(bitPattern: Int64(st.st_dev)), bytes: bytes))
        }
        if files > 0 { out.append(FSNode(name: "", bytes: fileBytes, count: files)) }
        return out
    }
}

/// Runs one folder-size scan at a time on a background queue. One that hangs
/// (a drive that stopped answering) ends with what it had counted.
@MainActor
final class DiskScanner {
    private var flag: CancelFlag?
    private var generation = 0
    private let work = Worker("folder size", limit: 60)
    private var last: FolderScan?

    func cancel() {
        work.pulse.retire()
        flag?.cancel()
        flag = nil
        generation += 1
    }

    /// `update` gets partial results about three times a second, then the
    /// final one. A cancelled or replaced scan delivers nothing more.
    /// With a gate (the preload) it runs at background priority within the
    /// gate's limit, until the limit is lifted.
    func start(folder: String, mount: String, gate: PreloadGate? = nil, update: @escaping @MainActor @Sendable (FolderScan) -> Void) {
        cancel()
        let f = CancelFlag()
        flag = f
        let gen = generation
        last = FolderScan(path: folder)
        work.replace = { [weak self] in
            guard let self, self.generation == gen, var s = self.last else { return }
            self.cancel()
            s.done = true
            s.current = nil
            s.rootError = s.rows.isEmpty
            update(s)
        }
        let pulse = work.renew()
        pulse.begin()
        // Holds the scanner (a main-actor object, so safe to hand over)
        // only until the scan ends.
        let deliver: @Sendable (FolderScan) -> Void = { scan in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == gen, !f.isCancelled else { return }
                    self.last = scan
                    update(scan)
                }
            }
        }
        DispatchQueue.global(qos: gate == nil ? .utility : .background).async {
            // On the startup disk, "/" and the Data volume are one drive.
            var devices = Set<UInt64>()
            if let d = DiskLister.device(mount) { devices.insert(d) }
            if mount == "/", let d = DiskLister.device("/System/Volumes/Data") { devices.insert(d) }
            let sizer = FolderSizer(root: folder, devices: devices, skip: FolderSizer.skipPaths(mount: mount))
            var last = Date.distantPast
            var duty = DutyCycle()
            var mark = Date()
            var background = gate != nil
            let list: (String, Bool) throws -> [FSNode] = { path, isRoot in
                if let gate {
                    // The time since `mark` was work: rest in proportion.
                    gate.pause(duty.worked(Date().timeIntervalSince(mark)), cancelled: {
                        pulse.beat() // Resting on purpose isn't stuck.
                        return f.isCancelled
                    })
                    if gate.isLimited != background {
                        background = gate.isLimited
                        _ = pthread_set_qos_class_self_np(background ? QOS_CLASS_BACKGROUND : QOS_CLASS_UTILITY, 0)
                    }
                    mark = Date()
                }
                return try DiskLister.list(path, isRoot, beat: pulse.beat)
            }
            let result = sizer.run(list: list, cancelled: { f.isCancelled }, progress: { scan in
                let now = Date()
                guard now.timeIntervalSince(last) >= 0.33 else { return }
                last = now
                deliver(scan)
            })
            pulse.rest()
            deliver(result)
        }
    }
}
