// One storage alert in the Activity log, from its first spike to its last.
//
// A disk that keeps losing space fires again and again. Each firing is a
// part; parts that follow each other on one volume share one log entry,
// whose title and details are written again from all of them whenever more is
// known (a few seconds later, when the late evidence is in).

public struct Episode: Equatable, Sendable {
    /// Share of the lost space the swap files need for the title.
    static let titleShare = 0.70
    static let swapName = "macOS swap files"

    /// The Activity entry it is shown as.
    public let entry: UInt64
    private var parts: [SpikeInfo]
    /// Space lost when the user was last notified.
    private var told: UInt64

    public init(entry: UInt64, _ info: SpikeInfo) {
        self.entry = entry
        parts = [info]
        told = info.grew
    }

    public var volume: String { parts.first?.volume ?? "" }

    public func has(_ id: UInt64) -> Bool { parts.contains { $0.id == id } }

    /// Another spike right after the last. True when it is worth a new
    /// notification: twice as much is gone as the last one said.
    public mutating func add(_ info: SpikeInfo) -> Bool {
        parts.append(info)
        guard Double(total) >= Double(told) * 2 else { return false }
        told = total
        return true
    }

    /// The final answer for one spike, once the late evidence is in.
    public mutating func settle(_ info: SpikeInfo) {
        if let i = parts.firstIndex(where: { $0.id == info.id }) { parts[i] = info }
    }

    /// Takes one spike out (it was in a folder the user ignores). True when
    /// nothing is left.
    public mutating func remove(_ id: UInt64) -> Bool {
        parts.removeAll { $0.id == id }
        return parts.isEmpty
    }

    public var total: UInt64 { parts.reduce(UInt64(0)) { $0 &+ $1.grew } }

    private var swap: UInt64 { parts.reduce(UInt64(0)) { $0 &+ ($1.swap?.bytes ?? 0) } }

    /// The swap files explain most of it.
    private var swapLed: Bool { Double(swap) >= max(Double(total) * Episode.titleShare, 1) }

    /// The app whose memory grew most while the swap files did.
    private var swapBy: MemoryGrowth? {
        parts.compactMap { $0.swap?.by }.max { $0.grew < $1.grew }
    }

    /// The folders the file watcher named, each once.
    private var folders: [String] {
        var out: [String] = []
        for p in parts {
            if let f = p.folder, !out.contains(f) { out.append(f) }
        }
        return out
    }

    /// The entry's title and details.
    public func text() -> (title: String, details: [Detail]) {
        guard let first = parts.first, let last = parts.last else { return ("", []) }
        let folders = self.folders
        var name = last.label
        var bytes = total
        if swapLed {
            name = Episode.swapName
            bytes = swap
        } else if folders.count == 1, parts.allSatisfy({ $0.folder != nil }) {
            name = PathUtil.lastSegment(folders[0])
        }
        var secs = first.windowSecs
        if parts.count > 1 {
            secs = Int(max((sub(last.at, first.from) + 59) / 60, 1)) * 60
        }
        let title = "\(name) grew by \(Format.bytes(bytes)) in \(Format.window(secs))"

        var rows: [Detail] = []
        if swap > 0 {
            rows.append(Detail("Cause", "\(Episode.swapName), grew by \(Format.bytes(swap))"))
            if let by = swapBy {
                rows.append(Detail("Because of", "Likely \(by.name): its memory use grew by \(Format.bytes(by.grew))"))
            } else {
                rows.append(Detail("Because of", "macOS needed more memory than was free"))
            }
        }
        for f in folders { rows.append(Detail("Folder", f)) }
        let who = writers()
        if !who.isEmpty {
            rows += who
        } else if !folders.isEmpty {
            rows.append(Detail("Written by", "Unknown app"))
        } else if swap == 0 {
            rows.append(Detail("Cause", "Not found yet"))
        }
        if parts.count > 1 { rows.append(Detail("Spikes", "\(parts.count) in a row")) }
        rows.append(Detail("Volume", "\(last.label), \(Format.bytes(last.freeNow)) free"))
        return (title, rows)
    }

    private struct Writer {
        var name: String
        var count: Int
        var written: UInt64
    }

    /// Rows naming the apps: the exact ones, then the likely one.
    private func writers() -> [Detail] {
        var exact: [String] = []
        var likely: [Writer] = []
        var led = Set<String>()
        for p in parts {
            if let a = p.app, !exact.contains(a) { exact.append(a) }
            guard let l = p.likely else { continue }
            led.insert(l.name)
            var found = [Writer(name: l.name, count: l.count, written: l.written)]
            if let a = l.also { found.append(Writer(name: a.name, count: 1, written: a.written)) }
            for w in found {
                if let i = likely.firstIndex(where: { $0.name == w.name }) {
                    likely[i].count = max(likely[i].count, w.count)
                    likely[i].written = likely[i].written &+ w.written
                } else {
                    likely.append(w)
                }
            }
        }
        var out: [Detail] = []
        if !exact.isEmpty { out.append(Detail("Written by", exact.joined(separator: ", "))) }
        likely.sort { $0.written != $1.written ? $0.written > $1.written : $0.name < $1.name }
        // Only an app that covered most of some spike is named as likely.
        if let i = likely.firstIndex(where: { led.contains($0.name) }) {
            let w = likely.remove(at: i)
            let who = w.count > 1 ? "\(w.name) (\(w.count) processes)" : w.name
            out.append(Detail("Likely written by", "\(who), wrote \(Format.bytes(w.written)) in this time"))
            if let a = likely.first { out.append(Detail("Also writing", "\(a.name), \(Format.bytes(a.written))")) }
            out.append(Detail("How we know", "From how much each app wrote during this time. Naming the exact app needs Endpoint Security permission"))
        }
        return out
    }

    /// A short text for the notification, naming the cause if it's known.
    public var line: String? {
        if swapLed {
            if let by = swapBy { return "Likely because \(by.name) needed more memory." }
            return "macOS needed more memory than was free."
        }
        return parts.filter { $0.appLine != nil }.max { $0.grew < $1.grew }?.appLine
    }
}
