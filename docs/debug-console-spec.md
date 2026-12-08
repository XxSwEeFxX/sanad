# سند debug console: data contract and panel spec

The rule from the user: a failure produces one file he can paste back, and the
log is saved, sent, then deleted. Nothing accumulates on the phone.

This document is the contract. The daemon side is built (version 0.2.0). The
panel waits for the tweak, because there is no UI to put it in yet.

## Who writes, who reads

The daemon is the only writer. The tweak's panel reads the same files. It must
never open its own log stream, because two writers produce two half stories and
neither can be trusted when something goes wrong.

Everything the panel needs is a file:

| Path | What it is |
| --- | --- |
| `/var/mobile/sanad/sanad.jsonl` | the log, one JSON object per line, append only, rotated at 512 KB with 3 copies |
| `/var/mobile/sanad/sanad.log` | the same events as plain text, for `tail` |
| `/var/mobile/sanad/last-error.json` | the newest failure as one self-contained record |
| `/var/mobile/sanad/session.json` | the session id, segment, start time, pid, version, device |
| `/var/mobile/sanad/handover.json` | the last bundle, its sha256, and whether it was handed over |
| `/var/mobile/sanad/exports/` | bundles waiting to be sent, plus `latest-bundle.txt` |
| `/var/mobile/sanad/log-level` | one word: `DEBUG`, `INFO`, `WARNING`, `ERROR` |
| `/var/mobile/sanad/export-request` | create this file and the daemon writes a bundle |
| `/var/mobile/sanad/handover-ok` | create this file and the daemon confirms the handover and clears the log |

## The record

Every line is one JSON object, schema 1:

```json
{"schema":1,"ts":"2026-12-08T23:20:01.123+02:00","level":"ERROR","pid":142,
 "session":"s-20261208T231001-a1b2c3","segment":0,
 "module":"frontmost","fn":"poll_frontmost","op":"frontmost.poll","dur_ms":88.512,
 "msg":"BKSApplicationStateMonitor returned nothing usable",
 "in":{"installed":0},"out":null,
 "err":{"domain":"posix","code":13,"desc":"Permission denied"},
 "stack":["poll_frontmost+0x14","main+0x2f0"],
 "state":{"route":"none","installed":0}}
```

- `ts` is local time with milliseconds and an explicit offset.
- `level` is `DEBUG`, `INFO`, `WARNING` or `ERROR`. Errors are written even when
  the level filter is set above them.
- `module` and `fn` say where it happened; `op` is a stable dotted name the
  panel can group by.
- `dur_ms` is how long the operation took.
- `in` and `out` are the payloads, JSON when the caller passes JSON.
- `err`, `stack` and `state` appear on failures. One failed operation is one
  record, not a trail of four.
- `session` is minted at daemon start; `segment` increments each time the log is
  cleared, so a bundle never mixes two runs by accident.

Nothing is written that has not been through the redactor: keys named `token`,
`password`, `passcode`, `secret`, `key`, `authorization`, `cookie`, `credential`,
`cvv`, `card_number`, `pin`, `private_key`, `session_id` and their `_token`,
`_secret`, `_key`, `_password` compounds have their values replaced with
`[redacted]`, and `token=`, `password=` and `Bearer <x>` patterns in free text
are redacted too. Vault entries are never logged at all.

## The bundle

One file, made to be sent. `sanad-bundle-<session>-<n>.txt` in `exports/`, with
a copy at `exports/latest-bundle.txt` and a best-effort mirror in
`/var/mobile/Media/sanad/` so a file manager can reach it.

    sanad bundle
    session: s-...
    segment: 0
    generated: ...
    daemon: version=0.2.0 pid=... uptime=...s level=INFO
    device: iPhone11,2 arm64e iOS 16.3.1
    counts: DEBUG=.. INFO=.. WARNING=.. ERROR=.. records=..
    --- last error
    {the newest ERROR record, or (none)}
    --- records 1..N of N, JSONL, newest last
    {one JSON object per line}
    --- end of bundle

A human can read it; a parser can take the section after `--- records` and feed
it to `jq`. That is deliberate: one file has to serve both the paste-back case
and the machine case.

## The lifecycle

1. The daemon writes as it goes. Rotation caps the whole log at about 2 MB.
2. Export writes one bundle and records a **pending** handover with its path,
   size, record count and sha256 in `handover.json`.
3. The bundle is sent (WhatsApp, AirDrop, whatever).
4. Handover is confirmed by creating `handover-ok` (or `SIGUSR2`, or
   `diag handover`). The daemon re-hashes the bundle. If it is missing or has
   changed, the confirmation is refused, a WARNING is written, and **nothing is
   deleted**.
5. On a confirmed handover the daemon keeps the last 50 records as a rolling
   tail, deletes the rotated copies, trims the plain log to its last 30 lines,
   increments the segment, and logs that it did so.

A log deleted before it reaches the reader is worse than a full disk, so the
delete only happens after a verified handover.

## The panel (waits for the tweak)

Hidden by default. Opened by a gesture the tweak owns (its call, not the
daemon's). It reads the files above; it writes nothing except the two trigger
files.

Layout, top to bottom:

1. **Header**: session id, segment, uptime, level selector, record counts.
2. **Live tail**: the last 200 records, newest at the bottom, auto-scrolled
   unless the user has scrolled up. Refreshes every 2 s by reading
   `sanad.jsonl` from the last offset it saw. Each row shows time, level,
   `module.fn`, `op`, duration and the first line of `msg`. Tapping a row
   expands the full record as pretty-printed JSON.
3. **Level filter**: DEBUG / INFO / WARNING / ERROR chips, default WARNING.
   Setting the level also writes `log-level` so the daemon stops emitting what
   the panel is hiding.
4. **Errors only** toggle: filters to `last-error.json` and any record with
   `level == ERROR`.
5. **Copy for AI**: one tap puts the current bundle text on the pasteboard. It
   calls the same export path, so the clipboard holds exactly what a file
   handover would contain, and it names the session in the copied header so a
   reply can be matched to a run.
6. **Export JSON**: creates `export-request`, waits for `exports/latest-bundle.txt`
   to change, then opens the share sheet on that file. After the share sheet
   reports success it creates `handover-ok`; if the user cancels, it does not,
   and the log stays.
7. **Empty and error states**: no session file means the daemon has never run;
   say so plainly rather than showing an empty console. A missing bundle after
   a share attempt is a failure to surface, not to swallow.

Rules the panel must keep:

- Read the daemon's stream. Never start a second one.
- Never clear the log itself. Clearing only happens through a confirmed
  handover.
- Never display or copy a vault secret, and never widen the daemon's redaction.
- Show `dur_ms` and `stack` on errors, because they are what turns "it broke"
  into a fix.

## What is built now, and what waits

Built in the daemon (0.2.0): the JSONL record with session, module, function,
payloads, duration, stack and state; the four levels; the level file; rotation;
redaction; `last-error.json`; the bundle; the handover record with sha256; the
confirmed-handover cleanup with a rolling tail; the two trigger files and
`SIGUSR1`/`SIGUSR2`; `diag export` and `diag handover`.

Waits for the tweak: the panel itself. It is a reader of the files above, so it
needs no new daemon work to start.
