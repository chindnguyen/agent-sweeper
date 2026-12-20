#!/bin/bash
# Print the Homebrew cask for a published release on stdout.
#
#   tools/cask.sh <version> > build/agent-sweeper.rb
#
# Run after ./release.sh <version> --publish. Reads SHA256SUMS.txt from the GitHub release v<version>
# (read-only) and points the cask at that release's AgentSweeper-<version>.dmg.
# Exits 1 if the checksum line for the dmg is not found.
set -euo pipefail

VERSION="${1:?usage: tools/cask.sh <version>}"
REPO="${AGENT_SWEEPER_REPO:-chindnguyen/agent-sweeper}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must be x.y.z" >&2; exit 2; }
DMG="AgentSweeper-$VERSION.dmg"

SUMS="$(curl -fsSL "https://github.com/$REPO/releases/download/v$VERSION/SHA256SUMS.txt")" \
  || { echo "cask.sh: cannot download SHA256SUMS.txt of v$VERSION" >&2; exit 1; }
SHA="$(printf '%s\n' "$SUMS" | awk -v f="$DMG" '{n=$2; sub(/^\*/,"",n)} n==f {print $1; exit}')"
if ! printf '%s' "$SHA" | grep -Eq '^[0-9a-f]{64}$'; then
  echo "cask.sh: no sha256 line for $DMG in SHA256SUMS.txt of v$VERSION" >&2
  exit 1
fi

cat <<CASK
cask "agent-sweeper" do
  version "$VERSION"
  sha256 "$SHA"

  url "https://github.com/$REPO/releases/download/v#{version}/AgentSweeper-#{version}.dmg"
  name "Agent Sweeper"
  desc "Finds and safely cleans what AI coding agents leave behind"
  homepage "https://sweeper.chind.app/"

  auto_updates true
  depends_on macos: :ventura

  app "Agent Sweeper.app"

  zap trash: [
    "~/Library/Application Support/app.chind.AgentSweeper",
    "~/Library/Caches/app.chind.AgentSweeper",
    "~/Library/HTTPStorages/app.chind.AgentSweeper",
    "~/Library/Preferences/app.chind.AgentSweeper.plist",
  ]
end
CASK
