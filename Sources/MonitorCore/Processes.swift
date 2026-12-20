// The top processes shown when the pointer rests on the widget, the sidebar
// or the menu bar icon. Processes with the same name (a browser's helper
// processes) are added together, as people think of them as one app.
// Names are shown on screen only; they are never logged or sent.

import Foundation

public struct ProcSample: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    /// CPU time used so far, in seconds. Nil when macOS won't say.
    public var cpuSecs: Double?
    /// Memory in use (resident), in bytes. Nil when macOS won't say.
    public var mem: UInt64?

    public init(pid: Int32, name: String, cpuSecs: Double?, mem: UInt64?) {
        self.pid = pid
        self.name = name
        self.cpuSecs = cpuSecs
        self.mem = mem
    }
}

public struct TopProc: Equatable, Sendable {
    public var name: String
    public var count: Int
    /// Percent of the whole Mac for the CPU list; bytes for the memory list.
    public var value: Double
}

public enum Processes {
    static func grouped(_ procs: [ProcSample], _ f: (ProcSample) -> Double?) -> [TopProc] {
        var by: [String: TopProc] = [:]
        for p in procs {
            guard let v = f(p) else { continue }
            let key = p.name.lowercased()
            var t = by[key] ?? TopProc(name: p.name, count: 0, value: 0)
            t.count += 1
            t.value += v
            by[key] = t
        }
        // Biggest first; equal values by name so the order doesn't jump.
        return by.values.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.name.lowercased() < $1.name.lowercased()
        }
    }

    public static func topMemory(_ now: [ProcSample], _ n: Int) -> [TopProc] {
        Array(grouped(now) { p in p.mem.map { Double($0) } }.filter { $0.value > 0 }.prefix(n))
    }

    /// CPU between two samples `elapsed` seconds apart on `cores` cores. A
    /// process in only one sample, or a pid reused by another program, is
    /// left out.
    public static func topCPU(before: [ProcSample], now: [ProcSample], elapsed: Double, cores: Int, _ n: Int) -> [TopProc] {
        guard elapsed > 0, cores > 0 else { return [] }
        var prev: [Int32: (String, Double)] = [:]
        for p in before { if let c = p.cpuSecs { prev[p.pid] = (p.name, c) } }
        let total = elapsed * Double(cores)
        let list = grouped(now) { p in
            guard let (name, was) = prev[p.pid], name.caseInsensitiveCompare(p.name) == .orderedSame, let c = p.cpuSecs else { return nil }
            return min(max(c - was, 0) / total * 100, 100)
        }
        // Under half a percent is noise.
        return Array(list.filter { $0.value >= 0.5 }.prefix(n))
    }

    public static func label(_ t: TopProc) -> String { t.count > 1 ? "\(t.name) (\(t.count))" : t.name }
}
