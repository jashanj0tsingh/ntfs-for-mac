#!/bin/zsh
# Fast TDD loop: build + run core tests, print only failures and a summary.
set -o pipefail
cd "${0:A:h}/.."
xcodegen generate --quiet
rm -rf build/tests.xcresult
xcodebuild -project ntfs-for-mac.xcodeproj -scheme ntfs-core -derivedDataPath build/derived \
  -destination "platform=macOS,arch=$(uname -m)" -enableCodeCoverage YES \
  -resultBundlePath build/tests.xcresult test "$@" 2>&1 \
  | grep -E "error:|warning:|failed|XCTAssert|Executed .* tests|TEST (SUCCEEDED|FAILED)" \
  | sed -E "s|$PWD/||" | grep -v appintents | sort -u | tail -15
