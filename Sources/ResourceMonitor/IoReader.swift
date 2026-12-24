// Each process's running disk-write total, memory and processor time, for
// naming the app that most likely caused a storage spike and for the graphs
// on the Activity screen.
//
// proc_pid_rusage gives the bytes a process has written to disk since it
// started. It needs no permission for the user's own processes; other
// users' and system processes need root, so they are skipped (they can't be
// named without Endpoint Security anyway). Names are cached per process, so
// a tick costs one call for the pid list plus one per process: well under a
// millisecond for a few hundred processes. It runs on every tick while storage
// spike alerts are on, and otherwise every ten seconds.
//
// The same call gives the memory a process uses, swapped-out memory included,
// which tells who made the swap files grow.

import Darwin
import Foundation
import MonitorCore

@MainActor
final class IoReader {
    private struct Key: Hashable { var pid: Int32; var start: UInt64 }
    private var names: [Key: String] = [:]
    private var pids: [Int32] = []

    func read() -> [IoSample] {
        // Room for the processes now plus some that start meanwhile.
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        let want = Int(n) + 64
        if pids.count < want { pids = [Int32](repeating: 0, count: want) }
        let got = pids.withUnsafeMutableBytes { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count))
        }
        guard got > 0 else { return [] }
        var out: [IoSample] = []
        out.reserveCapacity(Int(got))
        var live = Set<Key>()
        for pid in pids.prefix(Int(got)) where pid > 0 {
            var info = rusage_info_v2()
            let r = withUnsafeMutablePointer(to: &info) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard r == 0 else { continue } // Not ours, or gone.
            let key = Key(pid: pid, start: info.ri_proc_start_abstime)
            live.insert(key)
            let name: String
            if let cached = names[key] {
                name = cached
            } else {
                name = IoReader.name(of: pid)
                names[key] = name
            }
            guard !name.isEmpty else { continue }
            out.append(IoSample(pid: pid, start: key.start, name: name, written: info.ri_diskio_byteswritten,
                                memory: info.ri_phys_footprint,
                                cpuSecs: Double(info.ri_user_time &+ info.ri_system_time) * ProcReader.tick / 1e9))
        }
        if names.count > live.count + 64 { names = names.filter { live.contains($0.key) } }
        return out
    }

    /// The size of macOS' swap files now. They share the startup disk's space.
    static func swapBytes() -> UInt64 {
        var u = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &u, &size, nil, 0) == 0 else { return 0 }
        return u.xsu_total
    }

    private static func name(of pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let len = proc_name(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return "" }
        let bytes = buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
