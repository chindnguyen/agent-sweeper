---
title: Command line
description: See and clean what is safe to clean from Terminal, yourself or through a coding agent.
---

# Command line

The app includes a command, `agent-sweeper`, that shows from Terminal what is there, and cleans what is safe to clean. It opens no window.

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

![agent-sweeper scan: a line per category, then the largest items](https://raw.githubusercontent.com/chindnguyen/agent-sweeper/main/docs/screenshots/cli-scan.png)

It prints a line per category, then the 20 largest items that can be cleaned, each with its size, path and the reason it is listed. Items are **safe**, **review** (look first) or **kept** (in use or unfinished), as in the app. It uses the project folders, limits and categories chosen in Settings.

| Option | What it does |
|---|---|
| `--all` | List every item, kept ones too. |
| `--json` | Print JSON. |
| `--no-sizes` | Skip measuring folders; much faster. |

Categories: `worktrees`, `simulators`, `caches`, `build`, `sessions`, `agent-data`, `installers`, `screenshots`. Installers and screenshots are only read when named here and turned on in Settings.

The first scan measures every folder, which can take a few minutes. When the output does not go to a terminal, it stops after 75 seconds and says what is missing (in JSON, `sizes` is `partial`, and `problems` names a category that could not be listed in time). Run the command again to go on from there; if a very large folder stays without a size, run it in a terminal, where there is no time limit. Folder sizes are kept in the app's data folder, so later scans only measure what changed.

## Clean

```bash
agent-sweeper clean               # caches, Xcode build cache and sessions
agent-sweeper clean caches        # only these categories
agent-sweeper clean worktrees     # git worktrees, only when you name them
agent-sweeper clean --all         # the same list, with every item and its path
```

![agent-sweeper clean: the list, the summary, the question and the result](https://raw.githubusercontent.com/chindnguyen/agent-sweeper/main/docs/screenshots/cli-clean.png)

It first shows what would go: for each category the largest items (sessions are added up by project), with how many more there are. Worktrees are always all listed. `--all` lists every item with its path and the reason; it does not change what is cleaned. A summary follows, and counts everything: what is deleted for good, what goes to the Trash, and the total. In a terminal it then asks. Only `y` cleans; any other answer, Enter included, deletes nothing.

![agent-sweeper clean worktrees: every worktree by project, with the files that are not in git](https://raw.githubusercontent.com/chindnguyen/agent-sweeper/main/docs/screenshots/cli-worktrees.png)

Without a terminal, as when a coding agent runs it, it prints the list and stops. The last line is the command that cleans exactly that list, with its code:

```bash
agent-sweeper clean --yes 7f3a
```

- A list can be used once, for 15 minutes. The code can be left out when only one list is waiting from the current folder. The same `clean` run there again replaces a list with the same items; with other items both wait. Answering no drops them.
- Each item is checked again first. One that changed, was used or is no longer safe is skipped, and nothing that was not on the list is touched.
- Only **safe** items are cleaned, under the same rules as in the app, and only in categories turned on in Settings. Anything a running program runs from, works in or names on its command line is left alone.
- Caches, build folders and worktrees are deleted for good; sessions go to the Trash. For a worktree, the list names the files and folders that are not in git (such as `.env`), because they go with it; build folders such as `node_modules` are only counted, unless you add `--all`. A worktree with such a file that exists nowhere else is **review**, so it is only cleaned in the app. Its branch is kept.
- Simulators, agent data, installers, screenshots and running processes can only be cleaned in the app.
- Without a terminal the list also stops after 75 seconds, as a scan does. What could not be measured or checked by then is marked or left out.
- Pressing Control-C stops after the current item and prints what was done.

Add `--json` for JSON. It never asks, even in a terminal: the list has every item, a `code` and the `next` command, the result has one `result` per item (`done`, `skipped` or `failed`).

## History

```bash
agent-sweeper history
```

Lists the latest 20 items cleaned, newest first, with what was done, skipped or failed. `--all` lists every one and `--json` prints JSON.

## Use it from a coding agent

`agent-sweeper skill` prints a skill (`SKILL.md`) that teaches a coding agent to list first, show you the list and ask before it cleans. Save it where your agent looks for skills. For Claude Code:

```bash
mkdir -p ~/.claude/skills/agent-sweeper
agent-sweeper skill > ~/.claude/skills/agent-sweeper/SKILL.md
```

For Codex and other agents that read `~/.agents/skills`:

```bash
mkdir -p ~/.agents/skills/agent-sweeper
agent-sweeper skill > ~/.agents/skills/agent-sweeper/SKILL.md
```

Run it again after an update of the app. Then ask your agent to free up disk space. The skill tells the agent to ask you first, but the command cannot check that it did: an agent that may run commands on its own can also run `clean --yes`.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | It worked, even if there was nothing to clean or some items were skipped. |
| 1 | It failed, or some items failed. |
| 2 | Unknown command, option or category. |
| 3 | The category is turned off in Settings, or can only be cleaned in the app. |
| 4 | `--yes` found no list to clean, or several: run `clean` first, or add the code. |
| 5 | Another clean is running. |

With `--json`, errors are JSON too, under `error` with a `code` and a `message`.

## Scan with other settings

`--scan-json` prints every item as JSON and can use other folders and limits than those in Settings:

```bash
"/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper" --scan-json
```

Each item has its category, tier, reason, size and the action that would clean it. The scan opens no window, writes no settings and changes none of your files. With `installers`, it also keeps what it read from disk images in the app's data folder.

### Options

| Option | What it does |
|---|---|
| `--folder PATH` | A project folder to scan. Repeat it for several. |
| `--idle-days N` | Days a worktree must be unused before it, or the DerivedData in it, can be cleaned. A merged, clean worktree waits the shorter time set in Settings (3 days by default), or N if that is less. |
| `--stale-days N` | Days before simulators, sessions, build folders and agent data count as old. |
| `--categories LIST` | Only these categories, comma separated: `worktrees`, `simulators`, `caches`, `build`, `sessions`, `agentData`, `installers`, `screenshots`, `processes`. Installers, screenshots and processes are only read when named here. |
| `--no-sizes` | Skip measuring sizes; much faster. |
| `--no-docker` | With `processes`: leave Docker out. |
| `--walk-cache FILE` | Keep folder sizes in this file, so the next run only measures folders that changed. |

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
