---
title: Updates and privacy
description: How updates are delivered and verified, and what the app sends.
---

# Updates and privacy

## Updates

Agent Sweeper updates itself with Sparkle. Once a day it checks the signed update feed at `sweeper.chind.app/appcast.xml`.

- With **Download and install automatically when quitting** on (Settings › General, the default), a new version is downloaded and verified in the background and installed when you quit. One notification per version offers **Install Update** to install now and relaunch.
- With it off, the menu bar shows **Update to X…** and one notification announces it.
- Turn off **Check for updates automatically** to stop the daily check. **Check Now** checks by hand.

Both the update feed and each download are signed with the project's key, and the app refuses anything that does not verify. Releases are also published on [GitHub](https://github.com/chindnguyen/agent-sweeper/releases).

## Privacy

- Scanning, classification, sizes and growth history stay on your Mac.
- The app has no analytics and no telemetry. The only request it makes is the daily update check.
- To count active installs, the update feed adds each check to daily, monthly and per-version distinct counts, using a salted hash of the IP address and user agent. No IP address, hash or identifier is stored.
- When you first scan Downloads or the Desktop, macOS asks for access; you can refuse, and those categories stay empty.
