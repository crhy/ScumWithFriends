#!/bin/sh
# Task sw03 gate: video at the table.
set -e
cd "$(dirname "$0")/.."
/home/rhy/flutter/bin/flutter analyze --no-fatal-infos
/home/rhy/flutter/bin/flutter test
grep -q "'video'" lib/online/peer_mesh.dart
grep -rqi "volume" lib/online
! grep -q "'video': false" lib/online/peer_mesh.dart
echo "sw03 gate: PASS"
