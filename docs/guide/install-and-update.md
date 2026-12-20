---
title: Install and update
description: Install Agent Sweeper with Homebrew or from the DMG, what the first run asks, and how updates work.
---

# Install and update

## Requirements

- macOS 13 or later, on Apple Silicon or Intel.
- Git, from the Xcode Command Line Tools or Homebrew.
- Xcode, only for the iOS simulators category.

The app is signed with a Developer ID and notarized by Apple.

## With Homebrew

```bash
brew install --cask chindnguyen/tap/agent-sweeper
```

## From the DMG

1. Download the latest DMG from [sweeper.chind.app](https://sweeper.chind.app) or the [GitHub releases](https://github.com/chindnguyen/agent-sweeper/releases/latest).
2. Open it and drag **Agent Sweeper** to **Applications**.
3. Launch Agent Sweeper.

Later versions install through the app's built-in updates; see [Updating](#updating).

## First run

The first run has three steps:

1. **Language and appearance.** English or Vietnamese, light or dark, or follow macOS. You can change the appearance later with the three small buttons next to **Settings** at the bottom of the sidebar (follow macOS, light, dark), or in Settings.
2. **Project folders.** Agent Sweeper suggests the folders that hold your repos, based on your agents' history (Claude Code, Cursor, VS Code, Windsurf). You can pick several or add your own. It never scans your whole home folder by itself. Here you also choose the categories to scan. **Your files** (installers and screenshots) are off unless you tick them; macOS asks for access to Downloads and the Desktop when they are first scanned.
3. **Safety.** A summary of what the app will and will not do, plus two options: open at login and show the menu bar icon. Automatic cleaning is not offered here; you can only turn it on later in Settings.

Press **Start scanning** and the Overview fills in as each category finishes.

## Running in the background

Closing the window does not quit the app. Scans, disk checks and updates keep running, and the menu bar icon stays. Only **Quit** stops the app. If you turn off the menu bar icon in Settings › General, the app behaves like an ordinary Dock app.

## Updating

Agent Sweeper updates itself with Sparkle. Once a day it checks the update feed at `sweeper.chind.app/appcast.xml`.

- With **Download and install automatically when quitting** on (Settings › General, the default), a new version is downloaded and verified in the background and installed when you quit. One notification per version offers **Install Update** to install now and relaunch.
- With it off, the menu bar shows **Update to X…** and one notification announces it.
- **Check Now** in Settings › General checks by hand. Turn off **Check for updates automatically** to stop the daily check.
- Installed with Homebrew? The app still updates itself, so you do not need `brew upgrade`.

The update feed and every download are signed with the project's key, and the app refuses anything that does not verify. Every version is also published on [GitHub](https://github.com/chindnguyen/agent-sweeper/releases).
