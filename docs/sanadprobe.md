# sanadprobe: the one-shot touch/capture probe (deb 0.2.7)

A diagnostic binary shipped in the daemon package. It answers one question with
one run: from a root process on this phone, can we inject a tap, and can we read
the screen. It is not touch control and it changes nothing on the device.

## Run

Two routes. The first needs no exec at all and is the one to try first.

**Through the daemon** (no exec, nothing to sign):

    sudo touch /private/var/mobile/sanad/run-probe
    sleep 6
    cat /private/var/mobile/sanad/probe.txt

The daemon checks for that flag on every pass, runs the same block in-process
and leaves it in `probe.txt`, mode 0644 so a mobile process can read it too.
Use the `/private/var` path: a root shell on a RootHide phone can have its own
`/var/mobile`, and `/private/var/mobile/sanad` is the directory the daemon and
the app both use.

**Standalone**, once the binary is signed like the daemon:

    /var/mobile/sanad/sanadprobe

The postinst copies it there from `usr/libexec/sanad/sanadprobe`. On a RootHide
phone that copy can land in the jbroot's own `/var/mobile` instead of the real
one, so if the path is missing look under the jbroot, or use the daemon route
above. Run it with the home screen showing and the app switcher closed. It prints a fixed block of numbered lines and exits; nothing is
installed, no file is written, and the framebuffer path is attempted once.

## What the lines mean

| line | what it answers |
| --- | --- |
| 0 | who it runs as. `NOT root` means the rest does not count |
| 1 | `IOHIDEventSystemClientCreate` |
| 2 | HID client, plain type |
| 3 | HID client, admin type |
| 4 | building the digitizer hand/finger events |
| 5 | display size from the framebuffer |
| 6 | display size from UIKit (points x scale) |
| 7 | the one tap, with the exact spot and the coordinate space it used |
| 8 | the framebuffer surface |
| VERDICT | touch injection yes/no, screen capture from a root process yes/no |

Every stage runs in a forked child behind a pipe with `alarm(3)`, so a call that
hangs reports `NO (child killed by signal N)` or `NO (no answer)` instead of
hanging the run.

The tap goes to the top edge of the status bar strip. The probe prints where it
tapped and says plainly that it cannot see whether the tap landed: line 7 can
only report that the event was built and dispatched. Whether anything happened
on screen is something the person running it has to report.

## Signature, and the run that was killed

0.2.7 shipped the probe signed ad-hoc with an empty entitlement dictionary,
while the daemon is signed with `platform-application`,
`com.apple.private.security.no-sandbox` and the storage and notification
entitlements. On the phone, the daemon runs and the probe was killed at exec
with no output at all: the shell it was launched from judged it by that empty
signature, not the phone's hardware. The empty set was the only difference
between the two binaries' signatures.

From 0.2.8 the probe and `sanadctl` are signed with the daemon's own
entitlements file, so a shell launch is no longer the odd case. The daemon route
above does not depend on that at all: it runs the same code in a process that is
already running and already trusted.

If lines 1-4 come back `NO` even then, the next thing to try is the HID
entitlements (`com.apple.private.hid.client.event-dispatch` and
`...event-monitor`), which are deliberately not in this build: the first run
should tell us whether they are needed instead of guessing.

## What a good result buys

- touch injection `YES`: blind taps are possible from the daemon, which is the
  floor for anything that presses a button for the user. Design still goes back
  before it is built.
- screen capture `YES`: the daemon can see what is on screen, so a tap can be
  confirmed instead of guessed.
- both `NO`: the honest downgrade is that the daemon can open an app but cannot
  act inside it, and the watching half needs a SpringBoard tweak.

See `docs/sanad-remote-control.md` for the relay and verb surface this sits next
to.

## Status

Not yet run on the phone as of 2026-12-09 06:20 EET.

The probe binary itself has not changed since it was introduced: sha256
`5fba08426f726854d214e1ddd81f4c88d9914339a6c66aa80bee4b9daa3ed56c` in
0.2.7.ci.21, ci.22 and ci.23. Those builds differ only in the version string in
the package metadata.
