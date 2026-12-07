#!/bin/sh
# Quotes the clipboard (herdr copies mouse selections) into the focused Claude Code draft.
# Typed LF inserts a newline in Claude Code but runs the line in a shell, so other panes are skipped.
set -u

info=$(herdr pane current) || exit 1
[ "$(printf '%s' "$info" | jq -r '.result.pane.agent // empty')" = claude ] || exit 0
pane=$(printf '%s' "$info" | jq -r '.result.pane.pane_id')
quote=$(pbpaste | sed 's/^/> /')
[ -n "$quote" ] || exit 0
# $(...) strips trailing newlines; the x sentinel keeps them.
text=$(printf '%s\n\nx' "$quote")
exec herdr pane send-text "$pane" "${text%x}"
