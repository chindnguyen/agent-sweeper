---
title: Running processes
description: Settings for finding what AI agents leave running, and for the on-battery reminder.
---

# Running processes

Agent Sweeper can also look for what agents leave **running**: agent sessions nobody returns to, tasks stuck waiting, MCP servers, dev servers and Docker stacks. It never stops anything on its own. Stopping a process deletes nothing on disk, and always asks first.

## Where to find it

The sidebar group **Free up RAM & energy** shows the memory held by what agents left running, and has four pages:

- **Sessions & tasks**: agent sessions and the commands they started, grouped by session.
- **MCP servers**: tool servers agents started, often one copy per session.
- **Dev servers**: servers an agent left listening on a port.
- **Docker**: Compose and Supabase stacks tied to your projects. Docker is read only while this page is open, so the app never wakes Docker on its own.

Every row says why it is listed, for example "No activity for 8 h" or "Its agent session has ended". Rows are **Safe**, **To review** or **Keep**. Kept rows, such as a session you used a few minutes ago, are shown for context and cannot be selected. The CPU column shows the total CPU time a process has used. While a page is open, the list refreshes every 10 seconds.

## Stopping

Select rows and click **Stop N processes…**. The confirmation lists what stops, the child processes that stop with it, the ports freed, and what is not affected: files on disk and the agent's transcript. When a session may still be working (active in the last hour, or its activity is unknown), you must tick "I understand … may lose a task in progress" first.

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
| Tell me what is still running on battery | On | |
| Check again while on battery every | 30 minutes | 10 to 120 minutes |

- **Find what agents left running** reads the command line of your own processes, the ports they listen on and, when Docker is already running, its list of containers. Turn it off and none of this is read; the battery reminder then does nothing either.
- **Session idle after**: a session with no activity for longer is listed to review. A more recent session is kept.
- **Task stuck after no progress for**: a command whose CPU time has not moved for this long is listed as making no progress. Watch mode and dev servers are not counted.
- **Tell me what is still running on battery**: when you unplug, and again at the interval you set while on battery, Agent Sweeper posts one notification if something worth a look is still running. At most one per unplug and per 2 hours, nothing on power. It never stops anything.

A number outside its range is set to the nearest limit.
