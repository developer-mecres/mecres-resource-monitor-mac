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
- An Activity screen shows, for disk, memory, CPU and network, which app took how
  much over the last hour, day or week, with every alert under the graph;
  clicking a notification opens it.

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

On first run the app asks how you want to see your numbers: **Desktop
widget**, **Menu bar readout** or **Floating sidebar**. Then the main window
opens. It has the screens from the mockup on the left: Overview, Activity,
Memory, CPU, Network, Disks, Display, Settings, Help and support, and About.
macOS also asks whether the app may send notifications; say Allow so alerts
can pop up.

After that the app lives in the menu bar (a gauge icon with the CPU number).
Click it for the menu: **Open Mecres Resource Monitor**, **Help and
support**, **About** and **Exit** (the widget and sidebar have the same
right-click menu); everything else is in the main window. Clicking an alert
notification opens Activity on that alert. Opening the app again from
Finder or Launchpad also brings up the main window; at login it starts
quietly in the menu bar.

To keep it, drag `build/Mecres Resource Monitor.app` into Applications.
**Open at login** is on by default (System Settings > General > Login Items).

`scripts/make-app.sh --universal` builds for both Apple silicon and Intel;
that needs full Xcode, not only the command line tools.

### The screens (21 Dec changes)

- **Disks**: every drive with its **Monitor** tick box (moved here from
  Settings). Click a drive to see its folders by size, biggest first, in
  rows with alternating colours. Double-click a folder to open it, **Back**
  goes up, **Show in Finder** reveals it. Sizes are added up in the
  background (the space each file takes on disk) and shown as they come in;
  leaving the screen or picking another drive stops it. The scan stays on
  the drive, never follows a link, counts an app as one item, and marks a
  row "Some folders couldn't be read" when macOS refused some of it.
- **Memory**: the number on top, and every app under it by memory, biggest
  first (the graphs are on the Activity screen). A browser's helper processes are one row (open it to see
  them), everything macOS runs itself is one **Mac operating system** row,
  and a vendor's background service (TeamViewer, LogMeIn and the like) joins
  its app. A background program (a build tool, a script) goes under the app
  that started it, even after a command in between has closed or was too quick to be seen; one with its
  own window keeps its row and says who started it. A program counts as macOS only if it's in macOS's sealed folders
  or carries Apple's own signature (checked in the background, on this Mac
  only). Other users' processes have no memory number without admin rights.
- **CPU**: every process, not grouped, by CPU in whole percent of the whole
  Mac. **Show all processes** (off by default) also lists those at 1% or less.
- On both lists: **End task** (asks the app to quit), **Kill process**
  (Delete key) and **Kill process tree** (Shift-Delete), as buttons or from
  the right-click menu. First a warning lists the windows that may lose
  unsaved work ("Window title - app"; without Screen Recording permission
  macOS hides window titles, so only the app is named), with **Don't show
  this again** (Settings > Processes turns it back on). The app refuses to
  end macOS's own processes or itself, checks right before each signal that
  the process is still the one you picked, and says "Mac needs admin rights
  to end this process" for other users' processes. It never asks for admin
  rights.
- **Activity**: a tab each for Disk, Memory, CPU and Network, with a graph of growing
  layers, one colour per app (see `docs/ACTIVITY-GRAPH.md`), over the last
  hour, 24 hours or 7 days; a drive drop-down on Disk when alerts name two
  drives or more;
  a suggestion under each alert's details (for a storage spike that couldn't
  name the folder or app: how to turn on Full Disk Access, with a button).
- **GPU and temperature** (Settings > More to show, both off by default):
  GPU adds a GPU screen, a GPU graph on Overview and GPU in the widget,
  sidebar and menu bar readout. Temperature adds a graph on Overview and the
  temperature in the widget, sidebar, menu bar readout and menu bar icon.
  macOS has no public temperature API, so it reads the CPU die sensors the
  way tools like Stats do; a Mac that doesn't report one says so in Settings.
  They are read only while turned on and on screen.

### Seeing folders that macOS protects

Storage spike alerts name the folder from file system events. macOS hides
events in protected places (Mail, Messages, some Library folders) unless you
give the app Full Disk Access in System Settings > Privacy & Security. Without
it the alert still fires and says it couldn't name the folder.

### Where it keeps data

`~/Library/Application Support/Mecres/ResourceMonitor/`

- `settings.json.bak`: the last good copy of the settings.
- `outbox/`: feedback and support requests you sent that wait for a
  connection, deleted once they arrive (docs/TELEMETRY.md).
- `settings.json`: every setting (the same ones as the Settings and
  Display screens). **Open the settings file** on the Settings screen opens it; the app picks up your changes within one refresh. A value it can't
  read is reset to its default; the rest are kept.
- `activity.jsonl`: the alert history (newest 2,000 alerts, at most 90 days).
- `usage.json`: what each app used over the last 7 days, for the Activity
  graphs. App names in it never leave the Mac.

To reset the app, quit it and delete that folder.

## Updates

The app updates itself with [Sparkle](https://sparkle-project.org) from
GitHub only: the update feed (`appcast.xml`) is on this repo's `appcast`
branch and the zips are GitHub Releases. Sparkle checks once a day and
installs a new version only if its EdDSA signature matches the public key
built into the app.

- **Install updates automatically** (on by default): Sparkle downloads and
  installs by itself. Off: it shows the new version and asks.
- **Get beta versions** (off by default): also offers pre-releases. Turning it
  off never moves anyone back to an older version; they get the next stable one.
- Offline, a scheduled check fails quietly and the next one comes at the
  usual time; Sparkle never installs a partial or unsigned download.
- **Check for updates** checks now. In a copy built without the key (any
  local build) the updater is off and the button opens the releases page.

To ship a version: push a tag such as `v2026.12.21` (`v2026.12.21.2` for a
second build that day). `release.yml` scans with Semgrep, tests, builds and
makes a draft release with the zip. Publish the draft on GitHub (tick
"Set as a pre-release" for a beta); `appcast.yml` then signs the zip and adds
it to the feed.

One-time setup, on a Mac (not done yet):

1. Get Sparkle's tools: `swift package resolve`, then the `generate_keys` tool
   is in `.build/artifacts/.../bin/`. Run it once; it saves the private key in
   your login keychain and prints the public key.
2. Repo **Settings > Secrets and variables > Actions**: add the public key as
   the variable `SPARKLE_PUBLIC_KEY`, and the private key
   (`generate_keys -x private-key.txt`, then delete that file) as the secret
   `SPARKLE_PRIVATE_KEY`. Keep a backup of the private key: without it,
   copies already installed can never be updated again.
3. Make the repo public. While it is private, the feed and the zips give
   404 to everyone else, so no one's copy can update.
4. For people other than you, sign the app with a Developer ID and notarize
   it (needs an Apple Developer account). Without that, macOS blocks the
   first download. Updates after that are checked by Sparkle's signature.

Sparkle adds about 3 MB to the app.

## Crash reports and usage data

The app can send crash reports to Sentry and usage events to PostHog, only
while **Share usage and diagnostic data** is on (on by default, except in
the EU and UK, where the app asks once). It never sends file, folder or app
names, anything you type, or personal or financial information. Turning it
off drops queued events, deletes waiting crash reports and the random
install id. Details: `docs/TELEMETRY.md`.

The keys are not in the code. Builds read them from the environment
(`SENTRY_DSN`, `POSTHOG_KEY`, optional `POSTHOG_HOST`); CI reads them from
GitHub Actions secrets of the same names (Settings > Secrets and variables >
Actions). A local build can take them from a file in the home folder and is
marked `internal` (docs/TELEMETRY.md, Local builds). A build without keys
sends nothing and works normally. In PostHog,
also turn on "Discard client IP data" in the project settings.

## Project layout

- `Sources/MonitorCore`: all the logic (alerts, spike detection, settings,
  consent, version choice, Activity log, telemetry filter), with no AppKit.
  `swift test` runs its unit tests.
- `Sources/ResourceMonitor`: the app (sampler, folder watcher, menu bar
  item, widget and sidebar, Activity window, notifications).
- `.github/workflows`: CI build and tests on macOS, and the Semgrep scan.

## Not built yet

See `REVIEW.md`. In short: the update keys (see Updates), naming the app behind a storage spike (needs Apple's Endpoint Security
approval), the review links on the rating prompt, and Developer ID signing
and notarization for releases.
