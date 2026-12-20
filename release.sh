#!/bin/bash
# Build, sign with Developer ID, notarize, staple and package Agent Sweeper. See docs/RELEASING.md.
#
#   ./release.sh 1.0.1            build + notarize, packages land in build/release (nothing is published)
#   ./release.sh 1.0.1 --publish  same, then publish GitHub release v1.0.1: the DMG, the zip,
#                                 SHA256SUMS.txt and the signed Sparkle feed appcast.xml
#
# --publish is the only way a version reaches users (the site, in-app updates and Homebrew all read
# the latest GitHub release). It refuses to start unless, before anything is built:
#   • it runs in an interactive terminal (the maintainer types the version to confirm at the end);
#   • HEAD is origin/main, with no uncommitted changes, and CI passed on that commit;
#   • v<version> is newer than the latest release and no tag, release or draft has that name;
#   • CHANGELOG.md has "## [<version>] - YYYY-MM-DD" and docs/release-notes/<version>.md exists.
# The release is created as a draft, its assets downloaded back and compared byte for byte, and only
# then made public and marked latest.
#
# Signing and notarization go through the Apple account signed in to Xcode
# (Xcode > Settings > Accounts). The team id comes from Config/Local.xcconfig (git-ignored) or
# AGENT_SWEEPER_TEAM. No team id, passwords or API keys are stored here. The Sparkle signatures use
# the EdDSA key in the login Keychain (account agent-sweeper): macOS asks for its password twice.
set -euo pipefail
cd "$(dirname "$0")"

usage() { echo "usage: ./release.sh <x.y.z> [--publish]" >&2; exit 2; }
die() { echo "✗ $*" >&2; exit 1; }
VERSION="${1:-}"
PUBLISH="${2:-}"
[ $# -le 2 ] || usage
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
case "$PUBLISH" in ""|--publish) ;; *) usage ;; esac
REPO="chindnguyen/agent-sweeper"
TAG="v$VERSION"
NOTES_FILE="docs/release-notes/$VERSION.md"

# "a is newer than b" for x.y.z
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$1" ]; }

if [ "$PUBLISH" = "--publish" ]; then
  echo "▸ Checking that $TAG can be published"
  [ -t 0 ] && [ -t 1 ] || die "--publish only runs in an interactive terminal: the maintainer confirms by typing the version"
  gh auth status >/dev/null 2>&1 || die "gh is not signed in"
  case "$(git remote get-url origin)" in
    *github.com[:/]"$REPO"|*github.com[:/]"$REPO".git) ;;
    *) die "origin is $(git remote get-url origin), not $REPO" ;;
  esac
  [ "$(git branch --show-current)" = "main" ] || die "releases are made from main"
  [ -z "$(git status --porcelain --untracked-files=no)" ] || die "uncommitted changes: commit or stash them"
  git fetch -q origin main --tags
  HEAD_SHA="$(git rev-parse HEAD)"
  [ "$HEAD_SHA" = "$(git rev-parse origin/main)" ] || die "HEAD is not origin/main: push or pull first"
  ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "tag $TAG already exists"
  ! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 || die "a release or draft named $TAG already exists"
  LATEST="$(gh api "repos/$REPO/releases/latest" --jq .tag_name 2>/dev/null || true)"
  LATEST="${LATEST#v}"
  if [ -n "$LATEST" ]; then
    newer "$VERSION" "$LATEST" || die "$VERSION is not newer than the latest release $LATEST"
  fi
  grep -Eq "^## \[$VERSION\] - [0-9]{4}-[0-9]{2}-[0-9]{2}\$" CHANGELOG.md \
    || die "CHANGELOG.md has no '## [$VERSION] - YYYY-MM-DD' section"
  [ -f "$NOTES_FILE" ] || die "missing $NOTES_FILE (English, a '---' line, then Vietnamese)"
  grep -Eq '^-{3,}[[:space:]]*$' "$NOTES_FILE" || die "$NOTES_FILE needs English, a '---' line, then Vietnamese"
  CI="$(gh run list --repo "$REPO" --workflow ci.yml --commit "$HEAD_SHA" --json status,conclusion \
        --jq '.[0] | "\(.status) \(.conclusion)"' 2>/dev/null || true)"
  [ "$CI" = "completed success" ] || die "CI on $(git rev-parse --short HEAD) is '${CI:-not run}': wait for a green run"
  echo "  OK: ${LATEST:-no release yet} -> $VERSION from $(git rev-parse --short HEAD), CI green"
fi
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
  DMG="$OUT/$SLUG-$VERSION.dmg"
  DMG_URL="https://github.com/$REPO/releases/download/$TAG/$SLUG-$VERSION.dmg"

  echo "▸ Signing for Sparkle"
  SPARKLE_BIN="$(ls -d build/spm/artifacts/*/Sparkle/bin 2>/dev/null | head -1 || true)"
  if [ -z "$SPARKLE_BIN" ]; then
    xcodebuild -resolvePackageDependencies -project "$PROJECT.xcodeproj" -scheme "$PROJECT" \
      -clonedSourcePackagesDirPath build/spm -quiet
    SPARKLE_BIN="$(ls -d build/spm/artifacts/*/Sparkle/bin | head -1)"
  fi
  # Only the two signing steps read the private key; every check uses the public key the app trusts.
  ed_verify() { swift tools/ed_verify.swift "$GOT_KEY" "$@" >/dev/null; }
  ED_SIG="$("$SPARKLE_BIN/sign_update" --account agent-sweeper "$DMG")"
  ed_verify "$DMG" "$(sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p' <<<"$ED_SIG")" \
    || die "the DMG signature does not verify with the key the app trusts: wrong Keychain key?"
  APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
  python3 -I tools/appcast.py --version "$VERSION" --build "$APP_BUILD" --url "$DMG_URL" \
    --signature "$ED_SIG" --notes "$NOTES_FILE" > "$OUT/appcast.xml"
  xmllint --noout "$OUT/appcast.xml"
  # Signed feed (Sparkle 2.9+, the app sets SURequireSignedFeed): nothing may change it after this.
  "$SPARKLE_BIN/sign_update" --account agent-sweeper "$OUT/appcast.xml" >/dev/null
  ed_verify "$OUT/appcast.xml" || die "the appcast.xml signature does not verify"
  echo "  dmg and appcast.xml signed"
  # The live feed must verify with the same key, or installed copies would refuse the new one.
  LIVE="$(mktemp -d)"
  CODE="$(curl -sSL -o "$LIVE/appcast.xml" -w '%{http_code}' "https://github.com/$REPO/releases/latest/download/appcast.xml" || echo 000)"
  case "$CODE" in
    200) ed_verify "$LIVE/appcast.xml" || die "the live appcast.xml does not verify with the key the app trusts: find out why before publishing" ;;
    404) echo "  no appcast.xml on the latest release yet" ;;
    *) die "could not read the live appcast.xml (HTTP $CODE)" ;;
  esac

  awk '/^-{3,}[[:space:]]*$/{exit} {print}' "$NOTES_FILE" > build/release-notes-en.md
  echo
  echo "About to publish $NAME $VERSION to https://github.com/$REPO/releases"
  echo "  commit $(git rev-parse --short HEAD), replacing ${LATEST:-nothing} as latest."
  echo "  Once public, the site, in-app updates and Homebrew offer it to every user."
  printf "Type %s to publish, anything else to stop: " "$VERSION"
  read -r ANSWER </dev/tty
  [ "$ANSWER" = "$VERSION" ] || die "not published; the packages stay in $OUT"

  echo "▸ Creating draft $TAG"
  gh release create "$TAG" "$OUT"/* --repo "$REPO" --draft --target "$HEAD_SHA" \
    --title "$NAME $VERSION" --notes-file build/release-notes-en.md
  CHECK="$(mktemp -d)"
  gh release download "$TAG" --repo "$REPO" --dir "$CHECK"
  for f in "$OUT"/*; do
    cmp -s "$f" "$CHECK/$(basename "$f")" \
      || die "draft asset $(basename "$f") differs from the build. The draft stays private; remove it with: gh release delete $TAG --repo $REPO"
  done
  echo "  draft assets match the build"

  echo "▸ Publishing $TAG"
  gh release edit "$TAG" --repo "$REPO" --draft=false --latest >/dev/null
  for i in $(seq 1 20); do
    if curl -fsSL "https://github.com/$REPO/releases/latest/download/appcast.xml" | cmp -s - "$OUT/appcast.xml"; then
      echo "  live: https://github.com/$REPO/releases/tag/$TAG"
      break
    fi
    [ "$i" -eq 20 ] && echo "  published, but releases/latest does not serve the new appcast.xml yet: check it" >&2
    sleep 6
  done
  echo "  Next: tools/cask.sh $VERSION, then the Homebrew tap (docs/RELEASING.md)."
fi
echo "✓ Done"
