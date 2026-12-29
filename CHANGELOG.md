# Changelog

All notable changes to Agent Sweeper are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.2.4] - 2026-12-29

Full release notes: [docs/release-notes/1.2.4.md](docs/release-notes/1.2.4.md).

### Fixed

- First run: the setup steps now scroll, and Back and Continue stay in view. Before, with several project folders found or added, the Folders step was taller than its window and Continue could not be reached.
- Scan: the app no longer quits when a git worktree's branch changed more than about 4,000 files.
- Scanning and cleaning: a command that does not stop when its time is up, or that leaves another program running behind it, no longer makes the app wait forever. This could happen with a git repo on a network drive that stopped answering. A git worktree whose changes or unpushed commits could not be read in time is kept, and missing worktrees are not pruned when git cannot list the repo's worktrees.
- Scanning: checking which folders changed since the last scan stays fast after a very large number of file changes, and can no longer crash when macOS answers late.
- Running processes: a process with a very long argument, such as a file passed as base64, no longer freezes the list.
- Installers: a disk image that takes more than 30 seconds to open is detached again, at the latest by a later scan, instead of staying mounted. An image you already have open is left alone.
- Cleanup history: a long history no longer slows the window down. Nothing is removed from it.
- Session history: a deleted project with many very large transcripts no longer means reading gigabytes on every scan. When some of them could not be checked, the folder is to review instead of safe.
- Git worktrees: checking for a squash merge takes about a minute per worktree at most. One that needs longer, in a very large repo, counts as not merged and is kept.
- Session history: a transcript that cannot be read no longer makes the app quit; its folder is never cleaned automatically.

## [1.2.3] - 2026-12-28

Full release notes: [docs/release-notes/1.2.3.md](docs/release-notes/1.2.3.md).

### Added

- MCP servers: servers of Claude Code and Claude Desktop say which config file declares them (`~/.claude.json`, `.mcp.json`, Claude Desktop's config, a plugin or an organization's `managed-mcp.json`) and how to stop them from starting: remove them there, then quit and reopen the app or restart the sessions. The row is titled with the server's name in the config, with the process name below it. The app never changes those files. It only uses each entry's name, command and arguments, and never keeps or shows `env` or secrets.
- Session history: Codex sessions not used for 30 days are listed to review, one item per working folder, and go to the Trash. Codex never removes them itself. A session that a recent one continues from is left alone.

### Changed

- MCP servers: the copies of one server that live sessions keep are now one row, with the number of sessions and the memory they hold together, instead of one row per session. This applies to every MCP server. Copies left with no agent still have their own rows, so each can be stopped.
- Xcode build cache: nothing in it is cleaned while Xcode is open. Before, that only held for Xcode's shared caches and export leftovers.
- Xcode build cache: dSYMs are no longer deleted with old DerivedData, so crash logs of a build you shipped stay readable. Only copies of the dSYMs that come with a binary package are.
- Xcode build cache: in DerivedData inside a repo or a worktree, the `Logs` folder now stays when it holds any file that is not one of Xcode's build logs, and so does anything in `Build` that Xcode did not put there.

### Fixed

- Caches: a cache that a running process uses, such as the `npx` folder an MCP server runs from, is now kept. Before, only the command line checked this; the app and automatic cleaning could delete it while the server was running.
- Git worktrees: a worktree with git-ignored files that exist nowhere else (a `.env`, a local database, an app archive) is now to review and names them, instead of safe. It is no longer cleaned automatically or from the command line. A file that the main checkout only has through a link does not count as a copy.
- iOS simulators: when macOS returns an empty list of runtimes, unavailable simulators are to review instead of safe.
- Project folders: a folder that is a git repo itself is now found, as documented. A repo directly in your home folder is suggested too.
- Git worktrees: removing a very large worktree is no longer stopped after 2 minutes, which could leave part of its folder behind. A folder left without its `.git` file is now listed to review once untouched for the idle days, and goes to the Trash, instead of being reported as gone.
- Git worktrees and DerivedData outside your home folder, project folders and `/tmp` are now kept, instead of listed as safe and then always skipped.
- Caches: Puppeteer's browsers, and older Playwright browsers that a project on this Mac still needs, are now to review instead of safe. They do not come back by themselves; the reason names the command that downloads them again.
- Xcode build cache: a project on a drive that is not connected no longer counts as deleted, so its recent build data is kept.
- Automatic cleaning: when macOS blocks the app's notifications it never runs, and nothing said so. Settings › Automatic and the menu bar now do, with a button to System Settings.
- Automatic cleaning: an external drive that is nearly full no longer starts a cleanup of the startup disk, unless that drive holds something to clean.
- An item picked as safe that needs a review by the time it is cleaned is skipped.
- MCP servers: two servers started from script files of the same name in different folders (`node …/index.js`) were counted as copies of one server.
- The filter above a list now hides groups with nothing in it, on every page. Before, groups where everything is kept also showed under Safe and To review, so with nothing to clean, switching the filter looked like it did nothing.

## [1.2.2] - 2026-12-28

Full release notes: [docs/release-notes/1.2.2.md](docs/release-notes/1.2.2.md).

### Added

- Running processes: test runners left behind (vitest, jest, mocha, ava, pytest, Playwright) are listed to review on Sessions & tasks. For vitest, Jest and Playwright that includes workers that keep running after their test run ended.
- A warning, and one notification, when the processes of one agent session or of a test runner left behind hold a quarter of the Mac's memory or more (at least 4 GB). It never stops anything; turn the notification off in Settings › Running.
- Unused agent data: the temporary files Claude Code sessions leave in `/private/tmp` (scratchpad and task output) are listed to review once nothing in them changed for 3 days. They go to the Trash, and are kept while a running session may be using them.
- Xcode build cache: folders Xcode leaves in the temporary folder when it exports an app are listed to review as one item once untouched for a day. They are deleted outright, and kept while Xcode runs.
- Xcode build cache: DerivedData that builds leave inside a repo or a worktree (`xcodebuild -derivedDataPath build/dd`) is now found, when git ignores it. In a worktree it is safe after the worktree idle days (7), in a main checkout after the "not used" days (30); from 3 days on it can be picked by hand. Only what Xcode wrote is deleted: archives, exports, logs and test results next to it stay. It is kept while a process uses that checkout, and checked again right before it is deleted. Automatic cleaning, when it is on with Xcode build cache (its default), deletes the safe ones too, and so does `agent-sweeper clean`.

### Changed

- RAM of running processes is now measured like Activity Monitor does: compressed and swapped memory counts too, so figures can be much higher than before, and the battery reminder can come more often.
- The switch that moves old screenshots to the Trash automatically is now in Settings › Automatic, right under the main switch it depends on. Settings › Your files shows whether it is on and links there. Your choice is kept.
- While automatic cleaning is off, the settings that depend on it (when it runs, the categories it cleans, old screenshots) are dimmed and locked in Settings › Automatic, all in one card. What you chose is kept.

### Fixed

- A merged, clean worktree was offered as safe while a process was running in it, such as a Claude Code session or a shell, and cleaning in the app or automatically removed it. It is now kept, with the reason "In use by …", and running processes are checked again right before a worktree is removed. Only `agent-sweeper clean` checked this before.
- Running processes: a dev server an agent started with `pnpm dev` (or `bun run dev`, `npx vite`, `flask run`…) was listed as an MCP server when the port was held by a child process. It is now on the Dev servers page.
- Screenshots on the Desktop waited for review, and were never moved to the Trash automatically, when iCloud Drive held a folder named Desktop although Desktop & Documents was off. The app now checks whether the Desktop itself, or the screenshot, belongs to iCloud.

## [1.2.1] - 2026-12-24

Full release notes: [docs/release-notes/1.2.1.md](docs/release-notes/1.2.1.md).

### Fixed

- Session history offered transcripts of sessions still in use as safe. After its worktree was removed and the session reopened in Claude Desktop, which gives it a new worktree, the app still looked at the old folder and said "Worktree deleted". It now also looks at the folder the session last worked in.
- Session history now keeps every session in Claude Desktop's list, whether its folder exists or not. Archived ones are to review, never safe, and nothing is safe while that list cannot be read.
- `--scan-json --no-sizes` still measured every folder and then left the sizes out. It now skips measuring, so it is much faster.

## [1.2.0] - 2026-12-23

Full release notes: [docs/release-notes/1.2.0.md](docs/release-notes/1.2.0.md).

### Added

- Command line: `agent-sweeper scan` shows what can be cleaned and `agent-sweeper history` the latest cleanups, as text or `--json` for scripts and coding agents. Neither deletes anything.
- Command line: `agent-sweeper clean` lists what is safe to clean with a summary, then asks. Without a terminal it only lists, and `agent-sweeper clean --yes <code>` cleans only what is on that list.
- Command line: `agent-sweeper skill` prints a skill for Claude Code, Codex and other coding agents. See the guide's [Command line](docs/guide/command-line.md) page to link the command.

### Changed

- Cleaning in the app, automatic cleaning and the command line take turns. While another clean is running, the app skips the items, an automatic clean is dropped and tried again at a later disk check, and the command exits with code 5.
- Git worktrees whose branch was squash merged into the remote's main branch are now recognized as merged, instead of being kept forever as "not merged". A branch with commits added after the merge is still kept, and "Also delete merged branches" never deletes a squash-merged branch. These worktrees become safe to clean, so automatic cleaning removes them when it is on for Git worktrees.
- The cleanup history marks what was cleaned from the command line.

### Fixed

- A merged, clean worktree with another git checkout inside its folder was offered as safe, and removing it deleted the inner one with its uncommitted files. It is now kept, whether the inner one is a worktree (such as `.claude/worktrees/…`) or a clone, of the same repo or another, also in a git-ignored folder. Untouched clones made by a package manager do not count.
- A merged worktree with files marked `--skip-worktree` or `--assume-unchanged` was offered as safe, though git does not show edits to them and removing it deleted them. It is now kept.

## [1.1.2] - 2026-12-21

Full release notes: [docs/release-notes/1.1.2.md](docs/release-notes/1.1.2.md).

### Added

- Simulators: **Erase data…** in a simulator's details deletes the apps installed in it and their data and keeps the device (same name, runtime and UDID), with its own confirmation. It works on any simulator that is not running and whose runtime is installed, kept ones too, and never runs automatically.
- Simulators: each row starts with its runtime (iOS 26.1); simulators sharing a name get a **×2** badge that says whether they differ by runtime; kept simulators of 5 GB or more get a **Large** badge.

### Changed

- The result banner of a clean or a stop turns red (critical) when anything failed.

### Fixed

- Git worktrees whose only untracked files were agent settings could fail to be removed ("contains modified or untracked files") when the repo uses git's untracked cache: the emptied `.claude/` folder was left behind and blocked `git worktree remove`. The folders those files leave empty are now removed too.

## [1.1.1] - 2026-12-21

Full release notes: [docs/release-notes/1.1.1.md](docs/release-notes/1.1.1.md).

### Added

- MCP servers: when the only thing to do is clear copies an app holds, the page summary has a **Quit and reopen** button (with a confirmation) that quits the app as with ⌘Q and opens it again.
- Sessions & tasks: a session started by Claude Desktop shows its name from Claude Desktop and an **Open in Claude** link that brings it up there; sessions in Cursor get **Open in Cursor**.

### Changed

- MCP servers: several copies of the same server held by an agent app are now one row to review, with how many there are and the RAM they hold, and the page summary says to quit and reopen the app instead of "Nothing to do". They still cannot be stopped from the app. A page where everything is in use says so.
- MCP servers that an idle session started are now kept (**With session**) instead of to review: they stop with their session.
- Session groups show their time in short lowercase ("active 2h ago").
- MCP servers a session started name that session's folder; proxies to a remote server show its host.
- The sidebar shows how many sessions the Sessions & tasks page lists, like the other pages, instead of RAM that can be freed (still shown on the group header).

### Fixed

- A dev server or tool run by the `python3` of python.org or Homebrew was never seen as left behind: that Python runs from inside an app bundle, and was taken for an app.
- Under the Safe filter, a Running page with nothing safe showed its kept sessions as if they were rows that could not be selected.
- A tool left spinning after its agent exited (for example `ffmpeg` started with `sh -c "… && …"`) was missed when the shell it was started through was still waiting for it. It is now listed to review, and only the tool is stopped.
- Claude Code sessions started by Claude Desktop from its bundled CLI were taken for the app itself: the Sessions & tasks page missed them, and the MCP server each session starts was shown as an extra copy held by the app.
- A dev server run inside tmux, screen or pm2 could be listed as the tmux, screen or pm2 server itself, so stopping it would have ended everything running there. Only package runners, reloaders and command shells between a left-over server and launchd now count.
- Sessions Claude Desktop holds: the hint said to quit and reopen the app, which only brings them back; it now says to close them in the app, and when they are the only rows to review the page summary says so instead of "Nothing to do". Their MCP servers no longer say they stop with their session.
- Session links: a session whose transcript matched but which Claude Desktop no longer lists (archived) is no longer linked by guessing from its folder; `/private/tmp` and `/tmp` count as one folder; a session name is masked before it is shortened.

## [1.1.0] - 2026-12-21

Full release notes: [docs/release-notes/1.1.0.md](docs/release-notes/1.1.0.md).

### Added

- Each category page opens with a three-column summary: the problem, what you get back, and what to do, with a button that selects the safe items (never a kept one) or switches to the items to review.
- After a manual clean that reclaims 5 GB or more, the Overview shows a "Reclaimed X GB" card with **Copy**, **Save Image…** and **Share…** (the macOS share menu). The image and text hold only the numbers and category names, never paths or names, and nothing is sent unless you click. Turn it off on the card or with "Suggest sharing after a clean" in Settings › General.
- An appearance switch (follow macOS, light, dark) next to **Settings** at the bottom of the sidebar.
- On battery, one notification when agents left something worth a look running (a busy task, a booted simulator, a Docker stack, 1 GB or more of RAM, an app keeping the Mac awake for hours), at most once per unplug and per 2 hours, with **Review…**. Turn it off in Settings › Running.
- **Running now** on the Overview (RAM, processes, CPU over the last hour, booted simulators, the four that weigh most, apps keeping the Mac awake) and a "Left running" line in the menu bar menu, with the three that weigh most under it. Each row has an impact meter from green (light) to red (heavy).
- **Free up RAM & energy** in the sidebar: pages for agent sessions and tasks, MCP servers, dev servers and Docker stacks that agents left running, each row with the reason it is listed. Select rows and stop them after a confirmation (a request to quit, then **Force stop…** for what is still running after 10 seconds). Nothing is stopped automatically, and nothing on disk is deleted. Settings › Running sets when a session counts as idle and a task as stuck.
- Each category page says when that category was last scanned ("Scanned 12 min ago") next to **Rescan**, highlighted after 30 minutes or once its folders changed; the Overview and the Running pages ("Updated …" next to **Refresh**) show their time there too. The subtitle is shorter (count and size), with the longer description in its tooltip, so the header fits a narrow window.
- `--scan-json --categories processes` lists what agents left running (sessions, tasks, MCP servers, dev servers, Docker stacks), read-only, with command lines masked. `--no-docker` leaves Docker out.

### Changed

- In **Fast growth** on the Overview, an item that was cleaned or removed since shows an **In Trash**, **Cleaned** or **Gone** badge and can no longer be clicked.
- The sidebar is grouped by what cleaning gives back: **Free up disk**, with the space its categories could free, and your own files as a subgroup.
- The Safe / To review / Kept / All filter and **Group by** sit in a toolbar right above the list, on category pages and Running pages.
- Only the first three groups start open, with **Expand all** / **Collapse all** next to Group by; what you open or close stays that way while you use the app.
- Group headers count and size only the rows the filter shows, and a line under the list says what the filter hides ("Not shown here: 7 kept · 57.6 GB") with **Show all**. The Overview's bar uses one color per category.
- Warnings and notes on category pages sit at the top, above the three-column summary.
- **Running now** shows its figures in one row, only those that apply (no more "0 MB · 0 processes" when only Docker or an app keeping the Mac awake is listed), with the processes listed below.
- Dark theme: higher contrast for secondary text, labels, borders, checkboxes, chips, cards and banners.

### Fixed

- Going back to **Match system** after choosing Light or Dark now follows macOS again (it stayed on the last forced appearance).
- Clicking an item in **Fast growth** on the Overview, the growth line in the menu bar or a growth notification's **View** now shows the item even when it was hidden: its category page opens with the filter on All, the item's group opened and expanded to reach it, its details open, scrolled into view and highlighted.

## [1.0.1] - 2026-12-20

Full release notes: [docs/release-notes/1.0.1.md](docs/release-notes/1.0.1.md).

### Changed

- Scans are far lighter on the CPU: folder sizes are reused while the macOS FSEvents log shows a folder unchanged, so a rescan reads only what changed (on a machine with 450 GB of agent data: 9 s instead of 74 s, a tenth of the kernel time). Size walks also run at background priority, on the efficiency cores.
- Downloads (the website, in-app updates and Homebrew) now come straight from the GitHub release, next to the source of the same version.
- A user guide, published at https://sweeper.chind.app/docs from `docs/guide/`.

## [1.0.0] - 2026-12-20

First public release. Full release notes: [docs/release-notes/1.0.0.md](docs/release-notes/1.0.0.md).

### Added

- Finds and cleans what AI coding agents leave behind: git worktrees, iOS simulators, caches and `npx` packages, Xcode build cache, session history and unused agent data; optionally installers and screenshots ("Your files", off until turned on).
- Safety tiers (Safe / To review / Kept), each with a plain-language reason; Kept items can never be selected. Every item is checked again before any action; caches are deleted, your data goes to the Trash; every action is written to the cleaning history.
- Automatic cleaning (off by default, announced 60 seconds ahead, safe items in the categories you allow), disk alerts and growth watching.
- A main window and a menu bar item, settings that save as you change them, first-run setup; English and Vietnamese, light and dark.
- `--scan-json`, a read-only scan from the command line.
- Signed updates through Sparkle.

[Unreleased]: https://github.com/chindnguyen/agent-sweeper/compare/v1.2.4...HEAD
[1.2.4]: https://github.com/chindnguyen/agent-sweeper/compare/v1.2.3...v1.2.4
[1.2.3]: https://github.com/chindnguyen/agent-sweeper/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/chindnguyen/agent-sweeper/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/chindnguyen/agent-sweeper/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/chindnguyen/agent-sweeper/compare/v1.1.2...v1.2.0
[1.1.2]: https://github.com/chindnguyen/agent-sweeper/compare/v1.1.1...v1.1.2
[1.1.1]: https://github.com/chindnguyen/agent-sweeper/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/chindnguyen/agent-sweeper/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/chindnguyen/agent-sweeper/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/chindnguyen/agent-sweeper/releases/tag/v1.0.0
