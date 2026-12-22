---
title: Command line
description: See from Terminal what can be cleaned, for you or for a coding agent.
---

# Command line

The app includes a command, `agent-sweeper`, that shows from Terminal what is there and what can be cleaned. It opens no window and deletes nothing.

## Set it up

Link the command into a folder on your `PATH`:

```bash
sudo mkdir -p /usr/local/bin
sudo ln -s "/Applications/Agent Sweeper.app/Contents/Resources/agent-sweeper" /usr/local/bin/agent-sweeper
```

Link it, do not copy it: the command has to stay inside the app, and is updated with it.

## Scan

```bash
agent-sweeper scan                     # every agent category that is on in Settings
agent-sweeper scan caches worktrees    # only these categories
agent-sweeper scan --json              # for scripts and coding agents
```

It prints a line per category, then the 20 largest items that can be cleaned, each with its size, path and the reason it is listed. Items are **safe**, **review** (look first) or **kept** (in use or unfinished), as in the app. It uses the project folders, limits and categories chosen in Settings.

| Option | What it does |
|---|---|
| `--all` | List every item, kept ones too. |
| `--json` | Print JSON. |
| `--no-sizes` | Skip measuring folders; much faster. |

Categories: `worktrees`, `simulators`, `caches`, `build`, `sessions`, `agent-data`, `installers`, `screenshots`. Installers and screenshots are only read when named here and turned on in Settings.

The first scan measures every folder, which can take a few minutes. When the output does not go to a terminal, it stops after 75 seconds and says what is missing (in JSON, `sizes` is `partial`, and `problems` names a category that could not be listed in time). Run the command again to go on from there; if a very large folder stays without a size, run it in a terminal, where there is no time limit. Folder sizes are kept in the app's data folder, so later scans only measure what changed.

## History

```bash
agent-sweeper history
```

Lists the latest 20 items cleaned, newest first, with what was done, skipped or failed. `--all` lists every one and `--json` prints JSON.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | It worked, even if there is nothing to clean. |
| 1 | It failed. |
| 2 | Unknown command, option or category. |
| 3 | The category is turned off in Settings. |

With `--json`, errors are JSON too, under `error` with a `code` and a `message`.

## Scan with other settings

`--scan-json` prints every item as JSON and can use other folders and limits than those in Settings:

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json
```

Each item has its category, tier, reason, size and the action that would clean it. The scan opens no window, writes no settings and changes nothing on disk.

### Options

| Option | What it does |
|---|---|
| `--folder PATH` | A project folder to scan. Repeat it for several. |
| `--idle-days N` | Days a worktree must be unused before it can be cleaned. |
| `--stale-days N` | Days before simulators, sessions, build folders and agent data count as old. |
| `--categories LIST` | Only these categories, comma separated: `worktrees`, `simulators`, `caches`, `build`, `sessions`, `agentData`, `installers`, `screenshots`, `processes`. Installers, screenshots and processes are only read when named here. |
| `--no-sizes` | Skip measuring sizes; much faster. |
| `--no-docker` | With `processes`: leave Docker out. |
| `--walk-cache FILE` | Keep folder sizes in this file, so the next run only measures folders that changed. This is the only file the command writes. |

### Running processes

`--categories processes` also lists what agents left running: Claude Code sessions, tasks, MCP servers, dev servers, sleep blockers and Docker stacks tied to your project folders. Each item says why it is listed and how much memory it holds (`bytes` is its memory, not disk space). Command lines are shown with passwords, tokens and keys masked.

It reads one snapshot of your processes, so it cannot yet tell a task that is stuck or using a full CPU core: that needs a few minutes of watching. It stops nothing. When finding running processes is turned off, nothing is read and the output says so.

Docker is read only when it is already running; the command never starts it. Asking a running Docker for its containers may wake it if it is resting to save resources; add `--no-docker` to avoid that. If Docker does not answer within 5 seconds, the output says so under `problems`.

### Examples

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json \
  --folder ~/Developer --categories worktrees --no-sizes
```

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json \
  --categories processes --no-docker
```
