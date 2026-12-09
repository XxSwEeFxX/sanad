# سند (Sanad)

The assistant layer for the phone: the chat is the surface, apps are things it opens.

This repository holds سند's own packages. The first one is the daemon proof.

## What is here

- `daemon/` the launch daemon source: `sanad.m`, `sanadlog.c`/`.h` (the logger), the embedded `Info.plist`, and the entitlements it is signed with.
- `launchd/` the LaunchDaemon plist. It goes to `$JBROOT/basebin/LaunchDaemons`, which is the only directory RootHide's launchd hook injects from. A plist anywhere else is in no scan path and `launchctl bootstrap system` fails with 125.
- `debian/` control, postinst and postrm.
- `tools/diag` one command that says why the daemon is or is not up, and moves a log bundle.
- `tests/` host tests for the logger: rotation, redaction, bundle, handover, cleanup.
- `docs/debug-console-spec.md` the log contract and the panel spec the tweak will read.
- `docs/steps-1-2-spec.md` the phrase table and banner spec for the next slice.
- `docs/sanad-remote-control.md` the remote control relay inside the daemon: the switch, the two topics, the two verbs, the plaintext results, and the first verified round trip on the phone.
- `docs/sanad-verbs-v2-proposal.md` the proposed next verb list, and what stays out of it.
- `docs/sanadprobe.md` -- the one-shot probe binary in deb 0.2.7 and how to read its output
- `docs/parked.md` -- where Sanad stopped on 2026-12-09 and the next step when it is picked up
- `build.sh` the cross build: clang on Linux, iPhoneOS SDK, ld64.lld, ldid for the ad-hoc signature.

## What the daemon does

Comes up at boot from launchd and stays up. Reports the frontmost app from BackBoard's application states, because SpringBoard's own `SBSCopyFrontmostApplicationDisplayIdentifier` returns NULL to a root daemon. Posts one local notification naming the app in front, then logs every frontmost change to `/var/mobile/sanad/sanad.log`.

It opens nothing, sends nothing, and touches no network.

## Logging

Every event is one JSON object per line in `/var/mobile/sanad/sanad.jsonl`: level
(DEBUG, INFO, WARNING, ERROR), timestamp with milliseconds, session id, module,
function, operation, input and output payloads, duration, and on failure the
error, a stack trace and the state that was live at the time. Secrets are
redacted before anything is written.

The lifecycle is save, send, delete. `diag export` writes one bundle
(`exports/latest-bundle.txt`) and records a pending handover with its sha256.
`diag handover` confirms it, and only then is the log cleared, down to its last
50 records. If the handover never confirms, nothing is deleted. The same two
steps work with no terminal: create `export-request` or `handover-ok` in
`/var/mobile/sanad` from a file manager.

Set the level with one word in `/var/mobile/sanad/log-level`. The contract and
the panel spec are in `docs/debug-console-spec.md`.

## Build

    ./build.sh

The logger is plain C and has host tests that need no SDK:

    sh tests/run_tests.sh

Needs clang with the iPhoneOS SDK, `ld64.lld`, and `ldid`. Paths are at the top of the script.

## Install

The daemon package, newest build at a link that never moves:

    https://github.com/XxSwEeFxX/sanad/releases/download/deb-latest/sanad-daemon-latest.deb

The app for TrollStore, same idea:

    https://github.com/XxSwEeFxX/sanad/releases/download/tipa-latest/Sanad-latest.tipa

Give the version string separately from the link: the versioned asset names are
replaced on every build, so a versioned link only works until the next one.

After installing the deb, `/var/mobile/sanad/diag` prints the job, the boot
marker, the session, the state and the log tail.

### Sileo source

The build already writes a full package index to the `gh-pages` branch:
`Packages`, `Packages.gz`/`.bz2`, `Release`, `CydiaIcon.png`, `index.html` and
the `pool/`. The repo is therefore one setting away from being a Sileo source.
The switch is not the build's to flip: enable Pages on `gh-pages` (repo
Settings, Pages, Source: `gh-pages` branch) to get the source URL
https://xxsweefxx.github.io/sanad/ . Until that is on, that URL serves GitHub's
"Site not found" page.
