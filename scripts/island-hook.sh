#!/bin/bash
# Claude Code hook: forwards the hook's JSON payload to Mac Island over a Unix socket.
# Must never block or fail Claude, so every error path exits 0.
# For PermissionRequest it waits for the island's Allow/Deny and prints that decision;
# if the island answers nothing (or isn't running), Claude's normal prompt applies.
# With --await-reply (registered as an async, asyncRewake Stop hook) it waits in the background
# while Claude is idle, which tells the island the session can take a reply. The island types the
# reply into the session's terminal itself, so it arrives as the user's own prompt; this hook only
# passes text on when the island sends it as a note, its last resort for a session it can't type
# into, and then labels it as exactly that.
SOCK="$HOME/.mac-island/island.sock"
[ -S "$SOCK" ] || exit 0
await_reply=false
[ "${1:-}" = "--await-reply" ] && await_reply=true

payload=$(cat)
[ -n "$payload" ] || exit 0

# jq: the copy Mac Island installs (works on any macOS, whatever PATH Claude Code runs with), else
# one on PATH, macOS 15's built-in one or Homebrew's. A plain file test first, so it costs nothing.
JQ="$HOME/.mac-island/bin/jq"
if [ ! -x "$JQ" ]; then
  JQ=$(command -v jq 2>/dev/null) || JQ=""
  for c in /usr/bin/jq /opt/homebrew/bin/jq /usr/local/bin/jq; do [ -z "$JQ" ] && [ -x "$c" ] && JQ=$c; done
fi
[ -n "$JQ" ] || exit 0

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

event=$(printf '%s' "$payload" | "$JQ" -r '.hook_event_name // empty' 2>/dev/null)
if $await_reply && [ "$event" != "Stop" ]; then exit 0; fi
cwd=$(printf '%s' "$payload" | "$JQ" -r '.cwd // empty' 2>/dev/null)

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
      crons=$("$JQ" -cn --arg p "$project" '{project: $p, contents: null}' 2>/dev/null)
    elif [ "$(wc -c < "$crons_file" 2>/dev/null)" -le 262144 ] 2>/dev/null; then
      crons=$("$JQ" -cn --arg p "$project" --rawfile c "$crons_file" '{project: $p, contents: $c}' 2>/dev/null)
    fi
  fi
fi

# Where the island can type a reply: the multiplexer pane or terminal window running Claude.
terminal=$("$JQ" -cn --arg tmux "${TMUX:-}" --arg tmux_pane "${TMUX_PANE:-}" \
  --arg kitty_window_id "${KITTY_WINDOW_ID:-}" --arg kitty_listen_on "${KITTY_LISTEN_ON:-}" \
  --arg wezterm_pane "${WEZTERM_PANE:-}" --arg wezterm_unix_socket "${WEZTERM_UNIX_SOCKET:-}" \
  --arg iterm_session_id "${ITERM_SESSION_ID:-}" \
  '{tmux: $tmux, tmux_pane: $tmux_pane, kitty_window_id: $kitty_window_id, kitty_listen_on: $kitty_listen_on,
    wezterm_pane: $wezterm_pane, wezterm_unix_socket: $wezterm_unix_socket, iterm_session_id: $iterm_session_id}
   | with_entries(select(.value != ""))' 2>/dev/null)

envelope=$(printf '%s' "$payload" \
  | "$JQ" -c --arg term "$term" --arg tty "$tty" --argjson pid "$pid" --arg branch "$branch" \
      --argjson await "$await_reply" --argjson hookpid $$ --argjson crons "${crons:-null}" \
      --argjson terminal "${terminal:-null}" \
      '{source: "claude", term_program: $term, tty: $tty, claude_pid: $pid, git_branch: $branch, await_reply: $await, hook_pid: $hookpid, payload: .}
       + (if $terminal == null or $terminal == {} then {} else {terminal: $terminal} end)
       + (if $crons == null then {} else {scheduled_tasks: $crons} end)' 2>/dev/null)
[ -n "$envelope" ] || exit 0

if $await_reply; then
  # Blocks until the island lets go (it typed the reply into the terminal, a new prompt came, the
  # session ended), which it says with RELEASE. Nothing at all means the island quit or restarted:
  # wait for it to come back and ask again. Claude ends this hook at its timeout or session end.
  # Anything but a note ends the wait quietly: a reply is never handed to Claude as hook output,
  # where it would read as feedback rather than the user's message (and would duplicate the
  # prompt the island typed).
  RELEASE="__mac_island_release__"
  NOTE="__mac_island_note__"
  while :; do
    reply=$(printf '%s\n' "$envelope" | nc -U "$SOCK" 2>/dev/null)
    case "$reply" in
      "") sleep 2 ;;
      "$NOTE"$'\n'*)
        note=${reply#"$NOTE"$'\n'}
        [ -n "$note" ] || exit 0
        printf '%s\n%s\n' "Mac Island (the user's notch app for Claude Code) couldn't type this reply into the session's terminal, so it is passed on here as hook output. The user wrote it in Mac Island as their answer to your last message:" "$note" >&2
        exit 2 ;;
      *) exit 0 ;;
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
