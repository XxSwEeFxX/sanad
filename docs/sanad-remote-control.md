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
| `youtube_search` | `{"q": "<text>"}` | opens YouTube on the results for that search |

`open_app` only accepts bundle ids on a short allow-list, and the allow-list is
checked twice: once in the relay and once more in the daemon's launcher. The
list is WhatsApp and YouTube.

`youtube_search` is shaped so it cannot become a general URL opener. The scheme
and the host are fixed in the daemon's binary (`https://www.youtube.com/results?
search_query=`), no scheme or host ever crosses in a command, the query is
trimmed, refused when empty, refused over 200 bytes, and percent-encoded with
`& = ? # + % ;` removed so it cannot add a second parameter. It opens the URL
through the same LaunchServices path the launcher uses. It cannot press play:
search results are as far as this goes, and the finger stays his.

There is no shell, no file read outside the state answer, no settings change,
no install, and no way to add a verb from the outside.

## The rate cap

At most thirty accepted commands a minute. Past that the relay refuses with
`rate-limited`, logs it, and publishes that refusal once. A leaked topic should
not turn the phone into a toy.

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

## Verified on the phone

First round trip, 2026-12-09, deb 0.2.5, app 0.1.9, daemon pid 1488 session
s-20261209-011514-7c28d6. A `state` command published to the command topic was
accepted, run, and its result published on the result topic about a second
later:

    {"v":1,"id":"probe-1796771760","ts":1796771761.0133519,"verb":"state","ok":true,
     "error":null,"result":{"daemon":{"version":"0.2.5","pid":1488,
     "session":"s-20261209-011514-7c28d6"},
     "last_front":{"bundleId":"net.whatsapp.WhatsApp","name":"WhatsApp",
     "ts":"2026-12-09T01:15:50.804+02:00"},
     "state_now":{"bundleId":"net.whatsapp.WhatsApp","name":"WhatsApp",
     "ts":1796771750.8051748}}}

What that establishes: the daemon holds the stream, the gate opens on the
switch, a command is accepted with its freshness and id checks, the verb runs,
and the result reaches the second topic. What it does not establish: `open_app`
(never exercised from the relay), behaviour across sleep and network changes
(the reconnect path is written but has not been observed), and the revocation
story (regenerating a topic is manual and untested).

The launchd route that came before it is dead and should not be revived: the
helper's job would not load through `launchctl bootstrap` on this phone, and the
relay inside the daemon removed the need for it.
