#!/bin/sh
# Show the Claude Code turn state on the herdr pane border label.
# Usage: herdr-pane-label.sh running|blocked|clear
# Esc interrupts skip the Stop hook, so the label stays "running" until the next turn ends.

[ "${HERDR_ENV:-}" = "1" ] && [ -n "${HERDR_PANE_ID:-}" ] || exit 0
cat >/dev/null

state="$1"
herdr="${HERDR_BIN_PATH:-herdr}"
# Remember the last state so PostToolUse only calls herdr after a change
state_file="${TMPDIR:-/tmp}/herdr-pane-label.$(printf %s "$HERDR_PANE_ID" | tr -c 'A-Za-z0-9' _)"
[ "$(cat "$state_file" 2>/dev/null)" = "$state" ] && exit 0
printf %s "$state" >"$state_file"

case "$state" in
  running) "$herdr" pane rename "$HERDR_PANE_ID" "▶ 运行中 · claude" ;;
  blocked) "$herdr" pane rename "$HERDR_PANE_ID" "⚠ 等确认 · claude" ;;
  clear) "$herdr" pane rename "$HERDR_PANE_ID" --clear ;;
esac >/dev/null 2>&1
exit 0
