# Contributing to Agent Sweeper

Thanks for helping. Agent Sweeper deletes files, so the rules below are strict. By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

- **Questions and ideas**: [Discussions](https://github.com/chindnguyen/agent-sweeper/discussions).
- **Bugs and concrete feature requests**: [Issues](https://github.com/chindnguyen/agent-sweeper/issues), with the templates.
- **Security problems**: privately, see [SECURITY.md](SECURITY.md).

## Development setup

Requires macOS 13 or later, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

No Apple developer account is needed: without one, the app is signed to run on your Mac only. To sign with your own team, put `DEVELOPMENT_TEAM = <your team id>` in `Config/Local.xcconfig` (git-ignored).

```bash
brew install xcodegen            # if missing
./dev.sh                         # dev build "Agent Sweeper Dev", dry run
tools/demo-home.sh /tmp/demo     # optional: a fake HOME with placeholder data
./dev.sh --home /tmp/demo        # scan that fake HOME instead of yours
```

Always develop with `./dev.sh`. It builds a separate app, **Agent Sweeper Dev** (bundle id `app.chind.AgentSweeper.dev`, its own settings and Application Support folder, no Login Item), and runs it as a dry run: it scans for real but only records what it would have cleaned, and automatic cleaning is always off.

- `./dev.sh --home <dir>` scans a fake HOME. Add `--allow-real-actions` to act for real, only inside that fake HOME.
- `tools/demo-home.sh <dir>` fills a new or empty folder with placeholder git worktrees, caches, build folders, sessions and agent folders. It refuses your real home folder.
- `./build.sh` and `./release.sh` are for the maintainer (they install or ship the real app). Do not run them for a contribution.

The Xcode project, target and scheme are named `AgentSweeper`; `project.yml` is the source of truth (`xcodegen generate` writes the project).

Before changing classification or cleaning logic, read `docs/SPEC.md` (behavior and safety invariants). For UI work, read `docs/DESIGN.md` and the artboards in `docs/design/`.

## Tests

```bash
xcodegen generate && xcodebuild test -project AgentSweeper.xcodeproj -scheme AgentSweeper
```

Tests live in `Tests/AgentSweeperTests`. They only touch temporary folders and a fake HOME (`TestEnv`); `simctl` and running apps are faked, and tests that expect a refusal give the `Executor` file operations that only record. CI runs the same command on every pull request.

## Safety rules

These are the rules every change must keep. [AGENTS.md](AGENTS.md) has the full list, written for coding agents and humans alike:

- **Never run real delete actions** (`git worktree remove`, `simctl delete`, `removeItem`, `trashItem`) on real data on your machine while developing or testing. Use a temporary folder, a fake HOME, or the read-only `--scan-json` mode.
- Never use `git worktree remove --force`, `git branch -D`, `rm -rf` through a shell, or `sudo`.
- Every deletion goes through the `Executor`: it checks the item again before acting, enforces the path allowlist, never follows symlinks and writes the history.
- `keep` items can never be selected. Automatic cleaning only touches `safe` items with the `delete` action in enabled categories. Git worktrees and simulators are the only other permanent actions it may take (`git worktree remove`, `simctl delete`), and only when the user turned that category on for automatic cleaning, through its own confirmation. The one exception for the user's files is `safe` screenshots, moved to the Trash (never deleted) when `screenshots.autoTrash` is on (SPEC §5.8, §9). Installers, sessions and agent data are never cleaned automatically.

## Localization and design

- Write UI strings, code, comments and docs in English. New UI strings go in `Resources/Localizable.xcstrings`; a Vietnamese translation is welcome but not required.
- Every color comes from the Theme (`Sources/Design/Theme.swift`), in light and dark.

## Pull requests

- `main` only changes through pull requests, and a pull request can only be merged once the `test` check passes. The first run of CI on a pull request from a new contributor waits for the maintainer's approval.
- Keep each pull request focused on one change, and add or update tests under `Tests/`.
- Say in the description how you checked safety-relevant behavior.
- Update `docs/SPEC.md` when behavior changes, the user guide in `docs/guide/` when users can see it, and `CHANGELOG.md` under `[Unreleased]` for anything a user would notice.
- Do not open public issues or pull requests for security problems; see [SECURITY.md](SECURITY.md).

Checklist:

- [ ] Tests pass.
- [ ] No test or manual check performs a real delete outside a temporary folder or fake HOME.
- [ ] Every new or changed UI string is in `Resources/Localizable.xcstrings`, in English.
- [ ] Every color comes from the Theme.
- [ ] `docs/SPEC.md` is updated if behavior changed.
- [ ] The user guide in `docs/guide/` is updated if users can see the change.

## License

Agent Sweeper is licensed under GPL-3.0-only. Contributions are accepted under the same license (inbound = outbound): by opening a pull request you agree that your contribution is licensed under GPL-3.0-only. There is no CLA. The name "Agent Sweeper" and its icon are not covered by the GPL; see the additional term under GPLv3 section 7(e) in [NOTICE](NOTICE).
