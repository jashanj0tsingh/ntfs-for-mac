#!/bin/zsh
# Universal (Intel + Apple silicon) Release build → .app → DMG.
#
# In-house / unsigned:   ./scripts/release.sh
# Public (Developer ID): DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#                        NOTARY_PROFILE=notary ./scripts/release.sh
#   (create the profile once: xcrun notarytool store-credentials notary --apple-id … --team-id …)
set -euo pipefail
cd "${0:A:h}/.."
xcodegen generate --quiet

VERSION=$(grep -m1 'MARKETING_VERSION' project.yml | sed -E 's/.*"(.*)".*/\1/')
ARCHIVE=build/ntfs-for-mac.xcarchive
DIST=dist
APP="$DIST/NTFS for Mac.app"
DMG="$DIST/NTFS-for-Mac-$VERSION.dmg"
rm -rf "$ARCHIVE" "$DIST" && mkdir -p "$DIST"

SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual)
[[ -n "${DEVELOPER_ID:-}" ]] && SIGN_ARGS=(CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS=--timestamp)

echo "▸ Archiving $VERSION (x86_64 + arm64)…"
xcodebuild -project ntfs-for-mac.xcodeproj -scheme ntfs-for-mac -configuration Release \
  -destination "generic/platform=macOS" -archivePath "$ARCHIVE" archive -quiet "${SIGN_ARGS[@]}"
cp -R "$ARCHIVE/Products/Applications/NTFS for Mac.app" "$APP"
lipo -info "$APP/Contents/MacOS/NTFS for Mac"

echo "▸ Building DMG…"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/" && ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "NTFS for Mac" -srcfolder "$STAGE" -format UDZO -ov "$DMG" -quiet
rm -rf "$STAGE"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --sign "$DEVELOPER_ID" --timestamp "$DMG"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "▸ Notarising…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
  spctl --assess --type open --context context:primary-signature -v "$DMG" || true
else
  echo "⚠︎ Ad-hoc signed: fine for in-house testing (right-click → Open the first time), not for public download."
fi

shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "✅ $DMG"
