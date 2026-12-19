#!/bin/bash
# Print the Homebrew cask for a published release on stdout.
#
#   tools/cask.sh <version> > build/agent-sweeper.rb
#
# Run after ./release-blob.sh <version>. Reads the pinned SHA256SUMS-<version>.txt from the public
# blob store (read-only) and points the cask at the pinned app/releases/AgentSweeper-<version>.dmg,
# which is never overwritten. Exits 1 if the checksum line for the dmg is not found.
set -euo pipefail

VERSION="${1:?usage: tools/cask.sh <version>}"
BASE="https://q5kljwp8sd6p0oml.public.blob.vercel-storage.com/app/releases"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must be x.y.z" >&2; exit 2; }
DMG="AgentSweeper-$VERSION.dmg"

SUMS="$(curl -fsSL "$BASE/SHA256SUMS-$VERSION.txt")" || { echo "cask.sh: cannot download SHA256SUMS-$VERSION.txt" >&2; exit 1; }
SHA="$(printf '%s\n' "$SUMS" | awk -v f="$DMG" '{n=$2; sub(/^\*/,"",n)} n==f {print $1; exit}')"
if ! printf '%s' "$SHA" | grep -Eq '^[0-9a-f]{64}$'; then
  echo "cask.sh: no sha256 line for $DMG in SHA256SUMS-$VERSION.txt" >&2
  exit 1
fi

cat <<CASK
cask "agent-sweeper" do
  version "$VERSION"
  sha256 "$SHA"

  url "$BASE/AgentSweeper-#{version}.dmg",
      verified: "q5kljwp8sd6p0oml.public.blob.vercel-storage.com/"
  name "Agent Sweeper"
  desc "Finds and safely cleans what AI coding agents leave behind"
  homepage "https://sweeper.chind.app/"

  auto_updates true
  depends_on macos: ">= :ventura"

  app "Agent Sweeper.app"

  zap trash: [
    "~/Library/Application Support/app.chind.AgentSweeper",
    "~/Library/Preferences/app.chind.AgentSweeper.plist",
    "~/Library/Caches/app.chind.AgentSweeper",
    "~/Library/HTTPStorages/app.chind.AgentSweeper",
  ]
end
CASK
