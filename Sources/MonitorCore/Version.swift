import Foundation

// Version numbers (YYYY.MM.DD with an optional same-day build number) and
// the choice of which GitHub release to install.

public struct Version: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int
    public var build: Int

    /// Accepts "2026.12.19", "2026.12.19.3", "v2026.12.19" and ignores a
    /// "-beta" suffix (GitHub's pre-release flag decides the channel).
    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespaces))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let core = s.split(whereSeparator: { $0 == "-" || $0 == "+" }).first ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard (3...4).contains(parts.count),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (2000...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        var b = 0
        if parts.count == 4 {
            guard let v = Int(parts[3]), v >= 0, v <= 99 else { return nil }
            b = v
        }
        year = y; month = m; day = d; build = b
    }

    /// Shown to users: "2026.12.19".
    public var display: String { String(format: "%d.%02d.%02d", year, month, day) }
    public var description: String { "\(display).\(build)" }

    /// CFBundleVersion form, YYYYMMDDNN: always increases, as Sparkle needs.
    public var bundleVersion: String { String(format: "%d%02d%02d%02d", year, month, day, build) }

    public static func < (a: Version, b: Version) -> Bool {
        (a.year, a.month, a.day, a.build) < (b.year, b.month, b.day, b.build)
    }
}

public struct Release: Equatable, Sendable {
    public var tag: String
    public var prerelease: Bool
    public var draft: Bool
    public init(tag: String, prerelease: Bool, draft: Bool = false) {
        self.tag = tag; self.prerelease = prerelease; self.draft = draft
    }
}

/// The release to update to, or nil when up to date. Beta users also get
/// pre-releases; everyone else gets full releases only.
public func chooseUpdate(current: Version, releases: [Release], beta: Bool) -> Release? {
    releases
        .filter { !$0.draft && (beta || !$0.prerelease) }
        .compactMap { r in Version(r.tag).map { ($0, r) } }
        .filter { $0.0 > current }
        .max { $0.0 < $1.0 }?.1
}
