#!/bin/sh
# tests/tel.sh — dashboard over /metrics + /v1/models.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

TELE="$repo/mlx-vlm-tel"
CTR="$repo/mlx-vlm-ctl"

# --- unreachable port: --once exits 1 with an honest error
out=$("$TELE" --port "$port" --once 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -ne 0 ] && ok "unreachable port exits 1" || bad "unreachable port exits 1"
printf '%s\n' "$out" | grep -q "cannot reach" && ok "error names the target" || bad "error names the target"

# --- live dashboard over the fake
"$CTR" --port "$port" up >/dev/null 2>&1
out=$("$TELE" --port "$port" --once 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] && ok "once exits 0" || bad "once exits 0"
printf '%s\n' "$out" | grep -q "READY" && ok "dashboard shows READY" || bad "dashboard shows READY"
printf '%s\n' "$out" | grep -q "mlx-community/" && ok "dashboard names the model" || bad "dashboard names the model"

# --- prometheus prints the raw text
out=$("$TELE" --port "$port" --prometheus 2>&1)
rc=$?
[ "$rc" -eq 0 ] && ok "prometheus exits 0" || bad "prometheus exits 0"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['latest']['decode_tok_s'] == 42.5" "$out" && ok "prometheus prints the JSON snapshot" || bad "prometheus prints the JSON snapshot"

echo "== tel: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
