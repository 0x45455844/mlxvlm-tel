#!/bin/sh
# tests/up.sh — `up` claims success only for the engine it verified.
#
# The fixture is a FAKE engine on a REAL socket, because the whole bug is
# that /health (no key, answers for whoever holds the port) and /v1/models
# (keyed, names the weights) have two different answers. Stubbing the probe
# would stub the thing under test, so this runs a real server on a real port.
# Nothing here touches a real engine or the real key store.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"
KEY_DIR="$keys"
OUT="$scratch/out.log"

# --- happy path: engine starts, is verified, reports its verified id
out=$("$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] && ok "up exits 0" || bad "up exits 0 (rc=$rc)"
printf '%s\n' "$out" | grep -q "verified serving" && ok "up reports verified model" || bad "up reports verified model"
[ -f "$logdir/serve-$port.log" ] && ok "log exists" || bad "log exists"
[ -f "$logdir/serve-$port.pid" ] && ok "pid file exists" || bad "pid file exists"

# --- second up: already up, nothing relaunched
out2=$("$CTR" --port "$port" up 2>&1)
rc2=$?
printf '%s\n' "$out2"
[ "$rc2" -eq 0 ] && printf '%s\n' "$out2" | grep -q "already up" && ok "second up is a no-op" || bad "second up is a no-op"

# --- stop removes the pid file and frees the port
out=$("$CTR" --port "$port" stop 2>&1)
printf '%s\n' "$out"
[ ! -f "$logdir/serve-$port.pid" ] && ok "stop removes pid file" || bad "stop removes pid file"

# --- stop on a non-running port is a no-op
out=$("$CTR" --port "$port" stop 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] && ok "stop on no-op exits 0" || bad "stop on no-op exits 0"

# --- foreign model on the port is refused, never restarted
KEY=$("$CTR" --port "$port" key)
python3 "$FAKE_ENGINE" --port "$port" --key "$KEY" --model "foreign/model" --models FOREIGN --wrongid "foreign/model" &
Foreign=$!
register_pid "$Foreign"
# wait for the foreign engine to answer
for i in $(seq 1 50); do
    served=$(python3 - "$port" "$KEY" <<'PY'
import json, sys, urllib.request, urllib.error
port, key = int(sys.argv[1]), sys.argv[2]
req = urllib.request.Request(f"http://127.0.0.1:{port}/v1/models", headers={"Authorization": "Bearer "+key})
try:
    with urllib.request.urlopen(req, timeout=2) as r:
        rows = json.loads(r.read()).get("data", [])
        print(rows[0].get("id", "") if rows else "")
except Exception:
    print("")
PY
)
    [ "$served" = "foreign/model" ] && break
    sleep 0.2
done
out=$("$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -ne 0 ] && ok "foreign model refused" || bad "foreign model refused (rc=0)"
printf '%s\n' "$out" | grep -q "different model" && ok "refusal names the foreign model" || bad "refusal names the foreign model"

echo "== up: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
