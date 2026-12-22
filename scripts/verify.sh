#!/bin/zsh
# Full verification: format → package build (warnings = errors) → host tests → xcodegen → app build+tests.
# Simulator safety (see AGENTS.md): shuts every simulator down before and after the hosted test run.
# Usage: scripts/verify.sh [--no-sim]   (--no-sim skips the simulator test run, build still runs)
set -euo pipefail
cd "$(dirname "$0")/.."
SIM='platform=iOS Simulator,name=iPhone 17'

echo "== voices"
scripts/fetch_voices.sh

echo "== strings"
python3 scripts/strings.py

echo "== swift format lint"
swift format lint --strict -r App Packages/ReaderCore/Sources Packages/ReaderCore/Tests || echo "(format issues — fix or run: swift format -i -r …)"

echo "== package build (warnings as errors)"
swift build --package-path Packages/ReaderCore -Xswiftc -warnings-as-errors

echo "== package tests (macOS host)"
swift test --package-path Packages/ReaderCore -Xswiftc -warnings-as-errors

echo "== no UI imports in Packages/"
if grep -rnE "^import (SwiftUI|UIKit)" Packages/ReaderCore/Sources Packages/ReaderCore/Tests; then
  echo "FAIL: UI import in Packages/"; exit 1
fi

echo "== xcodegen"
xcodegen generate

if [[ "${1:-}" == "--no-sim" ]]; then
  xcodebuild -quiet -project ReaderPink.xcodeproj -scheme ReaderPink -destination "$SIM" \
    -derivedDataPath .build/DerivedData build
else
  xcrun simctl shutdown all || true
  xcodebuild -project ReaderPink.xcodeproj -scheme ReaderPink -destination "$SIM" \
    -derivedDataPath .build/DerivedData build test
  xcrun simctl shutdown all || true
fi
echo "== OK"
