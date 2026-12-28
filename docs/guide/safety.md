---
title: How safety works
description: The three safety tiers, how each kind of item is removed, and the checks that run before anything is touched.
---

# How safety works

## Three tiers

Every item gets exactly one tier and a reason in plain words.

| Tier | Meaning | Can you select it? |
|---|---|---|
| **Safe** | Removing it loses nothing you cannot get back: a cache that is rebuilt, or data that goes to the Trash. | Yes, one by one or a whole group |
| **To review** | Probably unused, but look before you remove it. | Yes, one by one |
| **Kept** | In use, has unfinished work, or its app is open. | No, never |

A category page opens with nothing selected. Items you used recently are usually only shown in the **All** tab.

The top of each category page sums it up in three columns: **The problem** (what was found and the most common reason), **What you get** (how much space the safe items free, and what cleaning costs) and **What to do** (the next step and the category's safety rule). Its button picks the next step for you: **Select N safe** selects exactly the safe items, never a kept one; **Review N** and **Show N kept** only switch the filter and select nothing.

Warnings about a category sit above that summary. Right above the list, the filter (Safe, To review, Kept, All), **Expand all** / **Collapse all** and **Group by** decide what you see. The filter hides groups with nothing in it. The first three groups start open and the rest closed; a group you open or close stays that way while you use the app. The Running pages work the same way.

**Clean N safe items** on the Overview (and in the menu bar) cleans the safe items of Caches & downloads, Xcode build cache, Git worktrees and Session history in one go, through a confirmation sheet. Simulators, unused agent data and your files are only ever cleaned from their own page.

## How things are removed

| What | How | Can you undo it? |
|---|---|---|
| Caches that rebuild themselves (npm, `npx`, old Playwright browsers, DerivedData…) | Deleted | No, but they are downloaded or built again when needed |
| Your data (transcripts, agent folders, installers, screenshots) | Moved to the Trash | Yes, restore it from the Trash |
| Git worktrees | `git worktree remove`, never `--force` | The branch stays, unless you turned on deleting merged branches. Git-ignored files such as `node_modules` are lost; a worktree with a `.env` or other file found nowhere else is To review, and the reason names it |
| What is left of a worktree without its `.git` file | Moved to the Trash | Yes, restore it from the Trash |
| Worktree records whose folder is gone | `git worktree prune` | Nothing to undo |
| iOS simulators | `xcrun simctl delete` | No |
| A simulator's apps and data (Erase data…) | `xcrun simctl erase`, one simulator at a time | No, but the simulator itself stays |

Space taken by items in the Trash is only freed when you empty the Trash.

## Checks before every action

- **Checked again right before acting.** If anything changed since the scan (newer files, the owning app opened, a process started in the worktree, from the cache or in the checkout whose build data it is, the tier changed), the item is skipped.
- **Only allowed places.** The app acts only on paths inside your home folder, your project folders or `/tmp` (plus Xcode's `XcodeDistPipeline.*` export folders in the Mac's temporary folder), and never on shared configuration folders such as `.ssh`, `.config` or `.gnupg`.
- **No shortcuts.** It never follows symlinks, never runs as root, never uses `rm -rf`, `git worktree remove --force` or `git branch -D`.
- **Everything is recorded.** Every action, including skipped and failed ones, is written to the cleaning history.

## Confirmations

The [command line](./command-line) only cleans safe items. It asks in a terminal, where only `y` cleans, or takes `--yes` for a list it has shown.

In the app, Cancel is always the default button, and there is no "Don't ask again". Actions that cannot be undone need an extra checkbox:

- Deleting simulators: "I understand this simulator will be deleted permanently".
- Erasing a simulator's data: "I understand the apps and data in this simulator are deleted permanently".
- Agent folders, including browser profiles, which may hold cookies, sign-ins and saved passwords: "I understand the agent will have to sign in again".
- Turning on automatic cleaning, or adding Git worktrees, simulators or merged-branch deletion to it, each has its own confirmation.
