#!/bin/sh
# tests/tel-schema.sh — the schema gate. The spine's validator is green against
# the recorded surfaces in fixtures/, and it turns RED when it should: a mapped
# source that is gone, a derivation with nothing to derive from, a field with no
# mapping at all, a stale ABSENT (the engine grew the metric and the schema did
# not move), and a missing recording. No engine, no server: the fixtures ARE the
# surfaces, so this suite needs no port and touches no resident process.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mlxvlm-tel-schema.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

# Run the validator against a fixtures root. Usage: run.py ROOT [ENGINE...]
cat >"$scratch/run.py" <<'PY'
import importlib.util, sys
from pathlib import Path
sys.dont_write_bytecode = True  # the gate leaves no __pycache__/ behind
spec = importlib.util.spec_from_file_location("tel_schema", sys.argv[1] + "/tel_schema.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
root = Path(sys.argv[2])
findings = [f for e in (sys.argv[3:] or list(mod.ENGINES)) for f in mod.check(e, root)]
for f in findings:
    print("FINDING:", f)
sys.exit(0 if not findings else 1)
PY

V() { root=${1:-$repo}; shift || true; python3 "$scratch/run.py" "$repo" "$root" "$@"; }
mutate() {  # mutate NAME.PATH  -> a copy of fixtures/ with one key removed
  rm -rf "$scratch/mut"; cp -R "$repo/fixtures" "$scratch/mut"
  python3 - "$scratch/mut/mlx_vlm_metrics.json" "$1" <<'PY'
import json, sys
path, dotted = sys.argv[1], sys.argv[2]
d = json.load(open(path))
node = d
for part in dotted.split(".")[:-1]:
    node = node[part]
del node[dotted.split(".")[-1]]
json.dump(d, open(path, "w"))
PY
}

echo "== green against the recorded fixtures =="
out=$(V 2>&1) && ok "every spine field resolves or is a checked ABSENT" \
              || bad "validator red on the recorded fixtures: $out"

echo "== exactly one engine is declared =="
n=$(python3 - "$repo/tel_schema.py" <<'PY'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("tel_schema", sys.argv[1])
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
print(len(mod.ENGINES))
PY
)
[ "$n" = "1" ] && ok "ENGINES names one engine" || bad "ENGINES names $n engines — one repo, one engine"

echo "== a mapped source that is gone turns it red =="
mutate summary.requests_completed
V "$scratch/mut" >/dev/null 2>&1 && bad "summary.requests_completed deleted: still green" \
                                 || ok "requests_completed with its source deleted: red"

echo "== a derivation with nothing to derive from turns it red =="
mutate latest.ttft_s
V "$scratch/mut" >/dev/null 2>&1 && bad "latest.ttft_s deleted: the derive passed anyway" \
                                 || ok "ttft_ms loses its seconds source: red"

echo "== a field with no mapping turns it red =="
cat >"$scratch/drop.py" <<'PY'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("tel_schema", sys.argv[1] + "/tel_schema.py")
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
del mod.ENGINES["mlx-vlm"]["map"]["cache_hits"]
sys.exit(0 if not mod.check("mlx-vlm") else 1)
PY
python3 "$scratch/drop.py" "$repo" >/dev/null 2>&1 && bad "an unmapped field passed" \
                                                   || ok "cache_hits unmapped: red"

echo "== a stale ABSENT turns it red =="
rm -rf "$scratch/mut2"; cp -R "$repo/fixtures" "$scratch/mut2"
python3 - "$scratch/mut2/mlx_vlm_metrics.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["summary"]["cache_hits"] = 17   # the server grew a prefix-cache counter
json.dump(d, open(p, "w"))
PY
V "$scratch/mut2" >/dev/null 2>&1 && bad "the engine grew cache_hits under an ABSENT: green" \
                                  || ok "engine grew cache_hits while the field says ABSENT: red"

echo "== a missing recording turns it red =="
rm -rf "$scratch/mut3"; cp -R "$repo/fixtures" "$scratch/mut3"
rm "$scratch/mut3/mlx_vlm_health.json"
V "$scratch/mut3" >/dev/null 2>&1 && bad "a deleted fixture still passed" \
                                  || ok "missing /health recording: red"

echo
[ $fails -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fails
