#!/bin/zsh
# Universal (Intel + Apple silicon) Release build → .app → DMG.
#
# In-house / unsigned:   ./scripts/release.sh
# Public (Developer ID): DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#                        NOTARY_PROFILE=notary ./scripts/release.sh
#   (create the profile once: xcrun notarytool store-credentials notary --apple-id … --team-id …)
#
# VERSION (e.g. 0.1.0) and BUILD (e.g. 42) stamp the app; CI takes them from the tag and the run number.
# Without them: the version in project.yml and build 1.
set -euo pipefail
cd "${0:A:h}/.."
xcodegen generate --quiet

VERSION=${VERSION:-$(grep -m1 'MARKETING_VERSION' project.yml | sed -E 's/.*"(.*)".*/\1/')}
BUILD=${BUILD:-1}
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "✗ VERSION must look like 1.2.3, got '$VERSION'"; exit 1; }
[[ "$BUILD" =~ '^[0-9]+$' ]] || { echo "✗ BUILD must be a number, got '$BUILD'"; exit 1; }
ARCHIVE=build/ntfs-for-mac.xcarchive
DIST=dist
APP="$DIST/NTFS for Mac.app"
DMG="$DIST/NTFS-for-Mac-$VERSION.dmg"
rm -rf "$ARCHIVE" "$DIST" && mkdir -p "$DIST"

SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual)
[[ -n "${DEVELOPER_ID:-}" ]] && SIGN_ARGS=(CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS=--timestamp)

echo "▸ Archiving $VERSION ($BUILD), x86_64 + arm64…"
xcodebuild -project ntfs-for-mac.xcodeproj -scheme ntfs-for-mac -configuration Release \
  -destination "generic/platform=macOS" -archivePath "$ARCHIVE" archive -quiet "${SIGN_ARGS[@]}" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD"
cp -R "$ARCHIVE/Products/Applications/NTFS for Mac.app" "$APP"
lipo -info "$APP/Contents/MacOS/NTFS for Mac"
STAMPED=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
STAMPED_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
[[ "$STAMPED" == "$VERSION" && "$STAMPED_BUILD" == "$BUILD" ]] || { echo "✗ app says $STAMPED ($STAMPED_BUILD), expected $VERSION ($BUILD)"; exit 1; }
echo "  app version $STAMPED ($STAMPED_BUILD)"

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
  echo "⚠︎ Ad-hoc signed: first launch needs System Settings → Privacy & Security → Open Anyway (see docs/release-install.md)."
fi

# Name the file without its folder, so `shasum -c` works next to the downloaded DMG.
(cd "$DIST" && shasum -a 256 "${DMG:t}") | tee "$DMG.sha256"
echo "✅ $DMG"
