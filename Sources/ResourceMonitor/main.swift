// Mecres Resource Monitor for Mac. Copyright (C) 2026 Mecres LLC. GNU AGPL 3.0.
import AppKit

// CI: check the parts that talk to macOS, without any window.
if CommandLine.arguments.contains("--self-test") {
    exit(SelfTest.run())
}

// One copy at a time: a second launch asks the first to show Activity.
if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
    DistributedNotificationCenter.default().postNotificationName(
        AppDelegate.showActivityNote, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // Menu bar app: no Dock icon.
app.run()
