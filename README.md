# Mecres Resource Monitor for Mac

A small, fast menu bar app that shows free memory, CPU, network and disk use,
and warns you when a folder suddenly grows (for example 1 GB in 30 seconds).

- Native Swift and AppKit. No Electron, no browser engine, no Dock icon.
- Three ways to show the numbers: a desktop widget, a menu bar readout (one
  or two numbers you pick), or a floating sidebar on a screen edge. macOS has
  no public way to reserve screen space, so the sidebar floats on top of
  other windows instead of pushing them aside.
- Alerts for memory above 80%, CPU above 90% and storage above 90% (all on by
  default and adjustable), plus storage spike alerts (on), memory and CPU
  spike alerts (off by default). There are no network alerts.
- An Activity window lists every alert; clicking a notification opens it.

License: GNU Affero General Public License v3.0 (AGPL-3.0). See LICENSE.

## Build and run

You need macOS 13 Ventura or later.

1. Install Xcode from the App Store, or just the command line tools:
   `xcode-select --install`.
2. In Terminal:

   ```bash
   git clone https://github.com/developer-mecres/mecres-resource-monitor-mac.git
   cd mecres-resource-monitor-mac
   swift test
   scripts/make-app.sh
   open "build/Mecres Resource Monitor.app"
   ```

The app appears in the menu bar (a gauge icon with the CPU number). Click it
for the menu. The first time, macOS asks whether the app may send
notifications; say Allow so alerts can pop up.

To keep it, drag `build/Mecres Resource Monitor.app` into Applications.
**Open at login** is on by default (System Settings > General > Login Items).

`scripts/make-app.sh --universal` builds for both Apple silicon and Intel;
that needs full Xcode, not only the command line tools.

### Seeing folders that macOS protects

Storage spike alerts name the folder from file system events. macOS hides
events in protected places (Mail, Messages, some Library folders) unless you
give the app Full Disk Access in System Settings > Privacy & Security. Without
it the alert still fires and says it couldn't name the folder.

### Where it keeps data

`~/Library/Application Support/Mecres/ResourceMonitor/`

- `settings.json`: every setting. **Edit all settings...** in the menu opens
  it; the app picks up your changes within one refresh. A value it can't
  read is reset to its default; the rest are kept.
- `activity.jsonl`: the alert history (newest 2,000 alerts, at most 90 days).

To reset the app, quit it and delete that folder.

## Project layout

- `Sources/MonitorCore`: all the logic (alerts, spike detection, settings,
  consent, version choice, Activity log, telemetry filter), with no AppKit.
  `swift test` runs its unit tests.
- `Sources/ResourceMonitor`: the app (sampler, folder watcher, menu bar
  item, widget and sidebar, Activity window, notifications).
- `.github/workflows`: CI build and tests on macOS, and the Semgrep scan.

## Not built yet

See `REVIEW.md`. In short: Sparkle auto-update, Sentry and PostHog sending,
naming the app behind a storage spike (needs Apple's Endpoint Security
approval), the full Settings and Overview screens from the mockup (settings
are in the menu and `settings.json` for now), the rating prompt, and
Developer ID signing and notarization for releases.
