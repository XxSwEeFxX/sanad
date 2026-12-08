# سند: the app and the daemon, one contract

v1.0, 9 December 2026. Written from the shipped 0.2.0 package and the source at
`main`, not from a summary. Everything in section 1 is what the code does today.
Sections 3 to 5 are the agreement both builders work to.

Two packages, one product:

- `com.abdullah.sanad` (deb): the daemon. Always up, knows what is in front,
  keeps the log. The senses and the clock.
- `com.abdullah.sanad.app` (tipa): the app. Chat, mic, model, notifications,
  debug console, opens apps. The face and the brain.

The app must not reuse the daemon's bundle id: the daemon's embedded
`CFBundleIdentifier` is already `com.abdullah.sanad`.

The banner and the orb over other apps are the tweak inside the deb. A
TrollStore app cannot draw over another app. The app carries the same visual
language inside itself so it reads as one product.

## 1. What the daemon exposes today (0.2.0)

Runs as root from `launchd`, `KeepAlive`, `ThrottleInterval` 10. Entitlements:
`platform-application`, `com.apple.private.security.no-sandbox`,
`storage.AppBundles`, `storage.AppDataContainers`,
`com.apple.springboard.CFUserNotification`, TCC `SystemPolicyAllFiles`.

Loop: poll the frontmost app every 2 s, rewrite `state.json` when it changes,
post one notification at boot. No network code, no socket, no XPC, no Mach
service, no Darwin notification, no URL scheme. Verified against the binary:
none of `notify_post`, `socket`, `bind`, `listen`, `accept`, `xpc`,
`CFMessagePort`, `mach_` appear in it.

Its whole surface is files in `/var/mobile/sanad`, created by `postinst` as
root, mode 755.

### Daemon to app (read only)

| Path | Content |
| --- | --- |
| `state.json` | `{route, installed, bundleId, name, ts}`: current frontmost app, rewritten on every change |
| `boot.json` | `ts, pid, uid, boot, version, device, session` |
| `session.json` | session id, segment, start |
| `sanad.jsonl` | the log, one JSON object per line. The `frontmost.change` records at INFO are the switch history |
| `last-error.json` | the newest failure, one self contained record |
| `last-notification.json` | `title, body, route, ts` |
| `handover.json`, `exports/` | log bundles, their sha256, whether they were handed over |

### App to daemon (today)

| Path | Effect |
| --- | --- |
| `export-request` | create it, the daemon writes a log bundle |
| `handover-ok` | create it, the daemon verifies the bundle and clears the log |
| `log-level` | one word: `DEBUG`, `INFO`, `WARNING`, `ERROR` |

`SIGUSR1` and `SIGUSR2` do the first two. An app cannot signal a root daemon.

## 2. What blocks the pair today

1. **The app cannot write any of it.** `postinst` chmods `/var/mobile/sanad`
   and `exports/` to 755 owned by root, and the daemon writes its files as root
   644. `mobile` can read, cannot create. The two trigger files and `log-level`,
   which `docs/debug-console-spec.md` says the panel writes, are not writable by
   any app as shipped. This breaks before any UI does.
2. **Nothing pushes.** `state.json` changes whenever he switches apps, but the
   app only learns it by re-reading the file.
3. **No command path.** The daemon opens nothing, so `افتح الواتس` cannot go
   through it.
4. **`frontmost.change` is unstructured.** The change lives only in the human
   `msg` (`frontmost X -> Y (route=Z)`), `in`/`out` are NULL, so the app's
   history view would be string parsing.

## 3. The app side

### What it reads

- Daemon up or not: `boot.json` pid against a live `kill(pid, 0)`, plus the age
  of `boot.json` and `session.json`.
- Frontmost now: `state.json`, re-read once a second while the app is in front.
  It is a 200 byte file and the daemon already polls at 2 s.
- History: `sanad.jsonl`, filtered to `op == "frontmost.change"`, newest last.
- Failures: `last-error.json`.

### What it writes

Only `inbox/`, one file per command, and `log-level`. It never writes the log
and never clears it except through a confirmed handover, as
`docs/debug-console-spec.md` already requires.

### When the daemon is down

The app opens on its own: chat, mic, model, notifications, opening apps by URL
scheme. No feature is behind a dialog and nothing blocks. Where the daemon's
answer would appear, the app says it plainly in one line, `الدايمون مش شغال`
with a tap that opens the console. It never shows an empty panel and never
pretends a stale `state.json` is live: if `boot.json` is older than the current
boot or the pid is gone, the daemon is down, whatever the files say.

### Console (in v1)

The panel in `docs/debug-console-spec.md`, inside the app: header with session
and segment, live tail of the last 200 records, level chips that also write
`log-level`, errors only, export then share then `handover-ok` on a confirmed
share, and Copy for AI from the same export path.

## 4. The inbox, app to daemon

`postinst` creates `/var/mobile/sanad/inbox` and `/var/mobile/sanad/out` owned
`mobile:mobile`, mode 755. One command per file:

```json
{"cmd":"ping"}
{"cmd":"set_level","level":"DEBUG"}
{"cmd":"export"}
{"cmd":"open_app","bundle_id":"net.whatsapp.WhatsApp"}
```

The daemon handles it in the same loop iteration as `service_triggers()`, writes
`/var/mobile/sanad/out/<same name>.json` as `{"ok":true,"result":{...}}` or
`{"ok":false,"error":"..."}`, and moves the command into `inbox/done/`. No new
privileges, no socket, nothing that can block the loop.

For v1 the app opens apps itself by URL scheme and the daemon only observes.
`open_app` is reserved in the shape above so that routing actions through the
daemon later is one handler, not a redesign. When that happens the daemon
executes it in-process, not through a shell.

## 5. Changes the deb owner has to make, in order

1. `postinst`: create `inbox/` and `out/` owned `mobile:mobile` mode 755, and
   keep `sanad.jsonl`, `state.json` and `boot.json` world readable. Two lines.
   **Without this the app cannot write a single thing and the console cannot
   work at all.**
2. `sanad.m`: pass structured `in`/`out` on `frontmost.change`
   (`{"from":..,"to":..,"route":..}`). One line.
3. `sanad.m`: the file command handler from section 4, about 40 lines, in the
   existing loop. Unknown `cmd` answers `{"ok":false,"error":"unknown"}` and
   never logs at ERROR.
4. Nothing else. 0.2.0's logging, rotation, redaction and handover lifecycle
   stay exactly as they are.

Only if a push is ever needed: a unix socket at `/var/mobile/sanad/sanad.sock`
created 0666 by the daemon. An app needs no entitlement to connect to a
filesystem socket. Not in v1.

## 6. The one thing to verify on device

Reading `/var/mobile/sanad` from the app. TrollStore signed apps can carry
`platform-application` and `com.apple.private.security.no-sandbox`, which should
be enough; confirm it on the first launch rather than assuming it. If the
sandbox refuses, the fallback needs no entitlement: the daemon writes a copy of
`state.json` and `boot.json` into the app's own container, which it finds by
bundle id under `/var/mobile/Containers/Data/Application/*/`.

## 7. The harmony test

Install the deb, open the app: it reports the daemon up with its session id.
Tap `افتح واتساب`: WhatsApp opens. Come back: the app shows `قدامك دلوقتي
واتساب`, the switch and its time taken from the daemon's own files.

That is the thing worth proving. The app acted, the daemon saw it, and the app
read the daemon's account of what happened instead of trusting its own. If the
daemon is not up, the same tap still opens WhatsApp and the app says the daemon
is down. Both outcomes are a pass; a silent empty panel is not.
