// Reads CPU, memory, network and volume numbers from macOS. Runs on the
// main actor on each tick; every call is cheap and needs no permission.

import Darwin
import Foundation
import MonitorCore

@MainActor
final class Sampler {
    private let host = mach_host_self() // Fetched once: each call adds a port reference.
    private var cpuPrev: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    private var netPrev: [String: NetCounters.Pair] = [:]
    private var netAt: Date?

    func sample() -> Snapshot {
        let (used, total) = memory()
        let (down, up) = network()
        return Snapshot(at: UInt64(max(Date().timeIntervalSince1970, 0)), cpuPercent: cpu(),
                        memUsed: used, memTotal: total, netDownBps: down, netUpBps: up, volumes: Sampler.volumes())
    }

    /// Clears baselines after sleep so the first reading isn't an average
    /// over the whole sleep.
    func reset() {
        cpuPrev = nil
        netPrev = [:]
        netAt = nil
    }

    private func cpu() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return 0 }
        let now = (user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
        defer { cpuPrev = now }
        guard let p = cpuPrev else { return 0 }
        // The tick counters are 32-bit and wrap after weeks of uptime;
        // wrapping subtraction gives the right delta across a wrap.
        let busy = Double(now.user &- p.user) + Double(now.system &- p.system) + Double(now.nice &- p.nice)
        let idle = Double(now.idle &- p.idle)
        guard busy + idle > 0 else { return 0 }
        return min(max(busy * 100 / (busy + idle), 0), 100)
    }

    private func memory() -> (UInt64, UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var page: vm_size_t = 0
        guard r == KERN_SUCCESS, host_page_size(host, &page) == KERN_SUCCESS else { return (0, total) }
        // Same idea as Activity Monitor's "Memory Used": app memory
        // (internal minus purgeable) + wired + compressed.
        let appPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let pages = (appPages > purgeable ? appPages - purgeable : 0) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return (min(pages * UInt64(page), total), total)
    }

    /// Bytes down and up per second since the last reading, for real
    /// adapters only (see NetCounters.skippedPrefixes), matched by name.
    private func network() -> (Double, Double) {
        guard let current = Sampler.interfaceCounters() else { return (0, 0) } // Keep the old baseline.
        let now = Date()
        let secs = netAt.map { now.timeIntervalSince($0) } ?? 0
        let r = NetCounters.rates(prev: netPrev, now: current, secs: secs)
        netPrev = current
        netAt = now
        return (r.down, r.up)
    }

    /// Byte counters of every interface that is up and running, by name.
    /// Nil if the kernel's table couldn't be read.
    static func interfaceCounters() -> [String: NetCounters.Pair]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return nil }
        // The table can grow between the two calls (an adapter plugged in); leave room.
        len += 4096
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return nil }
        var current: [String: NetCounters.Pair] = [:]
        buf.withUnsafeBytes { raw in
            var off = 0
            let hdrSize = MemoryLayout<if_msghdr>.size
            while off + hdrSize <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, off + msgLen <= len else { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let m = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    let flags = m.ifm_flags
                    let up = flags & IFF_UP != 0 && flags & IFF_RUNNING != 0 && flags & IFF_LOOPBACK == 0
                    var name = [CChar](repeating: 0, count: Int(IFNAMSIZ) + 1)
                    if up, if_indextoname(UInt32(m.ifm_index), &name) != nil {
                        let n = String(cString: name)
                        // if_data64: 64-bit counters.
                        if NetCounters.counts(n) { current[n] = NetCounters.Pair(rx: m.ifm_data.ifi_ibytes, tx: m.ifm_data.ifi_obytes) }
                    }
                }
                off += msgLen
            }
        }
        return current
    }

    private static let volumeKeys: [URLResourceKey] = [
        .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeIsLocalKey, .volumeIsReadOnlyKey,
    ]

    /// Local, writable volumes. Network shares are left out (they can stall),
    /// and so are read-only disk images, which can't fill up.
    static func volumes() -> [Volume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: volumeKeys, options: [.skipHiddenVolumes]) ?? []
        var out: [Volume] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(volumeKeys)),
                  v.volumeIsLocal ?? false,
                  // "/" is the sealed, read-only system volume on macOS 11+,
                  // but its numbers are the whole disk's, so keep it.
                  u.path == "/" || !(v.volumeIsReadOnly ?? false),
                  let total = v.volumeTotalCapacity, total > 0 else { continue }
            // "Available for important usage" counts purgeable space, as
            // Finder does. It also keeps Time Machine local snapshots from
            // looking like sudden growth.
            let free = v.volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) }
                ?? UInt64(max(v.volumeAvailableCapacity ?? 0, 0))
            out.append(Volume(id: u.path, label: v.volumeName ?? u.lastPathComponent,
                              free: min(free, UInt64(total)), total: UInt64(total)))
        }
        return out
    }

    /// Whether the volume is on a disk (see `Volume.isOnDisk`). Reads what
    /// the system already knows, without waiting for the volume.
    static func hasDisk(_ path: String) -> Bool {
        var mounts: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&mounts, MNT_NOWAIT) // The list belongs to the system.
        guard n > 0, let mounts else { return true }
        for i in 0..<Int(n) {
            var m = mounts[i]
            let on = withUnsafeBytes(of: &m.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if on == path {
                let from = withUnsafeBytes(of: &m.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return Volume.isOnDisk(device: from)
            }
        }
        return true
    }
}
