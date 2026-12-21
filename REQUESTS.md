# Every change Arif asked for

Checked against the code before every push. Each report goes item by item
through this list and names anything that isn't done. Status is for this
repo; the Windows repo has its own copy.

Summary: 30 done, 5 partly, 18 not started, 2 not applicable.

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
| 37 | Drive on/off switches moved to the Disks screen, where people look for them | 21 Dec | Not started |  |
| 38 | Click a drive on Disks to see its folders sorted by size; rows in alternating colours so each row is easy to tell apart | 21 Dec | Not started | Arif wrote "exactly same background"; read as alternating rows, to match item 44 |
| 39 | Activity, Storage filter: a second drop-down to pick the drive (when there is more than one) | 21 Dec | Not started |  |
| 40 | Rounded corners on the desktop widget and the hover card, like the main window | 21 Dec | Not started |  |
| 41 | Vertical taskbar: show only the numbers, no CPU or RAM labels | 21 Dec | Not applicable | the Mac menu bar is always horizontal |
| 42 | Changing "Taskbar readout shows" takes effect at once, no Apply needed | 21 Dec | Not started | menu bar readout on Mac |
| 43 | Settings icon is a cogwheel; Help and support icon matches the other Mecres apps; no emoji or Unicode symbols as icons | 21 Dec | Not started |  |
| 44 | Activity rows in colour by kind, not plain text | 21 Dec | Not started |  |
| 45 | Activity, storage row: suggest running as administrator to see the folder and the app; say the app never changes settings, the code is public (repo link) and scanned with Semgrep | 21 Dec | Not started | repo link works only once the repo is public |
| 46 | Activity, memory, CPU or network row: a suggestion that fits that kind | 21 Dec | Not started |  |
| 47 | Memory screen: every process sorted by memory, in a list on the right, full height | 21 Dec | Not started |  |
| 48 | Memory screen: group child processes under their app (browsers, big apps); OS services as one "Mac operating system" row; an app's service and user parts together | 21 Dec | Not started |  |
| 49 | CPU screen: every process sorted by CPU, not grouped; "Show all processes" off by default shows only those above 1%; whole-number % | 21 Dec | Not started |  |
| 50 | Memory screen: an X to close the memory graph, top right (top left in right-to-left languages) | 21 Dec | Not started |  |
| 51 | Explain how auto update and beta work today, and the exact steps to release beta and production | 21 Dec | Not started | a question; answer in the report and in docs |
| 52 | CPU and Memory screens: End task, Kill process (Del), Kill process tree (Shift+Del) on the selected row, with a warning listing the window titles and process names that may lose unsaved work, and "Don't show this again" | 21 Dec | Not started |  |
| 53 | GPU: a GPU screen, a GPU graph on Overview, and GPU in the widget and taskbar, only when the computer has a GPU; off by default | 21 Dec | Not started |  |
| 54 | Temperature: a setting, off by default, to show temperature as a graph on Overview and in the widget, taskbar and tray icon | 21 Dec | Not started |  |
| 55 | Tests for all of the above, a detailed security review and code review (edge cases, races, efficiency), fixes, then merge to main | 21 Dec | Not started |  |
