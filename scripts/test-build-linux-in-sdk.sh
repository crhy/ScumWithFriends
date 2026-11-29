#!/bin/bash
# Offline self-test for the Scum With Friends Linux-in-SDK build inputs (the
# CardsWithCats f293 guard shape, f301). scripts/build-linux-in-sdk.sh builds
# the Flutter Linux release bundle inside the org.freedesktop.Sdk sandbox, so
# its SDK_VERSION default must equal the flatpak manifest runtime-version: pin
# AND the org.freedesktop.Platform//<ver> plus org.freedesktop.Sdk//<ver>
# install pins the release flatpak job runs, or the sandbox builds against a
# runtime the shipped manifest never declares. The bundle it prints must keep
# the build/linux/x64/<mode>/bundle layout the ci.yml linux job uploads and
# that scripts/build-flatpak.sh stages its flatpak/prebuilt dir from. The SDK
# script appears in no CI run: step today, so nothing catches a silent SDK
# pin drift or moved bundle path until the release flatpak is built on
# GitHub. This test asserts the real checkout agrees, then tampers single
# inputs in copies under build/ and asserts every drift is detected. No
# flatpak, no Flutter, no network: bash + coreutils + grep only, normal user,
# no sudo.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"

APP_ID=io.github.crhy.ScumWithFriends
guard_run='- run: bash scripts/test-build-linux-in-sdk.sh'

work="$repo/build/sdk-build-test.$$"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

check_sdk_build() {
  local root="$1"
  local script="$root/scripts/build-linux-in-sdk.sh"
  local builder="$root/scripts/build-flatpak.sh"
  local manifest="$root/flatpak/$APP_ID.yml"
  local ci="$root/.github/workflows/ci.yml"
  local release="$root/.github/workflows/release.yml"

  # (a) the SDK script and every input it must agree with exist, and the SDK
  # script runs under bash's strict mode.
  local f
  for f in "$script" "$builder" "$manifest" "$ci" "$release"; do
    if [ ! -f "$f" ]; then
      echo "missing SDK build input ${f#"$root"/}" >&2
      return 1
    fi
  done
  if ! grep -qxF "set -euo pipefail" "$script"; then
    echo "scripts/build-linux-in-sdk.sh is not set -euo pipefail" >&2
    return 1
  fi

  # (b) one default SDK_VERSION in the SDK script, one runtime-version: pin in
  # the flatpak manifest, one Platform// and one Sdk// install pin in
  # release.yml, and all four must be the same version: the SDK sandbox runs
  # org.freedesktop.Sdk//$SDK_VERSION, so it must be the runtime the manifest
  # declares and the release flatpak job installs.
  local script_ver manifest_ver platform_ver sdk_ver
  script_ver=$(grep -oE 'SDK_VERSION:-[0-9][0-9.]*' "$script" | sed 's/^SDK_VERSION:-//' | sort -u || true)
  manifest_ver=$(grep -oE 'runtime-version: "[0-9][0-9.]*"' "$manifest" | sed 's/^runtime-version: "//; s/"$//' | sort -u || true)
  platform_ver=$(grep -oE 'org\.freedesktop\.Platform//[0-9][0-9.]*' "$release" | sed 's#^org\.freedesktop\.Platform//##' | sort -u || true)
  sdk_ver=$(grep -oE 'org\.freedesktop\.Sdk//[0-9][0-9.]*' "$release" | sed 's#^org\.freedesktop\.Sdk//##' | sort -u || true)
  if [ -z "$script_ver" ] || [ "$(printf '%s\n' "$script_ver" | wc -l)" -ne 1 ]; then
    echo "scripts/build-linux-in-sdk.sh does not default exactly one SDK_VERSION" >&2
    return 1
  fi
  if [ -z "$manifest_ver" ] || [ "$(printf '%s\n' "$manifest_ver" | wc -l)" -ne 1 ]; then
    echo "flatpak/$APP_ID.yml does not pin exactly one runtime-version:" >&2
    return 1
  fi
  if [ -z "$platform_ver" ] || [ "$(printf '%s\n' "$platform_ver" | wc -l)" -ne 1 ]; then
    echo "release.yml does not install exactly one org.freedesktop.Platform//<ver>" >&2
    return 1
  fi
  if [ -z "$sdk_ver" ] || [ "$(printf '%s\n' "$sdk_ver" | wc -l)" -ne 1 ]; then
    echo "release.yml does not install exactly one org.freedesktop.Sdk//<ver>" >&2
    return 1
  fi
  if [ "$script_ver" != "$manifest_ver" ] || [ "$script_ver" != "$platform_ver" ] || [ "$script_ver" != "$sdk_ver" ]; then
    echo "SDK_VERSION default $script_ver does not match manifest runtime-version $manifest_ver or release.yml Platform//$platform_ver Sdk//$sdk_ver" >&2
    return 1
  fi

  # (c) the SDK script builds flutter --release and its "Bundle ready:" line
  # keeps the build/linux/x64/<mode>/bundle layout the ci.yml linux job
  # uploads (only the build mode may differ: the SDK script builds release,
  # CI uploads debug).
  if ! grep -qxF "flutter build linux --release" "$script"; then
    echo "scripts/build-linux-in-sdk.sh does not run 'flutter build linux --release'" >&2
    return 1
  fi
  local layout='build/linux/x64/[A-Za-z0-9][A-Za-z0-9_-]*/bundle'
  local normalize='s#^(build/linux/x64/)[^/]+(/bundle)$#\1*\2#'
  local script_bundle ci_bundle
  script_bundle=$(grep -oE "$layout" "$script" | sed -E "$normalize" | sort -u || true)
  ci_bundle=$(grep -oE "$layout" "$ci" | sed -E "$normalize" | sort -u || true)
  if [ -z "$script_bundle" ] || [ "$(printf '%s\n' "$script_bundle" | wc -l)" -ne 1 ]; then
    echo "scripts/build-linux-in-sdk.sh does not print exactly one build/linux/x64/<mode>/bundle path" >&2
    return 1
  fi
  if [ -z "$ci_bundle" ] || [ "$(printf '%s\n' "$ci_bundle" | wc -l)" -ne 1 ]; then
    echo "ci.yml does not upload exactly one build/linux/x64/<mode>/bundle artifact" >&2
    return 1
  fi
  if [ "$script_bundle" != "$ci_bundle" ]; then
    echo "SDK bundle layout $script_bundle does not match the ci.yml linux artifact layout $ci_bundle" >&2
    return 1
  fi

  # (d) scripts/build-flatpak.sh runs the SDK script and stages its
  # flatpak/prebuilt dir from exactly the same <mode> bundle path the SDK
  # script prints (both release).
  if ! grep -qF 'scripts/build-linux-in-sdk.sh' "$builder"; then
    echo "scripts/build-flatpak.sh does not call scripts/build-linux-in-sdk.sh" >&2
    return 1
  fi
  local script_layout builder_bundle
  script_layout=$(grep -oE "$layout" "$script" | sort -u || true)
  builder_bundle=$(grep -oE "$layout" "$builder" | sort -u || true)
  if [ -z "$builder_bundle" ] || [ "$(printf '%s\n' "$builder_bundle" | wc -l)" -ne 1 ]; then
    echo "scripts/build-flatpak.sh does not stage exactly one build/linux/x64/<mode>/bundle path" >&2
    return 1
  fi
  if [ "$script_layout" != "$builder_bundle" ]; then
    echo "scripts/build-flatpak.sh stages from $builder_bundle, not the SDK bundle $script_layout" >&2
    return 1
  fi

  # (e) the guard itself is wired into ci.yml, so every push checks the SDK
  # pins instead of only the release flatpak job noticing late.
  if ! grep -qF -- "$guard_run" "$ci"; then
    echo "ci.yml does not run scripts/test-build-linux-in-sdk.sh" >&2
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

# Fresh copy of the SDK build inputs to tamper with.
stage() {
  rm -rf "$work/pkg"
  mkdir -p "$work/pkg/scripts" "$work/pkg/flatpak" "$work/pkg/.github/workflows"
  cp "$repo/scripts/build-linux-in-sdk.sh" "$work/pkg/scripts/build-linux-in-sdk.sh"
  cp "$repo/scripts/build-flatpak.sh" "$work/pkg/scripts/build-flatpak.sh"
  cp "$repo/flatpak/$APP_ID.yml" "$work/pkg/flatpak/$APP_ID.yml"
  cp "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
  cp "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
}

# The real checkout must pass as-is.
check_sdk_build "$repo"

# Tamper 1: the SDK script defaulting to another SDK_VERSION must fail.
stage
rewrite 'SDK_VERSION:-25.08' 'SDK_VERSION:-24.08' \
  "$repo/scripts/build-linux-in-sdk.sh" "$work/pkg/scripts/build-linux-in-sdk.sh"
if check_sdk_build "$work/pkg" 2>/dev/null; then
  echo "FAIL: SDK_VERSION default drift from the flatpak pins not detected" >&2
  exit 1
fi

# Tamper 2: the flatpak manifest runtime-version: changed alone must fail.
stage
rewrite 'runtime-version: "25.08"' 'runtime-version: "24.08"' \
  "$repo/flatpak/$APP_ID.yml" "$work/pkg/flatpak/$APP_ID.yml"
if check_sdk_build "$work/pkg" 2>/dev/null; then
  echo "FAIL: manifest runtime-version: drift from the SDK_VERSION default not detected" >&2
  exit 1
fi

# Tamper 3: the release flatpak job's Sdk// install pin changed alone must fail.
stage
rewrite 'org.freedesktop.Sdk//25.08' 'org.freedesktop.Sdk//24.08' \
  "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
if check_sdk_build "$work/pkg" 2>/dev/null; then
  echo "FAIL: release.yml org.freedesktop.Sdk// pin drift from the SDK_VERSION default not detected" >&2
  exit 1
fi

# Tamper 4: the release flatpak job's Platform// install pin changed alone
# must fail (the sandbox builds against the SDK, the manifest runs on the
# Platform; either one drifting apart breaks the shipped flatpak).
stage
rewrite 'org.freedesktop.Platform//25.08' 'org.freedesktop.Platform//24.08' \
  "$repo/.github/workflows/release.yml" "$work/pkg/.github/workflows/release.yml"
if check_sdk_build "$work/pkg" 2>/dev/null; then
  echo "FAIL: release.yml org.freedesktop.Platform// pin drift from the SDK_VERSION default not detected" >&2
  exit 1
fi

# Tamper 5: the SDK script moving its bundle out of the CI linux artifact
# layout must fail.
stage
rewrite 'build/linux/x64/release/bundle' 'build/linux/x64/release/staging/bundle' \
  "$repo/scripts/build-linux-in-sdk.sh" "$work/pkg/scripts/build-linux-in-sdk.sh"
if check_sdk_build "$work/pkg" 2>/dev/null; then
  echo "FAIL: SDK bundle path leaving the build/linux/x64/<mode>/bundle layout not detected" >&2
  exit 1
fi

# Tamper 6: dropping the guard's - run: wiring from ci.yml must fail.
stage
rewrite '- run: bash scripts/test-build-linux-in-sdk.sh' '' \
  "$repo/.github/workflows/ci.yml" "$work/pkg/.github/workflows/ci.yml"
if check_sdk_build "$work/pkg" 2>/dev/null; then
  echo "FAIL: guard removed from ci.yml not detected" >&2
  exit 1
fi

echo "PASS: Linux-in-SDK build inputs agree and all six tampers are detected"
