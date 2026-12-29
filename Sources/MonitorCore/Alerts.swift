// Usage limits (memory, CPU, storage) and memory/CPU spikes.
// Each rule fires once when crossed, re-arms only after the value falls back
// to its limit, and then waits out a cool-down. A plain value type owned by
// the main actor: nothing here can race.
//
// Titles and detail labels are kept in English (AlertText.swift translates
// them when shown); the sizes in them are in the user's language.

public enum AlertKind: String, Codable, Sendable {
    case memory, cpu, storage
    case memorySpike = "memory_spike", cpuSpike = "cpu_spike", storageSpike = "storage_spike"
    /// Never raised any more (there are no network alerts); kept so an old
    /// Activity line still reads instead of being dropped.
    case network

    /// The Activity filter this alert belongs to.
    public var filter: String {
        switch self {
        case .memory, .memorySpike: return "memory"
        case .cpu, .cpuSpike: return "cpu"
        case .storage, .storageSpike: return "storage"
        case .network: return "network"
        }
    }
}

public struct Detail: Codable, Equatable, Sendable {
    public var label: String
    public var value: String
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
}

public struct Alert: Equatable, Sendable {
    public var kind: AlertKind
    public var at: UInt64
    public var title: String
    public var details: [Detail]
    /// The drive's name, for storage alerts (the Activity drive filter).
    public var drive: String? = nil
}

public enum AlertLimits {
    public static let cooldownSecs: UInt64 = 15 * 60
    public static let cpuSustainSecs: UInt64 = 60
    public static let memSpikeBytes: UInt64 = 3 * 1024 * 1024 * 1024
    public static let memSpikeWindowSecs: UInt64 = 60
    public static let cpuSpikePoints = 50.0
    public static let cpuSpikeHoldSecs: UInt64 = 30
    /// A longer gap between samples (sleep, clock change) resets history.
    public static let maxGapSecs: UInt64 = 120
}

private struct RuleState {
    var armed = true
    var lastFired: UInt64?
    var aboveSince: UInt64?
}

public struct AlertEngine {
    private var rules: [String: RuleState] = [:]
    private var history: [(at: UInt64, free: UInt64, cpu: Double)] = []
    private var lastAt: UInt64?

    public init() {}

    public mutating func evaluate(_ s: Snapshot, _ cfg: Settings) -> [Alert] {
        let now = s.at
        if let prev = lastAt, now < prev || now - prev > AlertLimits.maxGapSecs {
            history.removeAll()
            for k in rules.keys { rules[k]?.aboveSince = nil }
        }
        lastAt = now
        history.append((now, s.memFree, s.cpuPercent))
        let keepFrom = sub(now, max(AlertLimits.memSpikeWindowSecs, AlertLimits.cpuSpikeHoldSecs * 3))
        history.removeAll { $0.at < keepFrom }

        var out: [Alert] = []
        if cfg.memAlert {
            let pct = s.memPercent
            if crossed("mem", pct > Double(cfg.memLimit), now, 0) {
                out.append(Alert(kind: .memory, at: now,
                    title: L10n.fill(AlertText.memoryTitle, [Format.percent(pct), cfg.memLimit]),
                    details: [Detail(N_("Free RAM"), Format.bytes(s.memFree)), Detail(N_("In use"), Format.bytes(s.memUsed))]))
            }
        }
        if cfg.cpuAlert, crossed("cpu", s.cpuPercent > Double(cfg.cpuLimit), now, AlertLimits.cpuSustainSecs) {
            out.append(Alert(kind: .cpu, at: now, title: L10n.fill(AlertText.cpuTitle, [cfg.cpuLimit]),
                details: [Detail("Now", Format.percent(s.cpuPercent))]))
        }
        if cfg.diskAlert {
            for v in s.volumes {
                let pct = v.usedPercent
                if crossed("disk:\(v.id)", pct > Double(cfg.diskLimit), now, 0) {
                    out.append(Alert(kind: .storage, at: now, title: L10n.fill(AlertText.storageTitle, [v.label, Format.percent(pct)]),
                        details: [Detail(N_("Volume"), v.label), Detail("Free", Format.bytes(v.free)), Detail(N_("Total"), Format.bytes(v.total))],
                        drive: v.label))
                }
            }
        }
        if cfg.memSpike {
            let drop = memDrop(now, s.memFree)
            if crossed("mem_spike", drop >= AlertLimits.memSpikeBytes, now, 0) {
                out.append(Alert(kind: .memorySpike, at: now, title: L10n.fill(AlertText.memSpikeTitle, [Format.bytes(drop)]),
                    details: [Detail(N_("Free RAM now"), Format.bytes(s.memFree))]))
            }
        }
        if cfg.cpuSpike, crossed("cpu_spike", cpuSpiking(now), now, 0) {
            out.append(Alert(kind: .cpuSpike, at: now, title: AlertText.cpuSpikeTitle,
                details: [Detail("Now", Format.percent(s.cpuPercent))]))
        }
        return out
    }

    private mutating func crossed(_ key: String, _ above: Bool, _ now: UInt64, _ sustain: UInt64) -> Bool {
        var st = rules[key] ?? RuleState()
        defer { rules[key] = st }
        guard above else {
            st.armed = true
            st.aboveSince = nil
            return false
        }
        let since = st.aboveSince ?? now
        st.aboveSince = since
        guard st.armed, sub(now, since) >= sustain else { return false }
        if let last = st.lastFired, sub(now, last) < AlertLimits.cooldownSecs { return false }
        st.armed = false
        st.lastFired = now
        return true
    }

    private func memDrop(_ now: UInt64, _ freeNow: UInt64) -> UInt64 {
        let from = sub(now, AlertLimits.memSpikeWindowSecs)
        return history.filter { $0.at >= from }.map { sub($0.free, freeNow) }.max() ?? 0
    }

    private func cpuSpiking(_ now: UInt64) -> Bool {
        let holdFrom = sub(now, AlertLimits.cpuSpikeHoldSecs)
        let baseFrom = sub(now, AlertLimits.cpuSpikeHoldSecs * 3)
        let held = history.filter { $0.at >= holdFrom }.map(\.cpu)
        let base = history.filter { $0.at >= baseFrom && $0.at < holdFrom }.map(\.cpu)
        let covered = history.contains { $0.at <= holdFrom }
        guard !held.isEmpty, !base.isEmpty, covered, let baseline = base.min() else { return false }
        return held.allSatisfy { $0 >= baseline + AlertLimits.cpuSpikePoints }
    }
}

/// Whether an alert should show a notification, as opposed to only being
/// written to the Activity log.
public func shouldNotify(_ cfg: Settings, now: UInt64, pausedUntil: UInt64?) -> Bool {
    cfg.notifications && (pausedUntil.map { now >= $0 } ?? true)
}

/// Saturating subtraction for unsigned seconds and bytes.
@inline(__always) func sub(_ a: UInt64, _ b: UInt64) -> UInt64 { a > b ? a - b : 0 }
