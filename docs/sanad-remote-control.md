# The remote control helper

A second daemon in the same deb, `com.abdullah.sanad.control`, running
`/usr/libexec/sanad/sanadctl`. It is the only part of sanad that touches the
network. It runs as `mobile`, has no entitlements, and it is **off by default**:
until the switch in the console says otherwise it does nothing at all.

## The switch

The console (التشخيص tab) has a section called **التحكم عن بعد** with one switch.
The switch writes one byte to `/var/mobile/sanad/control/enabled`: `1` or `0`.
The helper reads that file every five seconds and starts or stops everything
from it. Turning it off is the whole kill switch; there is nothing else to
revoke.

## The two topics

At first run the app makes two random topics, 32 characters each, from
`arc4random`, and writes them to `control/topic-cmd` and `control/topic-res`.
They are shown in the console with a copy button so he can send them once.

The transport is `ntfy.sh`: the helper holds a stream open on
`https://ntfy.sh/<topic-cmd>/json` and publishes to `https://ntfy.sh/<topic-res>`.

**The topic name is the capability.** ntfy has no accounts and no passwords
here; a topic is public to anyone who knows its name, and the name is the only
thing between a stranger and the two verbs. That is a deliberate trade: the
alternative was hand-rolled crypto with a key that has to cross a chat, and a
key in a chat is worse than a long random name. It is stated to him in those
words in the console.

## What a command looks like

One JSON object published to the command topic:

    {"id": "<unique>", "verb": "state", "ts": 1765240000, "args": {}}

The helper accepts a message only when:

- the ntfy event is `event == "message"`;
- `id` is present and has not been seen before (the last 200 ids are kept in
  `control/seen`, so a replay is dropped);
- `ts` is within five minutes of the phone's clock (an old message replayed
  from ntfy's cache is dropped);
- `verb` is one of the two below.

Freshness and the id check are the whole of the replay defence. There is no
signature and no shared secret.

## The two verbs

| verb | args | what it does |
| --- | --- | --- |
| `state` | none | answers with the frontmost app and the last few `frontmost.change` records the daemon already logs |
| `open_app` | `{"bundle": "net.whatsapp.WhatsApp"}` | opens that app |

`open_app` only accepts bundle ids on a short allow-list. The list is checked
in the helper and again in the daemon, so a message that gets past one check
still does not reach the launcher. WhatsApp is the only entry today.

There is no shell, no file read outside the state answer, no settings change,
no install, and no way to add a verb from the outside.

## Results, and the part that is not private

Results are published to the second topic as plain JSON:

    {"v": 1, "id": "<same id>", "ts": 1765240003, "verb": "state", "ok": true,
     "result": {...}, "error": null}

**The results are not encrypted.** They travel in plaintext over HTTPS to ntfy
and they sit in ntfy's cache in plaintext for up to twelve hours. Anyone who
learns the result topic can read them, and ntfy itself can read them. So: do not
put a secret in a command's args and expect it back, and treat the result topic
with the same care as the command topic. The state answer is the name of the
frontmost app and timestamps, which is why plaintext was accepted here.

## Reconnecting, and the log

The helper backs off from one second, doubling to a five minute ceiling, and
stays there. It never retries in a tight loop. It writes exactly one line when
the stream comes up and one when it drops, into `control/control.log`, which
rotates at 64 KB. ntfy is a single server with no redundancy, so a drop is
expected sometimes and the log is how he tells a drop from a dead helper.

## Files

    /var/mobile/sanad/control/       owned by mobile, mode 700
      enabled        0 or 1, the switch
      topic-cmd      the topic commands arrive on
      topic-res      the topic results go out on
      seen           ids already run, capped at 200
      control.log    one line on connect, one on drop

Regenerating a topic is deleting the file and reopening the console; the app
makes a new one and the old topic stops being read. That is the revocation
story, and it is worth knowing that it is manual.

## What is not verified

The helper has been compiled, signed, and packaged, and the postinst that
installs it has been reviewed here. It has not run on the phone yet: nothing in
this document has been observed working on a device.

## If the switch is locked

The console decides this from what is on disk, not from a version string.

- No `sanadctl` anywhere (the stable copy or the one in the jbroot) means the
  installed deb predates the helper, and the switch stays locked.
- A `sanadctl` present but no `control/` means the deb is new and the postinst
  never finished, so `com.abdullah.sanad.control` was never handed to launchd.
  The app makes `control/` itself in that case, because it runs as the same user
  the helper runs as, and the console says so and offers the one command that
  registers the job:

      launchctl bootout system/com.abdullah.sanad.control
      launchctl bootstrap system <the plist path it prints>

That is the only step the app cannot do for itself: registering a root daemon.

## Why root sets the folder up on every start

The deb can arrive through a package manager that does not finish the postinst,
and then `control/` is either missing or owned by root, which looks to the app
exactly like an old deb. From 0.2.4 the daemon does the part that needs root
itself, on every start: it makes `control/` owned by mobile (0700), makes the
five files inside it, and writes stable copies of both launchd plists into
`/var/mobile/sanad`. If `control/enabled` says 1 it also registers the helper's
job with launchd.

The app cannot do any of that, so the switch asks the daemon over the inbox
(`control_reload`), and the only manual step left is restarting the daemon once
after a new deb lands, with no path in it:

    launchctl kickstart -k system/com.abdullah.sanad.daemon
