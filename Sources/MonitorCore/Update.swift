import Foundation

// Rules for automatic updates. Sparkle does the checking, downloading,
// EdDSA signature check and install; these are the decisions around it,
// kept here so they are unit tested.

public enum UpdatePolicy {
    /// Sparkle channel for GitHub pre-releases.
    public static let betaChannel = "beta"

    /// The appcast lives on its own branch, so releases don't touch main.
    public static let feedURL = "https://raw.githubusercontent.com/developer-mecres/mecres-resource-monitor-mac/appcast/appcast.xml"

    /// Beta users see items on the beta channel as well as stable ones.
    /// Everyone sees stable items (those with no channel).
    public static func allowedChannels(beta: Bool) -> Set<String> {
        beta ? [betaChannel] : []
    }

    /// Sparkle only installs updates signed with the private key that
    /// matches this public key. A build made without the key (a local build,
    /// or before the key is set up) can't update itself, so the updater
    /// isn't started and "Check for updates" opens the releases page.
    public static func isConfigured(publicKey: String?, feedURL: String?) -> Bool {
        guard let k = publicKey?.trimmingCharacters(in: .whitespaces),
              let d = Data(base64Encoded: k), d.count == 32 else { return false } // Ed25519 public key
        guard let f = feedURL, let u = URL(string: f), u.scheme == "https",
              let host = u.host, host == "raw.githubusercontent.com" || host == "github.com" else { return false }
        return true
    }

    /// A release tag must be exactly "v2026.12.21" or "v2026.12.21.2" (build 0-99).
    /// The release workflow refuses any other tag.
    public static func releaseVersion(fromTag tag: String) -> Version? {
        guard tag.hasPrefix("v"),
              tag.dropFirst().allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let v = Version(tag) else { return nil }
        let parts = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.count == 3 || (1...2).contains(parts[3].count) else { return nil }
        return v
    }
}
