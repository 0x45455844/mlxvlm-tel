#!/bin/sh
# tests/stop.sh — stop is graceful and observable.
#
# The fixture fake installs REAL SIGTERM/SIGINT handlers (via --signal-log,
# passed through the FAKE_SIGNAL_LOG launcher env), because the child
# backgrounded by a non-interactive shell inherits SIGINT as SIG_IGN and
# would otherwise sit out the whole grace window and die only on KILL.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"
SIGNAL_LOG="$scratch/signals.log"
export FAKE_SIGNAL_LOG="$SIGNAL_LOG"

# --- up, then stop: SIGTERM lands, fake logs it, pid file removed
"$CTR" --port "$port" up >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "up succeeds before stop" || bad "up succeeds before stop"

"$CTR" --port "$port" stop >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "stop exits 0" || bad "stop exits 0 (rc=$rc)"
sleep 1
grep -q "sig 15" "$SIGNAL_LOG" && ok "SIGTERM landed (signal log)" || bad "SIGTERM landed (signal log)"
[ ! -f "$logdir/serve-$port.pid" ] && ok "pid file removed" || bad "pid file removed"

# --- stopping a second time is a no-op, not an error
"$CTR" --port "$port" stop >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "second stop is a no-op" || bad "second stop is a no-op"

echo "== stop: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
