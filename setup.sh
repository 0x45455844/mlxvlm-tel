#!/bin/sh
# setup.sh — link the mlxvlm-tel scripts into $PIBAR_CTL (default
# ~/.local/bin) on an Apple silicon Mac, then print the next step.
#
# Link-only: the engine is never installed by this repo. It is pip
# (`pip install -U mlx-vlm`, or the exact rev the target box runs), and the
# wrapper execs it through the repo's own `mlx-vlm-exec` shim — install the
# engine first, however this box got it.
#
# Idempotent: re-run after a `git pull` to refresh the links.

set -eu

die() { echo "setup.sh: $*" >&2; exit 1; }

# --- 0. Sanity ----------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "this is for macOS"
[ "$(uname -m)" = "arm64" ] || die "expected arm64 (got $(uname -m))"
command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# The one key-command home: $PIBAR_CTL when the box sets it, ~/.local/bin
# otherwise — the same directory pibar resolves ctls from.
bin_dir="${PIBAR_CTL:-$HOME/.local/bin}"

# --- 1. Scripts ----------------------------------------------------------------
# A SYMLINK, not a copy: the scripts resolve their own directory
# (Path(__file__).resolve().parent) for mlx_vlm_lib.py, tune.local, and the
# mlx-vlm-exec shim — a copy in $bin_dir would orphan all three beside the
# repo. `ln -sfn` replaces a stale link (or a stray copy) instead of failing
# on it, so a re-run is a plain update.
mkdir -p "$bin_dir"
for script in mlx-vlm-up mlx-vlm-ctl mlx-vlm-tel mlx-vlm-exec; do
    [ -f "$here/$script" ] || die "missing $here/$script"
    chmod +x "$here/$script"
    ln -sfn "$here/$script" "$bin_dir/$script"
    echo "setup.sh: linked $bin_dir/$script -> $here/$script"
done

# --- 2. PATH and next steps ------------------------------------------------------
case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) echo "setup.sh: NOTE — $bin_dir is not on PATH; add:"
       echo "    export PATH=\"$bin_dir:\$PATH\"" ;;
esac

cat <<EOF

setup.sh: done. Next:
  mlx-vlm-up                # engine up + verified; prints the pi line, stops
  mlx-vlm-ctl status        # is the server up? (default port 8300)
  mlx-vlm-tel               # live dashboard

The engine itself is pip (mlx-vlm) — this script links the trio only.
EOF
