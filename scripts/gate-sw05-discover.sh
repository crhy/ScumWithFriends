#!/bin/sh
# Task sw05 gate: Discover - start a game with 1-3 random strangers.
set -e
cd "$(dirname "$0")/.."
/home/rhy/flutter/bin/flutter analyze --no-fatal-infos
/home/rhy/flutter/bin/flutter test
test -s lib/online/discover.dart
echo "sw05 gate: PASS"
