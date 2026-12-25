#!/bin/sh
# Check that generated.lean lists what the sources of a small project don't
# spell out, with the names it is told are known left out.
# Usage: lean.sh LEAN
set -eu

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cat > My.lean <<'EOF'
namespace My
structure Pair (α : Type u) where
  fst : α
theorem Pair.known (p : Pair Nat) : p.fst = p.fst := rfl
macro "make" : command => `(theorem $(Lean.mkIdent `made) (n : Nat) : n + 0 = n := rfl)
make
end My
EOF
sed -i.bak '1i\
import Lean
' My.lean
printf 'My.Pair.known\n' > known
"$1" -o My.olean My.lean
LEAN_PATH=$work "$1" --run "$here/../scripts/generated.lean" My known out
grep -q "$(printf '^My.Pair.fst\tfield\tMy:4\t{α : Type u} (self : My.Pair α) : α$')" out
grep -q "$(printf '^My.made\ttheorem\tMy:7\t')" out
! grep -q "^My.Pair.known" out
! grep -q "casesOn" out
echo "ok: $("$1" --version)"
