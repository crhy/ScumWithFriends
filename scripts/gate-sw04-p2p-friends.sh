#!/bin/sh
# Task sw04 gate: fully peer-to-peer - Nostr signaling, identity + friends.
set -e
cd "$(dirname "$0")/.."
/home/rhy/flutter/bin/flutter analyze --no-fatal-infos
/home/rhy/flutter/bin/flutter test
test -s lib/online/friends.dart
! grep -rq "signal.example.com" lib
echo "sw04 gate: PASS"
