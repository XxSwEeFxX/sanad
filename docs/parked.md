# Parked: where Sanad stopped (2026-12-09)

Parked by Abdullah's decision on 2026-12-09 06:21. He is moving to the other
project, so nothing is being built and nothing is being sent to him. This note
exists so the next session can pick the thread up without re-deriving it.

## State of the probe

The question: from a root process on his phone, can we inject a tap, and can we
read the screen. It is still unanswered. The nine numbered lines and the verdict
have not been produced on the device yet.

- 0.2.7 (ci.21, ci.22, ci.23) shipped `sanadprobe` signed ad-hoc with an empty
  entitlement dictionary. On the phone it was found and executed and killed at
  exec instantly, with no output, while the daemon from the same package runs.
  The only difference between the two signatures is the entitlement set: the
  daemon carries `platform-application`,
  `com.apple.private.security.no-sandbox`, the two storage entitlements and the
  notification one.
- 0.2.8 (ci.24) is built and published but was never sent to him. It does two
  things: `sanadprobe` and `sanadctl` are now signed with the daemon's own
  entitlements file, and the daemon runs the same probe block in-process when
  `/var/mobile/sanad/run-probe` exists, writing `/var/mobile/sanad/probe.txt`
  mode 0644. The block itself moved to `daemon/sanadprobe_core.m`, shared by the
  binary and the daemon, so the two routes cannot drift apart.

Nothing else changed in 0.2.8: same daemon, same relay, same three verbs, same
rate cap.

## Next step

Install the deb from the alias
`https://github.com/XxSwEeFxX/sanad/releases/download/deb-latest/sanad-daemon-latest.deb`
(version in the package, `0.2.8.ci.24` at the time of parking, sha256
`7a3029188ced5dd0673e6ac96d51480c4e0851ed02ab173bf77f6e8e6e98ed07`), then from
the root shell:

    sudo touch /private/var/mobile/sanad/run-probe
    sleep 6
    cat /private/var/mobile/sanad/probe.txt

If no file appears, the daemon never saw the flag: the shell and the daemon
disagree about where `/var/mobile` is on this phone, which already happened once
(the postinst's copy landed in the jbroot's `/var/mobile`). Fall back to the
standalone binary, which is now signed like the daemon:

    sudo /var/mobile/sanad/sanadprobe

and if that path is missing, the jbroot copy of the same file.

## What the answer decides

- line 7 YES: the daemon can build and dispatch a digitizer event, so blind taps
  are possible. Whether one landed still has to be watched on screen.
- line 5 or 8 YES: the daemon can see the screen, so a tap can be confirmed
  instead of guessed.
- all NO: the honest downgrade is open-app-only, and watching the screen needs a
  SpringBoard tweak. Say that plainly rather than implying otherwise.

Touch control itself is not built and its design goes back to Abdullah before any
of it is written.

## Other threads left open

- The v2 verb list is a proposal in `docs/sanad-verbs-v2-proposal.md`, waiting on
  his decision. The shipped verb list is unchanged: `state`, `open_app`,
  `youtube_search`.
- The app's log export still crashes on 0.1.9/0.1.10. Next thing for it is a real
  crash log from `/var/mobile/Library/Logs/CrashReporter/` plus the app writing
  its last exception into its own container.
- The Sileo source is one settings toggle away: the index is already on the
  `gh-pages` branch, Pages just has to be enabled on it in the repo settings.
