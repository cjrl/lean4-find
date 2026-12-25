#!/usr/bin/env bash
# Build Loogle against a project's Lean toolchain and warm its search index.
# Usage: setup-loogle.sh [LOOGLE_DIR] [PROJECT_DIR] [INDEX_FILE]
set -euo pipefail

LOOGLE_DIR="${1:-$HOME/.local/share/loogle}"
PROJECT="${2:-$PWD}"
INDEX="${3:-}"

[ -f "$PROJECT/lean-toolchain" ] || { echo "no lean-toolchain in $PROJECT" >&2; exit 1; }

if [ -d "$LOOGLE_DIR/.git" ]; then
  # An earlier run replaced this file, which would block the update.
  git -C "$LOOGLE_DIR" checkout -q -- lean-toolchain
  git -C "$LOOGLE_DIR" pull --ff-only
else
  git clone https://github.com/nomeata/loogle "$LOOGLE_DIR"
fi

# Loogle must be built with the same toolchain as the oleans it reads.
cp "$PROJECT/lean-toolchain" "$LOOGLE_DIR/lean-toolchain"
rm -f "$LOOGLE_DIR/.lake/built-toolchain"
(cd "$LOOGLE_DIR" && lake build)
# lean4-find.el compares this with the project's version.
cp "$PROJECT/lean-toolchain" "$LOOGLE_DIR/.lake/built-toolchain"

# First run builds the on-disk index (slow); later runs reuse it.
[ -z "$INDEX" ] || mkdir -p "$(dirname "$INDEX")"
if ! (cd "$PROJECT" && lake env "$LOOGLE_DIR/.lake/build/bin/loogle" ${INDEX:+--index-file "$INDEX"} \
        --module Mathlib --json 'Nat.succ_le' >/dev/null); then
  echo "Loogle is built, but can't read the compiled Mathlib in $PROJECT." >&2
  echo "Fetch it with 'lake exe cache get' there, or choose another checkout" >&2
  echo "(lean4-find-loogle-project)." >&2
  exit 1
fi
echo "Loogle ready: $LOOGLE_DIR/.lake/build/bin/loogle"
