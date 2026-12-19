# Changelog

All notable changes to Agent Sweeper are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0] - 2026-12-20

First public release. Full release notes: [docs/release-notes/1.0.0.md](docs/release-notes/1.0.0.md).

### Added

- Finds and cleans what AI coding agents leave behind: git worktrees, iOS simulators, caches and `npx` packages, Xcode build cache, session history and unused agent data; optionally installers and screenshots ("Your files", off until turned on).
- Safety tiers (Safe / To review / Kept), each with a plain-language reason; Kept items can never be selected. Every item is checked again before any action; caches are deleted, your data goes to the Trash; every action is written to the cleaning history.
- Automatic cleaning (off by default, announced 60 seconds ahead, safe items in the categories you allow), disk alerts and growth watching.
- A main window and a menu bar item, settings that save as you change them, first-run setup; English and Vietnamese, light and dark.
- `--scan-json`, a read-only scan from the command line.
- Signed updates through Sparkle.

[Unreleased]: https://github.com/chindnguyen/agent-sweeper/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/chindnguyen/agent-sweeper/releases/tag/v1.0.0
