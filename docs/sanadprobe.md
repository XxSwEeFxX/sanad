# sanadprobe: the one-shot touch/capture probe (deb 0.2.7)

A diagnostic binary shipped in the daemon package. It answers one question with
one run: from a root process on this phone, can we inject a tap, and can we read
the screen. It is not touch control and it changes nothing on the device.

## Run

    /var/mobile/sanad/sanadprobe

The postinst copies it there from `usr/libexec/sanad/sanadprobe`, so the path is
stable and outside the jbroot. Run it with the home screen showing and the app
switcher closed. It prints a fixed block of numbered lines and exits; nothing is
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

## Signature

Signed ad-hoc with empty entitlements, same as the other binaries in the
package. If lines 1-4 come back `NO`, suspect the signature before the phone and
add the HID entitlements in the next build.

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
