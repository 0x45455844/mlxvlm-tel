#!/bin/sh
# tests/launcher.sh — mlx-vlm-up: models.json discipline + exec-pi behavior.
#
# The contract (mirrors splash-up):
#   - `up`-style engine check BEFORE any models.json write
#   - writes the entry only when bootstrap is needed: one row, only the `id`
#     is ever re-pointed, sampling stays hand-authored, apiKey is a REFERENCE
#     (!<repo>/mlx-vlm-ctl key --show <port>), never a copy
#   - with no arguments: prints the pi line and stops
#   - with any argument: exec pi with those arguments (PI_CMD in the fixture)
#   - -h / --help: prints usage and NOTHING else — no key, no models.json,
#     no server verb

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

UP="$repo/mlx-vlm-up"
JSON="$pi_dir/models.json"

# --- no-args: engine up, row written, pi line printed, pi NOT exec'd
out=$("$UP" --port "$port" 2>&1)
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] && ok "no-args exits 0" || bad "no-args exits 0 (rc=$rc)"
[ -f "$JSON" ] && ok "models.json created" || bad "models.json created"
python3 - "$JSON" "$port" "$repo" <<'PY' && ok "provider entry + one row written" || bad "provider entry + one row written"
import json, sys
data = json.load(open(sys.argv[1]))
port = sys.argv[2]
repo = sys.argv[3]
provider = data["providers"]["MlxVlm"]
assert provider["baseUrl"] == f"http://127.0.0.1:{port}/v1", provider["baseUrl"]
assert provider["apiKey"] == f"!{repo}/mlx-vlm-ctl key --show {port}", provider["apiKey"]
models = provider["models"]
assert len(models) == 1, models
assert models[0]["id"].startswith("mlx-community/"), models[0]
assert "samplingParams" not in models[0], models[0]
assert models[0].get("contextWindow") == 1048576, models[0]
PY
printf '%s\n' "$out" | grep -q "pi:" && ok "pi line printed" || bad "pi line printed"

# --- hand-authored sampling survives a relaunch
python3 - "$JSON" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p))
data["providers"]["MlxVlm"]["models"][0]["samplingParams"] = {"temperature": 0.4}
json.dump(data, open(p, "w"), indent=2)
PY
out=$("$UP" --port "$port" 2>&1)
rc=$?
[ "$rc" -eq 0 ] && ok "relaunch exits 0" || bad "relaunch exits 0"
python3 - "$JSON" <<'PY' && ok "samplingParams survives relaunch" || bad "samplingParams survives relaunch"
import json, sys
data = json.load(open(sys.argv[1]))
assert data["providers"]["MlxVlm"]["models"][0]["samplingParams"] == {"temperature": 0.4}
PY

# --- model change re-points the id only, never sampling
python3 - "$JSON" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p))
data["providers"]["MlxVlm"]["models"][0]["id"] = "somebody/old-model"
json.dump(data, open(p, "w"), indent=2)
PY
export MODEL="somebody/new-model"
out=$("$UP" --port "$port" 2>&1)
MODEL=""
unset MODEL
rc=$?
[ "$rc" -eq 0 ] && ok "switch exits 0" || bad "switch exits 0"
python3 - "$JSON" <<'PY' && ok "id re-points (only the id)" || bad "id re-points (only the id)"
import json, sys
data = json.load(open(sys.argv[1]))
rows = data["providers"]["MlxVlm"]["models"]
assert rows[0]["id"] == "somebody/new-model", rows[0]
assert rows[0].get("samplingParams") == {"temperature": 0.4}, rows[0]
PY

# --- the fake pi that PI_CMD resolves through
cat >"$bin/fake-pi" <<'PI'
#!/bin/sh
# the test double for pi: records the argv it was exec'd with
echo "$@" >> "$PI_ARGV_LOG"
PI
chmod +x "$bin/fake-pi"
export PI_ARGV_LOG="$scratch/pi/pi-argv.log"

# --- with an argument: exec pi, with your args (PI_CMD in the fixture)
export PI_CMD=fake-pi
out=$("$UP" --port "$port" --continue 2>&1)
PI_CMD=""
unset PI_CMD
rc=$?
[ "$rc" -eq 0 ] && ok "arg execs pi" || bad "arg execs pi (rc=$rc)"
[ -f "$scratch/pi/pi-argv.log" ] && ok "fake pi ran" || bad "fake pi ran"
grep -q -- "--continue" "$scratch/pi/pi-argv.log" && ok "pi got the arg" || bad "pi got the arg"

# --- -h/--help: no key minted, no models.json, no server verb
# (clear the state files first; the engine keeps running)
rm -f "$scratch/pi/models.json" "$scratch/box/Library/Application Support/MlxVlm/api-keys/$port"
out=$("$UP" -h 2>&1)
rc=$?
[ "$rc" -eq 0 ] && ok "help exits 0" || bad "help exits 0"
printf '%s\n' "$out" | grep -q "mlx-vlm-up" && ok "help prints usage" || bad "help prints usage"
[ ! -e "$scratch/pi/models.json" ] && ok "help writes no models.json" || bad "help writes no models.json"
keys=$scratch/box/Library/Application\ Support/MlxVlm/api-keys
[ -z "$(find "$keys" -type f 2>/dev/null)" ] && ok "help mints no key" || bad "help mints no key"

echo "== launcher: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
