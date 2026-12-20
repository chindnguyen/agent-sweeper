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
| `--categories LIST` | Only these categories, comma separated: `worktrees`, `simulators`, `caches`, `build`, `sessions`, `agentData`, `installers`, `screenshots`. Installers and screenshots are only scanned when named here. |
| `--no-sizes` | Skip measuring sizes; much faster. |
| `--walk-cache FILE` | Keep folder sizes in this file, so the next run only measures folders that changed. This is the only file the command writes. |

## Example

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json \
  --folder ~/Developer --categories worktrees --no-sizes
```
