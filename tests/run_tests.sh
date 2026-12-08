#!/bin/sh
# Host tests for the daemon's logging layer. Compiles sanadlog.c for Linux,
# runs it, then checks the files it produced. No device, no cross build.
set -u
DIR=/tmp/sanad-test
OUT=/tmp/sanad-test-out.txt
CC=${CC:-cc}
FAIL=0
ok() { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; FAIL=$((FAIL + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

rm -rf "$DIR" /tmp/sanad-test-bin
printf 'building\n'
$CC -std=gnu11 -O1 -Wall -Wextra -o /tmp/sanad-test-bin daemon/sanadlog.c tests/test_log.c -lpthread || exit 1
/tmp/sanad-test-bin "$DIR" > "$OUT" || { printf 'test binary failed\n'; cat "$OUT"; exit 1; }

get() { sed -n "s/^$1=//p" "$OUT" | head -1; }
SESSION=$(get session); B1=$(get bundle1); SHA1=$(get sha1); B2=$(get bundle2); SHA2=$(get sha2)
TAIL=$(get tail); HANDOVER=$(get handover)

printf 'checks\n'
check "session id minted" '[ -n "$SESSION" ] && case "$SESSION" in s-*) true;; *) false;; esac'
check "rotation happened" '[ "$(get rotated)" = 1 ]'
check "bundle1 exists" '[ -s "$B1" ]'
check "bundle2 exists" '[ -s "$B2" ]'
check "sha256 of bundle matches sha256sum" '[ "$SHA2" = "$(sha256sum "$B2" | cut -d" " -f1)" ]'
check "every log line is valid JSON" 'jq -e . "$DIR/sanad.jsonl" > /dev/null'
check "every record carries the session" \
  '[ "$(jq -r ".session" "$DIR/sanad.jsonl" | sort -u)" = "$SESSION" ]'
check "no secret reaches the log" \
  '! grep -q -e abc123secretvalue -e hunter2 -e ghp_livevalue123 -e sk-live-999 "$DIR/sanad.jsonl"'
check "no secret reaches the bundle" \
  '! grep -q -e abc123secretvalue -e hunter2 -e ghp_livevalue123 -e sk-live-999 "$B2"'
check "last-error.json parses and is an ERROR" \
  'jq -e ".level == \"ERROR\"" "$DIR/last-error.json" > /dev/null'
check "error record carries a stack" \
  'jq -e ".stack | length > 0" "$DIR/last-error.json" > /dev/null'
check "error record carries state" \
  'jq -e ".state.installed == 412" "$DIR/last-error.json" > /dev/null'
check "error record carries duration and errno" \
  'jq -e ".dur_ms > 88 and .err.code == 13" "$DIR/last-error.json" > /dev/null'
check "bundle has a readable header" 'head -1 "$B2" | grep -q "^sanad bundle$"'
check "bundle carries the error record" \
  'sed -n "/^--- records/,\$p" "$B2" | grep "^ {" | jq -e "select(.level==\"ERROR\")" > /dev/null'
check "bundle carries Arabic text intact" 'grep -q "أنا شغال" "$B2"'
check "tampered handover refused" '[ "$(get confirm_after_tamper)" = -1 ]'
check "log kept after refused handover" '[ -s "$DIR/sanad.jsonl" ]'
check "clean handover confirmed" '[ "$(get confirm_clean)" = 0 ]'
check "handover record says handed over" 'printf "%s" "$HANDOVER" | jq -e ".status == \"handed_over\"" > /dev/null'
check "handover record carries the bundle sha" \
  'printf "%s" "$HANDOVER" | jq -e --arg s "$SHA2" ".sha256 == \$s" > /dev/null'
check "rotated files removed after handover" '[ ! -e "$DIR/sanad.jsonl.1" ] && [ ! -e "$DIR/sanad.jsonl.2" ]'
check "rolling tail kept, not the whole log" '[ "$(wc -l < "$DIR/sanad.jsonl")" -le 21 ]'
check "rolling tail still parses" 'jq -e . "$DIR/sanad.jsonl" > /dev/null'
check "clear is logged with the new segment" \
  'jq -e "select(.op == \"log.clear\") | .segment == 1" "$DIR/sanad.jsonl" > /dev/null'
check "filtered tail only has WARNING and ERROR" \
  '[ "$(jq -r ".level" "$TAIL" | sort -u | tr "\n" " ")" = "ERROR WARNING " ]'
check "level file changes the filter" '[ "$(get level_after_reload)" = WARNING ]'
check "filtered record never written" '! grep -q "must be filtered out" "$DIR/sanad.jsonl"'
check "plain log still readable" 'grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+[+-][0-9]{2}:[0-9]{2} \[(DEBUG|INFO|WARNING|ERROR)\]" "$DIR/sanad.log"'

printf '\n'
if [ "$FAIL" -eq 0 ]; then printf 'all checks passed\n'; else printf '%d check(s) failed\n' "$FAIL"; fi
exit "$FAIL"
