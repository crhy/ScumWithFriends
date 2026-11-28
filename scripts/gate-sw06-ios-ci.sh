#!/bin/sh
# Task sw06 gate: iOS (and Android) builds in GitHub Actions + start-screen fixes.
set -e
cd "$(dirname "$0")/.."
/home/rhy/flutter/bin/flutter analyze --no-fatal-infos
/home/rhy/flutter/bin/flutter test
grep -q NSCameraUsageDescription ios/Runner/Info.plist
grep -q "no-codesign" .github/workflows/ci.yml
grep -q "macos" .github/workflows/ci.yml
python3 -c 'import yaml; yaml.safe_load(open(".github/workflows/ci.yml"))'
/home/rhy/flutter/bin/flutter build apk --debug
echo "sw06 gate: PASS"
