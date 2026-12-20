---
title: Privacy
description: What stays on your Mac, and the one request the app makes.
---

# Privacy

- **Everything stays on your Mac.** Scan results, sizes, growth history and the cleaning history are kept in the app's data folder and never sent anywhere. File contents are never read.
- **No analytics, no telemetry.** The only request the app makes is the daily update check, which you can turn off in Settings › General.
- **Counting installs.** To know how many copies are in use, the update feed adds each check to daily, monthly and per-version distinct counts, using a salted hash of the IP address and user agent. No IP address, hash or identifier is stored.
- **Sharing is up to you.** After a big clean the app offers a share card; nothing is sent unless you click Copy, Save Image… or Share… and pick where it goes. The image and text contain only sizes and category names, never paths, repo or simulator names, your Mac's name or an account. See [Sharing a cleanup](./sharing).
- **Access to your folders.** Agent Sweeper reads your project folders and the places agents write to. Downloads and the Desktop are only scanned if you turn on Your files, and macOS asks for access first; if you refuse, those categories stay empty.
