#!/bin/sh
# Quote the clipboard (herdr copies mouse selections) into the focused agent's draft.
set -u

info=$(herdr pane current) || exit 1
agent=$(printf '%s' "$info" | jq -r '.result.pane.agent // empty')
[ -n "$agent" ] || exit 0
pane=$(printf '%s' "$info" | jq -r '.result.pane.pane_id')

# Herdr keeps the agent label after Ctrl+Z returns control to the shell.
herdr pane process-info --pane "$pane" | jq -e '
  .result.process_info | .foreground_process_group_id as $fg | $fg and $fg != .shell_pid
' >/dev/null || exit 0

quote=$(pbpaste | sed 's/^/> /')
[ -n "$quote" ] || exit 0
if [ "$agent" = claude ]; then
  # Type the quote to keep it expanded in Claude Code. The x preserves trailing newlines.
  text=$(printf '%s\n\nx' "$quote")
  text=${text%x}
else
  # Bracketed paste keeps newlines inside the draft.
  text=$(printf '\033[200~%s\n\n\033[201~' "$quote")
fi
exec herdr pane send-text "$pane" "$text"
