#!/bin/bash
# Fill a fake HOME with placeholder data for demos and screenshots of the dev build.
#
#   tools/demo-home.sh [--small] <dir>
#   ./dev.sh --home <dir>
#
# <dir> must be new or empty, and must not be (or contain) your real home folder. Everything is
# created inside <dir>: git repos with agent worktrees under <dir>/Developer, caches, npx packages,
# Playwright browsers, DerivedData, Claude Code transcripts, editor workspace storage, agent folders
# and old screenshots. Only placeholder names are used (acme, storefront, demo-app, pixel-lab…).
# Git runs with HOME=<dir> and no global or system config, and never talks to a network.
#
# Cache files are filled with zeros so the sizes look real (about 2.5 GB in all); --small writes
# tiny files instead (used by the tests).
#
# Exit codes: 0 ok, 2 bad usage or refused <dir>.
set -euo pipefail

SMALL=0
if [ "${1:-}" = "--small" ]; then
  SMALL=1
  shift
fi
if [ $# -ne 1 ] || [ -z "$1" ]; then
  echo "usage: tools/demo-home.sh [--small] <dir>" >&2
  exit 2
fi

REAL_HOME="$(cd "$HOME" && pwd -P)"
TARGET="$1"
if [ -e "$TARGET" ] && [ ! -d "$TARGET" ]; then
  echo "error: $TARGET is not a folder" >&2
  exit 2
fi
if [ -d "$TARGET" ]; then
  ROOT="$(cd "$TARGET" && pwd -P)"
else
  parent="$(dirname "$TARGET")"
  if [ ! -d "$parent" ]; then
    echo "error: $parent does not exist" >&2
    exit 2
  fi
  ROOT="$(cd "$parent" && pwd -P)/$(basename "$TARGET")"
fi
case "$ROOT" in
  /|"$REAL_HOME")
    echo "error: refusing $ROOT: use a new or empty folder, never your home folder" >&2
    exit 2 ;;
esac
case "$REAL_HOME/" in
  "$ROOT"/*)
    echo "error: refusing $ROOT: it contains your home folder" >&2
    exit 2 ;;
esac
if [ -d "$ROOT" ] && [ -n "$(ls -A "$ROOT")" ]; then
  echo "error: $ROOT is not empty" >&2
  exit 2
fi
mkdir -p "$ROOT"

# Git only ever sees the fake home, with a fixed placeholder identity.
export HOME="$ROOT"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME="Demo" GIT_AUTHOR_EMAIL="demo@example.com"
export GIT_COMMITTER_NAME="Demo" GIT_COMMITTER_EMAIL="demo@example.com"

DEV="$ROOT/Developer"

# `touch -t` stamp and git date for N days ago.
stamp() { date -v-"$1"d +%Y%m%d%H%M; }
gitdate() { echo "$(date -v-"$1"d +%s) +0000"; }
at() { export GIT_AUTHOR_DATE GIT_COMMITTER_DATE; GIT_AUTHOR_DATE="$(gitdate "$1")"; GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"; }

# A file of <mb> MB of zeros (or 1 KB with --small).
blob() {
  local path="$1" mb="$2"
  mkdir -p "$(dirname "$path")"
  if [ "$SMALL" -eq 1 ]; then
    head -c 1024 /dev/zero > "$path"
  else
    dd if=/dev/zero of="$path" bs=1048576 count="$mb" 2>/dev/null
  fi
}
# Sets the mtime of a path and everything below it to N days ago.
age() { find "$1" -exec touch -h -t "$(stamp "$2")" {} +; }

# --- Git repos and worktrees -------------------------------------------------------------------
# repo <name> <remote>: a main checkout with one commit 40 days ago, merged into origin/main.
repo() {
  local dir="$DEV/$1"
  mkdir -p "$dir"
  at 40
  git -C "$dir" init -q -b main
  printf '# %s\n' "$1" > "$dir/README.md"
  printf '.claude/\nnode_modules/\n' > "$dir/.gitignore"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "Initial commit"
  git -C "$dir" remote add origin "git@github.com:$2.git"
  git -C "$dir" update-ref refs/remotes/origin/main HEAD
}
# worktree <repo> <name> <days ago>: an agent worktree on branch claude/<name>, created then.
worktree() {
  at "$3"
  git -C "$DEV/$1" worktree add -q -b "claude/$2" "$DEV/$1/.claude/worktrees/$2" main
  age "$DEV/$1/.claude/worktrees/$2" "$3"
}
# commit_in <repo> <worktree> <days ago>: one unmerged, unpushed commit in a worktree.
commit_in() {
  local wt="$DEV/$1/.claude/worktrees/$2"
  at "$3"
  printf 'draft\n' > "$wt/NOTES.md"
  git -C "$wt" add NOTES.md
  git -C "$wt" commit -q -m "Draft notes"
  age "$wt" "$3"
}

repo storefront acme/storefront
repo demo-app acme/demo-app
repo pixel-lab acme/pixel-lab
repo acme-cdp acme/acme-cdp
repo coffee-shop acme/coffee-shop

# Merged, clean and idle: safe.
worktree storefront checkout-copy-a1b2c3 12
worktree storefront cart-drawer-4d5e6f 9
worktree demo-app budget-widget-7a8b9c 15
worktree pixel-lab listing-names-2c3d4e 21
worktree coffee-shop menu-prices-5f6a7b 18
worktree acme-cdp event-schema-8c9d0e 11
# Unfinished work: kept.
worktree storefront pricing-table-9f8e7d 6
commit_in storefront pricing-table-9f8e7d 6
worktree demo-app onboarding-flow-5c6d7e 10
printf 'changed\n' >> "$DEV/demo-app/.claude/worktrees/onboarding-flow-5c6d7e/README.md"
worktree pixel-lab color-tokens-1e2f3a 1
# Registered in git, folder gone: safe (prune).
worktree acme-cdp ingest-retry-3b4c5d 25
gone="$DEV/acme-cdp/.claude/worktrees/ingest-retry-3b4c5d"
rm -f "$gone/.git" "$gone/README.md" "$gone/.gitignore"
rmdir "$gone"

# An Xcode project folder, for DerivedData that still has a project.
mkdir -p "$DEV/demo-app/DemoBudget.xcodeproj" "$DEV/pixel-lab/PixelLab.xcodeproj"

# --- Caches & downloads ------------------------------------------------------------------------
blob "$ROOT/.npm/_cacache/content-v2/sha512/ab/cd/demo" 420
age "$ROOT/.npm" 3
npx() {
  local dir="$ROOT/.npm/_npx/$1"
  mkdir -p "$dir/node_modules/$2"
  printf '{"dependencies":{"%s":"^%s"}}\n' "$2" "$3" > "$dir/package.json"
  printf '{"name":"%s","version":"%s"}\n' "$2" "$3" > "$dir/node_modules/$2/package.json"
  blob "$dir/node_modules/$2/dist/index.js" "$4"
  age "$dir" "$5"
}
npx 3f2a1b0c9d8e7f60 @playwright/mcp 0.0.41 95 8
npx 8e7d6c5b4a392817 @modelcontextprotocol/server-filesystem 2025.8.21 38 26
npx 1a2b3c4d5e6f7081 create-demo-app 4.2.0 22 40

pw="$ROOT/Library/Caches/ms-playwright"
blob "$pw/chromium-1169/chrome-mac/Chromium.bin" 310
blob "$pw/chromium-1181/chrome-mac/Chromium.bin" 320
blob "$pw/chromium_headless_shell-1169/chrome-mac/headless_shell.bin" 180
blob "$pw/chromium_headless_shell-1181/chrome-mac/headless_shell.bin" 185
blob "$pw/webkit-2140/pw_run.bin" 140
age "$pw/chromium-1169" 60
age "$pw/chromium_headless_shell-1169" 60

blob "$ROOT/.cache/uv/archive-v0/demo/wheel.bin" 160
blob "$ROOT/Library/Caches/pip/http-v2/demo.bin" 75
blob "$ROOT/.cache/puppeteer/chrome/mac_arm-131.0.6778.204/chrome.bin" 130
blob "$ROOT/Library/Caches/Yarn/v6/npm-demo/package.bin" 90
blob "$ROOT/Library/Caches/org.swift.swiftpm/repositories/demo/pack.bin" 60
blob "$ROOT/Library/Application Support/Claude/Cache/Cache_Data/data_1" 70
blob "$ROOT/Library/Application Support/Cursor/CachedData/demo/cache.bin" 55

# --- Xcode build cache -------------------------------------------------------------------------
dd_dir() {   # dd_dir <folder> <workspace path> <mb> <days ago>
  local dir="$ROOT/Library/Developer/Xcode/DerivedData/$1"
  mkdir -p "$dir"
  cat > "$dir/info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>WorkspacePath</key>
	<string>$2</string>
</dict>
</plist>
EOF
  blob "$dir/Build/Intermediates.noindex/demo.bin" "$3"
  age "$dir" "$4"
}
dd_dir DemoStore-bqzkxlrmhwtdfa "$DEV/storefront/.claude/worktrees/promo-banner-6d7e8f/DemoStore.xcodeproj" 240 20
dd_dir PixelLab-cnhgfxuvzpqoib "$DEV/pixel-lab/PixelLab.xcodeproj" 180 45
dd_dir DemoBudget-ehdkqmzpwlvyrs "$DEV/demo-app/DemoBudget.xcodeproj" 210 2
blob "$ROOT/Library/Developer/Xcode/DerivedData/ModuleCache.noindex/demo.pcm" 115

# --- Session history ---------------------------------------------------------------------------
session() {   # session <working folder> <days ago>
  local enc dir
  enc="$(printf '%s' "$1" | tr '/.' '--')"
  dir="$ROOT/.claude/projects/$enc"
  mkdir -p "$dir"
  printf '{"type":"user","cwd":"%s","message":{"role":"user","content":"Hello"}}\n' "$1" \
    > "$dir/0b6c3f1e-2d4a-4e8b-9c7d-$(printf '%012d' "$RANDOM").jsonl"
  age "$dir" "$2"
}
session "$DEV/storefront" 1
session "$DEV/demo-app" 2
session "$DEV/pixel-lab" 4
session "$DEV/acme-cdp" 7
session "$DEV/storefront/.claude/worktrees/promo-banner-6d7e8f" 20
session "$DEV/storefront/.claude/worktrees/search-facets-0a1b2c" 33
session "$DEV/demo-app/.claude/worktrees/settings-sheet-3d4e5f" 27
session "$DEV/pixel-lab/.claude/worktrees/export-png-6a7b8c" 41
session "$DEV/funnel-app" 52

ws="$ROOT/Library/Application Support/Cursor/User/workspaceStorage/7c1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f"
mkdir -p "$ws"
printf '{"folder":"file://%s"}\n' "$DEV/flowkit" > "$ws/workspace.json"
age "$ws" 30

# --- Unused agent data -------------------------------------------------------------------------
blob "$ROOT/.codeium/windsurf/database/demo.db" 85
age "$ROOT/.codeium" 70
blob "$ROOT/.agent-browser-pixel-lab/Default/Cookies" 1
blob "$ROOT/.agent-browser-pixel-lab/Default/Cache/data_0" 65
age "$ROOT/.agent-browser-pixel-lab" 40
blob "$ROOT/.agent-browser-storefront/Default/Cache/data_0" 20
age "$ROOT/.agent-browser-storefront" 50
mkdir -p "$ROOT/.windsurf"
printf '{}\n' > "$ROOT/.windsurf/argv.json"
age "$ROOT/.windsurf" 90

# --- Your files (off by default in the app) ----------------------------------------------------
mkdir -p "$ROOT/Desktop" "$ROOT/Downloads"
shot() {   # shot <days ago> <time>
  local d
  d="$(date -v-"$1"d +%Y-%m-%d)"
  local f="$ROOT/Desktop/Screenshot $d at $2.png"
  head -c 2048 /dev/zero > "$f"
  touch -t "$(stamp "$1")" "$f"
}
shot 20 "09.14.22"
shot 33 "16.02.51"
shot 47 "11.40.07"
shot 3 "10.21.33"

echo "demo home ready at $ROOT"
echo "run: ./dev.sh --home \"$ROOT\""
