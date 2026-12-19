#!/bin/bash
# Publish a built release to the public Vercel Blob store the landing page downloads from.
#
#   ./release-blob.sh <version> [--env-file <path>]
#
# Run after ./release.sh <version>. Everything lives under the app/ prefix of the store. Uploads, in this order:
#   1. app/releases/AgentSweeper-<version>.dmg      (pinned, never replaced: a re-run with the same build skips it)
#   2. app/releases/SHA256SUMS-<version>.txt        (the dmg line only)
#   3. app/AgentSweeper.dmg                         (latest, overwritten, 5 min cache)
#   4. app/appcast.xml                              (Sparkle: the pinned dmg + its EdDSA signature; the file
#                                                    itself is signed too: the app sets SURequireSignedFeed)
#   5. app/latest.json                              (LAST: the landing page reads it)
# then downloads each public URL back and checks it. Refuses to replace a pinned build with a different
# one, to point latest.json at an older version than it already names, and to replace a live
# appcast.xml whose signature does not verify with this Mac's key (someone else wrote it, or the key
# changed: either way every installed copy would refuse the new one, so stop and find out).
#
# Needs BLOB_READ_WRITE_TOKEN for the store (from the environment, or from an env file such as the
# site's .env.local written by `vercel env pull`). The token is never stored in this repo.
# Signs the dmg and appcast.xml with the Sparkle EdDSA key in this Mac's login Keychain (account agent-sweeper,
# made by Sparkle's generate_keys); without that key the updates would be refused by every copy.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:?usage: ./release-blob.sh <version> [--env-file <path>]}"
shift
ENV_FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --env-file) ENV_FILE="${2:?--env-file needs a path}"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must be x.y.z" >&2; exit 2; }
BASE="https://q5kljwp8sd6p0oml.public.blob.vercel-storage.com"   # store agent-sweeper-releases
DMG="build/release/AgentSweeper-$VERSION.dmg"
[ -f "$DMG" ] || { echo "missing $DMG: run ./release.sh $VERSION first" >&2; exit 1; }

TOKEN="${BLOB_READ_WRITE_TOKEN:-}"
if [ -z "$TOKEN" ] && [ -n "$ENV_FILE" ]; then
  TOKEN="$(grep -E '^BLOB_READ_WRITE_TOKEN=' "$ENV_FILE" | head -1 | cut -d= -f2- | tr -d '"' || true)"
fi
[ -n "$TOKEN" ] || { echo "set BLOB_READ_WRITE_TOKEN or pass --env-file" >&2; exit 1; }

MNT="" WORK=""
cleanup() {   # also runs when a check fails half way: never leave the dmg mounted
  if [ -n "$MNT" ]; then
    hdiutil detach "$MNT" >/dev/null 2>&1 || hdiutil detach -force "$MNT" >/dev/null 2>&1 || true
    rmdir "$MNT" 2>/dev/null || true
  fi
  if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
  if [ -n "${WORK_CHECK:-}" ]; then rm -f "$WORK_CHECK"; fi
  if [ -n "${WORK_CAST_DIR:-}" ]; then rm -rf "$WORK_CAST_DIR"; fi
}
trap cleanup EXIT

echo "▸ Checking $DMG"
MNT="$(mktemp -d)"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$MNT" "$DMG" >/dev/null
APP="$MNT/Agent Sweeper.app"
APP_VERSION="$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)"
APP_BUILD="$(defaults read "$APP/Contents/Info" CFBundleVersion)"
APP_EDKEY="$(defaults read "$APP/Contents/Info" SUPublicEDKey 2>/dev/null || true)"
SPCTL="$(spctl -a -vv -t exec "$APP" 2>&1 || true)"
hdiutil detach "$MNT" >/dev/null
rmdir "$MNT" 2>/dev/null || true
MNT=""
[ "$APP_VERSION" = "$VERSION" ] || { echo "app inside the dmg is $APP_VERSION, not $VERSION" >&2; exit 1; }
grep -q "source=Notarized Developer ID" <<<"$SPCTL" || { echo "app is not notarized:"; echo "$SPCTL"; exit 1; } >&2

SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
SIZE="$(stat -f%z "$DMG")"
NOTES="docs/release-notes/$VERSION.md"
[ -f "$NOTES" ] || { echo "missing $NOTES (shown in the update window)" >&2; exit 1; }

echo "▸ Signing for Sparkle"
SPARKLE_BIN="$(ls -d build/spm/artifacts/*/Sparkle/bin 2>/dev/null | head -1 || true)"
if [ -z "$SPARKLE_BIN" ]; then
  xcodebuild -resolvePackageDependencies -project AgentSweeper.xcodeproj -scheme AgentSweeper \
    -clonedSourcePackagesDirPath build/spm -quiet
  SPARKLE_BIN="$(ls -d build/spm/artifacts/*/Sparkle/bin | head -1)"
fi
[ -n "$APP_EDKEY" ] || { echo "the app in the dmg has no SUPublicEDKey" >&2; exit 1; }
# Only the two signing steps (this DMG, then appcast.xml) read the private key, so macOS asks for the
# Keychain password twice per release. Every check uses the public key the app itself trusts
# (tools/ed_verify.swift), which also proves the Keychain key is the one installed copies accept.
ed_verify() { swift tools/ed_verify.swift "$APP_EDKEY" "$@" >/dev/null; }
ED_SIG="$("$SPARKLE_BIN/sign_update" --account agent-sweeper "$DMG")"
SIG_ONLY="$(sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p' <<<"$ED_SIG")"
ed_verify "$DMG" "$SIG_ONLY" \
  || { echo "the DMG signature does not verify with the key the app trusts ($APP_EDKEY): wrong Keychain key?" >&2; exit 1; }
echo "  $ED_SIG"

echo "▸ Checking the store"
WORK_CHECK="$(mktemp)"
# latest.json must never go back to an older version (the app and the site would stop offering the newer one).
CODE="$(curl -sS -o "$WORK_CHECK" -w '%{http_code}' "$BASE/app/latest.json?check=$(date +%s)" || echo 000)"
LIVE=""
case "$CODE" in
  200)
    LIVE="$(sed -nE 's/.*"version" *: *"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' "$WORK_CHECK")"
    [ -n "$LIVE" ] || { echo "the live latest.json has no x.y.z version: check it before publishing" >&2; exit 1; } ;;
  404) ;;
  *) echo "could not read the live latest.json (HTTP $CODE): refusing to publish without the rollback check" >&2; exit 1 ;;
esac
if [ -z "$LIVE" ]; then
  echo "  no latest.json yet (first release)"
elif [ "$LIVE" != "$VERSION" ] && \
     [ "$(printf '%s\n%s\n' "$LIVE" "$VERSION" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$LIVE" ]; then
  echo "latest.json names $LIVE, newer than $VERSION: refusing to roll it back" >&2; exit 1
else
  echo "  latest.json: $LIVE -> $VERSION"
fi
# The live appcast.xml (if any) must verify with the key we sign with: every installed copy checks
# the feed against the key it was built with (SURequireSignedFeed), so a mismatch means the copies out
# there would refuse what we are about to publish, or that the store was written by someone else.
# Saved under its own name (appcast.xml), as Sparkle's tools expect a feed to be named.
WORK_CAST_DIR="$(mktemp -d)"
WORK_CAST="$WORK_CAST_DIR/appcast.xml"
CODE="$(curl -sS -o "$WORK_CAST" -w '%{http_code}' "$BASE/app/appcast.xml?check=$(date +%s)" || echo 000)"
case "$CODE" in
  200)
    if ! VERIFY_OUT="$(swift tools/ed_verify.swift "$APP_EDKEY" "$WORK_CAST" 2>&1)"; then
      echo "the live appcast.xml does not verify with the key the app trusts ($APP_EDKEY)." >&2
      echo "  ed_verify: $VERIFY_OUT" >&2
      echo "  Either it was written by someone else or the key changed; installed copies would refuse" >&2
      echo "  the new feed. Inspect $BASE/app/appcast.xml before replacing it." >&2
      exit 1
    fi
    LIVE_CAST="$(sed -nE 's/.*<sparkle:shortVersionString>([0-9]+\.[0-9]+\.[0-9]+)<.*/\1/p' "$WORK_CAST" | head -1)"
    echo "  live appcast.xml: signature OK (${LIVE_CAST:-no version})"
    if [ -n "$LIVE_CAST" ] && [ "$LIVE_CAST" != "$VERSION" ] && \
       [ "$(printf '%s\n%s\n' "$LIVE_CAST" "$VERSION" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$LIVE_CAST" ]; then
      echo "appcast.xml offers $LIVE_CAST, newer than $VERSION: refusing to roll it back" >&2; exit 1
    fi ;;
  404) echo "  no appcast.xml yet (first Sparkle release)" ;;
  *) echo "could not read the live appcast.xml (HTTP $CODE): refusing to publish without the signature check" >&2; exit 1 ;;
esac
# A released version is never replaced: the same build may be re-sent (skipped), a different one may not.
PINNED="$BASE/app/releases/AgentSweeper-$VERSION.dmg"
UPLOAD_PINNED=1
if curl -fsI "$PINNED" >/dev/null 2>&1; then
  OLD="$(curl -fsS "$PINNED" | shasum -a 256 | cut -d' ' -f1)"
  [ "$OLD" = "$SHA" ] || { echo "$PINNED already holds another build ($OLD): bump the version instead" >&2; exit 1; }
  echo "  pinned dmg already uploaded with the same hash: skipping it"
  UPLOAD_PINNED=0
fi

WORK="$(mktemp -d)"
echo "$SHA  AgentSweeper-$VERSION.dmg" > "$WORK/SHA256SUMS-$VERSION.txt"
python3 -I tools/appcast.py --version "$VERSION" --build "$APP_BUILD" \
  --url "$BASE/app/releases/AgentSweeper-$VERSION.dmg" --signature "$ED_SIG" --notes "$NOTES" > "$WORK/appcast.xml"
xmllint --noout "$WORK/appcast.xml"
# Sparkle 2.9+ signed feed: sign_update embeds the signature in the file (a trailing
# <!-- sparkle-signatures: … --> comment). Any change after this needs a new signature.
"$SPARKLE_BIN/sign_update" --account agent-sweeper "$WORK/appcast.xml" >/dev/null
grep -q "sparkle-signatures:" "$WORK/appcast.xml" || { echo "appcast.xml was not signed" >&2; exit 1; }
ed_verify "$WORK/appcast.xml" || { echo "the appcast.xml signature does not verify" >&2; exit 1; }
xmllint --noout "$WORK/appcast.xml"
echo "  appcast.xml signed"
printf '{"version":"%s","url":"%s","sha256":"%s","sha256Url":"%s","size":%s}\n' \
  "$VERSION" "$BASE/app/releases/AgentSweeper-$VERSION.dmg" "$SHA" "$BASE/app/releases/SHA256SUMS-$VERSION.txt" "$SIZE" \
  > "$WORK/latest.json"

put() {   # put <file> <pathname> [extra vercel blob put options]
  local file="$1" path="$2"; shift 2
  local out
  out="$(env -u VERCEL_OIDC_TOKEN -u BLOB_STORE_ID BLOB_READ_WRITE_TOKEN="$TOKEN" \
    vercel blob put "$file" --access public --pathname "$path" "$@" 2>&1)" || { echo "$out" >&2; exit 1; }
  grep -q "$BASE/$path" <<<"$out" || { echo "upload of $path went elsewhere:" >&2; echo "$out" >&2; exit 1; }
  echo "  $BASE/$path"
}

echo "▸ Uploading $VERSION"
if [ "$UPLOAD_PINNED" = 1 ]; then
  put "$DMG" "app/releases/AgentSweeper-$VERSION.dmg"
fi
# The feed and latest.json only go up once the pinned dmg they point to serves the right bytes.
GOT="$(curl -fsS "$BASE/app/releases/AgentSweeper-$VERSION.dmg?check=$(date +%s)" | shasum -a 256 | cut -d' ' -f1)"
[ "$GOT" = "$SHA" ] || { echo "pinned dmg hash mismatch ($GOT): not publishing appcast.xml or latest.json" >&2; exit 1; }
echo "  pinned dmg: hash OK ($SIZE bytes)"
put "$WORK/SHA256SUMS-$VERSION.txt" "app/releases/SHA256SUMS-$VERSION.txt" --allow-overwrite true --cache-control-max-age 300
put "$DMG" "app/AgentSweeper.dmg" --allow-overwrite true --cache-control-max-age 300
put "$WORK/appcast.xml" "app/appcast.xml" --allow-overwrite true --cache-control-max-age 60 --content-type application/xml
put "$WORK/latest.json" "app/latest.json" --allow-overwrite true --cache-control-max-age 60 --content-type application/json

echo "▸ Verifying public URLs"
for f in "app/releases/SHA256SUMS-$VERSION.txt" "app/appcast.xml" "app/latest.json"; do
  if diff -q <(curl -fsS "$BASE/$f?check=$(date +%s)") "$WORK/$(basename "$f")" >/dev/null; then
    echo "  $f: OK"
  else
    echo "  $f: CDN still serves an older copy (cache up to a few minutes)"
  fi
done
cat "$WORK/latest.json"
echo "✓ Done. AgentSweeper.dmg (latest) may serve the previous build for up to 5 minutes."
