---
title: Privacy
description: What stays on your Mac, and the one request the app makes.
---

# Privacy

- **Everything stays on your Mac.** Scan results, sizes, growth history and the cleaning history are kept in the app's data folder and never sent anywhere. File contents are never read. The [`agent-sweeper` command](./command-line) works the same way, but what it prints goes to whoever ran it: if a coding agent runs it, the agent sees the names, paths and sizes listed. A list waiting for `clean --yes` is kept in the app's data folder and is no longer used after 15 minutes.
- **No analytics, no telemetry.** The only request the app makes is the daily update check, which you can turn off in Settings › General.
- **Counting installs.** To know how many copies are in use, the update feed adds each check to daily, monthly and per-version distinct counts, using a salted hash of the IP address and user agent. No IP address, hash or identifier is stored.
- **Sharing is up to you.** After a big clean the app offers a share card; nothing is sent unless you click Copy, Save Image… or Share… and pick where it goes. The image and text contain only sizes and category names, never paths, repo or simulator names, your Mac's name or an account. See [Sharing a cleanup](./sharing).
- **What runs on your Mac.** To find what agents left running, Agent Sweeper reads the command line, working folder, memory and CPU time of your own processes, the ports they listen on and, when you open the Docker page, the list of Docker containers. To name the sessions Claude Desktop started and link to them, it also reads Claude Desktop's list of Claude Code sessions (only each session's id, title, folder, last activity and whether it is archived are used). The environment of your processes, which can hold sign-in tokens, is never read. Secrets in command lines are masked before anything is shown or saved. None of it leaves your Mac. Turn it off with "Find what agents left running" in Settings › Running. See [Running processes](./running-processes). Whatever that setting, scanning and cleaning still look at the command line, program and working folder of running processes, so that nothing in use, such as a worktree with a session in it, is removed; only the name of the program, and of the agent that started it, is shown and kept.
- **Your sessions.** To leave alone the sessions you can still reopen, scanning Session history reads the working folders named in your Claude Code transcripts and Claude Desktop's list of Claude Code sessions.
- **Access to your folders.** Agent Sweeper reads your project folders and the places agents write to. Downloads and the Desktop are only scanned if you turn on Your files, and macOS asks for access first; if you refuse, those categories stay empty.
