#!/bin/bash
# Offline self-test for the Scum With Friends flatpak packaging inputs (the
# CardsWithCats f290 lane, f298). scripts/build-flatpak.sh, the
# flatpak/io.github.crhy.ScumWithFriends.yml manifest and the three assets
# ($APP_ID.desktop, $APP_ID.metainfo.xml, $APP_ID.png) all name the same app
# id, and the manifest/build script install that same stem plus the
# ScumWithFriends binary the .desktop Exec= launches. A renamed app-id, a
# stale metainfo <launchable> or a missing icon stem only breaks the bundle
# when the GitHub release flatpak job runs it, so this guard pins them down
# offline. It asserts the real checkout agrees, then tampers single ids in
# copies under build/ and asserts every drift is detected. No flatpak-builder,
# no network: bash + coreutils + grep only, normal user, no sudo.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"

APP_ID=io.github.crhy.ScumWithFriends
BINARY=ScumWithFriends

work="$repo/build/flatpak-packaging-test.$$"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# value_of <file> <prefix>: first line of <file> that starts with <prefix>,
# with the prefix stripped. grep plus bash parameter expansion only.
value_of() {
  local file="$1" prefix="$2" line
  if ! line=$(grep -m1 "^$prefix" "$file"); then
    return 1
  fi
  printf '%s\n' "${line#"$prefix"}"
}

check_packaging() {
  local root="$1"
  local manifest="$root/flatpak/$APP_ID.yml"
  local desktop="$root/flatpak/$APP_ID.desktop"
  local metainfo="$root/flatpak/$APP_ID.metainfo.xml"
  local icon="$root/flatpak/$APP_ID.png"
  local builder="$root/scripts/build-flatpak.sh"

  # The manifest, the three assets named by the $APP_ID stem and the builder
  # that installs them all exist next to each other.
  local f
  for f in "$manifest" "$desktop" "$metainfo" "$icon" "$builder"; do
    if [ ! -f "$f" ]; then
      echo "missing packaging input ${f#"$root"/}" >&2
      return 1
    fi
  done

  # The single app id is byte-identical everywhere it must appear: the
  # manifest app-id, the .desktop Icon=, the metainfo <id> and its
  # <launchable type="desktop-id"> (exactly <id>.desktop), and APP_ID= in
  # scripts/build-flatpak.sh. The PNG stem is checked by the file list above.
  local yml_id icon_id meta_id launchable exec_name command raw asset_ref
  if ! yml_id=$(value_of "$manifest" "app-id: "); then
    echo "manifest has no app-id: line" >&2
    return 1
  fi
  if [ "$yml_id" != "$APP_ID" ]; then
    echo "manifest app-id is '$yml_id', not $APP_ID" >&2
    return 1
  fi
  if ! icon_id=$(value_of "$desktop" "Icon="); then
    echo "desktop file has no Icon= line" >&2
    return 1
  fi
  if [ "$icon_id" != "$APP_ID" ]; then
    echo "desktop Icon= is '$icon_id', not $APP_ID" >&2
    return 1
  fi
  if ! raw=$(grep -m1 -o '<id>[^<]*</id>' "$metainfo"); then
    echo "metainfo has no <id> element" >&2
    return 1
  fi
  meta_id=${raw#'<id>'}
  meta_id=${meta_id%'</id>'}
  if [ "$meta_id" != "$APP_ID" ]; then
    echo "metainfo <id> is '$meta_id', not $APP_ID" >&2
    return 1
  fi
  if ! raw=$(grep -m1 -o '<launchable type="desktop-id">[^<]*</launchable>' "$metainfo"); then
    echo "metainfo has no <launchable type=\"desktop-id\">" >&2
    return 1
  fi
  local lpref='<launchable type="desktop-id">'
  launchable=${raw#"$lpref"}
  launchable=${launchable%'</launchable>'}
  if [ "$launchable" != "$APP_ID.desktop" ]; then
    echo "metainfo <launchable> is '$launchable', not $APP_ID.desktop" >&2
    return 1
  fi
  if [ "$launchable" != "${meta_id}.desktop" ]; then
    echo "metainfo <launchable> does not match its own <id>" >&2
    return 1
  fi
  if ! grep -qxF "APP_ID=$APP_ID" "$builder"; then
    echo "scripts/build-flatpak.sh APP_ID is not $APP_ID" >&2
    return 1
  fi

  # The .desktop Exec= names the binary the bundle installs, not the dotted
  # id: the manifest command:, the manifest install and the builder's staged
  # binary all use that same basename.
  if ! exec_name=$(value_of "$desktop" "Exec="); then
    echo "desktop file has no Exec= line" >&2
    return 1
  fi
  if [ "$exec_name" = "$APP_ID" ]; then
    echo "desktop Exec= is the dotted app-id, not the $BINARY binary name" >&2
    return 1
  fi
  if ! command=$(value_of "$manifest" "command: "); then
    echo "manifest has no command: line" >&2
    return 1
  fi
  if [ "$exec_name" != "$command" ]; then
    echo "desktop Exec= '$exec_name' is not the manifest command: '$command'" >&2
    return 1
  fi
  if [ "$exec_name" != "$BINARY" ]; then
    echo "desktop Exec= '$exec_name' is not the $BINARY binary the bundle runs" >&2
    return 1
  fi
  if ! grep -qF "install -Dm755 -t /app/bin $exec_name" "$manifest"; then
    echo "manifest build-commands do not install the $exec_name binary into /app/bin" >&2
    return 1
  fi
  if ! grep -qF "\$PREBUILT/$exec_name" "$builder"; then
    echo "scripts/build-flatpak.sh does not stage the $exec_name binary" >&2
    return 1
  fi

  # The manifest installs all three assets by the same $APP_ID stem, and the
  # builder installs the same three from flatpak/.
  if ! grep -qF "install -Dm644 $APP_ID.desktop -t /app/share/applications/" "$manifest"; then
    echo "manifest build-commands do not install $APP_ID.desktop" >&2
    return 1
  fi
  if ! grep -qF "install -Dm644 $APP_ID.metainfo.xml -t /app/share/metainfo/" "$manifest"; then
    echo "manifest build-commands do not install $APP_ID.metainfo.xml" >&2
    return 1
  fi
  if ! grep -qF "install -Dm644 $APP_ID.png /app/share/icons/hicolor/128x128/apps/$APP_ID.png" "$manifest"; then
    echo "manifest build-commands do not install $APP_ID.png under 128x128/apps" >&2
    return 1
  fi
  for asset_ref in '$APP_ID.desktop' '$APP_ID.metainfo.xml' '$APP_ID.png'; do
    if ! grep -qF "flatpak/$asset_ref" "$builder"; then
      echo "scripts/build-flatpak.sh does not install flatpak/$asset_ref" >&2
      return 1
    fi
  done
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

# Fresh copy of the packaging inputs to tamper with.
stage() {
  rm -rf "$work/pkg"
  mkdir -p "$work/pkg/flatpak" "$work/pkg/scripts"
  cp -a "$repo/flatpak/." "$work/pkg/flatpak/"
  cp "$repo/scripts/build-flatpak.sh" "$work/pkg/scripts/build-flatpak.sh"
}

# The real checkout must pass as-is.
check_packaging "$repo"

# Tamper 1: the metainfo <id> renamed alone must fail.
stage
rewrite "<id>$APP_ID</id>" "<id>io.github.crhy.RenamedScum</id>" \
  "$repo/flatpak/$APP_ID.metainfo.xml" "$work/pkg/flatpak/$APP_ID.metainfo.xml"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: renamed metainfo <id> not detected" >&2
  exit 1
fi

# Tamper 2: the manifest app-id renamed alone must fail.
stage
rewrite "app-id: $APP_ID" "app-id: com.example.RenamedScum" \
  "$repo/flatpak/$APP_ID.yml" "$work/pkg/flatpak/$APP_ID.yml"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: renamed manifest app-id not detected" >&2
  exit 1
fi

# Tamper 3: the .desktop Icon= renamed alone must fail.
stage
rewrite "Icon=$APP_ID" "Icon=io.github.crhy.RenamedScum" \
  "$repo/flatpak/$APP_ID.desktop" "$work/pkg/flatpak/$APP_ID.desktop"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: renamed desktop Icon= not detected" >&2
  exit 1
fi

# Tamper 4: a stale metainfo <launchable> (old app-id) must fail.
stage
rewrite "$APP_ID.desktop</launchable>" "io.github.crhy.RenamedScum.desktop</launchable>" \
  "$repo/flatpak/$APP_ID.metainfo.xml" "$work/pkg/flatpak/$APP_ID.metainfo.xml"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: stale metainfo <launchable> not detected" >&2
  exit 1
fi

# Tamper 5: the APP_ID renamed in scripts/build-flatpak.sh must fail.
stage
rewrite "APP_ID=$APP_ID" "APP_ID=io.github.crhy.RenamedScum" \
  "$repo/scripts/build-flatpak.sh" "$work/pkg/scripts/build-flatpak.sh"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: renamed scripts/build-flatpak.sh APP_ID not detected" >&2
  exit 1
fi

# Tamper 6: the icon stem going away must fail.
stage
rm "$work/pkg/flatpak/$APP_ID.png"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: dropped flatpak/$APP_ID.png not detected" >&2
  exit 1
fi

# Tamper 7: the manifest dropping the metainfo install must fail.
stage
rewrite "install -Dm644 $APP_ID.metainfo.xml -t /app/share/metainfo/" "" \
  "$repo/flatpak/$APP_ID.yml" "$work/pkg/flatpak/$APP_ID.yml"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: manifest dropping the $APP_ID.metainfo.xml install not detected" >&2
  exit 1
fi

# Tamper 8: Exec= renamed to the dotted app-id must fail (the bundle installs
# the ScumWithFriends binary, not io.github.crhy.ScumWithFriends).
stage
rewrite "Exec=$BINARY" "Exec=$APP_ID" \
  "$repo/flatpak/$APP_ID.desktop" "$work/pkg/flatpak/$APP_ID.desktop"
if check_packaging "$work/pkg" 2>/dev/null; then
  echo "FAIL: desktop Exec= set to the dotted app-id not detected" >&2
  exit 1
fi

echo "PASS: flatpak packaging inputs agree and all eight tampers are detected"
