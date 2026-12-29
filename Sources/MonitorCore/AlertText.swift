// Alert texts as the app shows them, in the user's language.
//
// The Activity log keeps each alert's title and details as the English
// sentence (lines from older versions too), because Chart.swift and
// Activity.swift read amounts and drive names back out of them. The parts
// that fill a sentence (sizes, times, counts, app names) are already in the
// user's language when the alert is made. When an alert is shown, its
// English sentence is matched against the patterns below and the
// translation is filled with the same parts. Text that matches no pattern
// (a name, a number) is shown as it is.
//
// Pure functions of immutable data: safe from any thread.

public enum AlertText {
    // Titles. Alerts.swift and Episode.swift fill these with L10n.fill.
    public static let memoryTitle = N_("Memory use is {0}, over your {1}% limit")
    public static let cpuTitle = N_("CPU above {0}% for 1 minute")
    public static let storageTitle = N_("{0} is {1} full")
    public static let memSpikeTitle = N_("Free RAM fell by {0} in 1 minute")
    public static let cpuSpikeTitle = N_("CPU jumped by 50 points and stayed up")
    public static let spikeTitle = N_("{0} grew by {1} in {2}")

    // Detail values.
    public static let swapGrew = N_("{0}, grew by {1}")
    public static let likelyMemory = N_("Likely {0}: its memory use grew by {1}")
    public static let neededMemory = N_("macOS needed more memory than was free")
    public static let unknownApp = N_("Unknown app")
    public static let notFoundYet = N_("Not found yet")
    public static let inARow = N_("{0} in a row")
    public static let volumeFree = N_("{0}, {1} free")
    public static let wrote = N_("{0}, wrote {1} in this time")
    public static let howWeKnow = N_("From how much each app wrote during this time. Naming the exact app needs Endpoint Security permission")
    public static let noFolder = N_("Couldn't name the folder")

    static let titles: [AlertKind: [String]] = [
        .memory: [memoryTitle], .cpu: [cpuTitle], .storage: [storageTitle],
        .memorySpike: [memSpikeTitle], .cpuSpike: [cpuSpikeTitle], .storageSpike: [spikeTitle],
    ]

    static let values: [String] = [
        swapGrew, likelyMemory, neededMemory, unknownApp, notFoundYet, inARow, volumeFree, wrote, howWeKnow, noFolder,
    ]

    /// An alert's title, translated.
    public static func title(_ kind: AlertKind, _ text: String) -> String {
        show(text, titles[kind] ?? [])
    }

    /// A detail's label ("Free RAM"), translated.
    public static func label(_ l: String) -> String {
        switch l {
        case "Free": return LC("free space\u{4}Free")
        case "Now": return LC("right now\u{4}Now")
        // Detail labels; the extractor finds them here.
        case "Free RAM": return L("Free RAM")
        case "In use": return L("In use")
        case "Volume": return L("Volume")
        case "Total": return L("Total")
        case "Free RAM now": return L("Free RAM now")
        case "Cause": return L("Cause")
        case "Because of": return L("Because of")
        case "Folder": return L("Folder")
        case "Written by": return L("Written by")
        case "Likely written by": return L("Likely written by")
        case "Also writing": return L("Also writing")
        case "How we know": return L("How we know")
        case "Spikes": return L("Spikes")
        case "Used most": return L("Used most")
        case "Grew most": return L("Grew most")
        case "Uses most": return L("Uses most")
        default: return l
        }
    }

    /// A detail's value, translated where it is one of our sentences.
    public static func value(_ v: String) -> String {
        show(v, values)
    }

    /// The translation of the first pattern that text is, filled with the
    /// same parts; text itself when it is none of them.
    public static func show(_ text: String, _ patterns: [String]) -> String {
        for p in patterns {
            guard let found = parts(p, text) else { continue }
            if found.isEmpty { return L(p) }
            return L10n.fill(L(p), found.map { $0 as Any })
        }
        return text
    }

    /// The parts of text that fill {0}, {1} ... of the English pattern, by
    /// placeholder number, or nil when text isn't that pattern filled in.
    /// Each part has at least one character. An earlier part takes the
    /// longest text that still lets the rest match, since a name comes first
    /// and may itself hold the words that follow it.
    public static func parts(_ pattern: String, _ text: String) -> [String]? {
        var lits: [[Character]] = [[]]
        var order: [Int] = []
        let p = Array(pattern)
        var i = 0
        while i < p.count {
            let c = p[i]
            if c == "{", i + 1 < p.count, p[i + 1] == "{" { lits[lits.count - 1].append("{"); i += 2; continue }
            if c == "}", i + 1 < p.count, p[i + 1] == "}" { lits[lits.count - 1].append("}"); i += 2; continue }
            if c == "{" {
                var j = i + 1
                var digits = ""
                while j < p.count, p[j].isASCII, p[j].isNumber { digits.append(p[j]); j += 1 }
                if !digits.isEmpty, j < p.count, p[j] == "}", let n = Int(digits), n < 10 {
                    order.append(n)
                    lits.append([])
                    i = j + 1
                    continue
                }
            }
            lits[lits.count - 1].append(c)
            i += 1
        }
        let t = Array(text)
        if order.isEmpty { return t == lits[0] ? [] : nil }
        guard t.count >= lits[0].count, Array(t[0..<lits[0].count]) == lits[0] else { return nil }
        var found = [String](repeating: "", count: order.count)

        // Part k starts at pos and is followed by literal k + 1.
        func match(_ k: Int, _ pos: Int) -> Bool {
            let lit = lits[k + 1]
            if k == order.count - 1 {
                let end = t.count - lit.count
                guard end > pos, Array(t[end..<t.count]) == lit else { return false }
                found[k] = String(t[pos..<end])
                return true
            }
            // Two parts side by side can't be told apart.
            guard !lit.isEmpty else { return false }
            var s = t.count - lit.count
            while s > pos {
                if Array(t[s..<(s + lit.count)]) == lit {
                    found[k] = String(t[pos..<s])
                    if match(k + 1, s + lit.count) { return true }
                }
                s -= 1
            }
            return false
        }

        guard match(0, lits[0].count) else { return nil }
        var out = [String](repeating: "", count: (order.max() ?? 0) + 1)
        for (k, n) in order.enumerated() { out[n] = found[k] }
        return out
    }
}
