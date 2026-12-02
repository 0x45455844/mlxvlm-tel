#!/bin/sh
# tests/preload-failure.sh — a pre-load that reports a failure fails fast.
#
# The real failure mode (gh issue 2026-12): MTP drafter extraction finds no
# mtp.safetensors at the checkpoint root → the engine's pre-load dies, the
# /v1/models row stays loaded:false forever, and the wrapper's wait loop
# hung for 900s. The wrapper must instead abort with the engine's actual
# failure detail — fast.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"

start=$(date +%s)
out=$(FAKE_HEALTH_FAIL=1 "$CTR" --port "$port" up 2>&1)
rc=$?
elapsed=$(( $(date +%s) - start ))
printf '%s\n' "$out"
[ "$rc" -ne 0 ] && ok "up exits nonzero" || bad "up exits nonzero (rc=0)"
[ "$elapsed" -lt 60 ] && ok "fails fast (${elapsed}s, not 900s)" || bad "fails fast (took ${elapsed}s)"
printf '%s\n' "$out" | grep -q "failed to start" && ok "names the failure stage" || bad "names the failure stage"
printf '%s\n' "$out" | grep -q "No MTP tensors found" && ok "prints the engine's error detail" || bad "prints the engine's error detail"

echo "== preload-failure: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
