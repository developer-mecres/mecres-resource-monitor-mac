// Usage events are filtered here before anything can leave the Mac. Only
// allow-listed events and keys pass, and every text value is checked, so a
// path, a name, an email, a card-like number or free text can never be sent.

public enum TelemetryValue: Equatable, Sendable {
    case bool(Bool), num(Double), text(String)
}

public struct TelemetryEvent: Equatable, Sendable {
    public var name: String
    public var props: [String: TelemetryValue]
    public init(name: String, props: [String: TelemetryValue]) { self.name = name; self.props = props }
}

public enum Telemetry {
    public static let allowedEvents: Set<String> = [
        "app_opened", "session_ended", "screen_viewed", "display_mode_chosen", "readout_metrics_picked",
        "refresh_rate_set", "alert_switch_changed", "alert_shown", "alert_clicked", "activity_opened",
        "update_installed", "update_failed", "rating_answered", "review_link_clicked", "feedback_sent", "self_usage",
    ]
    public static let allowedKeys: Set<String> = [
        "screen", "mode", "metrics", "refresh_secs", "alert", "enabled", "kind", "channel", "from_version",
        "to_version", "answer", "site", "self_mem_mb", "self_cpu_pct",
    ]

    public static func filter(_ ev: TelemetryEvent) -> TelemetryEvent? {
        guard allowedEvents.contains(ev.name) else { return nil }
        var props: [String: TelemetryValue] = [:]
        for (k, v) in ev.props where allowedKeys.contains(k) {
            switch v {
            case .text(let t) where !safeText(t): continue
            case .num(let n) where !n.isFinite: continue
            default: props[k] = v
            }
        }
        return TelemetryEvent(name: ev.name, props: props)
    }

    static func safeText(_ t: String) -> Bool {
        guard !t.isEmpty, t.utf8.count <= 40 else { return false }
        var run = 0
        for c in t.unicodeScalars {
            let ok = (c.value < 128) && (CharacterSetASCII.isAlnum(c) || ".-_,".unicodeScalars.contains(c))
            guard ok else { return false }
            if c.value >= 48 && c.value <= 57 {
                run += 1
                if run >= 6 { return false }
            } else {
                run = 0
            }
        }
        return true
    }
}

enum CharacterSetASCII {
    static func isAlnum(_ c: Unicode.Scalar) -> Bool {
        (48...57).contains(c.value) || (65...90).contains(c.value) || (97...122).contains(c.value)
    }
}
