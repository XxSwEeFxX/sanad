# Verbs v2 -- a proposal, not a build

The pipe is proven: one command in, one result out, about a second. v1 has two
verbs (`state`, `open_app`). This is what I would add next and, more important,
what I would keep out.

## The rule each verb has to pass

1. It does one thing that can be described in one sentence.
2. Its args are a closed set. No free-form text, no URLs, no file paths.
3. What it returns is system state, not the user's content, unless the user has
   said yes to that specific content.
4. If the topic leaks, the damage is bounded by the verb list and is reversible
   or trivial.

## Proposed

### `status` (read, no args)

    -> {"version":"0.2.5","pid":1488,"uptime_s":412,
        "relay":"up","last_verb":"state","last_result_ts":1796771761}

Everything needed to answer "is it alive and is the pipe open" without reading
the log. Blast radius: the same facts `state` already gives, plus an uptime.

### `battery` (read, no args)

    -> {"percent":74,"charging":false,"plugged":false,"low_power":false}

IOKit power source. Blast radius: how much charge the phone has.

### `storage` (read, no args)

    -> {"total_bytes":...,"free_bytes":...}

`statfs` on `/` and `/private/var`. Blast radius: how full the phone is. No file
names, no app sizes.

### `network` (read, no args)

    -> {"type":"wifi"|"cell"|"none","reachable":true}

`SCNetworkReachability`. Deliberately **not** included: the SSID, the carrier
name, the IP address, the signal strength. Those identify the person's location
and network, and nothing in the product needs them.

### `now_playing` (read, no args) -- narrow on purpose

    -> {"playing":true,"app":"Music"}

**No title, no artist, no album.** A song title is the first payload in this
product that is the user's content rather than system state, and music says
things about a person that a battery percentage does not. If he wants the
metadata later, that is a separate yes and a separate verb (`now_playing_full`),
not a quiet widening of this one.

### `media` (action, closed args)

    {"action":"play"|"pause"|"toggle"|"next"|"previous"}

    -> {"ok":true,"action":"pause"}

The first action verb after `open_app`, and the safest shape of one: reversible,
no data, no text, nothing that leaves the phone. Blast radius: someone can pause
his music.

## Considered and rejected for v2

- `open_url {url}` -- a URL is a scheme and a target, so it is a way to place a
  call, open a payment link, or launch a deep link into an app that acts on it.
  Free-form args break rule 2. If it ever comes, it is https-only with a host
  allow-list, and that is a different conversation.
- `type_text {text}` -- can type into WhatsApp and press send. That is sending
  messages as him, and it is the one thing this product must never do from a
  leaked topic.
- `screenshot` -- the whole screen is everything: messages, banking, photos.
  Rule 3 fails completely.
- `notifications`, `location`, `contacts`, `clipboard` -- all content, all
  identifying, none needed for the verbs above.
- Anything that installs, changes settings, or spends money.

## Guard rails that come with v2, regardless of the verb list

- A rate cap in the relay: at most 30 accepted commands a minute, then a drop
  with `rate-limited` logged and published once. A leaked topic should not turn
  the phone into a toy.
- A response size cap so no verb can publish a large payload by accident.
- Every new verb gets a line in `docs/sanad-remote-control.md` with the same
  four questions answered: args, what it touches, what it returns, blast radius.

## What is uncertain until it is tried on the device

`now_playing` and `media` both need MediaRemote. It is a private framework; on a
jailbroken device with the daemon running as root it usually answers, but it may
return nothing without an entitlement. If it does not work on the phone, those
two verbs get dropped rather than hacked around. `battery`, `storage` and
`network` are public APIs and carry no such risk.

## Order I would build them in

1. `status`, `battery`, `storage`, `network` -- all public APIs, all reads, one
   build.
2. `media` and `now_playing` -- one build, together, because they share the
   MediaRemote risk; if the framework does not answer, neither ships.
