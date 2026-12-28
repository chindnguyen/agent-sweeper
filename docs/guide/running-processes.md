---
title: Running processes
description: Find and stop what AI agents leave running, and the settings for it.
---

# Running processes

Agent Sweeper can also look for what agents leave **running**: agent sessions nobody returns to, tasks stuck waiting, MCP servers, dev servers and Docker stacks. It never stops anything on its own. Stopping a process deletes nothing on disk, and always asks first.

## Where to find it

The sidebar group **Free up RAM & energy** shows the memory held by what agents left running (rows that are safe or to review), and has four pages. Next to each page is how many sessions, MCP servers, dev servers or Docker stacks it lists, kept ones included.

- **Sessions & tasks**: agent sessions and the commands they started, grouped by session.
- **MCP servers**: tool servers agents started, one row per server however many sessions run a copy.
- **Dev servers**: servers an agent left listening on a port. A server you left running yourself inside tmux, screen or pm2 is not listed.
- **Docker**: Compose and Supabase stacks tied to your projects. Docker is asked only when you open this page or click Refresh on it, never in the background, so the app does not keep a resting Docker awake.

Every row says why it is listed, for example "No activity for 8 h" or "Its agent session has ended". Rows are **Safe**, **To review** or **Keep**. Kept rows, such as a session you used a few minutes ago, are shown for context and cannot be selected. The CPU 1 h column shows the CPU time used over the last hour. While a page is open, its processes are read again every 10 seconds; the time of the last read shows next to **Refresh**.

A session started by Claude Desktop shows its name from Claude Desktop and an **Open in Claude** link; one in Cursor shows **Open in Cursor**. The link only brings the session up in that app. A session in a terminal has no link. A session an app holds cannot be stopped from here: close it in that app. Quitting the app would only reopen it.

A command-line tool that keeps using a full CPU core for 30 minutes or more after its agent exited, started in a temporary or project folder (for example an `ffmpeg` an agent left behind), is listed to review on Sessions & tasks. That holds even when the shell it was started through is still waiting for it; only the tool is stopped, never the shell, so the shell may then run whatever came after the tool in its command.

Test runners left behind are listed to review on Sessions & tasks too: vitest, jest, mocha, ava, pytest and Playwright tests. This covers a whole run whose parent process has exited, once it is 30 minutes old, and, for vitest, Jest and Playwright, worker processes whose run has ended (for example when only the main process was stopped), once they are 5 minutes old. Each process has its own row, and the Overview shows them as one. They are never marked safe, because a run started in the background on purpose, by you or by an agent, looks the same. A test run still attached to its agent or terminal is not listed this way.

An MCP server a session started says which session uses it (its folder), and is kept while that session is. When several sessions each run a copy of the same server, the copies are one row, with how many sessions use it and the RAM they hold together. Grouped by **Repo**, there is one row per repo.

### Where an MCP server comes from

A server declared for every project is started by each Claude Code session, whether the session uses it or not, so many open sessions mean many copies. For servers of Claude Code and Claude Desktop, the row carries the name you gave the server in the config, with the process name below it, and says which config declares it. When the copies match several names, or some of them match no config, the row keeps the process name.

| Config | What it covers | How to remove a server |
|---|---|---|
| `~/.claude.json` (every project) | All your Claude Code sessions | `claude mcp remove <name> --scope user` in a terminal; **Copy the removal command** copies it, when the row names only one server |
| `~/.claude.json` (only one project) | Sessions in that project | `claude mcp remove <name> --scope local`, in that project |
| `.mcp.json` | Sessions in that project, for everyone who works on it | Remove its entry from the file |
| `claude_desktop_config.json` | Claude Desktop, and the Claude Code sessions it runs | Remove its entry from the file |
| A plugin | Claude Code sessions | Turn the plugin off or uninstall it, with `/plugin` |
| `managed-mcp.json` | Every session on the Mac, set by your organization | Ask your administrator |

When it is declared in several places, remove it from each. Copies already running stay until their sessions restart: quit and reopen Claude (a task in progress is interrupted), or close and start again the sessions in a terminal. **Show in Finder** shows the file. Agent Sweeper never changes these files itself.

`.mcp.json` is looked for only inside your project folders. A config file that is a symbolic link is not read. A server the app cannot match to an entry says so when several sessions run it: it may come from somewhere else, or have been removed since. Servers of other agents, such as Codex, show no config.

When an agent app such as Claude Desktop holds several copies of the same MCP server itself, often after it reconnected a connector, all of those copies are one row to review, with how many there are and the RAM they hold together. They cannot be stopped from here, because one of them may still serve a chat that is open: quit and reopen the app to clear the extra copies. The page summary then has a **Quit and reopen** button: after you confirm, the app quits as with ⌘Q and opens again. Its chats and sessions come back, but a task a session is doing at that moment is interrupted. If the app does not quit within 30 seconds (for example it asks you first and you cancel), it is not reopened. The button is offered for Claude, Cursor and Windsurf; for another app, quit and reopen it yourself.

An MCP server that an idle session started is kept, marked **With session**: it stops when you stop that session on Sessions & tasks. When the session runs in an app such as Claude Desktop, which this page cannot stop, the server is kept as in use.

RAM is measured like the Memory column of Activity Monitor, so memory macOS has compressed or moved to disk counts too. Agent Sweeper shows decimal GB, so its number reads up to 7% higher for the same amount.

## When something holds too much RAM

Agent Sweeper warns you when one group of processes holds a quarter of your Mac's memory or more, and at least 4 GB. A group is the commands one agent session started (not the session itself or its MCP servers), or everything one test runner left behind. The warning shows at the top of **Sessions & tasks**, and one notification with a **Review…** button opens that page.

- For workers whose run has ended, the notification comes the next time the app reads what runs. For a session that is still open, or when a whole test run was left behind, it comes only after 10 minutes, and says the processes may still be working. To stop a session's commands, use the session itself.
- You are told once until the memory is released, and at most every 2 hours about the same group.
- Nothing is stopped for you.

## Overview and menu bar

When something can be stopped, the Overview shows a **Running now** card: the figures that apply (the RAM it holds, the number of processes and the CPU they used over the last hour; how many Docker stacks are up; how many simulators are booted) and the four that weigh most. The **Left running** label shows only when processes or Docker stacks can be stopped. Each of those rows has an impact meter from green (Light) to red (Heavy): the higher of its CPU over the last hour and its RAM. Docker stacks, an agent's sessions and copies of one MCP server each count as one row. An app that keeps the Mac awake is shown at the bottom of the card. Click a row to open its page.

The menu bar menu shows one line, for example "Left running · 2.1 GB RAM · 23 processes", and under it the three that weigh most. Click the line or a row to open its page.

The CPU figure covers the last hour. For a process that started before the app did, it shows "—" for about the first 50 minutes, until the app has watched it long enough. Docker stacks appear on the card only for an hour after the Docker page last read them. What runs is read again with each scan, every 15 minutes with the disk check, and every 10 seconds while a page is open.

## Stopping

Select rows and click **Stop N processes…**. The confirmation lists what stops, the child processes that stop with a session (those in its process group), the ports freed, and what is not affected: files on disk and the agent's transcript. When a session may still be working (active in the last hour, or its activity is unknown), you must tick "I understand … may lose a task in progress" first.

- A process gets a request to quit (SIGTERM). A session stops with its whole process group.
- Just before the signal, Agent Sweeper checks the process again. If it changed, ended, or is no longer listed the same way, it is skipped.
- Anything still running after 10 seconds is listed in a banner with **Force stop N…**, which ends it at once (SIGKILL) after you tick "I understand unsaved work in this process is lost".
- Docker stacks are stopped with `docker stop`. Volumes and data are kept; `docker start` or `supabase start` brings them back.

Nothing is ever stopped automatically, and every stop is written to the history.

## Settings

In **Settings › Running**:

| Setting | Default | Range |
|---|---|---|
| Find what agents left running | On | |
| Session idle after | 6 hours | 1 to 72 hours |
| Task stuck after no progress for | 30 minutes | 5 to 240 minutes |
| Tell me when agent processes hold too much RAM | On | |
| Tell me what is still running on battery | On | |
| Check again while on battery every | 30 minutes | 10 to 120 minutes |

- **Find what agents left running** reads the command line of your own processes, the ports they listen on, the config files that declare MCP servers and, on the Docker page, its list of containers. Turn it off and none of this is read for these pages (a scan still checks that what it offers to clean is not [in use](./privacy)), the **Free up RAM & energy** group leaves the sidebar, and the battery reminder does nothing.
- **Session idle after**: a session with no activity for longer is listed to review. A more recent session is kept.
- **Task stuck after no progress for**: a command whose CPU time has not moved for this long is listed as making no progress. Watch mode and dev servers are not counted.
- **Tell me when agent processes hold too much RAM**: posts the notification described above. Turn it off and the warning still shows on Sessions & tasks.
- **Tell me what is still running on battery**: when you unplug, and again at the interval you set while on battery, Agent Sweeper posts one notification if something worth a look is still running: a task using a full CPU core, a booted simulator no tool uses, a Docker stack, 1 GB or more of RAM in what can be stopped, or an app keeping the Mac awake for over 2 hours. At most one per unplug and per 2 hours, even across a restart of the app, and nothing on power. If the app starts while the Mac is already on battery, it waits for the first recheck. **Review…** opens the Running page that holds most of what the notice lists, or the Simulators page or the Overview when the notice names only simulators or an app keeping the Mac awake. A simulator counts only if simulators were scanned less than an hour ago. It never stops anything, and it never wakes Docker: a stack counts only if the Docker page saw it in the last hour.

A number outside its range is set to the nearest limit.
