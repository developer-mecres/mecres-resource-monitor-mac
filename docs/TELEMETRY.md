# Crash reports and usage data

Mecres Resource Monitor sends two kinds of data, and only while the user allows it:

- **Crash reports** to Sentry, so crashes can be found and fixed.
- **Usage events** to PostHog, so we know which screens and settings people use.

Both use small hand-written senders over the operating system's own HTTPS
(WinHTTP on Windows, URLSession on Mac). No Sentry or PostHog SDK is linked,
which keeps the download tiny and memory low.

## When anything is sent

| Situation | Sent? |
|---|---|
| Outside the EU/UK, "Share usage and diagnostic data" on (the default) | Yes |
| EU/UK (OS region or time zone), user picked "Share data" on the first-launch question | Yes |
| EU/UK, user picked "Don't share", or hasn't answered | No |
| User turned the switch off in Settings or the menu | No, from that moment |
| No key built in (see "What the owner supplies") | No, and the app runs normally |

Turning the switch off at once drops every queued event (also those kept on
disk), deletes waiting crash reports and deletes the random install id. Turning it back on makes a
new id, so the two periods can't be linked.

EU/UK detection reads only the OS region and time zone. No network call.

## Real users only

Everything sent says where it comes from, in Sentry's `environment` and in
PostHog's `environment` and `$internal_or_test_user`:

| Name | What |
|---|---|
| `production` | A released copy on someone's computer |
| `internal` | One of our own devices, marked as below, and every copy that isn't a release (or the Store build) |
| `test` | Sent by a test |

Mark a Windows PC: set the user environment variable `MECRES_INTERNAL` to `1`
and start the app again. Mark a Mac: `defaults write -g MecresInternal -bool true`.
Dashboards should show only `environment = production`.

## What failed

Failures the app can go on without (a file that can't be saved, a request
that's refused) are Sentry log lines, each kind once per run, with fixed words
and Windows' or the server's error number.

## What is never sent

File, folder, drive and app names; window titles; anything typed; user name,
computer name, email, phone, IP-derived location (`$geoip_disable`), and any
personal or financial information. Every usage event passes an allow-list of
event names and property keys, and every text value must be a short
identifier (letters, digits, `.-_,`, at most 40 characters, no run of 6+
digits). Crash messages are scrubbed: paths, emails, URLs and long numbers
are replaced with `<removed>`, and the text is cut to 300 characters.

## Install id

A random 128-bit id (UUID v4 form) kept in `telemetry_id` in the app's data
folder. It is the PostHog `distinct_id`. It is not derived from the machine
or the user. PostHog person profiles are off (`$process_person_profile: false`).

## Usage events

Allowed names (anything else is dropped):
`app_opened, session_ended, screen_viewed, display_mode_chosen,
readout_metrics_picked, refresh_rate_set, alert_switch_changed, alert_shown,
alert_clicked, activity_opened, update_installed, update_failed,
rating_answered, review_link_clicked, feedback_sent, self_usage`

Allowed property keys: `screen, mode, metrics, refresh_secs, alert, enabled,
kind, channel, from_version, to_version, answer, site, self_mem_mb,
self_cpu_pct`

Every event also carries `$lib` (`mecres-rm-windows` / `mecres-rm-mac`),
`$lib_version` (app version), `$os` (`Windows` / `Mac OS X`),
`$os_version`, `$process_person_profile: false`, `$geoip_disable: true`.

Queue: in memory, at most 200 events (oldest dropped). Sent in batches
of at most 50, every 60 seconds, and once more when the app quits (waits at
most 2 seconds). A failed send keeps the batch for the next try.
On the Mac the next try after a failure waits 1, 2, 4, 8, then 15 minutes
(see "Offline" below), and quitting doesn't wait at all after a failed send.
Events and Sentry log lines the Mac couldn't send by the time it quits are kept
in `unsent.json` in the data folder; while offline it is also written every 10
minutes. The next start takes them back (at most 200 events and 100 lines, at
most 7 days old, 256 KB), checks them against the allow-list and the scrubber
again and deletes the file. A damaged file is dropped.

Wire format: `POST {host}/batch/`, `Content-Type: application/json`:

```json
{"api_key":"phc_...","batch":[{"event":"app_opened","timestamp":"2026-12-20T09:00:00Z","properties":{"distinct_id":"...","mode":"widget","$lib":"mecres-rm-windows","$lib_version":"2026.12.19","$os":"Windows","$os_version":"10.0.22631","$process_person_profile":false,"$geoip_disable":true,"environment":"production","$internal_or_test_user":false}}]}
```

## Crash reports

On a crash the app writes a small JSON file to `crashes/` in its data
folder (at most 5 kept, older than 30 days deleted) and sends it on the next
launch, then deletes it (on the Mac, a failed send is tried again later in
that session). Nothing is sent at the moment of the crash.

- Windows: Rust panics (message + source file and line) and Windows
  exceptions (exception code + address as an offset inside the exe, plus up
  to 32 return addresses as offsets).
- Mac: uncaught Objective-C exceptions (name + reason, scrubbed) and fatal
  signals (signal number + up to 32 return addresses as offsets inside the
  app binary). Swift runtime traps arrive as SIGTRAP/SIGILL.

Crash file:

```json
{"kind":"panic","message":"index out of bounds","location":"app/src/win/panel.rs:120","code":null,"offset":null,"frames":["0x1a2b"],"release":"2026.12.19","os_version":"10.0.22631","at":1766221200}
```

Wire format: `POST https://{dsn_host}/api/{project_id}/envelope/`,
`Content-Type: application/x-sentry-envelope`,
`X-Sentry-Auth: Sentry sentry_version=7, sentry_key={public_key}, sentry_client=mecres-rm/{version}`.
Body (three lines):

```
{"event_id":"<32 hex>","sent_at":"2026-12-20T09:00:00Z"}
{"type":"event"}
{"event_id":"<32 hex>","timestamp":1766221200,"platform":"native","level":"fatal","release":"mecres-resource-monitor-windows@2026.12.19","environment":"production","contexts":{"os":{"name":"Windows","version":"10.0.22631"}},"exception":{"values":[{"type":"panic","value":"index out of bounds","mechanism":{"type":"panic","handled":false}}]},"tags":{"location":"app/src/win/panel.rs:120"},"extra":{"frames":["0x1a2b"]}}
```

`server_name`, `user` and IP are never set. Return addresses are not
symbolicated yet (release builds keep no debug symbols).

## Offline (Mac)

Everything the app sends (usage events, crash reports, feedback, support) uses one
send path, `Sources/ResourceMonitor/Net.swift`:

- Ephemeral `URLSession`: no cookies, cache or saved credentials; 15 s per
  request and in all (feedback 20 s in all); `waitsForConnectivity` off, so
  an offline send fails at once instead of waiting.
- Redirects are never followed. A captive portal answers with a redirect to
  its sign-in page; that comes back as a 3xx and is tried again later. A
  reply only counts if it came from the host that was asked. DNS failure,
  timeouts and TLS errors are a failed try (status 0), never a crash.
- A failed send (no answer, 3xx, 408, 429, 5xx) keeps its events or crash
  file. A 4xx is a refusal for good and is not tried again.
- Retries back off: 1, 2, 4, 8 minutes, then every 15 minutes, checked by a
  15-second timer on the sender's own queue. When the network comes back
  (`NWPathMonitor`, running only while sharing is on) or the Mac wakes, the
  next try is at the next check instead of after the backoff.
- Crash files that fail at launch are retried in the same session with the
  same backoff. A file bigger than 64 KB, or one that isn't a crash
  report, is deleted unread.
- Limits: at most 200 events in memory (oldest dropped), at most 5 crash
  files of a few KB on disk. A week offline can't grow either.
- What the user wrote and sent (feedback, a rating, a support request) waits
  in the outbox, see below.
- Nothing on the main thread waits on the network. The one wait is at quit
  (at most 2 seconds, none after a failed send).

## Feedback and support forms

"Submit feedback" (Help and support) and the Happy and Angry buttons open the
same window: product logo and name, a category, a message and an optional
email. PostHog `survey sent` events go to project 410479 (EU Cloud, shared
with Windows; the Mac has its own two surveys):

- Send: one feedback response (category, message, email if given). If Happy
  or Angry opened the window, also one rating response with the rating,
  category and message, never the email.
- Closing without sending (or quitting): one rating response with the rating
  only. Without a Happy or Angry tap, nothing is sent.
- Every response carries `app_version`, `os_version` (for example
  `macOS 15.1`) and `platform: mac`. The category is optional.

They are sent whatever the "Share usage data" setting says, because the person
chose to send them. The distinct id is random per send and not the install
id. The PostHog key (`phc_`, write-only) and the survey ids are in
`Sources/MonitorCore/Feedback.swift`.

### The outbox (Mac)

A message is written to disk when Send is pressed (or a rating is given), and
deleted once it arrived or was refused for good. So it survives being offline,
a server that is down, and the app being closed in the middle. The form says
that the message waits, and what it says about privacy covers it. Text that is
typed but not sent is never written to disk.

- `outbox/` in the data folder: one file per message, readable by this user
  only, left out of Time Machine. At most 5, at most 256 KB each, at most 7
  days old (the text of a support request 30). A damaged file is deleted.
- Tried again after 1, 2, 4, 8, then every 15 minutes, one message at a time,
  and at least 15 seconds apart when the network comes back or the Mac wakes.
  Nothing runs for it while nothing waits.
- Each message keeps its own id (`request_id`, `$survey_submission_id`), so one
  that arrives twice can be told apart.
- The support service recognises a `request_id` for 24 hours. So a support
  request is sent again by itself for 20 hours only: it can't make two tickets.
  After that, or when it is refused, a notification says so, and Contact support
  opens with the text filled in.
- A support request that had waited becomes a ticket, and a notification gives
  its number. My tickets says how many still wait; "Clear my support data"
  deletes those too.
- Code: `Sources/MonitorCore/Outbox.swift` (rules, tested) and
  `Sources/ResourceMonitor/Outbox.swift`.

"Contact support" is not telemetry: it sends the message, email, app version
and macOS version (`os`, at most 80 characters) to the Mecres support relay (`support-api.mecres.com`). The ticket
ids, their tokens and the email are kept in the Keychain on this Mac and are
never logged. "My tickets" asks the relay for status (at launch, on Help and
every 15 minutes, only while a ticket is unfinished) and for messages.
"Clear my support data" removes them from this Mac.

## What the owner supplies

The keys are not in the code. Builds read them at build time; a build
without them sends nothing.

| GitHub Actions secret (each repo) | What |
|---|---|
| `SENTRY_DSN` | Client key (DSN) of a Sentry project, e.g. `mecres-llc/resource-monitor-windows` |
| `POSTHOG_KEY` | PostHog project API key (starts `phc_`) |
| `POSTHOG_HOST` | Optional, default `https://us.i.posthog.com` (use `https://eu.i.posthog.com` for an EU project) |

For the Mac repo, `POSTHOG_KEY` must be the key of project 410479 (the one in
`Sources/MonitorCore/Feedback.swift`) and `POSTHOG_HOST`
`https://eu.i.posthog.com`. The older Mac project 410499 no longer exists.

### Local builds

A build on your own Mac reports too, always as `internal`.
`scripts/make-app.sh` takes the keys from
`~/.mecres/resource-monitor-mac.env`, outside the repository so they can't be
committed:

```
SENTRY_DSN=https://...
POSTHOG_KEY=phc_...
POSTHOG_HOST=https://eu.i.posthog.com
```

A release never reads this file, and keys in the environment go before it.

In PostHog, also turn on "Discard client IP data" in the project settings.

## On the Mac

- Code: `Sources/MonitorCore/TelemetryWire.swift` (keys, scrubbing, crash
  file, both wire formats, queue, install id; unit tested),
  `Sources/ResourceMonitor/TelemetrySender.swift` (sending, on one private
  serial queue, ephemeral `URLSession`, 15 s timeout, no cookies or cache) and
  `Sources/ResourceMonitor/CrashCapture.swift` (crash files).
- Data folder: `~/Library/Application Support/Mecres/ResourceMonitor/`
  (`telemetry_id`, `unsent.json`, `crashes/`, `outbox/`).
- Keys are read from the app's `Info.plist` (`MecresSentryDSN`,
  `MecresPostHogKey`, `MecresPostHogHost`), which `scripts/make-app.sh` fills
  from the `SENTRY_DSN`, `POSTHOG_KEY` and `POSTHOG_HOST` environment
  variables. A malformed value turns that half off; the app runs normally.
  A PostHog key that doesn't start with `phc_` is refused, so a personal
  key can't be built in by mistake.
- Crash file kinds: `hang` (the window stopped answering, docs/WATCHDOG.md),
  `objc_exception` (message is `name: reason`, scrubbed)
  and `signal` (message is the signal name, `code` its number). File names:
  `crash-<unix time>-<signal number or "exception">.json`. Frames outside
  the app binary are written as `other`.
- Events sent: `app_opened` (mode), `display_mode_chosen` (mode),
  `screen_viewed` (screen; the Activity tabs are `activity_disk`,
  `activity_memory`, `activity_cpu` and `activity_network`), `alert_switch_changed` (alert, enabled),
  `refresh_rate_set` (refresh_secs), `alert_shown` (kind), `alert_clicked`
  (kind), `activity_opened`, `self_usage` every hour (self_mem_mb,
  self_cpu_pct) and `session_ended` at quit.
- A send that gets no answer, a timeout, 408, 429 or a 5xx is tried again.
  Any other 4xx is a refusal for good, so that batch or crash file is
  dropped instead of being retried forever.
- AppKit catches exceptions thrown while it handles a click or a key. The app
  goes on; the first one of each run is reported at the next start.
- Tests: `--self-test` runs the whole sender with a server of its own, so
  nothing leaves the Mac. In CI (`MRM_LIVE_TEST=1`) it also sends one event,
  one log line and one report to the real servers, marked `test`.
- Limits: a
  crash from running out of stack can't run the signal handler, so it isn't
  reported. macOS still writes its own crash report in both cases.
