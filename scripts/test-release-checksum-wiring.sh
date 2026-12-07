#!/bin/bash
# Offline guard for the Scum With Friends release-checksum WIRING (f304).
# scripts/sha256sums.sh + scripts/test-release-checksums.sh already pass
# offline in this checkout, but before f304 neither workflow ran them: the
# checksum lane was pure paper. Worse, the release job wrote the SHA256SUMS it
# publishes as a release asset with `bash scripts/sha256sums.sh dist >
# dist/SHA256SUMS` and NEVER ran `sha256sum -c` on it, so a truncated or
# corrupt manifest shipped unchecked and only the human downloading it could
# notice. This guard pins, against the two workflow files in the checkout:
#   - ci.yml's Analyze and test job runs the checksums self-test, then this
#     guard, self-test first;
#   - release.yml's release: job runs the self-test BEFORE the Write SHA256SUMS
#     manifest step, and a verify step running `cd dist && sha256sum -c
#     SHA256SUMS` AFTER the manifest step but BEFORE the
#     softprops/action-gh-release upload (the manifest paths are relative to
#     dist, exactly as the self-test asserts);
#   - every actions/upload-artifact@v4 step in release.yml carries
#     if-no-files-found: error (uses == flags, both non-zero), and the
#     release: job's needs: list is exactly the other job ids in release.yml;
#   - this guard's own - run: line lives in ci.yml: a guard nobody runs is the
#     bug it is guarding.
# It asserts the real checkout agrees, then tampers single wiring inputs in
# copies under build/ and asserts every drift is detected. No Flutter, no
# flatpak, no network: bash + coreutils + grep only, normal user, no sudo.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"

work="$repo/build/release-checksum-wiring-test.$$"
tmp="$work/segment"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT
mkdir -p "$work"

# line_in <file> <extended-pattern>: first matching line number, empty if none.
line_in() {
  local hit
  hit=$(grep -nE -- "$2" "$1" | cut -d: -f1 | head -n1) || true
  printf '%s\n' "$hit"
}

# count_in <file> <extended-pattern>: number of matching lines.
count_in() {
  printf '%s\n' "$(grep -cE -- "$2" "$1" || true)"
}

# job_segment <file> <start-line>: print [start-line, next job-key line after
# it - 1], or [start-line, EOF] when no later job key exists. Job keys sit at
# two-space indent in these workflows.
job_segment() {
  local file="$1" start="$2" end="" k last
  for k in $(grep -nE '^  [A-Za-z0-9_-]+:$' "$file" | cut -d: -f1); do
    if [ "$k" -gt "$start" ]; then
      end=$k
      break
    fi
  done
  last=$(grep -c '' < "$file")
  if [ -n "$end" ]; then
    sed -n "${start},$((end - 1))p" "$file"
  else
    sed -n "${start},${last}p" "$file"
  fi
}

check_wiring() {
  local root="$1"
  local ci="$root/.github/workflows/ci.yml"
  local release="$root/.github/workflows/release.yml"
  local ci_run='- run: bash scripts/test-release-checksum-wiring.sh'

  # The two workflows the guard pins exist.
  local f
  for f in "$ci" "$release"; do
    if [ ! -f "$f" ]; then
      echo "missing workflow ${f#"$root"/}" >&2
      return 1
    fi
  done

  # (a) ci.yml's Analyze and test job runs the checksums self-test AND this
  # guard, self-test first, and the guard's own - run: line exists (a guard
  # nobody runs is the bug it is guarding).
  local name_line
  name_line=$(line_in "$ci" '^ *name: Analyze and test')
  if [ -z "$name_line" ]; then
    echo "ci.yml has no Analyze and test job" >&2
    return 1
  fi
  job_segment "$ci" "$name_line" > "$tmp"
  local self_ci wiring_ci
  self_ci=$(line_in "$tmp" '[0-9 ]*run: bash scripts/test-release-checksums\.sh')
  wiring_ci=$(line_in "$tmp" "$ci_run")
  if [ -z "$self_ci" ]; then
    echo "ci.yml's Analyze and test job does not run scripts/test-release-checksums.sh" >&2
    return 1
  fi
  if [ -z "$wiring_ci" ]; then
    echo "ci.yml does not run scripts/test-release-checksum-wiring.sh" >&2
    return 1
  fi
  if [ "$self_ci" -ge "$wiring_ci" ]; then
    echo "ci.yml runs the checksums self-test only after this guard" >&2
    return 1
  fi

  # (b) release.yml's release: job: the self-test runs BEFORE the Write
  # SHA256SUMS manifest step, the manifest step still writes dist/SHA256SUMS,
  # and a verify step running `sha256sum -c SHA256SUMS` from inside dist (the
  # manifest paths are relative to dist) exists AFTER the manifest step.
  local release_job manifest_line
  release_job=$(line_in "$release" '^  release:$')
  if [ -z "$release_job" ]; then
    echo "release.yml has no release: job" >&2
    return 1
  fi
  manifest_line=$(line_in "$release" '^ *- name: Write SHA256SUMS manifest')
  if [ -z "$manifest_line" ]; then
    echo "release.yml has no 'name: Write SHA256SUMS manifest' step" >&2
    return 1
  fi
  job_segment "$release" "$release_job" > "$tmp"
  if ! grep -qF 'bash scripts/sha256sums.sh dist > dist/SHA256SUMS' "$tmp"; then
    echo "release.yml's manifest step no longer writes dist/SHA256SUMS via scripts/sha256sums.sh" >&2
    return 1
  fi
  local self_rel manifest_in verify verify_run
  self_rel=$(line_in "$tmp" '[0-9 ]*run: bash scripts/test-release-checksums\.sh')
  manifest_in=$(line_in "$tmp" '^ *- name: Write SHA256SUMS manifest')
  if [ -z "$self_rel" ]; then
    echo "release.yml's release job does not run scripts/test-release-checksums.sh" >&2
    return 1
  fi
  if [ "$self_rel" -ge "$manifest_in" ]; then
    echo "release.yml's release job self-tests the checksum helper only at/after the manifest step" >&2
    return 1
  fi
  verify=$(line_in "$tmp" 'sha256sum -c SHA256SUMS')
  if [ -z "$verify" ]; then
    echo "release.yml's release job never runs sha256sum -c on dist/SHA256SUMS" >&2
    return 1
  fi
  verify_run=$(line_in "$tmp" 'cd dist && sha256sum -c SHA256SUMS')
  if [ -z "$verify_run" ]; then
    echo "release.yml's release job does not verify SHA256SUMS from inside dist" >&2
    return 1
  fi
  if [ "$verify" -le "$manifest_in" ]; then
    echo "release.yml verifies SHA256SUMS before writing the manifest" >&2
    return 1
  fi

  # (c) every actions/upload-artifact@v4 in release.yml carries
  # if-no-files-found: error: an empty artifact must fail the build, not
  # publish nothing. The counts must match and both be non-zero.
  local uses flags
  uses=$(count_in "$release" 'uses: actions/upload-artifact@v4')
  flags=$(count_in "$release" 'if-no-files-found: error')
  if [ "$uses" -eq 0 ]; then
    echo "release.yml uploads no actions/upload-artifact@v4 artifact" >&2
    return 1
  fi
  if [ "$uses" -ne "$flags" ]; then
    echo "release.yml has $uses upload-artifact@v4 steps but $flags if-no-files-found: error flags" >&2
    return 1
  fi

  # (d) the release: job needs exactly the other job ids in release.yml: no
  # missing platform, no phantom dependency. Only keys below the jobs: line
  # are jobs; the two-space keys under on: (push, workflow_dispatch) are not.
  local jobs_line k line name others="" required actual
  jobs_line=$(line_in "$release" '^jobs:$')
  if [ -z "$jobs_line" ]; then
    echo "release.yml has no jobs: section" >&2
    return 1
  fi
  for k in $(grep -nE '^  [A-Za-z0-9_-]+:$' "$release" | cut -d: -f1); do
    if [ "$k" -gt "$jobs_line" ]; then
      line=$(sed -n "${k}p" "$release")
      name=${line#  }
      name=${name%:}
      others+="$name"$'\n'
    fi
  done
  required=$(printf '%s' "$others" | grep -vx 'release' | sort || true)
  actual=$(grep -m1 '^ *needs: \[' "$release" | sed 's/^ *needs: \[//; s/\]//' | tr ',' '\n' | sed 's/^ *//; s/ *$//' | sort || true)
  if [ -z "$required" ] || [ -z "$actual" ]; then
    echo "release.yml's release job has an empty needs: list or no other jobs" >&2
    return 1
  fi
  if [ "$required" != "$actual" ]; then
    echo "release.yml's release needs: is not exactly its other jobs: [$required] vs [$actual]" >&2
    return 1
  fi

  # (e) the verify step still sits BEFORE the softprops/action-gh-release
  # upload it guards (the checks above put it after the manifest step).
  local verify_global upload_line
  verify_global=$(line_in "$release" 'cd dist && sha256sum -c SHA256SUMS')
  upload_line=$(line_in "$release" 'uses: softprops/action-gh-release@v2')
  if [ -z "$upload_line" ]; then
    echo "release.yml no longer uploads the release with softprops/action-gh-release" >&2
    return 1
  fi
  if [ -n "$verify_global" ] && [ "$verify_global" -ge "$upload_line" ]; then
    echo "release.yml's sha256sum -c verify step does not run before softprops/action-gh-release" >&2
    return 1
  fi
}

# Delete every line matching <extended-pattern> from src into dst.
delete_line() {
  local pattern="$1" src="$2" dst="$3"
  grep -vE -- "$pattern" "$src" > "$dst"
}

# Fresh copy of the two workflows to tamper with.
stage() {
  rm -rf "$work/pkg"
  mkdir -p "$work/pkg/.github/workflows"
  cp "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
  cp "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
}

# The real checkout must pass as-is.
check_wiring "$repo"

# Tamper 1: deleting the guard's own wiring line from ci.yml must fail.
stage
delete_line '- run: bash scripts/test-release-checksum-wiring\.sh' \
  "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
if check_wiring "$work/pkg" 2>/dev/null; then
  echo "FAIL: guard's own wiring line deleted from ci.yml not detected" >&2
  exit 1
fi

# Tamper 2: deleting the checksums self-test line from ci.yml must fail.
stage
delete_line '- run: bash scripts/test-release-checksums\.sh' \
  "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
if check_wiring "$work/pkg" 2>/dev/null; then
  echo "FAIL: checksums self-test line deleted from ci.yml not detected" >&2
  exit 1
fi

# Tamper 3: moving the release job's self-test step after the manifest step
# (here: to the end of the release job) must fail.
stage
delete_line '^ *run: bash scripts/test-release-checksums\.sh$' \
  "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
printf '      - run: bash scripts/test-release-checksums.sh\n' >> "$work/pkg/.github/workflows/release.yml"
if check_wiring "$work/pkg" 2>/dev/null; then
  echo "FAIL: release job self-test moved after the manifest step not detected" >&2
  exit 1
fi

# Tamper 4: deleting the release job's verify step must fail.
stage
delete_line '(name: Verify SHA256SUMS manifest|run: cd dist && sha256sum -c SHA256SUMS)' \
  "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
if check_wiring "$work/pkg" 2>/dev/null; then
  echo "FAIL: release job verify step deleted not detected" >&2
  exit 1
fi

# Tamper 5: dropping one if-no-files-found: error flag must fail.
stage
delete_line '^ *if-no-files-found: error$' \
  "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
if check_wiring "$work/pkg" 2>/dev/null; then
  echo "FAIL: one if-no-files-found: error flag dropped from release.yml not detected" >&2
  exit 1
fi

# Tamper 6: an extra entry in the release job's needs: list must fail.
stage
sed 's/^ *needs: \[android, linux, flatpak, ios, macos, windows\]$/    needs: [android, linux, flatpak, ios, macos, windows, macos]/' \
  "$repo/.github/workflows/release.yml" > "$work/pkg/.github/workflows/release.yml"
if check_wiring "$work/pkg" 2>/dev/null; then
  echo "FAIL: extra entry in release.yml needs: list not detected" >&2
  exit 1
fi

echo "PASS: release-checksum wiring is pinned and all six tampers are detected"
