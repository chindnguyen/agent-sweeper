# Agent Sweeper — Product specification

> The source document for the implementation. Interface design: `docs/DESIGN.md` and the markup of each screen in `docs/design/*.dc.html`.

## 1. Goal

A macOS app, with a main window and a menu bar item, that finds and **safely** cleans what **AI coding agents** (Claude Code, Claude Desktop, Cursor, Codex, Windsurf, agent-browser, MCP servers started through `npx`…) create and then leave behind on the Mac. The menu bar item can be turned off (§10); the app then runs like an ordinary Dock app.

6 categories for agent data (§5.1–§5.6), plus the "Your files" group (§5.7–§5.8).

**Your files, outside the agent scope:** the "Your files" group has 2 categories that clean **the user's own files**: Installers (§5.7) and Screenshots (§5.8). Installers are never cleaned automatically; `safe` screenshots are only moved to the Trash automatically when the user turns on their own switch (§5.8, §9). Both are **off by default**, only `trash`, and do not read ~/Downloads or the Desktop until the user turns them on (only then does macOS ask for TCC access).

Rule number 1: **never lose the user's data by accident**. Every design decision below serves this rule.

## 2. Identity & release

| Item | Value |
|---|---|
| Display name | Agent Sweeper |
| Bundle ID | `app.chind.AgentSweeper` (dev build: `app.chind.AgentSweeper.dev`) |
| Version | 1.0.0 (first release) |
| Minimum macOS | 13.0, universal (arm64 + x86_64) |
| Signing & notarization | Developer ID of the maintainer's team (set in the git-ignored `Config/Local.xcconfig`, never committed), through `./release.sh <version> [--publish]` |
| Repo | `chindnguyen/agent-sweeper` (public, GPL-3.0-only) |
| Sandbox | No (it runs `git`, `xcrun simctl` and reads arbitrary folders). Hardened runtime: yes |

## 3. Safety tiers

Every scanned item gets exactly **one** tier, with a **reason** in plain words shown to the user.

| Tier | Label | Meaning | Selectable? |
|---|---|---|---|
| `safe` | SAFE | Removing it loses nothing that cannot be got back: a cache that rebuilds itself, or data moved to the Trash | Yes, one by one or the whole group |
| `review` | TO REVIEW | Can probably go, but the user should look first | Yes, one by one |
| `keep` | KEPT | In use, unfinished work, owning app open… | **No** (checkbox disabled) |

The Vietnamese labels live in `Resources/Localizable.xcstrings`, like every other UI string.

A category page opens with **nothing selected**: the user ticks items or a group checkbox. The Overview's "Clean N safe items" button (and the menu bar's "Clean N safe items…", which uses the same list) cleans the `safe` items of **Caches & downloads, Xcode build cache, Git worktrees and Session history** (through the confirmation sheet), whatever is selected on the category pages. It never includes simulators (deleting one cannot be undone and has its own sheet, §8), unused agent data (always `review` anyway), Your files (always cleaned from their own page) or the running processes and Docker stacks of §15 (stopped only from their own page): those are only cleaned by selecting them on their page. For §15 items, `safe` means stopping it loses no work (nothing on disk is removed).

Items used recently (below the idle threshold) are usually **not listed** in the default filter, only in the "All" tab.

## 4. Actions and consequences

| Action | Used for | How | Undo |
|---|---|---|---|
| `trash(paths)` | User data: transcripts, agent folders, browser profiles | `FileManager.trashItem` | Restore from the Trash |
| `delete(paths)` | Only caches that **rebuild themselves**: npm cache, npx, old Playwright, DerivedData, shared Xcode caches | `FileManager.removeItem` | No (but downloaded/built again) |
| `gitWorktreeRemove(repo, path, branch?)` | Clean git worktree | `git -C <repo> worktree remove <path>` — **never `--force`**; optionally `git branch -d <branch>` (never `-D`) | The branch stays (unless branch deletion is on); git-ignored files are lost |
| `gitWorktreePrune(repo)` | Worktree record whose folder is gone | `git -C <repo> worktree prune` | Not needed |
| `simctlDelete(udid)` | Simulator | `xcrun simctl delete <udid>` | **No** |
| `simctlShutdown(udid)` | Running (Booted) simulator — **by hand only** | `xcrun simctl shutdown <udid>` (one device, by UDID; never `shutdown all`/`booted`) | Nothing to restore and no need to: nothing is deleted, boot it again |
| `simctlErase(udid)` | A simulator that is not running ("Erase data…", any tier, `keep` included) — **by hand only** | `xcrun simctl erase <udid>` (one device, by UDID; never `erase all`) | **No** for its apps and data; the device itself (name, runtime, UDID) stays |

`simctlShutdown` is not cleaning: it is never the `action` of a scanned item and never goes through the selection checkboxes (`keep` items stay unselectable). The Executor checks again right before acting (the UDID is still in `simctl list` and still `Booted`, otherwise it skips with "Already shut down"/"No longer exists"), writes the Cleanup history like every action, and **always refuses** when the trigger is `auto`. It never kills the process of the tool using the device, and never kills Simulator.app. The dev build only records the command (dry run); a dev build with the real-actions flag refuses too (simulators are shared by the whole Mac; a fake HOME cannot isolate them). The `Shell` layer also refuses `simctl shutdown|delete|boot all|booted|unavailable`, and runs `simctl erase` only with exactly one UDID.

`simctlErase` is not cleaning either, under the same rules as `simctlShutdown`: never a scanned item's `action`, never in the selection (a `keep` row stays unselectable; the button sits in the row's detail panel), refused when the trigger is `auto`, recorded only in the dev build, refused by the dev build with the real-actions flag. Right before acting the Executor checks again that the UDID is still listed, not `Booted` ("Running now; shut it down first"), its runtime available, and not used since the scan (a newer app install → "Modified since the scan"); otherwise it skips. It is offered on `keep` rows because it keeps the device: Xcode, schemes and scripts that name it still find it.

### Executor safety invariants (mandatory, unit tested)

1. **Check again right before acting**: rescan that one item; if its tier is no longer `safe`/`review`, its mtime is newer than at scan time, or its owning app is open → **skip** and log the reason.
2. **Path allowlist**: only act on paths under `$HOME`, the project folders the user chose, or `/private/tmp`/`/tmp` (for orphaned worktrees). Refused: `/`, `$HOME` itself, `/System`, `/Library`, `/Applications`, `/usr`, `/bin`, `/sbin`, `/etc`, `/var`, `/private/etc`, `/private/var`, `/dev`, `/cores`, `/opt`, a `/Volumes/<x>` root, a chosen root folder itself, and any path with fewer than 3 components. In `$HOME`, these folders are never acted on as a whole: `Library`, `Documents`, `Desktop`, `Downloads`, `Pictures`, `Movies`, `Music`, `Applications`, `Public`, `Developer`, `.Trash`, `.claude`, `.cursor`, `.codex`, `.gemini`, `.config`, `.ssh`, `.gnupg`, `.aws`, `.npm`, `.cache`, `.local` (plus the package-manager roots in §5.3); nothing inside `.ssh`, `.gnupg`, `.aws`, `Library/Keychains`, `Library/Mobile Documents`, `.cargo/bin`, `.rustup`, `go/src`, `go/bin` is ever acted on.
3. **Never follow symlinks**: `lstat`; if the path is a symlink, only the link is removed (with `delete`), never its target.
4. **Never run as root/sudo**. Never `rm -rf` through a shell.
5. `git` always runs with `GIT_OPTIONAL_LOCKS=0` and `GIT_TERMINAL_PROMPT=0` (on every git command, scanning and acting), and with `-c core.fsmonitor=false -c core.hooksPath=/dev/null` (a repo's config must not make the app run another program). The `Shell` layer refuses `git worktree remove --force`/`-f`, `git branch -D`/`-f`/`--force`, and `git clean`, `git reset`, `git checkout`, `git push` outright. Every subprocess has a 120-second timeout; past it, it counts as failed.
6. Every action (skipped and failed ones included) is written to the **Cleanup history** (`~/Library/Application Support/<bundle id>/history.jsonl`, so `app.chind.AgentSweeper/history.jsonl`; the dev build writes under `app.chind.AgentSweeper.dev/`): time, category, path, action, bytes, result, reason, trigger (`manual` | `auto`).
7. Automatic cleaning **only** runs `delete` on `safe` items of the categories turned on for automatic cleaning (see §9). Git worktrees and Simulators may also get `gitWorktreeRemove` / `simctlDelete`, only when the user turned that category on for automatic cleaning, through its confirmation (§9). **Single exception for the user's files**: `trash` (never `delete`) of `safe` screenshots when the `screenshots.autoTrash` switch is on (§5.8). Automatic cleaning **never** shuts down a simulator (`simctlShutdown`) or erases one (`simctlErase`).
8. **Your files (§5.7, §5.8)**: only `trash` a path that is a **regular file at the top level** of an enabled files folder (~/Downloads; ~/Desktop and the macOS screenshot folder). That folder is added to the allowlist only for regular files directly inside it (even outside `$HOME`); subfolders, symlinks, other folders and other paths are refused. Right before moving to the Trash: size and mtime unchanged, not opened since the scan (`kMDItemLastUsedDate`), installer not mounted; otherwise → skip with "Changed since the scan". The `auto` trigger is refused, except for screenshots when `.screenshots` is in the Executor's auto-clean policy — only when the `screenshots.autoTrash` switch is on and the Screenshots category is on (the Executor builds the policy from the settings at run time, so turning the switch off during the 60-second notice skips the screenshots); even then only `trash`, and only items still `safe` at the re-check. Installers: `auto` is always refused.
9. `git worktree prune` acts on the whole repo: it is **skipped** if it would also prune another worktree that must not be pruned automatically (drive not connected, detached HEAD).
10. **One-hour wait**: Caches, Xcode build cache, Simulators, Sessions and Agent data items whose last use/change (mtime) is within the last hour → `keep`, reason "Changed less than an hour ago; may be in use", not selectable. An mtime in the future (by more than 1 minute) is `keep` too, with its own reason "Has a modification date in the future; check the clock or the files". Applied on every scan and again at the re-check right before acting, so automatic cleaning never takes them either. Git worktrees (their own idle threshold) and Your files (their own age threshold) are exempt.
11. **Trees with read-only folders** (Go module cache): if `removeItem` fails, the Executor adds owner read/write/execute permission to the user's own **folders** inside that path (physical fts: no symlinks followed, no file changed; folders on another volume, mount points included, are skipped) and then deletes again, exactly once.
12. **One automatic run at a time** across running copies of the app: a non-blocking `flock` on `~/Library/Application Support/AgentSweeper.autoclean.lock`; a copy that finds the lock held skips its run: every item goes through the Executor with the skip result "Another copy of Agent Sweeper is cleaning", so there is still one Cleanup history line per item (§4.6).
13. `AGENT_SWEEPER_HOME` only takes effect in the dev build and with `--scan-json` (read-only); the installed app always uses the real HOME.

Invariants 14–21 apply to the process and Docker actions of §15.3 (`processTerminate`, `processKill`, `dockerStop`):

14. **Identity re-check** right before acting: same pid **and** start time **and** command line as at scan time; otherwise skip "Process changed since the scan". For Docker: same container id and still running.
15. Only the current user's processes; never root or system processes, never pid 1, never Agent Sweeper itself or its ancestors, never an agent **app's** main process (Claude.app, Cursor, Codex app…) — only what it started. The one exception is the user-confirmed **Quit and reopen** of §15.2 c, which asks the app to quit (an Apple Event, as with ⌘Q) and never signals it; the dev build never does it. Never the user's own interactive shell or terminal app.
16. Only processes with agent ancestry or an orphan matching §15.1 (own ppid 1, not a launchd job, not inside an app bundle (framework `python3` excepted, §15.1) or a system folder, plus an agent pattern, the spinning-orphan conditions or the left-test-runner conditions; a spinning orphan may instead have, between it and launchd, at most 4 `-c` shells of the current user with no terminal, the topmost such an orphan); anything else is not listed and is refused by the Executor. Invariants 1–3, 6 and 10–11 are about paths on disk and do not apply to process items; 4, 5, 12 and 13 do.
17. Group scope only for a session's own process group: one an agent app made for it (`disclaimer --pgroup` gives each session one), or, for a session started in a terminal, a group whose pgid is the agent CLI's own pid and differs from the shell's pgid. Never when that group is the agent app's or the shell's group. The confirmation sheet lists the members of that group as read at scan time (children that left the group are listed apart, and are not stopped with it).
18. **Never automatic**: the `auto` trigger is always refused; there is no automatic-cleaning category for this group; battery alerts (§15.5) only suggest.
19. The `Shell` layer refuses `kill -1`/`kill -9 -1`, `pkill`, `killall`, and `docker rm|rmi|down|kill|prune|volume|system|compose down`.
20. History: category `processes`, the action, pid, masked command, result; `bytes` is the memory held at stop time (§15.1), shown as "Freed ≈ X MB RAM" (never added to disk totals).
21. Dev build: records only (dry run); with the real-actions flag it still refuses (processes are not under a fake HOME).

## 5. Categories & scan rules

All example numbers come from the development Mac on 18/12/2026 — use them as reference test fixtures.

**Sizes**: measured with `du` (fts) after listing, which can take tens of seconds for large simulators/caches/worktrees. Sizes from the previous scan are remembered per category and item id (`sizes.json` in the app's data folder) and shown at once while measuring again; an item that has never had a size shows a spinner in the sidebar/card instead of the item count. Sizes are for display only: they never decide which item gets cleaned. At most three walks run at once, at background QoS (on Apple Silicon: the efficiency cores, with throttled disk I/O), so a scan never competes with the user's work; it is slower instead.

**Walks are reused between scans** (`walks.json` in the data folder), because a scan otherwise reads every file again: hundreds of GB on a machine that uses agents, minutes of kernel time on every launch, every rescan and after every clean. A walk taken at FSEvents event id N is reused only if the macOS FSEvents log reports no change in or below any of its folders after N (directory level: a file written anywhere below a folder reports that file's folder), each folder still has the same device and inode (one deleted and made again, or renamed into place, is walked again), its volume keeps the same FSEvents store (a volume FSEvents does not track is never reused), the walk is less than 3 days old, and it was taken with the current big-file threshold (§9.2, whose profile is kept with it). If the log cannot answer (events dropped, ids wrapped, no answer within 10 s) nothing is reused. The id is taken before walking, so a change made during a walk counts next time. `--scan-json --walk-cache <file>` does the same with a file of the caller's choosing; without it the command line always walks. `AGENT_SWEEPER_TRACE=1` (with `--scan-json`) prints each subprocess and its duration.

**The app's data folder** is `~/Library/Application Support/<bundle id>/` (separate for the dev build). It holds `history.jsonl` (§4.6), `sizes.json` and `walks.json` (above), `installer-cache.json` (§5.7), `trend.json` (§6.3), `ledger.json` (§9.2) and `autoclean-state.json` (§9: the last automatic run started or cancelled, and which schedule slots are used up, kept between launches).

### 5.1 Git worktrees
- Source: each main repo (a folder whose `.git` is a **folder**) inside the chosen **project folders**, in the folder itself and one level below. Worktrees are listed with `git worktree list --porcelain` (skipping the first entry = the main checkout). A worktree can live outside the project folders (`~/orca/workspaces/...`, `/private/tmp/claude-*/.../scratchpad/...`) — it still counts.
- Per worktree: branch (or detached), last use = max(commit time, timestamp of the last line of `<gitdir>/logs/HEAD`, mtime of changed/untracked files), number of changed files (`git diff --name-only HEAD`), untracked (`git ls-files --others --exclude-standard`), unpushed commits (`git rev-list --count HEAD --not --remotes`), merged (`git merge-base --is-ancestor HEAD <origin/HEAD | origin/main | origin/master | main | master>`), locked, prunable. On a full scan, the commit time of every worktree is read with one `git log --no-walk` for the whole repo, the gitdir is read from the worktree's `.git` file, and a worktree merged into a remote ref has "unpushed" = 0 without `rev-list` (exactly equivalent); the re-check before removal still runs every command for that worktree. A test checks that both ways give the same result.
- Classification (default idle threshold **7 days**):
  - The folder cannot be checked (on an unmounted `/Volumes/<x>`, or an `lstat` error other than "no such file") → `keep`, reason "Drive not connected". Never treated as "gone".
  - Folder gone and locked → `keep` (git does not prune a locked worktree).
  - Folder gone, detached HEAD → `review` (commits held only by that HEAD are lost after gc), action `gitWorktreePrune`.
  - Folder gone (with a branch) → `safe`, action `gitWorktreePrune`, reason "Registered in git, folder is gone".
  - Idle < threshold → `keep`, status "Recently used", reason "Used N days ago; kept for <threshold> days after last use" (not called "In use": the app cannot know whether a worktree is open). The threshold is `worktreeMergedIdleDays` (default **3**, at least 1, at most `worktreeIdleDays`) when the worktree's work is done — merged, no changes, no untracked files (agent configuration aside), no unpushed commits, not locked; otherwise `worktreeIdleDays`. A worktree whose work is not done stays `keep` past the threshold as below, so the shorter threshold never loses unfinished work.
  - Locked → `keep`.
  - Changes / untracked / unpushed / unmerged → `keep`, with the specific reasons ("12 modified files", "21 untracked files", "1 unpushed commit", "not merged").
  - **Agent configuration is not work**: untracked files that an agent writes into every worktree it opens (`.claude/settings.local.json`, `.claude/launch.json`, `.DS_Store`; untracked folders holding only those files) do not count as untracked and do not count toward last use. A clean, merged worktree with only these files → `safe`, reason "Clean, merged · only agent settings untracked". The Executor runs `git status` again right before removal: if there are no changes and every untracked file is agent configuration, it deletes exactly those files (regular files, inside the worktree), then the folders that held only them (`.claude`, untracked folders git lists that hold only these files, and the folders below them) once they are empty (`rmdir`, deepest first, no symlinks, never the worktree itself: with `core.untrackedCache` git still lists an empty untracked folder and would refuse), then runs `git worktree remove` (no `--force`); if any other file is there it deletes nothing and git refuses as usual.
  - Otherwise → `safe`, action `gitWorktreeRemove`.
- Display note: removing a worktree also deletes git-ignored files (`.env`, `node_modules`) — the confirmation sheet must say so.

### 5.2 iOS simulators
- Source: `xcrun simctl list devices -j`. Size: `du` of `~/Library/Developer/CoreSimulator/Devices/<udid>`. Last used: the most recent app install (mtime of the `.app` bundles in `data/Containers/Bundle/Application`; Xcode reinstalls the app on every Run/test), or the mtime of the `data` folder when no app is installed. The mtime of `data` alone is not used: an Xcode/runtime update touches every device at once.
- Reading the list: `simctl list devices` is tried twice, 2 seconds apart (CoreSimulator often fails once while it restarts). An empty list while device folders exist on disk counts as a failed read. A failed read is never shown as "no simulators": the category shows the error "Could not read the simulator list" (or "The simulator list came back empty, but N simulators are on disk").
- Tied to a repo: `xcrun simctl listapps <udid>` gives the bundle ids of the installed apps (skipping `com.apple.*`); they are matched against the repos' `PRODUCT_BUNDLE_IDENTIFIER` (read from `*.xcodeproj/project.pbxproj`, `*.xcconfig`, `project.yml`). Example: 22 simulators with `DemoBudget` installed → tied to the repo `demo-app`. A device with apps from several repos → the repo of the most recently installed app (mtime of the `.app` bundle).
- "Custom name": `name` differs from the default name derived from `deviceTypeIdentifier` (for example `iPhone 17 DemoStore` vs `iPhone 17`) → a sign it was made per task by an agent/tool.
- Classification, in this order:
  - `state == Booted` → `keep` ("Running").
  - `isAvailable == false` and the runtime is **no longer** in `simctl list runtimes -j` (really removed) → `safe`.
  - `isAvailable == false` but the runtime is still listed, or the runtime list cannot be read (for example a runtime disk image not mounted yet after login / during an Xcode update) → `review`, reason "Runtime not available right now".
  - Custom name → `review`, reason "Task-style name, likely made by an agent · installed <App>".
  - Xcode default name, unused (last used as defined above) for more than `staleDays` ("Treat as old when unused for", Settings) → `review` ("Xcode default device, not used for N+ days"): can be deleted by hand, never cleaned automatically. Deleting it only loses the device's data (installed apps, app data), not the iOS runtime; making a new one in Xcode takes a few seconds.
  - Xcode default name, within the threshold → `keep` ("Xcode default device"), even when a repo's app is installed on it.
- Action: `simctlDelete`. **Cannot be restored** → high-level confirmation sheet (§8).
- **Runtime** on every row: the second line starts with the runtime read from `simctl list devices` ("iOS 26.1 · Xcode default device · installed DemoBudget"); the detail panel adds Runtime and UDID; the delete sheet shows it per device.
- **Same name**: Xcode makes one set of default devices per runtime, so a name can show up more than once. Each such row gets a "×N" badge; its tooltip says whether they differ by runtime ("one per runtime: iOS 26.0, iOS 26.1") or are duplicates on the same runtime. Each one is its own device (its own UDID, folder and size), in exactly one group, counted once.
- **Large**: a `keep` simulator of **5 GB** or more gets a "Large" badge (hint only; nothing changes tier). Its tooltip points to Erase data.
- **"Erase data…"** in the detail panel of every simulator that is not running and whose runtime is available, `keep` rows included (action `simctlErase`, §4): deletes the apps installed in it and their data, keeps the device. By hand, with its own confirmation (§8), outside automatic cleaning. Afterwards the Simulators category is scanned again. Only a device whose `state` is `Shutdown` qualifies (not `Booting`, `Shutting Down`, `Creating`). The result banner and the history count the size measured at scan time as freed: an estimate, since an erased device keeps a small base.
- **Who is using a running device** (read-only, one `ps -axww -o pid=,ppid=,args=` per scan, only when a device is Booted). CoreSimulator does not record who made or booted a device, so only what runs at scan time can be known:
  - A Booted device has a `launchd_sim …/Devices/<udid>/…` process; apps running on the device are its descendants.
  - **Client**: a process with the UDID in its arguments that is neither `launchd_sim` nor one of its descendants. If the parent process carries the UDID too (`zsh -c "xcodebuild … id=<udid>"`, `disclaimer -- xcrun simctl …`), it is named through the child. Parents are followed up to a recognized tool: Claude (desktop app, including its simulator panel), Claude Code CLI, Codex, Cursor, VS Code, Windsurf, Xcode, `xcodebuild test`/`build`, Simulator.app, Appium/WebDriverAgent, Maestro, Detox, Expo, Flutter, fastlane. A build/test tool run by an agent shows as "xcodebuild test (Claude Code)". Not recognized → the name of the first process that is not plumbing (`simctl`, `xcrun`, a shell, `node`…).
  - **Running app**: a `…/Containers/Bundle/Application/<id>/X.app/X` process under that device's `launchd_sim` (`.appex` extensions do not count), skipping `com.apple.*`, tied to a repo by bundle id like installed apps.
  - Limit: Simulator.app showing a device window without the UDID in its arguments is not counted as a client.
- Display: secondary line "Used by Claude · running DemoBudget" or "Running · no tool holding it"; an "UNHELD" label and a banner counting the running devices nobody holds; a "Running" filter (Simulators page only, only when a device is Booted). `--scan-json` has a `simulator` field (`booted`, `clients[{name, recognized, pids}]`, `apps[{name, bundleID, repoPath}]`) for Booted devices.
- The classification **does not change**: Booted stays `keep`, with or without a client.
- A **"Shut down…"** button on each Booted row (action `simctlShutdown`, §4): by hand, with a confirmation (§8), outside automatic cleaning. After shutting down, the Simulators category is scanned again.

### 5.3 Caches & downloads (delete — rebuilt on demand)
| Item | Path | Rule |
|---|---|---|
| npm cache | `~/.npm/_cacache` | `safe` |
| npx packages | `~/.npm/_npx/<hash>/` — name from `package.json` `dependencies` | one item per package, `safe` (MCP servers/CLIs download themselves again) |
| Playwright | `~/Library/Caches/ms-playwright/<browser>-<rev>` | keep the **newest** rev of each `<browser>` (chromium, chromium_headless_shell, firefox, webkit, ffmpeg); older ones → `safe` |
| uv / pip / puppeteer | `~/.cache/uv`, `~/Library/Caches/pip`, `~/.cache/puppeteer` | `safe` if present |
| Claude Desktop | `~/Library/Application Support/Claude/{Cache.noindex, Cache, Code Cache, GPUCache}`, `~/Library/Caches/com.anthropic.claudefordesktop.ShipIt`, `~/Library/Caches/claude-cli-nodejs` | `safe` when the app is **not** running, otherwise `keep` ("Claude is open") |
| Claude simulator-builds | `~/Library/Application Support/Claude/simulator-builds` | `review` when Claude is not running |
| Cursor / VS Code / Windsurf | `~/Library/Application Support/<App>/{Cache, CachedData, CachedExtensionVSIXs, GPUCache, Code Cache, logs}` | like Claude |
| Yarn v1 | `~/Library/Caches/Yarn` | `safe` ("Downloaded again on next install") |
| Yarn Berry (global cache) | `~/.yarn/berry/cache` | `review`: PnP projects read straight from the cache and break until `yarn install` |
| pnpm store | `~/Library/pnpm/store`, `$PNPM_HOME/store`, `~/.local/share/pnpm/store` (if present) | `review`: projects hard-link into the store; the next install downloads everything again |
| pnpm cache | `~/Library/Caches/pnpm` | `safe` |
| SwiftPM | `~/Library/Caches/org.swift.swiftpm` | `safe` (never touches `~/Library/org.swift.swiftpm` — configuration/collections) |
| Cargo | `~/.cargo/registry/cache`, `~/.cargo/registry/src`, `~/.cargo/git/db` (or under `$CARGO_HOME`) | **one** item deleting all three, `safe`; never touches `~/.cargo/bin`, config, `~/.rustup` |
| Homebrew | `~/Library/Caches/Homebrew` (and `$HOMEBREW_CACHE` if different; `brew` is never run) | `safe` |
| Go module cache | `$GOMODCACHE`, or `$GOPATH/pkg/mod` (the first entry if `GOPATH` has several), or `~/go/pkg/mod`; only when it has `cache/download` and no `src`/`.git` (read-only files, see §4.11). The allowlist blocks `~/go`, `~/go/pkg` and the whole of `~/go/src`, `~/go/bin` | `safe`; `keep` while `go`/`gopls` runs |
| Go build cache | `$GOCACHE` or `~/Library/Caches/go-build`; only when it has Go's `trim.txt` or `README` and 2-hex-digit shard folders, and no `.git` | `safe`; `keep` while `go`/`gopls` runs |

Package managers: one item per manager (friendly name), action `delete`. Environment variables are only used when they point inside `$HOME`; folders that are symlinks are not listed. While a process of that manager runs → `keep` ("<tool> is running"), read from `ps` once per scan and again at the re-check: `yarn`/`yarnpkg` (including `node …/yarn.js`, `.yarn/releases/yarn-*.cjs`), `pnpm`/`pnpx`, SwiftPM (`swift-build`, `swift-package`, `swift-test`, `swift-run`, `swift build|package|test|run`, any `xcodebuild`), `cargo`, `brew` (`…/Library/Homebrew/brew.sh|rb`). `safe` items follow the general automatic-cleaning rule (§9); `review` is never cleaned automatically. The allowlist (§4.2) also blocks the root folders themselves: `~/.yarn`, `~/.yarn/berry`, `~/.cargo`, `~/.cargo/registry`, `~/.cargo/git`, `~/Library/Caches`, `~/Library/pnpm`, `~/.local/share`, `~/.local/share/pnpm`, and the whole of `~/.cargo/bin`, `~/.rustup`.

Bundle IDs used to check whether an app is running (`NSRunningApplication.runningApplications(withBundleIdentifier:)`):
`com.anthropic.claudefordesktop`, `com.todesktop.230313mzl4w4u92` (Cursor), `com.microsoft.VSCode`, `com.exafunction.windsurf`, `com.apple.dt.Xcode`, `com.apple.iphonesimulator`.

### 5.4 Xcode build cache (delete)
- Source: `~/Library/Developer/Xcode/DerivedData/*`. Each project folder has an `info.plist` with the key `WorkspacePath` → tied to a repo by walking up to the main repo (worktree → main repo through the `.git` file's `gitdir:`).
- Last built = max(newest mtime down to depth 2, `LastAccessedDate` in `info.plist`).
- Classification: `WorkspacePath` gone → `safe` ("Project no longer exists"); no `info.plist`/`WorkspacePath` → `keep` ("Unknown build folder"); not built for `staleDays` days (default 30) → `safe`; otherwise → `keep`. Shared folders (`ModuleCache.noindex`, `SDKExplicitPrecompiledModules`, `SDKStatCaches.noindex`, `CompilationCache.noindex`) → `safe` but **`keep` while Xcode is running** ("Xcode is open").

### 5.5 Session history (trash)
- Claude Code: `~/.claude/projects/<encoded-path>/`. The real path comes from the `cwd` field in the first lines of the newest `.jsonl` file (the folder name encodes both `/` and `.` as `-`, so it **cannot** be decoded back). Tied to a repo: drop the `/.claude/worktrees/<name>` suffix and walk up to the main repo.
  - No readable transcript with a `cwd` → `keep`, "No working folder recorded".
  - The `cwd` of **every** `.jsonl` file in the folder is considered (two projects such as `foo.bar` and `foo-bar` can share one folder).
  - No `cwd` can be checked (drive not connected) → `keep`, "Drive not connected".
  - Every `cwd` is gone → `safe` ("Worktree deleted" if it is a worktree path, otherwise "Folder no longer exists"), with a neutral "Deleted" tag next to the name; but `review` if the folder has `memory/` (auto-memory, "has saved memory"). Real example: 229 folders, 4.3 GB (funnel-app 126, demo-app 29, acme-cdp 23…).
  - One `cwd` still exists and another cannot be checked → not listed.
  - The `cwd` exists but unused for ≥ N days → `review`.
  - Otherwise → not listed.
- Cursor/VS Code/Windsurf: `~/Library/Application Support/<App>/User/workspaceStorage/<hash>/workspace.json`, key `folder` (URL-encoded `file://`). Folder gone → `safe`; but `keep` while the app is running.
- Action: `trash`.

### 5.6 Unused agent data (trash, always `review`)
- Agent folders in `$HOME`: `.codeium`, `.windsurf`, `.agent-browser*`, `.ollama`, `.hermes`, `.openclaw`, `.antigravity`, `.augment`, `.kiro`, `.trae`, `.trae-cn`, `.qwen`, `.roo`, `.continue`, `.factory`, `.kilocode`, `.openhands`, `.supermaven`, `.zencoder`, `.junie`, `.iflow`, `.qoder`, `.codebuddy`, `.commandcode`, `.kode`, `.neovate`, `.pochi`, `.vibe`, `.mux`, `.pi`. **Never** listed, whatever the list says: `.claude`, `.cursor`, `.codex`, `.gemini`, `.config`, `.ssh`, `.gnupg`, `.aws`, `.npm`, `.cache`, `.local`, `.Trash` and every shared configuration folder.
- Last used: the newest mtime of a **regular file** within depth ≤ 3 (folder and symlink mtimes do not count). Files/folders that change without the agent running are ignored: `*-shm` (SQLite, touched by anyone reading the DB), `*.lock`, `*.bak`, `config.*`, `settings.*`, `backups/`, `backup/`, `plugins/`, `hooks/` (installed by other tools, for example Orca's `orca-status` plugin in `~/.hermes`). No other file → the mtime of the folder itself.
- Classification: unused for ≥ N days (default 30) → `review`; nearly empty folder (< 64 KB) → `review`, merged into one "Empty agent folders" group; used recently → `keep` ("In use").
- Tied to a repo when the name has a suffix matching a repo/remote: `.agent-browser-pixel-lab` → `pixel-lab`, `.agent-browser-storefront` → `acme-cdp` (remote `acme/storefront`).
- **Browser profiles**: a folder whose name starts with `.agent-browser`, or that holds `Local State`, `Default/Cookies`, `Default/Login Data` or `cookies.sqlite`, is a browser profile. Mandatory warning for it (screen 14, §8): it may hold cookies, sign-in sessions, saved passwords.

### 5.7 Installers (trash, off by default)
- Source: `.dmg`, `.pkg`, `.mpkg` files at the **top level** of `~/Downloads` (not recursive, no symlinks, regular files only). iCloud files not downloaded yet (dataless, `SF_DATALESS`) are skipped.
- Always `keep`:
  - Has Finder tags (`tagNames`) → "Has a Finder tag".
  - Mounted (the path is in `hdiutil info -plist` › `images[].image-path`) → "Mounted right now".
  - Downloaded < 24 hours ago (date added to the folder, `addedToDirectoryDate`, falling back to the creation date) → "Downloaded less than a day ago".
  - A partial download with the same name exists: `<name>.crdownload`, `<name>.download`, or a `.crdownload`/`.download` starting with the name without its extension → "Download still in progress".
- `.pkg`/`.mpkg` → always `review` ("Installer package: check what it installs"); they can be hidden with the setting `installers.includePkg = false`.
- `.dmg`: read the app inside:
  - `hdiutil isencrypted` → encrypted → `review` "Encrypted disk image". `hdiutil imageinfo -plist` has `Software License Agreement = true` → `review` "Has a license agreement" (not mounted, to avoid having to accept the license).
  - Mount with `hdiutil attach -readonly -nobrowse -noautoopen -noverify -mountrandom <tmp> -plist <dmg>` (30-second timeout, empty stdin), read the `Info.plist` of the `*.app` at the top level of the volume (`CFBundleIdentifier`, `CFBundleShortVersionString`, falling back to `CFBundleVersion`, name = `CFBundleName` or the `.app` name), then `hdiutil detach <mount>` at once. Cannot mount / no app → `review` "Couldn't read the disk image" / "No app inside".
  - The result is cached by path + size + mtime (`installer-cache.json` in the app's data folder); the next scan does not mount again.
  - Installed app: looked up by bundle id among the `*.app` in `/Applications`, `/Applications/*/` and `~/Applications` (reading `Info.plist`). Versions compare numerically (`124.10 > 124.9`).
  - `safe` when **both**: the installed app is the **same or newer** version than the one in the DMG **and** the file has not been opened for ≥ N days (default 7; reference = `kMDItemLastUsedDate`, or the download date if never opened). Example reason: "Figma 124.3 installed (DMG has 124.1)".
  - `review`: not installed ("Postman isn't installed"), installed version older ("Installed Docker 4.36.0 is older than the installer (4.38.0)"), or installed but opened recently.
- Grouped by installed app (the app name in the DMG); a DMG whose app is not installed goes to "Not installed"; `.pkg` to the "Installer packages (.pkg)" group; unreadable DMGs to "Other disk images"; `keep` items to "In use".
- The "renamed → kept" rule does not apply to installers: installer names have no fixed default pattern.

### 5.8 Screenshots (trash, off by default)
- Folders: the macOS save location (`defaults read com.apple.screencapture location`, `~` expanded; the Desktop by default) **and always** `~/Desktop`; scanned once if they are the same. Regular files at the top level only; not recursive, no symlinks; dataless files skipped.
- Recognition: Spotlight `kMDItemIsScreenCapture = 1`, falling back to the default names of macOS in English and Vietnamese (compared after Unicode NFC normalization): `Screenshot …`, `Screen Shot …`, `Screen Recording …` and their Vietnamese counterparts (the exact list is `ScreenshotScanner.prefixes`), followed by a `YYYY-MM-DD` date. Extensions: `png`, `jpg`, `jpeg`, `heic`, `tiff`, `tif`, `mov`. `.mov` (screen recordings) only when `screenshots.includeRecordings` is on (on by default).
- Always `keep`: has a Finder tag; Spotlight says it is a screenshot but the name no longer follows the default pattern → "Renamed".
- Age = capture date (`kMDItemContentCreationDate`, falling back to the file's creation date). < N days (default 14, `screenshots.minAgeDays`) → **not listed**.
- ≥ N days and not opened again after capture (`kMDItemLastUsedDate` empty or no more than 1 minute after the capture) → `safe` "Taken 45 days ago, not opened since".
- Opened, last time ≥ N days ago → `review` "Last opened 30 days ago". Opened within < N days → `keep` "Opened recently".
- A Desktop synced by iCloud Desktop & Documents (the folder has `isUbiquitousItem`, or `~/Library/Mobile Documents/com~apple~CloudDocs/Desktop` exists) → every `safe` item on the Desktop becomes `review`, with the extra reason "Synced by iCloud: moving it to the Trash removes it on every device"; the page shows a warning banner and the confirmation sheet repeats it.
- Grouped by capture month. A row's detail has a QuickLook thumbnail (`QLThumbnailGenerator`, read-only).
- **Move to Trash automatically** (`screenshots.autoTrash`, **off** by default; Settings › Your files › Screenshots, turning it on needs the §8 confirmation). When on, automatic cleaning (§9) moves `safe` screenshots to the Trash (≥ N days, not opened again, not iCloud-synced, not tagged/renamed); `review`/`keep` never. The action stays `trash`, never `delete`. It only takes effect when automatic cleaning (Settings › Automatic) is on too and the Screenshots category is on; otherwise the settings row shows an orange hint ("Automatic cleaning is off…" / no effect until screenshot scanning is on). Dev build: the switch is locked and never runs.

## 6. Grouping by repo / folder

- Every category page has a **Group by** menu, next to the Safe / To review / Kept / All filter in a toolbar right above the first group: Repo / Folder / No grouping. Default: Repo for Git worktrees, Simulators, Sessions, Xcode build cache; Folder for Caches and Agent data. (Installers group by App and Screenshots by Month instead, §5.7, §5.8.)
- A repo group header shows: repo name (link opening the folder), current branch (mono chip), path, remote (normalized `git@github.com:o/r.git` → `github.com/o/r`, link opening the browser), "Reveal in Finder", the count and size of the rows shown under the current filter, tier badges (for the whole group). Items the filter hides are named under the rows ("Not shown here: 7 kept · 57.6 GB", with "Show all"). The group checkbox selects every selectable item in the group.
- Items that belong to no repo → the "No repo" group (by owning folder/app).

### 6.1 Interaction on a category page

- **Selecting and viewing details are separate**: a checkbox (of a row or a group) is the only way to select. Clicking the rest of a row opens/closes that item's detail panel, one panel at a time; the panel can select/deselect, reveal in Finder, copy the path. `keep` items still open their detail but have no Select button. The open panel and the sort order are remembered per category for the session.
- **Expand/collapse a group**: click the group header (outside the checkbox, links and buttons). The first 3 groups start open and the rest collapsed (kept-only context groups too; the single list of "No grouping" starts open), each keeping that start state when the list re-sorts; **Expand all** / **Collapse all** in the toolbar acts on every group shown. What you open or close stays that way for the page during the session.
- **Sort by column**: the items in each group are always sorted by one column (the group order does not change), and that column's header always shows the sort state. Default: Size, descending; Git worktrees (no size column) by Idle, longest first. Clicking another column sorts by it in its natural direction; clicking the current column again reverses it. Natural direction: descending for size, last used, idle; ascending for name, reason, safety (safe < to review < kept). Sorting is stable, empty values always last, strings compared like Finder.
- **Action bar**: right below the content; pinned to the bottom only when the content is taller than the window.
- **Sidebar**: by default as wide as the longest category name and the widest size need in the current language and font (at least 240pt). Drag its edge to resize between 200 and 380pt (remembered in `ui.sidebarWidth`); double-click the edge to go back to the fitting width.

### 6.2 Scanning state

- When Rescan is pressed (or on the first scan), every enabled category goes into a pending state; each leaves it when its scan is done. Progress = categories done / categories being scanned, shown as a progress bar in the header and the text "Scanning · N of M categories done".
- While scanning: the Rescan button is locked; "Clean N safe items" on the Overview is locked until every category is done; a category's action button is locked while that category is not done. Old numbers stay visible but dimmed, so the user knows they are about to change.
- When the scan is done: the selection keeps only items that are still in the new results.

### 6.3 Overview: live numbers and trends

- **Live free space**: while the main window is open, the app reads the free space of the startup disk every 5 seconds (real free space `volumeAvailableCapacity`, read-only, §9). The sidebar, the hero and the "Free space" card follow it, with a still LIVE dot (no animation, so an open window costs no CPU). The difference since the scan finished shows as "−1.2 GB since 09:48". Reading stops when the window closes.
- **Sample history**: every 15 minutes (while the window is open) and after every finished scan, the app writes a sample `{date, freeBytes, categoryValues?}` to `~/Library/Application Support/<bundle id>/trend.json`; 30 days are kept. The sample data used by tests and snapshots builds its history in memory and never writes to disk.
- **Free space chart**: 24 hours / 7 days / 30 days; a threshold line at `alerts.warnBelowGB`; cleanup markers from the history (grouped by minute). With fewer than 2 points it shows "Collecting samples".
  Hovering (or pressing and dragging) over the chart shows the nearest sample: a vertical line, a dot, and a tooltip with the time, the free space then, and the difference from now (green if there is more now, red if less). Near the right edge the tooltip flips to the left.
  Clicking a cleanup marker (its line or label) opens the **Cleanup history** sheet, scrolled to that cleanup and highlighted.
- **Cleanup history**: the card to the right of the chart shows the 2 most recent cleanups; clicking a line or "See all" opens the sheet. The sheet groups records by cleanup (same minute), newest first: time, manual/automatic, items done, space reclaimed; each record has its result, path, category, action, reason, size. Read-only; Esc or Close to leave.
- **Stacked bar in the hero**: the safe part split by category, each in its own category color (DESIGN §1); clicking a segment opens that category; the line "Free X → Y after cleaning".
- **Category cards**: a 14-day sparkline and trend (growing in the `review` color, shrinking in `safe`; under 1% counts as unchanged).
- **Changed**: FSEvents watches the root folders of the categories (CoreSimulator/Devices, ~/.npm, ms-playwright, DerivedData, ~/.claude/projects, the project folders); it only watches and never reads contents. When there are new writes after the scan, the card shows "Changed" and a Rescan button (rescanning only that category). Not flagged while that category is being scanned or cleaned.
- **Subtitle**: "6 categories", plus "N changed since the scan" (the subtitle then turns the `review` color). When the scan ran sits next to Rescan ("Scanned 12 min ago", exact time in its tooltip); past 30 minutes, or when a category has changed, it turns the `review` color. Hidden while a scan runs.
- **Category page header**: the subtitle holds only facts (count and size; worktrees: count and repos), so it fits a narrow window; where the page looks and how it cleans (e.g. "deleted with xcrun simctl delete") move to its tooltip, next to the page summary and banners that already say it. Next to Rescan, when that category was last read ("Scanned 12 min ago", exact time in its tooltip, `SweeperStore.scannedAt`, so a partial rescan dates only what it read), plus "changed since" when its folders were written to after that. It turns the `review` color past 30 minutes or once changed, and in a narrow window it hides before the title or subtitle is cut. Turning the category off forgets it. Hidden while the category is being scanned and before its first scan. The Running pages show "Updated N min ago" next to Refresh the same way.

## 7. Project folders (several)

- Stored as `projectFolders: [{ path, source: auto|manual, bookmark? }]`.
- **Suggestions** (onboarding and the "Find suggestions again from agent history" button), no TCC access needed:
  1. Collect `cwd` from `~/.claude/projects/*/*.jsonl` and `folder` from the `workspaceStorage` of Cursor/VS Code/Windsurf.
  2. Map each path to its main repo, take the repo's **parent folder**; count sessions per tool.
  3. Sort by number of sessions; the first entry is ticked and labelled SUGGESTED. Example on the development Mac: `~/Developer` — 45 repos, Claude Code 321, Cursor 57, Windsurf 3.
  4. No history → try `~/Developer`, `~/Projects`, `~/Code`, `~/src`, `~/dev`, `~/repos`, `~/GitHub`, `~/workspace`, `~/Sites`; only suggest one with ≥ 1 git repo. Show the reason when one is skipped (for example "~/Sites exists but holds no git repos, so it is not suggested.").
  5. Still nothing → empty state + "Choose projects folder…". **Never** scan the whole `$HOME` by itself.
- Folders are only accessed after the user presses Continue (macOS may ask for access to Desktop/Documents/Downloads/external drives). A folder on an external drive that is not connected → marked "not accessible", skipped when scanning, not removed from the list.
- A repo found under several folders counts once (compared by resolved path).

## 8. Confirming dangerous actions

There is no "Don't ask again" option. **Cancel** is always the default/focused button. Action buttons state the exact count and end with "…" when they open a sheet.

| Context | Sheet | Confirmation gate |
|---|---|---|
| Bulk clean (caches, sessions, worktrees…) | Screen 3 — grouped by consequence: "DELETED PERMANENTLY · REBUILT WHEN NEEDED", "MOVED TO TRASH · RESTORABLE" and "GIT WORKTREE REMOVE · IGNORED FILES ARE LOST" (with "Branch kept" or "Merged branch deleted", per "Also delete merged branches"), each with its size; under the title, in `safe`, an estimate of what it gives back: "You'll get back about X now, Y more when you empty the Trash" (the Trash part only when something goes to the Trash; the button stays "Clean X") | Confirm button |
| Shut down a running simulator | "Shut down <device>?" sheet: each device + UDID, "Used by", "Running apps" (with repo), "What happens" / "Not affected", the command `xcrun simctl shutdown <udid>` | Nobody holds it → confirm button. A tool still holds the device → **the checkbox "I understand <tool> is using this simulator"** unlocks the button. Cancel is the default; the Shut down button is not the default button |
| Delete simulators | Screen 13 — red: each device + UDID + repo, "Will be lost" / "Not affected", the command that will run | **The checkbox "I understand this simulator will be deleted permanently"** unlocks the button |
| Erase a simulator's data | "Erase <device>?" sheet — red: the device (runtime, UDID, repo, size), "Will be lost" (its installed apps and their data, keychain, settings) / "Not affected" (the device itself, code, the runtime, other simulators), the command `xcrun simctl erase <udid>` | **The checkbox "I understand the apps and data in this simulator are deleted permanently"** unlocks the button. Cancel is the default; Erase data is not the default button |
| Sensitive agent data (browser profiles…) | Screen 14 — orange: lists what it may hold (cookies, sign-in sessions, passwords) | **The checkbox "I understand the agent will have to sign in again"** |
| Turn on automatic cleaning | Screen 15 "Turn on automatic cleaning?": "Deletes for good" / "Never deleted automatically", 60-second notice | **The checkbox "I understand Agent Sweeper deletes these without asking each time"** unlocks the button (accent color) |
| Turn on automatic cleaning of Git worktrees or Simulators; turn on "Also delete merged branches" | Its own alert, "What happens" in red ("Clean git worktrees automatically?", "Clean simulators automatically?", "Also delete merged branches?") | **A checkbox** unlocks the button (danger color): "I understand git-ignored files such as .env are deleted too", "I understand deleted simulators cannot be restored", "I understand deleted local branches are gone for good" |
| Your files (installers, screenshots) | Screen 3, the "MOVED TO TRASH" group; iCloud-synced screenshots add a line warning that they are removed on every device | Confirm button |
| Turn on "Move to Trash automatically" (screenshots) | Alert "Move old screenshots to the Trash automatically?": only screenshots older than N days and never opened again; opened, iCloud-synced, tagged or renamed screenshots always wait for you; moved to the Trash, never deleted outright; 60-second notice | **The checkbox "I understand old screenshots go to the Trash without asking each time"** (the confirm button is in the accent color, not red) |

## 9. Automatic cleaning & disk alerts

**Automatic cleaning** (**off** by default, not in onboarding, only turned on in Settings › Automatic with a confirmation):
- Conditions (any of them): free space < X GB (default 30) · safe cleanup > Y GB (default 10) · a schedule (off by default; "Weekly, Sunday 02:00" or "Daily, 02:00", stored as `weekly:sun@02:00` / `daily@02:00`). A condition that is turned off is stored as `0` (the GB values) or no value (the schedule).
- Categories cleaned automatically by default: Caches & downloads ✓, Xcode build cache ✓, Git worktrees ✗, Simulators ✗ (only removed runtimes). Sessions, Agent data and Installers are **never** cleaned automatically (in the Executor and in the settings: a stored value that includes them is ignored). Screenshots are not part of the `autoClean.categories` list (a stored value that includes them is ignored); only their own switch `screenshots.autoTrash` (§5.8) brings them in.
- Only `safe` items with a `delete` action (and `gitWorktreeRemove`/`simctlDelete` if the user turned those on separately, with a confirmation). **Single exception**: `safe` screenshots with the `trash` action when `screenshots.autoTrash` is on — same schedule/conditions, same 60-second notice with "Cancel this time", same Executor (re-check: size/mtime unchanged, not opened since the scan), history `trigger: auto`. The notice says plainly that old screenshots go to the Trash.
- **60-second notice** through a notification with "Cancel this time" and "Preview"; the run starts only after 60 seconds, through the same Executor (each item checked again). A result notification follows ("View history"). History records `trigger: auto`. While the countdown runs, the menu bar shows a banner "Cleaning X automatically · in N seconds" with a "Cancel this time" button, then "Cleaning automatically…" while it runs.
- **No notice, no cleaning**: if the app has no notification permission (or notifications are fully off) the run stops and deletes nothing.
- **Turning automatic cleaning off** during the 60-second countdown cancels the pending run; the run also reads the switch again after the 60 seconds, before rescanning and deleting.
- The dev build never cleans automatically (the switch is locked). When a run goes through a dry-run Executor, the result notification reads "Dry run: would have cleaned X" and nothing changes on disk.

**Disk alerts** (on by default):
- Watches the chosen volumes (default: the startup disk + the volumes holding project folders; an empty `alerts.volumes` means this default). Checks every 15 minutes and on wake (`NSWorkspace.didWakeNotification`) using **real free space** (`volumeAvailableCapacity`, which matches Disk Utility and `df`). What macOS can free by itself (purgeable = `volumeAvailableCapacityForImportantUsage` − real free space) does not count as free; the sidebar shows a separate line "+X GB macOS can free" when it is ≥ 100 MB.
- Thresholds: warning < 30 GB (orange), critical < 10 GB (red). The menu bar icon changes color with the level, and the menu shows a banner ("<disk> is almost full" / "<disk> is critically low"; when automatic cleaning will act on it: "Automatic cleaning will run within minutes."); a notification is posted when a threshold is **crossed** (not repeated until free space is back above the threshold + 2 GB). Warning notification buttons: "Clean X" (when something is safe to clean) and "View details"; critical: "Open Agent Sweeper".
- With `alerts.enabled` off there are no notifications and the menu bar icon no longer changes color.
- Settings › Automatic shows a status box when a watched disk is below a threshold right now ("<disk> has X free right now, below the warning threshold.").

### 9.1 Updates (Sparkle)

- The app uses Sparkle 2. Single source: `https://sweeper.chind.app/appcast.xml` (`SUFeedURL` in Info.plist); the site's `/appcast.xml` route proxies, byte for byte, the `appcast.xml` asset of the latest GitHub release (`github.com/chindnguyen/agent-sweeper/releases/latest/download/appcast.xml`). Every release file is an asset of its GitHub release `v<x.y.z>`: `AgentSweeper-<v>.dmg`, `AgentSweeper-<v>.zip`, `SHA256SUMS.txt`, `appcast.xml`; `release.sh --publish` uploads them together to a draft and makes it public only once they are verified (docs/RELEASING.md). 1.0.0 was served from a Vercel Blob store and its feed has no GitHub asset; the site keeps serving that feed until a release carries one. The app sends nothing beyond the update check itself (Sparkle's system profile is off, §14). The feed route counts active installs from those checks: daily, monthly and per-version distinct counts (Redis HyperLogLog of a salted hash of IP address and user agent); it stores no IP address, hash or identifier. Turning off `updates.autoCheck` ("Check for updates automatically") stops the daily check.
- **Safety:** each DMG **and `appcast.xml` itself** are signed with EdDSA using a private key (the secret key only lives in the login Keychain of the release Mac, account `agent-sweeper`; the public key `SUPublicEDKey` is in Info.plist, from the build setting `SPARKLE_PUBLIC_ED_KEY`). Info.plist turns on `SURequireSignedFeed` (an appcast without a valid signature is ignored: no update offered, nothing downloaded) and `SUVerifyUpdateBeforeExtraction` (the DMG signature is checked before it is opened). Sparkle also refuses a build signed by another Developer ID team. `release.sh --publish` signs the appcast with `sign_update --account agent-sweeper` (the signature sits in a `sparkle-signatures` comment at the end of the file) and verifies it again with the app's public key; before publishing it downloads the live `appcast.xml` and stops if its signature does not match that key, and it refuses a version that is not newer than the latest release. Tried on the dev build: an appcast signed with another key, edited after signing, unsigned, or truncated → all refused, the app unchanged; a correct appcast with a wrongly signed DMG → not installed.
- Automatic check (`updates.autoCheck`, on by default) once a day through Sparkle's schedule; Sparkle does not ask for permission on first launch (the switch is in Settings). The dev build has no updater: no checks, no updates (unless run with `AGENT_SWEEPER_FEED_URL` for testing, dev build only; then the two switches drive Sparkle like in the release build).
- **Silent download, no window popping up mid-work**: "Download and install automatically when quitting" (`updates.autoInstall`, on by default; saved as soon as it changes like every other setting; locked while automatic checks are off) is Sparkle's `automaticallyDownloadsUpdates`. A scheduled check downloads the new version in the background, checks its signature and unpacks it; the app keeps the immediate-install block (`updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`), Sparkle shows nothing and installs when the user quits the app. When the update is ready: **one** notification per version ("Agent Sweeper X is ready to install", button "Install Update" → calls the block: installs then relaunches the app; clicking the notification body opens Sparkle's window). If the user ticks/unticks automatic download in Sparkle's window, the app's setting follows. Sparkle only downloads by itself when both "Check for updates automatically" and "Download and install automatically when quitting" are on (exactly as the switches show). A downloaded update **cannot be cancelled**: if the user turns the switch off after version X was downloaded, the settings row says "Agent Sweeper X is already downloaded and installs when you quit". At launch, a "ready to install" notification for a version ≤ the running one is withdrawn. A build installed with `./build.sh` carries a date-time build number like releases do, so Sparkle never treats an older release as "newer".
- Automatic download off: gentle reminders. When a scheduled check finds a new version the app announces it itself (a menu row + one notification per version, button "View Update"); Sparkle's window only opens by itself when Sparkle asks for `immediateFocus` (app just launched, Mac idle for a long time), or when the user clicks "Check Now", the menu row or the notification. The window has the English release notes from `docs/release-notes/<v>.md`, Install Update / Remind Me Later / Skip This Version.
- Menu bar: an emphasized row "Update to X…" when a new version is found (opens Sparkle's window), "Install Update (X)" when it is downloaded (installs now and relaunches). Settings › General: "Check for updates automatically" + "Check Now" (becomes "Install Update" when one is downloaded) + the result of the last check in the subtitle ("Once a day · version X", plus "up to date" or "last check failed"); "Download and install automatically when quitting".
- The landing page reads the latest GitHub release (version, DMG link, size, SHA-256 digest) through the GitHub API, so a release needs no redeploy. The app never reads it; updates only go through `appcast.xml`.

### 9.2 Growth watching

Read-only: no new action, no change to an item's `safety`/`action`, nothing extra cleaned automatically. The data never leaves the Mac.

- **Size ledger** (`<Application Support>/<bundle id>/ledger.json`): whenever a category **finishes measuring** (never using numbers still being measured), the size of each item (id → bytes) is recorded with the time. 30 days are kept; points in the last 48 hours are kept at most 1 per hour, older ones at most 1 per day (keeping the newest point of each slot). An item that disappears from the scan results is not counted as "shrinking".
- **Size is the space actually taken on disk** (`st_blocks × 512`, like `du`), big files included: a sparse file (for example `CompilationCache.noindex/…/data.v1` reporting 24 GB, taking 4 GB) is not inflated.
- **Big files**: while measuring an item, keep at most the 5 largest regular files taking ≥ `growth.bigFileGB` (default 2 GB), with path and mtime, and the item's 3 largest first-level subfolders. Only inside scanned items (no whole-disk scan, Downloads/Desktop untouched while Your files is off). File contents are never read.
- **Rules** (run after each category finishes measuring and after each free-space sample):
  - **Fast growth**: an item grows ≥ `growth.itemGB` (default 5 GB) over its lowest point in the last 24 hours; or a whole category grows ≥ 2 × `growth.itemGB`.
  - **New and heavy**: an item not yet in the ledger (with ≥ 1 finished measurement of its category in the ledger before it) that is ≥ `growth.itemGB`.
  - **Unusual for this item**: 24-hour growth ≥ 3 × the median daily growth of the previous 14 days and ≥ 2 GB; needs ≥ 7 days of data for that item.
  - **New big file**: a file ≥ the threshold not seen at the item's previous measurement (or grown by ≥ 1 GB).
  - **Disk drop**: free space of a watched disk drops ≥ 10 GB within 1 hour, or ≥ 10 GB within 24 hours. On a 1-hour drop: rescan right away the categories with new writes (FSEvents), at most once an hour, then name at most 2 items that grew the most in that window (only items that grew ≥ 0.5 GB); if none is found, say it is outside the folders Agent Sweeper watches. Cleaning by the app (history in that window) does not count.
- **Notifications** (`growth.enabled`, on by default; needs notification permission, otherwise only shown in the app): a **View** button (opens the category page, scrolls to and highlights the item; see "Opening an item" below) and **Ignore this item** (no notice for that item for 30 days, `growth.muted`). Big file: **Show in Finder**. At most 1 notification per item per 7 days; at most 2 growth notifications per day for the whole app; several findings in one pass merge into one ("3 items grew fast · most …"). Not sent while the disk is at a warning/critical level that was just announced (the disk notification already said it); the top grower is merged into that notification instead.
- **Weekly summary** (`growth.weekly`, off by default): Sunday 10:00 (the next launch if the Mac was off), only when ≥ 20 GB is safe to clean: "This week: X safe to clean · Y more than last week", buttons **Clean X…** (confirmation sheet, like the menu bar) and **Preview**.
- **In the app**: the "Fast growth" card on the Overview (at most the 4 items that grew the most in 7 days, only items that grew ≥ 1 GB; otherwise "Nothing grew much in the last 7 days."; items with a finding in `review`, a disk-drop line if any); a "+X / 24 h" label on the rows of items with a finding; the detail panel has a 30-day size chart, the largest subfolders, big files (Show in Finder); in the menu bar, one line under the hero when there are unseen findings. Turning `growth.enabled` off stops the notifications and hides the menu bar line; the Overview card, row labels and detail charts always show. Settings › Automatic has an "Ignored items · N items · Clear" row that empties `growth.muted`. A "Most growth (7 days)" sort is **not built yet**. Artboard `Growth.dc.html`.
- **Opening an item** (a Fast growth row on the Overview, the menu bar growth line, a notification's **View**): the item's category page opens with the filter set to All, the item's group opened (and showing all its rows when the item sits past the first ones), the item's detail panel open, the page scrolled so the row is in view, and the row highlighted for a few seconds. If the category has not listed the item yet (its scan is still running), the page says "<item> opens here when the scan finishes." and does all of this as soon as the scan lists it. An item the latest finished scan of its category no longer lists stays on the card (it is still growth of the last 7 days) with a status badge and does not open: **In Trash** or **Cleaned** when the history shows Agent Sweeper moved it to the Trash or cleaned it since its last measurement (matched by path; dry runs do not count), **Gone** when it was removed outside the app (its path no longer exists). A scan that could not read its list, or an item whose folder is still there (an unplugged project drive), shows no badge. The menu bar growth line opens the largest unseen item that is still there. The ledger keeps each item's path for this.
- **Performance**: no extra pass over the disk besides the rescan after a disk drop; measuring is at most 5% slower; `ledger.json` < 1 MB.

### 9.3 Sharing after a cleanup

Purpose: turn each big cleanup into a potential post. Nothing is sent unless the user clicks.

- **When**: a **manual** cleanup (window or menu bar) whose `done` total is ≥ **5 GB** and `share.prompt` is on. Automatic cleanups, simulator shutdowns and erases, and cleanups under 5 GB → the usual result banner. The dev build still shows it (marked "Dry run") to try the design.
- **While it runs**: as soon as the confirmation closes, a progress card takes the place of the result at the top of the Overview (and of a category page): items finished out of confirmed, cleaned / skipped / failed so far, bytes cleaned of the confirmed total, and the item being re-checked and cleaned. The Executor reports each item before and after it runs; the report only observes and cannot change or stop the run. When it returns the card becomes the usual result banner, or the card below. Every manual clean (any size) shows it.
- **"Reclaimed X GB" card** at the top of the Overview, in place of the result banner: items cleaned / skipped / failed, free space before → after, bar and chips per category (from `done` outcomes), the total since the app was first used (sum of `bytes` of `history.jsonl` entries with result `done`) and the number of cleanups. Closed with ×, or on its own 2 minutes after it is on screen (the wait only runs while the window shows the Overview, starts over when the mouse leaves the card and never ends while the mouse is over it); gone after the next finished scan (the rescan the clean itself starts does not count) or when the app quits. On a category page the usual result banner shows. Free space before is read right before the Executor runs, after right when it returns (startup volume); in a dry run "after" is before + the bytes the clean would have freed. Drawn as a tinted result panel, apart from the hero below it (DESIGN, artboard A). Cleaning from the menu bar: the menu has a "Reclaimed X GB · share" row until the next scan, which opens the window at the card (the row shows whenever the card is pending, since every manual clean runs through the window's confirmation).
- **Buttons**: **Share…** opens `NSSharingServicePicker` with the image + text; **Copy** copies the text (with the link); **Save Image…** saves a PNG through NSSavePanel. No button posts on the user's behalf; the app holds no social account.
- **Image** 1200 × 630 PNG, always dark, drawn with `ImageRenderer`: logo, "I just reclaimed" (or its Vietnamese copy), the GB number, bar + at most the 3 largest categories, `sweeper.chind.app`.
- **Text** in the app's language: the number, at most the 3 largest categories, the app name, the link `https://sweeper.chind.app/?ref=share`. **No** paths, repo/simulator names, Mac name, account or user id.
- **Rounding** (image, text, menu row): ≥ 10 GB rounds to whole GB; under 10 GB one decimal, without a trailing ".0" ("6.4 GB", "8 GB"). The card's own number uses the app's usual format.
- **Counted**: only `done` outcomes; simulator shutdowns never count. The total since the app was first used leaves shutdown lines out; cleanups are counted like the history sheet's runs (one per minute).
- **Off**: "Don't suggest sharing again" on the card, or the switch "Suggest sharing after a cleanup" (Settings › General, Safety group) → `share.prompt = false`.
- Artboard `ShareCard.dc.html`.

## 10. Menu bar

- Icon + the size safe to clean as a label (for example "30 GB"). Color: normal / orange (below the warning threshold) / red (critical).
- Menu (320pt wide): a banner when there is one (automatic-cleaning countdown with "Cancel this time", automatic cleaning running, or disk warning, §9), the total safe to clean + disk bar, a growth line when there are unseen findings (§9.2), each enabled category (count/size, opens its page; Installers and Screenshots too when they are on), "Clean N safe items…" (opens the screen-3 sheet; "Nothing safe to clean" when there is none), Open Agent Sweeper ⌘O, Rescan (with "Last HH:MM"), Open at login, Clean safe items automatically (turned on through the confirmation), "Update to X…" / "Install Update (X)" (only when there is a new version, §9.1), Settings… ⌘,, Quit ⌘Q, and the version number, which is a link to the changelog. In the dev build, "Open at login" says "dev build" and "Clean safe items automatically" says "off in dev build", both locked.
- The menu bar icon can be turned off (Settings › General) → the app runs like an ordinary Dock app.
- **Running in the background:** closing the window does not quit the app; periodic scans, disk checks, automatic cleaning and updates keep running, and the menu bar icon stays. The Dock icon follows the window: shown while the window is open, hidden when it closes (if the menu bar icon is off, the Dock icon is always shown and clicking it reopens the window). Only "Quit" stops the app. When macOS opens the app at login (onboarding done, menu bar icon on): it only appears in the menu bar, with no window and no Dock icon.
- **Open at login** uses `SMAppService.mainApp`. When the app has been moved or replaced, it registers itself again once for its new location (the path it last registered is kept in `loginItemBundlePath`), and only while open at login is on.

## 11. Onboarding (first run)

3 steps (screen 16, interactive):
1. **Language & appearance** — Language: Match system (default, saying what macOS uses) / Vietnamese / English. Appearance: Match system (default) / Dark / Light, with a preview. Changing a choice changes the onboarding at once.
2. **Project folders** — suggestions as in §7, several can be chosen, "Add folder…", a note about access; choose the categories to scan (default: the 6 agent categories). Below them "Your files · optional": Installers, Screenshots, **not ticked**, with a note that macOS will ask for access to Downloads/Desktop.
3. **Safety** — lists the commitments; 2 separate options: "Open at login" (on by default) and "Show icon in the menu bar" (on by default). **No** automatic cleaning option. Button "Start scanning".

## 12. Language & appearance

- Languages: `en`, `vi`. The default follows `Locale.preferredLanguages` (development Mac: `en-VN` → English). The user's choice overrides it; switching **needs no restart** (strings are looked up in the chosen language at render time). Every string is in the String Catalog `Localizable.xcstrings`.
- Numbers/sizes are formatted for the language in use (VI: `30,2 GB`; EN: `30.2 GB`) — with `ByteCountFormatter`/`FormatStyle` and the matching `Locale`.
- Appearance: Match system / Dark / Light (tokens in `docs/DESIGN.md`), in Settings and in the switch beside "Settings" at the bottom of the sidebar. The choice is applied to the whole app through `NSApp.appearance` (`nil` for Match system, never SwiftUI's `preferredColorScheme`, which does not hand a window back to the system once forced); Match system then follows SwiftUI's color scheme (`@Environment(\.colorScheme)`), so the app changes with macOS at once, also after switching back from Light or Dark.

## 13. Settings (UserDefaults keys)

**Saved as you change them**: Settings is a popup over the main window, with no Save/Discard button. Each change is written and takes effect at once (language/appearance, Login Item, automatic-cleaning timer, notification permission request); only the keys the user changed are written (changes made from the menu bar meanwhile are not overwritten). The §8 confirmations still ask before writing. **Rescanning** is collected and run **once when the popup closes** (close button, Esc, clicking outside), so typing a number does not start a scan per keystroke: changing the project folder list → full rescan; worktree thresholds (`worktreeIdleDays`, `worktreeMergedIdleDays`) → Git worktrees only; `staleDays` → Simulators, Sessions, Xcode build cache, Agent data; Installers / Screenshots options → that category; turning a category on → scan it; turning a category off → drop its results at once. Only categories still on when the popup closes are scanned. Other settings do not rescan. The menu bar and onboarding still write at once; turning on automatic cleaning from the menu bar opens the popup on the Automatic tab with the confirmation.

Settings › General also shows a locked row "Your data goes to the Trash · Always on" (only caches that rebuild themselves are deleted outright).

| Key | Type | Default |
|---|---|---|
| `language` | `system`/`en`/`vi` | `system` |
| `appearance` | `system`/`dark`/`light` | `system` |
| `projectFolders` | JSON array | from onboarding |
| `worktreeIdleDays` | Int | 7 (1–365 in Settings) |
| `worktreeMergedIdleDays` | Int | 3: merged and clean worktrees, days unused before they can be removed (1…`worktreeIdleDays`) |
| `staleDays` | Int | 30 (1–3650) |
| `enabledCategories` | [String] | the 6 agent categories (no `installers`, `screenshots`) |
| `deleteMergedBranches` | Bool | false (turning on needs a confirmation) |
| `launchAtLogin` | Bool | true (onboarding) — `SMAppService.mainApp` |
| `loginItemBundlePath` | String | — (the bundle path the Login Item was last registered for, §10; not shown in Settings) |
| `showMenuBarIcon` | Bool | true |
| `rescanIntervalHours` | Int | 6 (≥ 1; no control in Settings, only shown in the "Open at login" subtitle "rescans every N hours") |
| `autoClean.enabled` | Bool | false |
| `autoClean.freeBelowGB` | Int | 30 (≥ 1; `0` = condition off) |
| `autoClean.reclaimAboveGB` | Int | 10 (≥ 1; `0` = condition off) |
| `autoClean.schedule` | String? | nil (off); `weekly:sun@02:00` or `daily@02:00` |
| `autoClean.categories` | [String] | `["caches","build"]` |
| `autoClean.graceSeconds` | Int | 60 (never below 60; Settings only shows 60) |
| `alerts.enabled` | Bool | true |
| `alerts.warnBelowGB` / `alerts.criticalBelowGB` | Int | 30 / 10 (≥ 1) |
| `alerts.volumes` | [String] | startup disk + volumes holding project folders (empty = this default) |
| `onboardingCompleted` | Bool | false |
| `ui.sidebarWidth` | Double | 0 = fit the content (at least 240); a dragged width is kept between 200 and 380 |
| `installers.staleDays` | Int | 7 (installer not opened for N days; 1–3650) |
| `installers.includePkg` | Bool | true (lists `.pkg`/`.mpkg`, always `review`) |
| `screenshots.minAgeDays` | Int | 14 (newer screenshots are not listed; 1–3650) |
| `screenshots.includeRecordings` | Bool | true |
| `screenshots.autoTrash` | Bool | false (turning on needs a confirmation; only takes effect with `autoClean.enabled` and `screenshots` in `enabledCategories`) |
| `updates.autoCheck` | Bool | true (the dev build never checks by itself) |
| `updates.autoInstall` | Bool | true: download in the background, install when quitting (§9.1) |
| `updates.notifiedAvailable` / `updates.notifiedReady` | String | — (the last version each update notification was posted for: one notice per version, §9.1) |
| `updates.lastCheck` | Date | — (Sparkle's last successful check; diagnostics only) |
| `growth.enabled` | Bool | true: growth notifications and the menu bar line (§9.2); the Overview card and row labels always show |
| `growth.itemGB` | Int | 5 (GB / 24 hours for one item; twice that for a category; ≥ 1) |
| `growth.bigFileGB` | Int | 2 (≥ 1) |
| `growth.weekly` | Bool | false |
| `growth.muted` | [String: Date] | {} (item id → ignored until that date) |
| `share.prompt` | Bool | true: sharing card after a manual cleanup ≥ 5 GB (§9.3); "Don't suggest sharing again" on the card turns it off |

Changing `worktreeIdleDays`, `worktreeMergedIdleDays` or `staleDays` in the Settings popup rescans, when the popup closes, exactly the categories that use that threshold (see "Saved as you change them"); no change, no scan.

Turning Installers/Screenshots on = adding `installers`/`screenshots` to `enabledCategories` (Settings › Your files, the category page while it is off, or onboarding). `--scan-json` only scans these 2 categories when they are named in `--categories`.

## 14. Out of scope

Installers and Screenshots (§5.7, §5.8) do **not** scan: subfolders of Downloads/Desktop, `.zip`/`.xip`/`.iso` files, photos in Photos, renamed screenshots, other downloads. Not cleaned: large AI models (Ollama models are only listed as `review`, with no per-model suggestion), Docker images, volumes and stopped containers (stopping **running** containers by hand is planned in §15), Xcode Archives/iOS DeviceSupport, the Trash. No cloud sync, no telemetry from the app (the update check is counted as described in §9.1).

## 15. Running processes & battery

Purpose: the disk categories (§5) clean what agents leave **on disk**; this group finds what they leave **running**: Claude Code sessions nobody returns to, tasks stuck waiting forever, MCP servers started once per session and never stopped, dev servers and Docker stacks left up for days. These hold RAM, keep the CPU and Wi-Fi from resting and drain the battery. Rule number 1 still applies: stopping a process deletes nothing on disk, but it can end work in progress, so the group is **manual only** and most items are `review`.

Typical picture (the shape the tests reproduce with made-up names): over a dozen Claude Code sessions started by an agent app, most of a day old, at 0 % CPU and a few hundred MB each; one MCP server started once per session, so a dozen copies of it, plus a couple of copies of a few others; a dev server and a static file server left listening by an agent; several Docker stacks (for example local Supabase) running for a day or two; simulators left Booted; an agent app holding a sleep assertion for most of the day.

### 15.1 Sources (read-only, one snapshot per pass)

- Processes: `ps -axww -o pid=,ppid=,pgid=,uid=,lstart=,stat=,time=,rss=,tty=,args=` (current user's processes only; `tty` tells whether a process has a controlling terminal); exact start time and working directory through `proc_pidinfo` (`PROC_PIDTBSDINFO`, `PROC_PIDVNODEPATHINFO`); CPU time from `ps` (`time`). Memory is the physical footprint (`proc_pid_rusage`, `ri_phys_footprint`), the figure of Activity Monitor's Memory column, which counts compressed and swapped pages; `rss` from `ps` is used only when it cannot be read (under memory pressure most of a large process is not resident). "RSS" below means this figure. A node process that renamed itself (`node (vitest 3)`) keeps only that name: `ps` may print what follows it in memory, which can be its environment.
- Listening ports: `lsof -nP -a -u <uid> -iTCP -sTCP:LISTEN -F pn`.
- Sleep blockers: `pmset -g assertions` (per-process assertions with their age).
- launchd jobs: `launchctl list` (pids only), so that apps and launchd jobs, which also have ppid 1, are never taken for orphans.
- Docker: only when a Docker socket exists (Docker Desktop `~/.docker/run/docker.sock` or `/var/run/docker.sock`; OrbStack `~/.orbstack/run/docker.sock`; Colima `~/.colima/default/docker.sock`) and a `docker` CLI is installed, and `docker -H unix://<that socket> ps --format '{{json .}}' --no-trunc` answers within 5 s. The socket found is always named with `-H` (`DOCKER_HOST` and `DOCKER_CONTEXT` are removed from the environment), so a remote host or context is never used. A socket that refuses the connection (a file left by a runtime that crashed) → the next one is tried. `docker -H … inspect` (same 5 s timeout) then reads only id, name, image, state, start time and labels (never the environment or mounts). The app **never starts** Docker Desktop, a VM or the daemon. No socket, no CLI or every socket refusing → the page shows "Docker is not running" (that is good news, not an error); no answer within 5 s, or an answer that cannot be read → "Docker did not answer" (never "nothing running").
- Power source: `IOPSCopyPowerSourcesInfo` and `IOPSNotificationCreateRunLoopSource` (§15.5).
- **Process identity** is `(pid, start time)`, never the pid alone (pids are reused). Progress is judged from the **CPU time delta** between two snapshots kept in memory (not written to disk).
- **Agent ancestry**: follow `ppid` up to a recognized agent, with the same recognizer as simulator clients (§5.2): Claude desktop app (including `Claude.app/Contents/Helpers/disclaimer` children), Claude Code CLI (`claude`, including `~/Library/Application Support/Claude/claude-code*/…/claude`), Codex, Cursor, VS Code, Windsurf. Editors (Cursor, VS Code, Windsurf) count as agents only through their agent processes (an agent CLI or the agent extension's process); what the user runs in an editor's built-in terminal, below the terminal's shell, has **no** agent ancestry, and neither do the editor's own helpers (language servers, extension host).
- **Orphan**: a process whose **own** parent is `launchd` (ppid 1) and which is not a launchd job (its pid is not in `launchctl list`), not inside an `.app`/`.appex`/`.framework` bundle (except the `python3` of python.org and Homebrew, which runs from `Python.framework/…/Python.app/Contents/MacOS/Python` and counts as a command-line tool, unless that framework is itself inside another bundle or it runs IDLE) and not under `/System`, `/usr/libexec`, `/usr/sbin` or `/Library/Apple` (every app and launchd job also has ppid 1); and which matches an agent pattern (an MCP command, a dev server whose cwd is in a project folder, a worktree or `/private/tmp/claude-*`), or is a **spinning orphan**. A process with neither agent ancestry nor this orphan match is **not listed at all**.
- **Spinning orphan**: an orphan as above (own ppid 1, not a launchd job, not in a bundle or a system folder) for which **all** of these also hold: current user; no controlling terminal; a command-line tool whose cwd, executable or an argument is in a temporary folder (`$TMPDIR`, `/private/var/folders/*/T`, `/tmp`, `/private/tmp`), a project folder or a worktree; and it has used ≥ 80 % of one core on average for ≥ 30 minutes (measured across snapshots of this run, never guessed from the start time alone). Typical case: an `ffmpeg`, compiler or test runner an agent started that kept running after its session ended. A tool started through a shell (`sh -c "ffmpeg … && …"`) whose shell outlived the agent counts too: its parent is not launchd but a chain of at most 4 shells of the current user with no terminal, each started with `-c` (never a login shell such as `-zsh` or an interactive `-i` one: those are the user's), the topmost an orphan as above; their cwd and arguments count for the folder test. Its reason says "its agent has exited" instead of "its parent has exited", and the row adds "Started through a shell that is still waiting for it". Only the tool is stopped, never the shell: the shell then goes on with what follows the tool in its command (a next `;` or `||` step, the next turn of a loop), and a tool started again that way comes back as a new row once it has spun for 30 minutes. A spinning process that is itself a shell is listed but cannot be stopped (the Executor never stops a shell).
- **Test runner left behind**: vitest, jest, mocha, ava, pytest or `playwright test`, recognized by the program and the script it runs or by the name node gives itself, never by other arguments; current user, no controlling terminal, working directory in a temporary folder, a project folder or a worktree. CPU use does not matter: on a busy Mac a stuck worker gets little of it while its memory grows. Two cases:
  - a **worker** (`node (vitest 3)`, `jest-worker`, `tinypool`, Playwright's worker process) that is itself an orphan as above, for ≥ 5 minutes since it started: its run has ended, for example the main process was killed without its workers;
  - a **run** whose agent has exited (an orphan, or under launchers that are, as for dev servers in §15.2 d), started ≥ 30 minutes ago, with the workers below it.
  A run under a live agent or terminal, and its workers, are never listed this way.
- **Secrets**: command lines are shown with values masked after `--header`, `Authorization`, `Bearer`, `token=`, `key=`, `--password` and similar; the environment of other processes is never read. The history masks the same way.

### 15.2 Groups & classification

**a) Agent sessions** — a Claude Code (or other agent CLI) process started by an agent app or a terminal. Per session: agent, started, cwd → repo/worktree, CPU time, RSS of the whole process group (session + MCP servers + tasks), number of child processes, ports held.
- Last activity = newest of: CPU time increase between snapshots, mtime of its transcript in `~/.claude/projects` (§5.5) when the session can be matched to it (by cwd + start time, §15.8; not matched → "activity unknown", never "idle").
- Active within `processes.idleHours` (default 6) → `keep` ("Active 12 min ago").
- Otherwise → `review` ("No activity for 18 h · 340 MB · 6 child processes"). Never `safe`: the app cannot know whether the user will come back to the session.
- **Open in its app**: a session row offers a link that brings the session up in the app that holds it (it only opens it; nothing is sent):
  - held by Claude Desktop → `claude://code/continue?session=local_<id>`. The Claude Code session id is the name of the transcript the session was matched to; Claude Desktop's own list `~/Library/Application Support/Claude/claude-code-sessions/*/*/local_<id>.json` (regular files ≤ 4 MB written in the last 30 days; only `sessionId`, `cliSessionId`, `title`, `cwd`, `lastActivityAt` and `isArchived` are used) maps it to Desktop's `local_` id, and its `title` (masked like a command line) becomes the row's name. The entry's `cwd` must be the process's (folders compare with `/private/tmp`, `/private/var` and `/private/etc` read as `/tmp`, `/var`, `/etc`, and without a trailing slash; other symlinks are not followed). Two files for one CLI session → the newest. A session Desktop brought back writes to an old transcript, so none matches: then (only for a session no transcript matched), when it is the only Desktop-held session without a link in its folder, it is the only Desktop session of that folder active since the process started, or whose file was written within a minute before to 5 minutes after the process started (Desktop rewrites it when it reopens a session, without moving `lastActivityAt`); or, when the process started within 2 minutes of Claude Desktop itself (Desktop reopens its sessions at launch), the folder's only Desktop session, else its most recently active one. A tie → no link. A file that is not whole JSON (being written) is read again at the next listing. Otherwise, archived or not in the list → no link.
  - held by Cursor (Claude Code extension) → `cursor://anthropic.claude-code/open?session=<uuid>`, with the matched transcript's id or else the UUID the process was started with (`--resume`, `--session-id`). VS Code is left out until its route is checked.
  - in a terminal → no link (no app can bring that terminal back).
  - Only ids of the expected shape are used (`local_[A-Za-z0-9-]{1,64}`, a UUID), and only `claude` and `cursor` links are opened. The environment of the process (which holds Desktop's session id but also sign-in tokens) is never read.

**b) Stuck tasks** — descendants of a session that are commands (not MCP servers, not dev servers):
- **Waiting for input**: a pager or editor (`less`, `more`, `vim`, `nano`, `vi`), a password prompt (`ssh`, `sudo`, `gpg`), an `npx` install prompt, or a process blocked reading a terminal → `review` ("Waiting for input · less").
- **No progress**: CPU time unchanged for ≥ `processes.stuckMinutes` (default 30) and not a known long runner (watch mode, dev server) → `review` ("No progress for 2 h").
- **Spinning**: ≥ 80 % of one core on average over ≥ 10 minutes → `review` ("Using a full CPU core for 25 min"), with a banner; on battery also a notification (§15.5).
- **Spinning orphan** (§15.1): listed with the stuck tasks → always `review`, never `safe` (the app cannot tell a leftover from a long job the user started on purpose): "Using a full CPU core for 2 h · its parent has exited · started in a temporary folder" ("its agent has exited" when it was started through a shell, §15.1). It stops being listed as soon as its CPU use drops under the threshold. Same banner and battery notification as a spinning task. Stopping it is `processTerminate` with process scope only (never its group), behind the confirmation sheet; the identity re-check (invariant 14) also requires that it still matches every condition above.

- **Test runner left behind** (§15.1): one row per process, always `review`, never `safe`, since a run started on purpose in the background looks the same: "Left over from a vitest run that has ended · started 2 h ago" for a worker without its run, "vitest left running after its agent exited · started 2 h ago" for a run and its workers. Process scope only, re-checked like the other rows. It takes precedence over the dev server and spinning-orphan rows. On the Overview, all rows of one runner are one row.

**c) MCP servers** — matched by command (`mcp-remote`, `*-mcp`, `@modelcontextprotocol/*`, `mcp-proxy*`, `uvx …mcp…`) or as a stdio child of an agent; grouped by normalized command (package + server URL, secrets masked), with the count ("example-mcp · 12 copies · 300 MB").
- Agent ancestor gone (orphan) → `safe` ("Its agent session has ended").
- Under a session that is `review` and can be stopped → `keep`, badge "With session" ("Stops with its session"): it goes when the session is stopped on Sessions & tasks, so it is not counted as something to review here. Under a session an app holds (no stop) → `keep`, "Used by a live session".
- Under an active session → `keep` ("Used by a live session"): stopping it would take tools away from a live session. A row under a session names the session's folder ("session in demo-app"), since the session itself is on the Sessions page.
- Directly under a running agent app, one copy → `keep` ("Started by Claude").
- Several copies of the same server directly under the same agent app (the app reconnected a connector without ending the old copy) → **one row for all of them**, `review`, with no stop: "3 copies held by Claude · Quit and reopen Claude to clear the extra copies". `ps` cannot tell which copy serves a chat that is still open (they share one parent), so none is stopped from here. The row holds the RAM and CPU of every copy and stands on the oldest one. When such rows are the only ones to review, the page summary says "N servers have extra copies held by <app>", "Up to X RAM back after reopening <app>" and "Quit and reopen <app>" instead of "Nothing to do", with a **Quit and reopen <app>…** button (only for a known agent app: Claude, Cursor, Windsurf, by bundle id; not VS Code, whose name also covers Insiders). After a confirmation that says its chats and sessions stop and come back and that a task in progress is interrupted, the app is asked to quit as with ⌘Q (`NSRunningApplication.terminate`, never a signal or a forced quit). If it has not quit within 30 s (it asked the user, or refused) it is left alone and not reopened; otherwise it is opened again and the page is read again a few seconds later. The dev build never quits it, even with real actions in a fake HOME. Not while a stop is running or its sheet is open. Nothing is written to the history; a page where every row is kept says "N processes running, all in use". Like sessions held by an app, these rows count in the "Running now" card, the menu line and the battery reminder (§15.5).
- Claude Code's own CLI may run from a bundle (`…/Application Support/Claude/claude-code…/claude.app/Contents/MacOS/claude`): that process is a session held by the app, never the app itself, so the MCP servers each session starts belong to that session.
- A proxy to a remote server is named by its host too ("mcp-remote · mcp.example.com").

**d) Dev servers** — a process listening on a TCP port with agent ancestry, or an orphan whose cwd is in a project folder, a worktree or `/private/tmp/claude-*`. Shows port, command, cwd → repo/worktree, age. A listener whose own parent is not launchd counts as an orphan's (`npm run dev` left behind: npm is the orphan, its child listens) only when every process between it and launchd is a package runner (`npm`, `npx`, `pnpm`, `yarn`, `bun`, `bunx`, `deno`, `turbo`, `concurrently`, `nodemon`, `env`, `uv`, `uvx`, `go`, `cargo`; `node` only when its script is a package manager or dev tool by name: `npm-cli`, `npx-cli`, `pnpm`, `yarn`, `turbo`, `concurrently`, `nodemon`, `next`, `vite`, `nuxt`, `astro`, `webpack`, `tsx`, `ts-node`…), a reloader running the same command as the listener (`python3 manage.py runserver`) or a shell that runs a command, of the current user, with no terminal; the row is then the topmost of them. A tmux or screen server, a process manager (pm2, `forever`), an interactive or login shell or anything else on the way means no row: the user started those.
- cwd folder gone (for example a removed worktree) → `safe` ("Its folder is gone · port 3000").
- Orphan or under a `review` session → `review` ("Left running by Claude Code · port 3000 · 21 h").
- Under an active session → `keep`.

**e) Docker stacks** — running containers grouped by `com.docker.compose.project` (or the Supabase CLI project label `com.supabase.cli.project`; containers without it named `supabase_<service>_<project_id>`), tied to a repo/worktree by `com.docker.compose.project.working_dir` when present, or by `project_id` in `supabase/config.toml` of the repos in the project folders (read only when it is a regular file of at most 64 KB; the id is cleaned up as the Supabase CLI does: other characters than letters, digits and `_.-` → `_`, leading `_.-` dropped, 40 characters at most). Only stacks tied to a project folder (§7) or a worktree are listed, or whose working directory is gone and was inside one; a stack the user runs from anywhere else (another folder, a dev container's `/workspaces/…`, a VM) is not listed. When the containers of one project come from several folders, only the folders inside a project folder or worktree count.
- Working directory gone → `safe` ("Project folder is gone · 8 containers"), only when every container of the stack comes from a folder inside a project folder or worktree and all of those folders are gone; a container with no folder label or from a folder elsewhere keeps the stack `review`.
- On a drive that is not connected, or unreadable → `review` ("Project folder can't be checked (drive not connected?) · 8 containers"), never `safe`.
- Otherwise → `review` ("Running 2 days · tied to my-app"). A Supabase project whose `project_id` is in two repos is listed but tied to neither. Containers that belong to no recognizable project are not listed. Stopped containers, images and volumes are never listed (§14).

**f) Sleep blockers** — read-only list from `pmset -g assertions` (`PreventUserIdleSystemSleep`, `NoIdleSleepAssertion`, `PreventSystemSleep`) held by agent apps and their children, with how long they have been held; simulator audio assertions are attributed to the running simulator. No action: a hint such as "Claude has kept the Mac awake for 22 h · quit Claude to release it".

Running simulators stay on the Simulators page (§5.2, unchanged); the Running overview counts them and links there.

### 15.3 Actions

| Action | Used for | How | Undo |
|---|---|---|---|
| `processTerminate(pid, start, scope)` | Sessions (scope: their process group), tasks, MCP servers, dev servers (scope: the process) | `SIGTERM`; wait 10 s; still alive → result "Still running" and the row offers **Force stop…** | Nothing is deleted on disk; the agent or tool can start it again |
| `processKill(pid, start, scope)` | Only after `processTerminate` left it running | `SIGKILL`, behind the checkbox "I understand unsaved work in this process is lost" | Same as above |
| `dockerStop(ids)` | Docker stacks | `docker stop <id>…` (default grace period) | `docker start` / `supabase start`; volumes and data are kept |

Safety invariants for these actions: §4, invariants 14–21 (unit tested). A process that ended before the signal is skipped ("No longer running"); `dockerStop` stops only the listed containers the re-check still finds running, through the socket that listed them. The history `path` of a process is `pid <pid> · <masked command>`, of a stack `docker · <project>`. Signals are `kill(2)`/`killpg(2)` (`SystemSignaler`); the dev build's dry run swaps in a recorder (`DryRunSignaler`). Because the re-check takes seconds (`ps`, `lsof`…), the pid is read once more right before the signal (same start time to the millisecond, not a zombie, same process group) and skipped if anything differs. A process stopped in state `T` gets `SIGCONT` right after `SIGTERM` so the signal is delivered. A group stop counts as done only once no process is left in the group. The re-check compares the reason's kind (`noActivity`, `sessionEnded`…), not its numbers, and runs with the app's live activity ledger. `kill`, `pkill` and `killall` are refused in any case and through a launcher or shell (`env kill`, `sh -c "kill …"`). A stopped process's memory is never counted as disk freed (clean report, history run total, share card).

### 15.4 Interface

- Sidebar group **Free up RAM & energy** (shown while `processes.enabled` is on), with the RAM held by `safe`/`review` processes, with pages: Sessions & tasks, MCP servers, Dev servers, Docker; each page shows how many it lists (sessions, MCP rows, dev servers, stacks), kept ones included. Rows grouped by agent session, then by repo; every row says why it is listed. Sleep blockers sit in the Overview card. Each page: filter (Safe / To review / Keep / All), group by session, repo or none, a page summary (§5 page header), group cards with the columns Process, CPU 1 h (CPU time over the last hour, see below), RAM and Safety, and a bar "N selected · ≈ X RAM · Stop N processes…". Kept rows are listed for context and cannot be selected. A stop that leaves processes running shows a banner with **Force stop N…**. Docker is read only when the Docker page opens, on its Refresh and after a Docker stop, never by the 10 s refresh or a scan, until the open question in §15.8 is settled. The sheet counts, names and frees ports only for what the stop reaches (invariant 17): a session's process group, or the session process alone when it stops with process scope; descendants outside the group are listed apart as "N child processes keep running". A selected row in a selected session's process group is stopped by the session's group signal, not separately or before it (ending a task first could wake the agent). 
- Overview card **"Running now"**: RAM held by `safe`/`review` items, number of processes, CPU over the last hour, booted simulators, sleep blockers; at most 4 rows sorted by impact (below), then CPU over the last hour, then RAM. Layout: one summary row of 4 columns holding only the figures that apply (RAM, processes and CPU when processes can be stopped, Docker stacks, booted simulators), then the rows below it; the "Left running" label shows only when processes or Docker stacks can be stopped. Each row shows an **impact** level, the higher of CPU over the last hour (Medium from 1 min, High from 10 min, Heavy from 20 min) and RAM (Medium from 250 MB, High from 1.5 GB, Heavy from 4 GB), otherwise Light; no figure at all shows "—". Rows group what belongs together: all Docker stacks in one row, an agent's sessions in one row, copies of one MCP server in one row; rows a listed session started are counted inside it. A row opens its Running page. Shown while `processes.enabled` is on and something can be stopped or a sleep blocker is held.
- **CPU over the last hour**: the activity ledger keeps CPU samples (at least a minute apart) for an hour. A process younger than an hour counts its whole CPU time. An older one counts from the newest sample at least an hour old, scaled to one hour (background reads are 15 minutes apart); until the app has watched it for 50 minutes it shows "—" and the card ranks by RAM. Docker stacks have no CPU figure, and stacks last read more than an hour ago are left out of the card and the menu line (the Docker page shows its own age).
- Confirmation sheet "Stop N processes?" (§8): what stops, the child processes that stop with it, ports freed; "Not affected: files on disk, the agent's transcript". A session active within the last hour adds the checkbox "I understand <agent> may lose a task in progress". Docker: "Stop N containers?" with "Volumes and data are kept". Cancel is the default button.
- Menu bar: one line "Left running · 2.1 GB RAM · 23 processes" when `safe`/`review` items exist, followed by the card's first 3 rows (impact, name, RAM); a row opens its Running page.
- `--scan-json --categories processes` lists the items read-only (masked commands): one snapshot (so no stuck or spinning task, which needs CPU deltas), `bytes` = RSS, Docker unless `--no-docker`, nothing read while `processes.enabled` is off. `processes` is a `Category` outside the agent and file categories: never in `enabledCategories`, onboarding or automatic cleaning, and not scanned by `ScanEngine`.

### 15.5 Battery mode

- On switching to battery power (and every `battery.recheckMinutes`, default 30, while on battery): take a snapshot. If any of these holds — a spinning task, a Docker stack listed, an unheld Booted simulator, ≥ 1 GB RAM in `safe`/`review` processes, a sleep blocker held > 2 h — post **one** notification: "On battery: 2 simulators, 5 Docker stacks and 3 dev servers still running", button **Review…** (opens the Running page). It never stops anything.
- At most one notification per unplug and per 2 hours; nothing on AC power. `battery.alerts` (on by default; read-only).
- Built: the power source is watched with `IOPSNotificationCreateRunLoopSource`. The check reads processes only: Docker is never asked in the background, and a stack counts only from the Docker page's last read, when it is less than an hour old. Rows a listed session started count inside it. The notice lists unheld booted simulators, Docker stacks, tasks using a full CPU core, dev servers, agent sessions and MCP servers, the RAM they hold and the longest sleep blocker. Tasks outside a listed session count too. **Review…** opens the Running page that holds most of it, the Simulators page when only simulators were found, or the Overview for a sleep blocker alone. Unheld simulators come from the last scan of the Simulators category and count only when it is less than an hour old (`SweeperStore.scannedAt`). Starting the app on battery is not an unplug: only the rechecks run. The time of the last notice is kept across launches (`battery.lastPost`), and nothing is posted before onboarding ends. The Settings section **Battery** is shown.
- The app does not estimate battery minutes or mAh: it ranks by CPU time and RSS, which it can measure.

### 15.5a Memory warning

- After every read, two kinds of groups are measured: the commands below one listed session (without the session itself and its MCP servers), and everything left behind by one test runner (§15.1). A group that holds at least a quarter of the Mac's memory, and never less than 4 GB, is heavy.
- Sessions & tasks shows a warning banner per heavy group: "vitest holds 41 GB of RAM · 10 processes · demo-app. Left running after its agent or its test run ended." For a session that is still open it says the group may still be working; that warning adds no row and no way to stop it.
- One notification per group, with **Review…** (opens Sessions & tasks): at once for what was left behind, after 10 minutes over the limit for an open session's commands. Not again until the group is gone or back under the limit, and at most every 2 hours for the same one. `processes.memoryAlerts` (on by default) turns off the notification only. The limits are kept in memory, so they start again with the app.
- It never stops anything. Between scans, processes are read every 15 minutes (§15.6), so a warning can come that much later.

### 15.6 Performance

- Snapshot on each scan, on a power source change, every 10 s only while a Running page is visible, otherwise with the disk check (every 15 minutes, §9). `ps` + `lsof` + `pmset` stay under 300 ms; Docker only when its socket exists. Docker is asked only when the user acts: the Docker page opening, its Refresh, and the re-check of a Docker stop. The 10 s timer, scans, power source changes, battery rechecks (§15.5) and the disk check never ask Docker; they keep the last Docker answer. So the app never asks Docker on its own and cannot keep a resting VM awake (see §15.8). The group must not become a battery drain itself.

### 15.7 Settings

In their own Settings tab, **Running** (hidden until the group ships). The numbers are clamped to their range when written and when read; battery alerts do nothing while `processes.enabled` is off (the switch says so). Turning `battery.alerts` on asks macOS for notification permission, like disk alerts.

| Key | Type | Default |
|---|---|---|
| `processes.enabled` | Bool | `true` |
| `processes.idleHours` | Int (1–72) | `6` |
| `processes.stuckMinutes` | Int (5–240) | `30` |
| `processes.memoryAlerts` | Bool | `true` |
| `battery.alerts` | Bool | `true` |
| `battery.recheckMinutes` | Int (10–120) | `30` |

### 15.8 Decisions and open questions

Settled (20/12/2026):

- **Matching a Claude Code process to its transcript** (`--args-from-env` hides the session id from `ps`): by working directory + start time. The transcript folder of the cwd (`~/.claude/projects/<encoded cwd>/`) whose transcript starts closest after the process start time is the match; two candidates equally close, or none within a few minutes → "activity unknown" (never "idle").
- **Duplicated MCP servers under a live agent app**: one row to review with no stop, as above (21/12/2026); only orphans are `safe`.
- **Supabase CLI stacks**: tied to a repo through `project_id` in `supabase/config.toml` of the repos in the project folders (§7); the labels are checked with `docker inspect` (read-only) before building.
- **Sessions held by Claude Desktop**: until it is known how Claude Desktop shows a session whose process was stopped, `processTerminate` is only offered for sessions started from a terminal and for orphans; a session held by an agent app is listed with a hint ("Close it in <app> to end it": quitting the app would only reopen it) and no stop button. When such sessions are the only ones to review, the page summary says "N sessions to review run in <app>" and "Close them in their app" instead of "Nothing to do".

Still open:

- How real stops are tested when invariant 21 refuses them even with the real-actions flag (proposal: `tools/demo-processes.sh` starts look-alike processes, and a dev-only flag allows signals to descendants of that script only).
- Which Docker sockets are read: Docker Desktop only, or also OrbStack and Colima.
- Whether `docker ps` wakes a VM that is asleep (Docker Desktop's Resource Saver, OrbStack's idle VM): to be checked on a Mac. What is known so far (20/12/2026):
  - Docker's documentation says commands that do not run containers (listing images or volumes) "don't necessarily" make Docker Desktop leave Resource Saver; leaving it takes about 3–10 s. It does not name `docker ps`.
  - A test on a Mac could not settle it: the runtime never went idle there.
  - Any client that asks Docker more often than the Resource Saver timeout (default 5 minutes) keeps the VM from sleeping, because every request counts as activity. The app only asks Docker when the user acts (§15.6), so it never holds the VM awake. Whether one of those reads wakes a sleeping VM still depends on this question.
  - If `docker ps` does wake the VM: opening the Docker page may take a few seconds longer, and a read that times out right after a wake (3–10 s is longer than the 5 s timeout) is tried once more before the page says "Docker did not answer".
- `processes.enabled` on by default means the app reads the command line of the user's processes after an update: the privacy page of the guide says so; whether to ask in onboarding instead.
