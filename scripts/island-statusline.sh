#!/bin/bash
# Claude Code status line: saves the subscription usage limits Claude Code passes in
# (.rate_limits: 5-hour and weekly windows) to ~/.mac-island/limits.json for the island, then
# runs the status line the user had before Mac Island, if any, so it still shows.
# Nothing leaves the Mac: Claude Code already has these numbers and hands them to its status line.
DIR="$HOME/.mac-island"
input=$(cat)

# jq: the copy Mac Island installs (works on any macOS, whatever PATH Claude Code runs with), else
# one on PATH, macOS 15's built-in one or Homebrew's. A plain file test first, so it costs nothing.
JQ="$HOME/.mac-island/bin/jq"
if [ ! -x "$JQ" ]; then
  JQ=$(command -v jq 2>/dev/null) || JQ=""
  for c in /usr/bin/jq /opt/homebrew/bin/jq /usr/local/bin/jq; do [ -z "$JQ" ] && [ -x "$c" ] && JQ=$c; done
fi
[ -n "$JQ" ] || exit 0

limits=$(printf '%s' "$input" | "$JQ" -c --argjson now "$(date +%s)" \
  'select(.rate_limits != null) | {updated_at: $now, rate_limits: .rate_limits}' 2>/dev/null)
if [ -n "$limits" ]; then
  tmp=$(mktemp "$DIR/limits.XXXXXX" 2>/dev/null) && printf '%s\n' "$limits" > "$tmp" && mv -f "$tmp" "$DIR/limits.json"
elif [ ! -f "$DIR/limits.json" ]; then
  # Ran, but no limits passed (API key, Team/Enterprise, old Claude Code): an empty marker lets the
  # island say so. Never overwrites real limits, which a new session lacks until its first reply.
  printf '{"updated_at":%s,"rate_limits":{}}\n' "$(date +%s)" > "$DIR/limits.json" 2>/dev/null
fi

original="$DIR/statusline-original.json"
if [ -f "$original" ]; then
  cmd=$("$JQ" -r '.command // empty' "$original" 2>/dev/null)
  [ -n "$cmd" ] && printf '%s' "$input" | /bin/bash -c "$cmd"
fi
exit 0
