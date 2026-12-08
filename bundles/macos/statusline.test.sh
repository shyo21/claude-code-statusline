#!/usr/bin/env bash
# Tests for statusline.swift. Compiles it into a temporary folder and runs it
# there with its own cache (XDG_CACHE_HOME), git repository and transcript,
# and stand-ins for `security` and `curl` placed first on PATH, so the real
# cache, Keychain and network are never touched.
#
#   bash statusline.test.sh
#
# Prints one line per failure and a summary; exits non-zero on any failure.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/statusline-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
BIN="$T/claude-statusline"
swiftc -O -swift-version 5 -o "$BIN" "$HERE/statusline.swift" || { echo "FAIL compile"; exit 1; }

PASS=0; FAIL=0
check() { # check <name> <command...>: passes when the command succeeds
  local name=$1; shift
  if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
has() { printf '%s' "$1" | grep -Eq -- "$2"; }
lacks() { ! printf '%s' "$1" | grep -Eq -- "$2"; }
not_grep() { ! grep -q -- "$1" "$2"; }
strip() { sed $'s/\033\\[[0-9;]*m//g'; }
now() { date +%s; }

# --- fixtures ---
mkdir -p "$T/bin" "$T/cache" "$T/repo"
git -C "$T/repo" init -q -b main
git -C "$T/repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q --allow-empty -m init
printf 'x\n' > "$T/repo/tracked.txt"
git -C "$T/repo" add tracked.txt
git -C "$T/repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m tracked

TR="$T/session-1.jsonl"
transcript_now() {
  printf '{"type":"assistant","timestamp":"%s","message":{"model":"claude-test"}}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" > "$TR"
}
transcript_now

# security stand-in: prints $T/cred when it exists, else fails like a locked Keychain.
cat > "$T/bin/security" <<EOF
#!/bin/sh
[ -f "$T/cred" ] || exit 44
cat "$T/cred"
EOF
# curl stand-in: records its arguments, stdin and PATH, writes $T/payload to -o and
# $T/headers to -D, and prints the code in $T/code.
cat > "$T/bin/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$@" > "$T/curl-args"
printf '%s\n' "\$PATH" > "$T/curl-path"
cat > "$T/curl-stdin"
[ -f "$T/slow" ] && sleep 3
while [ \$# -gt 0 ]; do
  case "\$1" in
    -o) out=\$2; shift ;;
    -D) hdr=\$2; shift ;;
  esac
  shift
done
cp "$T/payload" "\$out" 2>/dev/null
cp "$T/headers" "\$hdr" 2>/dev/null || : > "\$hdr"
cat "$T/code"
EOF
chmod +x "$T/bin/security" "$T/bin/curl"

run() { # run <json>: renders with the sandbox cache and stand-ins
  printf '%s' "$1" | XDG_CACHE_HOME="$T/cache" PATH="$T/bin:$PATH" "$BIN" | strip
}
refresh() {
  XDG_CACHE_HOME="$T/cache" PATH="$T/bin:$PATH" "$BIN" --refresh-usage
}
UD="$T/cache/claude-statusline"
reset_cache() { rm -rf "$T/cache/claude-statusline"; mkdir -p "$UD"; }
# Blocks the background poll a render may start, so renders stay offline.
block_poll() { printf '%s 0\n' "$(( $(now) + 100000 ))" > "$UD/poll.state"; }

# input <seven_day pct|-> <five_hour pct|-> [full|no-usage|no-input]: session JSON for the
# sandbox repo. Built with printf, not jq: jq ships with macOS only from 15 on.
input() {
  local n usage limits='' sep=''
  n=$(now)
  case ${3:-full} in
    full) usage='{"input_tokens":2000,"cache_read_input_tokens":120000,"cache_creation_input_tokens":3000}' ;;
    no-usage) usage=null ;;
    no-input) usage='{"cache_read_input_tokens":120000,"cache_creation_input_tokens":3000}' ;;
    *) echo "input: unknown shape $3" >&2; return 1 ;;
  esac
  if [ "$1" != - ]; then limits="\"seven_day\":{\"used_percentage\":$1,\"resets_at\":$((n + 2*86400 + 3600))}"; sep=,; fi
  if [ "$2" != - ]; then limits="$limits$sep\"five_hour\":{\"used_percentage\":$2,\"resets_at\":$((n + 3*3600 + 1200))}"; fi
  [ -n "$limits" ] && limits=",\"rate_limits\":{$limits}"
  printf '{"cwd":"%s","workspace":{"current_dir":"%s"},"transcript_path":"%s","model":{"display_name":"Opus 5.5 (1M context)"},"effort":{"level":"high"},"context_window":{"used_percentage":12.5,"current_usage":%s},"prompt_cache":{"expires_at":%s}%s}' \
    "$T/repo" "$T/repo" "$TR" "$usage" "$((n + 1790))" "$limits"
}

# --- render ---
reset_cache; block_poll
out=$(run "$(input - -)")
l1=$(printf '%s\n' "$out" | sed -n 1p); l2=$(printf '%s\n' "$out" | sed -n 2p)
check "line 1 names the repo and branch" has "$l1" " in repo on "$'\xef\x90\x98'" main$"
check "model drops the context tag and adds effort" has "$l2" "^Opus 5\.5 high at "
check "context percent is floored" has "$l2" " 12% \("
check "context tokens follow the percent" has "$l2" " 12% \(125\.0k\) caching"
check "cache tokens are shortened" has "$l2" "↓120\.0k ↑3\.0k \(29m\)"
check "no rate_limits and no cache: no usage" lacks "$l2" "using"

reset_cache; block_poll
l2=$(run "$(input - - no-usage)" | sed -n 2p)
check "no current_usage: no token values" has "$l2" " 12% \(-\) caching ↓- ↑-"
l2=$(run "$(input - - no-input)" | sed -n 2p)
check "a missing token part leaves no context tokens" has "$l2" " 12% \(-\) caching ↓120\.0k"

reset_cache; block_poll
l2=$(run "$(input 41 -)" | sed -n 2p)
check "7-day value is drawn with its reset" has "$l2" "using .* 41% \(2d1h[0-9]+m\)$"
check "no 5-hour value: one window only" lacks "$l2" "%.*%.*%.*%"
check "7-day value reached the cache" has "$(cut -f1 "$UD/usage-7d.tsv")" "^41$"

reset_cache; block_poll
l2=$(run "$(input 41 12)" | sed -n 2p)
check "5-hour window comes first, then 7-day" has "$l2" "using .* 12% \(3h[0-9]+m\) .* 41% \(2d"
check "5-hour value reached its cache" has "$(cut -f1 "$UD/usage-5h.tsv")" "^12$"

# A 5-hour value whose reset has passed is not drawn.
reset_cache; block_poll
printf '30\t%s\t%s\n' "$(( $(now) - 60 ))" 1 > "$UD/usage-5h.tsv"
l2=$(run "$(input 41 -)" | sed -n 2p)
check "expired 5-hour value is hidden" lacks "$l2" " 30% "
check "7-day value still drawn" has "$l2" " 41% "

# Cache observed later than the transcript: the harness value is refused.
reset_cache; block_poll
printf '20\t%s\t%s\n' "$(( $(now) + 86400 ))" "$(( $(now) + 10000 ))" > "$UD/usage-7d.tsv"
l2=$(run "$(input 41 -)" | sed -n 2p)
check "older harness value does not replace a newer cache" has "$l2" " 20% "

# Cache observed earlier than the transcript's last response: replaced.
reset_cache; block_poll
printf '20\t%s\t%s\n' "$(( $(now) + 86400 ))" 1 > "$UD/usage-7d.tsv"
l2=$(run "$(input 41 -)" | sed -n 2p)
check "newer harness value replaces the cache" has "$l2" " 41% "
check "the cache records the transcript time" test "$(cut -f3 "$UD/usage-7d.tsv")" -gt 1

# Transcript written after the cache but whose last response is older: the
# file mtime passes the quick check, the entry time refuses the value.
reset_cache; block_poll
printf '{"type":"assistant","timestamp":"%s","message":{"model":"claude-test"}}\n' \
  "$(date -u -r $(( $(now) - 1000 )) +%Y-%m-%dT%H:%M:%S.000Z)" > "$TR"
printf '20\t%s\t%s\n' "$(( $(now) + 86400 ))" "$(( $(now) - 50 ))" > "$UD/usage-7d.tsv"
l2=$(run "$(input 41 -)" | sed -n 2p)
check "harness value older than the cache by entry time is refused" has "$l2" " 20% "
transcript_now

# --- git cache for idle sessions ---
reset_cache; block_poll
l1=$(run "$(input - -)" | sed -n 1p)
check "clean tree has no flags" lacks "$l1" "\?"
printf 'new\n' > "$T/repo/untracked.txt"
l1=$(run "$(input - -)" | sed -n 1p)
check "unchanged transcript: cached git result is redrawn" lacks "$l1" "\?"
sleep 1; transcript_now
l1=$(run "$(input - -)" | sed -n 1p)
check "changed transcript: git runs again" has "$l1" "main \?"
rm -f "$T/repo/untracked.txt"

# --- poll ---
printf '{"claudeAiOauth":{"accessToken":"tok-123"}}' > "$T/cred"
iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%S.000000+00:00; }
n=$(now)
printf '{"five_hour":{"utilization":23.6,"resets_at":"%s"},"seven_day":{"utilization":47.2,"resets_at":"%s"}}' \
  "$(iso $((n + 7200)))" "$(iso $((n + 86400)))" > "$T/payload"
printf '200' > "$T/code"; : > "$T/headers"

reset_cache
refresh
check "poll sends the token on stdin" grep -q "Authorization: Bearer tok-123" "$T/curl-stdin"
check "the token is not in curl's arguments" not_grep "tok-123" "$T/curl-args"
check "programs see PATH as given: the stand-ins come first" test "$(cut -d: -f1 "$T/curl-path")" = "$T/bin"
check "poll writes the 7-day window" test "$(cut -f1 "$UD/usage-7d.tsv")" = 47
check "poll writes the 5-hour window" test "$(cut -f1 "$UD/usage-5h.tsv")" = 23
check "poll converts the reset time" test "$(cut -f2 "$UD/usage-5h.tsv")" = $((n + 7200))
check "successful poll leaves no error" test ! -e "$UD/last-error"
check "next poll is UPOLL away" test "$(cut -d' ' -f1 "$UD/poll.state")" -ge $((n + 299))

# A poll reporting no 5-hour window clears a 5-hour value observed before it.
reset_cache
printf '30\t%s\t%s\n' "$((n + 3600))" "$((n - 100))" > "$UD/usage-5h.tsv"
printf '{"five_hour":null,"seven_day":{"utilization":47,"resets_at":"%s"}}' "$(iso $((n + 86400)))" > "$T/payload"
refresh
check "poll without five_hour records it as absent" test "$(cut -f1 "$UD/usage-5h.tsv")" = -1
block_poll
l2=$(run "$(input - -)" | sed -n 2p)
check "absent 5-hour window is not drawn" lacks "$l2" " 30% "
check "polled 7-day value is drawn" has "$l2" " 47% "

# Render-side triggers: a passed 5-hour reset starts a poll even when the
# cache is fresh; a fresh cache with nothing passed does not.
wait_curl() { local i=0; while [ ! -s "$T/curl-args" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; [ -s "$T/curl-args" ]; }
reset_cache; : > "$T/curl-args"
printf '47\t%s\t%s\n' "$((n + 86400))" "$n" > "$UD/usage-7d.tsv"
printf '30\t%s\t%s\n' "$(( $(now) - 10 ))" "$n" > "$UD/usage-5h.tsv"
run "$(input - -)" > /dev/null
check "passed 5-hour reset starts a poll" wait_curl
reset_cache; : > "$T/curl-args"
printf '47\t%s\t%s\n' "$((n + 86400))" "$n" > "$UD/usage-7d.tsv"
run "$(input - -)" > /dev/null
sleep 1
check "fresh cache starts no poll" test ! -s "$T/curl-args"

# The background poll leaves the session's directory: a process sitting in a
# folder shows as holding it. Rendered from inside the repository, as Claude
# Code runs it, with a curl that takes a while.
reset_cache; : > "$T/curl-args"; : > "$T/slow"
printf '47\t%s\t%s\n' "$((n + 86400))" "$n" > "$UD/usage-7d.tsv"
printf '30\t%s\t%s\n' "$(( $(now) - 10 ))" "$n" > "$UD/usage-5h.tsv"
(cd "$T/repo" && run "$(input - -)" > /dev/null)
wait_curl
held=$(lsof -a -d cwd +D "$T/repo" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
check "background poll does not sit in the session's directory" test "$held" = 0
rm -f "$T/slow"; sleep 3

# A value observed after the request was sent is kept.
reset_cache
printf '55\t%s\t%s\n' "$((n + 86400))" "$((n + 100000))" > "$UD/usage-7d.tsv"
refresh
check "poll does not replace a later observation" test "$(cut -f1 "$UD/usage-7d.tsv")" = 55

# 429 with Retry-After: the next attempt waits at least that long.
reset_cache
printf '429' > "$T/code"; printf 'HTTP/2 429\r\nretry-after: 4000\r\n\r\n' > "$T/headers"
refresh
check "429 records the reason" grep -q "429" "$UD/last-error"
check "Retry-After sets the next attempt" test "$(cut -d' ' -f1 "$UD/poll.state")" -ge $(( $(now) + 3990 ))
: > "$T/curl-args"
refresh
check "a poll before its time does not call the endpoint" test ! -s "$T/curl-args"

# No credentials: the reason is recorded and the backoff starts.
reset_cache; rm -f "$T/cred"
refresh
check "unreadable credentials are recorded" grep -q "credentials not readable" "$UD/last-error"
check "failure backs off at least UBOFF" test "$(cut -d' ' -f1 "$UD/poll.state")" -ge $(( $(now) + 590 ))

# --- input out of spec ---
out=$(printf 'not json' | XDG_CACHE_HOME="$T/cache" "$BIN"); rc=$?
check "input that is not JSON exits non-zero" test "$rc" -ne 0
check "input that is not JSON says so on the line" has "$out" "not session JSON"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
