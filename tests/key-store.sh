#!/bin/sh
# tests/key-store.sh — per-port key store discipline.
#
# The store is the one secret for the box. key mints; key --show refuses to
# generate; key --list census; the file is 0600 and the dir 0700.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/_fixture.sh"
start_fixture

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails+1)); }

CTR="$repo/mlx-vlm-ctl"
KEY_DIR="$box/Library/Application Support/MlxVlm/api-keys"

# --- mint and reuse
k1=$("$CTR" --port "$port" key)
[ -n "$k1" ] && ok "key mints" || bad "key mints"
[ -f "$KEY_DIR/$port" ] && ok "key file exists" || bad "key file exists"
[ "$(stat -f %Lp "$KEY_DIR/$port")" = "600" ] && ok "file mode 600" || bad "file mode 600"
[ "$(stat -f %Lp "$KEY_DIR")" = "700" ] && ok "dir mode 700" || bad "dir mode 700"
k2=$("$CTR" --port "$port" key)
[ "$k1" = "$k2" ] && ok "key is reused (stable)" || bad "key is reused"

# --- --show refuses to mint (unknown port, no key yet)
before=$(find "$KEY_DIR" -type f 2>/dev/null | wc -l)
garbage=$(python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
K3=$("$CTR" --port "$garbage" key --show 2>/dev/null)
[ $? -eq 1 ] && [ -z "$K3" ] && ok "--show refuses to mint" || bad "--show refuses to mint"
after=$(find "$KEY_DIR" -type f 2>/dev/null | wc -l)
[ "$before" = "$after" ] && ok "--show created nothing" || bad "--show created nothing"

# --- --show prints the existing key
K4=$("$CTR" --port "$port" key --show)
[ "$K4" = "$k1" ] && ok "--show prints the real key" || bad "--show prints the real key"

# --- --list census
out=$("$CTR" --port "$port" key --list)
printf '%s\n' "$out" | grep -q ":$port" && ok "--list finds the store" || bad "--list finds the store"

echo "== key-store: $(($fails == 0 ? 0 : 0)) failures"
[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failures" >&2; exit 1; }
