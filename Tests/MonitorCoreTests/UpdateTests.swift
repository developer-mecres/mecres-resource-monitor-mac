import XCTest
@testable import MonitorCore

final class UpdateTests: XCTestCase {
    // A made-up 32-byte key in base64, the size of an Ed25519 public key.
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    func testDefaultsAutoInstallOnBetaOff() {
        let s = Settings()
        XCTAssertTrue(s.autoUpdate)
        XCTAssertFalse(s.beta)
    }

    func testChannels() {
        XCTAssertEqual(UpdatePolicy.allowedChannels(beta: false), [])
        XCTAssertEqual(UpdatePolicy.allowedChannels(beta: true), ["beta"])
    }

    func testConfiguredNeedsARealKeyAndAGitHubFeed() {
        XCTAssertTrue(UpdatePolicy.isConfigured(publicKey: key, feedURL: UpdatePolicy.feedURL))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: "", feedURL: UpdatePolicy.feedURL))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: nil, feedURL: UpdatePolicy.feedURL))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: "__SPARKLE_PUBLIC_KEY__", feedURL: UpdatePolicy.feedURL))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: Data(count: 16).base64EncodedString(), feedURL: UpdatePolicy.feedURL))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: key, feedURL: nil))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: key, feedURL: "http://raw.githubusercontent.com/a.xml"))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: key, feedURL: "https://example.com/appcast.xml"))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: key, feedURL: "https://raw.githubusercontent.com.evil.com/a.xml"))
    }

    func testFeedIsOnTheAppcastBranch() {
        XCTAssertTrue(UpdatePolicy.feedURL.hasPrefix("https://raw.githubusercontent.com/developer-mecres/mecres-resource-monitor-mac/appcast/"))
    }

    func testReleaseTags() {
        XCTAssertEqual(UpdatePolicy.releaseVersion(fromTag: "v2026.12.21")?.bundleVersion, "2026122100")
        XCTAssertEqual(UpdatePolicy.releaseVersion(fromTag: "v2026.12.21.2")?.bundleVersion, "2026122102")
        XCTAssertEqual(UpdatePolicy.releaseVersion(fromTag: "v2026.12.21.2")?.display, "2026.12.21")
        for bad in ["2026.12.21", "v2026.12.21-beta", "v2026.1.21", "v2026.12.21.100", "v2026.12.21.", "v2026.12.21;rm",
                    "v2026.13.01", "v", "vabc", "v2026.12.21.2.1"] {
            XCTAssertNil(UpdatePolicy.releaseVersion(fromTag: bad), bad)
        }
    }

    func testBundleVersionsAlwaysIncrease() {
        // Sparkle compares CFBundleVersion, so a later build must be bigger.
        let tags = ["v2026.12.19", "v2026.12.19.1", "v2026.12.19.9", "v2026.12.20", "v2027.01.01"]
        let numbers = tags.compactMap { UpdatePolicy.releaseVersion(fromTag: $0).flatMap { Int($0.bundleVersion) } }
        XCTAssertEqual(numbers.count, tags.count)
        XCTAssertEqual(numbers, numbers.sorted())
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }
}
