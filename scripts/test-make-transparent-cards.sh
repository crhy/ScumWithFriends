#!/bin/bash
# Offline test for the Scum With Friends card-asset generator inputs. The
# standalone scripts/make_transparent_cards.py "removes" a white background by
# maximising alpha while keeping the same result drawn on solid white, and its
# inline comments document the exact colour/alpha contract (white -> alpha 0,
# black unchanged, red=1/green=0.5/blue=0.5 -> alpha 0.5, and
# red=1/green=0.5/blue=0.25 -> green=1/3, alpha 0.75). The converter runs in
# ZERO workflow run: step, so nothing catches a silent rewrite of its alpha
# math; the rebuilt cards would only look wrong to a human. This test asserts
# the documented equations are still there, that the converter stays out of
# both workflows' run: steps (except this guard's own wiring), that ci.yml's
# pillow install for this guard is runner-safe (PEP 668:
# --break-system-packages), and then runs the python contract test
# (test-make-transparent-cards.py: PIL only, scratch under build/). It
# tampers copies under build/ and asserts each drift is detected. No network,
# no Flutter: bash + coreutils + grep/python with PIL, runs as a normal user
# under build/, no sudo.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"

work="$repo/build/transparent-cards-test.$$"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

check_converter() {
  local root="$1"
  local script="$root/scripts/make_transparent_cards.py"
  local ci="$root/.github/workflows/ci.yml"
  local release="$root/.github/workflows/release.yml"
  local guard_run='- run: bash scripts/test-make-transparent-cards.sh'

  # (a) the converter exists, and BOTH workflows exist to check it against.
  if [ ! -f "$script" ]; then
    echo "missing scripts/make_transparent_cards.py under $root" >&2
    return 1
  fi
  if [ ! -f "$ci" ]; then
    echo "missing .github/workflows/ci.yml under $root" >&2
    return 1
  fi
  if [ ! -f "$release" ]; then
    echo "missing .github/workflows/release.yml under $root" >&2
    return 1
  fi

  # (b) the converter is invoked by NO run: step in either workflow except
  # this guard's own wiring (the guard test below is what keeps it honest), so
  # wiring the converter directly into CI must be a deliberate, reviewed
  # change.
  local run_line='^[[:space:]]*- run:'
  if grep -E "$run_line" "$ci" | grep -qF 'make_transparent_cards.py'; then
    echo "ci.yml runs scripts/make_transparent_cards.py; this guard was expected to be its only CI hook" >&2
    return 1
  fi
  if grep -E "$run_line" "$release" | grep -qF 'make_transparent_cards.py'; then
    echo "release.yml runs scripts/make_transparent_cards.py; this guard was expected to be its only CI hook" >&2
    return 1
  fi

  # (c) this guard's own - run: line lives in ci.yml: a guard nobody runs is
  # the bug it is guarding, so deleting it must fail the guard.
  if ! grep -qF -- "$guard_run" "$ci"; then
    echo "ci.yml does not run scripts/test-make-transparent-cards.sh: this guard wires no CI step" >&2
    return 1
  fi

  # (d) the documented colour/alpha contract: the white/black contract comment
  # and the worked equations in the converter's comments. A silent rewrite of
  # the alpha math that drops or rewrites them must fail here, because the
  # python contract test below only pins the shipped behaviour, not the
  # documented intent.
  if ! grep -qF 'Solid white becomes fully transparent, solid black is unchanged' "$script"; then
    echo "scripts/make_transparent_cards.py no longer documents the solid white/black contract" >&2
    return 1
  fi
  if ! grep -qF 'red=1, green=0.5, blue=0.5 => red=1, green=0, blue=0, alpha=0.5' "$script"; then
    echo "scripts/make_transparent_cards.py no longer documents red=1, green=0.5, blue=0.5 => red=1, green=0, blue=0, alpha=0.5" >&2
    return 1
  fi
  if ! grep -qF 'red=1, green=0.5, blue=0.25 => red=1, green=1/3, blue=0, alpha=0.75' "$script"; then
    echo "scripts/make_transparent_cards.py no longer documents red=1, green=0.5, blue=0.25 => red=1, green=1/3, blue=0, alpha=0.75" >&2
    return 1
  fi
  if ! grep -qF 'red=1, green=1, blue=1 => alpha=0, rgb=<anything>' "$script"; then
    echo "scripts/make_transparent_cards.py no longer documents red=1, green=1, blue=1 => alpha=0, rgb=<anything>" >&2
    return 1
  fi
}

# Rewrite src into dst with every occurrence of $1 replaced by $2 (bash only).
rewrite() {
  local old="$1" new="$2" src="$3" dst="$4"
  local line out=()
  while IFS= read -r line || [ -n "$line" ]; do
    out+=("${line//${old}/${new}}")
  done < "$src"
  printf '%s\n' "${out[@]}" > "$dst"
}

# Delete every line matching $1 (extended regex) from src into dst.
delete_line() {
  local pattern="$1" src="$2" dst="$3"
  grep -vE -- "$pattern" "$src" > "$dst"
}

# Fresh copy of the converter inputs to tamper with.
stage() {
  rm -rf "$work/pkg"
  mkdir -p "$work/pkg/scripts" "$work/pkg/.github/workflows"
  cp "$repo/scripts/make_transparent_cards.py" "$work/pkg/scripts/make_transparent_cards.py"
  cp "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
  cp "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
}

# The real checkout must pass as-is.
check_converter "$repo"

# Tamper 1: changing one worked example's alpha in the converter must fail
# (silent rewrite of the alpha math caught via its documented contract).
stage
rewrite 'green=0, blue=0, alpha=0.5' 'green=0.25, blue=0, alpha=0.75' \
  "$repo/scripts/make_transparent_cards.py" "$work/pkg/scripts/make_transparent_cards.py"
if check_converter "$work/pkg" 2>/dev/null; then
  echo "FAIL: worked example alpha changed in scripts/make_transparent_cards.py not detected" >&2
  exit 1
fi

# Tamper 2: deleting the white/black contract comment must fail.
stage
delete_line 'Solid white becomes fully transparent, solid black is unchanged' \
  "$repo/scripts/make_transparent_cards.py" "$work/pkg/scripts/make_transparent_cards.py"
if check_converter "$work/pkg" 2>/dev/null; then
  echo "FAIL: white/black contract comment removed from scripts/make_transparent_cards.py not detected" >&2
  exit 1
fi

# Tamper 3: deleting the guard's own wiring line from ci.yml must fail (a
# guard nobody runs is the bug it is guarding).
stage
delete_line '^[[:space:]]*- run: bash scripts/test-make-transparent-cards\.sh[[:space:]]*$' \
  "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
if check_converter "$work/pkg" 2>/dev/null; then
  echo "FAIL: guard's own wiring line deleted from ci.yml not detected" >&2
  exit 1
fi

# (e) the pillow install feeding this guard in ci.yml must be runner-safe:
# GitHub's ubuntu-latest system Python is externally managed (PEP 668), so a
# bare `python3 -m pip install pillow` aborts with externally-managed-environment
# and the guard step below is silently skipped on the runner. Assert the pillow
# install step carries the documented --break-system-packages escape.
if ! grep -E '^[[:space:]]*- run:[[:space:]]*python3 -m pip install' "$repo/.github/workflows/ci.yml" | grep -qF -- '--break-system-packages'; then
  echo "FAIL: the pillow install step in .github/workflows/ci.yml does not pass --break-system-packages; on an externally-managed (PEP 668) runner the install aborts and this guard never runs" >&2
  exit 1
fi

# (f) the python contract test: white -> alpha 0, black unchanged, both worked
# examples and an already-transparent pixel, asserted against the shipped
# converter's real webp output.
if ! python3 "$here/test-make-transparent-cards.py"; then
  echo "FAIL: python3 scripts/test-make-transparent-cards.py exited non-zero" >&2
  exit 1
fi

echo "PASS: card converter documented and out of CI run: steps, tamper cases caught, and python contract test green"
