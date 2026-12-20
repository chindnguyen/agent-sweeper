---
title: Install
description: Install Agent Sweeper with Homebrew or from the DMG, and what the first run asks.
---

# Install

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

Later versions install through the app's built-in updates. See [Updates and privacy](./updates-and-privacy).

## First run

The first run has three steps:

1. **Language and appearance.** English or Vietnamese, light or dark, or follow macOS.
2. **Project folders.** Agent Sweeper suggests the folders that hold your repos, based on your agents' history (Claude Code, Cursor, VS Code, Windsurf). You can pick several or add your own. It never scans your whole home folder by itself. Here you also choose the categories to scan. **Your files** (installers and screenshots) are off unless you tick them; macOS asks for access to Downloads and the Desktop when they are first scanned.
3. **Safety.** A summary of what the app will and will not do, plus two options: open at login and show the menu bar icon. Automatic cleaning is not offered here; you can only turn it on later in Settings.

Press **Start scanning** and the Overview fills in as each category finishes.

## Running in the background

Closing the window does not quit the app. Scans, disk checks and updates keep running, and the menu bar icon stays. Only **Quit** stops the app. If you turn off the menu bar icon in Settings › General, the app behaves like an ordinary Dock app.
