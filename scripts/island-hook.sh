#!/bin/bash
# Claude Code hook: forwards the hook's JSON payload to Mac Island over a Unix socket.
# Must never block or fail Claude, so every error path exits 0.
# For PermissionRequest it waits for the island's Allow/Deny and prints that decision;
# if the island answers nothing (or isn't running), Claude's normal prompt applies.
# With --await-reply (registered as an async, asyncRewake Stop hook) it waits in the background
# for a reply typed in the island and hands it to Claude by exiting 2, which wakes Claude.
SOCK="$HOME/.mac-island/island.sock"
[ -S "$SOCK" ] || exit 0
await_reply=false
[ "${1:-}" = "--await-reply" ] && await_reply=true

payload=$(cat)
[ -n "$payload" ] || exit 0

# Claude Desktop's Code sessions have no terminal; any TERM_PROGRAM they carry is inherited from
# whatever launched the app. Name the host instead, so a click focuses Claude Desktop.
term="${TERM_PROGRAM:-}"
[ "${CLAUDE_CODE_ENTRYPOINT:-}" = "claude-desktop" ] && term="claude-desktop"

# Controlling terminal of the Claude process (inherited by this hook), e.g. "ttys004".
tty=$(ps -o tty= -p $$ 2>/dev/null | tr -d ' ')
[ "$tty" = "??" ] && tty=""

# Claude's own pid: the first ancestor that isn't the shell wrapping this hook.
pid=$PPID
for _ in 1 2 3 4; do
  comm=$(ps -o comm= -p "$pid" 2>/dev/null) || break
  case "${comm##*/}" in
    sh|bash|zsh|dash|-sh|-bash|-zsh) pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ') ;;
    *) break ;;
  esac
done
case "$pid" in ''|*[!0-9]*) pid=null ;; esac

event=$(printf '%s' "$payload" | jq -r '.hook_event_name // empty' 2>/dev/null)
if $await_reply && [ "$event" != "Stop" ]; then exit 0; fi
cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null)

# Resolved here rather than in the app: the terminal already has access to protected
# folders like ~/Documents, while the app reading them would trigger a TCC prompt.
branch=""
if [ -n "$cwd" ]; then
  branch=$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null || git -C "$cwd" rev-parse --short HEAD 2>/dev/null)
fi

# The project's durable crons (<project>/.claude/scheduled_tasks.json), handed over for the same
# reason, but only when the file changed since it was last delivered: the cache keeps the socket's
# inode (new on every app launch) and the file's checksum. A file that's gone is reported once as
# null, so the island drops its crons. Not on the blocking events, whose delivery can't be confirmed.
crons=""
crons_sig=""
crons_cache=""
project="${CLAUDE_PROJECT_DIR:-$cwd}"
if ! $await_reply && [ "$event" != "PermissionRequest" ] && [ "${project#/}" != "$project" ]; then
  crons_file="$project/.claude/scheduled_tasks.json"
  crons_cache="$HOME/.mac-island/crons/${project//\//_}"
  sock_id=$(stat -f %i "$SOCK" 2>/dev/null)
  if [ -f "$crons_file" ]; then
    crons_sig="$sock_id $(cksum < "$crons_file" 2>/dev/null)"
  elif [ -f "$crons_cache" ]; then
    crons_sig="none"
  fi
  if [ -n "$crons_sig" ] && [ "$crons_sig" != "$(cat "$crons_cache" 2>/dev/null)" ]; then
    if [ "$crons_sig" = "none" ]; then
      crons=$(jq -cn --arg p "$project" '{project: $p, contents: null}' 2>/dev/null)
    elif [ "$(wc -c < "$crons_file" 2>/dev/null)" -le 262144 ] 2>/dev/null; then
      crons=$(jq -cn --arg p "$project" --rawfile c "$crons_file" '{project: $p, contents: $c}' 2>/dev/null)
    fi
  fi
fi

envelope=$(printf '%s' "$payload" \
  | jq -c --arg term "$term" --arg tty "$tty" --argjson pid "$pid" --arg branch "$branch" \
      --argjson await "$await_reply" --argjson hookpid $$ --argjson crons "${crons:-null}" \
      '{source: "claude", term_program: $term, tty: $tty, claude_pid: $pid, git_branch: $branch, await_reply: $await, hook_pid: $hookpid, payload: .}
       + (if $crons == null then {} else {scheduled_tasks: $crons} end)' 2>/dev/null)
[ -n "$envelope" ] || exit 0

if $await_reply; then
  # Blocks until the user replies in the island, or the island lets go (new prompt, session end),
  # which it says with RELEASE. Nothing at all means the island quit or restarted: wait for it to
  # come back and ask again, so a reply typed after an update still reaches Claude. Claude ends
  # this hook at its timeout or when the session ends.
  RELEASE="__mac_island_release__"
  while :; do
    reply=$(printf '%s\n' "$envelope" | nc -U "$SOCK" 2>/dev/null)
    case "$reply" in
      "$RELEASE") exit 0 ;;
      "") sleep 2 ;;
      *)
        printf 'The user replied from Mac Island (the notch island):\n%s\n' "$reply" >&2
        exit 2 ;;
    esac
  done
elif [ "$event" = "PermissionRequest" ]; then
  # Blocks until the island replies or drops the connection; the reply is the hook's output.
  printf '%s\n' "$envelope" | nc -U "$SOCK" 2>/dev/null
else
  if printf '%s\n' "$envelope" | nc -U -w 1 "$SOCK" >/dev/null 2>&1 && [ -n "$crons" ]; then
    # Delivered: remember it, or forget a file that's gone so it isn't reported again.
    if [ "$crons_sig" = "none" ]; then
      rm -f "$crons_cache" 2>/dev/null
    elif mkdir -p "${crons_cache%/*}" 2>/dev/null; then
      printf '%s\n' "$crons_sig" > "$crons_cache.$$" 2>/dev/null && mv -f "$crons_cache.$$" "$crons_cache" 2>/dev/null
    fi
  fi
fi
exit 0
