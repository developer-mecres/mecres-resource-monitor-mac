# Code review: Mecres Resource Monitor for Mac

Review date: 19 Dec 2026. Reviewed: the whole repository at the commit
before "Add REVIEW.md". Order of review, as asked: functionality and edge
cases first, then workflow, thread safety and race conditions, security,
and efficiency. Every finding marked **Fixed** is fixed in this repository.

## How it was checked

| Check | Where | Result |
|---|---|---|
| Unit tests, core logic (`swift test`) | GitHub Actions, macOS | 31 tests pass |
| Build with strict concurrency checking | GitHub Actions, macOS | Builds with no warnings |
| Universal app bundle (Apple silicon + Intel) | GitHub Actions, macOS | Builds; the app is about 1.4 MB |
| Smoke test: start the app, keep it running 10 s | GitHub Actions, macOS | Stays up; 11.8 MB memory (physical footprint, the number Activity Monitor shows), 0.23 s CPU in 10 s |
| Semgrep (Swift, secrets, GitHub Actions rules), blocks on high risk | GitHub Actions | No findings |

**Not checked yet:** nobody has clicked through the app on a real Mac. The
smoke test proves it starts and stays up, not that every window looks right.
See "Edge cases not verified" at the end.

## Thread safety and race conditions

- Every class except the folder watcher is `@MainActor`, and the package
  builds with Swift's strict concurrency checking, so the compiler rejects
  any unprotected sharing between threads.
- The folder watcher keeps its state on one private serial queue. FSEvents
  calls back on that same queue, and results go to the main actor as
  plain values (`[Growth]`, which is `Sendable`). It is the one class marked
  `@unchecked Sendable`, with the reason written next to it.
- Alert, spike and settings logic are value types (structs) owned by the
  main actor: nothing to lock, nothing to race.
- Notification delegate callbacks arrive off the main thread; they copy the
  alert id out and hop to the main actor before touching anything.

## Findings

| # | Area | Finding | Status |
|---|---|---|---|
| 1 | Build | The first push didn't compile (a variable was named `internal`, a Swift keyword). | **Fixed**; CI now builds and tests every push. |
| 2 | Edge case | `/` is the sealed, read-only system volume on macOS 11 and later, so the main disk would have been skipped as read-only. | **Fixed**: `/` is always kept; other read-only volumes (installer disk images) are skipped. |
| 3 | Edge case | A disk that stays above 90% full alerted at every login. | **Fixed**: a storage-full alert for the same volume inside 24 hours is skipped (tested). |
| 4 | Edge case | Activity entries dated in the future would sit at the top forever. | **Fixed**: entries more than a day ahead are dropped (tested). |
| 5 | Edge case | One bad value in `settings.json` reset every setting. | **Fixed** (first version): each field is read on its own (tested). |
| 6 | Edge case | Mac disks are case-insensitive by default, so an ignored folder typed as `~/downloads` wouldn't match `~/Downloads`. | **Fixed** (first version): folder matching ignores case (tested). |
| 7 | Edge case | CPU tick counters are 32-bit and wrap after weeks of uptime. | **Fixed** (first version): wrapping subtraction gives the right value across a wrap. |
| 8 | Edge case | Time Machine local snapshots and purgeable space make "free space" jump. | **Fixed** (first version): free space is "available for important usage", the number Finder shows, so snapshots don't look like sudden growth. |
| 9 | Edge case | VPN tunnels and AirDrop interfaces double count network traffic. | **Fixed** (first version): those interfaces are skipped; only interfaces present in both readings count. |
| 10 | Edge case | Sleep, a clock change, or a display being unplugged. | **Fixed**: history resets after a gap; rates restart after wake; a widget left off screen moves back to the default corner. |
| 11 | Edge case | Running the binary outside an .app bundle would crash the notification center. | **Fixed** (first version): notifications are simply off then. |
| 12 | Functionality | The first CPU and network numbers were 0 for one refresh. | **Fixed**: a first reading at start, the first tick half a second later. |
| 13 | Functionality | If notifications were turned on later in System Settings, the menu kept saying they were off. | **Fixed**: the permission is re-read each time the menu opens. |
| 14 | Functionality | Control-Option-Command-M toggled click-through when the widget wasn't shown. | **Fixed**: it only acts in widget mode. |
| 15 | Functionality | The floating sidebar showed on top of full-screen videos and games. | **Fixed**: the sidebar stays out of full-screen spaces; the widget may still show there, as asked. |
| 16 | Efficiency | The folder watcher counted the app's own file writes and woke up for every first event. | **Fixed**: our own writes are ignored, and events are gathered for one second before handling. |
| 17 | Efficiency | Matching each event to its volume lowercased every mount path every time. | **Fixed**: done once when the volume list changes. |
| 18 | Efficiency | The data folder path was worked out, and the folder created, on every tick. | **Fixed**: worked out once. |
| 19 | Efficiency | The Activity file grew without limit between restarts. | **Fixed**: rewritten from memory when well past 2,000 entries. |
| 20 | Efficiency | `mach_host_self()` adds a port reference on every call. | **Fixed** (first version): fetched once. |
| 21 | Security | Links. | **Checked**: only fixed `https://` links built into the app are opened. |
| 22 | Security | Data leaving the Mac. | **Checked**: only crash reports (Sentry) and usage events (PostHog), only while sharing is allowed and keys are built in. Every event passes the allow-list twice; crash text is scrubbed (tested). Ephemeral HTTPS session, no cookies or cache. |
| 23 | Security | Files. | **Checked**: writes only to `~/Library/Application Support/Mecres/ResourceMonitor`; file sizes are read with `lstat`, so a symlink is never followed. |
| 28 | Functionality (same gap Arif found on Windows, 20 Dec) | No main window with the mockup's screens, no way to reach one from the menu bar, and no question about how to show the numbers. | **Fixed**: a main window with all ten screens (Overview, Activity, Memory, CPU, Network, Disks, Display, Settings, Help and support, About), opened at launch (not at login), from the menu, from a notification and when the app is opened again in Finder. First run asks for the display mode; the choices also sit at the top of the menu. |
| 24 | Known limit | macOS has no public way to reserve a screen edge, so the sidebar floats over other windows instead of pushing them aside. | Open, by design. |
| 25 | Known limit | A spike can name the folder but not the app that wrote it. Naming the app needs Apple's Endpoint Security entitlement, which Apple must approve. | Open. |
| 26 | Known limit | Without Full Disk Access, macOS hides file events in protected folders (Mail, Messages). The alert still fires and says it couldn't name the folder. | Open, by design. |
| 27 | Known limit | Two APFS volumes in one container share free space, so one write could show as a drop on both. | Open: needs checking on a Mac with two volumes in one container. |

## Edge cases covered by tests

Settings: corrupt, empty and non-object JSON, unknown fields, one bad field,
out-of-range numbers, duplicate metrics, more than two menu bar metrics,
round trip, data-sending rules. Alerts: exactly at the limit, fire once and
re-arm, cool-down, CPU held for a minute, sleep gap, spikes off by default,
memory spike, pausing, zero totals. Storage spikes: naming the folder, the
same drop not firing twice, below the limit, no evidence to name a folder,
ignored folders without case, drops outside the window, the off switch,
path helpers. Consent: EU, UK, India, Switzerland, missing values. Versions:
`v` prefix, build numbers, beta suffix, invalid dates, drafts and
pre-releases. Activity log: broken lines, newlines inside values, retention,
future dates, repeat storage alerts, ids. Telemetry: paths, card-like
numbers, NaN, unknown events.

## Edge cases not verified (need a real Mac)

1. How the main window's ten screens look in light and dark mode, and
   Tab moving between controls. How the widget and sidebar look on a 13-inch MacBook, a 4K or 5K display
   and a 1080p external display, and with the menu bar set to auto-hide.
2. The menu bar readout when the menu bar is crowded (on MacBooks with a
   notch, macOS hides items that don't fit).
3. Notifications with Focus on, and clicking one from Notification Center.
4. Open at login after moving the app to Applications.
5. A real spike, for example copying a 2 GB file into Downloads.
6. The EU/UK consent question (set Region to Germany to see it).
7. Folder watcher CPU use during heavy disk work (a large build, Spotlight
   indexing); FSEvents watches the whole disk.
8. Unplugging and replugging external displays and drives while it runs.

## Not built yet

- Sparkle auto-update. The two update switches on the About screen are
  stored but don't do anything yet; "Check for updates" opens the Releases page.
- Sentry and PostHog keys. Sending is built (see `docs/TELEMETRY.md`) but
  sends nothing until the `SENTRY_DSN` and `POSTHOG_KEY` secrets are added;
  real delivery to Sentry and PostHog hasn't been tested yet.
- Naming the app behind a spike (Endpoint Security).
- The TrustRadius and Capterra review links on the "Liking Mecres Resource
  Monitor so far?" prompt (the thank-you text is there; the links aren't yet).
  Contact support and Submit feedback open the repository's issue page until
  a support address is chosen.
- The mockup's ignored-folders editor; for now ignored folders go in
  `settings.json`.
- Developer ID signing and notarization (until then, macOS only runs
  builds you make yourself, or after right-click > Open).
