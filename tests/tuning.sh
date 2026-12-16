#!/bin/sh
# tests/tuning.sh — tuning values read: env + tune.local (env wins).

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"

# --- the environment wins over tune.local
printf 'MTP=1\nDRAFT_BLOCK_SIZE=5\n' > "$scratch/tune.local"
out=$(MTP=0 DRAFT_BLOCK_SIZE=2 "$CTR" tuning)
printf '%s\n' "$out"
printf '%s\n' "$out" | grep -q "MTP=0  # env" && ok "env wins over tune.local (MTP)" || bad "env wins over tune.local (MTP)"
printf '%s\n' "$out" | grep -q "DRAFT_BLOCK_SIZE=2  # env" && ok "env wins over tune.local (block size)" || bad "env wins over tune.local (block size)"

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
