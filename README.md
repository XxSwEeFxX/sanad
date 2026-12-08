# سند (Sanad)

The assistant layer for the phone: the chat is the surface, apps are things it opens.

This repository holds سند's own packages. The first one is the daemon proof.

## What is here

- `daemon/` the launch daemon source: `sanad.m`, its embedded `Info.plist`, and the entitlements it is signed with.
- `launchd/` the LaunchDaemon plist. It goes to `$JBROOT/basebin/LaunchDaemons`, which is the only directory RootHide's launchd hook injects from. A plist anywhere else is in no scan path and `launchctl bootstrap system` fails with 125.
- `debian/` control, postinst and postrm.
- `tools/diag` one command that says why the daemon is or is not up.
- `docs/steps-1-2-spec.md` the phrase table and banner spec for the next slice.
- `build.sh` the cross build: clang on Linux, iPhoneOS SDK, ld64.lld, ldid for the ad-hoc signature.

## What the daemon does

Comes up at boot from launchd and stays up. Reports the frontmost app from BackBoard's application states, because SpringBoard's own `SBSCopyFrontmostApplicationDisplayIdentifier` returns NULL to a root daemon. Posts one local notification naming the app in front, then logs every frontmost change to `/var/mobile/sanad/sanad.log`.

It opens nothing, sends nothing, and touches no network.

## Build

    ./build.sh

Needs clang with the iPhoneOS SDK, `ld64.lld`, and `ldid`. Paths are at the top of the script.

## Install

Install the deb, then `/var/mobile/sanad/diag` prints the job, the boot marker, the state and the log.
