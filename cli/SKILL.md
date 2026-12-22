---
name: agent-sweeper
description: Find and clean disk space that coding agents leave behind on a Mac (caches, npx packages, Xcode build folders, old sessions, git worktrees) with the agent-sweeper command. Use when the user is low on disk space, asks what takes up space, or wants to clean up after coding agents.
---

# Agent Sweeper

`agent-sweeper` only cleans what is safe to clean. Use it instead of deleting these folders yourself.

## See what is there

```bash
agent-sweeper scan --json
```

Deletes nothing. `summary` has the totals per category, `items` the largest that can be cleaned. Name categories to narrow it: `agent-sweeper scan caches worktrees --json`. If `sizes` is `partial`, run it once more; do not keep repeating it.

## Clean

1. Make the list. This deletes nothing:

   ```bash
   agent-sweeper clean --json
   ```

   It covers caches, Xcode build folders and sessions. Git worktrees are only listed when named: `agent-sweeper clean worktrees --json`.
2. Show the user the totals from `summary`: what is deleted for good (`delete`) and what goes to the Trash (`trash`). With many items, show the totals per category and the largest items (add sessions up by `project`, or by `title` without one) and say how many more there are. If the user wants every item, print them from this JSON: running `clean` again makes a new list with a new code. Always show every worktree with its `looseFiles`: files that are not in git, such as `.env`, are deleted with it. Mention `leftOut`: items in use, or that could not be checked. If `problems` is there, say what is incomplete.
3. Ask whether to clean this list, and wait for a clear yes.
4. Run the command in `next`, with `--json` added. It cleans exactly that list. Without `next` there is nothing to run: say why.

   ```bash
   agent-sweeper clean --yes <code> --json
   ```

   Give it a long timeout (10 minutes): it checks each item again first. If it is cut off, `agent-sweeper history --json` shows what was cleaned; do not assume nothing was.
5. Report what was `done`, `skipped` and `failed`, with `detail`. A skip is normal: the item changed or is in use.

## Rules

- Never run `clean --yes` for a list the user has not seen and agreed to.
- Do not delete skipped, `review` or `keep` items by other means. Tell the user why they stayed.
- Simulators, agent data, installers, screenshots and running processes are cleaned in the Agent Sweeper app only.
- `dryRun` means a development build: nothing is really deleted, and `applied` stays `false`.

## Exit codes

0 worked; 1 failed, or some items failed; 2 wrong command; 3 category off in Settings or app only; 4 no list (older than 15 minutes, used, or several waiting): make a new one and show it again; 5 another clean is running: try later.
