---
title: Command line
description: Run a read-only scan from Terminal and get the results as JSON.
---

# Command line

The app can scan from Terminal and print every item as JSON, without opening a window:

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json
```

Each item has its category, tier, reason, size and the action that would clean it. The scan opens no window, writes no settings and changes nothing on disk.

## Options

| Option | What it does |
|---|---|
| `--folder PATH` | A project folder to scan. Repeat it for several. |
| `--idle-days N` | Days a worktree must be unused before it can be cleaned. |
| `--stale-days N` | Days before simulators, sessions, build folders and agent data count as old. |
| `--categories LIST` | Only these categories, comma separated: `worktrees`, `simulators`, `caches`, `build`, `sessions`, `agentData`, `installers`, `screenshots`, `processes`. Installers, screenshots and processes are only read when named here. |
| `--no-sizes` | Skip measuring sizes; much faster. |
| `--no-docker` | With `processes`: leave Docker out. |
| `--walk-cache FILE` | Keep folder sizes in this file, so the next run only measures folders that changed. This is the only file the command writes. |

## Running processes

`--categories processes` also lists what agents left running: Claude Code sessions, tasks, MCP servers, dev servers, sleep blockers and Docker stacks tied to your project folders. Each item says why it is listed and how much memory it holds (`bytes` is its memory, not disk space). Command lines are shown with passwords, tokens and keys masked.

It reads one snapshot of your processes, so it cannot yet tell a task that is stuck or using a full CPU core: that needs a few minutes of watching. It stops nothing. When finding running processes is turned off, nothing is read and the output says so.

Docker is read only when it is already running; the command never starts it. Asking a running Docker for its containers may wake it if it is resting to save resources; add `--no-docker` to avoid that. If Docker does not answer within 5 seconds, the output says so under `problems`.

## Example

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json \
  --folder ~/Developer --categories worktrees --no-sizes
```

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json \
  --categories processes --no-docker
```
