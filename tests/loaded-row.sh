#!/bin/sh
# tests/loaded-row.sh — the probe picks the LOADED row, not the first row.
#
# The real mlx-vlm server answers /v1/models with EVERY model in the HF cache
# (loaded=false) plus ONE row with loaded=true for the weight in memory.
# Returning the first row picked a random unloaded id and the wrapper never
# verified — that was the bug from the first real run. This is the regression gate.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"
KEY_DIR="$keys"

# --- engine starts, serves expected model with unrelated rows first
out=$(FAKE_MODE=multi "$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] && ok "up exits 0 (loaded row picked)" || bad "up exits 0 (rc=$rc)"
printf '%s\n' "$out" | grep -q "verified serving" && ok "verified serving the right model" || bad "verified serving the right model"

# --- stop; a port whose LOADED row is a DIFFERENT model is refused up front
"$CTR" --port "$port" stop >/dev/null 2>&1
KEY=$("$CTR" --port "$port" key)
python3 "$FAKE_ENGINE" --port "$port" --key "$KEY" --model "should-never-be-served" --models multi --wrongid "foreign/loaded-model" &
register_pid $!
for i in $(seq 1 50); do
    served=$(python3 - "$port" "$KEY" <<'PY'
import json, sys, urllib.request
port, key = int(sys.argv[1]), sys.argv[2]
req = urllib.request.Request(f"http://127.0.0.1:{port}/v1/models", headers={"Authorization": "Bearer "+key})
try:
    with urllib.request.urlopen(req, timeout=2) as r:
        rows = json.loads(r.read()).get("data", [])
        loaded = [x.get("id") for x in rows if isinstance(x, dict) and x.get("loaded") is True]
        print(loaded[0] if loaded else "")
except Exception:
    print("")
PY
)
    [ "$served" = "foreign/loaded-model" ] && break
    sleep 0.2
done
out=$("$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -ne 0 ] && ok "foreign loaded row refused" || bad "foreign loaded row refused (rc=0)"
printf '%s\n' "$out" | grep -q "different model" && ok "refusal names the foreign model" || bad "refusal names the foreign model"

echo "== loaded-row: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
