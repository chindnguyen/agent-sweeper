#!/bin/bash
# Development build. Use this while working on the app; ./build.sh is only for installing the real app.
#
# Builds the Debug configuration: a separate app "Agent Sweeper Dev" with bundle id
# app.chind.AgentSweeper.dev, so it has its own UserDefaults, data folder
# (~/Library/Application Support/<bundle id>), notification permission and TCC grants, and never
# registers a Login Item. It is built into build/dev and opened from there: never copied into
# ~/Applications, so the installed Agent Sweeper is left alone.
#
# The dev build runs in dry-run mode: it scans for real but only records what it would clean
# (history entries carry "dryRun": true). Automatic cleaning is always off.
#
#   ./dev.sh                                  build + open, dry run on the real HOME
#   ./dev.sh --home <dir>                     scan a fake HOME instead (AGENT_SWEEPER_HOME)
#   ./dev.sh --home <dir> --allow-real-actions
#                                             let the Executor act for real, only inside <dir>
#   ./dev.sh --no-open                        build only
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE_ID="app.chind.AgentSweeper.dev"
NAME="Agent Sweeper Dev"
DD="build/dev"
APP="$DD/Build/Products/Debug/$NAME.app"
FAKE_HOME=""
ALLOW_REAL=0
OPEN=1

while [ $# -gt 0 ]; do
  case "$1" in
    --home) FAKE_HOME="${2:?--home needs a folder}"; shift 2 ;;
    --allow-real-actions) ALLOW_REAL=1; shift ;;
    --no-open) OPEN=0; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ -n "$FAKE_HOME" ]; then
  [ -d "$FAKE_HOME" ] || { echo "--home: $FAKE_HOME is not a folder" >&2; exit 2; }
  FAKE_HOME="$(cd "$FAKE_HOME" && pwd -P)"
  REAL_HOME="$(cd ~ && pwd -P)"
  case "$REAL_HOME/" in
    "$FAKE_HOME"/*) echo "--home must not be the real HOME or contain it" >&2; exit 2 ;;
  esac
fi
if [ "$ALLOW_REAL" = 1 ] && [ -z "$FAKE_HOME" ]; then
  echo "--allow-real-actions needs --home <fake HOME>" >&2; exit 2
fi

xcodegen generate --quiet
xcodebuild build -project AgentSweeper.xcodeproj -scheme AgentSweeper -configuration Debug \
  -derivedDataPath "$DD" -quiet -allowProvisioningUpdates
echo "Built: $APP"
[ "$OPEN" = 1 ] || exit 0

# Quit a dev instance that is already running so the new build (and environment) takes effect.
# Only the dev bundle id is ever touched.
if pgrep -xq "$NAME"; then
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do pgrep -xq "$NAME" || break; sleep 0.1; done
fi

ENV_ARGS=()
[ -n "$FAKE_HOME" ] && ENV_ARGS+=(--env "AGENT_SWEEPER_HOME=$FAKE_HOME")
[ "$ALLOW_REAL" = 1 ] && ENV_ARGS+=(--env "AGENT_SWEEPER_ALLOW_REAL_ACTIONS=1")
open ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} "$APP"
echo "Opened: $APP${FAKE_HOME:+ (HOME=$FAKE_HOME)}$([ "$ALLOW_REAL" = 1 ] && echo ', real actions inside it')"
