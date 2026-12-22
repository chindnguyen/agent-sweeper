# Agent Sweeper: instructions for coding agents

Agent Sweeper is a macOS app (SwiftUI, macOS 13+) with a main window and a menu bar item. It finds and cleans up data left behind by AI coding agents: git worktrees, iOS simulators, caches and `npx` packages, Xcode DerivedData, session transcripts and old agent folders. It deletes files, so the safety rules below are not negotiable.

## Read first

1. `docs/SPEC.md`: behavior, classification rules, **safety invariants** (§4), settings.
2. `docs/DESIGN.md`: light and dark color tokens, type, components, list of screens.
3. `docs/design/*.dc.html`: the markup of each screen. Read it for the exact layout and copy; it does not render outside the design canvas.

## Build and test

```bash
brew install xcodegen        # if missing
./dev.sh [--home <dir>]      # dev build "Agent Sweeper Dev", dry run, does not touch an installed copy
xcodegen generate && xcodebuild test -project AgentSweeper.xcodeproj -scheme AgentSweeper
```

- `./dev.sh` builds Debug as a separate app, **Agent Sweeper Dev** (bundle id `app.chind.AgentSweeper.dev`, its own UserDefaults and `~/Library/Application Support/<bundle id>`, no Login Item), and opens it from `build/dev`. It runs as a dry run: nothing is really deleted and automatic cleaning is always off.
- `./dev.sh --home <dir>` scans a fake HOME. Add `--allow-real-actions` to act for real, only inside that fake HOME. `tools/demo-home.sh <dir>` fills a fake HOME with placeholder data.
- `./build.sh` (installs the real app) and `./release.sh` (signs, notarizes, ships) are for the maintainer. Do not run them.

## Safety rules (never break these)

- **Never run real delete actions** (`git worktree remove`, `simctl delete`, `removeItem`, `trashItem`) on the real data of the machine while developing or testing. Use a temporary folder, a fake HOME, or the read-only `--scan-json` mode.
- Never use `git worktree remove --force`, `git branch -D`, `rm -rf` through a shell, or `sudo`.
- Every deletion goes through the `Executor`: it checks the item again before acting, enforces the path allowlist, never follows symlinks and writes the history.
- `keep` items can never be selected.
- Automatic cleaning only touches `safe` items with the `delete` action in enabled categories. Git worktrees and simulators are the only other permanent actions it may take (`git worktree remove`, `simctl delete`), and only when the user turned that category on for automatic cleaning, through its own confirmation. **Single exception for the user's files:** `safe` screenshots are moved to the Trash automatically (`trash`, never `delete`) when their own switch `screenshots.autoTrash` is on (off by default, with a confirmation); see SPEC §5.8 and §9. Installers, sessions and agent data are never cleaned automatically.
- Cleaning from the command line (`Trigger.cli`) only touches `safe` items of the categories in `CLICleanSelector`: caches and Xcode build folders (`delete`), sessions (`trash`), and git worktrees only when they were named. Never simulators, agent data, installers, screenshots, processes or branches. Nothing a running process uses is touched, and a check that cannot be made counts as in use.

## User documentation

`docs/guide/` is the user guide, published at https://sweeper.chind.app/docs (the site builds it with Nextra from the latest release's tag). English only. Pages are Markdown read as MDX, so write `<`, `>`, `{` and `}` only inside code; `nav.json` sets the order and sidebar titles, and every page needs `title` and `description` front matter.

- A change users can see (a category rule, a threshold, a setting, a confirmation, a CLI option) updates the matching page in the same pull request.
- Describe what the released app does, in plain words; internal details stay in `docs/SPEC.md`.

## UI

- Write everything in English. Every UI string goes in `Resources/Localizable.xcstrings`; keep existing Vietnamese translations, and add one for a new string when you can.
- Every color comes from the Theme.

## Releases

Never publish a release or push to the repository without the maintainer's explicit consent. Read `docs/RELEASING.md` before touching anything release related:

- Only the maintainer releases, and only when they ask for that exact version in their own words. Finishing a fix or a feature is never a reason to release; do not bump the version, edit a released CHANGELOG section or create tags on your own.
- Never run `./release.sh <version> --publish`, `gh release create|edit|upload|delete-asset`, `git push` of a `v*` tag, or change the Homebrew tap unless the maintainer asked for it in this conversation. `--publish` stops unless it runs in the maintainer's own interactive terminal; do not try to get around that.
- `./build.sh` and `./release.sh` (even without `--publish`) use the maintainer's Apple account: do not run them unless asked.
