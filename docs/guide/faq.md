---
title: FAQ
description: Common questions about Agent Sweeper.
---

# FAQ

## Why is my worktree kept?

Its row says why: modified or untracked files, unpushed commits, not merged, locked, used recently, in use by a running process ("In use by Claude Code": end that session or close that shell, then rescan), or another git checkout inside its folder. A squash-merged branch counts as merged once your copy of the remote's main branch has the squash commit (`git fetch`) and nothing was added to the branch since. Agent Sweeper never removes a worktree with unfinished work, and never uses `git worktree remove --force`.

## I removed something by mistake. Can I get it back?

Session history, agent folders, installers and screenshots go to the Trash: restore them from there. Caches and build folders are rebuilt when needed. A removed worktree keeps its branch (unless you turned on deleting merged branches), so you can check it out again; its git-ignored files are gone. Deleted simulators cannot be restored.

## The disk space did not come back after cleaning.

Items moved to the Trash still take space until you empty the Trash. The confirmation sheet shows how much you get back right away and how much more once you empty the Trash.

## Why does scanning use CPU?

Measuring sizes reads many folders. Agent Sweeper runs these walks at background priority, so they wait for your work, and remembers folder sizes between scans so only folders that changed are measured again.

## Why is a running simulator not cleaned?

A running simulator is always kept. Its row shows which tool holds it. You can shut it down by hand with **Shut down…**, and it can be cleaned on the next scan.

## Will it touch my .claude or .cursor folders?

No. Agent Sweeper never lists or removes `.claude`, `.cursor`, `.codex`, `.gemini`, `.config`, `.ssh` and similar folders. It only reads Claude Code transcripts in `~/.claude/projects` to find sessions whose folders are gone, and those go to the Trash.

## Does it clean anything without asking?

Only if you turn on automatic cleaning, and then only safe caches and build folders by default, announced 60 seconds ahead. See [Automatic cleaning](./automatic-cleaning).

The [command line](./command-line) lists first and asks in a terminal, but `agent-sweeper clean --yes` cleans the list without asking, and a coding agent that may run commands on its own can run it too.

## Where do I report a bug?

Open an issue on [GitHub](https://github.com/chindnguyen/agent-sweeper/issues). Report security problems privately through the repository's Security tab.
