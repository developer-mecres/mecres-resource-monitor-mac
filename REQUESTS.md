# Every change Arif asked for

Checked against the code before every push. Each report goes item by item
through this list and names anything that isn't done. Status is for this
repo; the Windows repo has its own copy.

Summary: 52 done, 12 partly, 2 not applicable.

| # | Request | Asked | Status | Notes |
|---|---|---|---|---|
| 1 | Clickable mockup of every screen, then build to match it | 19 Dec | Done | 10 screens |
| 2 | Same app for Windows and Mac; smallest memory, fastest, tiny download (Rust + Win32 / Swift + AppKit) | 19 Dec | Done | about 16 MB in use, 1.9 MB app |
| 3 | Display mode 1: desktop widget, always on top, see-through, click-through | 19 Dec | Done |  |
| 4 | Display mode 2: taskbar readout (Mac: menu bar), at most two numbers | 19 Dec | Done |  |
| 5 | Display mode 3: reserved screen-edge strip (Mac: floating sidebar; macOS can't reserve space) | 19 Dec | Done | floats, by macOS design |
| 6 | Storage spike alert ON: folder grows 1-2 GB in 30 s-1 min, clickable notification with folder, growth and window; size and window settable | 19 Dec | Done |  |
| 7 | Spike alert also names the app that wrote the files | 19 Dec, 20 Dec | Partly | Names the likely app (biggest disk writer in the window, from proc_pid_rusage, no permission needed, your own apps only); folder only if no app wrote enough. Exact per-file app needs Apple's Endpoint Security approval: not built |
| 8 | Memory and CPU spike alerts, OFF by default | 19 Dec | Done |  |
| 9 | Threshold alerts memory 80 / CPU 90 / storage 90, ON, each with a switch and an editable limit | 19 Dec | Done |  |
| 10 | No network alerts of any kind | 19 Dec | Done |  |
| 11 | Refresh rate settable, default 3 seconds | 19 Dec | Done |  |
| 12 | Activity screen listing every alert, each clickable for details | 19 Dec | Done |  |
| 13 | About screen: version, branding, open-source repo link, AGPL 3.0 | 19 Dec | Done |  |
| 14 | About screen: "Security scanned with Semgrep" with the scan date; Semgrep before every release | 19 Dec | Done | date filled in by the release build |
| 15 | Auto update from GitHub Releases; "Install updates automatically" ON, user can turn off | 19 Dec | Partly | Sparkle built in, switch wired; needs the signing keys (README, Updates), the repo public, and notarization |
| 16 | Beta versions opt-in, OFF by default | 19 Dec | Partly | wired: pre-releases go on the beta channel; same three steps left |
| 17 | Help and support: open a support ticket and submit feedback | 19 Dec | Done | same |
| 18 | "Liking it so far?" thumbs up / down; down offers feedback, up asks for a TrustRadius or Capterra review | 19 Dec | Partly | same |
| 19 | Sentry crash reports and PostHog usage data | 19 Dec | Partly | built and unit tested (docs/TELEMETRY.md); sends nothing until Arif adds the SENTRY_DSN and POSTHOG_KEY secrets; real delivery not yet tested |
| 20 | Usage data ON by default, except EU/UK: one-time consent from OS region and time zone, no network calls, "Share data" highlighted, nothing pre-ticked | 19 Dec | Done |  |
| 21 | Never-sent list includes file, folder and app names, anything typed, and any personal or financial information | 19 Dec | Done |  |
| 22 | Comprehensive test suites | 19 Dec | Done | 35 tests in CI |
| 23 | Code review: edge cases, screen sizes, thread safety, security, efficiency | 19 Dec | Done | REVIEW.md; real-screen checks still open |
| 24 | Mecres logo as the app icon | 20 Dec | Done | PR #1 |
| 25 | One file, no installer | 20 Dec | Not applicable | Mac apps are one bundle |
| 26 | First-run choice of display, as a bigger window with a preview and explanation of each and a Next button | 20 Dec | Done | 72b9fe7 |
| 27 | Main window matches the mockup: left side and margins, spacing, fonts, colours, cards, graphs | 20 Dec | Done | PR #5; not yet seen on a real Mac screen |
| 28 | Network off by default in the widget and strip, can be turned back on | 20 Dec | Done | 72b9fe7, PR #2 |
| 29 | Pick which drives are monitored; all on, new ones on; off drives leave screens, readouts, alerts and spike tracking | 20 Dec | Done | 72b9fe7, PR #2 |
| 30 | Strip at 180 px and long Google Drive names cut off numbers | 20 Dec | Done | PR #2: values right-aligned on their own rows |
| 31 | Heading with an icon and separator lines in the widget and strip; taskbar shows only numbers | 20 Dec | Done | PR #2 |
| 32 | Tray / menu bar icon is the Mecres icon | 20 Dec | Done | PR #2: the Mecres mark as a template image for light and dark menu bars |
| 33 | Hover on widget, strip or tray icon shows top 3 processes by CPU and top 5 by memory | 20 Dec | Done | PR #2; other users' processes can't be read without admin |
| 34 | Bug (laptop check): welcome screen's last line of explanation cut off just above Next | 20 Dec | Done | Mac window lays out the text above Next |
| 35 | Bug (laptop check): Overview alert titles cut off ("over your 80...") | 20 Dec | Done | PR #5, same layout as Windows |
| 36 | Bug (laptop check): repeated "Google Drive grew by" storage alerts | 20 Dec | Done | PR #2, same rule |
| 37 | Drive on/off switches moved to the Disks screen, where people look for them | 21 Dec | Done | Mac: a Monitor tick box per drive on Disks; Settings keeps a note and a button that opens Disks |
| 38 | Click a drive on Disks to see its folders sorted by size; rows in alternating colours so each row is easy to tell apart | 21 Dec | Done | Mac: click a drive for its folders, biggest first, alternating row colours; double-click opens, Back goes up; added up in the background (cancellable, partial results, stays on the drive, no links, apps as one item, unreadable folders marked). Not yet tried on a real Mac |
| 39 | Activity, Storage filter: a second drop-down to pick the drive (when there is more than one) | 21 Dec | Done | Mac: "All drives" plus each drive, shown with Storage when alerts name two drives or more; older Activity lines work too |
| 40 | Rounded corners on the desktop widget and the hover card, like the main window | 21 Dec | Done | Mac: widget and hover card windows rounded (10 pt) with their shadow; the floating sidebar stays square on the side that touches the screen edge |
| 41 | Vertical taskbar: show only the numbers, no CPU or RAM labels | 21 Dec | Not applicable | the Mac menu bar is always horizontal |
| 42 | Changing "Taskbar readout shows" takes effect at once, no Apply needed | 21 Dec | Done | Mac: menu bar readout (and widget/sidebar) check boxes apply at once, no Apply; the Display screen says the menu bar shows them only in Menu bar readout mode |
| 43 | Settings icon is a cogwheel; Help and support icon matches the other Mecres apps; no emoji or Unicode symbols as icons | 21 Dec | Partly | Mac: cogwheel Settings icon, circled question mark for Help, SF Symbols instead of emoji (lock, thumbs). Missing: the Help icon not yet compared with the other Mecres apps (not available here) |
| 44 | Activity rows in colour by kind, not plain text | 21 Dec | Done | Mac: coloured tag per kind (storage green, memory purple, CPU blue, network orange), time and title columns, alternating rows |
| 45 | Activity, storage row: suggest running as administrator to see the folder and the app; say the app never changes settings, the code is public (repo link) and scanned with Semgrep | 21 Dec | Done | Mac: suggests Full Disk Access (with a button to open that setting), says it never changes settings, links the repo and Semgrep; only when the alert lacks the folder or exact app; the repo link works only once the repo is public |
| 46 | Activity, memory, CPU or network row: a suggestion that fits that kind | 21 Dec | Done | Mac: memory and CPU rows open those screens; network rows (old data) explain there are no network alerts |
| 47 | Memory screen: every process sorted by memory, in a list on the right, full height | 21 Dec | Done | Mac: number and graph left, every app by memory on the right, full height; read only while the screen shows |
| 48 | Memory screen: group child processes under their app (browsers, big apps); OS services as one "Mac operating system" row; an app's service and user parts together | 21 Dec | Done | Mac: helpers join their .app, macOS as one row, a vendor's services join its app (folder name or bundle id), children with no path join their parent's app; rows open to show processes |
| 49 | CPU screen: every process sorted by CPU, not grouped; "Show all processes" off by default shows only those above 1%; whole-number % | 21 Dec | Done | Mac: every process, not grouped, whole-number % of the whole Mac; "Show all processes" off by default (off: above 1% only) |
| 50 | Memory screen: an X to close the memory graph, top right (top left in right-to-left languages) | 21 Dec | Done | Mac: X at the graph's top right (top left right-to-left) hides it; "Show graph" brings it back; remembered |
| 51 | Explain how auto update and beta work today, and the exact steps to release beta and production | 21 Dec | Done | RELEASING.md; also in the 21 Dec report |
| 52 | CPU and Memory screens: End task, Kill process (Del), Kill process tree (Shift+Del) on the selected row, with a warning listing the window titles and process names that may lose unsaved work, and "Don't show this again" | 21 Dec | Done | Mac: buttons, right-click menu, Delete and Shift-Delete on the list; warning lists "Window title - app" (titles need Screen Recording permission, else the app alone) with "Don't show this again"; refuses macOS's own processes and itself; checks the pid is the same process right before each signal; other users' processes: "Mac needs admin rights" |
| 53 | GPU: a GPU screen, a GPU graph on Overview, and GPU in the widget and taskbar, only when the computer has a GPU; off by default | 21 Dec | Done | Mac: GPU screen, Overview graph and readout choice after ticking "Show GPU" (off by default); hidden with a note when the Mac reports no GPU use. Numbers not yet seen on a real Mac |
| 54 | Temperature: a setting, off by default, to show temperature as a graph on Overview and in the widget, taskbar and tray icon | 21 Dec | Partly | Mac: switch (off by default) adds a graph on Overview and the temperature to the widget, sidebar, menu bar readout and icon. Missing: the reading uses a private macOS interface and has never been seen on a real Mac (CI has no sensors) |
| 55 | Tests for all of the above, a detailed security review and code review (edge cases, races, efficiency), fixes, then merge to main | 21 Dec | Done | tests and REVIEW.md findings in PR #7, merged to main 21 Dec; real-machine checks still open |
| 56 | Offline review: no or flaky network at start and while running | 21 Dec | Done | every send (usage, crash, feedback) is ephemeral, 15 s bounded, fails at once offline, never follows a redirect (captive portal), counts only a reply from the host asked; DNS, TLS and timeouts are a failed try; no network on the main thread; CI self-test with a refused port and an unknown name; Wi-Fi off on a real Mac still to try |
| 57 | Offline review: update check and download interrupted or timing out: no partial install, safe retry with backoff | 21 Dec | Partly | no download or install code of the app's own: Sparkle downloads, checks the EdDSA signature before installing and drops a partial download; no key, no updater; no app retry loop; feed pinned; not exercised without a feed, and Sparkle's own source couldn't be read here |
| 58 | Offline review: Sparkle (Mac updater) offline | 21 Dec | Partly | checked by reading code: Sparkle off the main thread, daily schedule, beta channel read on each check; silent background checks and one error window on Check for updates are Sparkle's standard behaviour but not seen offline (needs a real Mac and a feed) |
| 59 | Offline review: Sentry and PostHog buffering while offline (code paths only; keys still not set) | 21 Dec | Done | at most 200 events in memory and 5 small crash files; failed sends kept and retried after 1, 2, 4, 8, then 15 minutes; bad or oversized files deleted; nothing sent with sharing off or no keys; quit doesn't wait after a failure (unit tests + CI self-test) |
| 60 | Offline review: network numbers when adapters are down or removed | 21 Dec | Done | matched by name; new adapter starts fresh, removed or reset counts 0, 32-bit wrap not guessed (counters are 64-bit), 60 s max gap, absurd-rate cap; VPN, AirDrop, bridge and loopback left out so nothing counts twice (unit tests with fake counter sequences) |
| 61 | Offline review: no hangs or crashes in the UI while offline | 21 Dec | Done | no network on the main actor, no waits on network work except the bounded quit flush, network replies never parsed; first run, consent, welcome, menu bar and main window make no network calls |
| 62 | Offline review: everything resumes correctly when the network comes back | 21 Dec | Partly | waiting sends retry at the next check when the network returns (NWPathMonitor) or after wake; network rates restart after wake with no spike; update check resumes on Sparkle's daily schedule, not sooner, and that is not yet seen on a real Mac |
| 63 | Feedback and mood (Happy or Angry) sent to PostHog surveys; Sentry log lines without personal info, cleared when diagnostics are turned off | 22 Dec | Done | Built on your laptop, commit 94d0cad; a compile error in the Sentry log send fixed in PR #9 (with offline backoff). GitHub's Mac checks pass on main since 22 Dec. Not reviewed in the cloud; never run against real PostHog or Sentry (keys not set) |
| 64 | Support ticket and feedback forms in the app (with a ticket list), OS processes grouped by signature, disk preload, themed menus, widget branding | 22 Dec | Done | Built on your laptop, commits 0645023 and 56ca2dd; GitHub's Mac checks pass on main since 22 Dec. Not reviewed in the cloud; not yet tried on a real Mac |
| 65 | Run-as-admin hint on CPU and Network, User column, network program list with speeds and addresses, - / + steppers with arrow and + - keys (spike in 0.5 GB), no settings-file button, larger and consistent text, section hover cards in sidebar mode, smaller logo and About, nav hover, default first drive, Display options per mode | 23 Dec | Done | Mac: ported; no run-as-admin hint (macOS has no such elevation); speeds from nettop, no admin needed; storage card lists the biggest apps plus Downloads and Documents (with Full Disk Access); Disks keeps folder sizes and says what grew. Not yet tried on a real Mac |
| 66 | After a storage spike on 24 Dec without a clear cause: name what caused it, and stop repeating the same thing | 24 Dec | Partly | macOS' swap files are named with the app whose memory grew; each spike is looked at again after 10 s, so late evidence counts; spikes in a row (30 min) share one alert with a running total; repeated detail lines removed (REVIEW 63). Written and reviewed on Windows: not compiled or tested until GitHub's Mac checks run |
| 67 | Activity screen: a tab each for Disk, Memory and CPU, with a graph on top of growing layers in one colour per app (how much free space shrank, how memory and CPU are used) | 24 Dec | Partly | Same as Windows; what other users' processes use is in "Everything else" (REVIEW 64, docs/ACTIVITY-GRAPH.md). Written on Windows: not compiled or tested until GitHub's Mac checks run, which also save pictures of the screen |
