// Folder watcher using FSEvents (no permission needed; folders that macOS
// protects, like Mail, are only seen with Full Disk Access). It works out
// how many bytes each file grew by and hands Growth records to the main actor.
//
// Thread safety: all mutable state below is only touched on `queue`, a
// private serial queue. FSEvents calls back on that same queue. The main
// actor talks to it only through `queue.async`. That is why the class can be
// marked @unchecked Sendable.
//
// `pulse` lets the watchdog see a queue that hangs on a file (docs/WATCHDOG.md).
// The app then retires this watcher and makes a new one.

import CoreServices
import Foundation
import MonitorCore

final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.mecres.ResourceMonitor.watcher")
    private let onGrowth: @Sendable ([Growth]) -> Void
    let pulse: Pulse
    // queue-only state
    private var stream: FSEventStreamRef?
    private var mounts: [String] = []
    private var mountsLower: [String] = [] // Same order as mounts; made once per change.
    private var sizes: [String: UInt64] = [:]
    private static let maxTracked = 200_000

    init(pulse: Pulse = Pulse(), onGrowth: @escaping @Sendable ([Growth]) -> Void) {
        self.pulse = pulse
        self.onGrowth = onGrowth
    }

    /// (Re)start for this set of volume mount points. Cheap to call often:
    /// it only rebuilds the stream when the set changed.
    func watch(_ volumes: [String]) {
        let wanted = volumes.sorted()
        queue.async { [self] in
            guard !pulse.retired, wanted != mounts else { return }
            pulse.begin()
            defer { pulse.rest() }
            stopOnQueue()
            mounts = wanted
            mountsLower = wanted.map { $0.lowercased() }
            sizes.removeAll()
            guard !wanted.isEmpty else { return }
            var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
            let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
                guard let info else { return }
                let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
                let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                let fl = Array(UnsafeBufferPointer(start: flags, count: count))
                me.handle(list, fl)
            }
            // IgnoreSelf: our own settings and log writes are never counted.
            // No NoDefer: letting events gather for a second means fewer wakeups.
            let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf)
            guard let s = FSEventStreamCreate(kCFAllocatorDefault, cb, &ctx, wanted as CFArray,
                                              FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
            FSEventStreamSetDispatchQueue(s, queue)
            if FSEventStreamStart(s) {
                stream = s
            } else {
                FSEventStreamInvalidate(s)
                FSEventStreamRelease(s)
            }
        }
    }

    /// Ends the stream. Waits at most a second: a queue that hangs on a file
    /// must not hold up quitting.
    func stop() {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in // Holds the watcher until its stream is gone.
            stopOnQueue()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    /// A new watcher has taken over. The stream ends when the queue answers.
    func retire() {
        pulse.retire()
        queue.async { [self] in stopOnQueue() }
    }

    private func stopOnQueue() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    private func has(_ f: FSEventStreamEventFlags, _ flag: Int) -> Bool {
        f & FSEventStreamEventFlags(flag) != 0
    }

    // Runs on `queue`.
    private func handle(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        let now = UInt64(max(Date().timeIntervalSince1970, 0))
        var out: [Growth] = []
        pulse.begin()
        defer { pulse.rest() }
        for (i, path) in paths.enumerated() where i < flags.count {
            pulse.beat()
            if pulse.retired { return }
            let f = flags[i]
            if has(f, kFSEventStreamEventFlagMustScanSubDirs) || has(f, kFSEventStreamEventFlagUserDropped)
                || has(f, kFSEventStreamEventFlagKernelDropped) {
                // macOS dropped events: what we knew may be stale.
                sizes.removeAll()
                continue
            }
            guard has(f, kFSEventStreamEventFlagItemIsFile) else { continue }
            let key = path.lowercased()
            guard let size = FolderWatcher.fileSize(path) else {
                sizes.removeValue(forKey: key) // Deleted or moved away.
                continue
            }
            let created = has(f, kFSEventStreamEventFlagItemCreated)
            let renamed = has(f, kFSEventStreamEventFlagItemRenamed)
            let before: UInt64
            if let b = sizes[key] {
                before = b
            } else if renamed {
                before = size // A move or rename adds no bytes.
            } else if created {
                before = 0
            } else {
                before = size // First time seen: count from now on.
            }
            sizes[key] = size
            if size > before {
                let folder = (path as NSString).deletingLastPathComponent
                out.append(Growth(at: now, volume: volume(for: path), folder: folder.isEmpty ? "/" : folder, bytes: size - before))
            }
        }
        if sizes.count > FolderWatcher.maxTracked { sizes.removeAll() }
        if !out.isEmpty, !pulse.retired { onGrowth(out) }
    }

    /// The mount point that holds this path (longest match).
    private func volume(for path: String) -> String {
        let p = path.lowercased()
        var best = "/"
        var bestLen = 0
        for (i, ml) in mountsLower.enumerated() where ml.count > bestLen {
            if ml == "/" || p == ml || p.hasPrefix(ml.hasSuffix("/") ? ml : ml + "/") {
                best = mounts[i]
                bestLen = ml.count
            }
        }
        return best
    }

    private static func fileSize(_ path: String) -> UInt64? {
        var st = stat()
        // lstat: never follow a symlink to somewhere else.
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return UInt64(max(st.st_size, 0))
    }
}
