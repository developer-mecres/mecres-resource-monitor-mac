import Foundation

// Rules for a Mac that is offline, on a flaky network, or just woke up.
// Pure logic, unit tested; the senders and the sampler use them.

/// When to try a failed send again: 1, 2, 4, 8 minutes, then every 15
/// minutes, so a long offline spell never hammers a server. Coming back
/// online (or waking) moves the next try forward.
public struct RetrySchedule: Equatable, Sendable {
    public static let firstDelay: UInt64 = 60
    public static let maxDelay: UInt64 = 15 * 60

    /// Failed tries in a row.
    public private(set) var failures = 0
    /// When the next try is due; nil when nothing waits.
    public private(set) var nextAt: UInt64?

    public init(dueAt: UInt64?) { nextAt = dueAt }

    /// The wait after `n` failures in a row: 0 for none, then 60 s doubling
    /// up to 15 minutes.
    public static func delay(afterFailures n: Int) -> UInt64 {
        guard n > 0 else { return 0 }
        return min(firstDelay << UInt64(min(n - 1, 10)), maxDelay)
    }

    /// Due when the wait is over, or the clock went back by more than the
    /// longest wait (so a clock change can't stall it for hours).
    public func isDue(now: UInt64) -> Bool {
        guard let at = nextAt else { return false }
        return now >= at || at > now &+ RetrySchedule.maxDelay
    }

    /// A try started: nothing more is due until it ends.
    public mutating func started() { nextAt = nil }

    /// `wait`: what the server asked for, in seconds; at most `maxDelay` of it.
    public mutating func failed(now: UInt64, atLeast wait: UInt64 = 0) {
        failures += 1
        nextAt = now &+ max(RetrySchedule.delay(afterFailures: failures), min(wait, RetrySchedule.maxDelay))
    }

    /// Done (sent, or refused for good): nothing is due.
    public mutating func succeeded() {
        failures = 0
        nextAt = nil
    }

    /// The network came back: a try that waits on backoff is due now.
    public mutating func networkBack(now: UInt64) {
        if failures > 0, let at = nextAt, at > now { nextAt = now }
    }
}

/// Network rates from interface byte counters, matched by interface name.
public enum NetCounters {
    /// Interfaces whose traffic is already counted on a real adapter, or is
    /// not internet traffic: loopback (lo0), VPN tunnels (utun, ipsec, gif,
    /// stf: the encrypted packets are counted on Wi-Fi or Ethernet), AirDrop
    /// and Wi-Fi peer links (awdl, llw), bridges (bridge0 joins en1/en2,
    /// which are counted), Personal Hotspot's access point (ap), Apple's
    /// internal links (anpi) and virtual machines' adapters (vmenet). Real
    /// adapters (en0 Wi-Fi, Ethernet, USB, Thunderbolt and iPhone USB
    /// tethering, all "en") are counted.
    public static let skippedPrefixes = ["lo", "utun", "ipsec", "awdl", "llw", "bridge", "gif", "stf", "anpi", "ap", "vmenet"]

    public static func counts(_ name: String) -> Bool {
        !name.isEmpty && !skippedPrefixes.contains { name.hasPrefix($0) }
    }

    /// Readings further apart than this (a missed wake, a stalled tick)
    /// start over instead of giving an average. Refresh is at most 10 s.
    public static let maxGapSecs = 60.0
    /// Faster than any Mac adapter (Thunderbolt 5 is about 15 GB/s): a
    /// reading above it is a bad counter, shown as 0.
    public static let maxBytesPerSec = 20e9

    public struct Pair: Equatable, Sendable {
        public var rx: UInt64
        public var tx: UInt64
        public init(rx: UInt64, tx: UInt64) { self.rx = rx; self.tx = tx }
    }

    /// Bytes per second down and up between two readings.
    /// - An interface in only one reading (added, removed, gone down)
    ///   counts 0 for this interval; a new one starts fresh next time.
    /// - A counter that went backwards (reset, or wrapped) counts 0 for
    ///   that interval. The counters are 64-bit (NET_RT_IFLIST2), so a real
    ///   wrap doesn't happen; a 32-bit wrap can't be told from a reset, and
    ///   guessing wrong would show a 4 GB burst, so neither is guessed.
    /// - No time passed, time went back, or a gap over maxGapSecs: 0.
    /// - A rate above maxBytesPerSec is a bad reading: 0.
    public static func rates(prev: [String: Pair], now: [String: Pair], secs: Double) -> (down: Double, up: Double) {
        guard secs.isFinite, secs > 0, secs <= maxGapSecs else { return (0, 0) }
        var down = 0.0, up = 0.0
        for (name, c) in now {
            guard let p = prev[name] else { continue }
            down += one(p.rx, c.rx, secs)
            up += one(p.tx, c.tx, secs)
        }
        return (down, up)
    }

    private static func one(_ prev: UInt64, _ now: UInt64, _ secs: Double) -> Double {
        let r = Rates.perSecond(prev: prev, now: now, secs: secs)
        return r.isFinite && r <= maxBytesPerSec ? r : 0
    }
}
