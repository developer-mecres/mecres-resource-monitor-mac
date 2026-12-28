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
| 28 | Functionality (same gap the owner found on Windows, 20 Dec) | No main window with the mockup's screens, no way to reach one from the menu bar, and no question about how to show the numbers. | **Fixed**: a main window with all ten screens (Overview, Activity, Memory, CPU, Network, Disks, Display, Settings, Help and support, About), opened at launch (not at login), from the menu, from a notification and when the app is opened again in Finder. First run asks for the display mode; the choices also sit at the top of the menu. |
| 24 | Known limit | macOS has no public way to reserve a screen edge, so the sidebar floats over other windows instead of pushing them aside. | Open, by design. |
| 25 | Known limit | A spike can name the folder but not the app that wrote it. Naming the app needs Apple's Endpoint Security entitlement, which Apple must approve. | Open. |
| 26 | Known limit | Without Full Disk Access, macOS hides file events in protected folders (Mail, Messages). The alert still fires and says it couldn't name the folder. | Open, by design. |
| 27 | Known limit | Two APFS volumes in one container share free space, so one write could show as a drop on both. | Open: needs checking on a Mac with two volumes in one container. |
| 29 | Functionality (Disks, 21 Dec) | On the startup disk, `/` and the Data volume are joined by firmlinks: staying on the device of `/` alone would have skipped /Users, and `/System/Volumes` holds the Data volume a second time, so everything would count twice. | **Fixed**: both devices count as the drive and `/System/Volumes` is skipped (tested with a fake tree). |
| 30 | Efficiency (Disks) | Reading a folder as a list of entries made one entry per file, so a folder with a million files (some caches) would briefly hold a million entries. | **Fixed**: a folder's files are summed into one entry; only folders are kept one by one. The walk keeps per-row totals only, stops at 20 million items (and says so), sends partial results at most three times a second. |
| 31 | Race (Disks) | A slow scan finishing after the user picked another drive or folder, or left the screen, would have replaced the list with old results. | **Fixed**: one scan at a time; a generation number and a cancel flag are checked on the main actor before any result is shown, and the result's folder must be the one showing. Leaving the screen cancels the scan; the walk checks the flag before every folder. |
| 32 | Thread safety (Disks) | The scan is the only new work off the main actor. | **Checked**: it shares only an immutable value (`FolderSizer`), `Sendable` results and a lock-protected cancel flag; it reads the disk with readdir/lstat and touches no app state. Builds with strict concurrency checking and no warnings. |
| 33 | Edge case (Disks) | Symbolic links (loops), drives mounted inside a folder, packages, folders macOS won't open. | **Fixed**: links are never followed or counted, other devices are skipped, an .app or other package is one row (no drill-in), and a folder that can't be read marks its row "Some folders couldn't be read" while the rest is counted (tested, and in the CI self-test). |
| 34 | Security (ending processes) | `kill()` with pid 0 signals the app's own process group and -1 signals every process the user owns. | **Fixed**: the plan refuses pid 0 and 1, launchd, WindowServer, kernel_task, loginwindow and the app itself, and the signal loop checks `pid > 1` and not itself again right at the call. Protected processes inside a tree are left running (tested). |
| 35 | Race (ending processes) | A pid can be reused by a new process between reading the list and pressing Kill. | **Fixed**: right before each signal the pid's name and start time (to the microsecond, from `PROC_PIDTBSDINFO`) must match what was picked; otherwise it is skipped and the user is told (tested, and in the CI self-test with a faked start time). |
| 36 | Security (ending processes) | Other users' and root's processes fail with EPERM. | **Checked**: the app says "Mac needs admin rights to end this process", doesn't retry and never asks for or uses admin rights. |
| 37 | Functionality (ending processes) | Kill process tree must not leave children that a parent restarts; End task should let an app ask to save. | **Fixed**: the tree is ordered deepest first; End task uses `NSRunningApplication.terminate()` for apps (like Quit) and SIGTERM otherwise; on a Memory group it asks only the group's top processes, so an app closes its own helpers instead of having them ended under it (tested; the CI self-test ends a real tree of three). |
| 38 | Functionality (ending processes) | The warning must name what may lose work. | **Fixed**: every window of the processes, as "Window title - app", from `CGWindowListCopyWindowInfo`; without Screen Recording permission macOS hides titles, so the app is named alone; processes with no windows are named. At most 12 lines, then "and N more". "Don't show this again" is saved and Settings > Processes turns it back on. |
| 39 | Functionality (keyboard) | Delete and Shift-Delete must only act on the process list. | **Checked**: handled in the list's own `keyDown`, so only while that list has focus, the screen shows and a row is selected; Command, Option or Control with Delete is ignored. |
| 40 | Edge case (grouping) | Parent pids can form a loop (a pid reused by its own child), a process can be its own parent, and the same pid can appear twice in one reading. | **Fixed**: the walk up keeps a visited set and a depth cap, and a pid is counted once (tested). |
| 41 | Functionality (grouping) | Safari's pages run as WebKit services that launchd starts, so they would have been hidden in "Mac operating system" though they use the most memory. | **Fixed**: their own "Web pages (Safari and other apps)" row. Mail, Notes, Finder and Safari count as apps even though they live under /System; Dock and the like are macOS. |
| 42 | Functionality (grouping) | Joining a vendor's background service to its app by bundle id prefix: `com.apple` matches everything, and two apps can share a prefix (Google). | **Fixed**: `com.apple` is never used; a name match (vendor folder or helper id) wins, and a prefix joins only when exactly one running app has it; otherwise the service is its vendor's own row (tested with TeamViewer, GoTo Resolve and LogMeIn layouts). |
| 43 | Efficiency (process lists) | Reading every process with its path costs a few thousand system calls. | **Fixed**: only while the Memory or CPU screen shows and the window is visible and not covered, at the app's refresh rate; every reading is dropped when the screen is left. An app's bundle id is read once per app (cache capped at 2,000). The hover card reuses the same reader. |
| 44 | Efficiency (GPU, temperature) | Sensors read when nobody looks. | **Fixed**: read only while their switch is on and they are on screen (main window open, or in the current readout or the menu bar icon); whether the Mac reports them is checked once, only on the Settings screen or after turning one on. |
| 45 | Security (private API) | The temperature on Apple silicon uses IOKit's private HID event functions. | **Checked**: looked up with `dlsym`, each one checked, so a missing symbol means "no temperature", never a crash; every Core Foundation object it returns is released exactly once; the SMC (Intel) is read through a raw 80-byte buffer at fixed offsets, not a Swift struct whose layout could differ. Not yet seen on a real Mac (see below). |
| 46 | Compatibility (settings) | GPU and temperature were added to the metric lists; an older copy of the app would reset a whole list on a value it doesn't know, and a hand edit could ask for GPU with GPU turned off. | **Fixed**: an unknown metric now drops out on its own, GPU and temperature leave every list while their switch is off, an empty widget list goes back to the default, and the menu bar still holds at most two. Schema version 3; version 2 files keep every choice (tested). |
| 47 | Bug (existing) | Unticking the widget's last number was refused but left the box unticked. | **Fixed**: every check box is put back in step with the settings after a click. |
| 48 | Functionality (Activity) | Older Activity lines have no drive field, and old storage spike lines write the drive as "Name, 12 GB free". | **Fixed**: the drive is read from the details for old lines, including names with commas; a new `drive` field is written only when present, so older copies still read the file (tested). |
| 49 | Privacy | Process names, window titles and folder paths are new kinds of data on screen. | **Checked**: they are never logged, saved or sent; no new telemetry events were added; window titles are read only for the warning and dropped. The Full Disk Access check only opens and closes the privacy database file, never reads it. The self-test prints counts only. |
| 50 | Known limit (Disks) | Hard links and APFS clones are counted each time they appear (like `du` without `-l`), so folder totals can add up to more than the drive's used space. | Open. |
| 51 | Known limit (process lists) | Other users' processes have no memory or CPU number without admin rights, and window titles need Screen Recording permission. | Open, by macOS design; the screens say so. |
| 52 | Choice (rounded corners) | The widget and hover card are rounded all round (10 pt, the shadow follows). The floating sidebar stays square on the side that touches the screen edge and is rounded on the inside. | Done this way on purpose. |
| 53 | Offline (sends) | A captive portal (hotel, airport Wi-Fi) answers an HTTPS post with a redirect to its sign-in page. URLSession followed it, so the portal's "200 OK" counted as sent: usage events were dropped, waiting crash reports deleted, and the feedback form said "Sent" for a message that never arrived. | **Fixed**: one send path (`Net.swift`) that never follows a redirect (the 3xx is tried again later) and counts a reply only from the host it asked; feedback needs a 2xx from PostHog's host. Tested: `SendResultOfflineTests` (3xx and 1xx retried, another host's reply is no answer, only 2xx is success). |
| 54 | Offline (sends) | A failed usage-event send was retried every 60 seconds for as long as the Mac stayed offline (1,440 tries a day), with no backoff. | **Fixed**: 1, 2, 4, 8 minutes, then every 15 minutes (about 100 tries in a day offline); the clock-went-back rule was widened so it doesn't cut the backoff short. Tested: `RetryScheduleTests`, `OfflineQueueTests` (a simulated day offline stays at 200 events and about 100 tries, then the newest 200 go out in four batches). |
| 55 | Offline (crash reports) | Crash reports were tried once, at launch. Offline at launch, they waited for the next launch. | **Fixed**: a failed file stays and is retried in the same session with the same backoff, one pass at a time (a file is never sent twice at once). Self-test: with keys pointing at a closed local port, the report is kept and the pass counts as failed. |
| 56 | Offline (resume) | Nothing noticed the network coming back; the next try waited out its full wait. | **Fixed**: `NWPathMonitor` (on the sender's own queue, only while sharing is on, cancelled when it's turned off) and waking from sleep make waiting sends due at the next 15-second check. Only waits after failures move, so the monitor's first report or a flapping link can't cause a burst. Tested: `testNetworkBackSendsAtTheNextCheck`, `testNetworkBackWithoutFailuresChangesNothing`. |
| 57 | Offline (quit) | Quitting while offline could wait the full 2 seconds for sends that would fail. | **Fixed**: after a failed send, quit doesn't wait at all (events are in memory only and dropped). Self-test: flush after a failed send returns in under half a second. |
| 58 | Robustness (crash files) | A crash file was read whole before its size was checked. | **Fixed**: files over 64 KB, files that aren't crash reports and half-written `.tmp` files are deleted unread. Self-test: junk, oversized and `.tmp` files are deleted, a good one is kept. |
| 59 | Network numbers | The rate maths lived in the sampler, untested, with no limit on the gap between readings and no sanity cap. | **Fixed**: pure `NetCounters.rates`: interfaces matched by name (not list position); a new adapter starts fresh, a removed or down one counts 0, a counter that goes backwards (driver reset, or what a 32-bit wrap would look like) counts 0 for that interval; no time, time going back, NaN, or a gap over 60 s gives 0; a rate over 20 GB/s is a bad reading. Counters are 64-bit (`NET_RT_IFLIST2`), so a real wrap doesn't occur; a 32-bit wrap isn't guessed, because a guess on a reset would show a 4 GB burst. Excluded, so nothing counts twice: lo0, utun/ipsec/gif/stf (VPN; the encrypted packets are counted on the real adapter), awdl/llw (AirDrop), bridge (its members are counted), ap (Personal Hotspot's access point), anpi, vmenet. Tested: `NetCountersTests` (Wi-Fi off and on, adapter plugged in and out, reset, wrap, bad times, absurd rate, after wake); self-test reads the real counters. |
| 60 | Security (updates) | Sparkle also takes a feed address saved in the app's preferences (an old Sparkle feature). | **Fixed**: the updater delegate returns the built-in feed (`feedURLString(for:)`). Updates still need the EdDSA signature. Tested: Info.plist's feed matches the pinned one, its key placeholder can't start the updater, daily schedule. |
| 61 | Offline (updates) | Checked by reading the code: Sparkle does all network work off the main thread; the app adds no retry loop and never installs anything itself; with no EdDSA key built in the updater isn't started; scheduled checks are daily (`SUScheduledCheckInterval` 86400). | **Checked**. Not exercised (no feed in CI): that a scheduled check offline stays silent and "Check for updates" offline shows Sparkle's single error window. This is Sparkle's standard behaviour (its user driver only shows errors to the person for checks they started); Sparkle's own source couldn't be read here to confirm it line by line. |
| 62 | Offline (UI) | Looked for anything that could hang or crash the UI offline: network work on the main actor, waits on network work, force unwraps or parsing of network replies. | **Checked**: no network call on the main actor; the only wait is the bounded quit flush; replies are never parsed (only the status is read); first run, the consent question, welcome, menu bar and main window make no network calls. |
| 63 | Accuracy (spike cause) | Found on the Windows app: On 24 Dec, 33 of 55 spike alerts in the log had no app and 35 came within 10 minutes of the last. The page file was never looked at; the cause was decided at the moment of the drop, before the last write was counted, and the evidence was then thrown away; every further limit lost made a new alert; details repeated the title. The Mac code worked the same way (swap files). | **Fixed**: the swap files' size is watched, and the app whose memory grew most is named as likely; a spike stays open for 10 s and is then explained again; spikes in a row go into one alert (`Episode.swift`), with a new notification only when twice as much is gone. Tests pass on GitHub's Mac; not yet seen on a real spike. |
| 64 | Activity graphs | The alerts said what grew but not who used what over time, and memory and CPU alerts named no app. | **Added**: the same history (`Usage.swift`) and graphs (`Chart.swift`, `GraphView.swift`) as on Windows, with the same tests. One reading of all processes now serves both the spike alerts and the history. The self-test lays the screen out at the smallest and usual size and CI saves pictures of it. Both pass on GitHub's Mac. |
| 65 | Accuracy (cloud drives) | On Windows, Google Drive's letters repeated every "grew by" alert of the main disk. A cloud drive mounted as a volume would do the same here. | **Fixed**: a volume that isn't mounted from a disk (`Sampler.hasDisk`) is left out of spikes, folder watching and the graphs. No answer counts as a disk, so no alert is lost. |
| 66 | Stuck work | A drive that stopped answering held a queue forever: no more spike causes, folder sizes or signatures until the app was started again. A window that hung stayed hung, and quitting could wait forever for the folder watcher or the sender. | **Fixed**: every module has a pulse and is replaced when it hangs; the main thread is watched by a thread of its own; quitting has a limit (docs/WATCHDOG.md). |
| 67 | Reports | Every copy counted as a real user: our own Macs, and each run of GitHub's CI, which builds with the real keys and starts the app. Files that couldn't be saved, keychain errors and exceptions AppKit catches were not reported. | **Fixed**: `environment` and `$internal_or_test_user` on everything sent; `Report.failed` for what was ignored, once per kind and run. The sender is tested whole, and in CI against the real servers with events marked `test`. |
| 68 | Efficiency | Each new address in the network list held a thread of its own while its name was looked up. | **Fixed**: four at a time. |
| 69 | Modularity | Four files held several parts each. | **Fixed**: the menu rows, the drawn screens, the folder scanner and ending processes have files of their own. `AppDelegate.swift` is still about 1,000 lines. |
| 70 | Network graph: honest numbers | What `nettop` counts per app is read at another moment than the adapters' total, and a closed connection takes its bytes with it. | **Handled**: apps are never shown with more than the total, what isn't known is "Everything else", and history from before is left out, not shown as zero. `nettop` runs once a minute for it, off the main thread, watched and stopped after 5 seconds. Tested in `UsageChartTests.swift`. |
| 71 | Who started a program | Once a starter ends, macOS says launchd is the parent. | **Fixed**: `Starters.swift` notes every process on each reading and keeps a closed one only while something it started runs, so it stays small. A starter counts only when its start and end times fit; when it had closed before the program was seen, the program's process group names it. macOS doesn't tell its own services apart from programs left behind, so such a row says "started by macOS or a program that has closed". Arguments can hold secrets, so only the name of the program a java, node or python runs is kept; nothing is logged or sent. This app is never listed under another. Tested in `StartersTests.swift` and the self-test. |
| 72 | Efficiency | On every reading: the name of every process was made again; the menu bar item and the widget were set up and drawn even when nothing had changed; numbers were prepared for a closed window. Without Full Disk Access a protected file was tried each time. The startup disk was read ahead every hour, also when nobody opened Disks. A closed main window kept all its memory. | **Fixed**: a name is read once per process; the item and the widget change only when a number does, so a widget without "Always on top" also no longer jumps in front; access is asked for at most once a minute; unused read-aheads come after 1, 2, 4 ... 24 hours; the main window is let go a minute after it is closed (the self-test checks that nothing holds it). Tested in `EfficiencyTests.swift`. |
| 73 | Damaged files, full disk | A damaged `settings.json`, or one saved half while the app ran, reset every setting, sharing included. An alert that couldn't be written was missing from the log after a restart. | **Fixed**: docs/WATCHDOG.md, Damaged files. |
| 74 | Offline: what was sent | Feedback, ratings and support requests failed when offline and were lost when the form closed; usage events were lost when the app quit offline. | **Fixed**: docs/TELEMETRY.md, The outbox. Only what the user sent is kept, for this user only, bounded in number, size and age. A support request is sent again by itself only while the service would recognise it, so it can't make two tickets; after that its text waits for the form. The self-test runs it with a stand-in server; not yet tried by hand. |
| 75 | Efficiency | Every reading asked macOS for the names, kinds and space of all volumes. The folder watcher measured a file once for each of its events (hundreds for one download) and remembered up to 200,000 full paths. | **Fixed**, the same as on Windows: free space of a watched disk is read every time, of a cloud volume or one that is turned off every 30 seconds, names and kinds every minute or when something is mounted; a file is measured once per batch, sizes are kept by a 64-bit number, and growth is one sum per folder. Tested in `EfficiencyTests.swift` and the self-test. |
| 76 | Efficiency | Free space with what macOS can clear was asked on every reading: 3.6 of the 3.9 ms a reading took on GitHub's Mac. The list of processes was also read twice. | **Fixed**: the plain free space (0.001 ms) is read each time, and the full one only when that moved by 16 MB or 30 s passed. Only full answers are used, so there are no false alerts. The process list is read once. The self-test prints the costs. |
| 77 | Recovery (closed from outside) | `kill` (SIGTERM) ended the app without saving the Activity history or unsent reports, and a power cut lost up to an hour of history. | **Fixed**: it quits the normal way, which saves first; the history is saved every 15 minutes. Not yet tried on a real Mac. |
| 78 | Wrong row (starters) | A helper that closes between two readings breaks the way from a program back to its app. | **Fixed**, not yet compiled or tried: A program keeps a copy of the settings (environment variables) of what started it. One that is lost joins the running app whose other programs have the same ones; with no clear match it stays unknown. Only keyed fingerprints are kept, in memory; no permission. `Inherited.swift`, `SettingsOf.swift`. The self-test covers it. |

## 21 Dec changes: how they were checked

| Check | Where | Result |
|---|---|---|
| Unit tests for the new logic: process groups, CPU list, ending processes (plan, refusals, order, warning text, pid check), folder sizes (fake tree), drive filter, suggestions, settings migration, GPU and temperature parsing | GitHub Actions, macOS | 153 tests pass in all (52 new) |
| Self-test of the macOS calls (`ResourceMonitor --self-test`): reading processes, a reused pid left alone, Kill process, Kill process tree on a real tree of three, End task, folder sizes on a real temporary folder (package, link, unreadable folder, cancel), GPU and temperature readers | GitHub Actions, macOS | All 26 checks pass; the CI machine (a virtual Mac) reports no GPU use and no temperature, so those readers were only checked to fail softly |
| Build with strict concurrency checking | GitHub Actions, macOS | No warnings |

## Offline review (21 Dec): how it was checked

| Check | Where | Result |
|---|---|---|
| Unit tests: retry backoff, a day offline, network coming back, redirects and other hosts' replies, network counters (adapters added, removed, reset, wrapped; bad times; absurd rates), update feed and schedule in Info.plist | GitHub Actions, macOS | 184 tests pass in all (23 new) |
| Self-test: posts to a closed local port and to a name that doesn't exist fail in 0.1 s; real interface counters; the real sender with keys pointing at a closed port keeps the crash report and the events, deletes bad files, quits without waiting, and clears everything when sharing is turned off | GitHub Actions, macOS | All 39 checks pass (13 new) |
| Build with strict concurrency checking | GitHub Actions, macOS | No warnings |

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
numbers, NaN, unknown events. Offline: retry backoff and its cap, network
coming back, a day offline, redirects and replies from another host, network
counters for adapters added, removed, reset or wrapped, bad times and
absurd rates, the update feed and schedule in Info.plist.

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
9. The 21 Dec screens on a real Mac: Disks on a full startup disk (time
   taken, the firmlinked folders counted once), Memory groups for Chrome,
   Safari, TeamViewer or GoTo, the Delete and Shift-Delete keys, the warning
   with and without Screen Recording permission, the graph's X in a
   right-to-left language, rounded widget and hover card shadows.
10. GPU numbers on Apple silicon and on an Intel Mac with two GPUs.
11. Temperature on Apple silicon (M1 to M4 name their sensors differently)
    and on Intel through the SMC. Never seen on a real Mac.
12. Offline (REVIEW 53 to 62): Wi-Fi turned off in the middle of an update
    check and of a send; a captive portal (hotel or airport Wi-Fi); a VPN
    (utun) going up and down; a USB or Thunderbolt Ethernet adapter and
    iPhone tethering plugged in and out; sleep for an hour and wake with
    and without network; "Check for updates" with Wi-Fi off (one error
    window, no hang); a scheduled update check while offline (no window).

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
