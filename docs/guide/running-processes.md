---
title: Running processes
description: Settings for finding what AI agents leave running, and for the on-battery reminder.
---

# Running processes

Agent Sweeper can also look for what agents leave **running**: agent sessions nobody returns to, tasks stuck waiting, MCP servers, dev servers and Docker stacks. It never stops anything on its own. Stopping a process deletes nothing on disk, and always asks first.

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
