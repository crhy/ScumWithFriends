#!/bin/bash
# Offline self-test for scripts/sha256sums.sh. Builds a throwaway dist/ fixture
# under build/ with two files in two subdirs (like the release job's downloaded
# artifacts), runs the helper, and asserts `sha256sum -c SHA256SUMS` passes
# from inside dist; then tampers one file's contents and asserts the same
# check fails. No dart/flutter, no network, no sudo, normal user.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
helper="$here/sha256sums.sh"

work="$here/../build/release-checksums-test.$$"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/dist/scum-debug-apk" "$work/dist/scum-debug-linux"
printf 'fake apk bits\n'  > "$work/dist/scum-debug-apk/scum-debug.apk"
printf 'fake bundle bits\n' > "$work/dist/scum-debug-linux/scum"

bash "$helper" "$work/dist" > "$work/dist/SHA256SUMS"

# Exactly the two fixture files, with paths relative to dist, and no entry
# for the manifest itself.
lines=$(grep -c '' < "$work/dist/SHA256SUMS")
if [ "$lines" -ne 2 ]; then
  echo "FAIL: manifest has $lines lines, expected 2" >&2
  exit 1
fi
if grep -q 'SHA256SUMS' "$work/dist/SHA256SUMS"; then
  echo "FAIL: manifest lists itself" >&2
  exit 1
fi
if ! grep -q '[[:space:]]scum-debug-apk/scum-debug.apk$' "$work/dist/SHA256SUMS" \
  || ! grep -q '[[:space:]]scum-debug-linux/scum$' "$work/dist/SHA256SUMS"; then
  echo "FAIL: manifest paths not relative to dist as expected" >&2
  cat "$work/dist/SHA256SUMS" >&2
  exit 1
fi

cd "$work/dist"
if ! sha256sum -c SHA256SUMS; then
  echo "FAIL: clean fixture did not verify" >&2
  exit 1
fi

printf 'tampered bits\n' > scum-debug-apk/scum-debug.apk
if sha256sum -c SHA256SUMS; then
  echo "FAIL: tampered file still verified" >&2
  exit 1
fi

echo "release-checksums self-test OK"
