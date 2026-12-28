// Mecres Resource Monitor for Mac. Copyright (C) 2026 Mecres LLC. GNU AGPL 3.0.
import AppKit

// Started by the self-test as a program to look at: does nothing for a while.
if CommandLine.arguments.last == "--self-test-wait" {
    sleep(30)
    exit(0)
}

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

/// AppKit catches exceptions thrown while it handles a click or a key and
/// only logs them. They are bugs, so they are reported too, once per run.
final class MonitorApplication: NSApplication {
    private var told = false

    override func reportException(_ exception: NSException) {
        if !told { CrashCapture.writeCaught(exception) }
        told = true
        super.reportException(exception)
    }
}

let app = MonitorApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // Menu bar app: no Dock icon.
app.run()
