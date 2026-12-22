---
title: Automatic cleaning
description: What automatic cleaning does, when it runs and what it never touches.
---

# Automatic cleaning

Automatic cleaning is **off** by default. You turn it on in **Settings › Automatic**, after a confirmation.

## When it runs

Any of these, each of which you can turn off:

- Free space drops below **30 GB**.
- More than **10 GB** is safe to clean.
- A schedule: daily or weekly at 02:00 (off by default).

## What happens

1. A notification announces the run **60 seconds** ahead, with **Cancel this time** and **Preview**. The menu bar shows a countdown too.
2. After 60 seconds it scans again and cleans only items that were in the announcement and are still valid, each checked again like a manual clean.
3. A notification reports the result, and the run is written to the cleaning history.

If the app cannot post notifications, it does not clean: no notice, no cleaning. If another clean is running when the 60 seconds end, this one is dropped and tried again at a later disk check.

## What it touches

Only **Safe** items that are deleted (rebuilt on demand), in the categories you enabled:

- **Caches & downloads** and **Xcode build cache**: on by default.
- **Git worktrees** and **simulators**: off by default; each can be added with its own confirmation. Running simulators are never shut down, and no simulator is ever erased automatically.
- **Screenshots**: only with **Move to Trash automatically** on (off by default, with its own confirmation). Safe screenshots are then moved to the Trash, never deleted.

## What it never touches

Session history, unused agent data and installers are never cleaned automatically, nor is anything **To review** or **Kept**.
