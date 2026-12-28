---
title: Automatic cleaning
description: What automatic cleaning does, when it runs and what it never touches.
---

# Automatic cleaning

Automatic cleaning is **off** by default. You turn it on in **Settings › Automatic**, after a confirmation. Until then, the settings that depend on it are dimmed and can't be changed. If you turn it off later, they keep your choices.

## When it runs

Any of these, each of which you can turn off:

- Free space drops below **30 GB** on your startup disk, or on another watched disk that holds something it would clean. Any other drive that fills up does not start a run.
- More than **10 GB** is safe to clean.
- A schedule: daily or weekly at 02:00 (off by default).

## What happens

1. A notification announces the run **60 seconds** ahead, with **Cancel this time** and **Preview**. The menu bar shows a countdown too.
2. After 60 seconds it scans again and cleans only items that were in the announcement and are still valid, each checked again like a manual clean.
3. A notification reports the result, and the run is written to the cleaning history.

If the app cannot post notifications, it does not clean: no notice, no cleaning. **Settings › Automatic** and the menu bar then show a warning with a button to System Settings, where you can allow them. If another clean is running when the 60 seconds end, this one is dropped and tried again at a later disk check.

## What it touches

Only **Safe** items that are deleted (rebuilt on demand), in the categories you enabled:

- **Caches & downloads** and **Xcode build cache**: on by default. Xcode build cache includes old DerivedData inside your repos and worktrees (see [Categories](./categories)), except in a worktree that can itself be removed: that data goes with the worktree.
- **Git worktrees** and **simulators**: off by default; each can be added with its own confirmation. Running simulators are never shut down, and no simulator is ever erased automatically.
- **Screenshots**: only with **Also move old screenshots to the Trash** on, right under the main switch in **Settings › Automatic** (off by default, with its own confirmation). It has no effect unless automatic cleaning is on and screenshots are turned on in **Settings › Your files**. Safe screenshots are then moved to the Trash, never deleted.

## What it never touches

Session history, unused agent data and installers are never cleaned automatically, nor is anything **To review** or **Kept**.
