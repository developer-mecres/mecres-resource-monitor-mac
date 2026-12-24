// Which processes use the network, how fast and who they talk to, worked out
// from the output of macOS's own `nettop` (the app runs it; this file only
// reads its text, so it is unit tested).
//
// Names and addresses stay on screen. They are never logged or sent.

import Foundation

/// One process in one `nettop` reading. Byte counts are running totals.
public struct NetSample: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// Numeric addresses of the other ends, without ports, no repeats.
    public var remotes: [String]

    public init(pid: Int32, name: String, bytesIn: UInt64, bytesOut: UInt64, remotes: [String] = []) {
        self.pid = pid
        self.name = name
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.remotes = remotes
    }
}

/// One process now: bytes a second (nil until there are two readings).
public struct NetUse: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var down: Double?
    public var up: Double?
    public var remotes: [String]

    public init(pid: Int32, name: String, down: Double?, up: Double?, remotes: [String]) {
        self.pid = pid
        self.name = name
        self.down = down
        self.up = up
        self.remotes = remotes
    }
}

public enum NetProcs {
    /// Reads `nettop -L 1 -x -n -J bytes_in,bytes_out`: a header, then each
    /// process ("name.pid") followed by its connections. Nil when the text
    /// isn't that.
    public static func parse(_ text: String) -> [NetSample]? {
        var lines = text.split(whereSeparator: \.isNewline).map { String($0) }
        guard let head = lines.firstIndex(where: { $0.contains("bytes_in") }) else { return nil }
        let header = lines[head].components(separatedBy: ",")
        guard let inAt = header.firstIndex(of: "bytes_in"), let outAt = header.firstIndex(of: "bytes_out") else { return nil }
        let nameAt = header.firstIndex(of: "") ?? 0
        lines.removeFirst(head + 1)
        var out: [NetSample] = []
        var seen: [Int32: Int] = [:]
        var current: Int?
        for line in lines {
            var f = line.components(separatedBy: ",")
            // A comma inside a name splits it: put the name back together.
            let extra = f.count - header.count
            if extra > 0, nameAt + extra < f.count {
                f.replaceSubrange(nameAt...(nameAt + extra), with: [f[nameAt...(nameAt + extra)].joined(separator: ",")])
            }
            guard f.count > max(inAt, outAt, nameAt) else { continue }
            let name = f[nameAt]
            if name.contains("<->") {
                if let i = current, let r = remote(name), !out[i].remotes.contains(r) { out[i].remotes.append(r) }
                continue
            }
            current = nil
            guard let dot = name.lastIndex(of: "."), let pid = Int32(name[name.index(after: dot)...]), pid >= 0 else { continue }
            let bytesIn = UInt64(f[inAt]) ?? 0, bytesOut = UInt64(f[outAt]) ?? 0
            if let i = seen[pid] {
                current = i
                continue
            }
            seen[pid] = out.count
            current = out.count
            out.append(NetSample(pid: pid, name: String(name[..<dot]), bytesIn: bytesIn, bytesOut: bytesOut))
        }
        return out
    }

    /// The other end of "tcp4 10.0.0.2:5000<->1.2.3.4:443" (IPv6 ports
    /// follow a dot). Nil for a listener, this Mac itself or the local link.
    static func remote(_ connection: String) -> String? {
        guard let arrow = connection.range(of: "<->") else { return nil }
        var r = String(connection[arrow.upperBound...]).trimmingCharacters(in: .whitespaces)
        let v6 = connection.hasPrefix("tcp6") || connection.hasPrefix("udp6")
        if let cut = r.lastIndex(of: v6 ? "." : ":") { r = String(r[..<cut]) }
        if let zone = r.firstIndex(of: "%") { r = String(r[..<zone]) }
        if r.isEmpty || r.contains("*") || r.hasPrefix("127.") || r == "::1" || r.lowercased().hasPrefix("fe80") { return nil }
        return r
    }

    /// Rates between two readings, busiest first. Processes with no other end
    /// and no traffic are left out.
    public static func uses(before: [NetSample]?, now: [NetSample], elapsed: Double) -> [NetUse] {
        var prev: [Int32: NetSample] = [:]
        for s in before ?? [] { prev[s.pid] = s }
        let list = now.map { s -> NetUse in
            var down: Double?, up: Double?
            if elapsed > 0, let was = prev[s.pid], was.name == s.name {
                // A closed connection takes its bytes with it: count 0, not a wrap.
                down = s.bytesIn >= was.bytesIn ? Double(s.bytesIn - was.bytesIn) / elapsed : 0
                up = s.bytesOut >= was.bytesOut ? Double(s.bytesOut - was.bytesOut) / elapsed : 0
            }
            return NetUse(pid: s.pid, name: s.name, down: down, up: up, remotes: s.remotes)
        }
        return list.filter { !$0.remotes.isEmpty || ($0.down ?? 0) + ($0.up ?? 0) > 0 }.sorted {
            let a = ($0.down ?? 0) + ($0.up ?? 0), b = ($1.down ?? 0) + ($1.up ?? 0)
            if a != b { return a > b }
            if $0.remotes.count != $1.remotes.count { return $0.remotes.count > $1.remotes.count }
            return ($0.name.lowercased(), $0.pid) < ($1.name.lowercased(), $1.pid)
        }
    }

    /// Bytes each process moved, both ways, between two readings. One that
    /// wasn't there before counts from now on. A total that went down (a
    /// closed connection takes its bytes with it) counts as nothing.
    public static func moved(before: [NetSample], now: [NetSample]) -> [Int32: Double] {
        let prev = Dictionary(before.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Int32: Double] = [:]
        for s in now {
            guard let was = prev[s.pid], was.name == s.name else { continue }
            let down = s.bytesIn >= was.bytesIn ? s.bytesIn - was.bytesIn : 0
            let up = s.bytesOut >= was.bytesOut ? s.bytesOut - was.bytesOut : 0
            if down > 0 || up > 0 { out[s.pid, default: 0] += Double(down) + Double(up) }
        }
        return out
    }

    /// The first other end (its host name when known), and how many more.
    public static func address(_ remotes: [String], _ names: [String: String]) -> String {
        guard let first = remotes.first else { return "-" }
        let shown = names[first] ?? first
        return remotes.count > 1 ? "\(shown) +\(remotes.count - 1)" : shown
    }
}
