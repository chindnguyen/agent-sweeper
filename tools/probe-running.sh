#!/bin/bash
# Read-only probe for SPEC §15 (Running processes & battery): prints what the app would read, so the
# open points of §15.8 can be checked on a real Mac before the feature is built.
#
#   tools/probe-running.sh [--docker] > "$TMPDIR/probe-running.txt"
#
# Keep the output out of the repository (it holds your process list); `probe*.txt` is git-ignored.
#
# It only reads: ps, lsof, pmset -g assertions, and with --docker `docker ps` / `docker inspect`
# (only when a Docker socket exists, always through that socket with -H; Docker is never started).
# It sends no signal to anything but the docker command it started itself (to time it out after
# 5 s), stops no container, and writes only a temporary file it removes at once.
#
# Masking: header values (--header, -H), Authorization/Bearer/Basic credentials, token=, key=,
# secret=, password=, --*-token/--*-secret/--*-key/--password values, user:password@ in URLs and
# common token prefixes (sk-, ghp_, gho_, github_pat_, xox?-, AKIA) are replaced by ***; the user's home folder is shown as ~; the environment of
# processes is never read. Check the output before you share it anyway: paths and project names
# from your own machine are still in it.
#
# Exit codes: 0 ok, 2 bad usage.
set -uo pipefail
export LC_ALL=C

DOCKER=0
case "${1:-}" in
  "") ;;
  --docker) DOCKER=1 ;;
  *) echo "usage: tools/probe-running.sh [--docker]" >&2; exit 2 ;;
esac

HOME_DIR="$HOME"
UID_NUM="$(id -u)"

mask() {
  # perl: case-insensitive, and the home folder is matched literally (\Q…\E), whatever it contains.
  HOME_DIR="$HOME_DIR" perl -pe '
    s{((?:--header|-H)[= ]+)\S+(?:\s+(?!-)\S+)*}{$1***}gi;
    s{(Authorization:?[ =]*)(?:(?:Bearer|Basic|Token)\s+)?\S+}{$1***}gi;
    s{\b(Bearer|Basic)\s+(?!\*)\S+}{$1 ***}gi;
    s{((?:api[_-]?)?(?:token|key|secret|password|passwd|pwd|auth)[_-]?[a-z]*[=:])[^\s&]+}{$1***}gi;
    s{(--[a-z0-9-]*(?:token|secret|key|password|passwd)[a-z0-9-]*[= ]+)\S+}{$1***}gi;
    s{(://)[^/@\s]+@}{$1***@}g;
    s{\b(?:sk-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{8,}|github_pat_[A-Za-z0-9_]{8,}|xox[abprs]-[A-Za-z0-9-]{8,}|AKIA[A-Z0-9]{12,})}{***}g;
    s{(^|[\s=:"])\Q$ENV{HOME_DIR}\E(?=/|\s|$)}{$1~}g;
  '
}

section() { printf '\n=== %s\n' "$1"; }

# Runs a command with a 5-second limit (macOS has no `timeout`): prints its output, or nothing.
timed5() {
  local out p
  out="$(mktemp -t probe-running)"
  "$@" > "$out" 2>/dev/null &
  p=$!
  for _ in $(seq 50); do kill -0 "$p" 2>/dev/null || break; sleep 0.1; done
  kill "$p" 2>/dev/null
  wait "$p" 2>/dev/null
  cat "$out"
  rm -f "$out"
}

section "Processes of uid $UID_NUM (pid ppid pgid lstart stat time rss args)"
ps -axww -o pid=,ppid=,pgid=,uid=,lstart=,stat=,time=,rss=,args= \
  | awk -v u="$UID_NUM" '$4 == u' | mask

section "Agent-looking processes and their open transcripts (.jsonl under ~/.claude)"
ps -axww -o pid=,uid=,args= | awk -v u="$UID_NUM" '$2 == u' \
  | grep -Ei 'claude|codex|cursor|windsurf|mcp' | grep -v grep | awk '{print $1}' \
  | while read -r pid; do
      files="$(lsof -nP -p "$pid" -Fn 2>/dev/null | sed -n 's/^n//p' | grep -E '/\.claude/.*\.jsonl$' | mask)"
      cwd="$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | mask)"
      printf 'pid %s  cwd %s\n' "$pid" "${cwd:--}"
      [ -n "$files" ] && printf '%s\n' "$files" | sed 's/^/  open: /'
    done

section "Listening TCP ports (pid, port)"
lsof -nP -a -u "$UID_NUM" -iTCP -sTCP:LISTEN -F pn 2>/dev/null \
  | awk '/^p/{pid=substr($0,2)} /^n/{print pid, substr($0,2)}' | sort -u

section "Sleep assertions (pmset -g assertions)"
pmset -g assertions 2>/dev/null | sed -n '/Listed by owning process/,$p' | mask

if [ "$DOCKER" = 1 ]; then
  section "Docker"
  SOCKETS=("/var/run/docker.sock" "$HOME_DIR/.docker/run/docker.sock" "$HOME_DIR/.orbstack/run/docker.sock" "$HOME_DIR/.colima/default/docker.sock")
  found=""
  for s in "${SOCKETS[@]}"; do [ -S "$s" ] && found="$s" && echo "socket: $(echo "$s" | mask)"; done
  if [ -z "$found" ] || ! command -v docker >/dev/null 2>&1; then
    echo "Docker is not running (no socket or no docker command)."
  else
    ids="$(timed5 docker -H "unix://$found" ps -q --no-trunc)"
    if [ -z "$ids" ]; then
      echo "No running containers (or docker did not answer within 5 s)."
    else
      # Labels and status only: no environment, no mounts.
      timed5 docker -H "unix://$found" inspect --format '{{.Id}} {{.Name}} {{.State.Status}} started={{.State.StartedAt}}{{range $k, $v := .Config.Labels}}{{"\n  "}}{{$k}}={{$v}}{{end}}' $ids | mask
    fi
  fi
fi
