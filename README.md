# Agent Sweeper

[![CI](https://github.com/chindnguyen/agent-sweeper/actions/workflows/ci.yml/badge.svg)](https://github.com/chindnguyen/agent-sweeper/actions/workflows/ci.yml)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/chindnguyen/agent-sweeper)](https://github.com/chindnguyen/agent-sweeper/releases/latest)

A macOS app, with a main window and a menu bar item, that finds what AI coding agents (Claude Code, Claude Desktop, Cursor, Codex, Windsurf, agent-browser, MCP servers started through `npx`…) leave behind on your Mac, and cleans it up safely when you say so. It also finds what they leave **running** (idle sessions, stuck tasks, MCP servers, dev servers, Docker stacks) and stops it when you ask.

![Agent Sweeper's Overview](docs/screenshots/overview.png)

## What it cleans

| Category | What it finds | How it cleans |
|---|---|---|
| Git worktrees | Linked worktrees of the repos in your project folders, including ones agents put outside them (`.claude/worktrees/`, `~/orca/workspaces/`, `/private/tmp/claude-*`…) | `git worktree remove` (never `--force`); optional `git branch -d` for merged branches; `git worktree prune` for worktrees whose folder is gone |
| iOS simulators | Simulators created per task by agents and tools, simulators whose runtime is gone; shows which tool holds a running simulator and which app runs on it | `xcrun simctl delete <udid>`; a running simulator can be shut down by hand (`simctl shutdown <udid>`) |
| Caches & downloads | npm cache, `npx` packages, old Playwright browsers, uv / pip / puppeteer, package manager caches (Yarn v1 and Berry, pnpm store and cache, SwiftPM, Cargo, Homebrew, Go module and build caches), Claude Desktop / Cursor / VS Code / Windsurf caches, Claude's `simulator-builds` | Deleted: they are rebuilt or downloaded again when needed (skipped while the owning app or tool runs; the Yarn Berry and pnpm stores, Puppeteer's browsers, Playwright browsers a project still needs and Claude's simulator builds are to review) |
| Xcode build cache | DerivedData of projects that are gone or not built for N days, also inside repos and worktrees (`build/dd`), shared module caches | Deleted (skipped while Xcode runs, and folders in a checkout also while a process uses it; dSYMs stay, and so do archives and test results in a checkout) |
| Session history | Claude Code transcripts (`~/.claude/projects`), Codex sessions not used for 30 days, and Cursor / VS Code / Windsurf workspace storage whose folder is gone or unused | Moved to the Trash |
| Unused agent data | Folders of agents you no longer use (`~/.codeium`, `~/.agent-browser*`, `~/.windsurf`…); never `.claude`, `.cursor`, `.codex`, `.config`, `.ssh` and the like | Moved to the Trash |

**Your files** (off until you turn them on; macOS asks for access when they are first scanned):

| Category | What it finds | How it cleans |
|---|---|---|
| Installers | `.dmg` and `.pkg` files directly in `~/Downloads`; a disk image whose app is installed at the same or a newer version and that you have not opened for 7 days is safe, every `.pkg` is to review | Moved to the Trash, never automatically |
| Screenshots | Screenshots and screen recordings directly on the Desktop and in the folder macOS saves them to, older than 14 days; those you never opened again are safe | Moved to the Trash; automatically only if you turn on "Also move old screenshots to the Trash" in Settings › Automatic |

Items are grouped by repo (or folder), and every row says why it is listed.

**Growth watching** notices an item that grows several GB in a day, a new very large file or a disk whose free space drops sharply, and shows each item's size over 30 days. The Overview also charts free space over time and keeps the cleanup history. Growth watching only reads; it never cleans anything.

## What it stops

Agents also leave things running: sessions nobody returns to, tasks stuck waiting, one MCP server copy per session, dev servers still listening on a port, Docker stacks. The sidebar group **Free up RAM & energy** shows the memory they hold, on four pages:

| Page | What it finds |
|---|---|
| Sessions & tasks | Agent sessions and the commands they started, grouped by session; idle sessions, stuck tasks, processes left with no agent (orphans) |
| MCP servers | Tool servers agents started, one row per server, with how many copies run, which config declares it and which outlived their session; secrets in command lines are masked |
| Dev servers | Servers an agent left listening on a port |
| Docker | Compose and Supabase stacks tied to your projects; Docker is asked only when you open this page or click Refresh, never in the background |

![Sessions & tasks: what agents left running](docs/screenshots/running.png)

Rows use the same Safe, To review and Kept tiers, each with its reason ("No activity for 18 h", "Its agent session has ended"). A session used in the last 6 hours (you can change this) is kept and cannot be selected. The Overview's **Running now** card shows the RAM held, the CPU used over the last hour and the items that weigh most, each with an impact meter; the menu bar shows the RAM held and the top three.

**Stopping** always asks first and deletes nothing on disk. The confirmation lists what stops, the child processes that stop with a session, the ports freed and what is not affected. The process is checked again just before the signal and skipped if it changed. It gets a request to quit (SIGTERM); anything still running after 10 seconds is listed so you can force stop it (SIGKILL) behind an "I understand" checkbox. Docker stacks are stopped with `docker stop`, keeping volumes and data. Nothing is ever stopped automatically, and every stop is written to the history.

**On battery** (on by default), when you unplug and again every 30 minutes on battery, one notification tells you when something worth a look is still running: a task using a full CPU core, a booted simulator no tool uses, a Docker stack, 1 GB or more of RAM in what can be stopped, or an app keeping the Mac awake for over 2 hours. At most one per unplug and per 2 hours, and it never stops anything. Settings › Running sets the idle and stuck thresholds, or turns the whole feature off.

## Safety tiers

Every item gets exactly one tier and a plain-language reason:

* **Safe**: removing it loses nothing you cannot get back: a cache that is rebuilt, or data that goes to the Trash. Select them one by one or with a group's checkbox; "Clean N safe items" on the Overview cleans the safe caches, build caches, worktrees and sessions in one go (simulators, agent data and your files are always cleaned from their own page).
* **To review**: probably unused, but look before you remove it. Selected one by one.
* **Kept**: in use, has uncommitted or unpushed work, owned by an app that is open… These can never be selected.

Before every action the app checks the item again and skips it if anything changed (newer files, the owning app opened, the tier changed). It only acts on paths inside your home folder, your project folders or `/tmp`, never follows symlinks, never runs as root and never uses `rm -rf`. Irreversible actions (deleting simulators, browser profiles that may hold sign-ins) need an extra "I understand" checkbox, and Cancel is always the default button. Every action, skipped or failed ones included, is written to the cleaning history.

## Automatic cleaning and disk alerts

**Automatic cleaning** is off by default and is only turned on in Settings › Automatic, with a confirmation. When the disk drops below X GB, when more than Y GB is safely reclaimable, or on a schedule, it:

1. announces the run 60 seconds ahead in a notification with **Cancel this time** and **Preview**;
2. scans again and cleans only items that were in the announcement and are still valid;
3. touches only **safe** items that are **deleted** (caches, build cache) in the categories you enabled. Git worktrees and simulators can be added, each behind its own confirmation. The one exception: with "Also move old screenshots to the Trash" on (off by default, with its own confirmation), safe screenshots are moved to the Trash, never deleted. Session history, agent data and installers are never cleaned automatically, and running simulators are never shut down.

**Disk alerts** (on by default) check the watched volumes every 15 minutes and on wake: the menu bar icon turns orange below 30 GB and red below 10 GB, with a notification when a threshold is crossed.

## Install

With Homebrew:

```bash
brew install --cask chindnguyen/tap/agent-sweeper
```

Or by hand (also from [sweeper.chind.app](https://sweeper.chind.app)):

1. Download the latest `AgentSweeper-<version>.dmg` from [Releases](../../releases).
2. Open it and drag **Agent Sweeper** to **Applications**.
3. Launch Agent Sweeper. The first run asks for language and appearance, suggests your project folders (from your agents' history) and lets you choose what to scan. Later versions install through the app's built-in updates (see [Updates](#updates)).

The app is signed with a Developer ID and notarized by Apple. It needs macOS 13 or later and runs on Apple Silicon and Intel Macs. Git must be installed (Xcode Command Line Tools or Homebrew); the simulator category needs Xcode.

The interface is in English and Vietnamese, light and dark.

## Updates

Sparkle checks the signed `appcast.xml` once a day. With "Download and install automatically when quitting" on (Settings › General, the default) it downloads and verifies a new version in the background, installs it when the app quits, and posts one notification per version with "Install Update" (install now and relaunch); the menu bar shows "Install Update (X)". With it off, the menu row "Update to X…" and one notification announce the update; Sparkle's window opens only when the user asks, or when Sparkle proposes immediate focus. To count active installs, the feed endpoint (`sweeper.chind.app/appcast.xml`) adds each check to daily, monthly and per-version distinct counts (Redis HyperLogLog of a salted hash of IP address and user agent); no IP address, hash or identifier is stored, and nothing else is sent. Turn off "Check for updates automatically" in Settings › General to stop the daily check.

## Command line

The app includes an `agent-sweeper` command that shows what can be cleaned and cleans it:

```bash
sudo mkdir -p /usr/local/bin
sudo ln -s "/Applications/Agent Sweeper.app/Contents/Resources/agent-sweeper" /usr/local/bin/agent-sweeper
agent-sweeper scan            # what is there; --json for scripts and coding agents
agent-sweeper clean           # lists what is safe to clean, then asks
agent-sweeper skill           # a skill that teaches coding agents to use it
agent-sweeper history         # the latest cleanups
```

See the [guide](docs/guide/command-line.md) for categories, options and exit codes.

## Read-only scan with other settings

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json [--folder <path>]… \
  [--idle-days N] [--stale-days N] [--categories worktrees,caches] [--no-sizes] [--walk-cache <file>] [--no-docker]
```

Prints every item (category, tier, reason, size, action) as JSON and exits. It opens no window, writes no settings and changes none of your files. `--walk-cache` keeps folder sizes in the file you give it, so the next run measures only folders that changed since; with `installers`, what was read from disk images is kept in the app's data folder. Adding `processes` to `--categories` also lists what agents left running (one moment in time, so no stuck tasks; commands masked, `bytes` is the RAM held); `--no-docker` skips asking Docker.

## Screenshots

| Git worktrees | Menu bar |
|---|---|
| ![Git worktrees grouped by repo](docs/screenshots/worktrees.png) | ![The menu bar panel](docs/screenshots/menubar.png) |

![Confirming a cleanup](docs/screenshots/confirm.png)

![MCP servers: copies per server and the orphans left with no agent](docs/screenshots/mcp-servers.png)

![Confirming a stop: what stops, ports freed, what is not affected](docs/screenshots/stop.png)

Screenshots are exported at 2x from the app's design mockups and show placeholder data only.

## Build from source

Requires macOS 13+, Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
./dev.sh [--home <dir>]          # development build "Agent Sweeper Dev", dry run
xcodegen generate && xcodebuild test -project AgentSweeper.xcodeproj -scheme AgentSweeper
```

To contribute, read [CONTRIBUTING.md](CONTRIBUTING.md) first: it covers the dev setup, tests, the safety rules and the pull request checklist.

### Development build

`./dev.sh` builds the Debug configuration as a separate app, **Agent Sweeper Dev** (bundle id `app.chind.AgentSweeper.dev`), into `build/dev` and opens it from there. It has its own settings, data folder, notification permission and privacy grants, never registers a Login Item and never replaces the installed app.

The dev build runs as a **dry run**: it scans for real but only records what it would have cleaned (history entries carry `"dryRun": true`), and automatic cleaning is always off.

* `./dev.sh --home <dir>` scans a fake home folder instead of yours.
* `./dev.sh --home <dir> --allow-real-actions` lets it act for real, but only inside that fake home (deleting simulators stays refused).
* `tools/demo-home.sh <dir>` fills a new or empty folder with placeholder worktrees, caches, build folders, sessions and agent folders, for demos and screenshots. It refuses your real home folder.

### Testing updates

To try an update end to end on the dev build, without the release key: make a throwaway EdDSA key (`openssl genpkey -algorithm ed25519`, then the last 32 bytes of the DER private key, base64, as the `sign_update -f` key file), build an old and a new dev app with `xcodebuild … -configuration Debug MARKETING_VERSION=… CURRENT_PROJECT_VERSION=… SPARKLE_PUBLIC_ED_KEY=<its public key>`, put the new one in a DMG, sign the DMG and then the appcast (`tools/appcast.py`, enclosure URL on `http://127.0.0.1:<port>/`) with `sign_update -f <key file>`, serve the folder with `python3 -m http.server --bind 127.0.0.1`, and run a copy of the old app (never in /Applications) with `AGENT_SWEEPER_FEED_URL=http://127.0.0.1:<port>/appcast.xml`. Afterwards delete the `SU*` and `updates.notified*` keys Sparkle and the app wrote to the dev app's defaults (`app.chind.AgentSweeper.dev`).

## Releases

Releases are built, signed and notarized by the maintainer and published on the [Releases](../../releases) page and through Homebrew. `build.sh` and `release.sh` are the maintainer's tools, and only the maintainer publishes a release ([docs/RELEASING.md](docs/RELEASING.md)); contributors only need [Build from source](#build-from-source).

## Contributing and community

- [User guide](https://sweeper.chind.app/docs): how to use Agent Sweeper.
- [Discussions](https://github.com/chindnguyen/agent-sweeper/discussions): questions and ideas; [Issues](https://github.com/chindnguyen/agent-sweeper/issues): bugs and feature requests.
- [CONTRIBUTING.md](CONTRIBUTING.md): dev setup, tests, safety rules, pull requests.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): Contributor Covenant 2.1.
- [SECURITY.md](SECURITY.md): report vulnerabilities privately through the Security tab, never in a public issue.
- [CHANGELOG.md](CHANGELOG.md): what changed in each version.

## License

Agent Sweeper is licensed under GPL-3.0-only (see [LICENSE](LICENSE)).

**Name and icon:** the name "Agent Sweeper" and its icon are not licensed under the GPL; forks must use a different name and icon. See [NOTICE](NOTICE) for this additional term under GPLv3 section 7(e).
