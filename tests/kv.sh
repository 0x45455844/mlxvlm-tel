#!/bin/sh
# tests/kv.sh — the KV-quant dials pass through to the engine, and a changed
# launch knob restarts a running server (the fingerprint in the launch record,
# because /health reports neither KV config nor MTP).

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"
ARGLOG="$scratch/argv.log"
export FAKE_ARGV_LOG="$ARGLOG"
LAUNCH="$runtime/serve-$port.launch"

# --- no dials set: nothing extra in argv, no KV in the launch record
"$CTR" --port "$port" up >/dev/null 2>&1
grep -q -- "--kv-bits" "$ARGLOG" && bad "default launch passes no --kv-bits" || ok "default launch passes no --kv-bits"
python3 - "$LAUNCH" <<'PY' && ok "launch record has no kv keys by default" || bad "launch record has no kv keys by default"
import json, sys
cfg = json.load(open(sys.argv[1]))
assert not any(k.startswith("KV_") or k == "QUANTIZED_KV_START" for k in cfg), cfg
PY

# --- KV_BITS + a companion dial reach the engine verbatim
out=$(KV_BITS=4.5 QUANTIZED_KV_START=10000 "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out"
printf '%s\n' "$out" | grep -q "restarting server" && ok "knob change restarts" || bad "knob change restarts"
tail -1 "$ARGLOG" | grep -q -- "--kv-bits 4.5" && ok "--kv-bits passes through" || bad "--kv-bits passes through"
tail -1 "$ARGLOG" | grep -q -- "--quantized-kv-start 10000" && ok "--quantized-kv-start passes through" || bad "--quantized-kv-start passes through"
python3 - "$LAUNCH" <<'PY' && ok "launch record remembers the dials" || bad "launch record remembers the dials"
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg.get("KV_BITS") == "4.5", cfg
assert cfg.get("QUANTIZED_KV_START") == "10000", cfg
PY

# --- same dials again: no restart
pid1=$(cat "$logdir/serve-$port.pid")
out2=$(KV_BITS=4.5 QUANTIZED_KV_START=10000 "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out2" | grep -q "already up" && ok "same dials: already up" || bad "same dials: already up"
pid2=$(cat "$logdir/serve-$port.pid")
[ "$pid1" = "$pid2" ] && ok "same dials: same pid" || bad "same dials: same pid"

# --- dropping a dial is a change too (restart back to the default)
out3=$(KV_BITS=4.5 "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out3" | grep -q "launch knobs changed (QUANTIZED_KV_START)" && ok "a dropped dial is announced by name" || bad "a dropped dial is announced by name"
tail -1 "$ARGLOG" | grep -q -- "--quantized-kv-start" && bad "dropped dial still passed" || ok "dropped dial not passed"

# --- tune.local feeds the dials (file wins over env)
printf 'KV_BITS=8\n' > "$scratch/tune.local"
out4=$(KV_BITS=2 "$CTR" --port "$port" up 2>&1)
tail -1 "$ARGLOG" | grep -q -- "--kv-bits 8" && ok "tune.local KV_BITS wins" || bad "tune.local KV_BITS wins"
: > "$scratch/tune.local"

# --- CTX and KV together: both land in one launch
out5=$(CTX=256K KV_BITS=4 "$CTR" --port "$port" up 2>&1)
tail -1 "$ARGLOG" | grep -q -- "--max-kv-size 262144" && ok "CTX lands with the KV dials" || bad "CTX lands with the KV dials"
tail -1 "$ARGLOG" | grep -q -- "--kv-bits 4" && ok "KV_BITS lands with CTX" || bad "KV_BITS lands with CTX"

# --- MTP is part of the fingerprint too (other knobs pinned in tune.local,
# so mtp is the ONLY change)
printf 'CTX=256K\nKV_BITS=4\n' > "$scratch/tune.local"
out6=$(MTP=0 "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out6" | grep -q "launch knobs changed (mtp)" && ok "MTP flip restarts" || bad "MTP flip restarts"
: > "$scratch/tune.local"

# --- tuning prints the dials
out7=$(KV_GROUP_SIZE=32 "$CTR" tuning 2>&1)
printf '%s\n' "$out7" | grep -q "KV_GROUP_SIZE=32" && ok "tuning prints the dials" || bad "tuning prints the dials"

# --- fingerprint normalization: "03" and "3" are one value — no restart loop
"$CTR" --port "$port" stop >/dev/null 2>&1
DRAFT_BLOCK_SIZE=03 "$CTR" --port "$port" up >/dev/null 2>&1
pid1=$(cat "$logdir/serve-$port.pid")
out8=$(DRAFT_BLOCK_SIZE=03 "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out8" | grep -q "already up" && ok "normalized fingerprint: no restart loop" || bad "normalized fingerprint: no restart loop"
pid2=$(cat "$logdir/serve-$port.pid" 2>/dev/null)
[ -n "$pid2" ] && [ "$pid1" = "$pid2" ] && ok "normalized fingerprint: same pid" || bad "normalized fingerprint: same pid"

# --- garbage DRAFT_BLOCK_SIZE: the raw value flows through (launch_config's
# contract) — no int() traceback on the already-up path; the REAL engine
# rejects garbage at launch, the fake is permissive by design
out7a=$(DRAFT_BLOCK_SIZE=abc "$CTR" --port "$port" up 2>&1)
rc=$?
printf '%s\n' "$out7a"
[ "$rc" -eq 0 ] && ok "garbage block: launch does not crash the wrapper" || bad "garbage block: launch does not crash the wrapper (rc=$rc)"
printf '%s\n' "$out7a" | grep -q "Traceback" && bad "garbage block: no traceback" || ok "garbage block: no traceback"
out7b=$(DRAFT_BLOCK_SIZE=abc "$CTR" --port "$port" up 2>&1)
printf '%s\n' "$out7b" | grep -q "already up" && ok "garbage block: already-up path is clean" || bad "garbage block: already-up path is clean"
python3 - "$runtime/serve-$port.launch" <<'PY' && ok "garbage block: recorded raw" || bad "garbage block: recorded raw"
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg.get("draft_block") == "abc", cfg
PY

echo "== kv: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
