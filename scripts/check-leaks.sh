#!/bin/zsh
# Runs the whole core test suite under leaks(1) (no MallocStackLogging: it leaks into child processes' stderr) and fails if anything leaked.
# Ignores one known 48-byte leak inside Apple's XCTest harness (startRuntimeIssueDetection) — see own-leaks.awk.
# Complements the per-object trackForMemoryLeaks() assertions in the tests.
set -euo pipefail
cd "${0:A:h}/.."
xcodegen generate --quiet
DERIVED=build/leaks
xcodebuild -project ntfs-for-mac.xcodeproj -scheme ntfs-core -derivedDataPath $DERIVED \
  -destination "platform=macOS,arch=$(uname -m)" build-for-testing -quiet
PRODUCTS=$DERIVED/Build/Products/Debug
BUNDLE=$PRODUCTS/NTFSCoreTests.xctest
echo "Running tests under leaks(1)…"
set +e
DYLD_FRAMEWORK_PATH=$PRODUCTS \
  leaks --atExit -exclude startRuntimeIssueDetection -- "$(xcrun --find xctest)" "$BUNDLE" > build/leaks-report.txt 2>&1
STATUS=$?
set -e
SUMMARY=$(grep -E "Process [0-9]+: [0-9]+ leaks? for" build/leaks-report.txt | tail -1)
TESTS=$(grep -E "Executed [0-9]+ tests" build/leaks-report.txt | tail -1)
OURS=$(awk -f scripts/own-leaks.awk build/leaks-report.txt)
echo "$TESTS"; echo "$SUMMARY"; echo "Leaks in our code: $OURS"
# leaks(1) exits 1 when it finds leaks (including XCTest's own) — anything else means it failed to run.
if [[ $STATUS -gt 1 || -z "$SUMMARY" || "$OURS" != 0 || "$TESTS" != *"with 0 failures"* ]]; then
  echo "❌ leaks or test failures — see build/leaks-report.txt"; exit 1
fi
echo "✅ no leaks"
