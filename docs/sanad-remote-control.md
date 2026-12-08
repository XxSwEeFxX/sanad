# The remote control relay

Since 0.2.5 the relay lives **inside the root daemon**. There is no second
launchd job, no plist to bootstrap and no `launchctl` line for the user to
paste. The earlier design, a separate helper running as `mobile` behind its own
job, is still shipped in the package (`sanadctl` and
`com.abdullah.sanad.control.plist`) but nothing depends on either; they are kept
only so removing them later is a delete.

## The switch

The console (التشخيص tab) has a section called **التحكم عن بعد** with one switch.
The switch writes one byte to `/var/mobile/sanad/control/enabled`: `1` or `0`.
The daemon re-reads that file every two seconds. Switch it off and the stream is
cancelled and the socket closed within about two seconds; switch it on and it
connects. That file is the whole kill switch and the whole gate.

## The two topics

At first run the app makes two random topics, 32 characters each, from
`arc4random`, and writes them to `control/topic-cmd` and `control/topic-res`.
They are shown in the console with a copy button so he can send them once.

The transport is `ntfy.sh`: the daemon holds a stream open on
`https://ntfy.sh/<topic-cmd>/json` and publishes to
`https://ntfy.sh/<topic-res>`.

**The topic name is the capability.** ntfy has no accounts and no passwords
here; a topic is public to anyone who knows its name, and the name is the only
thing between a stranger and the two verbs. Only the topic's length is ever
written to the log.

## What a command looks like

One JSON object published to the command topic:

    {"id": "<unique>", "verb": "state", "ts": 1765240000, "args": {}}

The relay accepts a message only when:

- the ntfy event is `event == "message"`;
- `id` is present and has not been seen before (the last 200 ids are kept in
  `control/seen`, so a replay is dropped);
- `ts` is within five minutes of the phone's clock;
- `verb` is one of the two below.

Freshness and the id check are the whole of the replay defence. There is no
signature and no shared secret.

## The two verbs

| verb | args | what it does |
| --- | --- | --- |
| `state` | none | answers with the frontmost app and the last `frontmost.change` record that was not this app |
| `open_app` | `{"bundle": "net.whatsapp.WhatsApp"}` | opens that app |

`open_app` only accepts bundle ids on a short allow-list, and the allow-list is
checked twice: once in the relay and once more in the daemon's launcher.
WhatsApp is the only entry today.

There is no shell, no file read outside the state answer, no settings change,
no install, and no way to add a verb from the outside.

## Results, and the part that is not private

Results are published to the second topic as plain JSON:

    {"v": 1, "id": "<same id>", "ts": 1765240003, "verb": "state", "ok": true,
     "result": {...}, "error": null}

**The results are not encrypted.** They travel in plaintext over HTTPS to ntfy
and sit in ntfy's cache in plaintext for up to twelve hours. Anyone who learns
the result topic can read them, and ntfy itself can read them. Do not put a
secret in a command's args and expect it back.

## When the phone is asleep

The daemon is a launch daemon, not an app: it is never suspended for being idle,
so the stream stays open while the phone is awake and online. When the phone
sleeps the radios go down and the socket dies; when it moves between Wi-Fi and
cellular the connection is reset. Both are logged as their own line with the
reason (`no-network`, `connection-lost`, `timeout`, `dns`, `tls`), the relay
reconnects with a backoff from one second up to sixty seconds, and ntfy replays
what was published while we were away. Our five minute freshness rule then
drops anything that is no longer worth running.

Honest latency: under a second when the phone is awake. When it is asleep,
until it wakes and the socket comes back.

## Files

    /var/mobile/sanad/control/       owned by mobile, mode 700
      enabled        0 or 1, the switch
      topic-cmd      the topic commands arrive on
      topic-res      the topic results go out on
      seen           ids already run, capped at 200
      control.log    channel up, channel down with the reason, one line per verb

Regenerating a topic is deleting the file and reopening the console; the app
makes a new one and the daemon switches to it on its next two-second check.
That is the revocation story, and it is manual.

## What is not verified

The relay has been compiled, packaged and reviewed here. It has not yet carried
a command on the phone.
