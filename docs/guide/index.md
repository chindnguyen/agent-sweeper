---
title: Introduction
description: Agent Sweeper finds what AI coding agents leave behind on your Mac and cleans it up safely, when you say so.
---

# Agent Sweeper

Agent Sweeper is a macOS app, with a main window and a menu bar item, that finds what AI coding agents leave behind on your Mac: git worktrees, iOS simulators, caches and `npx` packages, Xcode build folders, session transcripts and the folders of agents you stopped using. It works with Claude Code, Claude Desktop, Cursor, Codex, Windsurf, agent-browser, MCP servers started through `npx` and more.

It also lists what agents left running and holding RAM or CPU: agent sessions and tasks, MCP servers, dev servers, Docker stacks and booted simulators. You stop them yourself, after a confirmation (booted simulators are shut down from the Simulators page); nothing on disk is deleted.

It never cleans anything on its own unless you turn that on, and every item it lists says why. There is also a [command](./command-line) for Terminal and coding agents.

## How it works

1. **Scan.** Agent Sweeper reads your project folders and the places agents write to, and measures what it finds. Nothing is changed.
2. **Classify.** Every item gets one tier, **Safe**, **To review** or **Kept**, and a reason in plain words, such as "Clean, merged · only agent settings untracked" or "12 modified files". See [How safety works](./safety).
3. **Clean when you say so.** You pick what to clean. Before acting, the app checks each item again and skips it if anything changed.

## Where to start

- [Install](./install-and-update) the app and go through the first-run setup.
- Read [How safety works](./safety) to see what the tiers mean and what the app will never do.
- Browse [What it cleans](./categories) for the rules behind each category.
- See [Running processes](./running-processes) to free RAM and energy from what agents left running.
- Turn on [Automatic cleaning](./automatic-cleaning) once you trust the results.

Agent Sweeper is free and open source under GPL-3.0. The source is on [GitHub](https://github.com/chindnguyen/agent-sweeper).
