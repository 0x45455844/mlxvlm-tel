# tests/_fixture.sh — one fixture for every mlxvlm-tel test.
#
# Sourced by each test (tests/_dbg.sh). Provides, after `start_fixture`:
#   $scratch        a temp dir; HOME is set to it — nothing touches real state
#   $box            the fake HOME
#   $port           a free port
#   $FAKE_ENGINE    absolute path to the shared fake engine
#   $bin            directory holding the fake engine launcher
# Cleanup (EXIT/INT/TERM) kills anything the test started and rm -rf's $scratch.
#
# The ctl is driven by MLX_VLM_CMD (= the launcher), which translates the
# wrapper's argv into fake_engine.py invocation. Env consumed by the launcher:
#   FAKE_MODE      "200" (default) | "empty" | "badrow" | "FOREIGN" | "<code>"
#   FAKE_GATE      absolute path to a gate file — /v1/models 503s until it exists
#   FAKE_WRONGID   the model id answered when FAKE_MODE=FOREIGN
#   FAKE_SIGNAL_LOG  absolute path; appends "sig <num>" on SIGINT/SIGTERM

set -u

_self="${BASH_SOURCE[0]:-$0}"
here=$(CDPATH= cd -- "$(dirname -- "$_self")" && pwd)
repo=$(CDPATH= cd -- "$here/.." && pwd)
FAKE_ENGINE="$here/fake_engine.py"

cleanup_fixture() {
    [ -n "${scratch:-}" ] && [ -d "$scratch" ] || return 0
    [ -f "$scratch/all.pids" ] && while read -r p; do kill -KILL "$p" 2>/dev/null; done <"$scratch/all.pids"
    for f in "$scratch"/box/Library/Logs/mlxvlm/serve-*.pid; do
        [ -f "$f" ] && kill -KILL "$(cat "$f" 2>/dev/null)" 2>/dev/null
    done
    rm -rf "$scratch"
}

start_fixture() {
    trap 'cleanup_fixture' EXIT INT TERM
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/mlxvlm-tel.XXXXXX")
    box="$scratch/box"
    bin="$box/bin"
    logdir="$box/Library/Logs/mlxvlm"
    keys="$box/Library/Application Support/MlxVlm/api-keys"
    runtime="$box/Library/Application Support/MlxVlm/runtime"
    pi_dir="$scratch/pi"
    mkdir -p "$bin" "$logdir" "$keys" "$runtime" "$pi_dir"

    port=$(python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
    export HOME="$box"
    export TUNE_FILE="$scratch/tune.local"
    export MODEL_LIST="$scratch/models.list"
    export PI_CODING_AGENT_DIR="$pi_dir"
    export PI_AGENT_DIR="$pi_dir"
    export MLX_VLM_CMD="$bin/fake-mlxvlm"
    export PATH="$bin:$PATH"

    cat >"$bin/fake-mlxvlm" <<'LAUNCHER'
#!/bin/sh
[ -n "${FAKE_ARGV_LOG:-}" ] && printf '%s\n' "$*" >> "$FAKE_ARGV_LOG"
MODEL="" PORT="" KEY="" KV=""
while [ $# -gt 0 ]; do
  case "$1" in
    --model) MODEL="$2"; shift 2 ;;
    --host) shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --api-key) KEY="$2"; shift 2 ;;
    --trust-remote-code) shift ;;
    --draft-kind) shift 2 ;;
    --draft-block-size) shift 2 ;;
    --draft-model) shift 2 ;;
    --max-kv-size) KV="$2"; shift 2 ;;
    *) shift ;;
  esac
done
exec python3 "__FAKE_ENGINE__" --port "$PORT" --key "$KEY" --model "$MODEL" \
  ${KV:+--max-kv-size "$KV"} \
  ${FAKE_GATE:+--gate "$FAKE_GATE"} \
  ${FAKE_MODE:+--models "$FAKE_MODE"} \
  ${FAKE_WRONGID:+--wrongid "$FAKE_WRONGID"} \
  ${FAKE_SIGNAL_LOG:+--signal-log "$FAKE_SIGNAL_LOG"} \
  ${FAKE_HEALTH_FAIL:+--health-fail}
LAUNCHER
    python3 - "$FAKE_ENGINE" "$bin/fake-mlxvlm" <<'PY'
import sys
path, target = sys.argv[1], sys.argv[2]
with open(target) as f:
    s = f.read()
with open(target, "w") as f:
    f.write(s.replace("__FAKE_ENGINE__", path))
PY
    chmod +x "$bin/fake-mlxvlm"
}

register_pid() { [ -n "${scratch:-}" ] && [ -d "$scratch" ] && echo "$1" >> "$scratch/all.pids"; }
