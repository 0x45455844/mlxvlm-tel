#!/bin/sh
# tests/tuning.sh — tuning values read: env + tune.local (file wins).

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"

# --- tune.local wins over the environment
printf 'MTP=1\nDRAFT_BLOCK_SIZE=5\n' > "$scratch/tune.local"
out=$(MTP=0 DRAFT_BLOCK_SIZE=2 "$CTR" tuning)
printf '%s\n' "$out"
printf '%s\n' "$out" | grep -q "MTP=1  # tune.local" && ok "tune.local wins over env (MTP)" || bad "tune.local wins over env (MTP)"
printf '%s\n' "$out" | grep -q "DRAFT_BLOCK_SIZE=5  # tune.local" && ok "tune.local wins over env (block size)" || bad "tune.local wins over env (block size)"

# --- env-only values print as env (file empty/absent)
: > "$scratch/tune.local"
out=$(MTP=0 DRAFT_BLOCK_SIZE=2 "$CTR" tuning 2>/dev/null)
printf '%s\n' "$out" | grep -q "MTP=0  # env" && ok "env-only prints as env" || bad "env-only prints as env"

# --- comment and blank lines are ignored
printf '# a comment\n\nHOST=0.0.0.0\n' > "$scratch/tune.local"
out=$("$CTR" tuning)
printf '%s\n' "$out" | grep -q "HOST=0.0.0.0  # tune.local" && ok "file parsed (comment skipped)" || bad "file parsed (comment skipped)"
printf '%s\n' "$out" | grep -q "^# " && bad "comment leaked to output" || ok "comment not printed"

echo "== tuning: $((fails)) failures"
[ "$fails" -eq 0 ] && echo PASS || exit 1
