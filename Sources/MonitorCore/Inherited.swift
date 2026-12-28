// Finds who started a program when the programs between them closed too fast
// to be seen (see Starters).
//
// A program gets a copy of its starter's settings (environment variables)
// and keeps it for good. Apps like editors, terminals and build tools add
// settings of their own, so a program that has lost its starter still
// carries the same ones as the other programs that app started.
//
// Settings can hold passwords. Only a fingerprint of each is kept: a 64-bit
// hash with a key made new at every start, in memory only. Nothing here is
// ever shown, logged, saved or sent.

/// The fingerprints of one process's own settings, sorted.
public struct SettingPrints: Equatable, Sendable {
    private let prints: [UInt64]

    init(_ all: Set<UInt64>) { prints = all.sorted() }
    public init() { prints = [] }

    public var count: Int { prints.count }

    func alike(_ other: SettingPrints) -> Int {
        var i = 0, j = 0, n = 0
        while i < prints.count, j < other.prints.count {
            let a = prints[i], b = other.prints[j]
            if a == b { n += 1 }
            if a <= b { i += 1 }
            if b <= a { j += 1 }
        }
        return n
    }
}

/// Makes fingerprints, leaving out the settings macOS and shells give everyone.
public struct Fingerprints: Sendable {
    private static let common: [String] = [
        // From launchd and the login session.
        "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "SSH_AUTH_SOCK", "COMMAND_MODE", "XPC_FLAGS", "XPC_SERVICE_NAME",
        "MALLOCNANOZONE", "MALLOCSPACEEFFICIENT", "OSLOGRATELIMIT", "__CF_USER_TEXT_ENCODING", "SECURITYSESSIONID", "DISPLAY",
        // What a shell makes for itself says nothing about the app.
        "_", "SHLVL", "PWD", "OLDPWD", "TERM", "COLORTERM", "LANG", "LC_ALL", "LC_CTYPE", "HOSTNAME", "EDITOR", "PS1", "PROMPT",
        "MANPATH", "INFOPATH", "HOMEBREW_PREFIX", "HOMEBREW_CELLAR", "HOMEBREW_REPOSITORY",
    ]
    private let key = UInt64.random(in: .min ... .max)
    private let names: Set<UInt64>

    public init() {
        let key = self.key
        names = Set(Fingerprints.common.map { name in
            let bytes = Array(name.utf8)
            return Fingerprints.name(key, bytes, 0..<bytes.count)
        })
    }

    /// Hashed where it is, without a copy.
    private static func name(_ key: UInt64, _ b: [UInt8], _ r: Range<Int>) -> UInt64 {
        var h = Hasher()
        h.combine(key)
        for i in r { h.combine(b[i] >= 97 && b[i] <= 122 ? b[i] - 32 : b[i]) }
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    /// `b`: what macOS gives for KERN_PROCARGS2, of which `count` bytes are
    /// filled: the number of arguments, the program's path, the arguments,
    /// then "NAME=value" texts. Each text ends with a zero and an empty one
    /// ends them all. Nil when macOS left the settings out.
    public func of(_ b: [UInt8], count: Int) -> SettingPrints? {
        let end = min(max(count, 0), b.count)
        guard end > 4 else { return nil }
        let args = Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
        guard args < 1 << 20 else { return nil }
        var at = 4
        func skipText() {
            while at < end, b[at] != 0 { at += 1 }
            at += 1
        }
        skipText()
        while at < end, b[at] == 0 { at += 1 }
        for _ in 0..<args {
            guard at < end else { return nil }
            skipText()
        }
        guard at < end, b[at] != 0 else { return nil }
        var out = Set<UInt64>()
        while at < end, b[at] != 0 {
            let from = at
            skipText()
            let to = min(at - 1, end)
            guard let eq = b[from..<to].firstIndex(of: 61), eq > from else { continue }
            let n = Fingerprints.name(key, b, from..<eq)
            if names.contains(n) { continue }
            var h = Hasher()
            h.combine(n)
            for i in (eq + 1)..<max(to, eq + 1) { h.combine(b[i]) }
            out.insert(UInt64(bitPattern: Int64(h.finalize())))
        }
        return SettingPrints(out)
    }
}

/// An app: the program macOS started, and all that came from it.
public struct AppTree {
    public var root: SettingPrints
    public var all: [SettingPrints]
    public init(root: SettingPrints, all: [SettingPrints]) { self.root = root; self.all = all }
}

public enum Inherited {
    /// Fewer alike than this could be chance.
    static let least = 3

    /// Which of these apps `lost` comes from. Nil unless exactly one fits well.
    public static func source(of lost: SettingPrints, among trees: [AppTree]) -> Int? {
        guard lost.count >= least else { return nil }
        var found: [(alike: Int, index: Int)] = []
        for (i, t) in trees.enumerated() {
            var best = 0
            for s in t.all {
                let n = s.alike(lost)
                // Most of what that program has, and at least half of what
                // the lost one has: a few settings alike aren't enough.
                if n >= least, n * 3 >= s.count * 2, n * 2 >= lost.count { best = max(best, n) }
            }
            // The app that adds these settings doesn't have them itself. One
            // that does only got them, like the lost one.
            if best > 0, t.root.alike(lost) * 2 < best { found.append((alike: best, index: i)) }
        }
        found.sort { $0.alike > $1.alike }
        guard let first = found.first else { return nil }
        if found.count > 1, found[1].alike * 2 > first.alike { return nil }
        return first.index
    }
}
