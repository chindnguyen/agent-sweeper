#!/bin/bash
# Build, sign with Developer ID, notarize, staple and package Agent Sweeper.
#
#   ./release.sh 1.0.0            build + notarize, packages land in build/release
#   ./release.sh 1.0.0 --publish  same, then create GitHub release v1.0.0 with the packages
#                                 (notes from docs/release-notes/<version>.md when that file exists)
#
# Signing and notarization go through the Apple account signed in to Xcode
# (Xcode > Settings > Accounts). The team id comes from Config/Local.xcconfig (git-ignored) or
# AGENT_SWEEPER_TEAM. No team id, passwords or API keys are stored here.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:?usage: ./release.sh <version> [--publish]}"
PUBLISH="${2:-}"
TEAM="${AGENT_SWEEPER_TEAM:-$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*//p' Config/Local.xcconfig 2>/dev/null | tr -d '[:space:]')}"
[ -n "$TEAM" ] || { echo "No Apple team: put DEVELOPMENT_TEAM = <id> in Config/Local.xcconfig or set AGENT_SWEEPER_TEAM" >&2; exit 1; }
NAME="Agent Sweeper"    # app bundle and executable name
SLUG="AgentSweeper"     # file names: AgentSweeper-<version>.dmg/.zip
PROJECT="AgentSweeper"  # Xcode project and scheme
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
OUT="build/release"
ARCHIVE="build/$SLUG.xcarchive"
NOTARY_LOG="build/notary.log"

rm -rf build/export build/notarized "$OUT" "$ARCHIVE"
mkdir -p "$OUT"

echo "▸ Generating Xcode project"
xcodegen generate --quiet

echo "▸ Archiving $VERSION ($BUILD_NUMBER), universal"
xcodebuild archive -project "$PROJECT.xcodeproj" -scheme "$PROJECT" -configuration Release \
  -archivePath "$ARCHIVE" -destination "generic/platform=macOS" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  -allowProvisioningUpdates -quiet

cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>destination</key><string>upload</string>
</dict></plist>
PLIST

echo "▸ Signing with Developer ID and submitting for notarization"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/export -allowProvisioningUpdates

echo "▸ Waiting for Apple to notarize (usually 1–10 minutes)"
for i in $(seq 1 60); do
  if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath build/notarized >"$NOTARY_LOG" 2>&1; then
    break
  fi
  if [ "$i" -eq 60 ]; then echo "Notarization did not finish in 30 minutes:"; cat "$NOTARY_LOG"; exit 1; fi
  sleep 30
done

APP="build/notarized/$NAME.app"
echo "▸ Verifying"
codesign --verify --deep --strict "$APP"
spctl --assess --type execute -v "$APP"
xcrun stapler validate "$APP"
lipo -info "$APP/Contents/MacOS/$NAME"
# Every installed copy only accepts updates signed with the key it was built with: the release must
# carry the project's key, never a throwaway one from a command line override.
WANT_KEY="$(sed -nE 's/^ *SPARKLE_PUBLIC_ED_KEY: *([A-Za-z0-9+\/=]+) *$/\1/p' project.yml)"
GOT_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")"
[ -n "$WANT_KEY" ] && [ "$GOT_KEY" = "$WANT_KEY" ] \
  || { echo "the app trusts Sparkle key '$GOT_KEY', project.yml says '$WANT_KEY': not packaging" >&2; exit 1; }
echo "  Sparkle key: $GOT_KEY"

echo "▸ Packaging"
ditto -c -k --keepParent "$APP" "$OUT/$SLUG-$VERSION.zip"
STAGE="build/dmg"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$OUT/$SLUG-$VERSION.dmg"
(cd "$OUT" && shasum -a 256 *.zip *.dmg > SHA256SUMS.txt)
ls -lh "$OUT"

if [ "$PUBLISH" = "--publish" ]; then
  echo "▸ Publishing GitHub release v$VERSION"
  # Tag the commit that was built (it must be pushed), not whatever the default branch points at.
  TARGET="$(git rev-parse HEAD)"
  NOTES_FILE="docs/release-notes/$VERSION.md"
  if [ -f "$NOTES_FILE" ]; then
    # The notes file is English, a "---" line, then Vietnamese (for the site); GitHub gets the English part.
    awk '/^-{3,}[[:space:]]*$/{exit} {print}' "$NOTES_FILE" > build/release-notes-en.md
    gh release create "v$VERSION" "$OUT"/* --target "$TARGET" --title "$NAME $VERSION" --notes-file build/release-notes-en.md
  else
    gh release create "v$VERSION" "$OUT"/* --target "$TARGET" --title "$NAME $VERSION" \
      --notes "Signed with Developer ID and notarized by Apple. Download the .dmg, open it and drag $NAME to Applications. Requires macOS 13 or later (Apple Silicon and Intel)."
  fi
fi
echo "✓ Done"
