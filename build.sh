#!/bin/bash
# Installs the REAL app: builds Release (the production bundle id) into ~/Applications/Agent Sweeper.app.
# Do not use it while developing: use ./dev.sh, which builds the separate "Agent Sweeper Dev" app into
# build/dev and never touches the installed one. For a signed + notarized build to share, use ./release.sh.
#
# An older copy of the app (same bundle id) is moved to the Trash first, because two bundles with one
# id confuse LaunchServices and the Login Item: never deleted outright, and only when its bundle id
# is this app's.
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE_ID="app.chind.AgentSweeper"
NAME="Agent Sweeper"
DEST="$HOME/Applications"

xcodegen generate --quiet
# A build number like the releases' (date and time): with project.yml's "1", Sparkle would take any
# published release for a newer build and quietly install it over this one at the next quit.
xcodebuild build -project AgentSweeper.xcodeproj -scheme AgentSweeper -configuration Release \
  -derivedDataPath build/dd -quiet -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$(date +%Y%m%d%H%M)"
APP="build/dd/Build/Products/Release/$NAME.app"

bundle_id_of() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }

# Moves a bundle to the Trash: /usr/bin/trash on macOS 15+, Finder before that.
to_trash() {
  if [ -x /usr/bin/trash ]; then
    /usr/bin/trash -s "$1"
  else
    osascript -e 'on run argv' -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' \
      -e 'end run' "$1" >/dev/null
  fi
}

# Refuse before touching anything if a bundle at the target paths belongs to another app.
for old in "$DEST/$NAME.app"; do
  [ -e "$old" ] || continue
  id="$(bundle_id_of "$old")"
  [ "$id" = "$BUNDLE_ID" ] || { echo "$old has bundle id '$id', not $BUNDLE_ID: leaving it, not installing" >&2; exit 1; }
done

# Quit the running copy (same bundle id) so its bundle can be replaced; reopen it after.
WAS_RUNNING=0
if pgrep -xq "$NAME"; then
  WAS_RUNNING=1
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do pgrep -xq "$NAME" || break; sleep 0.1; done
fi

mkdir -p "$DEST"
for old in "$DEST/$NAME.app"; do
  [ -e "$old" ] || continue
  to_trash "$old"
  echo "Moved to Trash: $old"
done
ditto "$APP" "$DEST/$NAME.app"
echo "Installed: $DEST/$NAME.app"

for other in "/Applications/$NAME.app"; do
  [ -e "$other" ] && [ "$(bundle_id_of "$other")" = "$BUNDLE_ID" ] &&
    echo "Note: another copy is at $other. Move it to the Trash so only one bundle has this id."
done

# Launching re-points the Login Item at the new bundle (LoginItem.refreshIfMoved).
[ "$WAS_RUNNING" = 1 ] && open "$DEST/$NAME.app"
exit 0
