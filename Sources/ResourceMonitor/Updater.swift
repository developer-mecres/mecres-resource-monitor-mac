// Automatic updates with Sparkle, from the appcast on GitHub.
//
// Sparkle checks once a day, downloads the zip from GitHub Releases, checks
// its EdDSA signature against SUPublicEDKey and installs it. The two
// switches: "Install updates automatically" (on by default) lets Sparkle
// download and install without asking; off, it shows the update and asks.
// "Get beta versions" (off by default) adds the beta channel, which the
// release workflow gives to GitHub pre-releases.
//
// Offline and interrupted updates are Sparkle's: it downloads into its own
// temporary folder, checks the EdDSA signature (and the zip's code
// signature) before installing, and drops a partial or unsigned download.
// The app never installs anything itself and adds no retry loop: a
// scheduled check that fails offline is silent and the next one comes at
// the usual time (SUScheduledCheckInterval, once a day); "Check for updates"
// shows Sparkle's one error window, which has a Cancel button while it
// checks. All of Sparkle's network work is off the main thread.

import AppKit
import MonitorCore
import os
@preconcurrency import Sparkle

@MainActor
final class Updater: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    /// Read by Sparkle's delegate call, which may come from any thread.
    private let beta = OSAllocatedUnfairLock(initialState: false)
    /// False for builds made without the signing key (local builds).
    let isSetUp: Bool

    override init() {
        let info = Bundle.main.infoDictionary
        isSetUp = UpdatePolicy.isConfigured(publicKey: info?["SUPublicEDKey"] as? String,
                                            feedURL: info?["SUFeedURL"] as? String)
        super.init()
    }

    /// Starts Sparkle once, if this build can be updated.
    func start(_ cfg: Settings) {
        beta.withLock { $0 = cfg.beta }
        guard isSetUp, controller == nil else { return }
        let c = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller = c
        apply(cfg)
        c.startUpdater()
    }

    /// Called whenever the settings change.
    func apply(_ cfg: Settings) {
        beta.withLock { $0 = cfg.beta }
        guard let u = controller?.updater else { return }
        if !u.automaticallyChecksForUpdates { u.automaticallyChecksForUpdates = true }
        if u.automaticallyDownloadsUpdates != cfg.autoUpdate { u.automaticallyDownloadsUpdates = cfg.autoUpdate }
    }

    var canCheck: Bool { controller != nil }

    func checkNow() {
        NSApp.activate(ignoringOtherApps: true) // A menu bar app: bring Sparkle's window to the front.
        controller?.checkForUpdates(nil)
    }

    // MARK: SPUUpdaterDelegate

    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UpdatePolicy.allowedChannels(beta: beta.withLock { $0 })
    }

    /// Pins the feed to the one built in: Sparkle would otherwise also take
    /// a feed address saved in the app's preferences (an old Sparkle
    /// feature), which anyone with access to this account could change.
    /// Updates still have to carry the EdDSA signature either way.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UpdatePolicy.feedURL
    }
}
