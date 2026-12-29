---
title: What it cleans
description: Every category Agent Sweeper scans, what it finds and how it decides an item is safe.
---

# What it cleans

In the sidebar, the categories sit under **Free up disk**, which shows how much space the agent categories could free (safe and to-review items; kept items and your own files never count), with your own files as a subgroup. Items are grouped by repo or folder, and every row says why it is listed. Next to **Rescan**, each page says when that category was last scanned; it is highlighted after 30 minutes, or once its folders changed, as a hint to rescan. Hover the title to see where the page looks and how it cleans. The thresholds below are the defaults; you can change them in Settings.

## Git worktrees

Linked worktrees of the repos in your project folders (the folder itself when it is a repo, the folders in it and one level below), including ones agents put elsewhere, such as `.claude/worktrees/`, `~/orca/workspaces/` or `/private/tmp/claude-*`.

- **Kept** while it has modified or untracked files, unpushed commits, is not merged, is locked, has another git checkout inside its folder, or was used in the last **7 days** (**3 days** for a worktree that is merged and clean).
- A branch that was **squash merged** counts as merged when a commit in the remote's main branch is exactly what squash merging it gives. A branch with one more commit, or whose squash was edited by hand, is kept. This needs git 2.38 or later, and is off when your git config sets a merge driver. In a very large repo the check may need more than a minute; the worktree is then kept. Agent Sweeper never fetches, so run `git fetch` if a recent merge does not show yet.
- **Kept** while anything runs in it: a process whose working folder or program is inside the worktree, or whose command line names it, such as a Claude Code session, a shell or a dev server. The reason says which ("In use by Claude Code"). This is checked again right before a worktree is removed; if running processes cannot be read, the worktree is kept.
- Tracked files you told git not to look at (`git update-index --skip-worktree` or `--assume-unchanged`) count as modified, because git does not show edits to them.
- **Another checkout inside** means a clone (bare ones too) or a worktree of any repo, at any depth, git-ignored folders included: removing the outer worktree would delete it with its uncommitted files. A folder that cannot be read keeps the worktree too. Clones a package manager made (`node_modules`, SwiftPM's `.build/checkouts`, Xcode's `SourcePackages/checkouts`, `.terraform/modules`) do not count, as long as nobody changed, added or committed anything in them.
- Files agents write into every worktree, such as `.claude/settings.local.json` and `.DS_Store`, do not count as work. A clean, merged worktree with only those files is **Safe**. Cleaning removes those files and the folders they leave empty, then the worktree.
- A worktree whose folder is gone is pruned from git (**To review** if it had a detached HEAD).
- A worktree folder without its `.git` file, as an interrupted removal can leave behind, is **To review** once it was not touched for the idle days, and goes to the Trash.
- A worktree outside your home folder, your project folders and `/tmp` is **Kept**, because Agent Sweeper never removes anything there. Add the folder it is in to your project folders to clean it.
- A worktree on a drive that is not connected is **Kept**, never treated as gone.
- Removing a worktree also deletes its git-ignored files. A worktree that is otherwise safe is **To review** when one of them would be lost for good: a `.env` or a local database, for example, or an archive or installer in a build folder (`.xcarchive`, `.ipa`, `.dmg`, `.pkg`). The reason names the files. Build output, dependencies and caches (such as `node_modules`, `dist` or `.venv`), logs, and files that are the same in the main checkout do not count.
- Merged branches are only deleted if you turn that on, and only with `git branch -d`; squash-merged branches always stay, because main does not have their own commits.

## iOS simulators

- **Kept**: running simulators, and Xcode's default devices you used recently.
- **Safe**: simulators whose iOS runtime was removed. When the list of runtimes cannot be read or comes back empty, they are **To review**.
- **To review**: simulators with a task-style name (a sign an agent made it), and default devices unused for **30 days**.
- Each row starts with the simulator's runtime, such as iOS 26.1. Xcode creates one set of default devices per runtime, so the same name can appear more than once: those rows get a **×2** badge, and its tooltip tells you whether they differ by runtime or are real duplicates. Each one is a separate simulator with its own size, counted once.
- A kept simulator of **5 GB** or more gets a **Large** badge.
- For a running simulator, the app shows which tool holds it (Claude, Claude Code, Codex, Cursor, Xcode, `xcodebuild test`…) and which app runs on it. You can shut one down by hand with **Shut down…**.
- **Erase data…** (open a row) empties a simulator that is not running: the apps installed in it and their data are deleted, and the device stays, with the same name, runtime and UDID. It works on kept simulators too, so you can get the space back from a device you still use. It cannot be undone and asks for an extra confirmation. It never runs automatically.
- Deleting a simulator cannot be undone and always asks for an extra confirmation.

## Caches and downloads

Deleted, because they are rebuilt or downloaded again when needed:

- npm cache and `npx` packages (one item per package, such as an MCP server).
- uv and pip caches.
- Old Playwright browsers. The newest of each browser is kept, and one that a project on this Mac still needs is **To review**.
- Package manager caches: Yarn v1, pnpm cache, SwiftPM, Cargo, Homebrew, Go module and build caches.
- Caches of Claude Desktop, Cursor, VS Code and Windsurf, while the app is closed.

Some are **To review** because removing them has a cost: the Yarn Berry cache and the pnpm store (projects read from them until the next install), browsers of Puppeteer and Playwright that projects may need (they do not come back by themselves: run `npx puppeteer browsers install` or `npx playwright install` in the project) and Claude's simulator builds. Any cache whose tool is running is **Kept**, and so is one a process runs from, such as the `npx` folder of an MCP server ("In use by node"). This is checked again right before a cache is deleted.

## Xcode build cache

DerivedData folders of projects that no longer exist (**Safe**; a project on a drive that is not connected still counts as existing) or were not built for **30 days** (**Safe**), plus Xcode's shared module caches.

- Everything here is **Kept** while Xcode is open. Quit Xcode and rescan to clean it.
- dSYMs in a `Build` folder stay: you need them to read the crash logs of a build you shipped. Only copies of the ones that come with a binary package are deleted, since they are downloaded again. What is left of a folder in Xcode's own DerivedData folder is then listed as **Kept** ("Unknown build folder"); delete it yourself when you no longer need it.

DerivedData inside your repos and their linked worktrees is listed too, whatever its folder is called: builds started with `xcodebuild -derivedDataPath build/dd`, as agents often do, leave gigabytes there.

- **Safe** when not built for **7 days** in a linked worktree (the idle days of Git worktrees) or **30 days** in the main checkout. **To review** from **3 days** on. Deleting it means the next build starts from scratch.
- Only folders that git ignores and that Xcode made for a project of that same checkout are listed, up to three folders below the checkout or below a `build` folder.
- Only what Xcode wrote is deleted. Everything else in `build/`, such as archives (`.xcarchive`), exports, logs and test results, stays, also when it is in the DerivedData folder itself. Its `Logs` folder stays when it holds anything other than Xcode's own build logs, such as test results (`.xcresult`) or a file of yours. Files of yours inside the other folders Xcode makes, such as `Build/Products` or `SourcePackages`, cannot be told apart and are deleted with them. What stays in the folder is not listed again.
- **Kept** while a process runs in that checkout or names it ("In use by xcodebuild"), when the worktree is locked, or when an `.xcarchive`, `.ipa`, `.dmg`, `.pkg` or `.xcresult` is among what would be deleted (dependencies aside). Before deleting, the app checks again, and also skips it when it holds a git clone with changes of yours.
- A worktree that is **Safe** to remove takes its build data with it, dSYMs included, so that data is not listed here a second time. The command line lists it when worktrees are not part of the run.

**Xcode export leftovers** are the working copies Xcode makes in the Mac's temporary folder (`XcodeDistPipeline.*`) each time an app is exported, and does not always remove. Those untouched for a day are listed as one item, **To review**, and deleted. They are kept while Xcode or `xcodebuild` is running. Your archives and exported apps are stored elsewhere and are not touched.

## Session history

Moved to the Trash:

- Claude Code transcripts in `~/.claude/projects` whose working folders are all gone (**Safe**; **To review** if the folder has saved memory or some transcripts could not be checked), or unused for **30 days** (**To review**).
  - A session in Claude Desktop's list is never offered for cleaning, even when its worktree is gone: Claude Desktop makes a new worktree when you reopen it. Archive the session in Claude Desktop to be able to clean it: it is then **To review**, never Safe. Sessions that share a folder are kept until all of them are archived.
  - If Claude Desktop's list cannot be read, these folders are **To review** instead of Safe.
- Codex sessions in `~/.codex` not used for **30 days**, one item per working folder (**To review**). Codex never removes them itself. Codex no longer lists a session that is in the Trash; put its file back to get it back. A session that a recent one was forked from, or started by, stays. A session open in Codex is **Kept**, and if one cannot be read they all are.
- Cursor, VS Code and Windsurf workspace storage for folders that are gone, while the app is closed.

Old Claude Code sessions in a folder you still use are not listed, and neither are Gemini CLI's: both tools delete their own after 30 days, unless you changed that setting. Claude Code leaves out the sessions of Claude Desktop, which you manage there.

## Unused agent data

Folders of agents you no longer use, such as `~/.codeium`, `~/.windsurf` or `~/.agent-browser*`, unused for **30 days**. Always **To review**, and moved to the Trash. Folders such as `.claude`, `.cursor`, `.codex`, `.gemini`, `.config` and `.ssh` are never listed. Browser profiles get a warning: they may hold cookies, sign-ins and saved passwords.

**Claude Code temporary files**: the scratchpad and task output Claude Code sessions leave in `/private/tmp`, one item per folder of 1 MB or more.

- **To review** once nothing in the folder changed for **3 days**: look first, because it may hold results you still need. It is moved to the Trash.
- **Kept** while a program works in it or a running Claude Code session may be using it (also when the app cannot tell which session it belongs to), and when it holds a git worktree of a repo elsewhere. Remove that worktree from the Git worktrees page first.

## Your files

Off until you turn them on. macOS asks for access the first time.

**Installers**: `.dmg` and `.pkg` files directly in `~/Downloads`.

- A disk image is **Safe** when the app inside is installed at the same or a newer version and you have not opened the file for **7 days**.
- Packages (`.pkg`) are always **To review**.
- Kept: tagged files, mounted images, downloads less than a day old or still in progress.
- Never cleaned automatically.

**Screenshots**: screenshots and screen recordings directly on the Desktop and in the folder macOS saves them to, older than **14 days**.

- **Safe** if you never opened them again, **To review** if you did.
- Tagged or renamed screenshots are **Kept**.
- Screenshots synced by iCloud, for example with Desktop & Documents Folders on, are **To review**, because the Trash removes them on every device.
- Moved to the Trash automatically only if you turn on **Also move old screenshots to the Trash** in **Settings › Automatic**. See [Automatic cleaning](./automatic-cleaning).

## Not covered

Large AI models, Docker images and volumes, Xcode archives and device support files, photos, subfolders of Downloads and the Desktop, and the Trash itself.
