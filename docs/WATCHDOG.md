# Stuck work, and how it comes back

Everything slow runs away from the window's thread. A disk or a network drive
that stops answering can hold such work forever, so it is watched and brought
back. The rules are the same as on Windows.

## How it is noticed

`Sources/MonitorCore/Watchdog.swift` holds the rules. Work says when it starts
and stops and beats after each small step (one folder, one file). Resting is
never stuck. Work without a beat for longer than the module's limit is. The app
checks on every reading. Sleep doesn't count.

## What happens then

1. **After the limit:** it is noted.
2. **After twice the limit:** the work is told it was replaced, and the module
   starts again on a queue of its own. macOS can't cancel a file call that
   hangs, so the old work may come back later; it checks first and then changes
   nothing.
3. A module that hangs again is replaced after 5 minutes at the earliest, then
   10, 20 ... up to once a day, so old work can't pile up.

Each step is a Sentry log line with the module's name and nothing else.

| Module | Limit | When it is replaced |
|---|---|---|
| Folder watcher | 60 s | A new one watches the same drives from now on |
| Folder sizes (screen and read ahead) | 60 s | The scan ends with what it had counted |
| App sizes for the storage card | 60 s | Tried again in an hour |
| Signatures | 120 s | The program it hung on counts as "unknown"; the rest goes on |
| Network list | 30 s | Shown as empty, read again at the next reading |
| Sender for Sentry and PostHog | 120 s | Queued events are lost, crash files are kept |

Requests (feedback, support, tickets) end by themselves after 15 to 20 seconds, and
`nettop` is stopped after 5. Looking up a host name ends when macOS gives up;
at most four run at once.

## The window

One small thread asks the main thread for a sign of life every 15 seconds
(`WorkGuard.swift`). Silent for two minutes: a "hang" report is written for the
next start to send, and the app starts again without opening its window. Within
10 minutes of its start it only writes the report, so it can't restart in
circles. Menus, message boxes and macOS' own question about the keychain don't
count.

Quitting waits at most a second for the folder watcher and two for the sender.

## Damaged files

`settings.json` that can't be read as a whole is put aside as
`settings.damaged.json`, and the last good settings (`settings.backup.json`)
are used. Without those the settings start again with sharing off. A mistake in
a file edited by hand while the app runs changes nothing. An activity log that
couldn't be written (a full disk) is written again each minute until it works.

## No deadlocks

No code calls out while holding a lock, and nothing waits on the main thread.
The only lock taken while holding another is a pulse's own, which never leads to
a third.
