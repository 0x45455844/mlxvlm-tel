#!/bin/sh
# tests/ctx.sh — CTX (alias MAX_CONTEXT) is this repo's context knob:
# it caps the engine with --max-kv-size, sets the pi row's contextWindow, and
# restarts a live server running at another limit.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"
UP="$repo/mlx-vlm-up"
JSON="$pi_dir/models.json"

eff_ctx() {
    python3 - "$port" <<'PY'
import json, sys, urllib.request
port = int(sys.argv[1])
with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=5) as r:
    print(json.loads(r.read()).get("effective_context_limit"))
PY
}

# --- CTX=500k caps the engine at launch: /health reports 512000
out=$(CTX=500k "$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] && ok "up with CTX exits 0" || bad "up with CTX exits 0 (rc=$rc)"
printf '%s\n' "$out" | grep -q "max-kv-size 512000" && ok "up announces the cap" || bad "up announces the cap"
live=$(eff_ctx)
[ "$live" = "512000" ] && ok "engine reports the capped context" || bad "engine reports the capped context (got ${live:-?})"

# --- second up at the SAME limit is a no-op
out2=$(CTX=500k "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out2" | grep -q "already up" && ok "same-limit up is a no-op" || bad "same-limit up is a no-op"

# --- up at ANOTHER limit restarts the server (a limit change is a restart, never a silent mismatch)
pid1=$(cat "$logdir/serve-$port.pid")
out3=$(CTX=1m "$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out3"
[ "$rc" -eq 0 ] && ok "changed-limit up exits 0" || bad "changed-limit up exits 0 (rc=$rc)"
printf '%s\n' "$out3" | grep -q "restarting server" && ok "mismatch announces the restart" || bad "mismatch announces the restart"
pid2=$(cat "$logdir/serve-$port.pid" 2>/dev/null)
[ -n "$pid2" ] && [ "$pid1" != "$pid2" ] && ok "server was relaunched" || bad "server was relaunched"
live=$(eff_ctx)
[ "$live" = "1048576" ] && ok "new limit is live" || bad "new limit is live (got ${live:-?})"

# --- MAX_CONTEXT is the alias; the environment beats tune.local
printf 'CTX=262144\n' > "$scratch/tune.local"
out4=$(MAX_CONTEXT=999 "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out4" | grep -q "max-kv-size 999" && ok "env MAX_CONTEXT wins over tune.local CTX" || bad "env MAX_CONTEXT wins over tune.local CTX: $out4"
: > "$scratch/tune.local"
"$CTR" --port "$port" stop >/dev/null 2>&1
out5=$(MAX_CONTEXT=128K "$CTR" --port "$port" up 2>&1)
live=$(eff_ctx)
[ "$live" = "131072" ] && ok "MAX_CONTEXT alias works" || bad "MAX_CONTEXT alias works (got ${live:-?})"

# --- garbage CTX is refused, not guessed
out6=$(CTX=banana "$CTR" --port "$port" up 2>&1)
rc=$?
[ "$rc" -ne 0 ] && ok "garbage CTX exits non-zero" || bad "garbage CTX exits non-zero"
printf '%s\n' "$out6" | grep -q "not a size" && ok "garbage CTX says why" || bad "garbage CTX says why"

# --- mlx-vlm-up writes CTX into the pi row's contextWindow
"$CTR" --port "$port" stop >/dev/null 2>&1
out7=$(CTX=500k "$UP" --port "$port" 2>&1)
rc=$?
printf '%s\n' "$out7"
[ "$rc" -eq 0 ] && ok "up-script with CTX exits 0" || bad "up-script with CTX exits 0 (rc=$rc)"
python3 - "$JSON" <<'PY' && ok "pi row contextWindow follows CTX" || bad "pi row contextWindow follows CTX"
import json, sys
data = json.load(open(sys.argv[1]))
row = data["providers"]["MlxVlm"]["models"][0]
assert row["contextWindow"] == 512000, row
PY
live=$(eff_ctx)
[ "$live" = "512000" ] && ok "engine capped through mlx-vlm-up" || bad "engine capped through mlx-vlm-up (got ${live:-?})"

# --- relaunch WITHOUT CTX and without a ctx column: the request is the
# engine's own default, and the row lands the window it really serves
"$CTR" --port "$port" stop >/dev/null 2>&1
"$UP" --port "$port" >/dev/null 2>&1
python3 - "$JSON" <<'PY' && ok "no CTX: the row lands the served window" || bad "no CTX: the row lands the served window"
import json, sys
data = json.load(open(sys.argv[1]))
row = data["providers"]["MlxVlm"]["models"][0]
assert row["contextWindow"] == 1048576, row
PY

# --- mlx-vlm-ctl model prints the cap
out8=$(CTX=512K "$CTR" --port "$port" model 2>&1)
printf '%s\n' "$out8" | grep -q "context: 524288" && ok "model prints the cap" || bad "model prints the cap"

# --- hand-launched server (no launch record): the live /health backstop
"$CTR" --port "$port" stop >/dev/null 2>&1
CTX=256K "$CTR" --port "$port" up >/dev/null 2>&1
rm -f "$runtime/serve-$port.launch"   # forget the record — the server reads as hand-launched
out9=$(CTX=512K "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out9" | grep -q "live context is 262144, requested 524288; restarting server" \
    && ok "backstop restarts on mismatch" || bad "backstop restarts on mismatch"
rm -f "$runtime/serve-$port.launch"   # the restart wrote a record; hand-launch it away again
out10=$(CTX=512K "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out10" | grep -q "already up" && ok "backstop no-op on match" || bad "backstop no-op on match"

# --- CTX above the engine's native: a fresh launch warns and exits 0, and a
# second up is a no-op (the record matches — the live clamp must NOT restart)
"$CTR" --port "$port" stop >/dev/null 2>&1
out11=$(CTX=2m "$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out11"
[ "$rc" -eq 0 ] && ok "clamped CTX: up exits 0" || bad "clamped CTX: up exits 0 (rc=$rc)"
printf '%s\n' "$out11" | grep -q "WARNING: engine reports context 1048576, requested 2097152" \
    && ok "clamped CTX: the clamp warns" || bad "clamped CTX: the clamp warns"
pid1=$(cat "$logdir/serve-$port.pid" 2>/dev/null)
out12=$(CTX=2m "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out12" | grep -q "already up" && ok "clamped CTX: second up is a no-op" || bad "clamped CTX: second up is a no-op"
pid2=$(cat "$logdir/serve-$port.pid" 2>/dev/null)
[ -n "$pid2" ] && [ "$pid1" = "$pid2" ] && ok "clamped CTX: same pid" || bad "clamped CTX: same pid"

# --- the models.list ctx column is the per-model default: with no CTX the
# request comes from the column, and the row lands the window it serves
"$CTR" --port "$port" stop >/dev/null 2>&1
rm -f "$runtime/serve-$port.lock"
printf 'ctx-model | Test model | 192K\n' > "$MODEL_LIST"
"$UP" --port "$port" >/dev/null 2>&1
python3 - "$JSON" <<'PY' && ok "ctx column: the no-CTX request comes from the column" || bad "ctx column: the no-CTX request comes from the column"
import json, sys
data = json.load(open(sys.argv[1]))
row = data["providers"]["MlxVlm"]["models"][0]
assert row["id"] == "ctx-model", row
assert row["contextWindow"] == 196608, row
PY

# --- a garbage ctx column is refused, not guessed
"$CTR" --port "$port" stop >/dev/null 2>&1
rm -f "$runtime/serve-$port.lock"
printf 'ctx-model | Test model | banana\n' > "$MODEL_LIST"
out=$("$UP" --port "$port" 2>&1)
rc=$?
[ "$rc" -ne 0 ] && ok "garbage ctx column exits non-zero" || bad "garbage ctx column exits non-zero"
printf '%s\n' "$out" | grep -q "not a size" && ok "garbage ctx column says why" || bad "garbage ctx column says why"

# --- CTX above the engine's native: the engine clamps the request, and the row
# lands the window it REALLY serves — not the request
"$CTR" --port "$port" stop >/dev/null 2>&1
rm -f "$runtime/serve-$port.lock" "$MODEL_LIST"
CTX=2m "$UP" --port "$port" >/dev/null 2>&1
python3 - "$JSON" <<'PY' && ok "clamp: the row lands the served window, not the request" || bad "clamp: the row lands the served window, not the request"
import json, sys
data = json.load(open(sys.argv[1]))
row = data["providers"]["MlxVlm"]["models"][0]
assert row["contextWindow"] == 1048576, row
PY

echo "== ctx: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
